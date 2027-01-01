import CryptoKit
import Foundation
import simd
import MetalGraphicsEffects
import MetalGraphicsGeometry
import MetalGraphicsMachines
import MetalGraphicsPhysics

/// Unit meshes centered at the origin. The plane lies in XZ. All three span one unit across.
public enum SceneShape: String, Codable, CaseIterable, Sendable {
  case cube, sphere, plane, mesh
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

  /// How it is turned.
  public var turn: simd_quatf {
    let radians = rotation * (.pi / 180)
    let x = simd_quatf(angle: radians.x, axis: [1, 0, 0])
    let y = simd_quatf(angle: radians.y, axis: [0, 1, 0])
    let z = simd_quatf(angle: radians.z, axis: [0, 0, 1])
    return z * y * x
  }

  public var matrix: simd_float4x4 {
    var result = simd_float4x4(turn)
    result.columns.0 *= scale.x
    result.columns.1 *= scale.y
    result.columns.2 *= scale.z
    result.columns.3 = SIMD4(position, 1)
    return result
  }
}

extension SceneTransform {
  /// `part` of the way to another place, turning the short way round.
  public func mixed(with other: SceneTransform, _ part: Float) -> SceneTransform {
    guard self != other, part != 0 else { return self }
    let turn = rotation == other.rotation ? rotation : euler(simd_slerp(degrees(rotation), degrees(other.rotation), part))
    return SceneTransform(position: simd_mix(position, other.position, .init(repeating: part)), rotation: turn, scale: simd_mix(scale, other.scale, .init(repeating: part)))
  }
  private func degrees(_ v: SIMD3<Float>) -> simd_quatf { MetalGraphicsRendering.rotation(v) }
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
  public var transmission: Float?
  public var ior: Float?
  /// How far the light that passes through spreads, 0...1. Nil is clear glass.
  public var transmissionRoughness: Float?
  /// Clear lacquer over the surface, 0...1, with a roughness of its own (0.03 when nil).
  public var coat: Float?
  public var coatRoughness: Float?
  /// How much highlights stretch across the grain, 0...1. The grain runs along this axis of the
  /// object (x when nil), or around it when `turned`.
  public var anisotropy: Float?
  public var grain: SIMD3<Float>?
  public var turned: Bool?
  /// The soft glow of cloth, 0...1: fibres that stand up catch the light at the edge of a shape. It has a
  /// colour of its own (display sRGB, white when nil), and the rougher it is the wider it spreads (0.5 when nil).
  public var sheen: Float?
  public var sheenColor: SIMD3<Float>?
  public var sheenRoughness: Float?
  /// How much of the light goes into the surface and comes out beside, 0...1, as in skin and wax. It
  /// takes on the base colour on its way. Meant for closed meshes.
  public var subsurface: Float?
  /// How far red, green and blue go in there, in metres. `SceneMaterial.skinReach` when nil.
  public var subsurfaceRadius: SIMD3<Float>?
  /// What light of each colour loses in a metre of what lets it through, as it does in water or tinted glass: after that far e⁻ˣ of it is left. Nil loses none.
  public var absorption: SIMD3<Float>?
  public static let skinReach: SIMD3<Float> = [0.0037, 0.0014, 0.0007]
  /// Coloured varnish, flakes, thin films and more, which only the path tracer on NVIDIA GPUs draws.
  public var layers: SurfaceLayers?
  public var graph: MaterialGraph?
  /// Turns the graph's height into real relief. Nil keeps it to bumps, which only tilt the light.
  public var relief: MaterialRelief?
  public var emissionMap: SceneImage?
  public var baseMap: SceneImage?
  public var metalRoughMap: SceneImage?
  /// Red leans to the right. Green leans up in a picture with the role `normal`, as in files, and down, as texture coordinates count, in one without a role, as `SurfaceModel.bakeNormals` makes it.
  public var normalMap: SceneImage?
  /// A picture that says how much of the surface is there (`SceneImage.Role.opacity`), over `SurfaceLayers.opacity`. Only the path tracer on NVIDIA GPUs draws holes.
  public var opacityMap: SceneImage?

  public init(baseColor: SIMD3<Float> = [0.48, 0.56, 0.65], roughness: Float = 0.6, metallic: Float = 0,
              emission: SIMD3<Float> = .zero, emissionStrength: Float = 0) {
    self.baseColor = baseColor
    self.roughness = roughness
    self.metallic = metallic
    self.emission = emission
    self.emissionStrength = emissionStrength
  }

