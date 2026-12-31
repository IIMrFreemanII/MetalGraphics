import Foundation
import MetalGraphicsNodes
import ProfilerRuntime
import Synchronization

/// Which step could not be done, and why.
public struct StepFault: LocalizedError, Equatable, Sendable {
  public let node: String
  public let title: String
  public let fault: GeometryFault

  init(_ node: GeometryNode, _ fault: GeometryFault) {
    self.node = node.id
    title = node.name ?? node.kind.definition.title
    self.fault = fault
  }

  public var errorDescription: String? { "\(title): \(fault.message)" }
}

/// How much of what was picked by hand is still there.
public struct PickReport: Equatable, Sendable {
  public let found, wanted: Int
  public init(found: Int, wanted: Int) {
    self.found = found
    self.wanted = wanted
  }
}

/// What a step gave.
public struct StepReport: Equatable, Sendable {
  public let points, faces: Int
  /// How long it took when it was worked out; a kept result keeps its time.
  public let seconds: Double
  /// What the wires into its other sockets picked, by the socket's name: how many elements, and what was lost of a pick by hand.
  public let picks: [String: PickReport]
  /// The least and the most of what the wires into its other sockets brought, by the socket's name; under `values` what it made itself.
  public let values: [String: ClosedRange<Float>]
  /// What the step has to say about it, such as that it stopped before edges crossed.
  public let note: String?
}

/// The mesh of another object, for a step that uses one.
public struct OtherMesh {
  /// Says which mesh it is and where it lies: another key for every other mesh or place.
  public let key: String
  /// In the measure of the object that asks.
  public let mesh: () throws -> PolyMesh
  public init(key: String, mesh: @escaping () throws -> PolyMesh) {
    self.key = key
    self.mesh = mesh
  }
}

public struct GeometryResult: Sendable {
  public let mesh: PolyMesh
  /// What has been set on the mesh, step after step.
  public let copies: [PlacedCopies]
  /// Of every step on the way, by its node.
  public let steps: [String: StepReport]
  /// How many steps had to be worked out; the others were kept from before.
  public let worked: Int
}

/// Works graphs out and keeps what every step gave, so that a change repeats only what comes after it. Works on the thread that
/// calls it; several may call at once. The same graph and start give the same mesh, bit for bit.
public final class GeometryCook: Sendable {
  public static let shared = GeometryCook()

  /// What a result depends on. Two equal keys have the same result.
  private struct Key: Hashable, Sendable {
    let id: String, kind: OperationKind
    let settings: [String: WiredValue]
    let start: String
    let mesh: Int
    /// The other lines that come in, by their sockets.
    let meshes: [String: Int]
    let picks: [String: SideKey]
    let masks: [String: SideKey]
    /// The outputs beside the mesh that something is wired to.
    let marks: [String]
  }
  private indirect enum SideKey: Hashable, Sendable {
    case made(OperationKind, [String: WiredValue], start: String, picks: [String: SideKey], masks: [String: SideKey])
    case marked(String), nothing
  }
  private struct Kept {
    let mesh: PolyMesh
    let copies: [PlacedCopies]
    let report: StepReport
    let bytes: Int
    var used: Int
  }
  private struct Store {
    var numbers: [Key: Int] = [:]
    var kept: [Int: Kept] = [:]
    var bytes = 0, clock = 0, next = 1
  }
  private let store = Mutex(Store())
  private let mostBytes: Int

  /// The oldest results go when all together take more than `mostBytes`.
  public init(mostBytes: Int = 1 << 30) { self.mostBytes = mostBytes }

  public var bytes: Int { store.withLock { $0.bytes } }
  public func forget() { store.withLock { $0 = Store() } }

  /// The name of the values that a side node shows when it is looked at, and that of a pick.
  public static let mask = "mask", picked = "picked"

