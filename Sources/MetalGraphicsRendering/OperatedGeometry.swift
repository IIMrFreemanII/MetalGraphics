import Foundation
import MetalGraphicsGeometry
import MetalGraphicsNodes
import Synchronization
import simd

// What a recipe's `operations` come to: the same graph as an object's list, worked out by the same `GeometryCook`.

extension MeshOperation {
  public var kind: OperationKind {
    guard let kind = OperationKind(rawValue: rawValue) else { preconditionFailure("There is no operation \(rawValue)") }
    return kind
  }
}

extension OperatedGeometry {
  /// The shapes that take part, without what is done to them here.
  private var shapes: [Geometry] { base + steps.flatMap(\.with) }

  func laid() throws -> OperatedGeometry {
    var next = self
    next.base = try base.map { try $0.laid() }
    next.steps = try steps.map { MeshStep($0.operation, $0.settings, with: try $0.with.first?.laid(), only: $0.only, mask: $0.mask) }
    return next
  }

  /// Everything that can be turned, of the shapes and of the steps. Throws what is wrong with the steps, their sliders at either end too.
  func dimensions() throws -> [Dimension] {
    guard base.count <= 1, steps.count <= 100 else { throw GeometryInputError.topology }
    var all = try shapes.flatMap { try $0.parameters() }
    for step in steps {
      for setting in step.settings.keys.sorted() { all += step.settings[setting]!.dimensions }
      if case .rule(let rule) = step.only { for setting in rule.keys.sorted() { all += rule[setting]!.dimensions } }
    }
    _ = try graph([:])
    for end in [\Dimension.minimum, \.maximum] {
      _ = try graph(Dictionary(all.compactMap { d in d.name.map { ($0, d[keyPath: end]) } }) { a, _ in a })
    }
    return all
  }

  /// The steps as the list of an object. Its other shapes are called by the place of their step.
  func graph(_ values: [String: Double]) throws -> GeometryGraph {
    var steps = steps[...], graph: GeometryGraph
    if base.isEmpty {
      guard let first = steps.popFirst(), first.operation.kind.isSource else { throw WiredError("The operations have nothing to start from.") }
      graph = .list(from: first.operation.kind)
      try graph.set(first, on: first.operation.rawValue, nil, values)
    } else {
      graph = .list()
    }
    /// The last pick that a step gives.
    var made: WiredPort?
    for (i, step) in zip(steps.indices, steps) {
      let kind = step.operation.kind, title = kind.definition.title
      let id = try graph.insert(kind)
      try graph.set(step, on: id, step.with.isEmpty ? nil : "\(i)", values)
      if step.with.isEmpty, graph.node(id)?.asks.isEmpty == false { throw WiredError("\"\(title)\" needs another shape: with: Geometry { … }.") }
      if !step.with.isEmpty, !kind.usesOther { throw WiredError("\"\(title)\" takes no other shape.") }
      if let only = step.only {
        guard let socket = kind.definition.inputs.first(where: { $0.cargo == .pick }) else { throw WiredError("\"\(title)\" works on everything.") }
        switch only {
        case .made:
          guard let made else { throw WiredError("No step before \"\(title)\" makes something that it could work on.") }
          try graph.connect(made, WiredPort(id, socket.name))
        case .rule(let rule):
          let group = try graph.add(.group)
          try graph.set(rule, on: group, values)
          try graph.connect(WiredPort(group, "pick"), WiredPort(id, socket.name))
        }
      }
      if let mask = step.mask {
        guard kind.definition.inputs.contains(where: { $0.name == "mask" }) else { throw WiredError("\"\(title)\" takes no mask.") }
        let line = try graph.add(.expression)
        try graph.set(line, "formula", .text(mask))
        try graph.connect(WiredPort(line, "values"), WiredPort(id, "mask"))
      }
      if let gives = kind.definition.outputs.first(where: { $0.cargo == .pick }) { made = WiredPort(id, gives.name) }
    }
    return graph
  }

  /// Solids that a recipe puts together are put together again by the exact operations: what is drawn of them has seams that a step could not
  /// go over. Not where a rounding lies between them, which only the drawn ones have.
  fileprivate var whole: OperatedGeometry {
    guard let solids = base.first, solids.steps.count > 1, solids.deformation == nil, solids.steps.allSatisfy({ $0.fillet == nil }) else { return self }
    let parts = solids.steps.enumerated().map { i, solid in
      (solid.operation, Geometry { Extrude(solid.profile, height: solid.height, bevel: solid.bevel, rounded: solid.rounded, at: solid.center) })
    }
    return OperatedGeometry(base: [parts[0].1], steps: parts.dropFirst().map { MeshStep($0, with: $1) } + steps)
  }

