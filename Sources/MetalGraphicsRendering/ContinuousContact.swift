import simd

/// Time and barycentric coordinates on two linearly moving tapered spans.
/// A joint or particle is a zero-length span. The normal points toward A.
struct SweepHit {
  let time, u, v: Float
  let normal: V3
  let depth: Float
}

struct SweptSpan {
  let a, b, endA, endB: V3
  let r, s: Float
  var lower: V3 { simd_min(simd_min(a, b), simd_min(endA, endB)) - max(r, s) }
  var upper: V3 { simd_max(simd_max(a, b), simd_max(endA, endB)) + max(r, s) }
  func at(_ t: Float, _ u: Float) -> V3 {
    let p = a + (endA - a) * t
    return p + (b + (endB - b) * t - p) * u
  }
  func radius(_ u: Float) -> Float { r + (s - r) * u }
  func motion(_ u: Float) -> V3 { (endA - a) * (1 - u) + (endB - b) * u }

  // Minimum of |origin + axis*u| - u*dr on a bounded segment.
  private static func closest(_ origin: V3, _ axis: V3, _ dr: Float) -> Float {
    let len2 = length_squared(axis)
    if dr * dr >= len2 { return dr > 0 ? 1 : 0 }
    let t = -dot(origin, axis) / len2
    let offset =
      dr == 0 ? 0 : dr * sqrt(length_squared(origin + axis * t) / (len2 * (len2 - dr * dr)))
    return min(1, max(0, t + offset))
  }
  func sweep(_ other: Self) -> SweepHit? {
    if any(lower .> other.upper) || any(upper .< other.lower) { return nil }
    let speed =
      max(length(endA - a), length(endB - b))
      + max(length(other.endA - other.a), length(other.endB - other.b))
    return advance(speed) { t in
      let p = at(t, 0)
      let q = other.at(t, 0)
      let x = at(t, 1) - p
      let y = other.at(t, 1) - q
      let w = p - q
      let xx = dot(x, x)
      let yy = dot(y, y)
      let xy = dot(x, y)
      let det = xx * yy - xy * xy
      var u: Float = det > 1e-14 ? min(1, max(0, (xy * dot(y, w) - yy * dot(x, w)) / det)) : 0
      var v: Float = 0
      for _ in 0..<6 {
        let last = u
        v = Self.closest(-w - x * u, y, other.s - other.r)
        u = Self.closest(w - y * v, x, s - r)
        if abs(u - last) < 1e-6 { break }
      }
      let d = w + x * u - y * v
      let l = length(d)
      let n = l > 1e-7 ? d / l : V3(1, 0, 0)
      // Supporting planes give a lower bound even when the closest
      // parameters converge slowly on nearly parallel spans.
      let bound =
        min(dot(n, p) - r, dot(n, p + x) - s) - max(dot(n, q) + other.r, dot(n, q + y) + other.s)
      let closing =
        max(dot(other.endA - other.a, n), dot(other.endB - other.b, n))
        - min(dot(endA - a, n), dot(endB - b, n))
      return (l - radius(u) - other.radius(v), bound, u, v, n, motion(u) - other.motion(v), closing)
    }
  }
  /// The input and the normal are in the box's unscaled local frame.
  /// A finite plane is a box of zero height.
  func sweepBox(_ half: V3) -> SweepHit? {
    if any(lower .> half) || any(upper .< -half) { return nil }
    return advance(max(length(endA - a), length(endB - b))) { t in
      let p = at(t, 0)
      let q = at(t, 1)
      let axis = q - p
      func separation(_ u: Float) -> Float {
        let z = p + axis * u
        return length(z - simd_clamp(z, -half, half)) - radius(u)
      }
      var lo: Float = 0
      var hi: Float = 1
      if length_squared(axis) > 1e-14 {
        for _ in 0..<22 {
          let m = (lo + hi) * 0.5
          let z = p + axis * m
          let d = z - simd_clamp(z, -half, half)
          if dot(d, axis) < (s - r) * length(d) { lo = m } else { hi = m }
        }
      }
      let u = separation(lo) < separation(hi) ? lo : hi
      let z = p + axis * u
      let d = z - simd_clamp(z, -half, half)
      let l = length(d)
      var n = V3.zero
      var gap = l - radius(u)
      if l > 1e-7 {
        n = d / l
      } else {
        let edge = half - simd_abs(z)
        let i = edge.x <= min(edge.y, edge.z) ? 0 : (edge.y <= edge.z ? 1 : 2)
        n[i] = z[i] < 0 ? -1 : 1
        gap -= edge[i]
      }
      let bound = min(dot(n, p) - r, dot(n, q) - s) - dot(simd_abs(n), half)
      return (gap, bound, u, 0, n, motion(u), -min(dot(endA - a, n), dot(endB - b, n)))
    }
  }
  private func advance(
    _ speed: Float, _ sample: (Float) -> (Float, Float, Float, Float, V3, V3, Float)
  )
    -> SweepHit?
  {
    var t: Float = 0
    for _ in 0..<48 {
      let (gap, bound, u, v, n, velocity, closing) = sample(t)
      if gap <= 0.00001 {
        let depth = -gap - dot(velocity, n) * (1 - t)
        if depth <= 0 { return nil }
        return SweepHit(time: t, u: u, v: v, normal: n, depth: depth)
      }
      if speed < 1e-8 || bound > speed * (1 - t) { return nil }
      // At high tangential speeds the support gap can only close at
      // the maximal projected approach velocity of the endpoints.
      if bound > 0 && closing <= 0 { return nil }
      t += bound > 0 ? bound / closing : 0.000001 / speed
      if t > 1 { return nil }
    }
    return nil
  }
}

/// Quadratic time of impact in relative space, with tangential sliding.
func sweptParticle(_ start: V3, _ end: V3, _ r: Float) -> V3? {
  let v = end - start
  let b = dot(start, v)
  let c = dot(start, start) - r * r
  let a = dot(v, v)
  guard b < 0, c >= 0, a > 1e-12 else { return nil }
  let det = b * b - a * c
  guard det >= 0 else { return nil }
  let t = c / (-b + sqrt(det))
  guard t < 1 else { return nil }
  let n = (start + v * t) / r
  return n * max(0, r - dot(end, n))
}
