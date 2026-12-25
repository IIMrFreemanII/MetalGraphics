import simd

/// On which side something lies, never wrong and never undecided. Points are whole numbers, so nothing is rounded. The points of the
/// first shape are moved by an amount too small to exist, each along `nudge` and then all of them a little along x, y and z: what
/// touches is thereby inside or outside, everywhere by the same rule.
struct ExactPoint: Equatable {
  /// Up to 2²⁷ either way.
  var at: SIMD3<Int32>
  /// Up to 2¹⁰ either way; zero for the points of the second shape.
  var nudge: SIMD3<Int32> = .zero
}

enum ExactSigns {
  /// Vectors as sums of ever smaller parts: whole, times ε, times ε² …
  private typealias Parts = [SIMD3<Int64>]
  private static func wide(_ v: SIMD3<Int32>) -> SIMD3<Int64> { SIMD3<Int64>(truncatingIfNeeded: v) }

  /// The sign of a determinant.
  static func sign(_ a: SIMD3<Int64>, _ b: SIMD3<Int64>, _ c: SIMD3<Int64>) -> Int {
    // Numbers of the usual size are far from zero; only what is close to it is worked out in full.
    let ax = Double(a.x), ay = Double(a.y), az = Double(a.z), bx = Double(b.x), by = Double(b.y), bz = Double(b.z)
    let cx = Double(c.x), cy = Double(c.y), cz = Double(c.z)
    let p = ay * bz, q = az * by, r = az * bx, s = ax * bz, t = ax * by, u = ay * bx
    let rough = (p - q) * cx + (r - s) * cy + (t - u) * cz
    let most = (abs(p) + abs(q)) * abs(cx) + (abs(r) + abs(s)) * abs(cy) + (abs(t) + abs(u)) * abs(cz)
    if abs(rough) > most * 1e-14 { return rough > 0 ? 1 : -1 }
    return determinant(a, b, c).signum128
  }

  private static func determinant(_ a: SIMD3<Int64>, _ b: SIMD3<Int64>, _ c: SIMD3<Int64>) -> Int128 {
    Int128(a.y * b.z - a.z * b.y) * Int128(c.x) + Int128(a.z * b.x - a.x * b.z) * Int128(c.y) + Int128(a.x * b.y - a.y * b.x) * Int128(c.z)
  }

  /// The first part of the determinant that is not zero decides.
  private static func sign(_ a: Parts, _ b: Parts, _ c: Parts) -> Int {
    for order in 0...(a.count + b.count + c.count - 3) {
      var sum: Int128 = 0
      for i in a.indices where i <= order {
        for j in b.indices where i + j <= order && order - i - j < c.count { sum += determinant(a[i], b[j], c[order - i - j]) }
      }
      if sum != 0 { return sum.signum128 }
    }
    return 0
  }

  private static let steps: Parts = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]

  /// 1 when a point of the first shape lies on the side of a triangle of the second that its normal looks to, −1 behind it. 0 only for a
  /// triangle without area.
  static func side(_ p: ExactPoint, _ a: ExactPoint, _ b: ExactPoint, _ c: ExactPoint) -> Int {
    let u = wide(b.at &- a.at), v = wide(c.at &- a.at), w = wide(p.at &- a.at)
    let whole = sign(u, v, w)
    return whole != 0 ? whole : sign([u], [v], [w, wide(p.nudge)] + steps)
  }

  /// The same for a point of the second shape and a triangle of the first.
  static func side(_ q: ExactPoint, ofFirst a: ExactPoint, _ b: ExactPoint, _ c: ExactPoint) -> Int {
    let u = wide(b.at &- a.at), v = wide(c.at &- a.at), w = wide(q.at &- a.at)
    let whole = sign(u, v, w)
    return whole != 0 ? whole : sign([u, wide(b.nudge &- a.nudge)], [v, wide(c.nudge &- a.nudge)], [w, wide(0 &- a.nudge)] + steps.map { 0 &- $0 })
  }

  /// Which way round the line from `p` to `q` of the first shape passes the one from `a` to `b` of the second. Turning one of them round
  /// turns the sign. 0 only when they are parallel.
  static func turn(_ p: ExactPoint, _ q: ExactPoint, _ a: ExactPoint, _ b: ExactPoint) -> Int {
    let u = wide(q.at &- p.at), e = wide(b.at &- a.at), w = wide(a.at &- p.at)
    let whole = sign(u, e, w)
    return whole != 0 ? whole : sign([u, wide(q.nudge &- p.nudge)], [e], [w, wide(0 &- p.nudge)] + steps.map { 0 &- $0 })
  }

  /// Whether the line from `p` to `q` of the first shape goes through a triangle of the second: 1 from its front to its back, −1 from its
  /// back to its front, else 0.
  static func crossing(_ p: ExactPoint, _ q: ExactPoint, _ a: ExactPoint, _ b: ExactPoint, _ c: ExactPoint) -> Int {
    let from = side(p, a, b, c)
    guard from != side(q, a, b, c) else { return 0 }
    let turn = turn(p, q, a, b)
    return turn == self.turn(p, q, b, c) && turn == self.turn(p, q, c, a) ? (from > 0 ? 1 : -1) : 0
  }

  /// The same for a line of the second shape and a triangle of the first.
  static func crossing(_ p: ExactPoint, _ q: ExactPoint, first a: ExactPoint, _ b: ExactPoint, _ c: ExactPoint) -> Int {
    let from = side(p, ofFirst: a, b, c)
    guard from != side(q, ofFirst: a, b, c) else { return 0 }
    let turn = turn(a, b, p, q)
    return turn == self.turn(b, c, p, q) && turn == self.turn(c, a, p, q) ? (from > 0 ? 1 : -1) : 0
  }
}

extension Int128 {
  fileprivate var signum128: Int { self > 0 ? 1 : self < 0 ? -1 : 0 }
}
