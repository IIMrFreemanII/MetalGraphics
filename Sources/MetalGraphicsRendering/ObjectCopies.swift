import Foundation
import MetalGraphicsGeometry
import MetalGraphicsMeshlets
import Synchronization
import simd

/// Copies of another object that an operation has put on this one. Its shape and its material are taken from the scene when they are
/// drawn, so a change of colour shows at once.
public struct ObjectCopies: Codable, Equatable, Sendable {
  /// The object that is copied.
  public let of: UUID
  /// In metres from this object's place, turned with it but not scaled: a hill made ten times as wide has no wider stones.
  public let places: CopyPlaces
  /// Another one for every other set of places.
  let id: UUID
  /// While something moves them: where they were put, and another number each time that they are somewhere else. Never saved.
  private let rest: CopyPlaces?
  let moves: UUID?

  private enum Key: String, CodingKey { case of, places }

  public init(of: UUID, places: CopyPlaces) {
    (self.of, self.places, id, rest, moves) = (of, places, UUID(), nil, nil)
  }
  private init(_ copies: ObjectCopies, _ places: CopyPlaces, moves: UUID?) {
    (of, id, self.places, rest, self.moves) = (copies.of, copies.id, places, moves == nil ? nil : copies.rest ?? copies.places, moves)
  }
  /// The same copies somewhere else for now, as when they fall: a renderer keeps all that it made of them, and only looks anew at where they are. As many places as there are copies.
  public func moved(to places: CopyPlaces) -> ObjectCopies {
    precondition(places.count == self.places.count)
    return ObjectCopies(self, places, moves: UUID())
  }
  /// Whether these are the same copies, though maybe somewhere else.
  public func isSame(as other: ObjectCopies) -> Bool { id == other.id }
  /// The same copies on their way from here to where `there` has them a moment later.
  func toward(_ there: ObjectCopies, _ part: Float) -> ObjectCopies { self == there || there.places.count != places.count ? self : moved(to: places.toward(there.places, part)) }
  /// Whether something has moved them from where they were put.
  public var isMoved: Bool { moves != nil }
  /// They where they were put.
  public var atRest: ObjectCopies { rest.map { ObjectCopies(self, $0, moves: nil) } ?? self }
  /// From now on they are where something has moved them to.
  public var settled: ObjectCopies { isMoved ? ObjectCopies(of: of, places: places) : self }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    self.init(of: try c.decode(UUID.self, forKey: .of), places: try c.decode(CopyPlaces.self, forKey: .places))
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Key.self)
    try c.encode(of, forKey: .of)
    try c.encode(rest ?? places, forKey: .places)
  }
  public static func == (a: Self, b: Self) -> Bool { a.of == b.of && (a.id == b.id && a.moves == b.moves || a.places == b.places) }
}

/// What operations have put on an object many times, for a renderer that keeps what is copied once.
public struct CopyGroup: Sendable {
  /// The object that the copies stand on. They are hidden with it.
  public let owner: UUID
  /// Where it stands, without its scale: from there `places` are seen.
  public let base: simd_float4x4
  public let places: CopyPlaces
  /// What one copy is made of, each as it is seen from the copy's place.
  public let objects: [SceneObject]
}

/// How many copies Metal takes: in clusters of 64 triangles for one group and for all of them, and in places for the whole scene.
struct CopyLimits: Sendable {
  var clusters = 8_000_000
  var allClusters = 14_000_000
  var places = 2_000_000
  /// The most triangles that all relief is ever cut into: `ReliefPolicy.still`.
  var relief: Float = 6_000_000
}

extension RenderScene {
  /// One for each set of copies, in the order of `objects` and their `copies`.
  public func copyGroups() -> [CopyGroup] {
    guard hasCopies else { return [] }
    var builder = CopyBuilder(self)
    return builder.sets().map { set in
      CopyGroup(owner: set.owner.id, base: set.stand.matrix, places: set.copies.places, objects: set.pieces.map(\.object))
    }
  }

  /// The scene with the copies that operations make as objects after all others, and which object each of these belongs to.
  public func withCopies() -> (scene: RenderScene, owners: [UUID: UUID]) { withCopies(CopyLimits()) }

