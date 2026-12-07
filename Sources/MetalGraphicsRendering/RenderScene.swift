import Foundation
import simd

/// Unit meshes centered at the origin. The plane lies in XZ. All three span one unit across.
public enum SceneShape: String, Codable, CaseIterable, Sendable {
  case cube, sphere, plane
}

public struct SceneTransform: Codable, Equatable, Sendable {
  public var position: SIMD3<Float>
  /// Euler angles in degrees, applied around local X, then Y, then Z.
  public var rotation: SIMD3<Float>
  public var scale: SIMD3<Float>

  public init(position: SIMD3<Float> = .zero, rotation: SIMD3<Float> = .zero, scale: SIMD3<Float> = .one) {
    self.position = position
    self.rotation = rotation
    self.scale = scale
  }

  public var matrix: simd_float4x4 {
    let radians = rotation * (.pi / 180)
    let x = simd_quatf(angle: radians.x, axis: [1, 0, 0])
    let y = simd_quatf(angle: radians.y, axis: [0, 1, 0])
    let z = simd_quatf(angle: radians.z, axis: [0, 0, 1])
    var result = simd_float4x4(z * y * x)
    result.columns.0 *= scale.x
    result.columns.1 *= scale.y
    result.columns.2 *= scale.z
    result.columns.3 = SIMD4(position, 1)
    return result
  }
}

public struct SceneMaterial: Codable, Equatable, Sendable {
  /// Display sRGB components in 0...1. The renderer converts them to linear light for shading.
  public var baseColor: SIMD3<Float>
  public var roughness: Float
  public var metallic: Float
  /// Display sRGB components in 0...1.
  public var emission: SIMD3<Float>
  /// 0...100. Zero means no glow.
  public var emissionStrength: Float

  public init(baseColor: SIMD3<Float> = [0.48, 0.56, 0.65], roughness: Float = 0.6, metallic: Float = 0,
              emission: SIMD3<Float> = .zero, emissionStrength: Float = 0) {
    self.baseColor = baseColor
    self.roughness = roughness
    self.metallic = metallic
    self.emission = emission
    self.emissionStrength = emissionStrength
  }

  var isValid: Bool {
    baseColor.isFiniteVector && baseColor.min() >= 0 && baseColor.max() <= 1
      && emission.isFiniteVector && emission.min() >= 0 && emission.max() <= 1
      && (0...1).contains(roughness) && (0...1).contains(metallic) && (0...100).contains(emissionStrength)
  }
}

public struct SceneObject: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var name: String
  public var shape: SceneShape
  public var transform: SceneTransform
  public var material: SceneMaterial

  /// Display RGB components in 0...1: the material's base color.
  public var color: SIMD3<Float> {
    get { material.baseColor }
    set { material.baseColor = newValue }
  }

  public init(
    shape: SceneShape, name: String? = nil, id: UUID = UUID(),
    transform: SceneTransform = SceneTransform(), color: SIMD3<Float> = [0.48, 0.56, 0.65]
  ) {
    self.init(shape: shape, name: name, id: id, transform: transform, material: SceneMaterial(baseColor: color))
  }

  public init(
    shape: SceneShape, name: String? = nil, id: UUID = UUID(),
    transform: SceneTransform = SceneTransform(), material: SceneMaterial
  ) {
    self.id = id
    self.shape = shape
    self.name = name ?? shape.rawValue.capitalized
    self.transform = transform
    self.material = material
  }

  private enum CodingKeys: String, CodingKey { case id, name, shape, transform, material, color }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    shape = try c.decode(SceneShape.self, forKey: .shape)
    transform = try c.decode(SceneTransform.self, forKey: .transform)
    if let material = try c.decodeIfPresent(SceneMaterial.self, forKey: .material) {
      self.material = material
    } else {
      // Version 1 files stored only a color.
      material = SceneMaterial(baseColor: try c.decode(SIMD3<Float>.self, forKey: .color))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(name, forKey: .name)
    try c.encode(shape, forKey: .shape)
    try c.encode(transform, forKey: .transform)
    try c.encode(material, forKey: .material)
  }
}

public enum SceneLightKind: String, Codable, CaseIterable, Sendable { case directional, point, spot }

public struct SceneLight: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var name: String
  public var kind: SceneLightKind
  /// Directional: world direction from the scene toward the light. Spot: the direction the
  /// spot shines (from the light into the scene). Unused for point.
  public var direction: SIMD3<Float>
  /// Point and spot.
  public var position: SIMD3<Float>
  /// Display sRGB components in 0...1.
  public var color: SIMD3<Float>
  /// 0...10000.
  public var intensity: Float
  /// 0.01...10000. Point and spot falloff radius.
  public var range: Float
  /// Degrees, outer half-angle 1...89.
  public var spotAngle: Float
  public var castsShadows: Bool

  public static func defaultName(_ kind: SceneLightKind) -> String {
    switch kind {
    case .directional: return "Sun"
    case .point: return "Point Light"
    case .spot: return "Spot Light"
    }
  }

  public init(kind: SceneLightKind, name: String? = nil, id: UUID = UUID(), direction: SIMD3<Float> = [-0.8, 1.2, 0.7],
              position: SIMD3<Float> = [0, 3, 0], color: SIMD3<Float> = [0.95, 0.89, 0.79], intensity: Float? = nil,
              range: Float = 10, spotAngle: Float = 30, castsShadows: Bool = true) {
    self.id = id
    self.name = name ?? Self.defaultName(kind)
    self.kind = kind
    self.direction = direction
    self.position = position
    self.color = color
    self.intensity = intensity ?? (kind == .directional ? 1 : 20)
    self.range = range
    self.spotAngle = spotAngle
    self.castsShadows = castsShadows
  }

  var isValid: Bool {
    guard direction.isFiniteVector, position.isFiniteVector, color.isFiniteVector,
          color.min() >= 0, color.max() <= 1,
          (0...10000).contains(intensity), (0.01...10000).contains(range), (1...89).contains(spotAngle) else { return false }
    if kind != .point, simd_length_squared(direction) == 0 || !simd_length_squared(direction).isFinite { return false }
    return true
  }
}