  /// The mesh that reaches Output, or the one that `node` gives. For a node beside the line, such as a Group or an Expression that is wired
  /// to a Mask, it is the mesh that comes into the step it works for, with the group `picked` or the column `mask` on it.
  /// `start` is the object's own mesh and `startKey` says which one
  /// it is: another key for every other mesh. `onStep` hears of each step before it is worked out: its node, its place, and how many
  /// there are; not of what was kept. `other` finds the object that a step's setting `with` names, and throws when it cannot be used; `model` does the
  /// same for one that is copied, and `frame` says how the object itself stands.
  /// Throws a `StepFault`, a `WiredError`, or what `goOn` throws.
  public func cook(_ graph: GeometryGraph, startKey: String = "", at node: String? = nil,
                   goOn: @escaping () throws -> Void = { try Task.checkCancellation() },
                   onStep: (_ node: String, _ place: Int, _ count: Int) -> Void = { _, _, _ in },
                   other: (String) throws -> OtherMesh = { _ in throw GeometryFault("No other object can be used here.") },
                   model: (String) throws -> CopyModel = { _ in throw GeometryFault("No other object can be used here.") },
                   frame: GeometryFrame = GeometryFrame(),
                   start: () throws -> PolyMesh) throws -> GeometryResult {
    guard let end = node.map({ graph.node($0) }) ?? graph.nodes.first(where: { $0.kind == .output }) else {
      throw WiredError(node.map { "There is no node \"\($0)\"." } ?? "The operations have no Output.")
    }
    let wires = Wires(graph)
    let steps = try wires.steps(to: end), shown = try wires.beside(end)
    var others = [String: Result<OtherMesh, any Error>](), models = [String: Result<[String: CopyModel], any Error>]()

    /// What a node's setting `with` stands for, asked once.
    func find(_ node: GeometryNode) -> String {
      guard case .text(let name) = node.value("with") else { return "?" }
      let found = others[node.id] ?? Result {
        guard !name.isEmpty else { throw GeometryFault("Choose the other object.") }
        return try other(name)
      }
      others[node.id] = found
      return (try? found.get().key) ?? "?"
    }
    func key(_ side: Side) -> SideKey {
      switch side {
      case .made(let node, let picks, let masks):
        .made(node.kind, node.settings, start: node.asks.isEmpty ? "" : find(node), picks: picks.mapValues(key), masks: masks.mapValues(key))
      case .marked(let name, _): .marked(name)
      case .nothing: .nothing
      }
    }

    // Numbers first, from the start on; then only what comes after the last results that are still there.
    var numbers = [String: Int]()
    for step in steps {
      var start = step.node.kind == .object ? startKey : step.node.kind.seesStretch ? frame.stretch.map { "\($0)" } ?? "" : ""
      if step.node.kind.copies {
        let found = Result {
          var all = [String: CopyModel]()
          for setting in step.node.kind.others {
            guard case .text(let own) = step.node.value(setting) else { continue }
            guard let name = try wires.copied(step.node, setting) ?? (own.isEmpty ? nil : own) else { continue }
            all[setting] = try model(name)
          }
          return all
        }
        models[step.node.id] = found
        start = (try? found.get()).map { all in "\(frame.key) " + step.node.kind.others.map { all[$0]?.key ?? "" }.joined(separator: ";") } ?? "?"
      } else if !step.node.asks.isEmpty, step.meshes["with"] == nil {
        start = find(step.node)
      }
      numbers[step.node.id] = number(Key(id: step.node.id, kind: step.node.kind, settings: step.node.settings, start: start,
                                         mesh: step.main.flatMap { numbers[$0] } ?? 0, meshes: step.meshes.compactMapValues { numbers[$0] },
                                         picks: step.picks.mapValues(key), masks: step.masks.mapValues(key), marks: step.marks))
    }
    var reports = [String: StepReport](), results = [String: (mesh: PolyMesh, copies: [PlacedCopies])]()
    for step in steps {
      guard let kept = recall(numbers[step.node.id]!) else { continue }
      reports[step.node.id] = kept.report
      results[step.node.id] = (kept.mesh, kept.copies)
    }
    // Backwards: a step is needed when something needs it and it is not there. How many still wait for each result.
    var needed: Set<String> = [], waiting = [String: Int]()
    let last = steps.last!.node.id
    if results[last] == nil { needed.insert(last) }
    waiting[last] = 1
    for step in steps.reversed() where needed.contains(step.node.id) {
      for from in [step.main].compactMap({ $0 }) + step.meshes.values {
        waiting[from, default: 0] += 1
        if results[from] == nil { needed.insert(from) }
      }
    }
    for id in results.keys where waiting[id] == nil { results[id] = nil }
    func take(_ id: String) -> (mesh: PolyMesh, copies: [PlacedCopies]) {
      let result = results[id]!
      waiting[id]! -= 1
      if waiting[id] == 0 { results[id] = nil }
      return result
    }

    // Who is to blame: the step, or what picks for it.
    var at = end
    func input(_ node: GeometryNode, _ mesh: PolyMesh, _ picks: [String: Side], _ masks: [String: Side], other: PolyMesh? = nil,
               note: @escaping (String) -> Void = { _ in }) throws -> (OperationInput, [String: PickReport], [String: ClosedRange<Float>]) {
      var picked = [String: PolyPick](), found = [String: PickReport](), columns = [String: PolyColumn](), values = [String: ClosedRange<Float>]()
      for (socket, side) in picks.sorted(by: { $0.key < $1.key }) {
        let (pick, report) = try picking(side, mesh, for: node)
        picked[socket] = pick
        found[socket] = report
      }
      for (socket, side) in masks.sorted(by: { $0.key < $1.key }) {
        let column = try masking(side, mesh)
        columns[socket] = column
        values[socket] = column.range
      }
      at = node
      let asked = other == nil && !node.asks.isEmpty && !node.kind.copies ? try others[node.id]?.get().mesh() : other
      return (OperationInput(node, mesh, picks: picked, masks: columns, other: asked, models: try models[node.id]?.get() ?? [:],
                             frame: frame, goOn: goOn, note: note), found, values)
    }
    func picking(_ side: Side, _ mesh: PolyMesh, for node: GeometryNode) throws -> (PolyPick, PickReport) {
      switch side {
      case .made(let group, let picks, let masks):
        at = group
        return try mesh.picked(by: input(group, mesh, picks, masks).0)
      case .marked(let name, let from):
        at = node
        guard let pick = mesh.groups[name] else {
          throw GeometryFault("What \(from.name ?? from.kind.definition.title) made is not in the mesh that comes in here. It has to come before this in the same line.")
        }
        return (pick, PickReport(found: pick.count, wanted: pick.count))
      case .nothing: return (PolyPick(.face, Array(repeating: false, count: mesh.faceCount)), PickReport(found: 0, wanted: 0))
      }
    }
    func masking(_ side: Side, _ mesh: PolyMesh) throws -> PolyColumn {
      guard case .made(let node, let picks, let masks) = side else { return PolyColumn(.point, .number, Array(repeating: 0, count: mesh.pointCount)) }
      at = node
      return try Profiler.zone("geometry values") { try mesh.maskValues(input(node, mesh, picks, masks).0) }
    }

    for (i, step) in steps.enumerated() where needed.contains(step.node.id) {
      try goOn()
      let clock = ContinuousClock.now
      onStep(step.node.id, i, steps.count)
      at = step.node
      do {
        let before = step.main.map(take) ?? (mesh: PolyMesh(points: [], faces: []), copies: [])
        var copies = before.copies
        let sides = step.meshes.mapValues(take)
        var note: String?
        let (x, found, brought) = try input(step.node.kind.copies ? wires.named(step.node) : step.node, before.mesh, step.picks, step.masks, other: sides["with"]?.mesh, note: { note = $0 })
        try step.node.kind.checkCurves(x)
        var mesh = try Profiler.zone("geometry step") { try step.node.kind == .object ? start() : step.node.kind.perform(x, marks: step.marks) }
        switch step.node.kind {
        case .scatter: copies += try Profiler.zone("scatter") { try x.scattered() }
        case .copy: copies += try Profiler.zone("scatter") { try x.copied() }
        default:
          if !copies.isEmpty, note == nil, step.node.kind.movesMesh { note = "Copies stay where they were. Put this before what sets them." }
        }
        // How a broken shape shaded before says nothing about another one.
        if mesh.columns[PolyMesh.shading] != nil, step.node.kind.movesMesh, step.node.kind != .fracture, step.node.kind != .merge,
           mesh.positions != before.mesh.positions || mesh.corners != before.mesh.corners { mesh.columns[PolyMesh.shading] = nil }
        if step.marks.contains("faces") { mesh.groups[step.node.mark("faces")] = mesh.newFaces(since: before.mesh) }
        var values = brought
        if step.node.kind.definition.group == .values, case .text(let name)? = step.node.kind == .transfer ? nil : step.node.value("into") {
          values["values"] = mesh.columns[name].flatMap { $0.range }
        }
        let time = (ContinuousClock.now - clock).components
        let report = StepReport(points: mesh.pointCount, faces: mesh.faceCount, seconds: Double(time.seconds) + Double(time.attoseconds) * 1e-18,
                                picks: found, values: values, note: note)
        reports[step.node.id] = report
        // The last one is checked before anyone gets it.
        if step.node.id == last { try mesh.check() }
        keep(numbers[step.node.id]!, mesh, copies, report)
        if waiting[step.node.id] != nil { results[step.node.id] = (mesh, copies) }
      } catch let fault as GeometryFault {
        throw StepFault(at, fault)
      }
    }
    var result = take(last)
    if let shown {
      do {
        if end.kind == .group { result.mesh.groups[Self.picked] = try picking(shown, result.mesh, for: end).0 } else { result.mesh.columns[Self.mask] = try masking(shown, result.mesh) }
      } catch let fault as GeometryFault {
        throw StepFault(at, fault)
      }
    }
    return GeometryResult(mesh: result.mesh, copies: result.copies, steps: reports, worked: needed.count)
  }

