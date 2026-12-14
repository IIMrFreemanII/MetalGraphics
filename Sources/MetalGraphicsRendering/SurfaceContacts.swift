import Foundation
import simd

/// One transverse crossing with corresponding coordinates in each input
/// patch. The two UV paths can be used directly as trimming contours.
public struct SurfaceContact: Sendable {
  public let position: SIMD3<Float>
  public let first, second: SIMD2<Float>
  public init(position: SIMD3<Float>, first: SIMD2<Float>, second: SIMD2<Float>) {
    self.position = position
    self.first = first
    self.second = second
  }
}

private typealias PatchPoint = SIMD3<Double>
private typealias PatchUV = SIMD2<Double>

// Transverse triangle pairs give short polylines on the two sampled
// surfaces. Refine those seeds on the original evaluators after welding.
private struct TraceGrid {
  let tree: SurfaceIndex
  let uv: [PatchUV]

  init(_ panel: SurfacePanel, _ resolution: Int) throws {
    var coords = [PatchUV]()
    var points = [SIMD3<Float>]()
    var faces = [[Int]]()
    let stride = resolution + 1
    for j in 0...resolution {
      for i in 0...resolution {
        let p = PatchUV(Double(i), Double(j)) / Double(resolution)
        let k = coords.count
        coords.append(p)
        points.append(panel.point(Float(p.x), Float(p.y)))
        if i > 0 && j > 0 {
          faces.append([k - stride - 1, k - stride, k])
          faces.append([k - stride - 1, k, k - 1])
        }
      }
    }
    uv = coords
    tree = try SurfaceIndex(PolygonSurface(points: points, primitives: faces))
  }

  struct Face {
    let p: [PatchPoint]
    let uv: [PatchUV]
    let n: PatchPoint
    init(_ ids: SIMD3<Int>, _ grid: TraceGrid) throws {
      p = (0..<3).map { PatchPoint(grid.tree.points[ids[$0]]) }
      uv = (0..<3).map { grid.uv[ids[$0]] }
      let normal = cross(p[1] - p[0], p[2] - p[0])
      guard length_squared(normal) > 0 else { throw SurfaceConstructionError.nonTransverse }
      n = normalize(normal)
    }

    /// Intersect a triangle with the other plane and retain the coordinate
    /// along their common axis. A lone touching vertex does not form a cut.
    func interval(_ other: Face, along axis: PatchPoint) -> [(Double, PatchUV)]? {
      var ends = [(Double, PatchUV)]()
      var k = 2
      var a = dot(p[k] - other.p[0], other.n)
      for i in 0..<3 {
        let b = dot(p[i] - other.p[0], other.n)
        if a * b < 0 {
          let t = a / (a - b)
          let point = p[k] + (p[i] - p[k]) * t
          ends.append((dot(point, axis), uv[k] + (uv[i] - uv[k]) * t))
        }
        if b == 0 { ends.append((dot(p[i], axis), uv[i])) }
        k = i
        a = b
      }
      guard ends.count == 2 else { return nil }
      if ends[0].0 > ends[1].0 { ends.swapAt(0, 1) }
      return ends
    }

    func segment(_ other: Face, tolerance: Double) throws -> [(PatchUV, PatchUV)]? {
      let d = cross(n, other.n)
      if length_squared(d) < 1e-20 {
        // A coplanar area is not a unique intersection curve. Reject it
        // only if the triangles actually overlap in their common plane.
        if abs(dot(n, other.p[0] - p[0])) > 1e-12 { return nil }
        for (a, b) in [(self, other), (other, self)] {
          for i in 0..<3 {
            let inward = cross(a.n, a.p[(i + 1) % 3] - a.p[i])
            if b.p.allSatisfy({ dot($0 - a.p[i], inward) <= 0 }) { return nil }
          }
        }
        throw SurfaceConstructionError.nonTransverse
      }
      let axis = normalize(d)
      guard let x = interval(other, along: axis), let y = other.interval(self, along: axis)
      else { return nil }
      let lower = max(x[0].0, y[0].0)
      let upper = min(x[1].0, y[1].0)
      guard upper - lower > tolerance else { return nil }
      func value(_ ends: [(Double, PatchUV)], _ t: Double) -> PatchUV {
        let f = (t - ends[0].0) / (ends[1].0 - ends[0].0)
        return ends[0].1 + (ends[1].1 - ends[0].1) * f
      }
      return [(value(x, lower), value(y, lower)), (value(x, upper), value(y, upper))]
    }
  }
}

