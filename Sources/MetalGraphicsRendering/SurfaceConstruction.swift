import Foundation
import simd

// Local nonzero B-spline basis functions. Double precision keeps the
// homogeneous coordinates well conditioned across uneven knot intervals.
private struct RationalAxis: Sendable {
  let degree, count: Int
  let knots: [Double]

  init(_ count: Int, degree: Int, knots: [Float]?) throws {
    guard (2...65536).contains(count), (1...32).contains(degree), degree < count
    else { throw GeometryInputError.curve }
    self.degree = degree
    self.count = count
    let size = count + degree + 1
    if let knots {
      guard knots.count == size, knots.allSatisfy(\.isFinite),
        zip(knots, knots.dropFirst()).allSatisfy({ $0 <= $1 }),
        knots[degree] < knots[count],
        knots[degree] < knots[degree + 1], knots[count - 1] < knots[count]
      else { throw GeometryInputError.curve }
      // Allow C0 at an internal knot, but no jump within one profile.
      for i in (degree + 1)..<count where knots[i] == knots[i - degree] {
        throw GeometryInputError.curve
      }
      self.knots = knots.map(Double.init)
    } else {
      self.knots = (0..<size).map {
        Double(min(max(0, $0 - degree), count - degree)) / Double(count - degree)
      }
    }
  }

  func basis(_ fraction: Float) -> (Int, [Double]) {
    let f = Double(min(1, max(0, fraction)))
    let t = knots[degree] * (1 - f) + knots[count] * f
    var lo = degree
    var hi = count
    while hi - lo > 1 {
      let mid = (hi + lo) / 2
      if knots[mid] > t { hi = mid } else { lo = mid }
    }
    var weights = [Double](repeating: 0, count: degree + 1)
    weights[0] = 1
    for j in 1...degree {
      var carry = 0.0
      for k in 0..<j {
        let a = knots[lo + 1 + k - j]
        let b = knots[lo + 1 + k]
        let scale = weights[k] / (b - a)
        weights[k] = carry + (b - t) * scale
        carry = (t - a) * scale
      }
      weights[j] = carry
    }
    return (lo - degree, weights)
  }
}

/// Rational B-spline with a normalized parameter. Pass the entire knot
/// sequence (control count + degree + 1) or omit it for open uniform knots.
public struct NURBSCurve: Sendable {
  public typealias Point = SIMD3<Float>
  private let axis: RationalAxis
  private let cage: [SIMD4<Double>]

  public init(_ controls: [Point], degree: Int, knots: [Float]? = nil, weights: [Float]? = nil)
    throws
  {
    axis = try RationalAxis(controls.count, degree: degree, knots: knots)
    guard weights == nil || weights?.count == controls.count else { throw GeometryInputError.curve }
    cage = try controls.enumerated().map { i, p in
      let w = Double(weights?[i] ?? 1)
      guard p.x.isFinite, p.y.isFinite, p.z.isFinite, w.isFinite, w > 0 else {
        throw GeometryInputError.curve
      }
      return SIMD4(SIMD3<Double>(p) * w, w)
    }
  }

  fileprivate func homogeneous(_ u: Float) -> SIMD4<Double> {
    let (start, weights) = axis.basis(u)
    var p = SIMD4<Double>.zero
    for i in weights.indices { p += cage[start + i] * weights[i] }
    return p
  }

  public func point(_ u: Float) -> Point {
    guard u.isFinite else { return Point(repeating: .nan) }
    let p = homogeneous(u)
    return Point(SIMD3(p.x, p.y, p.z) / p.w)
  }
}

/// Tensor product using a row-major cage, U varying across a row and
/// V varying between rows. The last division occurs after both blends.
public struct NURBSSurface: Sendable {
  private let rows: [NURBSCurve]
  private let axis: RationalAxis

