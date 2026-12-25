import simd

extension RigidShape {
  /// Evenly spread: what lies farthest along none of them hardly stands out of the rest.
  private static let ways: [SIMD3<Float>] = (0..<96).map { (i: Int) -> SIMD3<Float> in
    let y: Float = 1 - (2 * Float(i) + 1) / 96
    let r: Float = (1 - y * y).squareRoot(), turn: Float = Float(i) * 2.399963
    return SIMD3<Float>(cos(turn) * r, y, sin(turn) * r)
  }

  /// A hull with few corners around as much of the points as those can hold: each corner is the point that lay farthest outside the ones
  /// before. The same points give the same corners. What is flat gives a shape that is not solid.
  public static func convex(fitting points: [SIMD3<Float>], corners: Int) -> RigidShape {
    let count = min(max(corners, 4), 32)
    var best = ways.map { _ in -Float.infinity }, at = ways.map { _ in 0 }
    for (i, p) in points.enumerated() {
      for k in ways.indices {
        let d = dot(p, ways[k])
        if d > best[k] { (best[k], at[k]) = (d, i) }
      }
    }
    var all = [SIMD3<Float>]()
    for i in at where !points.isEmpty && !all.contains(points[i]) { all.append(points[i]) }
    guard all.count > 4 else { return .convex(all) }

    // The first four: as large a body as there is without looking at every one.
    func farthest(_ distance: (SIMD3<Float>) -> Float) -> SIMD3<Float> { all.max { distance($0) < distance($1) }! }
    let a = farthest { length_squared($0 - all[0]) }, b = farthest { length_squared($0 - a) }
    let c = farthest { length_squared(cross($0 - a, b - a)) }, n = cross(b - a, c - a)
    var out = [a, b, c, farthest { abs(dot($0 - a, n)) }]
    while out.count < count {
      guard let hull = try? RigidHull(out) else { return .convex(out) }
      var most: Float = 1e-5, next: SIMD3<Float>?
      for p in all {
        let outside = hull.faces.reduce(-Float.infinity) { max($0, dot($1, SIMD4(p, -1))) }
        if outside > most { (most, next) = (outside, p) }
      }
      guard let next else { break }
      out.append(next)
    }
    return .convex(out)
  }
}