// Offset surfaces meet along the path of the center of the rolling ball.
// Solve three coincidence equations in four parameters, with optional
// station constraint for rolling. Projection uses damped least squares.
private struct ContactPatch {
  let panel: SurfacePanel
  let offset: Double
  func point(_ uv: PatchUV) throws -> PatchPoint {
    let p = PatchPoint(panel.point(Float(uv.x), Float(uv.y)))
    guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw GeometryInputError.points }
    return p
  }
  func derivative(
    _ uv: PatchUV, axis: Int, h: Double,
    evaluator: (PatchUV) throws -> PatchPoint
  ) throws -> PatchPoint {
    var lo = uv
    var hi = uv
    lo[axis] = max(0, lo[axis] - h)
    hi[axis] = min(1, hi[axis] + h)
    return try (evaluator(hi) - evaluator(lo)) / (hi[axis] - lo[axis])
  }
  func normal(_ uv: PatchUV) throws -> PatchPoint {
    let a = try derivative(uv, axis: 0, h: 0.0005, evaluator: point)
    let b = try derivative(uv, axis: 1, h: 0.0005, evaluator: point)
    let n = cross(a, b)
    guard length_squared(n) > 1e-24 else { throw SurfaceConstructionError.nonTransverse }
    return normalize(n)
  }
  func center(_ uv: PatchUV) throws -> PatchPoint {
    if offset == 0 { return try point(uv) }
    return try point(uv) + offset * normal(uv)
  }

  func solve(
    _ b: Self, x first: PatchUV, y second: PatchUV,
    at station: PatchPoint? = nil, tolerance: Double
  ) throws -> SurfaceContact {
    typealias Four = SIMD4<Double>
    var x = first
    var y = second
    let direction = try cross(normal(x), b.normal(y))
    guard length_squared(direction) > 1e-14 else { throw SurfaceConstructionError.nonTransverse }
    let tangent = normalize(direction)
    for _ in 0..<32 {
      let p = try center(x)
      let q = try b.center(y)
      let mean = (p + q) * 0.5
      let drift = station.map { dot(mean - $0, tangent) } ?? 0
      let residual = Four(p - q, drift)
      if length_squared(residual) <= tolerance * tolerance {
        return SurfaceContact(
          position: SIMD3<Float>(mean), first: SIMD2<Float>(x), second: SIMD2<Float>(y))
      }
      func column(_ patch: Self, _ uv: PatchUV, _ i: Int, _ sign: Double) throws -> Four {
        let d = try patch.derivative(uv, axis: i, h: 0.001, evaluator: patch.center)
        return Four(d * sign, station == nil ? 0 : dot(d, tangent) * 0.5)
      }
      var jac = try simd_double4x4(
        columns: (
          column(self, x, 0, 1), column(self, x, 1, 1), column(b, y, 0, -1), column(b, y, 1, -1)
        ))
      // Freeze active UV bounds when the update would leave the patch.
      let value = Four(x.x, x.y, y.x, y.y)
      var next = value
      for _ in 0...4 {
        let metric = jac * jac.transpose
        let scale = max(metric[0, 0], metric[1, 1], metric[2, 2], metric[3, 3])
        guard scale > 0 else { throw SurfaceConstructionError.convergence }
        let regularized = metric + matrix_identity_double4x4 * (1e-10 * scale)
        let step = jac.transpose * (regularized.inverse * residual)
        guard length_squared(step).isFinite else { throw SurfaceConstructionError.convergence }
        next = value - step
        var clamped = false
        for k in 0..<4 where (value[k] == 0 && next[k] < 0) || (value[k] == 1 && next[k] > 1) {
          jac[k] = .zero
          clamped = true
        }
        if !clamped { break }
      }
      next = simd_clamp(next, .zero, Four(repeating: 1))
      x = PatchUV(next.x, next.y)
      y = PatchUV(next.z, next.w)
    }
    throw SurfaceConstructionError.convergence
  }
}

// Stitch coincident triangle cuts with a metric spatial hash. The welded
// graph must consist of simple chains and cycles at the chosen tolerance.
private struct ContactGraph {
  typealias Key = SIMD3<Int>
  var bins = [Key: [Int]]()
  var contacts = [SurfaceContact]()
  var neighbors = [[Int]]()
  let tolerance: Double

  mutating func index(_ hit: SurfaceContact) throws -> Int {
    let p = PatchPoint(hit.position)
    let f = p / tolerance
    guard simd_abs(f).max() < Double(Int.max / 2), contacts.count < 500_000
    else { throw GeometryInputError.points }
    let key = Key(Int(floor(f.x)), Int(floor(f.y)), Int(floor(f.z)))
    for x in -1...1 {
      for y in -1...1 {
        for z in -1...1 {
          let other = key &+ Key(x, y, z)
          guard let list = bins[other] else { continue }
          for i in list where simd_distance(p, PatchPoint(contacts[i].position)) <= tolerance {
            return i
          }
        }
      }
    }
    let i = contacts.count
    bins[key, default: []].append(i)
    contacts.append(hit)
    neighbors.append([])
    return i
  }

