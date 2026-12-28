import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

extension WaterMesh {
  /// Falling drops as streaks, as a camera sees them whose shutter is open for `open` seconds, and splashes as small balls. Each is a double pyramid with four sides.
  /// A drop is at each place of its streak only for a part of that time. The first number for patterns of its points says for how much of it, `strength` times.
  public static func rain(_ drops: [RainFall.Drop], splashes: [SIMD4<Float>], open: Float, strength: Float = 1, on device: any MTLDevice) throws -> WaterMesh {
    let count = drops.count + splashes.count
    guard let vertices = device.makeBuffer(length: max(16, 6 * 32 * count), options: .storageModeShared),
      let indices = device.makeBuffer(length: max(16, 24 * 4 * count), options: .storageModeShared), let none = device.makeBuffer(length: 16, options: .storageModeShared)
    else { throw EffectError("There is no memory for the rain.") }
    let v = vertices.contents().assumingMemoryBound(to: SIMD4<Float>.self), t = indices.contents().assumingMemoryBound(to: UInt32.self)
    // Point 0 is ahead and 1 behind, then around: 2, 3, 4 and 5. Counter-clockwise from outside.
    let corners: (SIMD8<UInt32>, SIMD8<UInt32>, SIMD8<UInt32>) = ([0, 2, 3, 0, 3, 4, 0, 4], [5, 0, 5, 2, 1, 3, 2, 1], [4, 3, 1, 5, 4, 1, 2, 5])
    var made = 0
    func add(_ middle: SIMD3<Float>, _ axis: SIMD3<Float>, _ long: Float, _ wide: Float, _ there: Float) {
      let across = simd_normalize(simd_cross(axis, abs(axis.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0))), other = simd_cross(axis, across)
      let first = 12 * made
      func put(_ point: Int, _ normal: SIMD3<Float>, _ half: Float) {
        v[first + 2 * point] = SIMD4(middle + half * normal, there)
        v[first + 2 * point + 1] = SIMD4(normal, 0)
      }
      put(0, axis, long / 2)
      put(1, -axis, long / 2)
      put(2, across, wide / 2)
      put(3, other, wide / 2)
      put(4, -across, wide / 2)
      put(5, -other, wide / 2)
      let base = UInt32(6 * made), corner = 24 * made
      for i in 0..<8 {
        t[corner + i] = base &+ corners.0[i]
        t[corner + 8 + i] = base &+ corners.1[i]
        t[corner + 16 + i] = base &+ corners.2[i]
      }
      made += 1
    }
    for drop in drops {
      let speed = simd_length(drop.velocity), width = drop.diameter / 1000
      // As much larger both ways as it stands for more drops. Seen from its sides a double pyramid covers 0.45 of its length times its width, and the drop pi / 4 of a square.
      add(drop.position, speed > 1e-6 ? drop.velocity / speed : [0, 1, 0], max(speed * open, width) * drop.shown, width * drop.shown,
          min(1, 1.75 * strength * drop.more * min(1, width / max(speed * open, 1e-9))))
    }
    for ball in splashes { add([ball.x, ball.y, ball.z], [0, 1, 0], 2 * ball.w, 2 * ball.w, 1) }
    return WaterMesh(vertices: vertices, vertexCount: 6 * count, indices: indices, triangleCount: 8 * count, drops: none, dropCount: 0)
  }

  /// Drops that `rain` made, for who draws them in another way than the library: together those that are there for about as much of the time.
  public func falling() -> [(there: Float, points: [SIMD3<Float>], normals: [SIMD3<Float>], triangles: [UInt32])] {
    let (points, normals, triangles) = read(), v = vertices.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    // Half as much is two groups on.
    var groups = [[Int]](repeating: [], count: 24)
    for drop in 0..<vertexCount / 6 where v[12 * drop].w > 0 { groups[min(Int(-2 * log2(min(v[12 * drop].w, 1))), 23)].append(drop) }
    return groups.filter { !$0.isEmpty }.map { drops in
      var there: Float = 0, own = [SIMD3<Float>](), facing = [SIMD3<Float>](), corners = [UInt32]()
      for (new, old) in drops.enumerated() {
        there += v[12 * old].w
        own += points[6 * old..<6 * old + 6]
        facing += normals[6 * old..<6 * old + 6]
        let from = UInt32(6 * old), to = UInt32(6 * new)
        for corner in triangles[24 * old..<24 * old + 24] { corners.append(corner - from + to) }
      }
      return (there / Float(drops.count), own, facing, corners)
    }
  }
}