  private struct Step {
    let node: GeometryNode
    /// Where its mesh comes from; nil for a source.
    let main: String?
    /// The other lines that come in, by their sockets.
    let meshes: [String: String]
    let picks, masks: [String: Side]
    let marks: [String]
  }

  /// What works for a step from beside the line: on the mesh that comes in there, whatever else it works for.
  private indirect enum Side {
    case made(GeometryNode, picks: [String: Side], masks: [String: Side])
    /// A group that a step further up has left on the mesh.
    case marked(String, by: GeometryNode)
    /// Something wired that is switched off, and so made nothing.
    case nothing
  }

  /// The graph as the work goes through it: without what is switched off.
  private struct Wires {
    let nodes: [String: GeometryNode]
    private let into: [WiredPort: WiredPort]
    private let outs: [WiredPort: WiredPort]

    init(_ graph: GeometryGraph) {
      nodes = Dictionary(graph.nodes.map { ($0.id, $0) }) { a, _ in a }
      into = Dictionary(graph.wires.map { ($0.to, $0.from) }) { a, _ in a }
      outs = Dictionary(graph.wires.map { ($0.from, $0.to) }) { a, _ in a }
    }

    /// Where the mesh that enters a socket was last changed.
    private func source(_ port: WiredPort) throws -> GeometryNode? {
      var port = port, seen = 0
      while let node = into[port].flatMap({ nodes[$0.node] }) {
        guard node.isOff, !node.kind.isSource else { return node }
        seen += 1
        guard seen <= nodes.count else { throw WiredError("The wires go in a circle.") }
        port = WiredPort(node.id, "mesh")
        if into[port] == nil { throw StepFault(node, GeometryFault("Nothing leads into it.")) }
      }
      return nil
    }