  mutating func add(_ a: Int, _ b: Int) {
    guard a != b, !neighbors[a].contains(b) else { return }
    neighbors[a].append(b)
    neighbors[b].append(a)
  }

  func traces() throws -> [[SurfaceContact]] {
    guard neighbors.allSatisfy({ $0.count <= 2 }) else {
      throw SurfaceConstructionError.nonTransverse
    }
    var result = [[SurfaceContact]]()
    var seen = Set<Int>()
    for degree in [1, 2] {
      for start in contacts.indices where neighbors[start].count == degree && !seen.contains(start)
      {
        var chain = [contacts[start]]
        var current = start
        var previous = -1
        seen.insert(start)
        while let next = neighbors[current].first(where: { $0 != previous }) {
          chain.append(contacts[next])
          if next == start { break }
          previous = current
          current = next
          seen.insert(next)
        }
        result.append(chain)
      }
    }
    return result
  }
}

extension SurfacePanel {
  /// Find transverse curves on two regular patches in [0,1]². Resolution
  /// determines which crossings can be found. Tolerance controls both
  /// endpoint welding and refinement of UVs on the actual surfaces.
  public func intersectionCurves(with other: Self, resolution: Int = 24, tolerance: Float = 1e-5)
    throws -> [[SurfaceContact]]
  {
    guard (1...256).contains(resolution), tolerance.isFinite, tolerance > 0
    else { throw GeometryInputError.points }
    let a = try TraceGrid(self, resolution)
    let b = try TraceGrid(other, resolution)
    let left = ContactPatch(panel: self, offset: 0)
    let right = ContactPatch(panel: other, offset: 0)
    let epsilon = Double(tolerance)
    var graph = ContactGraph(tolerance: epsilon)
    var tested = 0
    for tri in a.tree.triangles {
      let f = try TraceGrid.Face(tri.ids, a)
      func visit(_ index: Int) throws {
        let node = b.tree.nodes[index]
        if any(tri.lo .> node.hi) || any(tri.hi .< node.lo) { return }
        if node.left >= 0 {
          try visit(node.left)
          try visit(node.right)
          return
        }
        for i in node.range {
          let t = b.tree.triangles[i]
          if any(tri.lo .> t.hi) || any(tri.hi .< t.lo) { continue }
          tested += 1
          guard tested <= 4_000_000 else { throw GeometryInputError.points }
          let g = try TraceGrid.Face(t.ids, b)
          guard let segment = try f.segment(g, tolerance: epsilon) else { continue }
          let ids = try segment.map { x, y in
            try graph.index(left.solve(right, x: x, y: y, tolerance: epsilon * 0.25))
          }
          graph.add(ids[0], ids[1])
        }
      }
      try visit(0)
    }
    return try graph.traces()
  }
}

// For a closed trace, solve two traversals as one spline and blend between
// the two copies. The two ends evaluate the same interior knot, with zero
// first and second weight derivatives. An open trace needs only one pass.
private struct FilletGuide {
  typealias V = SIMD3<Float>
  let spline: SurfaceSpline
  let closed: Bool
  init(_ points: [V], knots: [Float], closed: Bool) throws {
    self.closed = closed
    if closed {
      let prefix = knots.dropLast().map { $0 - 1 }
      spline = try SurfaceSpline(Array(points.dropLast()) + points, knots: prefix + knots)
    } else {
      spline = try SurfaceSpline(points, knots: knots)
    }
  }

  func point(_ t: Float) -> V {
    if !closed { return spline.point(t) }
    let f = t * t * t * (10 + t * (6 * t - 15))
    return spline.point(t) * (1 - f) + spline.point(t - 1) * f
  }

  func tangent(_ t: Float) -> V {
    if !closed { return spline.tangent(t) }
    let f = t * t * t * (10 + t * (6 * t - 15))
    let df = 30 * t * t * (1 - t) * (1 - t)
    let velocity = spline.tangent(t) * (1 - f) + spline.tangent(t - 1) * f
    return velocity + (spline.point(t - 1) - spline.point(t)) * df
  }
}

/// Stations lie on both offset surfaces. At each one, the arc on the
/// rolling sphere runs from the first contact to the second. Use the
/// returned parameter paths to trim the two supporting panels separately.
public struct RollingFillet {
  public let panel: SurfacePanel
  public let centers: [SIMD3<Float>]
  public let radii: [Float]
  public let stations: [Float]
  public let firstUV, secondUV: [SIMD2<Float>]
}