  public init(
    _ controls: [[SIMD3<Float>]], degreeU: Int, degreeV: Int, knotsU: [Float]? = nil,
    knotsV: [Float]? = nil, weights: [[Float]]? = nil
  ) throws {
    axis = try RationalAxis(controls.count, degree: degreeV, knots: knotsV)
    let width = controls[0].count
    guard width <= 1_000_000 / controls.count, controls.allSatisfy({ $0.count == width }),
      weights == nil || weights?.count == controls.count
    else { throw GeometryInputError.curve }
    rows = try controls.indices.map {
      try NURBSCurve(controls[$0], degree: degreeU, knots: knotsU, weights: weights?[$0])
    }
  }

  public func point(_ u: Float, _ v: Float) -> SIMD3<Float> {
    guard u.isFinite, v.isFinite else { return SIMD3(repeating: .nan) }
    let (start, weights) = axis.basis(v)
    var p = SIMD4<Double>.zero
    for i in weights.indices { p += rows[start + i].homogeneous(u) * weights[i] }
    return SIMD3<Float>(SIMD3(p.x, p.y, p.z) / p.w)
  }

  public var panel: SurfacePanel { SurfacePanel { u, v in self.point(u, v) } }
}

extension SurfacePanel {
  /// Replace a narrow band of this patch at v=0 so it meets the previous
  /// patch at v=1. Both must run in the same U direction. For regular C²
  /// input this also matches the mixed derivative, without estimating jets.
  /// Speed is the incoming parameter speed relative to the previous patch.
  public func matchedG2(after previous: SurfacePanel, width: Float = 0.2, speed: Float = 1) throws
    -> Self
  {
    guard width > 0, width <= 1, speed > 0, 3 * speed * width <= 1
    else { throw GeometryInputError.curve }
    return SurfacePanel { u, v in
      if v <= 0 { return previous.point(u, 1) }
      if v >= width { return self.point(u, v) }
      let d = speed * v
      // Reflect three source points through the seam. For k = 0, 1, 2
      // the moment 6(-1)^k - 8(-2)^k + 3(-3)^k is exactly 1.
      let a = SIMD3<Double>(previous.point(u, 1 - d))
      let b = SIMD3<Double>(previous.point(u, 1 - 2 * d))
      let c = SIMD3<Double>(previous.point(u, 1 - 3 * d))
      let extensionPoint = a + (a - b) * 5 + (c - b) * 3
      let t = Double(v / width)
      let s = t * t * t * (10 + t * (6 * t - 15))
      return Point(extensionPoint * (1 - s) + SIMD3<Double>(self.point(u, v)) * s)
    }
  }

  /// A welded surface with one row of shared vertex IDs between adjacent
  /// patches. The first v=1 and second v=0 boundaries must agree in U.
  /// Refine against both sides before tessellating. Reject mismatched seams
  /// and refinement budgets that do not meet the requested tolerance.
  public func joinedMesh(
    to next: SurfacePanel, columns: Int, rows: Int, tolerance: Float, maxDepth: Int = 4,
    seamTolerance: Float = 1e-6
  ) throws -> Geometry {
    guard seamTolerance.isFinite, seamTolerance >= 0, (1...2048).contains(rows)
    else { throw GeometryInputError.points }
    let combined = SurfacePanel { u, v in
      v <= 0.5 ? self.point(u, 2 * v) : next.point(u, 2 * v - 1)
    }
    let grid = try combined.sampling(columns, rows * 2, tolerance: tolerance, maxDepth: maxDepth)
    guard grid.reachedTolerance else { throw GeometryInputError.curve }
    for (a, b) in zip(grid.u, grid.u.dropFirst()) {
      for u in [a, (a + b) * 0.5, b] {
        guard simd_distance(self.point(u, 1), next.point(u, 0)) <= seamTolerance
        else { throw GeometryInputError.topology }
      }
    }
    let w = grid.u.count
    var pts = [Point]()
    var faces = [[Int]]()
    for v in grid.v {
      for (i, u) in grid.u.enumerated() {
        let k = pts.count
        pts.append(combined.point(u, v))
        if k >= w && i > 0 {
          faces.append([k - w - 1, k - w, k])
          faces.append([k - w - 1, k, k - 1])
        }
      }
    }
    let mesh = PolygonSurface(points: pts, primitives: faces)
    _ = try mesh.halfEdges()
    return Geometry(surface: mesh)
  }
}