  var isValid: Bool {
    (0...1).contains(transmission ?? 0) && (1...3).contains(ior ?? 1.5)
      && [transmissionRoughness, coat, coatRoughness, anisotropy, sheen, sheenRoughness, subsurface].allSatisfy { (0...1).contains($0 ?? 0) }
      && relief?.isValid != false && layers?.isValid != false
      && sheenColor.map { $0.isFiniteVector && $0.min() >= 0 && $0.max() <= 1 } != false
      && absorption.map { $0.isFiniteVector && $0.min() >= 0 && $0.max() <= 100_000 } != false
      && subsurfaceRadius.map { $0.isFiniteVector && $0.min() >= 0.000001 && $0.max() <= 1 } != false
      && grain.map { $0.isFiniteVector && simd_length($0) > 1e-6 } != false
      && [baseMap, metalRoughMap, normalMap, emissionMap, opacityMap].allSatisfy { $0?.valid != false }
      && baseColor.isFiniteVector && baseColor.min() >= 0 && baseColor.max() <= 1
      && emission.isFiniteVector && emission.min() >= 0 && emission.max() <= 1
      && (0...1).contains(roughness) && (0...1).contains(metallic) && (0...100).contains(emissionStrength)
  }
}

extension SceneMaterial {
  var isLayered: Bool { transmissionRoughness != nil || coat != nil || coatRoughness != nil || anisotropy != nil || grain != nil || turned != nil || relief != nil
    || sheen != nil || subsurface != nil }

  /// The material of a recipe or preset. Its graph is checked here.
  public init(_ finish: SurfaceFinish) throws {
    self.init(baseColor: finish.color, roughness: finish.roughness, metallic: finish.metallic,
              emission: finish.emission ?? .zero, emissionStrength: finish.strength ?? 0)
    transmission = finish.transmission
    transmissionRoughness = finish.transmissionRoughness
    ior = finish.ior
    coat = finish.coat
    coatRoughness = finish.coatRoughness
    anisotropy = finish.anisotropy
    grain = finish.grain
    turned = finish.turned
    sheen = finish.sheen
    sheenColor = finish.sheenColor
    sheenRoughness = finish.sheenRoughness
    subsurface = finish.subsurface
    subsurfaceRadius = finish.subsurfaceRadius
    relief = finish.relief
    layers = finish.layers
    if let graph = finish.graph { self = try graph.resolve(self) }
    guard isValid else { throw StudioError.invalid("Invalid surface finish.") }
  }
}

public struct SceneBody: Hashable, Sendable {
  /// The object that is the assembly.
  public let root: UUID
  let link: Int
}

/// How smoke and fire meet an object.
public struct SceneAirMark: Codable, Equatable, Hashable, Sendable {
  /// Whether air flows around it. Nil leaves that to who works the air out.
  public var stirs: Bool?
  /// Whether it catches fire.
  public var burns: Bool
  /// For ground: whether dust comes up where wheels, feet and falling things meet it. Nil is no.
  public var dusty: Bool?
  public init(stirs: Bool? = nil, burns: Bool = false, dusty: Bool? = nil) {
    self.stirs = stirs
    self.burns = burns
    self.dusty = dusty
  }
}

