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
  private struct Key: Hashable {
    let id: String, kind: OperationKind
    let settings: [String: WiredValue]
    let start: String
    let mesh: Int
    let picks: [String: [String: WiredValue]]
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

  /// The mesh that reaches Output, or the one that `node` gives. `start` is the object's own mesh and `startKey` says which one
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
    let steps = try way(in: graph, to: node)
    // Numbers first, from the start on; then only what comes after the last result that is still there.
    var numbers = [Int](), before = 0, others = [String: Result<OtherMesh, any Error>]()
    var models = [String: Result<[String: CopyModel], any Error>]()
    for step in steps {
      var start = step.node.kind == .object ? startKey : ""
      if step.node.kind.copies {
        let found = Result {
          var all = [String: CopyModel]()
          for setting in step.node.kind.others {
            guard case .text(let name) = step.node.value(setting), !name.isEmpty else { continue }
            all[setting] = try model(name)
          }
          return all
        }
        models[step.node.id] = found
        start = (try? found.get()).map { all in "\(frame.key) " + step.node.kind.others.map { all[$0]?.key ?? "" }.joined(separator: ";") } ?? "?"
      } else if step.node.kind.usesOther, case .text(let name) = step.node.value("with") {
        let found = Result {
          guard !name.isEmpty else { throw GeometryFault("Choose the other object.") }
          return try other(name)
        }
        others[step.node.id] = found
        start = (try? found.get().key) ?? "?"
      }
      let picks = Dictionary(uniqueKeysWithValues: step.picks.map { ($0.key, $0.value.settings) })
      let key = Key(id: step.node.id, kind: step.node.kind, settings: step.node.settings,
                    start: start, mesh: before, picks: picks)
      before = number(key)
      numbers.append(before)
    }
    var reports = [String: StepReport](), first = 0, mesh = PolyMesh(points: [], faces: []), copies = [PlacedCopies]()
    for i in steps.indices {
      guard let kept = recall(numbers[i]) else { continue }
      reports[steps[i].node.id] = kept.report
      (mesh, copies, first) = (kept.mesh, kept.copies, i + 1)
    }
    let worked = steps.count - first
    for i in first..<steps.count {
      try goOn()
      let step = steps[i], clock = ContinuousClock.now
      onStep(step.node.id, i, steps.count)
      // Who is to blame: the step, or a group that picks for it.
      var at = step.node
      do {
        var picks = [String: PolyPick](), found = [String: PickReport]()
        for (socket, group) in step.picks.sorted(by: { $0.key < $1.key }) {
          at = group
          let (pick, report) = try mesh.picked(by: OperationInput(group, mesh, goOn: goOn))
          picks[socket] = pick
          found[socket] = report
        }
        at = step.node
        var note: String?
        let input = OperationInput(step.node, mesh, picks: picks, other: try others[step.node.id]?.get().mesh(),
                                   models: try models[step.node.id]?.get() ?? [:], frame: frame, goOn: goOn, note: { note = $0 })
        mesh = try Profiler.zone("geometry step") { try step.node.kind == .object ? start() : step.node.kind.perform(input) }
        switch step.node.kind {
        case .scatter: copies += try Profiler.zone("scatter") { try input.scattered() }
        case .copy: copies += try Profiler.zone("scatter") { try input.copied() }
        default:
          if step.node.kind.isSource { copies = [] }
          if !copies.isEmpty, note == nil, step.node.kind.definition.group != .uv { note = "Copies stay where they were. Put this before what sets them." }
        }
        let time = (ContinuousClock.now - clock).components
        let report = StepReport(points: mesh.pointCount, faces: mesh.faceCount, seconds: Double(time.seconds) + Double(time.attoseconds) * 1e-18, picks: found, note: note)
        reports[step.node.id] = report
        // The last one is checked before anyone gets it.
        if i == steps.count - 1 { try mesh.check() }
        keep(numbers[i], mesh, copies, report)
      } catch let fault as GeometryFault {
        throw StepFault(at, fault)
      }
    }
    return GeometryResult(mesh: mesh, copies: copies, steps: reports, worked: worked)
  }

  private struct Step {
    let node: GeometryNode
    let picks: [String: GeometryNode]
  }

  /// The steps from the source to a node, or to Output, without those that are switched off.
  private func way(in graph: GeometryGraph, to node: String?) throws -> [Step] {
    guard let end = node.map({ graph.node($0) }) ?? graph.nodes.first(where: { $0.kind == .output }) else {
      throw WiredError(node.map { "There is no node \"\($0)\"." } ?? "The operations have no Output.")
    }
    guard end.kind != .group else { throw WiredError("A Group gives a pick, not a mesh.") }
    var steps = [Step](), current = end, seen: Set<String> = []
    while true {
      guard seen.insert(current.id).inserted else { throw WiredError("The wires go in a circle.") }
      if current.kind != .output, !current.isOff || current.kind.isSource {
        var picks = [String: GeometryNode]()
        for socket in current.kind.definition.inputs where socket.cargo == .pick {
          if let from = graph.source(of: current.id, socket.name).flatMap({ graph.node($0.node) }), !from.isOff { picks[socket.name] = from }
        }
        steps.append(Step(node: current, picks: picks))
      }
      guard !current.kind.isSource else { break }
      guard let from = graph.source(of: current.id, "mesh").flatMap({ graph.node($0.node) }) else {
        throw StepFault(current, GeometryFault("Nothing leads into it."))
      }
      current = from
    }
    return steps.reversed()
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
  /// The work of one step. `object` is the caller's: it has the mesh.
  func perform(_ x: OperationInput) throws -> PolyMesh {
    switch self {
    case .cube: try PolyMesh.cube(x)
    case .sphere: try PolyMesh.sphere(x)
    case .cylinder: try PolyMesh.cylinder(x)
    case .torus: try PolyMesh.torus(x)
    case .grid: try PolyMesh.grid(x)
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
    case .union: try x.mesh.combined(x, .union)
    case .subtract: try x.mesh.combined(x, .subtract)
    case .intersect: try x.mesh.combined(x, .intersect)
    case .blend: try x.mesh.blended(x)
    case .merge: try x.mesh.merged(x)
    case .clip: try x.mesh.clipped(x)
    case .unwrap: try x.mesh.unwrapped(x)
    case .project: try x.mesh.projected(x)
    case .object, .group, .output, .scatter, .copy: x.mesh
    }
  }
}
