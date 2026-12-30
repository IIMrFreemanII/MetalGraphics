import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// Numbers on a grid as a texture, made once for each GPU.
package final class GridTextures: @unchecked Sendable {
  private let lock = NSLock()
  private var made = [UInt64: any MTLTexture]()

  package init() {}

  package func texture<T>(on device: any MTLDevice, _ n: SIMD3<Int>, _ format: MTLPixelFormat, _ values: @autoclosure () -> [T]) throws -> any MTLTexture {
    try lock.withLock {
      if let known = made[device.registryID] { return known }
      let shape = MTLTextureDescriptor(), size = MemoryLayout<T>.stride
      (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, format, .shared, .shaderRead)
      (shape.width, shape.height, shape.depth) = (n.x, n.y, n.z)
      guard let new = device.makeTexture(descriptor: shape) else { throw SimulationError("There is no memory for the form of an object.") }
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
  package func texture(on device: any MTLDevice) throws -> any MTLTexture {
    try textures.texture(on: device, count, .r16Float, distances.map { Float16($0) })
  }
}
