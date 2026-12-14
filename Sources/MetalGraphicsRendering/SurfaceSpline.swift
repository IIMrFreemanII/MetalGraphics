import Foundation
import simd

/// A natural cubic through 3D guide stations, with continuous first and
/// second derivatives. The default parameter is the station index.
/// Use the same knots for all guides that describe one loft.
public struct SurfaceSpline: Sendable {
  private typealias D = SIMD3<Double>
  private let knots: [Float]
  private let points: [SIMD3<Float>]
  private let moments: [D]

  public init(_ points: [SIMD3<Float>], knots: [Float]? = nil) throws {
    let count = points.count
    guard (2...4_000_000).contains(count),
      points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
    else { throw GeometryInputError.curve }
    let t = knots ?? points.indices.map { Float($0) }
    guard t.count == count, t.allSatisfy(\.isFinite),
      t.indices.dropFirst().allSatisfy({ t[$0] > t[$0 - 1] })
    else { throw GeometryInputError.curve }

    // Solve for station second derivatives in O(n). The two end moments
    // are zero. Use Double for differences of tightly spaced Float knots.
    var upper = [Double](repeating: 0, count: count)
    var m = [D](repeating: .zero, count: count)
    for i in 1..<(count - 1) {
      let h = Double(t[i]) - Double(t[i - 1])
      let k = Double(t[i + 1]) - Double(t[i])
      let a = (D(points[i]) - D(points[i - 1])) / h
      let b = (D(points[i + 1]) - D(points[i])) / k
      let pivot = 2 * (h + k) - h * upper[i - 1]
      upper[i] = k / pivot
      m[i] = ((b - a) * 6 - m[i - 1] * h) / pivot
    }
    for i in (1..<(count - 1)).reversed() {
      m[i] -= m[i + 1] * upper[i]
    }

    // Bound each span by its Bézier control hull, including both
    // derivatives. Reject scales that would overflow the Float API.
    func fits(_ value: D) -> Bool {
      simd_abs(value).max() <= Double(Float.greatestFiniteMagnitude)
    }
    for i in 0..<(count - 1) {
      let h = Double(t[i + 1]) - Double(t[i])
      let a = D(points[i])
      let b = D(points[i + 1])
      let slope = (b - a) / h
      let left = slope - (m[i] * 2 + m[i + 1]) * (h / 6)
      let right = slope + (m[i] + m[i + 1] * 2) * (h / 6)
      guard fits(m[i]), fits(left), fits(right), fits(left + m[i] * (h / 2)),
        fits(a + left * (h / 3)), fits(b - right * (h / 3))
      else { throw GeometryInputError.curve }
    }
    self.knots = t
    self.points = points
    self.moments = m
  }

  // Clamp to the guide domain. NaN samples use the first station.
  private func span(_ t: Float) -> (Int, Double, Double) {
    var lo = 0
    var hi = knots.count - 1
    let x = t.isNaN ? knots[0] : min(max(t, knots[0]), knots[hi])
    while hi - lo > 1 {
      let mid = (lo + hi) / 2
      if x < knots[mid] { hi = mid } else { lo = mid }
    }
    let h = Double(knots[hi]) - Double(knots[lo])
    return (lo, (Double(x) - Double(knots[lo])) / h, h)
  }

  public func point(_ t: Float) -> SIMD3<Float> {
    let (i, b, h) = span(t)
    let a = 1 - b
    let chord = D(points[i]) * a + D(points[i + 1]) * b
    let bend = moments[i] * (a * a * a - a) + moments[i + 1] * (b * b * b - b)
    return SIMD3<Float>(chord + bend * (h * h / 6))
  }

  /// The derivative with respect to the knot parameter, without normalization.
  public func tangent(_ t: Float) -> SIMD3<Float> {
    let (i, b, h) = span(t)
    let a = 1 - b
    let slope = (D(points[i + 1]) - D(points[i])) / h
    let bend = moments[i] * (1 - 3 * a * a) + moments[i + 1] * (3 * b * b - 1)
    return SIMD3<Float>(slope + bend * (h / 6))
  }

  public func secondDerivative(_ t: Float) -> SIMD3<Float> {
    let (i, b, _) = span(t)
    return SIMD3<Float>(moments[i] * (1 - b) + moments[i + 1] * b)
  }
}