  func withCopies(_ limits: CopyLimits) -> (scene: RenderScene, owners: [UUID: UUID]) {
    guard hasCopies else { return (self, [:]) }
    var scene = self, owners = [UUID: UUID](), builder = CopyBuilder(self)
    // Nothing is cut for what is used up: it is not drawn.
    let used = hiddenByOperations
    for i in scene.objects.indices where scene.objects[i].material.relief != nil && used.contains(scene.objects[i].id) { scene.objects[i].material.relief = nil }
    for (set, shown, isFlat) in drawn(builder.sets(), limits) {
      let count = set.copies.places.count
      if shown > 0 {
        for piece in set.pieces {
          guard var made = set.multiplied(piece, shown: shown) else { continue }
          if isFlat { made.material.relief = nil }
          scene.objects.append(made)
          owners[made.id] = set.owner.id
        }
      }
      if shown < count, let box = set.box(from: shown) {
        scene.objects.append(box)
        owners[box.id] = set.owner.id
      }
    }
    return (scene, owners)
  }

  /// The things of which Metal shows some copies as boxes, because they are more than it can draw, and how many of them.
  public var boxedCopies: [(name: String, count: Int)] { boxedCopies(CopyLimits()) }

  func boxedCopies(_ limits: CopyLimits) -> [(name: String, count: Int)] {
    guard hasCopies else { return [] }
    var builder = CopyBuilder(self)
    return drawn(builder.sets(), limits).compactMap { set, shown, _ in
      shown < set.copies.places.count ? (set.name, set.copies.places.count - shown) : nil
    }
  }

  /// The things whose copies Metal shows without their relief, which only tilts the light there: with it they would be more than it can draw.
  public var flatCopies: [String] { flatCopies(CopyLimits()) }

  func flatCopies(_ limits: CopyLimits) -> [String] {
    guard hasCopies else { return [] }
    var builder = CopyBuilder(self)
    return drawn(builder.sets(), limits).compactMap { set, shown, isFlat in isFlat && shown > 0 ? set.name : nil }
  }

  private var hasCopies: Bool { objects.withUnsafeBufferPointer { objects in objects.indices.contains { !objects[$0].copies.isEmpty } } }

  /// How many copies of each set are drawn whole, and whether these are drawn without their relief.
  private func drawn(_ sets: [CopySet], _ limits: CopyLimits) -> [(set: CopySet, shown: Int, isFlat: Bool)] {
    var clusters = 0, places = objects.reduce(0) { $0 + ($1.mesh?.copies?.count ?? 1) }
    return sets.map { set in
      var cost = 0, each = 0, cut: Float = 0, raised: Float = 0
      for piece in set.pieces {
        let object = piece.object, own = object.mesh?.copies?.count ?? 1
        let corners = object.mesh?.indices.count ?? PrimitiveMeshes.shared.shapes[object.shape]?.indices.count ?? 0
        cost += (corners / 3 + 63) / 64 * own
        each += own
        guard let relief = object.material.relief else { continue }
        // Triangles with sides as long as its detail.
        let triangles = CopyMeshes.shared.area(object) / (0.433 * relief.detail * relief.detail)
        cut += triangles
        raised += triangles * Float(own)
      }
      let count = set.copies.places.count
      func room(_ cost: Int) -> Int {
        max(0, min(count, limits.clusters / max(cost, 1), (limits.allClusters - clusters) / max(cost, 1), (limits.places - places) / max(each, 1)))
      }
      // Clusters of cut triangles are half empty. Beyond the limit all of these triangles grow alike.
      let whole = cost + Int(raised * min(1, limits.relief / max(cut, 1)) / 32)
      var shown = room(whole), isFlat = false
      if whole > cost, shown < count { (shown, isFlat) = (room(cost), true) }
      // A box is one cluster and one place.
      clusters += shown * (isFlat ? cost : whole) + (count - shown)
      places += shown * each + (count - shown)
      return (set, shown, isFlat)
    }
  }

  /// Makes what the operations of an object gave its own: they are forgotten, and what each set of copies is made of becomes objects after it.
  /// Returns the ids of the new objects. `posed` is this scene as it stands now, with its `roots`: copies of an assembly are made of the parts that it has there, and without it there are none.
  @discardableResult public mutating func bakeOperations(of id: UUID, posed: RenderScene? = nil) -> [UUID] {
    guard let index = objects.firstIndex(where: { $0.id == id }) else { return [] }
    var builder = CopyBuilder(posed ?? self)
    var made = [SceneObject]()
    for set in builder.sets(on: objects[index]) {
      for piece in set.pieces {
        guard var object = set.multiplied(piece, shown: set.copies.places.count, bent: true) else { continue }
        object.id = UUID()
        // Their copies keep their looks, by names that go with the new ids.
        if object.material.isVaried, let family = object.family, let mesh = object.mesh, case .placed(let places) = mesh.copies {
          object.mesh = SceneMesh(mesh, copies: .placed(places.renamed(by: family ^ Variation.salt(object.id))))
        }
        object.family = nil
        object.kin = []
        made.append(object)
      }
    }
    objects[index].bakeOperations()
    objects[index].clip?.forgetCopies()
    objects.insert(contentsOf: made, at: index + 1)
    return made.map(\.id)
  }
}