  func worked(_ values: [String: Double], _ cook: GeometryCook = .shared) throws -> GeometryResult {
    let all = whole
    func key(_ shape: Geometry) throws -> String { try ShapeNames.shared.name(of: shape, values) }
    let start = try all.base.first.map(key) ?? ""
    return try cook.cook(all.graph(values), startKey: start, other: { place in
      guard let i = Int(place), all.steps.indices.contains(i), let shape = all.steps[i].with.first else { throw GeometryFault("There is no other shape.") }
      return OtherMesh(key: try key(shape)) { try shape.polyMesh(overrides: values, knowsAll: false) }
    }) { try all.base[0].polyMesh(overrides: values, knowsAll: false) }
  }
}

extension MeshStep {
  fileprivate init(_ operation: BooleanOperation, with other: Geometry) {
    self.init([.union: MeshOperation.union, .subtract: .subtract, .intersect: .intersect][operation]!, with: other)
  }
}

extension MeshValue {
  var dimensions: [Dimension] {
    switch self {
    case .number(let one): [one]
    case .list(let all): all
    case .text, .flag: []
    }
  }
}

extension GeometryGraph {
  fileprivate mutating func set(_ settings: [String: MeshValue], on id: String, _ values: [String: Double]) throws {
    guard let node = node(id) else { return }
    for (name, value) in settings.sorted(by: { $0.key < $1.key }) {
      let setting = try node.kind.definition.setting(name)
      try set(id, name, value.wired(for: setting, values))
    }
  }

  /// `other` is what the step's other shape is called.
  fileprivate mutating func set(_ step: MeshStep, on id: String, _ other: String?, _ values: [String: Double]) throws {
    if let own = step.operation.kind.others.first(where: { step.settings[$0] != nil }) {
      throw WiredError("The other shape of \"\(step.operation.kind.definition.title)\" is no setting \"\(own)\": write with: Geometry { … }.")
    }
    try set(step.settings, on: id, values)
    guard let other, let setting = step.operation.kind.others.first else { return }
    try set(id, setting, .text(other))
    // What another shape is given for.
    if step.operation == .sweep, step.settings["profile"] == nil { try set(id, "profile", .text("own")) }
    if step.operation == .measure, step.settings["what"] == nil { try set(id, "what", .text("distance")) }
  }
}

extension MeshValue {
  fileprivate func wired(for setting: WiredSetting, _ values: [String: Double]) -> WiredValue {
    // A slider has no steps, so where a setting counts it goes to the next whole number.
    let counts = switch setting.kind { case .whole, .counts: true; default: false }
    func number(_ d: Dimension) -> Double {
      let value = d.name.flatMap { values[$0] } ?? d.value
      return counts && d.name != nil ? value.rounded() : value
    }
    switch self {
    case .number(let one): return .number(number(one))
    case .text(let text): return .text(text)
    case .flag(let flag): return .flag(flag)
    case .list(let all):
      if all.count == 3, case .vector = setting.kind { return .vector(SIMD3(number(all[0]), number(all[1]), number(all[2]))) }
      if all.count == 3, case .counts = setting.kind { return .vector(SIMD3(number(all[0]), number(all[1]), number(all[2]))) }
      return .numbers(all.map(number))
    }
  }
}

/// A name for every shape that a recipe's operations start from: the same shape in the same sizes has the same name, so that a slider of a
/// later step does not make it again.
private final class ShapeNames: Sendable {
  static let shared = ShapeNames()
  private struct Known {
    let shape: Geometry
    let values: [String: Double]
    let name: String
  }
  private let known = Mutex<[Known]>([])

  func name(of shape: Geometry, _ values: [String: Double]) throws -> String {
    let own = Set(try shape.parameters().compactMap(\.name)), values = values.filter { own.contains($0.key) }
    return known.withLock { known in
      if let i = known.firstIndex(where: { $0.values == values && $0.shape == shape }) {
        known.append(known.remove(at: i))
      } else {
        known.append(Known(shape: shape, values: values, name: UUID().uuidString))
        // Enough for every shape of a large recipe, without holding on to large surfaces.
        var points = 0
        let last = known.lastIndex { points += $0.shape.surface?.points.count ?? 0; return points > 2_000_000 } ?? -1
        known.removeFirst(min(max(last + 1, known.count - 512), known.count - 1))
      }
      return known.last!.name
    }
  }
}

extension Geometry {
  /// The faces of what this recipe makes, whole, with its groups and values, after its operations. Takes its time with those: not on the main thread.
  public func polyMesh(overrides: [String: Double] = [:]) throws -> PolyMesh { try polyMesh(overrides: overrides, knowsAll: true) }

  /// Without `knowsAll` there may be values of other shapes among them.
  fileprivate func polyMesh(overrides: [String: Double], knowsAll: Bool) throws -> PolyMesh {
    var values = overrides
    if knowsAll { _ = try parameters(values) } else {
      let own = Set(try parameters().compactMap(\.name))
      values = values.filter { own.contains($0.key) }
    }
    if let made = try faces(overrides: values) { return made }
    let mesh = try mesh(overrides: values)
    return PolyMesh(DrawnMesh(positions: mesh.positions, normals: mesh.normals, uv: mesh.uv, indices: mesh.indices, inner: mesh.inner))
  }

