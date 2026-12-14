import Foundation
import simd

/// One rest vertex stream with local bone indices for every walker. Each
/// atlas row is an outfit. Stable variation survives changes in quality.
struct CrowdMesh: Sendable {
  static let shared = Result { try CrowdMesh() }
  static let distant = Result { try CrowdMesh(distant: true) }
  let mesh: SceneMesh, atlas: SceneImage
  let weights: [SkinWeight]
  private init(distant: Bool = false) throws {
    var p = [V3]()
    var n = [V3]()
    var uv = [SIMD2<Float>]()
    var ix = [UInt32]()
    var w = [SkinWeight]()
    typealias Ring = (Float, Float, Float)
    func profile(_ bone: Int, _ color: Int, _ rows: [Ring], _ center: V3 = .zero, _ count: Int = 6)
    {
      let offset = UInt32(p.count)
      for (i, r) in rows.enumerated() {
        let prev = rows[max(0, i - 1)]
        let next = rows[min(i + 1, rows.count - 1)]
        for j in 0..<count {
          let a = Float(j) * 2 * Float.pi / Float(count)
          let s = sin(a)
          let c = cos(a)
          p.append(center + V3(s * r.1, r.0, c * r.2))
          let slope =
            ((prev.1 - next.1) * s * s + (prev.2 - next.2) * c * c) / max(0.001, next.0 - prev.0)
          n.append(normalize(V3(s, slope, c)))
          w.append(SkinWeight(bone, bone, 0))
          uv.append([(Float(color) + 0.5) / 8, 0.0625])
          if i > 0 {
            let b = offset + UInt32((i - 1) * count)
            let u = b + UInt32(j)
            let v = b + UInt32((j + 1) % count)
            let k = UInt32(count)
            ix += [u, v, u + k, v, v + k, u + k]
          }
        }
      }
      let last = offset + UInt32((rows.count - 1) * count)
      for j in 1..<(count - 1) {
        let u = UInt32(j)
        ix += [offset, offset + u + 1, offset + u, last, last + u, last + u + 1]
      }
    }
    if distant {
      // Closed low-polygon silhouettes for cohorts outside every interaction
      // window. Keep the same joint origins and contact planes at both LODs.
      profile(0, 0, [(-0.045, 0.204, 0.156), (0.49, 0.277, 0.176), (0.572, 0.108, 0.08)], .zero, 4)
      profile(
        1, 1, [(-0.017, 0.144, 0.14), (0.218, 0.145, 0.153), (0.257, 0.072, 0.08)], [0, 0, 0.017], 4
      )
      for base in [2, 7] {
        profile(base, 2, [(-0.036, 0.095, 0.105), (0.471, 0.143, 0.125)], .zero, 3)
        profile(base + 1, 2, [(-0.016, 0.074, 0.086), (0.474, 0.105, 0.113)], .zero, 3)
        profile(base + 2, 6, [(-0.084, 0.105, 0.185), (0.023, 0.08, 0.123)], [0, 0, 0.041], 3)
        profile(base + 3, 0, [(-0.022, 0.073, 0.087), (0.354, 0.113, 0.106)], .zero, 3)
        profile(base + 4, 0, [(-0.082, 0.064, 0.076), (0.29, 0.081, 0.095)], .zero, 3)
      }
    } else {
      profile(0, 2, [(-0.072, 0.163, 0.094), (0.039, 0.18, 0.119), (0.132, 0.148, 0.105)])
      profile(
        0, 0,
        [
          (0.078, 0.175, 0.122), (0.235, 0.159, 0.104), (0.458, 0.212, 0.134),
          (0.521, 0.204, 0.098),
          (0.563, 0.09, 0.077),
        ], .zero, 8)
      profile(0, 4, [(0.104, 0.174, 0.122), (0.134, 0.172, 0.121)], .zero, 8)
      profile(0, 1, [(0.533, 0.066, 0.06), (0.654, 0.068, 0.069)])
      profile(
        1, 1,
        [
          (-0.008, 0.062, 0.073), (0.077, 0.119, 0.116), (0.19, 0.114, 0.119),
          (0.239, 0.058, 0.069),
        ],
        [0, 0, 0.019], 8)
      profile(
        1, 3, [(0.139, 0.124, 0.137), (0.223, 0.117, 0.126), (0.264, 0.058, 0.066)],
        [0, 0, -0.003], 8
      )
      profile(1, 5, [(0.092, 0.107, 0.048), (0.131, 0.112, 0.053)], [0, 0, 0.084])
      for base in [2, 7] {
        profile(base, 2, [(-0.024, 0.061, 0.069), (0.278, 0.091, 0.098), (0.467, 0.096, 0.093)])
        profile(base + 1, 2, [(-0.012, 0.046, 0.05), (0.26, 0.067, 0.076), (0.46, 0.064, 0.071)])
        profile(
          base + 2, 6, [(-0.084, 0.068, 0.143), (-0.055, 0.075, 0.147), (0.037, 0.056, 0.088)],
          [0, 0, 0.047])
        profile(base + 3, 0, [(-0.017, 0.05, 0.053), (0.253, 0.078, 0.08), (0.343, 0.061, 0.057)])
        profile(base + 4, 0, [(0.058, 0.041, 0.039), (0.201, 0.058, 0.062), (0.295, 0.054, 0.056)])
        profile(
          base + 4, 1, [(-0.092, 0.033, 0.048), (0, 0.044, 0.053), (0.093, 0.035, 0.035)], .zero, 5)
      }
    }
    weights = w
    mesh = try SceneMesh(positions: p, normals: n, uv: uv, indices: ix)
    let jackets: [V3] = [
      [0.015, 0.325, 0.35], [0.91, 0.24, 0.073], [0.99, 0.62, 0.08], [0.17, 0.25, 0.52],
      [0.68, 0.12, 0.12], [0.06, 0.19, 0.195], [0.78, 0.69, 0.47], [0.1, 0.38, 0.63],
    ]
    let tones: [V3] = [
      [0.76, 0.43, 0.28], [0.32, 0.127, 0.064], [0.58, 0.29, 0.18], [0.9, 0.61, 0.42],
    ]
    var pixels = [SIMD4<Float16>]()
    for i in 0..<8 {
      let row: [V3] = [
        jackets[i], tones[i % 4], [0.034, 0.054, 0.093], [0.035, 0.019, 0.018], [0.96, 0.86, 0.69],
        [0.013, 0.043, 0.065], [0.76, 0.78, 0.71], .one,
      ]
      for c in row { pixels.append([Float16(c.x), Float16(c.y), Float16(c.z), 1]) }
    }
    atlas = try SceneImage(width: 8, height: 8, pixels: pixels.withUnsafeBytes { Data($0) })
  }
}