    /// The object that a wire brings to be copied: only one of the scene can be.
    func copied(_ node: GeometryNode, _ setting: String) throws -> String? {
      guard let from = try source(WiredPort(node.id, setting)) else { return nil }
      guard from.kind == .other, case .text(let name) = from.value("with") else { throw GeometryFault("Only an Other Object can be copied.") }
      return name
    }

    /// A step with the names of what wires bring it to copy among its settings.
    func named(_ node: GeometryNode) throws -> GeometryNode {
      var settings = node.settings
      for setting in node.kind.others { if let name = try copied(node, setting) { settings[setting] = .text(name) } }
      return GeometryNode(id: node.id, kind: node.kind, settings: settings, name: node.name, position: node.position)
    }

    /// The node works for a step and has no place in the line.
    private func isBeside(_ node: GeometryNode) -> Bool {
      node.kind == .group || node.kind.definition.group == .values && into[WiredPort(node.id, "mesh")] == nil
    }

    /// The step that a node beside the line works for in the end.
    private func user(of node: GeometryNode) throws -> GeometryNode {
      var user = node, seen = 0
      while isBeside(user) {
        seen += 1
        guard seen <= nodes.count else { throw WiredError("The wires go in a circle.") }
        guard let output = user.kind.definition.outputs.first(where: { $0.cargo != .mesh }), let next = outs[WiredPort(user.id, output.name)].flatMap({ nodes[$0.node] }) else {
          throw StepFault(user, GeometryFault(user.kind == .group ? "It picks for no step yet. Wire it to an Only." : "It works for no step yet. Wire it to a Mask, or put it into the line."))
        }
        user = next
      }
      return user
    }

