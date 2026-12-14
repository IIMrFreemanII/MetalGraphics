import Foundation
import simd

/// A closed 3D profile. The parameter advances by one turn from 0 to 1.
/// Use a common start and winding across a loft to avoid twisting the skin.
public struct SurfaceProfile: Sendable {
  public typealias Point = SIMD3<Float>
  // Three points per cubic: start, outgoing handle, next incoming handle.
  // The end anchor is the next start, including across the wrap.
  fileprivate let controls: [Point]
  public var segments: Int { controls.count / 3 }

  private static func validate(_ points: [Point]) throws {
    guard !points.isEmpty, points.contains(where: { $0 != points[0] }),
      points.allSatisfy({ p in
        p.x.isFinite && p.y.isFinite && p.z.isFinite
          && simd_abs(p).max() <= Float.greatestFiniteMagnitude / 32
      })
    else { throw GeometryInputError.curve }
  }

  /// A closed chain of cubic Béziers. Include exactly three points per span
  /// and omit the duplicate final anchor. The handles determine continuity.
  public static func bezier(_ controls: [Point]) throws -> Self {
    guard (6...12288).contains(controls.count), controls.count.isMultiple(of: 3)
    else { throw GeometryInputError.curve }
    try validate(controls)
    return Self(controls: controls)
  }

  /// Uniform periodic cubic, C² through the wrap. At u=0 the weights of
  /// the last, first and second cage vertices are 1/6, 4/6 and 1/6.
  public static func bSpline(_ controls: [Point]) throws -> Self {
    let n = controls.count
    guard (3...4096).contains(n) else { throw GeometryInputError.curve }
    try validate(controls)
    var cubic = [Point]()
    cubic.reserveCapacity(3 * n)
    for i in controls.indices {
      let a = controls[(i + n - 1) % n]
      let b = controls[i]
      let c = controls[(i + 1) % n]
      cubic.append((a + b * 4 + c) / 6)
      cubic.append((b * 2 + c) / 3)
      cubic.append((b + c * 2) / 3)
    }
    return Self(controls: cubic)
  }

  /// C² cubic approximation in XZ. Interpolates the ellipse at every
  /// station, with +Z at u=0 and +X at u=0.25 for a multiple of four spans.
  public static func ellipse(center: Point, radii: SIMD2<Float>, segments: Int = 16) throws -> Self
  {
    guard (4...4096).contains(segments), radii.x > 0, radii.y > 0 else {
      throw GeometryInputError.curve
    }
    let step = 2 * Double.pi / Double(segments)
    let scale = 3 / (2 + cos(step))
    return try bSpline(
      (0..<segments).map { i in
        let a = Double(i) * step
        let x = Float(sin(a) * scale) * radii.x
        let z = Float(cos(a) * scale) * radii.y
        return center + Point(x, 0, z)
      })
  }

  fileprivate static func wrap(_ u: Float) -> Float {
    guard u.isFinite else { return 0 }
    let t = u - floor(u)
    return t < 1 ? t : 0
  }

  fileprivate static func cubic(_ a: Point, _ b: Point, _ c: Point, _ d: Point, _ t: Float) -> Point
  {
    let s = 1 - t
    let left = (a * s + b * (3 * t)) * (s * s)
    let right = (c * (3 * s) + d * t) * (t * t)
    return left + right
  }

  public func point(_ u: Float) -> Point {
    let v = Self.wrap(u) * Float(segments)
    let i = min(segments - 1, Int(v))
    let j = 3 * i
    return Self.cubic(
      controls[j], controls[j + 1], controls[j + 2], controls[(j + 3) % controls.count],
      v - Float(i))
  }

  // Restrict to a common span without resampling away the interior handles.
  fileprivate func split(_ breaks: [Float]) -> [Point] {
    if breaks.count == segments + 1 { return controls }
    var out = [Point]()
    out.reserveCapacity(3 * (breaks.count - 1))
    for (l, r) in zip(breaks, breaks.dropFirst()) {
      let n = Float(segments)
      let i = min(segments - 1, Int((l + r) * 0.5 * n))
      let j = 3 * i
      let a = controls[j]
      let b = controls[j + 1]
      let c = controls[j + 2]
      let d = controls[(j + 3) % controls.count]
      let start = max(0, l * n - Float(i))
      let end = min(1, r * n - Float(i))
      func handle(_ t: Float, _ step: Float) -> Point {
        let s = 1 - t
        let slope = (b - a) * (s * s) + (c - b) * (2 * t * s) + (d - c) * (t * t)
        return Self.cubic(a, b, c, d, t) + slope * step
      }
      out.append(Self.cubic(a, b, c, d, start))
      out.append(handle(start, end - start))
      out.append(handle(end, start - end))
    }
    return out
  }
}

