import Foundation
import simd

extension SurfaceModel {
  /// Bake detailed smooth normals in the tangent frame of a matching cage.
  /// Atlas charts may split corners. Element correspondence stays welded.
  public func bakeNormals(detail: SurfaceModel, size: Int = 512) throws -> SceneImage {
    guard (32...2048).contains(size), surface.primitives == detail.surface.primitives,
      data.pointIDs == detail.data.pointIDs, let uv = data.cornerUV
    else { throw GeometryInputError.topology }
    let base = normals()
    let high = detail.normals()
    let p = surface.points
    var pixels = Array(repeating: SIMD4<Float16>(0.5, 0.5, 1, 1), count: size * size)
    func det(_ a: UV, _ b: UV) -> Float { a.x * b.y - a.y * b.x }
    var budget = 64_000_000
    for (i, face) in surface.primitives.enumerated() {
      let row = uv[i]
      guard row.allSatisfy({ $0.min() >= 0 && $0.max() <= 1 }) else {
        throw GeometryInputError.points
      }
      for k in 2..<face.count {
        let a = face[0]
        let b = face[k - 1]
        let c = face[k]
        let u = row[0]
        let v = row[k - 1]
        let w = row[k]
        let x = v - u
        let y = w - u
        let d = det(x, y)
        guard abs(d) > 1e-12 else { throw GeometryInputError.topology }
        let axis = ((p[b] - p[a]) * y.y - (p[c] - p[a]) * x.y) / d
        let lo = simd_min(u, simd_min(v, w)) * Float(size)
        let hi = simd_max(u, simd_max(v, w)) * Float(size)
        for j in Int(lo.y)..<min(size, Int(hi.y) + 1) {
          for h in Int(lo.x)..<min(size, Int(hi.x) + 1) {
            budget -= 1
            if budget < 0 { throw GeometryInputError.points }
            let t = (UV(Float(h), Float(j)) + 0.5) / Float(size) - u
            let l = det(t, y) / d
            let m = det(x, t) / d
            let r = 1 - l - m
            if min(l, m, r) < (-0.0001) { continue }
            let n = normalize(base[a] * r + base[b] * l + base[c] * m)
            let target = normalize(high[a] * r + high[b] * l + high[c] * m)
            let tangent = normalize(axis - n * dot(axis, n))
            let binormal = cross(n, tangent) * (d < 0 ? Float(-1) : 1)
            let q = V(dot(target, tangent), dot(target, binormal), dot(target, n)) * 0.5 + 0.5
            if q.x.isFinite && q.y.isFinite && q.z.isFinite {
              pixels[j * size + h] = [Float16(q.x), Float16(q.y), Float16(q.z), 1]
            }
          }
        }
      }
    }
    return try SceneImage(width: size, height: size, pixels: pixels.withUnsafeBytes { Data($0) })
  }
}