/// One step from the place of a copy towards the space of a thing before its scale, in which its lamps are.
enum CopySpace {
  case matrix(simd_float4x4), copies(PointCloud), places(CopyPlaces)

  /// Every matrix that `steps` give from `m`, until `body` wants no more.
  @discardableResult static func each(_ m: simd_float4x4, _ steps: ArraySlice<CopySpace>, _ body: (simd_float4x4) -> Bool) -> Bool {
    guard let step = steps.first else { return body(m) }
    let rest = steps.dropFirst()
    switch step {
    case .matrix(let next): return each(m * next, rest, body)
    case .copies(let copies): return (0..<copies.count).allSatisfy { each(m * copies.matrix($0), rest, body) }
    case .places(let places): return (0..<places.count).allSatisfy { each(m * places.matrix($0), rest, body) }
    }
  }
}

/// One object of those that a copy is made of.
struct CopyPiece {
  var object: SceneObject
  /// What it is of, then what that stands on, and so on.
  var chain: [UUID]
  let isPart: Bool
  var hash: CopyHash
  var space: [CopySpace]
}

/// Makes ids that are the same in every frame for the same way to an object.
struct CopyHash {
  private var a: UInt64 = 0xcbf2_9ce4_8422_2325, b: UInt64 = 0x8422_2325_cbf2_9ce4

  mutating func add(_ value: UInt64) {
    func mixed(_ v: UInt64) -> UInt64 {
      var h = v
      h ^= h >> 30
      h &*= 0xbf58_476d_1ce4_e5b9
      h ^= h >> 27
      h &*= 0x94d0_49bb_1331_11eb
      return h ^ (h >> 31)
    }
    a = mixed(a ^ value)
    b = mixed(b &+ value &* 0x9e37_79b9_7f4a_7c15)
  }
  mutating func add(_ id: UUID) {
    let words = withUnsafeBytes(of: id.uuid) { ($0.loadUnaligned(fromByteOffset: 0, as: UInt64.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) }
    add(words.0)
    add(words.1)
  }
  var id: UUID {
    var bytes = UUID().uuid
    withUnsafeMutableBytes(of: &bytes) { raw in
      raw.storeBytes(of: a, toByteOffset: 0, as: UInt64.self)
      raw.storeBytes(of: b, toByteOffset: 8, as: UInt64.self)
    }
    // No version that a random id could have.
    bytes.6 = 0xC0 | (bytes.6 & 0x0F)
    return UUID(uuid: bytes)
  }
}

/// What one set of copies puts on an object.
struct CopySet {
  let owner: SceneObject
  let copies: ObjectCopies
  let number: Int
  let pieces: [CopyPiece]

  /// Where the owner stands, without its scale.
  var stand: SceneTransform { SceneTransform(position: owner.transform.position, rotation: owner.transform.rotation) }

  /// What is copied: the thing, or the assembly whose parts are called "<assembly> / <part>".
  var name: String {
    let first = pieces[0]
    guard first.isPart, let end = first.object.name.range(of: " / ") else { return first.object.name }
    return String(first.object.name[..<end.lowerBound])
  }

  /// The object with the first `shown` copies multiplied out, on the owner. Metal draws what bends as it was made: `bent` has it as it is now.
  func multiplied(_ piece: CopyPiece, shown: Int, bent: Bool = false) -> SceneObject? {
    var object = bent ? CopyMeshes.shared.frozen(piece.object) : piece.object
    object.deformation = nil
    guard let mesh = CopyMeshes.shared.placed(copies, object, 0..<shown) else { return nil }
    object.shape = .mesh
    object.mesh = mesh
    object.transform = stand
    return object
  }