public struct SceneObject: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var name: String
  public var shape: SceneShape
  public var mesh: SceneMesh?
  public var generator: GeneratorInstance?
  public var physics: RigidSettings?
  public var clip: AnimationClip?
  public var rig: MotionRig?
  public var assembly: AssemblyInstance?
  public var anatomyLayer: AnatomyLayer?
  public var grasps: [Grasp]?
  /// For a vehicle: the way its driver follows.
  public var path: DrivePath?
  /// Smoke that comes from here. The object says where; its shape is not drawn.
  public var effect: EffectGraph?
  /// Hair that grows on another object. This one stands for it; its shape is not drawn.
  public var groom: SceneGroom?
  /// How the smoke and the fire of the effects around meet it. Nil as usual.
  public var air: SceneAirMark?
  /// Whether hair that moves stays out of it.
  public var stopsHair = false
  /// By whom it is seen. Nil is by all.
  public var seen: ObjectSeen?
  /// Whether it is there for a thing that the scene's photograph (`StudioWorld.photo`) shows. The camera sees the photograph in its place then, with the shadows, the reflections and the light of
  /// all else on it, and for mirrors it looks like the photograph too. Without a photograph it is a thing like all others.
  public var standsIn = false
  /// Only in a posed scene, where lamps ask for it that shine on some things only: the object that it is a part of, and for a copy that of which it is one and that on which it stands. Never saved.
  public var kin: [UUID] = []
  /// For the copies that an operation made: what stands for them in place of their id, which is another one in every picture. Never saved.
  var family: UInt32?
  /// What is done to its mesh, step by step. `setOperations` and `workOut` change it.
  public internal(set) var operations: ObjectOperations?
  /// What the operations have put on it: other objects, many times.
  public var copies: [ObjectCopies] = []
  public internal(set) var deformation: VertexMotion?
  /// What the controls of an assembly set of its material: the `driven` nodes of the graph, by name. Set by a pose, never saved.
  public internal(set) var driven: [String: Float]?
  /// Objects with an equal body move together, as the parts on one joint of an assembly do. The renderer
  /// traces them as one shape, which is much quicker than one by one. It checks that they do stay together.
  /// Set by a pose, never saved.
  public internal(set) var body: SceneBody?
  /// What a machine's state shows on it. Set by a pose, never saved.
  public var state: SurfaceState?
  /// Its triangles, for water that the GPU makes. Set by the renderer for what `RenderScene.water` has.
  var fluid: FluidRoom?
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

  private enum CodingKeys: String, CodingKey { case id, name, shape, transform, material, color, mesh, generator, physics, rig, assembly, anatomyLayer, grasps, clip, path, effect, groom, air, stopsHair, seen, standsIn, operations, copies }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    mesh = try c.decodeIfPresent(SceneMesh.self, forKey: .mesh)
    try mesh?.validate()
    generator = try c.decodeIfPresent(GeneratorInstance.self, forKey: .generator)
    try generator?.validate()
    // Files from before the wireframe drew whole faces do not say how they were cut.
    if let old = mesh, old.inner.isEmpty, let inner = generator?.definition.geometry.surface?.innerSides(old.indices) { mesh?.inner = inner }
    assembly = try c.decodeIfPresent(AssemblyInstance.self, forKey: .assembly)
    try assembly?.validate()
    anatomyLayer = try c.decodeIfPresent(AnatomyLayer.self, forKey: .anatomyLayer)
    grasps = try c.decodeIfPresent([Grasp].self, forKey: .grasps)
    path = try c.decodeIfPresent(DrivePath.self, forKey: .path)
    try path?.validate()
    effect = try c.decodeIfPresent(EffectGraph.self, forKey: .effect)
    try effect?.validate()
    groom = try c.decodeIfPresent(SceneGroom.self, forKey: .groom)
    air = try c.decodeIfPresent(SceneAirMark.self, forKey: .air)
    stopsHair = try c.decodeIfPresent(Bool.self, forKey: .stopsHair) ?? false
    seen = try c.decodeIfPresent(ObjectSeen.self, forKey: .seen)
    standsIn = try c.decodeIfPresent(Bool.self, forKey: .standsIn) ?? false
    operations = try c.decodeIfPresent(ObjectOperations.self, forKey: .operations)
    copies = try c.decodeIfPresent([ObjectCopies].self, forKey: .copies) ?? []
    physics = try c.decodeIfPresent(RigidSettings.self, forKey: .physics)
    clip = try c.decodeIfPresent(AnimationClip.self, forKey: .clip)
    rig = try c.decodeIfPresent(MotionRig.self, forKey: .rig)
    try rig?.validate()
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
    try c.encodeIfPresent(mesh, forKey: .mesh)
    try c.encodeIfPresent(assembly, forKey: .assembly)
    try c.encodeIfPresent(anatomyLayer, forKey: .anatomyLayer)
    try c.encodeIfPresent(grasps, forKey: .grasps)
    try c.encodeIfPresent(path, forKey: .path)
    try c.encodeIfPresent(effect, forKey: .effect)
    try c.encodeIfPresent(groom, forKey: .groom)
    try c.encodeIfPresent(air, forKey: .air)
    if stopsHair { try c.encode(true, forKey: .stopsHair) }
    try c.encodeIfPresent(seen, forKey: .seen)
    if standsIn { try c.encode(true, forKey: .standsIn) }
    try c.encodeIfPresent(operations, forKey: .operations)
    if !copies.isEmpty { try c.encode(copies, forKey: .copies) }
    try c.encodeIfPresent(physics, forKey: .physics)
    try c.encodeIfPresent(clip, forKey: .clip)
    try c.encodeIfPresent(rig, forKey: .rig)
    try c.encodeIfPresent(generator, forKey: .generator)
    try c.encode(shape, forKey: .shape)
    try c.encode(transform, forKey: .transform)
    try c.encode(material, forKey: .material)
  }
}

/// `area` is a rectangle and `disc` an ellipse, both of `size`. A `tube` glows along `direction`.
public enum SceneLightKind: String, Codable, CaseIterable, Sendable { case directional, point, spot, area, disc, tube }