    func beside(_ node: GeometryNode) throws -> Side? {
      guard isBeside(node) else { return nil }
      var path = [String]()
      return try side(node, &path)
    }

    /// The steps from the sources to a node, every one after those it takes from.
    func steps(to end: GeometryNode) throws -> [Step] {
      var steps = [Step](), done: Set<String> = [], path = [String]()
      func visit(_ node: GeometryNode) throws {
        guard !done.contains(node.id) else { return }
        guard !path.contains(node.id) else { throw WiredError("The wires go in a circle.") }
        path.append(node.id)
        var main: String?, meshes = [String: String]()
        for socket in node.kind.definition.inputs where socket.cargo == .mesh && !(node.kind.copies && socket.name != "mesh") {
          let from = try source(WiredPort(node.id, socket.name))
          if socket.name == "mesh" {
            guard let from else { throw StepFault(node, GeometryFault("Nothing leads into it.")) }
            main = from.id
          } else if let from { meshes[socket.name] = from.id }
          if let from { try visit(from) }
        }
        let (picks, masks) = try sides(node, &path)
        path.removeLast()
        done.insert(node.id)
        let marks = node.kind.definition.outputs.filter { $0.cargo == .pick && outs[WiredPort(node.id, $0.name)] != nil }.map(\.name)
        steps.append(Step(node: node, main: main, meshes: meshes, picks: picks, masks: masks, marks: marks))
      }
      var end = end
      if isBeside(end) {
        let user = try user(of: end)
        guard let from = try source(WiredPort(user.id, "mesh")) else { throw StepFault(user, GeometryFault("Nothing leads into it.")) }
        end = from
      } else if end.kind == .output || end.isOff && !end.kind.isSource {
        guard let from = try source(WiredPort(end.id, "mesh")) else { throw StepFault(end, GeometryFault("Nothing leads into it.")) }
        end = from
      }
      try visit(end)
      return steps
    }

    private func sides(_ node: GeometryNode, _ path: inout [String]) throws -> (picks: [String: Side], masks: [String: Side]) {
      var picks = [String: Side](), masks = [String: Side]()
      for socket in node.kind.definition.inputs where socket.cargo != .mesh {
        guard let port = into[WiredPort(node.id, socket.name)], let from = nodes[port.node] else { continue }
        if socket.cargo == .values {
          if !from.isOff { masks[socket.name] = try side(from, &path) }
        } else if from.kind == .group {
          if !from.isOff { picks[socket.name] = try side(from, &path) }
        } else {
          picks[socket.name] = from.isOff ? .nothing : .marked(from.mark(port.socket), by: from)
        }
      }
      return (picks, masks)
    }
    private func side(_ node: GeometryNode, _ path: inout [String]) throws -> Side {
      guard !path.contains(node.id) else { throw WiredError("The wires go in a circle.") }
      path.append(node.id)
      defer { path.removeLast() }
      let (picks, masks) = try sides(node, &path)
      return .made(node, picks: picks, masks: masks)
    }
  }

  private func number(_ key: Key) -> Int {
    store.withLock { store in
      if let number = store.numbers[key] { return number }
      // A long drag makes many keys; without their results they are worth nothing.
      if store.numbers.count > 20_000 { store.numbers = store.numbers.filter { store.kept[$0.value] != nil } }
      defer { store.next += 1 }
      store.numbers[key] = store.next
      return store.next
    }
  }

  private func recall(_ number: Int) -> Kept? {
    store.withLock { store in
      store.clock += 1
      store.kept[number]?.used = store.clock
      return store.kept[number]
    }
  }

  private func keep(_ number: Int, _ mesh: PolyMesh, _ copies: [PlacedCopies], _ report: StepReport) {
    let bytes = mesh.bytes + copies.reduce(0) { $0 + 32 * $1.places.count }
    guard bytes <= mostBytes else { return }
    store.withLock { store in
      store.clock += 1
      if let old = store.kept[number] { store.bytes -= old.bytes }
      store.kept[number] = Kept(mesh: mesh, copies: copies, report: report, bytes: bytes, used: store.clock)
      store.bytes += bytes
      while store.bytes > mostBytes, let oldest = store.kept.min(by: { $0.value.used < $1.value.used }) {
        store.bytes -= oldest.value.bytes
        store.kept[oldest.key] = nil
      }
    }
  }
}

