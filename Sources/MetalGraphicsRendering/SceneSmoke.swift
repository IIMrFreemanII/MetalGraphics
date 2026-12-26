import Foundation
import Metal
import MetalGraphicsEffects
import simd

/// The smoke and the flames of an effect as they stand now: what a scene shows of it. An effect that plays gives a scene a new one for every picture.
public struct SceneSmoke: Equatable, Sendable {
  /// The object it stands for, which is hidden with it.
  public var id: UUID
  public var volume: AirVolume
  public var look: SmokeLook
  /// How the flames look, where the volume has any. They light the scene.
  public var fire: FireLook
  /// The things that burn in it, in the order that `volume.skins` has them. The object with the `id` of one shows how it chars and glows, where `skin` lies on it as it is
  /// with its scale, but without its place and turn.
  public var burning: [AirBurning]

  public init(id: UUID, volume: AirVolume, look: SmokeLook = SmokeLook(), fire: FireLook = FireLook(), burning: [AirBurning] = []) {
    self.id = id
    self.volume = volume
    self.look = look
    self.fire = fire
    self.burning = burning
  }
}

/// What the shaders call `Volume`.
struct VolumeUniform {
  /// Square metres of light that a gram of soot takes away (Mulholland and Croarkin, NIST).
  static let soot: Float = 8.7
  var box, look: SIMD4<Float>
  var cells: SIMD4<UInt32>
  var size: SIMD4<Float>
  var bricks, pages, most: MTLResourceID
  var thin = MTLResourceID(), lit = MTLResourceID(), fire = MTLResourceID()
  var flares: UInt64 = 0
  var heads = MTLResourceID()
  var flying: UInt64 = 0
  var warm = MTLResourceID()
  var flame = SIMD4<Float>.zero, ember = SIMD4<Float>.zero

  init(_ smoke: SceneSmoke, _ light: SmokeLight?, flares: (any MTLBuffer)?) {
    let v = smoke.volume
    box = SIMD4(v.origin, 1 / v.cell)
    look = SIMD4(simd_clamp(smoke.look.color, .zero, .one), max(0, smoke.look.density) * Self.soot)
    cells = SIMD4(UInt32(v.cells.x), UInt32(v.cells.y), UInt32(v.cells.z), UInt32(light?.step ?? 1))
    size = [1 / Float(v.bricks.width), 1 / Float(v.bricks.height), 1 / Float(v.bricks.depth), simd_clamp(smoke.fire.sheets, 0, 1)]
    (bricks, pages, most) = (v.bricks.gpuResourceID, v.pages.gpuResourceID, v.most.gpuResourceID)
    if let light { (thin, lit) = (light.thin.whole.gpuResourceID, light.lit.gpuResourceID) }
    if let bricks = v.fire, let flares {
      fire = bricks.gpuResourceID
      self.flares = flares.gpuAddress
      flame = [max(0, smoke.fire.brightness) * Self.dusk, max(0, smoke.fire.blue), 0, 1]
      ember = [1 / Float(bricks.width), 1 / Float(bricks.height), 1 / Float(bricks.depth), 0]
      if let warm = smoke.shimmers { (self.warm, ember.w) = (warm.gpuResourceID, simd_clamp(smoke.fire.shimmer, 0, 100) * Self.bends) }
      if let embers = v.embers, let heads = v.heads { (flying, self.heads, flame.z) = (embers.gpuAddress, heads.gpuResourceID, 1) }
    }
  }
  /// 10,000 candelas from a square metre are so much light in a scene, for a camera that is set for dusk.
  static let dusk: Float = 18
  /// How much more than 1 the refractive index of air is at 20 °C.
  static let bends: Float = 2.7e-4
}

/// What the shaders call `Charred`: where they find how the skin of something that burns is.
struct CharredUniform {
  var scale, from: SIMD4<Float>
  var count: SIMD4<UInt32>
  var cubes: MTLResourceID
  var points: UInt64

  init(_ skin: BurningSkin, scale: SIMD3<Float>, cubes: any MTLTexture, points: UInt64, brightness: Float) {
    let field = skin.field
    self.scale = SIMD4(scale / field.cell, field.cell)
    from = SIMD4(field.origin / field.cell, max(0, brightness) * VolumeUniform.dusk)
    count = [UInt32(cubes.width), UInt32(cubes.height), UInt32(cubes.depth), 0]
    self.cubes = cubes.gpuResourceID
    self.points = points
  }
}

extension SceneSmoke {
  /// What says where its hot air bends light, if that is to be seen.
  var shimmers: (any MTLTexture)? { volume.fire != nil && fire.shimmer > 0 ? volume.lightness : nil }
}