public struct SceneLight: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var name: String
  public var kind: SceneLightKind
  /// Directional: world direction from the scene toward the light. Spot, area and disc: the direction
  /// they shine (from the light into the scene). Tube: along it. Unused for point.
  public var direction: SIMD3<Float>
  /// Of all but a directional light. On a thing (`mount`) it and `direction` are in the space of that.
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
  /// Metres, of an area and a disc: how wide it is along its left, and how high.
  public var size: SIMD2<Float>?
  /// Degrees, how wide a sun is in the sky, 0...90. Nil is a point, whose shadows have a sharp edge.
  public var angle: Float?
  /// Metres, how large a bulb or a spot is, 0...100. Nil is a point. Of a tube, how thick: nil is `tubeRadius`.
  public var radius: Float?

  // All of the following came with version 14 of a scene file, and nil is as before.
  /// Whether it is off: `isOn` says it.
  var off: Bool?
  /// Kelvin, 1000...12000: the colour that a glowing body or daylight of that temperature has. `color` is then a filter over it.
  public var temperature: Float?
  /// Metres, of a tube, 0.01...1000. Nil is `tubeLength`.
  public var length: Float?
  /// Of a spot: how strong it is in each direction. In the brightest it gives `intensity`. `spotAngle` does not count then.
  public var profile: LampBeam?
  /// A slide in front of a spot, over all of its cone, or what an area or a disc shows. White lets all light through.
  public var picture: SceneImage?
  /// What cuts its beam, for all kinds but a directional light.
  public var doors: BarnDoors?
  /// Degrees, how wide an area or a disc spreads its light, 1...180. Nil is 180: to all sides, as from paper. Less is as with a grid before it, and in its middle as bright as without.
  public var spread: Float?
  /// Degrees, how far the lamp is turned round its direction, clockwise as seen from behind it.
  public var roll: Float?
  /// What it sits on. It goes with that, and with its copies.
  public var mount: LampMount?
  /// Which objects it shines on, and which of them throw shadows in its light. Nil is all.
  public var lights: ObjectSet?, shadows: ObjectSet?
  /// Lamps with the same name share a layer when a picture is taken apart into its lights. Nil is one of its own.
  public var layer: String?
  /// Of a spot without a `profile`: over how much of its cone, from the edge inwards, its light fades, 0...1. Nil is `usualSoftness`, 0 ends at once. It came with version 19.
  public var softness: Float?

  /// The size of a real sun and a real bulb.
  public static let sunAngle: Float = 0.53, bulbRadius: Float = 0.03

  /// Gives a new lamp the size of a real one.
  public mutating func giveSize() {
    switch kind {
    case .directional: angle = Self.sunAngle
    case .point, .spot: radius = Self.bulbRadius
    case .tube: (length, radius) = (Self.tubeLength, Self.tubeRadius)
    case .area, .disc: break
    }
  }

  public static func defaultName(_ kind: SceneLightKind) -> String {
    switch kind {
    case .directional: return "Sun"
    case .point: return "Point Light"
    case .spot: return "Spot Light"
    case .area: return "Area Light"
    case .disc: return "Disc Light"
    case .tube: return "Tube Light"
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
    if let size, !(size.min() > 0 && size.max() <= 10000 && size.x.isFinite && size.y.isFinite) { return false }
    if let angle, !(0...90).contains(angle) { return false }
    if let radius, !(0...100).contains(radius) { return false }
    if problem != nil || picture?.valid == false { return false }
    guard direction.isFiniteVector, position.isFiniteVector, color.isFiniteVector,
          color.min() >= 0, color.max() <= 1,
          (0...10000).contains(intensity), (0.01...10000).contains(range), (1...89).contains(spotAngle) else { return false }
    if kind != .point, simd_length_squared(direction) == 0 || !simd_length_squared(direction).isFinite { return false }
    return true
  }
}

/// A portable scene document. Viewport camera and editor selection belong to the host.
public struct RenderScene: Equatable, Sendable {
  public var timing = ShotTiming()
  var rigidPose: SceneRigidPose?
  /// Only in a posed scene: where the assemblies stand whose parts are among `objects`, by their id. Never saved.
  public var roots = [UUID: SceneTransform]()
  /// What its vehicles have left behind: marks on the road.
  public internal(set) var traces = [RoadTraces]()
  /// The hair as it stands now. Never saved: a groom makes it.
  public var hair = [SceneHair]()
  /// The smoke that the air carries, as it stands now. Never saved: its effects make it.
  public var smoke = [SceneSmoke]()
  /// The water as it stands now. Never saved either.
  public var water = [SceneWater]()
  /// The rain as it falls now, whose drops are made for whoever looks. Never saved either.
  public var rain = [SceneRain]()
  /// What rain leaves on it as it stands now. Never saved either.
  public var wetness: SceneWetness?
  /// The most lights that a scene keeps. Metal draws `mostDrawnLights` of them, renders on NVIDIA GPUs all.
  public static let maxLights = 256
  public static let mostDrawnLights = 8
  public static let defaultLightDirection: SIMD3<Float> = [-0.8, 1.2, 0.7]

  public var objects: [SceneObject]
  public var world: StudioWorld?
  /// How much is heard of each kind of sound its machines make.
  public var mix = SoundMix()
  /// How its solid bodies are worked out. Nil for a scene that was saved before there was a choice: they move as they did then, by `RigidWorld`.
  public var bodies: BodySettings?
  /// At most `maxLights`.
  public var lights: [SceneLight]
  public var shadowsEnabled: Bool
  /// Cameras that are kept under names, at most `mostCameras`. No picture shows them.
  public var cameras = [SceneCamera]()
  public static let mostCameras = 64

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
    var timing: ShotTiming?
    var world: StudioWorld?
    var mix: SoundMix?
    var bodies: BodySettings?
    var version: Int
    var objects: [SceneObject]
    var lights: [SceneLight]?
    var lightDirection: SIMD3<Float>?
    var shadowsEnabled: Bool
    var cameras: [SceneCamera]?

