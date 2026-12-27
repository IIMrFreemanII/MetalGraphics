import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// Numbers on a grid as a texture, made once for each GPU.
final class GridTextures: @unchecked Sendable {
  private let lock = NSLock()
  private var made = [UInt64: any MTLTexture]()

  func texture<T>(on device: any MTLDevice, _ n: SIMD3<Int>, _ format: MTLPixelFormat, _ values: @autoclosure () -> [T]) throws -> any MTLTexture {
    try lock.withLock {
      if let known = made[device.registryID] { return known }
      let shape = MTLTextureDescriptor(), size = MemoryLayout<T>.stride
      (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, format, .shared, .shaderRead)
      (shape.width, shape.height, shape.depth) = (n.x, n.y, n.z)
      guard let new = device.makeTexture(descriptor: shape) else { throw EffectError("There is no memory for the form of an object.") }
      values().withUnsafeBytes {
        new.replace(region: MTLRegionMake3D(0, 0, 0, n.x, n.y, n.z), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!, bytesPerRow: size * n.x, bytesPerImage: size * n.x * n.y)
      }
      made[device.registryID] = new
      return new
    }
  }
}

extension SolidField {
  /// The same for the shaders, made once for each GPU.
  func texture(on device: any MTLDevice) throws -> any MTLTexture {
    try textures.texture(on: device, count, .r16Float, distances.map { Float16($0) })
  }
}

extension BurningSkin {
  /// `cubes` for shaders, made once for each GPU. Cubes up to two away from the skin have the point that is nearest to them, so that every place near it finds some.
  public func texture(on device: any MTLDevice) throws -> any MTLTexture { try textures.texture(on: device, field.count &- 1, .r32Uint, spread()) }
  private func spread() -> [UInt32] {
    let m = field.count &- 1
    func far(_ v: SIMD3<Int>) -> Int { v.x * v.x + v.y * v.y + v.z * v.z }
    var around = [SIMD3<Int>]()
    for z in -2...2 { for y in -2...2 { for x in -2...2 where (x, y, z) != (0, 0, 0) { around.append([x, y, z]) } } }
    around.sort { far($0) < far($1) }
    var all = cubes
    cubes.withUnsafeBufferPointer { cubes in
      all.withUnsafeMutableBufferPointer { all in
        for step in around { for z in max(0, -step.z)..<min(m.z, m.z - step.z) { for y in max(0, -step.y)..<min(m.y, m.y - step.y) {
          let from = m.x * (y + m.y * z), to = from + step.x + m.x * (step.y + m.y * step.z)
          for x in max(0, -step.x)..<max(max(0, -step.x), min(m.x, m.x - step.x)) where cubes[from + x] != 0 && all[to + x] == 0 { all[to + x] = cubes[from + x] }
        } } }
      }
    }
    return all
  }
}
