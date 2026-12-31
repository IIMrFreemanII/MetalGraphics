import Foundation
import MetalGraphicsGeometry
import MetalGraphicsNodes
import Synchronization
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
    if groom != nil { return "Hair has no mesh to work on: its nodes change it." }
    if assembly != nil { return "\(name) is made of parts. Bake it first." }
    if rig != nil || generator?.animated == true || generator?.secondary != nil || generator?.props != nil { return "\(name) moves by joints. Bake it first." }
    if clip != nil { return "\(name) is played from a track. Freeze the track first." }
    if generator?.study != nil { return "\(name) shows a study. Set it back to Surface first." }
    if startMesh?.copies != nil { return "\(name) is one mesh shown many times. Bake it first." }
    return nil
  }

  /// Why Scatter and Copy cannot copy this object, in a sentence, or nil when they can: a whole assembly can be copied, though it has no mesh to work on.
  public var refusesCopies: String? {
    guard assembly != nil else { return refusesOperations }
    var asked = self
    asked.assembly = nil
    return asked.refusesOperations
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
    layRope(among: objects)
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
      return copies.first { $0.of == of && $0.places == made.places && $0.places.names == made.places.names } ?? ObjectCopies(of: of, places: made.places)
    }
  }

  /// What the operations give, or one of them, without a change to the object.
  public func result(_ cook: GeometryCook = .shared, among objects: [SceneObject] = [], at node: String? = nil,
                     goOn: @escaping () throws -> Void = { try Task.checkCancellation() },
                     onStep: (_ node: String, _ place: Int, _ count: Int) -> Void = { _, _, _ in }) throws -> GeometryResult {
    try result(cook, objects, node, [id], goOn, onStep)
  }

  /// What other steps give that start from another mesh, as if they were this object's; `key` says which mesh it is.
  func result(of graph: GeometryGraph, from start: PolyMesh, key: String, _ cook: GeometryCook = .shared, among objects: [SceneObject]) throws -> GeometryResult {
    try result(cook, objects, nil, [id], { try Task.checkCancellation() }, other: (graph, key, start))
  }

  /// `path` are the objects that need this one, itself the last.
  private func result(_ cook: GeometryCook, _ objects: [SceneObject], _ node: String?, _ path: [UUID], _ goOn: @escaping () throws -> Void,
                      _ onStep: (String, Int, Int) -> Void = { _, _, _ in }, other: (graph: GeometryGraph, key: String, start: PolyMesh)? = nil) throws -> GeometryResult {
    guard let operations else { throw GeometryFault("\(name) has no operations.") }
    return try cook.cook(other?.graph ?? operations.graph, startKey: other?.key ?? startKey, at: node, goOn: goOn, onStep: onStep, other: { name in
      let other = try self.other(name, objects, path), place = try placement(of: other)
      return OtherMesh(key: "\(other.standing(objects, path + [other.id])) \(place)") { try other.whole(cook, objects, path + [other.id], goOn).placed(by: place) }
    }, model: { name in
      let other = try self.model(name, objects, path), turn = other.transform.turn
      var stand = other.transform
      stand.position = .zero
      let key = "\(other.standing(objects, path + [other.id])) \(stand)"
      return CopyModel(key: key, turn: turn, extent: {
        if let instance = other.assembly { return try AssemblyExtents.shared.extent(key, of: instance, root: other) }
        let made = try other.whole(cook, objects, path + [other.id], goOn).placed(by: stand.matrix)
        guard !made.isEmpty else { throw GeometryFault("There is nothing to copy: the object has no faces.") }
        let box = made.bounds
        return CopyExtent(low: box.min, high: box.max, things: other.things(among: objects))
      })
    }, frame: GeometryFrame(scale: transform.scale, turn: transform.turn), start: { try other?.start ?? startGeometry() })
  }

  /// How many things one copy of this object shows: itself, and all that stands on it.
  private func things(among objects: [SceneObject], _ path: Set<UUID> = []) -> Int {
    guard !copies.isEmpty else { return 1 }
    var path = path
    path.insert(id)
    return copies.reduce(1) { sum, set in
      guard !path.contains(set.of), let of = objects.first(where: { $0.id == set.of }), !of.isStandIn else { return sum }
      return sum + set.places.count * of.things(among: objects, path)
    }
  }

  private func other(_ name: String, _ objects: [SceneObject], _ path: [UUID], copied: Bool = false) throws -> SceneObject {
    guard let other = objects.first(where: { $0.id.uuidString == name }) else { throw GeometryFault("The other object is gone. Choose another one.") }
    if other.id == id { throw GeometryFault("\(self.name) cannot use itself.") }
    if path.contains(other.id) { throw GeometryFault("\(other.name) needs \(self.name) already, so \(self.name) cannot use it.") }
    if let refusal = copied ? other.refusesCopies : other.refusesOperations { throw GeometryFault(refusal) }
    return other
  }

  /// The same for one that is copied: it may be an assembly, and may have copies on it.
  private func model(_ name: String, _ objects: [SceneObject], _ path: [UUID]) throws -> SceneObject {
    try other(name, objects, path, copied: true)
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
    if let assembly {
      // Asked after every change of the scene, so only what says which assembly it is and how it stands at the start: not what comes of it.
      let overrides = assembly.overrides.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
      let attached = assembly.attachments.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.mesh.id) \($0.value.transform)" }
      let keys = assembly.keys ?? [:], keyed = keys.isEmpty ? [] : assembly.definition.controls.filter { keys[$0.id] != nil }.map { "\($0.id)=\(assembly.given($0, at: 0))" }
      let reached = assembly.take?.last { $0.tick <= 0 }?.value.map { "\($0)" } ?? ""
      return "\(assembly.definition.revision) \(overrides) \(attached) \(keyed) \(reached)"
    }
    return ((operations?.curve ?? mesh?.id)?.uuidString ?? shape.rawValue) + (links(objects, path).map { "(\($0))" } ?? "")
  }

  /// Whether something on it looks another way on each copy.
  private var isVaried: Bool {
    guard let assembly else { return material.isVaried }
    return assembly.definition.materials.contains { (assembly.materials?[$0.key] ?? $0.value).isVaried }
  }

  private func links(_ objects: [SceneObject], _ path: [UUID]) -> String? {
    guard let graph = operations?.graph else { return ropeWord(objects) }
    let stretch = graph.nodes.contains { $0.kind.seesStretch && !$0.isOff } ? "as \(GeometryFrame(scale: transform.scale).stretch ?? .one)" : nil
    let own = [ropeWord(objects), stretch].compactMap { $0 }, used = graph.usedObjects
    guard !own.isEmpty || !used.isEmpty else { return nil }
    return (own + used.map { ($0.node.kind, $0.name) }.map { kind, name in
      do {
        if kind.copies {
          let other = try model(name, objects, path)
          // One that looks another way on each copy asks what they are called, which a file may not have said.
          return "\(other.standing(objects, path + [other.id])) \(other.transform.scale) \(other.transform.rotation) on \(transform.scale) \(transform.rotation)" + (other.isVaried ? " by name" : "")
        }
        let other = try other(name, objects, path)
        return "\(other.standing(objects, path + [other.id])) \(try placement(of: other))"
      } catch { return error.localizedDescription }
    }).joined(separator: ";")
  }

  /// Says what the other objects that its operations use are like and where they are, seen from this one, where its rope is tied to, and how it is stretched when a step looks at that: another word means
  /// that the operations have to be worked out again. Nil when nothing but themselves counts.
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

  func startGeometry() throws -> PolyMesh {
    switch operations?.start ?? mesh.map({ .mesh($0) }) ?? .shape(shape) {
    case .shape(.cube): return try .made(.cube)
    case .shape(.sphere): return try .made(.sphere)
    case .shape(.plane): return try .made(.grid)
    case .mesh(let mesh):
      // A recipe's surface knows its points, groups and values; a mesh only its triangles.
      if let generator, let faces = try? generator.definition.geometry.faces(overrides: generator.overrides) { return faces }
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
    // An assembly that is used up takes its parts with it.
    if !all.isEmpty {
      for object in objects where object.body.map({ all.contains($0.root) }) == true { all.insert(object.id) }
    }
    return all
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

/// The boxes around whole assemblies that are copied, the last ones kept by the word for each.
private final class AssemblyExtents: Sendable {
  static let shared = AssemblyExtents()
  private let store = Mutex([(key: String, extent: CopyExtent)]())

  func extent(_ key: String, of instance: AssemblyInstance, root: SceneObject) throws -> CopyExtent {
    let known = store.withLock { store -> CopyExtent? in
      guard let i = store.firstIndex(where: { $0.key == key }) else { return nil }
      store.append(store.remove(at: i))
      return store.last?.extent
    }
    if let known { return known }
    let made = try Self.box(instance, root: root)
    store.withLock { store in
      store.append((key, made))
      if store.count > 16 { store.removeFirst() }
    }
    return made
  }

  /// Around all the points, not around the turned boxes of the parts: a wheel that is turned would come out too low.
  private static func box(_ instance: AssemblyInstance, root: SceneObject) throws -> CopyExtent {
    var still = root
    still.transform.position = .zero
    let pose = try AssemblyPose(instance, root: still, still: true)
    pose.evaluate(still.transform, tick: 0)
    var box = (low: SIMD3<Float>(repeating: .infinity), high: SIMD3<Float>(repeating: -.infinity))
    for var part in pose.displayedObjects {
      let copies = part.mesh?.copies
      try part.freezeDeformation()
      let points: [SIMD3<Float>]
      if let mesh = part.mesh { points = mesh.positions } else {
        points = PrimitiveMeshes.shared.shapes[part.shape]?.vertices.map { SIMD3($0.p.x, $0.p.y, $0.p.z) } ?? []
      }
      let model = part.transform.matrix
      CopyPlaces.add(points, under: copies.map { copies in (0..<copies.count).map { model * copies.matrix($0) } } ?? [model], to: &box)
    }
    guard box.low.x <= box.high.x else { throw GeometryFault("There is nothing to copy: the object has no faces.") }
    return CopyExtent(low: box.low, high: box.high)
  }
}
