#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// A closed surface of triangles that the GPU made, in metres of the scene. What is made from it never changes: another moment is another mesh.
public final class WaterMesh: @unchecked Sendable {
  /// 32 bytes each: place and 0, then the normal, out of the water, and 0.
  public let vertices: any MTLBuffer
  /// Three `UInt32` for a triangle, counter-clockwise as seen from outside of the water.
  public let indices: any MTLBuffer
  public let vertexCount: Int, triangleCount: Int
  /// Particles that are too much on their own for a surface: four floats each, the place in metres and 0. They are to be drawn as drops.
  public let drops: any MTLBuffer
  public let dropCount: Int
  public var bytes: Int { vertices.length + indices.length + drops.length }

  public init(vertices: any MTLBuffer, vertexCount: Int, indices: any MTLBuffer, triangleCount: Int, drops: any MTLBuffer, dropCount: Int) {
    (self.vertices, self.vertexCount, self.indices, self.triangleCount, self.drops, self.dropCount) = (vertices, vertexCount, indices, triangleCount, drops, dropCount)
  }
  /// Of points and triangles from the CPU.
  public convenience init(_ points: [SIMD3<Float>], normals: [SIMD3<Float>], triangles: [UInt32], on device: any MTLDevice) throws {
    guard points.count == normals.count, triangles.count % 3 == 0, triangles.allSatisfy({ $0 < points.count }) else { throw EffectError("The surface of the water does not add up.") }
    func buffer<T>(_ all: [T]) throws -> any MTLBuffer {
      guard let made = device.makeBuffer(length: max(1, all.count) * MemoryLayout<T>.stride, options: .storageModeShared) else { throw EffectError("There is no memory for the surface of the water.") }
      all.withUnsafeBytes { if $0.count > 0 { made.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) } }
      return made
    }
    let packed = zip(points, normals).flatMap { [SIMD4($0, 0), SIMD4($1, 0)] }
    self.init(vertices: try buffer(packed), vertexCount: points.count, indices: try buffer(triangles), triangleCount: triangles.count / 3, drops: try buffer([SIMD4<Float>]()), dropCount: 0)
  }
  /// The points, their normals and the triangles.
  public func read() -> (points: [SIMD3<Float>], normals: [SIMD3<Float>], triangles: [UInt32]) {
    let v = vertices.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    func three(_ v: SIMD4<Float>) -> SIMD3<Float> { [v.x, v.y, v.z] }
    return ((0..<vertexCount).map { three(v[2 * $0]) }, (0..<vertexCount).map { three(v[2 * $0 + 1]) },
            Array(UnsafeBufferPointer(start: indices.contents().assumingMemoryBound(to: UInt32.self), count: 3 * triangleCount)))
  }
}

/// How water looks.
public struct WaterLook: Equatable, Sendable {
  /// The colour that white light has (display sRGB) once it has gone `depth` metres through it.
  public var color: SIMD3<Float>
  public var depth: Float
  /// That of clean water in a metre of it, after Pope and Fry (1997): red goes first.
  public init(color: SIMD3<Float> = [0.86, 0.976, 0.996], depth: Float = 1) { (self.color, self.depth) = (color, depth) }
}
