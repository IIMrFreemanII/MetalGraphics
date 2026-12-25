import Foundation
import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd

/// What is done to an object's mesh, step by step, and what it starts from. The object's `mesh` is what comes out.
public struct ObjectOperations: Codable, Equatable, Sendable {
  public enum Start: Equatable, Sendable {
    case shape(SceneShape)
    case mesh(SceneMesh)
  }
  public var graph: GeometryGraph
  public internal(set) var start: Start

  private enum Key: String, CodingKey { case graph, shape, mesh }

  public init(_ graph: GeometryGraph, start: Start) {
    self.graph = graph
    self.start = start
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    graph = try values.decode(GeometryGraph.self, forKey: .graph)
    if let mesh = try values.decodeIfPresent(SceneMesh.self, forKey: .mesh) {
      start = .mesh(mesh)
    } else {
      start = .shape(try values.decode(SceneShape.self, forKey: .shape))
    }
    try validate()
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(graph, forKey: .graph)
    switch start {
    case .shape(let shape): try values.encode(shape, forKey: .shape)
    case .mesh(let mesh): try values.encode(mesh, forKey: .mesh)
    }
  }

  func validate() throws {
    try graph.validate()
    switch start {
    case .shape(let shape): if shape == .mesh { throw StudioError.invalid("Operations have nothing to start from.") }
    case .mesh(let mesh): try mesh.validate()
    }
  }

  /// Nothing is done to the object's own mesh: it is shown as it is.
  public var isIdle: Bool {
    let rows = graph.rows
    return rows.first?.kind == .object && rows.dropFirst().allSatisfy(\.isOff)
  }
}

extension SceneObject {
  /// The mesh before its operations, or the only one it has. Nil for a plain shape.
  public var startMesh: SceneMesh? {
    guard let operations else { return mesh }
    if case .mesh(let mesh) = operations.start { return mesh }
    return nil
  }

  /// Why this object cannot have operations, in a sentence, or nil when it can.
  public var refusesOperations: String? {
    if effect != nil { return "An effect has no mesh to work on." }
    if assembly != nil { return "\(name) is made of parts. Bake it first." }
    if rig != nil || generator?.animated == true || generator?.secondary != nil || generator?.props != nil { return "\(name) moves by joints. Bake it first." }
    if clip != nil { return "\(name) is played from a track. Freeze the track first." }
    if generator?.study != nil { return "\(name) shows a study. Set it back to Surface first." }
    if startMesh?.copies != nil { return "\(name) is one mesh shown many times. Bake it first." }
    return nil
  }

  /// Gives the object operations, or takes them away: then its mesh is what it was before them.
  public mutating func setOperations(_ graph: GeometryGraph?) throws {
    guard let graph else {
      if let operations { show(operations.start) }
      operations = nil
      return
    }
    if let refusal = refusesOperations { throw StudioError.invalid(refusal) }
    if operations != nil { operations?.graph = graph } else { operations = ObjectOperations(graph, start: mesh.map { .mesh($0) } ?? .shape(shape)) }
  }

  /// Puts another mesh under the operations, or in place of the only one. `workOut` shows what comes of it.
  public mutating func setStart(_ mesh: SceneMesh) {
    if operations != nil { operations?.start = .mesh(mesh) } else { show(.mesh(mesh)) }
  }

  /// Takes over what another state of this object is made of: its shape, mesh, generator and operations.
  public mutating func takeGeometry(of other: SceneObject) {
    (shape, mesh, generator, operations) = (other.shape, other.mesh, other.generator, other.operations)
  }

  /// Keeps the mesh that came out and forgets how.
  public mutating func bakeOperations() { operations = nil }

  /// Works the operations out and shows the result. Takes its time: not on the main thread. On an error the object stays as it was.
  /// Returns nil when there is nothing to do.
  @discardableResult public mutating func workOut(_ cook: GeometryCook = .shared,
                                                  goOn: @escaping () throws -> Void = { try Task.checkCancellation() },
                                                  onStep: (_ node: String, _ place: Int, _ count: Int) -> Void = { _, _, _ in }) throws -> GeometryResult? {
    guard let operations else { return nil }
    guard !operations.isIdle else {
      show(operations.start)
      return nil
    }
    let result = try self.result(cook, goOn: goOn, onStep: onStep)
    guard !result.mesh.isEmpty else { throw GeometryFault("Nothing is left of the shape.") }
    show(.mesh(try SceneMesh(result.mesh)))
    return result
  }

  /// What the operations give, or one of them, without a change to the object.
  public func result(_ cook: GeometryCook = .shared, at node: String? = nil,
                     goOn: @escaping () throws -> Void = { try Task.checkCancellation() },
                     onStep: (_ node: String, _ place: Int, _ count: Int) -> Void = { _, _, _ in }) throws -> GeometryResult {
    guard let operations else { throw GeometryFault("\(name) has no operations.") }
    return try cook.cook(operations.graph, startKey: startKey, at: node, goOn: goOn, onStep: onStep, start: startGeometry)
  }