    private enum CodingKeys: String, CodingKey { case timing, world, mix, bodies, version, objects, lights, lightDirection, shadowsEnabled, cameras, images }
    init(timing: ShotTiming?, world: StudioWorld?, mix: SoundMix?, bodies: BodySettings?, version: Int, objects: [SceneObject], lights: [SceneLight]?, shadowsEnabled: Bool, cameras: [SceneCamera]?) {
      self.timing = timing
      self.world = world
      self.mix = mix
      self.bodies = bodies
      self.version = version
      self.objects = objects
      self.lights = lights
      self.shadowsEnabled = shadowsEnabled
      self.cameras = cameras
    }
    /// The pictures come first when reading and last when writing: the materials between name them.
    init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      if let images = try c.decodeIfPresent([SceneImages.Whole].self, forKey: .images) {
        let known = decoder.userInfo[SceneImages.key] as? SceneImages
        for whole in images { known?.all[whole.image.id] = whole.image }
      }
      timing = try c.decodeIfPresent(ShotTiming.self, forKey: .timing)
      world = try c.decodeIfPresent(StudioWorld.self, forKey: .world)
      mix = try c.decodeIfPresent(SoundMix.self, forKey: .mix)
      bodies = try c.decodeIfPresent(BodySettings.self, forKey: .bodies)
      version = try c.decode(Int.self, forKey: .version)
      objects = try c.decode([SceneObject].self, forKey: .objects)
      lights = try c.decodeIfPresent([SceneLight].self, forKey: .lights)
      lightDirection = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .lightDirection)
      shadowsEnabled = try c.decode(Bool.self, forKey: .shadowsEnabled)
      cameras = try c.decodeIfPresent([SceneCamera].self, forKey: .cameras)
    }
    func encode(to encoder: any Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encodeIfPresent(timing, forKey: .timing)
      try c.encodeIfPresent(world, forKey: .world)
      try c.encodeIfPresent(mix, forKey: .mix)
      try c.encodeIfPresent(bodies, forKey: .bodies)
      try c.encode(version, forKey: .version)
      try c.encode(objects, forKey: .objects)
      try c.encodeIfPresent(lights, forKey: .lights)
      try c.encodeIfPresent(lightDirection, forKey: .lightDirection)
      try c.encode(shadowsEnabled, forKey: .shadowsEnabled)
      try c.encodeIfPresent(cameras, forKey: .cameras)
      if let known = encoder.userInfo[SceneImages.key] as? SceneImages, !known.all.isEmpty {
        let images = known.all.values.sorted { $0.id.uuidString < $1.id.uuidString }
        try c.encode(images.map(SceneImages.Whole.init), forKey: .images)
      }
    }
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
    guard (1...24).contains(version) else { throw FileError(message: "Unsupported scene file version \(version).") }
    let decoder = JSONDecoder()
    decoder.userInfo[SceneImages.key] = SceneImages()
    let file = try decoder.decode(FileContents.self, from: data)
    var scene: Self
    if version == 1 {
      guard let direction = file.lightDirection else { throw FileError(message: "The scene file has no light direction.") }
      scene = Self(objects: file.objects, lightDirection: direction, shadowsEnabled: file.shadowsEnabled)
    } else {
      scene = Self(objects: file.objects, lights: file.lights ?? [], shadowsEnabled: file.shadowsEnabled)
    }
    scene.timing = file.timing ?? ShotTiming()
    scene.world = file.world
    scene.mix = file.mix ?? SoundMix()
    scene.bodies = file.bodies
    scene.cameras = file.cameras ?? []
    try scene.validate()
    var shared=[UUID:AssemblyDefinition]()
    for i in scene.objects.indices {
      guard let a=scene.objects[i].assembly else {continue}
      let id=a.definition.id
      if let existing=shared[id] {
        scene.objects[i].assembly=try AssemblyInstance(existing,overrides:a.overrides,attachments:a.attachments,take:a.take,pushTick:a.pushTick,paint:a.paint,brush:a.brush,keys:a.keys,materials:a.materials)
      } else {shared[id]=a.definition}
    }
    return scene
  }

  /// Whether the scene holds what an app from before version 24 would lose or fail to read: what is soft all through, what is blown up, and the fabrics for that.
  private var isSoft: Bool { objects.contains { $0.physics.map { $0.soft != nil || $0.cloth?.gas != nil } == true } }
  /// Whether the scene holds what an app from before version 23 would lose: cloth.
  private var hasCloth: Bool { objects.contains { $0.physics?.cloth != nil } }
  /// Whether the scene holds what an app from before version 22 would lose or fail to read: ropes, and joints that are solved at once.
  private var hasLinks: Bool {
    objects.contains { $0.physics.map { $0.rope != nil || $0.joints.contains { bodies?.linked == true || $0.needsLinks } } == true }
  }
  /// Whether the scene holds what an app from before version 21 would lose or fail to read: solid bodies that are met as they are, that hold to each other each by itself, pieces and copies that are
  /// bodies, and those of what moves by itself.
  private var pushesOrBreaks: Bool {
    let asShown = bodies?.asShown == true, copied = asShown ? Set(objects.lazy.flatMap { $0.copies.map(\.of) }) : []
    return objects.contains { object in
      if object.clip.map({ $0.copyCount > 0 }) == true { return true }
      guard let physics = object.physics else { return false }
      return physics.proxy == .exact || asShown && physics.proxy == .automatic && object.mesh != nil || physics.pieces == true || physics.bond?.tension != nil || object.movesByItself
        || copied.contains(object.id)
    }
  }
  /// Whether the scene holds what an app from before version 19 would lose or fail to read: colours at the points of a mesh, and a second set of its texture coordinates.
  private var isPainted: Bool {
    func has(_ mesh: SceneMesh?) -> Bool { mesh.map { !$0.uv2.isEmpty || !$0.colors.isEmpty } == true }
    return hasMaterial { $0.isPainted || $0.isSecond } || objects.contains { has($0.mesh) || has($0.startMesh) }
  }
  /// Whether the scene holds what an app from before version 18 would lose or fail to read: glass that throws light about inside, and clouds.
  private var holdsClouds: Bool {
    objects.contains { $0.effect?.isCloud == true } || hasMaterial { material in material.layers.map { $0.scatterDepth != nil || $0.scatterColor != nil || $0.scatterOnwards != nil } == true }
  }
  /// Whether the scene holds what an app from before version 17 cannot draw: copies of whole assemblies, and of things with copies on them.
  private var copiesWholes: Bool {
    let copied = Set(objects.lazy.flatMap { $0.copies.map(\.of) })
    return !copied.isEmpty && objects.contains { copied.contains($0.id) && ($0.assembly != nil || !$0.copies.isEmpty) }
  }
  /// Whether the scene holds what an app from before version 16 would lose: a photograph, and what stands in for its things.
  private var isPhotographed: Bool { world?.photo != nil || objects.contains(where: \.standsIn) }
  /// Whether the scene holds what an app from before version 15 would lose or fail to read: another look for each copy, and pictures in patches.
  private var varies: Bool { hasMaterial { $0.graph?.nodes.contains { $0.kind == .varied || $0.settings?["patches"] != nil } == true } }
  /// Whether the scene holds what an app from before version 14 would lose or fail to read: more than eight lamps, what these are and do besides shining on everything, and who sees an object.
  private var hasLamps: Bool { lights.count > 8 || lights.contains(where: \.isRich) || objects.contains { $0.seen != nil } }
  /// Whether the scene holds what an app from before version 12 would lose or fail to read: a sky worked out from a few numbers, what only a camera sees, mist, the layers of surfaces, and holes.
  private var isLayered: Bool {
    world?.made != nil || world?.backdrop != nil || world?.mist != nil || hasMaterial { $0.layers != nil || $0.graph?.feedsLayers == true || $0.opacityMap != nil }
  }
  /// Whether any material of the scene is so, also one that a part of an assembly has.
  private func hasMaterial(_ isSo: (SceneMaterial) -> Bool) -> Bool {
    objects.contains { object in
      isSo(object.material) || object.assembly.map { ($0.materials ?? [:]).values.contains(where: isSo) || $0.definition.materials.values.contains(where: isSo) } == true
    }
  }
  /// Whether the scene holds what an app from before version 11 cannot read: hair that moves, what stops it, and clips that bend many points.
  private var movesHair: Bool { objects.contains { $0.stopsHair || $0.clip?.isPacked == true || $0.groom?.graph.nodes.contains { $0.kind == .simulate } == true } }
  /// Whether the scene holds what an app from before version 5 would lose or fail to read: relief, the
  /// patterns that came with it, cloth and skin, pictures of a file or large ones, and meshes saved as bytes.
  private var isRecent: Bool {
    func large(_ image: SceneImage?) -> Bool { image.map { $0.file != nil || $0.pixels.count >= 65536 } == true }
    func recent(_ material: SceneMaterial) -> Bool {
      material.relief != nil || material.sheen != nil || material.subsurface != nil || [material.baseMap, material.metalRoughMap, material.normalMap, material.emissionMap].contains(where: large)
        || material.graph?.nodes.contains { [.bands, .knurl, .weave, .image].contains($0.kind) || !Set($0.inputs.keys).isDisjoint(with: ["normal", "sheen", "sheenRoughness", "subsurface"]) } == true
    }
    return large(world?.image) || objects.contains { object in
      recent(object.material) || object.mesh?.isPacked == true || object.startMesh?.isPacked == true
        || object.assembly.map { assembly in
          (assembly.materials ?? [:]).values.contains(where: recent) || assembly.definition.materials.values.contains(where: recent)
            || assembly.definition.meshes.values.contains(where: \.isPacked)
        } == true
    }
  }

  /// Whether a material has nodes that an app from before version 8 does not know.
  private var isDriven: Bool {
    hasMaterial { $0.graph?.nodes.contains { $0.kind == .driven || $0.kind == .dot } == true }
  }

  /// What a file of it holds.
  private var contents: FileContents {
    let studio = world != nil || objects.contains { $0.physics != nil || $0.assembly != nil || $0.rig != nil || $0.mesh != nil || $0.material.graph != nil || $0.material.transmission != nil || $0.material.ior != nil || $0.material.isLayered || $0.material.emissionMap != nil || $0.material.baseMap != nil || $0.material.normalMap != nil || $0.material.metalRoughMap != nil } || lights.contains { $0.kind == .area }
    let animated = timing != ShotTiming() || objects.contains { $0.clip != nil }
    return FileContents(timing: animated ? timing : nil, world: world, mix: mix == SoundMix() ? nil : mix, bodies: bodies, version: isSoft ? 24 : hasCloth ? 23 : hasLinks ? 22 : pushesOrBreaks ? 21 : bodies != nil ? 20 : isPainted || lights.contains { $0.softness != nil } ? 19 : holdsClouds ? 18 : copiesWholes ? 17 : isPhotographed ? 16 : varies ? 15 : hasLamps ? 14 : !cameras.isEmpty ? 13 : isLayered ? 12 : movesHair ? 11 : objects.contains { $0.groom != nil } ? 10 : objects.contains { $0.air != nil } ? 9 : isDriven ? 8 : objects.contains { $0.operations != nil || $0.mesh?.isPlaced == true } ? 7 : objects.contains { $0.effect != nil } ? 6 : isRecent ? 5 : animated ? 4 : studio ? 3 : 2, objects: objects, lights: lights, shadowsEnabled: shadowsEnabled, cameras: cameras.isEmpty ? nil : cameras)
  }
  /// Each picture is written once, whatever shows it.
  private func encoder(sharingPictures: Bool) -> JSONEncoder {
    let encoder = JSONEncoder()
    if sharingPictures { encoder.userInfo[SceneImages.key] = SceneImages() }
    // Only a `varied` node asks what a copy is called.
    if !hasMaterial(\.isVaried) { encoder.userInfo[CopyPlaces.leavesNamesOut] = true }
    return encoder
  }

  public func save(to url: URL) throws {
    try validate()
    // Older apps look for the pixels in each material.
    let file = contents, encoder = encoder(sharingPictures: file.version >= 5)
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(file).write(to: url, options: .atomic)
  }
  /// Tells the scene from every other, and is the same for one that was saved and opened again. A digest of its file would do as well, but a car has 30 million numbers: here they go in as they are,
  /// which is about fifty times as fast as writing them out.
  public func digest() throws -> Data {
    try validate()
    let shapes = SceneShapes(ofOneScene: true), encoder = encoder(sharingPictures: true)
    encoder.userInfo[SceneShapes.key] = shapes
    encoder.outputFormatting = .sortedKeys
    var hash = SHA256()
    hash.update(data: try encoder.encode(contents))
    for (_, assembly) in shapes.assemblies.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { hash.update(data: try encoder.encode(assembly)) }
    for (_, mesh) in shapes.meshes.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { try mesh.add(to: &hash, encoder) }
    return Data(hash.finalize())
  }

  public func validate() throws {
    try timing.validate()
    try validateGrasps()
    if let world, !world.strength.isFinite || world.strength < 0 || !world.rotation.isFinite || world.image?.valid == false { throw FileError(message: "Invalid environment.") }
    try world?.made?.validate()
    if let bodies, !bodies.isValid { throw FileError(message: "Invalid small steps for its solid bodies.") }
    if let backdrop = world?.backdrop, !backdrop.isValid { throw FileError(message: "Invalid backdrop.") }
    if let problem = world?.mist?.problem { throw FileError(message: "Invalid mist: \(problem)") }
    if let problem = world?.photo?.problem { throw FileError(message: "Invalid photograph: \(problem)") }
    guard lights.count <= Self.maxLights else {
      throw FileError(message: "A scene holds at most \(Self.maxLights) lights.")
    }
    var lightIDs = Set<UUID>()
    for light in lights {
      guard lightIDs.insert(light.id).inserted else { throw FileError(message: "Two lights have the same ID.") }
      guard light.isValid else { throw FileError(message: "Invalid light \(light.name).\(light.problem.map { " " + $0 } ?? "")") }
      if let mount = light.mount, !objects.contains(where: { $0.id == mount.object }) { throw FileError(message: "The light \(light.name) sits on an object that is not there.") }
    }
    guard Set(lights.compactMap(\.shadows)).count <= SceneLight.mostShadowSets else {
      throw FileError(message: "The lights of a scene have at most \(SceneLight.mostShadowSets) different sets of objects that throw shadows.")
    }
    guard cameras.count <= Self.mostCameras else { throw FileError(message: "A scene keeps at most \(Self.mostCameras) cameras.") }
    var cameraIDs = Set<UUID>(), cameraNames = Set<String>()
    for camera in cameras {
      guard cameraIDs.insert(camera.id).inserted else { throw FileError(message: "Two cameras have the same ID, one of them \(camera.name).") }
      guard cameraNames.insert(camera.name.lowercased()).inserted else { throw FileError(message: "Two cameras are called \(camera.name).") }
      if let problem = camera.problem { throw FileError(message: "Invalid camera \"\(camera.name)\". \(problem)") }
    }
    var ids = Set<UUID>()
    var generators = [UUID: GeneratorDefinition]()
    var definitions = [UUID: AssemblyDefinition]()
    var meshes = [UUID: SceneMesh]()
    var images = [UUID: SceneImage]()
    for case let image? in [world?.image, world?.photo?.image] { images[image.id] = image }
    for case let image? in lights.map(\.picture) {
      if let known = images.updateValue(image, forKey: image.id), known != image || known.pixels != image.pixels || known.file != image.file { throw FileError(message: "Conflicting pixels for a shared image.") }
    }
    for object in objects {
      guard ids.insert(object.id).inserted else { throw FileError(message: "Two objects have the same ID.") }
      guard (object.shape == .mesh) == (object.mesh != nil) else { throw FileError(message: "Missing or unexpected mesh.") }
      try object.clip?.validate(object)
      try object.rig?.validate()
      try object.path?.validate()
      try object.effect?.validate()
      if let groom = object.groom {
        try groom.validate()
        guard objects.contains(where: { $0.id == groom.on && !$0.isStandIn }) else { throw FileError(message: "Hair grows on an object that is not there.") }
      }
      if let settings = object.physics {
        try settings.validate()
        // What moves by itself is many bodies, which push others and which nothing pushes back.
        func isOne(_ object: SceneObject) -> Bool { object.rig == nil && object.assembly == nil }
        guard isOne(object) || settings.mass == 0 && settings.joints.isEmpty, object.mesh?.copies == nil,
              object.shape != .plane || settings.mass == 0 || settings.cloth != nil,
              settings.joints.allSatisfy({ link in
                objects.contains { other in
                  guard other.id == link.target, other.id != object.id else { return false }
                  // What goes a way of its own takes with it what hangs on it, and what is no solid body holds it as a nail does.
                  if bodies?.linked == true, settings.mass > 0 { return !other.isStandIn }
                  return other.physics != nil && isOne(other) && (settings.mass > 0 || other.physics!.mass > 0)
                }
              }) else { throw FileError(message:"Invalid physics body or joint target.") }
        if let rope = settings.rope {
          // What it is tied to may be no solid body: then that stands.
          guard isOne(object), [rope.first?.target, rope.last?.target].allSatisfy({ target in target == nil || target != object.id && objects.contains { $0.id == target } }) else {
            throw FileError(message: "The rope \(object.name) is tied to something that is not there.")
          }
        }
        if settings.bends {
          guard isOne(object), settings.pins.allSatisfy({ pin in pin.target == nil || pin.target != object.id && objects.contains { $0.id == pin.target } }) else {
            throw FileError(message: "\(settings.soft == nil ? "The cloth " : "")\(object.name) is held by something that is not there.")
          }
        }
      }
      if let instance = object.assembly {
        try instance.validate()
        let definition = instance.definition
        guard object.rig == nil,object.mesh == nil,object.generator == nil,
              definitions[definition.id].map({$0 == definition}) ?? true else {
          throw FileError(message:"Conflicting assembly definition.")
        }
        definitions[definition.id] = definition
        for mesh in Array(definition.meshes.values) + instance.attachments.values.map(\.mesh) {
          if let prior = meshes.updateValue(mesh, forKey:mesh.id),prior != mesh {
            throw FileError(message:"Conflicting assembly mesh.")
          }
        }
      }
      if let instance = object.generator {
        try instance.validate()
        let definition = instance.definition
        guard object.mesh != nil, generators[definition.id].map({ $0 == definition }) ?? true else {
          throw FileError(message: "Missing mesh or conflicting shared generator.")
        }
        generators[definition.id] = definition
      }
      try object.operations?.validate()
      for mesh in [object.mesh, object.operations == nil ? nil : object.startMesh].compactMap({ $0 }) {
        try mesh.validate()
        if let cached = meshes.updateValue(mesh, forKey: mesh.id), cached != mesh {
          throw FileError(message: "Conflicting geometry for a shared mesh.")
        }
      }
      let material = object.material
      let pictures = [material.baseMap, material.metalRoughMap, material.normalMap, material.emissionMap, material.opacityMap] + (material.graph?.nodes.map(\.image) ?? [])
      for case let image? in pictures {
        guard image.valid else { throw FileError(message: "Invalid image.") }
        if let cached = images.updateValue(image, forKey: image.id), cached != image || cached.pixels != image.pixels || cached.file != image.file {
          throw FileError(message: "Conflicting pixels for a shared image.")
        }
      }
      _ = try object.material.graph?.resolve(object.material)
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
