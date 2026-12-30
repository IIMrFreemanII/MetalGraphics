import CryptoKit
import Foundation

/// The shapes of a scene that is written in pieces, so that each goes only once however often the rest changes. Under `key` in a coder's `userInfo`, meshes and assemblies write only what stands
/// for them, and find themselves here again when they are read. Pictures do the same with `SceneImages`.
public final class SceneShapes: @unchecked Sendable {
  public static let key = CodingUserInfoKey(rawValue: "MetalGraphics.sceneShapes")!

  /// By what stands for them, which for a mesh is its `id` where it was written. Another mesh may be here in its place.
  public var meshes: [UUID: SceneMesh]
  /// By what stands for them. The `id` of an assembly does not: a changed recipe keeps it.
  public private(set) var assemblies: [UUID: AssemblyDefinition]
  /// What was written or read since someone emptied them.
  public var usedMeshes = Set<UUID>(), usedAssemblies = Set<UUID>()
  /// The meshes that were read and are not here. Each came out as `standIn`.
  public var missing = Set<UUID>()
  private var numbers = [ObjectIdentifier: UUID]()
  /// Whether the `id` of an assembly stands for it after all: in one scene all that have the same are the same.
  let isOneScene: Bool

  public init(ofOneScene isOneScene: Bool = false) { (meshes, assemblies, self.isOneScene) = ([:], [:], isOneScene) }

  /// A small triangle, for a mesh that is not there yet.
  public static let standIn = try! SceneMesh(positions: [[0, 0, 0], [0.001, 0, 0], [0, 0.001, 0]], indices: [0, 1, 2])

  /// What stands for an assembly from now on.
  public func number(of definition: AssemblyDefinition) -> UUID {
    if isOneScene {
      assemblies[definition.id] = definition
      return definition.id
    }
    if let number = numbers[ObjectIdentifier(definition)] { return number }
    let number = UUID()
    set(definition, for: number)
    return number
  }
  /// Keeps an assembly under a number that was given elsewhere, or forgets it.
  public func set(_ definition: AssemblyDefinition?, for number: UUID) {
    if let old = assemblies[number] { numbers[ObjectIdentifier(old)] = nil }
    assemblies[number] = definition
    if let definition { numbers[ObjectIdentifier(definition)] = number }
  }

  func write(_ mesh: SceneMesh) {
    meshes[mesh.id] = mesh
    usedMeshes.insert(mesh.id)
  }
  func mesh(_ id: UUID) -> SceneMesh {
    usedMeshes.insert(id)
    if let mesh = meshes[id] { return mesh }
    missing.insert(id)
    return Self.standIn
  }
}

extension PolygonSurface {
  private enum CodingKeys: String, CodingKey { case points, primitives }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    (points, primitives) = try (c.decode([SIMD3<Float>].self, forKey: .points), c.decode([[Int]].self, forKey: .primitives))
  }

  /// For the digest of a scene only that of its numbers: writing out those of a car's recipe takes many times as long as all the rest.
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    guard (encoder.userInfo[SceneShapes.key] as? SceneShapes)?.isOneScene == true else {
      try c.encode(points, forKey: .points)
      return try c.encode(primitives, forKey: .primitives)
    }
    var numbers = [UInt32(points.count)]
    numbers.reserveCapacity(1 + 3 * points.count + primitives.reduce(0) { $0 + 1 + $1.count })
    for p in points {
      numbers.append(p.x.bitPattern)
      numbers.append(p.y.bitPattern)
      numbers.append(p.z.bitPattern)
    }
    for face in primitives {
      numbers.append(UInt32(face.count))
      for corner in face { numbers.append(UInt32(truncatingIfNeeded: corner)) }
    }
    var hash = SHA256()
    numbers.withUnsafeBytes { hash.update(bufferPointer: $0) }
    try c.encode(Data(hash.finalize()), forKey: .points)
  }
}

extension AssemblyInstance {
  private enum CodingKeys: String, CodingKey { case definition, overrides, attachments, take, pushTick, paint, brush, keys, materials }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let shapes = decoder.userInfo[SceneShapes.key] as? SceneShapes {
      let number = try c.decode(UUID.self, forKey: .definition)
      guard let known = shapes.assemblies[number] else {
        throw DecodingError.dataCorruptedError(forKey: .definition, in: c, debugDescription: "The assembly is not here.")
      }
      shapes.usedAssemblies.insert(number)
      definition = known
    } else {
      definition = try c.decode(AssemblyDefinition.self, forKey: .definition)
    }
    overrides = try c.decode([String: Float].self, forKey: .overrides)
    attachments = try c.decode([String: SocketMesh].self, forKey: .attachments)
    take = try c.decodeIfPresent([TargetSample].self, forKey: .take)
    pushTick = try c.decodeIfPresent(Int.self, forKey: .pushTick)
    paint = try c.decodeIfPresent([String: WeightLayer].self, forKey: .paint)
    brush = try c.decodeIfPresent(SkinBrush.self, forKey: .brush)
    keys = try c.decodeIfPresent([String: [RigKey]].self, forKey: .keys)
    materials = try c.decodeIfPresent([String: SceneMaterial].self, forKey: .materials)
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    if let shapes = encoder.userInfo[SceneShapes.key] as? SceneShapes {
      let number = shapes.number(of: definition)
      shapes.usedAssemblies.insert(number)
      try c.encode(number, forKey: .definition)
    } else {
      try c.encode(definition, forKey: .definition)
    }
    try c.encode(overrides, forKey: .overrides)
    try c.encode(attachments, forKey: .attachments)
    try c.encodeIfPresent(take, forKey: .take)
    try c.encodeIfPresent(pushTick, forKey: .pushTick)
    try c.encodeIfPresent(paint, forKey: .paint)
    try c.encodeIfPresent(brush, forKey: .brush)
    try c.encodeIfPresent(keys, forKey: .keys)
    try c.encodeIfPresent(materials, forKey: .materials)
  }
}