extension SurfacePanel {
  /// Construct a rolling-ball blend from a transverse intersection trace.
  /// Positive offsets place the center on the du × dv side of a panel.
  /// Radius is sampled by normalized distance along the original trace.
  /// The returned panel advances along the path in U and along the arc in V.
  public func rollingFillet(
    to other: Self, path: [SurfaceContact], reverseFirst: Bool = false,
    reverseSecond: Bool = false, tolerance: Float = 1e-5, radius: (Float) -> Float
  ) throws -> RollingFillet {
    guard (2...65536).contains(path.count), tolerance.isFinite, tolerance > 0
    else { throw GeometryInputError.curve }
    var stations = [Float](repeating: 0, count: path.count)
    for (i, hit) in path.enumerated() {
      for uv in [hit.first, hit.second] {
        guard (0...1).contains(uv.x), (0...1).contains(uv.y)
        else { throw GeometryInputError.curve }
      }
      let p = hit.position
      guard simd_distance(self.point(hit.first.x, hit.first.y), p) <= tolerance * 2,
        simd_distance(other.point(hit.second.x, hit.second.y), p) <= tolerance * 2
      else { throw GeometryInputError.curve }
      if i > 0 { stations[i] = stations[i - 1] + simd_distance(p, path[i - 1].position) }
    }
    let total = stations[path.count - 1]
    guard total.isFinite, total > 0 else { throw GeometryInputError.curve }
    stations = stations.map { $0 / total }
    guard zip(stations, stations.dropFirst()).allSatisfy({ $0 < $1 })
    else { throw GeometryInputError.curve }

    var radii = [Float]()
    var centers = [Point]()
    var firstUV = [UV]()
    var secondUV = [UV]()
    var from = [Point]()
    var to = [Point]()
    for (i, seed) in path.enumerated() {
      let r = radius(stations[i])
      guard r.isFinite, r > 0 else { throw GeometryInputError.curve }
      let a = ContactPatch(panel: self, offset: reverseFirst ? -Double(r) : Double(r))
      let b = ContactPatch(panel: other, offset: reverseSecond ? -Double(r) : Double(r))
      let contact = try a.solve(
        b, x: PatchUV(seed.first), y: PatchUV(seed.second),
        at: PatchPoint(seed.position), tolerance: Double(tolerance))
      radii.append(r)
      centers.append(contact.position)
      firstUV.append(contact.first)
      secondUV.append(contact.second)
      from.append(try Point(a.normal(PatchUV(contact.first))) * (reverseFirst ? 1 : -1))
      to.append(try Point(b.normal(PatchUV(contact.second))) * (reverseSecond ? 1 : -1))
    }
    let end = centers.count - 1
    let closed = path[0].position == path[end].position
    if closed {
      guard radii[0] == radii[end], simd_distance(centers[0], centers[end]) <= tolerance else {
        throw SurfaceConstructionError.contour
      }
    }
    let center = try FilletGuide(centers, knots: stations, closed: closed)
    let first = try FilletGuide(from, knots: stations, closed: closed)
    let second = try FilletGuide(to, knots: stations, closed: closed)
    let scale = try FilletGuide(radii.map { Point($0, 0, 0) }, knots: stations, closed: closed)

    // When the radius changes the envelope cuts the sphere on a
    // small circle. Project the spine tangent onto the perpendicular
    // bisector plane so the circle passes through both contact directions.
    let patch = SurfacePanel { u, v in
      let a = normalize(first.point(u))
      let b = normalize(second.point(u))
      let d = normalize(b - a)
      let velocity = center.tangent(u)
      let axis = normalize(velocity - dot(velocity, d) * d)
      let offset = dot(axis, a) * axis
      let x = a - offset
      let y = b - offset
      let angle = atan2(dot(axis, cross(x, y)), dot(x, y))
      let r = scale.point(u).x
      guard r > 0, angle.isFinite, abs(angle) > 1e-6, abs(angle) < Float.pi - 1e-5
      else { return Point(repeating: .nan) }
      let theta = v * angle
      let ray = offset + cos(theta) * x + sin(theta) * cross(axis, x)
      return center.point(u) + r * ray
    }
    for i in stations.indices {
      let lo = stations[i]
      let hi = stations[min(i + 1, stations.count - 1)]
      for u in [lo, (lo + hi) * 0.5] {
        guard length_squared(patch.point(u, 0.5)).isFinite
        else { throw SurfaceConstructionError.nonTransverse }
      }
    }
    return RollingFillet(
      panel: patch, centers: centers, radii: radii, stations: stations,
      firstUV: firstUV, secondUV: secondUV)
  }
}
