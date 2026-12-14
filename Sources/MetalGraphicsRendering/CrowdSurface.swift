import Foundation
import simd

extension SceneObject {
  public var canSupportWalkers: Bool {
    mesh != nil && mesh?.copies == nil && rig == nil && assembly == nil && clip == nil
      && generator?.animated != true && deformation == nil && (physics?.mass ?? 0) == 0
  }
}

/// A vertical ray in formation space. Both skinning paths read this same
/// compact grid. Each cell indexes projected triangles, including overhangs.
/// Keep the highest hit, regardless of winding. Holes use the local floor.
struct CrowdSurface: Sendable {
  typealias P = SIMD2<Float>
  typealias V = SIMD4<Float>
  let data: [V]
  init(mesh: SceneMesh, matrix: simd_float4x4) throws {
    var lo = P(repeating: .infinity)
    var hi = -lo
    let points = mesh.positions.map { p -> V3 in
      let q = matrix * SIMD4(p, 1)
      let xz = P(q.x, q.z)
      lo = simd_min(lo, xz)
      hi = simd_max(hi, xz)
      return V3(q.x, q.z, q.y)
    }
    let n = max(1, min(512, Int(sqrt(Double(mesh.indices.count) / 12))))
    let span = hi - lo
    guard span.min() > 1e-6, span.max().isFinite,
      points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
    else {
      throw StudioError.invalid("Terrain needs a finite surface with horizontal extent.")
    }
    let scale = Float(n) / span
    func cell(_ p: P) -> SIMD2<Int32> {
      SIMD2<Int32>(simd_clamp((p - lo) * scale, .zero, P(repeating: Float(n - 1))))
    }
    var bins = [[Int32]](repeating: [], count: n * n)
    var rows = [V](repeating: .zero, count: 2 + bins.count)
    rows[0] = V(lo.x, lo.y, scale.x, scale.y)
    rows[1] = V(Float(n), 0, 0, 0)
    var references = 0
    for i in stride(from: 0, to: mesh.indices.count, by: 3) {
      let a = points[Int(mesh.indices[i])]
      let b = points[Int(mesh.indices[i + 1])]
      let c = points[Int(mesh.indices[i + 2])]
      let u = b - a
      let v = c - a
      let det = u.x * v.y - u.y * v.x
      guard abs(det) > 1e-10, det.isFinite else { continue }
      let low = simd_min(a, simd_min(b, c))
      let high = simd_max(a, simd_max(b, c))
      let l = cell([low.x, low.y])
      let h = cell([high.x, high.y])
      references += Int((h.x - l.x + 1) * (h.y - l.y + 1))
      guard references <= 8_000_000, rows.count < 8_000_000 else {
        throw StudioError.invalid("Terrain grid too large. Use a simplified collision mesh.")
      }
      let ref = Int32(rows.count)
      rows.append(V(a, 1 / det))
      rows.append(V(u, 0))
      rows.append(V(v, 0))
      for y in Int(l.y)...Int(h.y) {
        for x in Int(l.x)...Int(h.x) { bins[y * n + x].append(ref) }
      }
    }
    guard references > 0 else { throw StudioError.invalid("No walkable terrain triangles.") }
    for i in bins.indices {
      rows[2 + i] = V(Float(rows.count), Float(bins[i].count), 0, 0)
      for j in stride(from: 0, to: bins[i].count, by: 4) {
        var row = V.zero
        for k in 0..<min(4, bins[i].count - j) { row[k] = Float(bins[i][j + k]) }
        rows.append(row)
      }
    }
    data = rows
  }

  func hit(_ x: Float, _ z: Float) -> (y: Float, up: V3)? {
    let m = data[0]
    let n = data[1].x
    let u = (x - m.x) * m.z
    let v = (z - m.y) * m.w
    guard u >= 0, v >= 0, u <= n, v <= n else { return nil }
    let cell = data[2 + Int(min(n - 1, v)) * Int(n) + Int(min(n - 1, u))]
    var y = -Float.infinity
    var up = V3(0, 1, 0)
    for i in 0..<Int(cell.y) {
      let k = Int(data[Int(cell.x) + i / 4][i % 4])
      let a = data[k]
      let b = data[k + 1]
      let c = data[k + 2]
      let dx = x - a.x
      let dz = z - a.y
      let s = (dx * c.y - dz * c.x) * a.w
      let t = (dz * b.x - dx * b.y) * a.w
      if s >= -1e-5 && t >= -1e-5 && s + t <= 1.00001 {
        let h = a.z + s * b.z + t * c.z
        if h > y {
          y = h
          up = normalize(V3((b.y * c.z - b.z * c.y) * a.w, 1, (b.z * c.x - b.x * c.z) * a.w))
        }
      }
    }
    return y.isFinite ? (y, up) : nil
  }
}

struct WalkerFloor {
  let shape: CrowdTerrain
  let relief: Float
  let surface: CrowdSurface?
  func height(_ x: Float, _ z: Float) -> Float {
    if let surface { return surface.hit(x, z)?.y ?? 0 }
    return shape.height(x, z, relief)
  }
  func up(_ x: Float, _ z: Float) -> V3 {
    if let surface { return surface.hit(x, z)?.up ?? [0, 1, 0] }
    return shape.up(x, z, relief)
  }
}
