import Foundation
import MetalGraphicsPhysics
import simd

/// Shared indexed prototypes. Teeth, rim and bore are one manifold ring.
enum MachineMeshes {
  typealias V = SIMD3<Float>
  static let block = rounded()
  static let wheel = lathe(0, inner: 0.265)
  static let disc = lathe(0, inner: 0.001)
  static let gears = (10...36).map { lathe($0, inner: 0.18) }
  static let road: SceneMesh? = {
    var p = [V]()
    var indices = [UInt32]()
    for i in 0...48 {
      for j in 0...20 {
        let z = Float(j) * 0.15 - 1.5
        let x = (Float(i) / 24 - 1) * 0.53 + 0.29 * z
        p.append([x, VehicleFrame.elevation(x, z, 1), z])
        if i > 0 && j > 0 {
          let k = UInt32(p.count - 1)
          indices += [k - 22, k - 21, k, k - 22, k, k - 1]
        }
      }
    }
    return try? SceneMesh(positions: p, indices: indices)
  }()
  private static func rounded() -> SceneMesh? {
    var p = [V]()
    var normals = [V]()
    var indices = [UInt32]()
    let samples: [Float] = [-0.5, -0.468, -0.395, 0.395, 0.468, 0.5]
    for axis in 0..<3 {
      for sign: Float in [-1, 1] {
        for (i, u) in samples.enumerated() {
          for (j, v) in samples.enumerated() {
            var a = V.zero
            a[axis] = 0.5 * sign
            a[(axis + 1) % 3] = u
            a[(axis + 2) % 3] = v * sign
            let core = simd_clamp(a, V(repeating: -0.395), V(repeating: 0.395))
            let n = normalize(a - core)
            normals.append(n)
            p.append(core + n * 0.105)
            if i > 0 && j > 0 {
              let k = UInt32(p.count - 1)
              indices += [k - 7, k - 1, k, k - 7, k, k - 6]
            }
          }
        }
      }
    }
    return try? SceneMesh(positions: p, normals: normals, indices: indices)
  }
  private static func lathe(_ teeth: Int, inner: Float) -> SceneMesh? {
    let n = teeth == 0 ? 48 : teeth * 6
    let bevel: Float = teeth == 0 ? 0.035 : 0.009
    var p = [V]()
    var indices = [UInt32]()
    for i in 0..<n {
      let t = Float(i) * 2 * Float.pi / Float(n)
      let tooth = (i + 1) % 6 < 3
      let r: Float = teeth == 0 ? 0.5 : (0.5 + (tooth ? 0.78 : -0.97) / Float(teeth))
      let a =
        teeth == 0
        ? t
        : (Float(i / 6) + [0, 0.135, 0.35, 0.5, 0.65, 0.865][i % 6]) * 2 * Float.pi / Float(teeth)
      let profile: [(Float, Float)] = [
        (inner, -0.38), (inner + bevel, -0.5), (r - bevel, -0.5), (r, -0.36), (r, 0.36),
        (r - bevel, 0.5), (inner + bevel, 0.5), (inner, 0.38),
      ]
      for (j, item) in profile.enumerated() {
        p.append([item.0 * cos(a), item.0 * sin(a), item.1])
        let k = UInt32(i * 8 + j)
        let l = UInt32(((i + 1) % n) * 8 + j)
        let m = UInt32(i * 8 + (j + 1) % 8)
        let o = UInt32(((i + 1) % n) * 8 + (j + 1) % 8)
        indices += [k, l, o, k, o, m]
      }
    }
    return try? SceneMesh(positions: p, indices: indices)
  }
}