  /// A box around one copy for each of those from `shown` on, in the material of the object whose box is the largest.
  func box(from shown: Int) -> SceneObject? {
    let objects = pieces.map(\.object)
    guard let (low, high, largest) = CopyMeshes.shared.box(copies, objects, from: shown) else { return nil }
    let cube = SceneObject(shape: .cube, transform: SceneTransform(position: (low + high) / 2, scale: simd_max(high - low, .init(repeating: 1e-4))))
    guard let mesh = CopyMeshes.shared.placed(copies, cube, shown..<copies.places.count) else { return nil }
    var object = objects[largest]
    var hash = CopyHash()
    hash.add(owner.id)
    hash.add(UInt64(number))
    hash.add(UInt64.max)
    object.id = hash.id
    object.shape = .mesh
    object.mesh = mesh
    object.transform = stand
    object.deformation = nil
    object.body = nil
    object.material.relief = nil
    return object
  }
}

/// Finds what the copies of a scene are made of.
struct CopyBuilder {
  private let scene: RenderScene
  private let known: [UUID: Int]
  private let parts: [UUID: [Int]]
  private var salts = [[UUID]: UInt32]()

  init(_ scene: RenderScene) {
    CopyMeshes.shared.begin()
    self.scene = scene
    known = Dictionary(scene.objects.indices.map { (scene.objects[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
    var parts = [UUID: [Int]]()
    if !scene.roots.isEmpty {
      for i in scene.objects.indices {
        if let root = scene.objects[i].body?.root, scene.roots[root] != nil { parts[root, default: []].append(i) }
      }
    }
    self.parts = parts
  }

  mutating func sets() -> [CopySet] {
    var all = [CopySet]()
    for owner in scene.objects where !owner.copies.isEmpty { all += sets(on: owner) }
    return all
  }

  mutating func sets(on owner: SceneObject) -> [CopySet] {
    var all = [CopySet]()
    for (number, copies) in owner.copies.enumerated() where !copies.places.isEmpty && copies.of != owner.id {
      var pieces = pieces(of: copies.of, [owner.id, copies.of])
      guard !pieces.isEmpty else { continue }
      for i in pieces.indices {
        let chain = pieces[i].chain, family = (pieces[i].isPart ? Array(chain.dropFirst()) : chain) + [owner.id]
        let salt = salts[family] ?? Variation.salt(family)
        salts[family] = salt
        var hash = pieces[i].hash
        hash.add(owner.id)
        hash.add(UInt64(number))
        pieces[i].object.id = hash.id
        pieces[i].object.kin = chain + [owner.id]
        pieces[i].object.family = salt
      }
      all.append(CopySet(owner: owner, copies: copies, number: number, pieces: pieces))
    }
    return all
  }

  /// The objects of one copy of `id`, each as it is seen from the copy's place. `path` are those on the way down.
  private func pieces(of id: UUID, _ path: Set<UUID>) -> [CopyPiece] {
    if let root = scene.roots[id], let list = parts[id] {
      let back = root.turn.inverse
      return list.map { i in
        var object = scene.objects[i]
        let part = object.transform
        object.transform = SceneTransform(position: back.act(part.position - root.position), rotation: euler(back * part.turn), scale: part.scale)
        object.body = nil
        object.air = nil
        var hash = CopyHash()
        hash.add(object.id)
        return CopyPiece(object: object, chain: [object.id, id], isPart: true, hash: hash,
                         space: [.matrix(object.transform.matrix)] + (object.mesh?.copies.map { [.copies($0)] } ?? []))
      }
    }
    guard let index = known[id] else { return [] }
    let thing = scene.objects[index]
    guard !thing.isStandIn, thing.assembly == nil, let mesh = CopyMeshes.shared.scaled(thing) else { return [] }
    var object = SceneObject(shape: .mesh, name: thing.name, id: thing.id, material: thing.material)
    object.mesh = mesh
    object.seen = thing.seen
    object.standsIn = thing.standsIn
    var hash = CopyHash()
    hash.add(thing.id)
    var made = [CopyPiece(object: object, chain: [thing.id], isPart: false, hash: hash,
                          space: [.matrix(simd_float4x4(diagonal: SIMD4(thing.transform.scale, 1)))] + (thing.mesh?.copies.map { [.copies($0)] } ?? []))]
    // What stands on it goes with each copy as it was put there, wherever it may have fallen from the thing itself.
    for (number, copies) in thing.copies.lazy.map(\.atRest).enumerated() where !copies.places.isEmpty && !path.contains(copies.of) {
      for var piece in pieces(of: copies.of, path.union([copies.of])) {
        var object = CopyMeshes.shared.frozen(piece.object)
        guard let placed = CopyMeshes.shared.placed(copies, object, 0..<copies.places.count) else { continue }
        object.shape = .mesh
        object.mesh = placed
        object.transform = SceneTransform()
        piece.object = object
        piece.chain.append(thing.id)
        piece.hash.add(thing.id)
        piece.hash.add(UInt64(number))
        piece.space.insert(.places(copies.places), at: 0)
        made.append(piece)
      }
    }
    return made
  }
}

/// The meshes that copies are drawn with. The same set of the same mesh gives the same one, so that nothing is worked out again from
/// frame to frame.
private final class CopyMeshes: Sendable {
  static let shared = CopyMeshes()
  private enum Key: Hashable {
    /// A mesh or a shape with the scale in its points.
    case scaled(UUID?, SceneShape, SIMD3<Float>)
    /// Some places of a set, of a mesh that stands so. Then the same while they are moved.
    case placed(UUID, UUID, SIMD3<Float>, SIMD3<Float>, Range<Int>), moved(UUID, UUID, SIMD3<Float>, SIMD3<Float>, Range<Int>)
    /// A part as its joints bend it.
    case frozen(UUID, UUID)
    /// The box around one copy of a set.
    case box(UUID, [UUID], [SIMD3<Float>], Int)
    /// How large the surface of a mesh is.
    case area(UUID)
  }
  private struct Entry {
    var mesh: SceneMesh?
    var motion: VertexMotion?
    var low = SIMD3<Float>.zero, high = SIMD3<Float>.zero
    var largest = 0
    var area: Float = 0
    var used = 0
  }
  private struct Store {
    var entries = [Key: Entry]()
    var pass = 0
  }
  private let store = Mutex(Store())

  /// Called once for every look at a scene's copies. What none of the last looks has asked for goes.
  func begin() {
    store.withLock { store in
      store.pass += 1
      if store.pass % 16 == 0, store.entries.count > 64 { store.entries = store.entries.filter { $0.value.used > store.pass - 16 } }
    }
  }

  private func entry(_ key: Key, fits: (Entry) -> Bool = { _ in true }, _ make: () -> Entry?) -> Entry? {
    store.withLock { store in
      if let known = store.entries[key], fits(known) {
        store.entries[key]!.used = store.pass
        return known
      }
      guard var made = make() else { return nil }
      made.used = store.pass
      store.entries[key] = made
      return made
    }
  }

  /// The mesh of an object in metres, its own copies too.
  func scaled(_ object: SceneObject) -> SceneMesh? {
    let scale = object.transform.scale
    if let mesh = object.mesh, scale == .one { return mesh }
    return entry(.scaled(object.mesh?.id, object.shape, scale)) {
      guard let made = object.scaledMesh() else { return nil }
      guard let own = object.mesh?.copies?.places else { return Entry(mesh: made) }
      let moved = CopyPlaces(positions: own.positions.map { $0 * scale }, turns: own.turns, names: own.names)
      return Entry(mesh: SceneMesh(made, copies: .placed(moved)))
    }?.mesh
  }

  /// How large the surface of an object is, in square metres.
  func area(_ object: SceneObject) -> Float {
    guard let mesh = scaled(object) else { return 0 }
    return entry(.area(mesh.id)) {
      Entry(area: mesh.positions.withUnsafeBufferPointer { points in
        mesh.indices.withUnsafeBufferPointer { corners in
          var sum: Float = 0
          for k in stride(from: 0, to: corners.count - 2, by: 3) {
            let a = points[Int(corners[k])], b = points[Int(corners[k + 1])], c = points[Int(corners[k + 2])]
            sum += simd_length(simd_cross(b - a, c - a)) / 2
          }
          return sum
        }
      })
    }?.area ?? 0
  }

  /// The object with its points where its deformation has them.
  func frozen(_ object: SceneObject) -> SceneObject {
    var still = object
    still.deformation = nil
    guard let motion = object.deformation, let mesh = object.mesh else { return still }
    still.mesh = entry(.frozen(object.id, mesh.id), fits: { $0.motion == motion }) {
      var bent = object
      guard (try? bent.freezeDeformation()) != nil, let made = bent.mesh else { return nil }
      return Entry(mesh: mesh.copies.map { SceneMesh(made, copies: $0) } ?? made, motion: motion)
    }?.mesh ?? mesh
    return still
  }

  /// The mesh of `object` at the places `shown` of a set: its scale in the points, its place and turn and own copies in the places.
  func placed(_ copies: ObjectCopies, _ object: SceneObject, _ shown: Range<Int>) -> SceneMesh? {
    guard let mesh = scaled(object) else { return nil }
    let transform = object.transform
    func all(_ places: CopyPlaces) -> CopyPlaces {
      var places = places
      if shown.upperBound < places.count { places = places.split(at: shown.upperBound).first }
      if shown.lowerBound > 0 { places = places.split(at: shown.lowerBound).rest }
      if transform.position != .zero || transform.rotation != .zero {
        places = places.with(CopyPlaces(positions: [transform.position], turns: [transform.turn.vector]))
      }
      if let own = mesh.copies?.places { places = places.with(own) }
      return places
    }
    let still = entry(.placed(copies.id, mesh.id, transform.position, transform.rotation, shown)) {
      Entry(mesh: SceneMesh(mesh, copies: .placed(all(copies.atRest.places))))
    }?.mesh
    guard let still, let moves = copies.moves else { return still }
    return entry(.moved(copies.id, mesh.id, transform.position, transform.rotation, shown), fits: { $0.mesh?.moves == moves && $0.mesh?.id == still.id }) {
      Entry(mesh: SceneMesh(still, movedTo: all(copies.places), moves))
    }?.mesh
  }

  /// The box around one copy made of `objects`, and which of them has the largest.
  func box(_ copies: ObjectCopies, _ objects: [SceneObject], from shown: Int) -> (SIMD3<Float>, SIMD3<Float>, Int)? {
    let meshes = objects.compactMap { scaled($0) }
    guard meshes.count == objects.count, !objects.isEmpty else { return nil }
    let stands = objects.flatMap { [$0.transform.position, $0.transform.rotation] }
    let made = entry(.box(copies.id, meshes.map(\.id), stands, shown)) {
      var all = Entry(), size: Float = -1
      (all.low, all.high) = (.init(repeating: .infinity), .init(repeating: -.infinity))
      for (i, mesh) in meshes.enumerated() {
        let (a, b) = mesh.bounds, m = SceneTransform(position: objects[i].transform.position, rotation: objects[i].transform.rotation).matrix
        var box = (low: SIMD3<Float>(repeating: .infinity), high: SIMD3<Float>(repeating: -.infinity))
        CopyPlaces.add((0..<8).map { SIMD3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z) }, under: [m], to: &box)
        all.low = simd_min(all.low, box.low)
        all.high = simd_max(all.high, box.high)
        let side = box.high - box.low, area = side.x * side.y + side.y * side.z + side.z * side.x
        if area > size { (all.largest, size) = (i, area) }
      }
      return all
    }
    return made.map { ($0.low, $0.high, $0.largest) }
  }
}

extension PointCloud {
  /// The same copies, each with a turn and a size of its own.
  fileprivate var places: CopyPlaces {
    if case .placed(let places) = self { return places }
    return CopyPlaces(positions: (0..<count).map { self[$0] }, turns: Array(repeating: SIMD4(0, 0, 0, 1), count: count))
  }
}

extension SceneObject {
  /// Its mesh in metres: the object's scale is in the points.
  func scaledMesh() -> SceneMesh? {
    let scale = transform.scale
    guard let mesh else {
      guard let shape = PrimitiveMeshes.shared.shapes[shape] else { return nil }
      let points = shape.vertices.map { SIMD3($0.p.x, $0.p.y, $0.p.z) * scale }, normals = shape.vertices.map { SIMD3($0.n.x, $0.n.y, $0.n.z) }
      return try? SceneMesh(positions: points, normals: normals.map { normalize($0 / scale) }, uv: shape.vertices.map { [$0.p.w, $0.n.w] },
                            indices: shape.indices.facing(scale), inner: PrimitiveMeshes.shared.innerSides(self.shape).facing(scale))
    }
    if scale == .one { return mesh }
    return try? SceneMesh(positions: mesh.positions.map { $0 * scale }, normals: mesh.normals.map { normalize($0 / scale) }, uv: mesh.uv,
                          indices: mesh.indices.facing(scale), inner: mesh.inner.facing(scale))
  }
}

extension [UInt32] {
  /// Triangles in a mirror keep their outside outside.
  fileprivate func facing(_ scale: SIMD3<Float>) -> [UInt32] {
    guard scale.x * scale.y * scale.z < 0 else { return self }
    return indices.map { self[$0 % 3 == 0 ? $0 : $0 % 3 == 1 ? $0 + 1 : $0 - 1] }
  }
}

extension [UInt8] {
  /// The sides of triangles whose second and third corner change places.
  fileprivate func facing(_ scale: SIMD3<Float>) -> [UInt8] {
    guard scale.x * scale.y * scale.z < 0 else { return self }
    return map { ($0 & 1) << 2 | $0 & 2 | $0 >> 2 }
  }
}
