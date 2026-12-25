import Foundation
import simd

/// A large mesh's triangles in runs of 256, each with the box round it, so that a ray is tested against the few runs
/// it can meet instead of two million triangles: neighbours in a mesh's list mostly lie together. Made for a mesh's
/// first ray, and kept for the next ones while there is memory.
final class MeshRays: Sendable {
  /// Smaller meshes are tested whole.
  static let least = 3 * 20_000
  private static let run = 3 * 256
  private let boxes: [(low: SIMD3<Float>, high: SIMD3<Float>)]

  private nonisolated(unsafe) static let made = NSCache<NSUUID, MeshRays>()
  /// A mesh never changes under its id.
  static func of(_ mesh: SceneMesh) -> MeshRays {
    let key = mesh.id as NSUUID
    if let rays = made.object(forKey: key) { return rays }
    let rays = MeshRays(mesh)
    made.setObject(rays, forKey: key)
    return rays
  }

  private init(_ mesh: SceneMesh) {
    boxes = mesh.positions.withUnsafeBufferPointer { positions in
      mesh.indices.withUnsafeBufferPointer { indices in
        stride(from: 0, to: indices.count, by: Self.run).map { first in
          var low = SIMD3<Float>(repeating: .infinity), high = -low, i = first
          let end = min(first + Self.run, indices.count)
          while i < end {
            let p = positions[Int(indices[i])]
            low = simd_min(low, p)
            high = simd_max(high, p)
            i += 1
          }
          // Rounding must not let a ray slip past a triangle that lies in a side of its box.
          let room = simd_max(simd_abs(low), simd_abs(high)) * 1e-5
          return (low - room, high + room)
        }
      }
    }
  }

  /// How far along `d` from `o` the ray first meets the mesh these were made for.
  func hit(_ mesh: SceneMesh, _ o: SIMD3<Float>, _ d: SIMD3<Float>) -> Float? {
    var closest = Float.infinity
    for (i, box) in boxes.enumerated() {
      let a = (box.low - o) / d, b = (box.high - o) / d
      let enters = simd_min(a, b).max(), leaves = simd_max(a, b).min()
      if enters > min(leaves, closest) || leaves < 0 { continue }
      let first = i * Self.run
      if let t = SceneMesh.hit(mesh.positions, mesh.indices, first..<min(first + Self.run, mesh.indices.count), o, d) {
        closest = min(closest, t)
      }
    }
    return closest.isFinite ? closest : nil
  }
}