extension OperationKind {
  /// Changes where the mesh is, or what it is made of; not only what is written on it.
  var movesMesh: Bool { definition.group != .uv && definition.group != .values }

  /// Throws when it has to do with a curve and needs a surface.
  func checkCurves(_ x: OperationInput) throws {
    if isStep, x.mesh.isCurve, !takesCurves, !keepsCurves {
      throw GeometryFault("This is still a curve. Put Sweep, Revolve, Loft or Fill before it.")
    }
    if x.other?.isCurve == true, ![.merge, .sweep, .loft, .quads, .other].contains(self) {
      throw GeometryFault("The other object is only a curve, without a surface.", isOther: true)
    }
  }

  /// The work of one step. `object` is the caller's: it has the mesh.
  func perform(_ x: OperationInput, marks: [String] = []) throws -> PolyMesh {
    switch self {
    case .cube: try PolyMesh.cube(x)
    case .sphere: try PolyMesh.sphere(x)
    case .cylinder: try PolyMesh.cylinder(x)
    case .torus: try PolyMesh.torus(x)
    case .grid: try PolyMesh.grid(x)
    case .curve: try PolyMesh.curve(x)
    case .subdivide: try x.mesh.subdivided(x, creases: x.picks["creases"])
    case .smooth: try x.mesh.smoothed(x)
    case .normals: x.mesh.sharpened(x)
    case .flip: x.mesh.flipped()
    case .extrude: try x.mesh.extruded(x)
    case .inset: try x.mesh.inset(x)
    case .bridge: try x.mesh.bridged(x)
    case .bevel: try x.mesh.beveled(x)
    case .loopCut: try x.mesh.loopCut(x)
    case .slide: try x.mesh.slid(x)
    case .fill: try x.mesh.filled(x)
    case .weld: try x.mesh.welded(x)
    case .dissolve: try x.mesh.dissolved(x)
    case .delete: try x.mesh.deleted(x)
    case .transform: try x.mesh.transformed(x)
    case .twist: try x.mesh.twisted(x)
    case .bend: try x.mesh.bent(x)
    case .taper: try x.mesh.tapered(x)
    case .lattice: try x.mesh.inLattice(x)
    case .noise: try x.mesh.roughened(x)
    case .mirror: try x.mesh.mirrored(x)
    case .array: try x.mesh.arrayed(x)
    case .other: x.other ?? x.mesh
    case .union: try x.mesh.combined(x, .union, marks: marks)
    case .subtract: try x.mesh.combined(x, .subtract, marks: marks)
    case .intersect: try x.mesh.combined(x, .intersect, marks: marks)
    case .blend: try x.mesh.blended(x)
    case .merge: try x.mesh.merged(x)
    case .clip: try x.mesh.clipped(x)
    case .sweep: try x.mesh.swept(x)
    case .revolve: try x.mesh.revolved(x)
    case .loft: try x.mesh.lofted(x)
    case .reduce: try x.mesh.reduced(x)
    case .remesh: try x.mesh.remeshed(x)
    case .shell: try x.mesh.shelled(x)
    case .quads: try x.mesh.inQuads(x)
    case .triangles: try x.mesh.inTriangles(x)
    case .fracture: try x.mesh.fractured(x, marks: marks)
    case .unwrap: try x.mesh.unwrapped(x)
    case .project: try x.mesh.projected(x)
    case .expression, .measure, .transfer: try x.mesh.withValues(x)
    case .object, .group, .output, .scatter, .copy: x.mesh
    }
  }
}

extension GeometryNode {
  /// The name of the group that holds what one of its outputs gives.
  public func mark(_ output: String) -> String { "\(id).\(output)" }
}

extension PolyColumn {
  /// The least and the most of a column of numbers that has any.
  public var range: ClosedRange<Float>? {
    guard kind == .number, let first = values.first else { return nil }
    var low = first, high = first
    for value in values { low = min(low, value); high = max(high, value) }
    return low...high
  }
}
