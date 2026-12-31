import simd

/// The place on a surface that is nearest to another one.
public struct NearestPlace: Equatable, Sendable {
  public let place: SIMD3<Float>, distance: Float
  /// Which of the triangles it is on.
  public let triangle: Int

  /// On the triangles of a mesh that is `scale` times as large along its axes: `p`, the place and how far away that is are in that size. It looks at each of them, a few
  /// milliseconds for a million: not in a frame. Nil when none is nearer than `most`.
  public init?(to p: SIMD3<Float>, positions: [SIMD3<Float>], indices: [UInt32], scale: SIMD3<Float> = .one, within most: Float = .infinity) {
    var best = most * most, found = -1, at = SIMD3<Float>.zero
    positions.withUnsafeBufferPointer { positions in
      indices.withUnsafeBufferPointer { indices in
        for t in 0..<indices.count / 3 {
          let a = positions[Int(indices[3 * t])] * scale - p, b = positions[Int(indices[3 * t + 1])] * scale - p, c = positions[Int(indices[3 * t + 2])] * scale - p
          // Most are farther away with the whole of their box.
          let low = simd_min(simd_min(a, b), c), high = simd_max(simd_max(a, b), c), gap = simd_max(simd_max(low, -high), .zero)
          guard simd_length_squared(gap) < best else { continue }
          let near = Self.nearest(a, b, c), far = simd_length_squared(near)
          if far < best { (best, found, at) = (far, t, near) }
        }
      }
    }
    guard found >= 0 else { return nil }
    (place, distance, triangle) = (p + at, best.squareRoot(), found)
  }

  /// The place of a triangle that is nearest to 0: a corner, on a side, or inside. One without an area gives one of its own places, if not always the nearest.
  private static func nearest(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
    let ab = b - a, ac = c - a, ofA = (-simd_dot(ab, a), -simd_dot(ac, a))
    if ofA.0 <= 0, ofA.1 <= 0 { return a }
    let ofB = (-simd_dot(ab, b), -simd_dot(ac, b))
    if ofB.0 >= 0, ofB.1 <= ofB.0 { return b }
    func part(_ x: Float, _ whole: Float) -> Float { whole > 0 ? min(max(x / whole, 0), 1) : 0 }
    let atC = ofA.0 * ofB.1 - ofB.0 * ofA.1
    if atC <= 0, ofA.0 >= 0, ofB.0 <= 0 { return a + ab * part(ofA.0, ofA.0 - ofB.0) }
    let ofC = (-simd_dot(ab, c), -simd_dot(ac, c))
    if ofC.1 >= 0, ofC.0 <= ofC.1 { return c }
    let atB = ofC.0 * ofA.1 - ofA.0 * ofC.1
    if atB <= 0, ofA.1 >= 0, ofC.1 <= 0 { return a + ac * part(ofA.1, ofA.1 - ofC.1) }
    let atA = ofB.0 * ofC.1 - ofC.0 * ofB.1, up = ofB.1 - ofB.0, down = ofC.0 - ofC.1
    if atA <= 0, up >= 0, down >= 0 { return b + (c - b) * part(up, up + down) }
    let whole = atA + atB + atC
    return a + ab * part(atB, whole) + ac * part(atC, whole)
  }
}