/// How the brightness of flames is shared out over their volumes, and what stands for them as lamps in the viewport: `torches`.
struct FlareLight {
  /// The most balls that stand for flames, besides one for each fire.
  static let most = 16
  let cells: SIMD3<Int>
  let flares: any MTLBuffer

  init?(_ cells: SIMD3<Int>, device: any MTLDevice) {
    let blocks = cells / 32, count = blocks.x * blocks.y * blocks.z
    guard let flares = device.makeBuffer(length: (2 + 65 * count + 512 * count) * 4, options: .storageModePrivate) else { return nil }
    (self.cells, self.flares) = (cells, flares)
  }
  /// How many balls each of so many fires gets.
  static func balls(_ fires: Int) -> Int { fires <= 2 ? 8 : fires <= 4 ? 4 : 2 }
}

/// How bright the light is in the parts of one volume, for the viewport: `lit`. The others are what it is worked out with, in ever larger
/// texels: how much light the smoke takes away, the light that comes straight there, and all of it.
final class SmokeLight {
  struct Levels {
    let whole: any MTLTexture
    /// Each size on its own.
    let each: [any MTLTexture]
    /// Each size and all larger ones.
    let larger: [any MTLTexture]
  }
  /// Cells along a side of a texel.
  let step: Int
  let cells: SIMD3<Int>
  let thin, first, all: Levels
  let lit: any MTLTexture
  /// For each size of texels which it is, and last for `lit`.
  let which: any MTLBuffer

  init?(_ cells: SIMD3<Int>, device: any MTLDevice) {
    var step = 2
    while step < 8, cells.x / step * (cells.y / step) * (cells.z / step) > 1_200_000 { step *= 2 }
    (self.step, self.cells) = (step, cells)
    let size = cells / step, count = Int.bitWidth - size.max().leadingZeroBitCount
    func texture(_ format: MTLPixelFormat, _ levels: Int) -> (any MTLTexture)? {
      let shape = MTLTextureDescriptor()
      (shape.textureType, shape.pixelFormat, shape.width, shape.height, shape.depth) = (.type3D, format, size.x, size.y, size.z)
      (shape.mipmapLevelCount, shape.storageMode, shape.usage) = (levels, .private, [.shaderRead, .shaderWrite])
      return device.makeTexture(descriptor: shape)
    }
    func levels(_ format: MTLPixelFormat) -> Levels? {
      guard let whole = texture(format, count) else { return nil }
      func view(_ levels: Range<Int>) -> (any MTLTexture)? { whole.makeTextureView(pixelFormat: format, textureType: .type3D, levels: levels, slices: 0..<1) }
      let each = (0..<count).compactMap { view($0..<$0 + 1) }, larger = (0..<count).compactMap { view($0..<count) }
      return each.count == count && larger.count == count ? Levels(whole: whole, each: each, larger: larger) : nil
    }
    let which = (0..<count).map { SIMD2(UInt32($0), $0 == count - 1 ? 2 : 0) } + [SIMD2(0, 1)]
    guard let thin = levels(.r16Float), let first = levels(.rgba16Float), let all = levels(.rgba16Float), let lit = texture(.rgba16Float, 1),
          let numbers = device.makeBuffer(bytes: which, length: which.count * MemoryLayout<SIMD2<UInt32>>.stride, options: .storageModeShared) else { return nil }
    (self.thin, self.first, self.all, self.lit, self.which) = (thin, first, all, lit, numbers)
  }
}

extension AirVolume {
  /// The pixels that could show some of it, from the first to behind the last. All of them when the camera is in it or close.
  func window(_ viewProjection: simd_float4x4, _ size: SIMD2<Int>) -> (low: SIMD2<Int>, high: SIMD2<Int>) {
    let far = origin + cell * SIMD3<Float>(cells)
    var low = SIMD2<Float>(repeating: .infinity), high = -low
    for k in 0..<8 {
      let corner = SIMD3(k & 1 == 0 ? origin.x : far.x, k & 2 == 0 ? origin.y : far.y, k & 4 == 0 ? origin.z : far.z)
      let p = viewProjection * SIMD4(corner, 1)
      guard p.w > 0.01 else { return (.zero, size) }
      low = simd_min(low, SIMD2(p.x, -p.y) / p.w)
      high = simd_max(high, SIMD2(p.x, -p.y) / p.w)
    }
    let whole = SIMD2<Float>(size)
    let a = simd_clamp((low * 0.5 + 0.5) * whole, .zero, whole).rounded(.down), b = simd_clamp((high * 0.5 + 0.5) * whole, .zero, whole).rounded(.up)
    return (SIMD2<Int>(a), SIMD2<Int>(b))
  }
}