  /// Says which start this is: a mesh keeps its id as long as it stays the same.
  private var startKey: String {
    switch operations?.start {
    case .mesh(let mesh): mesh.id.uuidString
    case .shape(let shape): shape.rawValue
    case nil: ""
    }
  }

  private func startGeometry() throws -> PolyMesh {
    switch operations?.start {
    case .shape(.cube): return try .made(.cube)
    case .shape(.sphere): return try .made(.sphere)
    case .shape(.plane): return try .made(.grid)
    case .mesh(let mesh):
      // A recipe's surface knows its points, groups and values; a mesh only its triangles.
      if let generator, let model = try? generator.definition.geometry.model(overrides: generator.overrides) { return PolyMesh(model) }
      return PolyMesh(DrawnMesh(positions: mesh.positions, normals: mesh.normals, uv: mesh.uv, indices: mesh.indices, inner: mesh.inner))
    case .shape(.mesh), nil: throw GeometryFault("There is no mesh to start from.")
    }
  }

  private mutating func show(_ start: ObjectOperations.Start) {
    switch start {
    case .shape(let shape): (self.shape, mesh) = (shape, nil)
    case .mesh(let mesh): (shape, self.mesh) = (.mesh, mesh)
    }
  }
}

extension Geometry {
  /// The surface that `mesh` draws, when it draws just that.
  fileprivate func model(overrides: [String: Double]) throws -> SurfaceModel? {
    guard deformation == nil, copies == nil, recipe != nil || surface?.primitives.isEmpty == false else { return nil }
    return try buildModel(overrides: overrides)
  }
}

extension SceneMesh {
  /// The triangles that draw the faces of `mesh`.
  public init(_ mesh: PolyMesh) throws {
    let drawn = mesh.drawn()
    try self.init(positions: drawn.positions, normals: drawn.normals, uv: drawn.uv, indices: drawn.indices, inner: drawn.inner)
  }
}

extension PolyMesh {
  /// Values, groups and identities keep their names. Points that a crease has split are one again, and the edge shows.
  public init(_ model: SurfaceModel) {
    let faces = model.surface.primitives, data = model.data
    var corners = [Int32](), starts: [Int32] = [0]
    for face in faces {
      corners += face.map(Int32.init)
      starts.append(Int32(corners.count))
    }
    let before = PolyMesh(positions: model.surface.points, corners: corners, starts: starts)
    let (mesh, from) = PolyMesh.joined(model.surface.points, corners: corners, starts: starts, pointIDs: data.pointIDs, faceIDs: data.faceIDs)
    self = mesh
    let old = PolyTopology(before), new = PolyTopology(mesh)
    // The first of the old points at each new one.
    var point = [Int](repeating: -1, count: pointCount)
    for (c, p) in self.corners.enumerated() where point[Int(p)] < 0 || Int(corners[from[c]]) < point[Int(p)] { point[Int(p)] = Int(corners[from[c]]) }
    for p in point.indices where point[p] < 0 { point[p] = data.pointIDs.firstIndex(of: pointIDs[p]) ?? 0 }
    for (name, values) in data.scalars { columns[name] = PolyColumn(.point, .number, point.map { values[$0] }) }
    for (name, values) in data.vectors ?? [:] { columns[name] = PolyColumn(.point, .vector, point.flatMap { [values[$0].x, values[$0].y, values[$0].z] }) }
    for (name, ids) in data.groups {
      let members = Set(ids)
      groups[name] = PolyPick(.point, point.map { members.contains(data.pointIDs[$0]) })
    }
    if let uv = data.cornerUV {
      let flat = uv.flatMap { $0 }
      columns[Self.uv] = PolyColumn(.corner, .pair, from.flatMap { [flat[$0].x, flat[$0].y] })
    }
    var edge = [Int](repeating: 0, count: new.edges.count), hard = [Float](repeating: 0, count: new.edges.count)
    for c in from.indices.reversed() { edge[Int(new.edgeOf[c])] = Int(old.edgeOf[from[c]]) }
    for c in from.indices where new.twin[c] >= 0 && old.twin[from[c]] < 0 { hard[Int(new.edgeOf[c])] = 1 }
    columns[Self.hard] = PolyColumn(.edge, .number, hard)
    for (name, channel) in data.channels ?? [:] {
      switch channel.domain {
      case .point: columns[name] = PolyColumn(.point, .number, point.map { channel.values[$0] })
      case .edge: columns[name] = PolyColumn(.edge, .number, edge.map { channel.values[$0] })
      case .corner: columns[name] = PolyColumn(.corner, .number, from.map { channel.values[$0] })
      case .face: columns[name] = PolyColumn(.face, .number, (0..<faceCount).map { channel.values[Int(old.faceOf[from[face($0).lowerBound]])] })
      }
    }
  }
}
