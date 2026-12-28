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

  private enum Key: String, CodingKey { case of, places }

  public init(of: UUID, places: CopyPlaces) {
    (self.of, self.places, id) = (of, places, UUID())
  }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    self.init(of: try c.decode(UUID.self, forKey: .of), places: try c.decode(CopyPlaces.self, forKey: .places))
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Key.self)
    try c.encode(of, forKey: .of)
    try c.encode(places, forKey: .places)
  }
  public static func == (a: Self, b: Self) -> Bool { a.of == b.of && (a.id == b.id || a.places == b.places) }
}

extension SceneObject {
  /// One mesh with the copies of `prototype` that stand on this object, as an object of its own.
  func object(_ copies: ObjectCopies, of prototype: SceneObject, id: UUID) -> SceneObject? {
    guard !copies.places.isEmpty, !prototype.isStandIn, let mesh = CopyMeshes.shared.mesh(copies, of: prototype) else { return nil }
    var object = SceneObject(shape: .mesh, name: prototype.name, id: id, transform: SceneTransform(position: transform.position, rotation: transform.rotation),
                             material: prototype.material)
    object.mesh = mesh
    object.seen = prototype.seen
    object.standsIn = prototype.standsIn
    object.kin = [prototype.id, self.id]
    object.family = Variation.salt(prototype.id, self.id)
    return object
  }

  /// The same id for the same copies in every frame, and one that no other object has.
  fileprivate func copyID(_ index: Int) -> UUID {
    var bytes = id.uuid
    // No version that a random id could have.
    bytes.6 = 0xC0 | (bytes.6 & 0x0F)
    bytes.14 ^= UInt8(truncatingIfNeeded: index >> 8)
    bytes.15 ^= UInt8(truncatingIfNeeded: index)
    return UUID(uuid: bytes)
  }
}

extension RenderScene {
  /// The scene with the copies that operations make as objects after all others, and which object each of these belongs to.
  public func withCopies() -> (scene: RenderScene, owners: [UUID: UUID]) {
    let some = objects.withUnsafeBufferPointer { objects in objects.indices.contains { !objects[$0].copies.isEmpty } }
    guard some else { return (self, [:]) }
    var scene = self, owners = [UUID: UUID]()
    let known = Dictionary(objects.indices.map { (objects[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
    for owner in objects {
      for (index, copies) in owner.copies.enumerated() {
        guard let i = known[copies.of], let made = owner.object(copies, of: objects[i], id: owner.copyID(index)) else { continue }
        scene.objects.append(made)
        owners[made.id] = owner.id
      }
    }
    return (scene, owners)
  }

  /// Makes what the operations of an object gave its own: they are forgotten, and each set of copies becomes an object after it.
  /// Returns the ids of the new objects.
  @discardableResult public mutating func bakeOperations(of id: UUID) -> [UUID] {
    let made = layOutCopies(of: id)
    for i in objects.indices where made.contains(objects[i].id) {
      // Their copies keep their looks, by names that go with the new ids.
      if objects[i].material.isVaried, let family = objects[i].family, let mesh = objects[i].mesh, case .placed(let places) = mesh.copies {
        objects[i].mesh = SceneMesh(mesh, copies: .placed(places.renamed(by: family ^ Variation.salt(objects[i].id))))
      }
      objects[i].family = nil
      objects[i].kin = []
    }
    return made
  }
  /// The same for a picture: each of the new objects says what it is a copy of, and what it stands on (`SceneObject.kin`).
  @discardableResult public mutating func layOutCopies(of id: UUID) -> [UUID] {
    guard let index = objects.firstIndex(where: { $0.id == id }) else { return [] }
    let owner = objects[index]
    let made = owner.copies.compactMap { copies in
      objects.first { $0.id == copies.of }.flatMap { owner.object(copies, of: $0, id: UUID()) }
    }
    objects[index].bakeOperations()
    objects.insert(contentsOf: made, at: index + 1)
    return made.map(\.id)
  }
}

/// The meshes with many places that stand for sets of copies. The same set of the same mesh gives the same one, so that nothing is
/// worked out again from frame to frame.
private final class CopyMeshes: Sendable {
  static let shared = CopyMeshes()
  private struct Key: Hashable {
    let copies: UUID, mesh: UUID?, shape: SceneShape, scale: SIMD3<Float>
  }
  private struct Store {
    var meshes = [Key: (mesh: SceneMesh, used: Int)]()
    var clock = 0
  }
  private let store = Mutex(Store())

  func mesh(_ copies: ObjectCopies, of prototype: SceneObject) -> SceneMesh? {
    let key = Key(copies: copies.id, mesh: prototype.mesh?.id, shape: prototype.shape, scale: prototype.transform.scale)
    return store.withLock { store in
      store.clock += 1
      if let known = store.meshes[key]?.mesh {
        store.meshes[key]!.used = store.clock
        return known
      }
      // Another set of places leaves the mesh itself as it is.
      let like = store.meshes.first { $0.key.mesh == key.mesh && $0.key.shape == key.shape && $0.key.scale == key.scale }?.value.mesh
      guard let mesh = like ?? prototype.scaledMesh() else { return nil }
      let made = SceneMesh(mesh, copies: .placed(copies.places))
      store.meshes[key] = (made, store.clock)
      // What no picture has shown for a while goes.
      if store.meshes.count > 64 { store.meshes = store.meshes.filter { $0.value.used > store.clock - 4096 } }
      return made
    }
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
