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
  public var graph: GeometryGraph { didSet { if !outside.isEmpty { forgetLost() } } }
  public internal(set) var start: Start
  /// The settings that are shown on the object itself, as sliders of its own.
  public internal(set) var outside: [OutsideSetting] = []
  /// The file these steps came from: objects with the same one share the steps.
  public var asset: OperationsAsset?
  /// What comes out is only a curve, without a surface to draw: another id for every other one. The object then keeps the mesh that it
  /// starts from, and nothing draws it. `workOut` sets it; an app sets it in a scene that it only shows, for an object that it shows
  /// up to such a step.
  public var curve: UUID?

  private enum Key: String, CodingKey { case graph, shape, mesh, outside, asset, curve }

  public init(_ graph: GeometryGraph, start: Start) {
    self.graph = graph
    self.start = start
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    graph = try values.decode(GeometryGraph.self, forKey: .graph)
    outside = try values.decodeIfPresent([OutsideSetting].self, forKey: .outside) ?? []
    asset = try values.decodeIfPresent(OperationsAsset.self, forKey: .asset)
    curve = try values.decodeIfPresent(UUID.self, forKey: .curve)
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
    if !outside.isEmpty { try values.encode(outside, forKey: .outside) }
    try values.encodeIfPresent(asset, forKey: .asset)
    try values.encodeIfPresent(curve, forKey: .curve)
    switch start {
    case .shape(let shape): try values.encode(shape, forKey: .shape)
    case .mesh(let mesh): try values.encode(mesh, forKey: .mesh)
    }
  }

  func validate() throws {
    try graph.validate()
    try checkOutside()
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
  /// Nothing leads to Output yet: there is nothing to show.
  public var isEmpty: Bool { graph.rows.isEmpty && graph.nodes.contains { $0.kind == .output } }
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
      copies = []
      return
    }
    if let refusal = refusesOperations { throw StudioError.invalid(refusal) }
    if operations != nil { operations?.graph = graph } else { operations = ObjectOperations(graph, start: mesh.map { .mesh($0) } ?? .shape(shape)) }
  }

  /// Changes the steps, what is outside of them and which file they are from; an object without operations stays without. `workOut` shows
  /// what comes of it.
  public mutating func changeOperations(_ body: (inout ObjectOperations) throws -> Void) rethrows {
    guard var steps = operations else { return }
    try body(&steps)
    operations = steps
  }

  /// Puts another mesh under the operations, or in place of the only one. `workOut` shows what comes of it.
  public mutating func setStart(_ mesh: SceneMesh) {
    if operations != nil { operations?.start = .mesh(mesh) } else { show(.mesh(mesh)) }
  }

  /// Takes over what another state of this object is made of: its shape, mesh, generator and operations.
  public mutating func takeGeometry(of other: SceneObject) {
    (shape, mesh, generator, operations, copies) = (other.shape, other.mesh, other.generator, other.operations, other.copies)
  }

  /// Keeps the mesh that came out and forgets how; a curve has none, so its steps stay. Copies that stand on it are lost:
  /// `RenderScene.bakeOperations` makes them objects.
  public mutating func bakeOperations() { if operations?.curve == nil { (operations, copies) = (nil, []) } }

  /// Works the operations out and shows the result. Takes its time: not on the main thread. On an error the object stays as it was.
  /// `objects` are those of the scene, for a step that uses another one. Returns nil when there is nothing to do.
  /// With `node` the object shows what it is after that one: an app that waits with a slow step does so meanwhile.
  @discardableResult public mutating func workOut(_ cook: GeometryCook = .shared, among objects: [SceneObject] = [], at node: String? = nil,
                                                  goOn: @escaping () throws -> Void = { try Task.checkCancellation() },
                                                  onStep: (_ node: String, _ place: Int, _ count: Int) -> Void = { _, _, _ in }) throws -> GeometryResult? {
    guard let operations else { return nil }
    guard !operations.isIdle, !operations.isEmpty else {
      show(operations.start)
      self.operations?.curve = nil
      copies = []
      return nil
    }
    let result = try self.result(cook, among: objects, at: node, goOn: goOn, onStep: onStep)
    if result.mesh.isCurve {
      show(operations.start)
      self.operations?.curve = UUID()
      copies = []
      return result
    }
    guard !result.mesh.isEmpty else { throw GeometryFault("Nothing is left of the shape.") }
    show(.mesh(try SceneMesh(result.mesh)))
    self.operations?.curve = nil
    copies = copies(in: result)
    return result
  }

  /// The copies that a result has, as this object would hold them. The same as before stay what they were, and with them what the
  /// renderer has made of them.
  public func copies(in result: GeometryResult) -> [ObjectCopies] {
    result.copies.compactMap { made in
      guard let of = UUID(uuidString: made.of) else { return nil }
      return copies.first { $0.of == of && $0.places == made.places } ?? ObjectCopies(of: of, places: made.places)
    }
  }

  /// What the operations give, or one of them, without a change to the object.
  public func result(_ cook: GeometryCook = .shared, among objects: [SceneObject] = [], at node: String? = nil,
                     goOn: @escaping () throws -> Void = { try Task.checkCancellation() },
                     onStep: (_ node: String, _ place: Int, _ count: Int) -> Void = { _, _, _ in }) throws -> GeometryResult {
    try result(cook, objects, node, [id], goOn, onStep)
  }

  /// `path` are the objects that need this one, itself the last.
  private func result(_ cook: GeometryCook, _ objects: [SceneObject], _ node: String?, _ path: [UUID], _ goOn: @escaping () throws -> Void,
                      _ onStep: (String, Int, Int) -> Void = { _, _, _ in }) throws -> GeometryResult {
    guard let operations else { throw GeometryFault("\(name) has no operations.") }
    return try cook.cook(operations.graph, startKey: startKey, at: node, goOn: goOn, onStep: onStep, other: { name in
      let other = try self.other(name, objects, path), place = try placement(of: other)
      return OtherMesh(key: "\(other.standing(objects, path + [other.id])) \(place)") { try other.whole(cook, objects, path + [other.id], goOn).placed(by: place) }
    }, model: { name in
      let other = try self.model(name, objects, path), turn = other.transform.turn
      var stand = other.transform
      stand.position = .zero
      return CopyModel(key: "\(other.standing(objects, path + [other.id])) \(stand)", turn: turn) {
        try other.whole(cook, objects, path + [other.id], goOn).placed(by: stand.matrix)
      }
    }, frame: GeometryFrame(scale: transform.scale, turn: transform.turn), start: startGeometry)
  }

  private func other(_ name: String, _ objects: [SceneObject], _ path: [UUID]) throws -> SceneObject {
    guard let other = objects.first(where: { $0.id.uuidString == name }) else { throw GeometryFault("The other object is gone. Choose another one.") }
    if other.id == id { throw GeometryFault("\(self.name) cannot use itself.") }
    if path.contains(other.id) { throw GeometryFault("\(other.name) needs \(self.name) already, so \(self.name) cannot use it.") }
    if let refusal = other.refusesOperations { throw GeometryFault(refusal) }
    return other
  }

  /// The same for one that is copied.
  private func model(_ name: String, _ objects: [SceneObject], _ path: [UUID]) throws -> SceneObject {
    let other = try other(name, objects, path)
    if other.operations?.graph.nodes.contains(where: { $0.kind.copies && !$0.isOff }) == true {
      throw GeometryFault("\(other.name) has copies on it already. Bake it first.")
    }
    return other
  }

  /// Where the other object is, seen from this one.
  private func placement(of other: SceneObject) throws -> simd_float4x4 {
    let here = transform.matrix
    guard abs(here.determinant) > 1e-30 else { throw GeometryFault("\(name) is flat: one of its scales is 0.") }
    return here.inverse * other.transform.matrix
  }

  /// The object as it is after its operations; the mesh that is shown when they cannot be done.
  private func whole(_ cook: GeometryCook, _ objects: [SceneObject], _ path: [UUID], _ goOn: @escaping () throws -> Void) throws -> PolyMesh {
    guard let operations, !operations.isIdle else { return try shownGeometry() }
    do {
      let made = try result(cook, objects, nil, path, goOn).mesh
      if !made.isEmpty || made.isCurve { return made }
    } catch let error where error is StepFault || error is GeometryFault || error is WiredError {}
    if operations.curve != nil { throw GeometryFault("The curve cannot be worked out: see its own operations.", isOther: true) }
    return try shownGeometry()
  }

  /// The faces of what is shown of the object, whatever they were made of.
  public func shownGeometry() throws -> PolyMesh {
    var shown = self
    if operations != nil || generator == nil {
      shown.generator = nil
      shown.operations = ObjectOperations(.list(), start: mesh.map { .mesh($0) } ?? .shape(shape))
    }
    return try shown.startGeometry()
  }

  /// Says which shape this is, with all that it is made of: another word for every other shape.
  private func standing(_ objects: [SceneObject], _ path: [UUID]) -> String {
    ((operations?.curve ?? mesh?.id)?.uuidString ?? shape.rawValue) + (links(objects, path).map { "(\($0))" } ?? "")
  }

  private func links(_ objects: [SceneObject], _ path: [UUID]) -> String? {
    guard let used = operations?.graph.usedObjects, !used.isEmpty else { return nil }
    return used.map { ($0.node.kind, $0.name) }.map { kind, name in
      do {
        if kind.copies {
          let other = try model(name, objects, path)
          return "\(other.standing(objects, path + [other.id])) \(other.transform.scale) \(other.transform.rotation) on \(transform.scale) \(transform.rotation)"
        }
        let other = try other(name, objects, path)
        return "\(other.standing(objects, path + [other.id])) \(try placement(of: other))"
      } catch { return error.localizedDescription }
    }.joined(separator: ";")
  }

  /// Says what the other objects that its operations use are like and where they are, seen from this one: another word means that the
  /// operations have to be worked out again. Nil when they use none.
  public func links(among objects: [SceneObject]) -> String? { links(objects, [id]) }

  /// The objects that the operations of this one use, one after another.
  public var usedObjects: [UUID] {
    operations?.graph.usedObjects.compactMap { UUID(uuidString: $0.name) } ?? []
  }

  /// Whether the operations of this object, or of one that it uses, need `id`.
  public func needs(_ id: UUID, among objects: [SceneObject]) -> Bool {
    var seen: Set<UUID> = [], next = usedObjects
    while let one = next.popLast() {
      if one == id { return true }
      if seen.insert(one).inserted, let object = objects.first(where: { $0.id == one }) { next += object.usedObjects }
    }
    return false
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
    switch operations?.start ?? mesh.map({ .mesh($0) }) ?? .shape(shape) {
    case .shape(.cube): return try .made(.cube)
    case .shape(.sphere): return try .made(.sphere)
    case .shape(.plane): return try .made(.grid)
    case .mesh(let mesh):
      // A recipe's surface knows its points, groups and values; a mesh only its triangles.
      if let generator, let model = try? generator.definition.geometry.model(overrides: generator.overrides) { return PolyMesh(model) }
      return PolyMesh(DrawnMesh(positions: mesh.positions, normals: mesh.normals, uv: mesh.uv, indices: mesh.indices, inner: mesh.inner))
    case .shape(.mesh): throw GeometryFault("There is no mesh to start from.")
    }
  }

  private mutating func show(_ start: ObjectOperations.Start) {
    switch start {
    case .shape(let shape): (self.shape, mesh) = (shape, nil)
    case .mesh(let mesh): (shape, self.mesh) = (.mesh, mesh)
    }
  }
}

extension RenderScene {
  /// The objects that a step of another one uses up, those that are only a curve, and those that nothing has been made of yet: they are not
  /// drawn on their own.
  public var hiddenByOperations: Set<UUID> {
    var all: Set<UUID> = []
    for object in objects {
      guard let operations = object.operations else { continue }
      if operations.isEmpty || operations.curve != nil { all.insert(object.id) }
      for (node, name) in operations.graph.usedObjects where node.value("hide") == .flag(true) {
        if let id = UUID(uuidString: name), id != object.id { all.insert(id) }
      }
    }
    return all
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