  /// What the operations give, before the shape is deformed or copied.
  func operatedFaces(_ overrides: [String: Double], asSurface: Bool = false) throws -> PolyMesh {
    guard let made = try operated?.worked(overrides).mesh, !made.isEmpty || made.isCurve else { throw GeometryFault("Nothing is left of the shape.") }
    if asSurface, made.isEmpty { throw GeometryFault("A curve alone has no surface. Make one of it: sweep, revolve or loft.") }
    return made
  }

  /// The same, as long as it takes nothing that is only drawn: nil for a deformed shape, copies, and solids with a rounding between them.
  func faces(overrides: [String: Double]) throws -> PolyMesh? {
    guard deformation == nil, copies == nil else { return nil }
    if operated != nil { return try operatedFaces(overrides) }
    if recipe != nil || surface?.primitives.isEmpty == false { return PolyMesh(try buildModel(overrides: overrides)) }
    if steps.count == 1 { return PolyMesh(try solidFaces(steps[0], overrides)) }
    guard steps.count > 1, steps.allSatisfy({ $0.fillet == nil }) else { return nil }
    return try OperatedGeometry(base: [self], steps: []).worked(overrides).mesh
  }
}

extension SurfaceModel {
  /// A recipe's surface again. Values, groups of points and identities keep their names; groups of edges and faces become values of 0 and 1.
  /// Where an edge shows, both sides get points of their own, as `geometry(creaseAngle:)` makes them.
  public init(_ mesh: PolyMesh) throws {
    guard !mesh.isEmpty else { throw GeometryFault("The mesh has no faces.") }
    let first = mesh.shadedCorners(), corners = mesh.corners
    // The first corner that shades as one at a point keeps its identity.
    var place = [Int](repeating: -1, count: corners.count), points = [Int](), ids = [UInt64](), taken = [Int](repeating: 0, count: mesh.pointCount)
    let split = PolyID.operation("split")
    for c in corners.indices {
      let one = Int(first[c]), point = Int(corners[c])
      if place[one] < 0 {
        place[one] = points.count
        points.append(point)
        ids.append(taken[point] == 0 ? mesh.pointIDs[point] : PolyID.made(by: split, from: mesh.pointIDs[point], taken[point]))
        taken[point] += 1
      }
      place[c] = place[one]
    }
    try self.init(PolygonSurface(points: points.map { mesh.positions[$0] }, primitives: (0..<mesh.faceCount).map { f in mesh.face(f).map { place[$0] } }))
    data.pointIDs = ids
    data.faceIDs = mesh.faceIDs
    data.isLoose = true
    nextPoint = (ids.max() ?? 0) &+ 1
    nextFace = (mesh.faceIDs.max() ?? 0) &+ 1
    for (name, column) in mesh.columns.sorted(by: { $0.key < $1.key }) where name != PolyMesh.hard {
      let values = column.values
      switch (column.domain, column.kind) {
      case (.corner, .pair) where name == PolyMesh.uv:
        data.cornerUV = (0..<mesh.faceCount).map { f in mesh.face(f).map { [values[2 * $0], values[2 * $0 + 1]] } }
      case (.point, .number): try set(AttributeKey<PointDomain, Float>(name), points.map { values[$0] })
      case (.point, .vector), (.point, .colour):
        try set(AttributeKey<PointDomain, SIMD3<Float>>(name), points.map { [values[3 * $0], values[3 * $0 + 1], values[3 * $0 + 2]] })
      case (.edge, .number): try setEdges(name, values, of: mesh)
      case (.face, .number): try set(AttributeKey<PrimitiveDomain, Float>(name), values)
      case (.corner, .number): try set(AttributeKey<CornerDomain, Float>(name), values)
      default: break
      }
    }
    for (name, group) in mesh.groups.sorted(by: { $0.key < $1.key }) {
      switch group.domain {
      case .point: data.groups[name] = zip(points, ids).compactMap { group.members[$0] ? $1 : nil }
      case .edge: try setEdges(name, group.members.map { $0 ? 1 : 0 }, of: mesh)
      case .face: try set(AttributeKey<PrimitiveDomain, Float>(name), group.members.map { $0 ? 1 : 0 })
      case .corner: break
      }
    }
    _ = try geometry()
  }

  /// This surface counts its edges as its faces come to them, and one that shows from both sides.
  private mutating func setEdges(_ name: String, _ values: [Float], of mesh: PolyMesh) throws {
    let topology = PolyTopology(mesh)
    var seen = Set<ModelEdge>(), all = [Float](), c = 0
    for face in surface.primitives {
      for i in face.indices {
        if seen.insert(ModelEdge(face[i], face[(i + 1) % face.count])).inserted { all.append(values[Int(topology.edgeOf[c])]) }
        c += 1
      }
    }
    try set(AttributeKey<EdgeDomain, Float>(name), all)
  }
}