/// A displacement along a fixed profile parameter, one vector per station.
/// Zero offsets keep an existing silhouette anchored while a neighbor moves.
public struct SurfaceRail: Sendable {
  public let u: Float
  public let offsets: [SIMD3<Float>]
  public init(u: Float, offsets: [SIMD3<Float>]) {
    self.u = u
    self.offsets = offsets
  }
}

@resultBuilder
public enum SurfaceLoftBuilder {
  public enum Element: Sendable {
    case profile(SurfaceProfile)
    case rail(SurfaceRail)
  }
  public static func buildExpression(_ value: SurfaceProfile) -> [Element] { [.profile(value)] }
  public static func buildExpression(_ value: SurfaceRail) -> [Element] { [.rail(value)] }
  public static func buildBlock(_ values: [Element]...) -> [Element] { values.flatMap { $0 } }
  public static func buildArray(_ values: [[Element]]) -> [Element] { values.flatMap { $0 } }
  public static func buildOptional(_ value: [Element]?) -> [Element] { value ?? [] }
  public static func buildEither(first value: [Element]) -> [Element] { value }
  public static func buildEither(second value: [Element]) -> [Element] { value }
}

/// Position and first two derivatives in the same parameter, in model units.
public struct SurfaceJet: Sendable {
  public typealias Point = SIMD3<Float>
  public let position: Point
  public let first: Point
  public let second: Point
  /// Arc-length second derivative, in inverse model units. Use this
  /// vector for curvature combs. At a stationary point it is undefined.
  public var curvatureVector: Point? {
    let d = SIMD3<Double>(first)
    let a = SIMD3<Double>(second)
    let speed2 = dot(d, d)
    guard speed2.isFinite, speed2 > 0 else { return nil }
    let normal = a - d * (dot(d, a) / speed2)
    let bend = Point(normal / speed2)
    guard bend.x.isFinite, bend.y.isFinite, bend.z.isFinite else { return nil }
    return bend
  }

  public init(position: Point, first: Point, second: Point) {
    self.position = position
    self.first = first
    self.second = second
  }
}

/// Interpolating tensor-product loft. Natural cubics in the shared knot
/// parameter join corresponding Bézier handles. A periodic quintic blend
/// between displacement rails has zero first and second derivatives at
/// their boundaries. C² profiles therefore remain C² wherever regular.
public struct SurfaceLoft: Sendable {
  public typealias Point = SIMD3<Float>
  public let knots: [Float]
  private let breaks: [Float]
  private let guides: [SurfaceSpline]
  private let rails: [(u: Float, guide: SurfaceSpline)]

  public init(
    knots: [Float]? = nil, @SurfaceLoftBuilder _ build: () throws -> [SurfaceLoftBuilder.Element]
  ) throws {
    var profiles = [SurfaceProfile]()
    var rails = [SurfaceRail]()
    for item in try build() {
      switch item {
      case .profile(let p): profiles.append(p)
      case .rail(let r): rails.append(r)
      }
    }
    try self.init(profiles: profiles, knots: knots, rails: rails)
  }