/// A portable scene document. Viewport camera and editor selection belong to the host.
public struct RenderScene: Equatable, Sendable {
  public static let maxLights = 8
  public static let defaultLightDirection: SIMD3<Float> = [-0.8, 1.2, 0.7]

  public var objects: [SceneObject]
  /// At most `maxLights`.
  public var lights: [SceneLight]
  public var shadowsEnabled: Bool

  /// Compatibility: the first directional light's direction (from the scene toward the light).
  /// Setting it appends a default Sun when the scene has no directional light.
  public var lightDirection: SIMD3<Float> {
    get { lights.first { $0.kind == .directional }?.direction ?? Self.defaultLightDirection }
    set {
      if let index = lights.firstIndex(where: { $0.kind == .directional }) {
        lights[index].direction = newValue
      } else {
        lights.append(SceneLight(kind: .directional, direction: newValue))
      }
    }
  }

  public init(objects: [SceneObject] = [], lightDirection: SIMD3<Float> = [-0.8, 1.2, 0.7], shadowsEnabled: Bool = true) {
    self.init(objects: objects, lights: [SceneLight(kind: .directional, direction: lightDirection)],
              shadowsEnabled: shadowsEnabled)
  }

  public init(objects: [SceneObject], lights: [SceneLight], shadowsEnabled: Bool = true) {
    self.objects = objects
    self.lights = lights
    self.shadowsEnabled = shadowsEnabled
  }

  public static var starter: Self {
    Self(objects: [
      SceneObject(shape: .cube, name: "Cube",
                  transform: .init(position: [-1.05, 0.7, 0], rotation: [0, 15, 0], scale: .init(repeating: 1.4)),
                  color: [0.76, 0.29, 0.12]),
      SceneObject(shape: .sphere, name: "Sphere",
                  transform: .init(position: [1.05, 0.85, 0.25], scale: .init(repeating: 1.7)),
                  color: [0.16, 0.45, 0.64]),
      SceneObject(shape: .plane, name: "Ground",
                  transform: .init(scale: [12, 1, 12]), color: [0.38, 0.4, 0.44]),
    ], lights: [SceneLight(kind: .directional, name: "Sun", direction: [-0.8, 1.2, 0.7],
                           color: [0.95, 0.89, 0.79], intensity: 1)])
  }

  private struct FileContents: Codable {
    var version: Int
    var objects: [SceneObject]
    var lights: [SceneLight]?
    var lightDirection: SIMD3<Float>?
    var shadowsEnabled: Bool
  }

  private struct FileError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  public static func load(from url: URL) throws -> Self {
    let data = try Data(contentsOf: url)
    // Read the version before decoding version-specific fields.
    struct Header: Decodable { let version: Int }
    let version = try JSONDecoder().decode(Header.self, from: data).version
    guard version == 1 || version == 2 else { throw FileError(message: "Unsupported scene file version \(version).") }
    let file = try JSONDecoder().decode(FileContents.self, from: data)
    let scene: Self
    if version == 1 {
      guard let direction = file.lightDirection else { throw FileError(message: "The scene file has no light direction.") }
      scene = Self(objects: file.objects, lightDirection: direction, shadowsEnabled: file.shadowsEnabled)
    } else {
      scene = Self(objects: file.objects, lights: file.lights ?? [], shadowsEnabled: file.shadowsEnabled)
    }
    try scene.validate()
    return scene
  }

  public func save(to url: URL) throws {
    try validate()
    let file = FileContents(version: 2, objects: objects, lights: lights, lightDirection: nil, shadowsEnabled: shadowsEnabled)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(file).write(to: url, options: .atomic)
  }

  private func validate() throws {
    guard lights.count <= Self.maxLights else {
      throw FileError(message: "A scene holds at most \(Self.maxLights) lights.")
    }
    var lightIDs = Set<UUID>()
    for light in lights {
      guard lightIDs.insert(light.id).inserted else { throw FileError(message: "Two lights have the same ID.") }
      guard light.isValid else { throw FileError(message: "Invalid light \(light.name).") }
    }
    var ids = Set<UUID>()
    for object in objects {
      guard ids.insert(object.id).inserted else { throw FileError(message: "Two objects have the same ID.") }
      let transform = object.transform
      guard transform.position.isFiniteVector, transform.rotation.isFiniteVector, transform.scale.isFiniteVector,
            transform.scale.x != 0, transform.scale.y != 0, transform.scale.z != 0 else {
        throw FileError(message: "Invalid transform on \(object.name).")
      }
      guard object.material.isValid else { throw FileError(message: "Invalid material on \(object.name).") }
    }
  }
}

extension SIMD3<Float> {
  var isFiniteVector: Bool { x.isFinite && y.isFinite && z.isFinite }
}