  public init(profiles: [SurfaceProfile], knots: [Float]? = nil, rails: [SurfaceRail] = []) throws {
    let n = profiles.count
    guard (2...4096).contains(n), rails.count <= 4096 else { throw GeometryInputError.curve }
    let k = knots ?? (0..<n).map { Float($0) }
    guard k.count == n, k.allSatisfy(\.isFinite), zip(k, k.dropFirst()).allSatisfy({ $0 < $1 }),
      rails.allSatisfy({ $0.offsets.count == n && $0.u.isFinite && (0...1).contains($0.u) })
    else { throw GeometryInputError.curve }
    self.knots = k
    var cuts: Set<Float> = []
    for count in Set(profiles.map(\.segments)) {
      for j in 0...count { cuts.insert(Float(j) / Float(count)) }
      guard n * (3 * (cuts.count - 1) + rails.count) <= 1_000_000 else {
        throw GeometryInputError.curve
      }
    }
    let breaks = cuts.sorted()
    self.breaks = breaks
    let cage = profiles.map { $0.split(breaks) }
    self.guides = try cage[0].indices.map { i in
      try SurfaceSpline(cage.map { $0[i] }, knots: k)
    }
    var sorted = try rails.map { rail in
      (u: SurfaceProfile.wrap(rail.u), guide: try SurfaceSpline(rail.offsets, knots: k))
    }
    if sorted.count == 1 {
      let zero = try SurfaceSpline(Array(repeating: Point.zero, count: n), knots: k)
      sorted.append((SurfaceProfile.wrap(sorted[0].u + 0.5), zero))
    }
    sorted.sort { $0.u < $1.u }
    guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.u < $1.u })
    else { throw GeometryInputError.curve }
    self.rails = sorted
  }

  private enum Angular { case value, first, second }
  private func evaluate(
    _ parameter: Float, _ derivative: Angular = .value,
    _ sample: (SurfaceSpline) -> Point
  ) -> Point {
    let u = SurfaceProfile.wrap(parameter)
    var lo = 0
    var hi = breaks.count - 1
    while hi - lo > 1 {
      let mid = (lo + hi) / 2
      if u < breaks[mid] { hi = mid } else { lo = mid }
    }
    let dt = breaks[hi] - breaks[lo]
    let t = (u - breaks[lo]) / dt
    let j = 3 * lo
    let p0 = sample(guides[j])
    let p1 = sample(guides[j + 1])
    let p2 = sample(guides[j + 2])
    let p3 = sample(guides[(j + 3) % guides.count])
    let p: Point
    switch derivative {
    case .value:
      p = SurfaceProfile.cubic(p0, p1, p2, p3, t)
    case .first:
      let s = 1 - t
      let tangent = (p1 - p0) * (s * s) + (p2 - p1) * (2 * t * s) + (p3 - p2) * (t * t)
      p = tangent * (3 / dt)
    case .second:
      let a = (p2 - p1) - (p1 - p0)
      let b = (p3 - p2) - (p2 - p1)
      p = (a * (1 - t) + b * t) * (6 / (dt * dt))
    }
    if rails.isEmpty { return p }
    lo = 0
    hi = rails.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if rails[mid].u <= u { lo = mid + 1 } else { hi = mid }
    }
    let a = rails[(lo + rails.count - 1) % rails.count]
    let b = rails[lo % rails.count]
    let delta = b.u > a.u ? b.u - a.u : (1 - a.u) + b.u
    let distance = u >= a.u ? u - a.u : (1 - a.u) + u
    let f = min(1, distance / delta)
    switch derivative {
    case .value:
      let w = f * f * f * (10 + f * (6 * f - 15))
      return p + (sample(a.guide) * (1 - w) + sample(b.guide) * w)
    case .first:
      let slope = 30 * f * f * (1 - f) * (1 - f)
      return p + (sample(b.guide) - sample(a.guide)) * (slope / delta)
    case .second:
      let bend = 60 * f * (1 - f) * (1 - 2 * f)
      return p + (sample(b.guide) - sample(a.guide)) * (bend / (delta * delta))
    }
  }

  /// Use fractional station indices for trim placement. Use point(_:knot:)
  /// when differentiating, since nonuniform station spacings change speed.
  public func point(_ u: Float, _ station: Float) -> Point {
    let v = station.isNaN ? 0 : min(Float(knots.count - 1), max(0, station))
    let i = min(knots.count - 2, Int(v))
    let t = v - Float(i)
    return point(u, knot: knots[i] * (1 - t) + knots[i + 1] * t)
  }
  public func point(_ u: Float, knot: Float) -> Point {
    evaluate(u) { $0.point(knot) }
  }
  public func jet(_ u: Float, knot: Float) -> SurfaceJet {
    SurfaceJet(
      position: point(u, knot: knot),
      first: evaluate(u) { $0.tangent(knot) },
      second: evaluate(u) { $0.secondDerivative(knot) })
  }

  /// Position and derivatives with respect to turns around the profile,
  /// including the contribution of adjacent rails.
  public func sectionJet(_ u: Float, knot: Float) -> SurfaceJet {
    SurfaceJet(
      position: point(u, knot: knot),
      first: evaluate(u, .first) { $0.point(knot) },
      second: evaluate(u, .second) { $0.point(knot) })
  }

  /// Unit-square view of the full loft for a wrapped shell.
  public var panel: SurfacePanel {
    SurfacePanel { u, v in self.point(u, v * Float(self.knots.count - 1)) }
  }
}

extension SurfacePanel {
  /// A quintic Hermite patch across two boundary curves. Derivatives must
  /// refer to the bridge's v parameter, both pointing from start to end.
  /// Matching all three boundary data gives C² and thus G² at regular joins.
  public static func blend(
    from start: @escaping (Float) -> SurfaceJet, to end: @escaping (Float) -> SurfaceJet
  ) -> SurfacePanel {
    SurfacePanel { u, v in
      let a = start(u)
      let b = end(u)
      let w = 1 - v
      let p1 = a.position + a.first / 5
      let p2 = a.position + a.first * 0.4 + a.second / 20
      let p3 = b.position - b.first * 0.4 + b.second / 20
      let p4 = b.position - b.first / 5
      let left = (a.position * (w * w) + p1 * (5 * w * v) + p2 * (10 * v * v)) * (w * w * w)
      let right = (b.position * (v * v) + p4 * (5 * w * v) + p3 * (10 * w * w)) * (v * v * v)
      return left + right
    }
  }
}
