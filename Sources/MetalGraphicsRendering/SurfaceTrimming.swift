import Foundation
import simd

/// Fail closed if a trim is ambiguous or the discretized shell intersects
/// itself or becomes too thin. Distances use the model's own length units.
public enum SurfaceConstructionError: LocalizedError {
  case contour
  case folded(face: Int)
  case contact(first: Int, second: Int)
  case thinWall(first: Int, second: Int, distance: Double)
  case nonTransverse
  case convergence
  /// The outline or the panel turns tighter than the rounded edge or the wall allows.
  case tight(at: SIMD3<Float>)
  public var errorDescription: String? {
    switch self {
    case .contour: return "Use simple, disjoint loops with holes strictly inside the outer contour."
    case .folded(let face): return "The surface folds or collapses near face \(face)."
    case .contact(let a, let b): return "Shell faces \(a) and \(b) intersect."
    case .thinWall(let a, let b, let d): return "Shell faces \(a) and \(b) are only \(d) apart."
    case .nonTransverse: return "The surfaces do not have a unique transverse contact direction."
    case .convergence: return "The contact solver could not meet the requested tolerance."
    case .tight(let p):
      return
        "The outline or the panel turns too tightly for this edge or wall near (\(p.x), \(p.y), \(p.z)). Round it more, or use a smaller radius or thickness."
    }
  }
}

// A vertical trapezoid decomposition supports concavities, holes and
// vertical runs. At a cut, include every vertex from the incident slabs.
// That gives identical segment boundaries on both sides of a T-junction.
private struct ContourGrid {
  typealias UV = SIMD2<Float>
  typealias D = SIMD2<Double>
  struct Segment {
    let a, b: UV
    var left: Float { min(a.x, b.x) }
    var right: Float { max(a.x, b.x) }

    func height(_ x: Double) -> Double {
      if x == Double(a.x) { return Double(a.y) }
      if x == Double(b.x) { return Double(b.y) }
      let d = D(b) - D(a)
      return Double(a.y) + (x - Double(a.x)) / d.x * d.y
    }

    func sign(_ p: UV) -> Double {
      let d = D(b) - D(a)
      let e = D(p) - D(a)
      return d.x * e.y - d.y * e.x
    }

    func meets(_ edge: Self) -> Bool {
      if left > edge.right || edge.left > right || min(a.y, b.y) > max(edge.a.y, edge.b.y)
        || min(edge.a.y, edge.b.y) > max(a.y, b.y)
      {
        return false
      }
      return sign(edge.a) * sign(edge.b) <= 0 && edge.sign(a) * edge.sign(b) <= 0
    }
  }

  private(set) var vertices = [UV]()
  private(set) var triangles = [[Int]]()
  private var indices = [UV: Int]()

  private mutating func index(_ p: UV) -> Int {
    if let existing = indices[p] { return existing }
    let id = vertices.count
    vertices.append(p)
    indices[p] = id
    return id
  }

  private static func edges(_ raw: [UV]) throws -> [Segment] {
    var ring = raw
    if ring.count > 1, ring.first == ring.last { ring.removeLast() }
    guard ring.count >= 3, ring.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
      Set(ring).count == ring.count
    else { throw SurfaceConstructionError.contour }
    var result = [Segment]()
    for i in ring.indices {
      let edge = Segment(a: ring[i], b: ring[(i + 1) % ring.count])
      let c = ring[(i + 2) % ring.count]
      if edge.sign(c) == 0, dot(D(edge.b) - D(edge.a), D(c) - D(edge.b)) <= 0 {
        throw SurfaceConstructionError.contour
      }
      result.append(edge)
    }
    for i in result.indices {
      for j in 0..<i where i - j > 1 && !(j == 0 && i == ring.count - 1) {
        guard !result[i].meets(result[j]) else { throw SurfaceConstructionError.contour }
      }
    }
    return result
  }

  private static func contains(_ ring: [Segment], _ p: UV) -> Bool {
    var parity = false
    for e in ring where e.left <= p.x && p.x < e.right {
      if e.height(Double(p.x)) > Double(p.y) { parity.toggle() }
    }
    return parity
  }

  // The cuts split every contour edge they cross. Those extra points can be almost on top of one
  // another, which leaves slivers whose normals point anywhere once a curved panel lifts them. Take
  // them out again, so only the points of the contours remain. The triangles around such a point
  // cover a polygon that is seen whole from it, so clipping ears always fills it.
  private mutating func removeSplits(keeping contour: Set<UV>) throws {
    var around = [Set<Int>](repeating: [], count: vertices.count)
    for (i, t) in triangles.enumerated() { for v in t { around[v].insert(i) } }
    var dead = Set<Int>()
    for s in vertices.indices where !contour.contains(vertices[s]) {
      var next = [Int: Int]()
      for i in around[s] {
        guard let k = triangles[i].firstIndex(of: s) else { continue }
        next[triangles[i][(k + 1) % 3]] = triangles[i][(k + 2) % 3]
      }
      // It lies on one edge, with a single fan of triangles from one side of it to the other.
      let ends = Set(next.values)
      let starts = next.keys.filter { !ends.contains($0) }
      guard starts.count == 1, next.count == around[s].count else { continue }
      var ring = [starts[0]]
      while let v = next[ring[ring.count - 1]], ring.count <= next.count { ring.append(v) }
      guard ring.count == next.count + 1 else { continue }
      func area(_ a: Int, _ b: Int, _ c: Int) -> Double {
        let p = D(vertices[a])
        let u = D(vertices[b]) - p
        let w = D(vertices[c]) - p
        return u.x * w.y - u.y * w.x
      }
      var fill = [[Int]]()
      var left = ring
      while left.count > 2 {
        var best: (at: Int, shape: Double)?
        for k in left.indices {
          let a = left[(k + left.count - 1) % left.count]
          let b = left[k]
          let c = left[(k + 1) % left.count]
          let size = area(a, b, c)
          guard size > 0,
            !left.contains(where: {
              $0 != a && $0 != b && $0 != c && area(a, b, $0) >= 0 && area(b, c, $0) >= 0
                && area(c, a, $0) >= 0
            })
          else { continue }
          let sides = [(a, b), (b, c), (c, a)].map {
            length_squared(D(vertices[$0.0]) - D(vertices[$0.1]))
          }
          let shape = size / sides.max()!
          if shape > best?.shape ?? 0 { best = (k, shape) }
        }
        guard let ear = best?.at else { break }
        let n = left.count
        fill.append([left[(ear + n - 1) % n], left[ear], left[(ear + 1) % n]])
        left.remove(at: ear)
      }
      guard left.count == 2 else { continue }
      for i in around[s] {
        for v in triangles[i] where v != s { around[v].remove(i) }
        dead.insert(i)
      }
      around[s] = []
      for t in fill {
        for v in t { around[v].insert(triangles.count) }
        triangles.append(t)
      }
    }
    let kept = triangles.indices.filter { !dead.contains($0) }.map { triangles[$0] }
    let old = vertices
    vertices = []
    indices = [:]
    triangles = kept.map { $0.map { index(old[$0]) } }
  }

  // Trapezoids near vertical tangents can contain long needles. Flip
  // internal diagonals toward a constrained Delaunay triangulation before
  // lifting the chart into 3D. Contour segments are never flipped.
  private mutating func improveDiagonals() throws {
    typealias Key = SIMD2<Int>
    var faces = [Key: Int]()
    var work = [Key]()
    func append(_ id: Int, _ f: [Int]) throws {
      for i in 0..<3 {
        let edge = Key(f[i], f[(i + 1) % 3])
        guard faces.updateValue(id, forKey: edge) == nil else {
          throw SurfaceConstructionError.contour
        }
        if faces[Key(edge.y, edge.x)] != nil { work.append(edge) }
      }
    }
    for (i, t) in triangles.enumerated() { try append(i, t) }
    func determinant(_ a: D, _ b: D) -> Double { a.x * b.y - a.y * b.x }
    var budget = 64 * triangles.count
    while let edge = work.popLast(), budget > 0 {
      budget -= 1
      let a = edge.x
      let b = edge.y
      guard let i = faces[edge], let j = faces[Key(b, a)] else { continue }
      let l = triangles[i]
      let r = triangles[j]
      guard let c = l.first(where: { $0 != a && $0 != b }),
        let d = r.first(where: { $0 != a && $0 != b })
      else { throw SurfaceConstructionError.contour }
      let p = D(vertices[a])
      let q = D(vertices[b])
      let x = D(vertices[c])
      let y = D(vertices[d])
      // c -> a -> d and c -> d -> b must both be counterclockwise.
      guard determinant(p - x, y - x) > 0, determinant(y - x, q - x) > 0 else { continue }
      let alpha = dot(p - x, q - x) / abs(determinant(p - x, q - x))
      let beta = dot(p - y, q - y) / abs(determinant(p - y, q - y))
      guard alpha + beta < -1e-10 else { continue }
      for f in [l, r] {
        for k in 0..<3 { faces.removeValue(forKey: Key(f[k], f[(k + 1) % 3])) }
      }
      triangles[i] = [c, a, d]
      triangles[j] = [c, d, b]
      try append(i, triangles[i])
      try append(j, triangles[j])
    }
  }

  init(outer: [UV], holes: [[UV]], refinement: Int) throws {
    guard (0...8).contains(refinement), holes.count <= 512,
      holes.reduce(outer.count, { $0 + $1.count }) <= 4096
    else { throw GeometryInputError.points }
    let loops = [outer] + holes
    // Symmetric samples of a circle often land a few ulps apart in U.
    // Merge only the cut coordinates. Restore the original boundary
    // vertices before splitting any triangles.
    let xs = loops.flatMap { $0.map(\.x) }.sorted()
    guard let lo = xs.first, let hi = xs.last, xs.allSatisfy(\.isFinite) else {
      throw SurfaceConstructionError.contour
    }
    let epsilon = (Double(hi) - Double(lo)) * Double(Float.ulpOfOne) * 8
    var at = lo
    var snapped = [Float: Float]()
    for x in xs {
      if Double(x) - Double(at) > epsilon { at = x }
      snapped[x] = at
    }
    var original = [UV: UV]()
    let contours = try loops.map { ring in
      let rounded = ring.map { p -> UV in
        let q = UV(snapped[p.x] ?? p.x, p.y)
        original[q] = p
        return q
      }
      return try Self.edges(rounded)
    }
    for i in contours.indices.dropFirst() {
      let hole = contours[i]
      guard Self.contains(contours[0], hole[0].a) else { throw SurfaceConstructionError.contour }
      for j in 0..<i {
        let other = contours[j]
        if j > 0 && (Self.contains(other, hole[0].a) || Self.contains(hole, other[0].a)) {
          throw SurfaceConstructionError.contour
        }
        for e in hole where other.contains(where: e.meets) {
          throw SurfaceConstructionError.contour
        }
      }
    }
    let edges = contours.flatMap { $0 }
    var levels = [Float: [Float]]()
    for edge in edges { levels[edge.a.x, default: []].append(edge.a.y) }
    let cuts = levels.keys.sorted()
    for x in cuts { levels[x]?.sort() }

    // Form vertical chains in a slab and merge by normalized height.
    for (x, y) in zip(cuts, cuts.dropFirst()) {
      let mid = (Double(x) + Double(y)) * 0.5
      let active = edges.filter { $0.left <= x && $0.right >= y }
        .sorted { $0.height(mid) < $1.height(mid) }
      guard active.count.isMultiple(of: 2) else { throw SurfaceConstructionError.contour }
      for j in stride(from: 0, to: active.count, by: 2) {
        func side(_ at: Float) throws -> [Float] {
          let a = Float(active[j].height(Double(at)))
          let b = Float(active[j + 1].height(Double(at)))
          guard a.isFinite, b.isFinite, a <= b else { throw SurfaceConstructionError.contour }
          if a == b { return [a] }
          return [a] + (levels[at] ?? []).filter { $0 > a && $0 < b } + [b]
        }
        let left = try side(x)
        let right = try side(y)
        guard left.count + right.count >= 3 else { throw SurfaceConstructionError.contour }
        var l = 0
        var r = 0
        while l + 1 < left.count || r + 1 < right.count {
          let a = index([x, left[l]])
          let b = index([y, right[r]])
          func progression(_ values: [Float], _ k: Int) -> Double {
            guard k + 1 < values.count else { return .infinity }
            let start = Double(values[0])
            return (Double(values[k + 1]) - start) / (Double(values[values.count - 1]) - start)
          }
          let c: Int
          if progression(left, l) < progression(right, r) {
            l += 1
            c = index([x, left[l]])
          } else {
            r += 1
            c = index([y, right[r]])
          }
          triangles.append([a, b, c])
          guard triangles.count <= 500_000 else { throw GeometryInputError.points }
        }
      }
    }
    guard !triangles.isEmpty else { throw SurfaceConstructionError.contour }
    try removeSplits(keeping: Set(edges.map(\.a)))
    vertices = vertices.map { original[$0] ?? $0 }
    indices = [:]
    for (j, p) in vertices.enumerated() {
      guard indices.updateValue(j, forKey: p) == nil else { throw SurfaceConstructionError.contour }
    }
    try improveDiagonals()
    // Uniform midpoint splits preserve the exact polygonal boundary.
    for _ in 0..<refinement {
      guard triangles.count <= 125_000 else { throw GeometryInputError.points }
      let coarse = triangles
      triangles = []
      triangles.reserveCapacity(coarse.count * 4)
      for f in coarse {
        let a = f[0]
        let b = f[1]
        let c = f[2]
        let ab = index(vertices[a] * 0.5 + vertices[b] * 0.5)
        let bc = index(vertices[b] * 0.5 + vertices[c] * 0.5)
        let ca = index(vertices[c] * 0.5 + vertices[a] * 0.5)
        triangles += [[a, ab, ca], [ab, b, bc], [ca, bc, c], [ab, bc, ca]]
      }
    }
  }
}

/// Whether a triangle, given with its cross product, is no wider than rounding. Compared with its own
/// size, so that a part may be modelled in metres as well as in millimetres.
private func isCollapsed(
  _ n: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>
) -> Bool {
  let longest = max(length_squared(a - b), length_squared(b - c), length_squared(c - a))
  return !(length(n) > longest * 1e-6) || !length_squared(n).isFinite
}

extension SurfacePanel {
  /// Tessellate a simple polygon and zero or more disjoint holes in the
  /// source UV domain. Winding is inferred, including for a reversed outer
  /// loop. Points are added only by `refinement`, so give a contour enough of them to follow the
  /// panel where it curves. A positive thickness closes the rims and validates the result. That check compares every
  /// nearby pair of faces: `checksWalls: false` skips it for a plate whose shape is known to be good.
  public func trimmedMesh(
    outer: [UV], holes: [[UV]] = [], refinement: Int = 0, thickness: Float = 0,
    minimumThickness: Float? = nil, checksWalls: Bool = true
  ) throws -> Geometry {
    guard thickness >= 0, thickness.isFinite,
      thickness > 0 && checksWalls || minimumThickness == nil
    else { throw GeometryInputError.points }
    let grid = try ContourGrid(outer: outer, holes: holes, refinement: refinement)
    var pts = grid.vertices.map { point($0.x, $0.y) }
    var faces = grid.triangles
    let edges = try PolygonSurface(points: pts, primitives: faces).halfEdges()
    var normals = [Point](repeating: .zero, count: pts.count)
    for (i, f) in faces.enumerated() {
      let n = cross(pts[f[1]] - pts[f[0]], pts[f[2]] - pts[f[0]])
      guard !isCollapsed(n, pts[f[0]], pts[f[1]], pts[f[2]])
      else { throw SurfaceConstructionError.folded(face: i) }
      for j in f { normals[j] += n }
    }
    if thickness > 0 {
      let count = pts.count
      let n = faces.count
      for (j, normal) in normals.enumerated() {
        guard length_squared(normal) > 0 else { throw GeometryInputError.topology }
        pts.append(pts[j] - normalize(normal) * thickness)
      }
      for f in grid.triangles { faces.append([count + f[0], count + f[2], count + f[1]]) }
      for e in edges where e.twin == nil {
        let a = e.origin
        let b = edges[e.next].origin
        faces += [[b, a, count + a], [b, count + a, count + b]]
      }
      if checksWalls {
        let shell = PolygonSurface(points: pts, primitives: faces)
        try shell.checkWall(outerCount: count, minimum: minimumThickness ?? 0.8 * thickness) {
          $0 < n ? 1 : ($0 < 2 * n ? -1 : 0)
        }
      }
    }
    return Geometry(surface: PolygonSurface(points: pts, primitives: faces))
  }

  /// An outline for `trimmedShell`: points along the panel at most `spacing` apart in model units,
  /// closer in turns, with the corners of `points` rounded. A corner starts to turn `rounding`
  /// before it and ends as far behind it, so an outline narrower than twice that loses its shape.
  public func outline(_ points: [UV], spacing: Float, rounding: Float = 0) throws -> [UV] {
    try traced(points, spacing: spacing, step: spacing, radius: { _ in 0 }, reach: { _, _ in rounding })
      .map(\.uv)
  }

  /// The outline with the edge radius at each of its points. The radius changes by at most half of
  /// the way along the outline, so a fine seam and a thick rim meet without a fold. `reach` says how
  /// far before a corner it starts to turn; `sharpness` is 1 up to a right angle and then grows with
  /// the turn, so that the rounded corner keeps the same radius.
  fileprivate func traced(
    _ points: [UV], spacing: Float, step: Float, radius: (UV) -> Float, slit: Bool = false,
    reach: (_ radius: Float, _ sharpness: Float) -> Float
  ) throws -> [(uv: UV, radius: Float)] {
    guard points.count >= 3, points.count <= 4096, spacing > 0, spacing.isFinite,
      points.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
    else { throw SurfaceConstructionError.contour }
    // Straight runs of the outline may cross a curved panel: measure them in short steps.
    let ring = points.indices.flatMap { i -> [UV] in
      let a = points[i]
      let b = points[(i + 1) % points.count]
      let way = distance(point(a.x, a.y), point(b.x, b.y)) / step
      // A place without a number is refused below, by the length of the whole outline.
      let steps = way.isFinite ? Int(min(way, 255)) + 1 : 1
      return (0..<steps).map { a + (b - a) * (Float($0) / Float(steps)) }
    }
    let places = ring.map { point($0.x, $0.y) }
    var along: [Float] = [0]
    along.reserveCapacity(ring.count + 1)
    for i in ring.indices {
      along.append(along[i] + distance(places[i], places[(i + 1) % ring.count]))
    }
    let total = along[ring.count]
    guard total.isFinite, total > 0, total / spacing <= 4096 else {
      throw SurfaceConstructionError.contour
    }
    // The running integral of the outline gives the mean over any stretch of it at once.
    var sums = [SIMD2<Double>.zero]
    sums.reserveCapacity(ring.count + 1)
    for i in ring.indices {
      let mean = SIMD2<Double>(ring[i] + ring[(i + 1) % ring.count]) * 0.5
      sums.append(sums[i] + mean * Double(along[i + 1] - along[i]))
    }
    func limited(_ values: [Float], _ slope: Float) -> [Float] {
      var v = values
      let n = v.count
      for i in 0..<(2 * n) {
        let j = i % n
        let k = (i + 1) % n
        v[k] = min(v[k], v[j] + (along[j + 1] - along[j]) * slope)
      }
      for i in (0..<(2 * n)).reversed() {
        let j = i % n
        v[j] = min(v[j], v[(j + 1) % n] + (along[j + 1] - along[j]) * slope)
      }
      return v
    }
    let raw = ring.map(radius)
    var radii = limited(raw, 0.5)
    var reaches = limited(raw.map { reach($0, 1) }, 0.3)
    let n = ring.count
    var thin = radii
    for i in ring.indices {
      let a = places[i] - places[(i + n - 1) % n]
      let b = places[(i + 1) % n] - places[i]
      let sizes = length(a) * length(b)
      guard sizes > 0 else { continue }
      // Half the turn: a mean over ±w leaves a radius of w cos² / sin of it.
      let cosine = max(0.05, (1 + dot(a, b) / sizes) / 2)
      let sharpness = (1 - cosine).squareRoot() / cosine * Float(0.5).squareRoot()
      guard sharpness > 1.01 else { continue }
      let wanted = min(total * 0.1, reach(radii[i], sharpness))
      for way in [1, n - 1] {
        var k = i
        var gone: Float = 0
        while gone < wanted {
          reaches[k] = max(reaches[k], wanted - gone * 0.3)
          // A thicker edge waits until the corner is behind it.
          thin[k] = min(thin[k], radii[i] * 1.1)
          let next = (k + way) % n
          let edge = way == 1 ? k : next
          gone += along[edge + 1] - along[edge]
          k = next
        }
        while reaches[k] < wanted - gone * 0.3 {
          reaches[k] = wanted - gone * 0.3
          let next = (k + way) % n
          let edge = way == 1 ? k : next
          gone += along[edge + 1] - along[edge]
          k = next
        }
      }
    }
    radii = limited(thin, 0.5)
    func place(_ distance: Float) -> (uv: UV, sum: SIMD2<Double>, radius: Float, reach: Float) {
      let turns = floor(distance / total)
      let d = distance - turns * total
      var lo = 0
      var hi = ring.count - 1
      while lo < hi {
        let mid = (lo + hi + 1) / 2
        if along[mid] <= d { lo = mid } else { hi = mid - 1 }
      }
      let a = ring[lo]
      let b = ring[(lo + 1) % ring.count]
      let t = (d - along[lo]) / max(along[lo + 1] - along[lo], 1e-12)
      let p = a + (b - a) * t
      let part = SIMD2<Double>(a + p) * 0.5 * Double(d - along[lo])
      let next = (lo + 1) % ring.count
      return (
        p, sums[lo] + part + sums[ring.count] * Double(turns),
        radii[lo] + (radii[next] - radii[lo]) * t, reaches[lo] + (reaches[next] - reaches[lo]) * t
      )
    }
    func rounded(_ d: Float) -> (uv: UV, point: Point, radius: Float, reach: Float) {
      let p = place(d)
      let w = p.reach
      guard w > 0 else { return (p.uv, point(p.uv.x, p.uv.y), p.radius, 0) }
      let mean = (place(d + w).sum - place(d - w).sum) / Double(2 * w)
      let uv = UV(Float(mean.x), Float(mean.y))
      return (uv, point(uv.x, uv.y), p.radius, w)
    }
    // Where nothing is rounded, a corner keeps its own point.
    var stops = [Float(0)]
    for i in ring.indices.dropFirst() where reaches[i] <= 0 {
      let n = ring.count
      let bend = dot(
        normalize(places[i] - places[i - 1]), normalize(places[(i + 1) % n] - places[i]))
      if bend < 0.97 { stops.append(along[i]) }
    }
    stops.append(total)
    var result = [(uv: UV, radius: Float)]()
    func add(_ from: Float, _ a: Point, _ to: Float, _ b: Point, _ depth: Int) {
      let middle = (from + to) / 2
      let m = rounded(middle)
      let left = m.point - a
      let right = b - m.point
      let sizes = length(left) * length(right)
      // The two sides of a slit must follow its bends more closely than it is wide.
      let turned = sizes > 0 && dot(left, right) < sizes * (slit ? 0.996 : 0.985)
      if depth < 5, turned, slit || m.reach > 0 && to - from > m.reach * 0.2 {
        add(from, a, middle, m.point, depth + 1)
        result.append((m.uv, m.radius))
        add(middle, m.point, to, b, depth + 1)
      }
    }
    for (from, to) in zip(stops, stops.dropFirst()) where to - from > total * 1e-6 {
      let count = max(stops.count > 2 ? 1 : 8, Int((max(to - from, 0) / spacing).rounded(.up)))
      var last = rounded(from)
      for k in 1...count {
        let end = from + (to - from) * Float(k) / Float(count)
        let next = rounded(end)
        result.append((last.uv, last.radius))
        add(end - (to - from) / Float(count), last.point, end, next.point, 0)
        last = next
      }
    }
    guard result.count <= 4096 else { throw SurfaceConstructionError.contour }
    return result
  }

  /// A closed shell cut from the panel along a free outline, with openings, an even wall and
  /// rounded edges. `spacing` is the size of its triangles in model units; `gap` pulls the outer
  /// outline in by half its width, so that two panels which share an outline leave a seam. The
  /// outside is the du × dv side, or the other one when `flipped`.
  ///
  /// `edge` gives another radius by the place on the outline, in the panel's parameters: a seam
  /// between two panels stays fine where it runs into a thick rounded rim. `seam` gives a narrower
  /// gap than `gap` the same way: hairline seams on a plate which stands clear of its other
  /// neighbours. Both plates at a seam must give it the same width there.
  ///
  /// An opening narrower than its two rounded edges is a slit, a fine line cut into the plate. It
  /// keeps its width and its ends: they are not rounded here, so give them round.
  ///
  /// Outlines go through `outline(_:spacing:rounding:)` here. By default corners are rounded just
  /// enough for the edge. An outline that still turns tighter than its edge, or a panel that bends
  /// tighter than the wall, is refused with the place. Faces far apart along the shell are not
  /// tested for contact. The panel is also sampled about one `spacing` outside the outline.
  public func trimmedShell(
    outer: [UV], holes: [[UV]] = [], thickness: Float, radius: Float = 0, gap: Float = 0,
    spacing: Float, rounding: Float? = nil, segments: Int = 4, flipped: Bool = false,
    edge: ((UV) -> Float)? = nil, seam: ((UV) -> Float)? = nil
  ) throws -> Geometry {
    if flipped {
      func turned(_ loop: [UV]) -> [UV] { loop.map { UV($0.y, $0.x) } }
      return try SurfacePanel { self.point($1, $0) }.trimmedShell(
        outer: turned(outer), holes: holes.map(turned), thickness: thickness, radius: radius,
        gap: gap, spacing: spacing, rounding: rounding, segments: segments,
        edge: edge.map { f in { f(UV($0.y, $0.x)) } },
        seam: seam.map { f in { f(UV($0.y, $0.x)) } })
    }
    guard thickness > 0, thickness.isFinite, radius >= 0, radius * 2 <= thickness, gap >= 0,
      gap.isFinite, spacing > 0, spacing.isFinite, (1...32).contains(segments), holes.count <= 512,
      rounding.map({ $0 >= 0 && $0.isFinite }) ?? true
    else { throw GeometryInputError.points }
    func rolled(_ p: UV) -> Float {
      guard let r = edge?(p), r.isFinite else { return radius }
      // An edge that is sharp in places keeps a hair of roundness there, for the rows of its rim.
      return max(thickness * 0.05, min(thickness / 2, r))
    }
    func pulled(_ p: UV) -> Float {
      guard let w = seam?(p), w.isFinite else { return gap * 0.5 }
      return max(0, min(gap, w)) * 0.5
    }
    func isSlit(_ loop: [UV]) -> Bool {
      let p = loop.map { point($0.x, $0.y) }
      var area = Point.zero
      var around: Float = 0
      for i in p.indices {
        let next = p[(i + 1) % p.count]
        area += cross(p[i] - p[0], next - p[0]) / 2
        around += distance(p[i], next)
      }
      return 2 * length(area) < around * 2 * rolled(loop[0])
    }
    let edges = try ([outer] + holes).enumerated().map { i, raw -> ShellEdge in
      let slit = i > 0 && isSlit(raw)
      var loop = try traced(
        raw, spacing: spacing, step: edge == nil && seam == nil ? spacing : spacing / 4, radius: rolled,
        slit: slit
      ) { rounding == 0 || slit ? 0 : max(2 * ($0 + gap * 0.5) * $1, rounding ?? 0) }
      var area: Float = 0
      for i in loop.indices {
        let a = loop[i].uv - loop[0].uv
        let b = loop[(i + 1) % loop.count].uv - loop[0].uv
        area += a.x * b.y - a.y * b.x
      }
      if area < 0 { loop.reverse() }
      while true {
        let edge = try ShellEdge(
          self, loop.map(\.uv), outwards: i == 0 ? 1 : -1, radii: loop.map(\.radius),
          gaps: loop.map { i == 0 ? pulled($0.uv) : 0 }, reach: spacing)
        let spare = edge.spare(self, within: spacing * 0.1, segments: segments)
        if spare.isEmpty || loop.count - spare.count < 8 { return edge }
        for k in spare.reversed() { loop.remove(at: k) }
      }
    }
    let sheet = try ShellSheet(self, edges.map(\.uv), spacing: spacing)
    let count = sheet.uv.count
    var pts = [Point]()
    pts.reserveCapacity(2 * count + 2 * (segments + 1) * edges.reduce(0) { $0 + $1.uv.count })
    var below = [Point]()
    below.reserveCapacity(count)
    for uv in sheet.uv {
      let f = try ShellFrame(self, uv, spacing)
      pts.append(f.point)
      below.append(f.point - f.normal * thickness)
    }
    pts += below
    var faces = sheet.faces
    faces.reserveCapacity(2 * faces.count + 8 * segments * edges.count)
    for f in sheet.faces { faces.append([f[0] + count, f[2] + count, f[1] + count]) }
    for (k, edge) in edges.enumerated() {
      let rim = sheet.rims[k]
      var rows = [rim]
      // Two quarter circles, one from each skin, meet the straight part of the wall between them.
      if edge.radii.contains(where: { $0 > 0 }) {
        let straight = thickness - 2 * edge.radii.max()! > thickness * 1e-3
        for step in (1...(2 * segments)) where step != segments + 1 || straight {
          let upper = step <= segments
          let a = Float(upper ? step : 2 * segments + 1 - step) / Float(segments) * .pi / 2
          rows.append((0..<rim.count).map { pts.count + $0 })
          for i in rim.indices {
            let r = edge.radii[i]
            let drop = r * (1 - cos(a))
            pts.append(
              pts[rim[i]] + edge.away[i] * (r * sin(a)) - edge.normals[i]
                * (upper ? drop : thickness - drop))
          }
        }
      }
      rows.append(rim.map { $0 + count })
      for (a, b) in zip(rows, rows.dropFirst()) {
        for i in rim.indices {
          let j = (i + 1) % rim.count
          if k == 0 {
            faces.append([a[i], b[i], b[j]])
            faces.append([a[i], b[j], a[j]])
          } else {
            faces.append([a[i], b[j], b[i]])
            faces.append([a[i], a[j], b[j]])
          }
        }
      }
    }
    // The inner skin and the edge may only bend, never turn over.
    for f in sheet.faces {
      let out = cross(pts[f[1]] - pts[f[0]], pts[f[2]] - pts[f[0]])
      let a = pts[f[0] + count]
      let inside = cross(pts[f[1] + count] - a, pts[f[2] + count] - a)
      guard dot(out, inside) > 0 else { throw SurfaceConstructionError.tight(at: pts[f[0]]) }
    }
    // A corner rounded down to almost nothing leaves triangles too thin to draw.
    for f in faces {
      let n = cross(pts[f[1]] - pts[f[0]], pts[f[2]] - pts[f[0]])
      guard length_squared(n) > 1e-20 else { throw SurfaceConstructionError.tight(at: pts[f[0]]) }
    }
    return Geometry(surface: PolygonSurface(points: pts, primitives: faces))
  }

  /// Build the standard variable-radius shell and verify the actual mesh
  /// after all offsets and rim operations. Minimum is skin-to-skin, with
  /// the narrow rolled edge excluded. All faces take part in contact checks.
  public func validatedShell(
    _ columns: Int, _ rows: Int, wrapped: Bool = false, flipped: Bool = false,
    thickness: Float, minimumThickness: Float? = nil, gap: Float = 0, segments: Int = 3,
    trim: (Float, Float) -> UV = { [$0, $1] }, radius: (Float, Float) -> Float = { _, _ in 0 }
  ) throws -> Geometry {
    let result = try shell(
      columns, rows, wrapped: wrapped, flipped: flipped, thickness: thickness,
      gap: gap, segments: segments, trim: trim, radius: radius)
    guard let mesh = result.surface else { throw GeometryInputError.topology }
    let n = (wrapped ? columns : columns + 1) * (rows + 1)
    try mesh.checkWall(outerCount: n, minimum: minimumThickness ?? 0.8 * thickness) {
      $0 >= 4 * rows * columns ? 0 : ($0 % 4 < 2 ? 1 : -1)
    }
    return result
  }
}

// Triangle–triangle squared distance, including coplanar overlap. The
// extrema lie on a vertex/face projection, a crossing or an edge pair.
private struct WallTriangle {
  typealias V = SIMD3<Double>
  let p: [V]
  let normal: V
  init(_ ids: SIMD3<Int>, _ points: [SIMD3<Float>]) {
    p = (0..<3).map { V(points[ids[$0]]) }
    normal = cross(p[1] - p[0], p[2] - p[0])
  }

  func projectedDistance(_ other: Self) -> Double {
    let u = p[1] - p[0]
    let v = p[2] - p[0]
    let nn = length_squared(normal)
    let x = cross(v, normal)
    let y = cross(normal, u)
    func inside(_ q: V) -> Bool {
      let a = dot(q, x)
      let b = dot(q, y)
      return a >= 0 && b >= 0 && a + b <= nn
    }
    var best = Double.infinity
    var last = other.p[2] - p[0]
    var a = dot(last, normal)
    for point in other.p {
      let q = point - p[0]
      let b = dot(q, normal)
      if inside(q) { best = min(best, b * b / nn) }
      if a * b < 0 && inside(last + (q - last) * (a / (a - b))) { return 0 }
      last = q
      a = b
    }
    return best
  }

  func squaredDistance(_ other: Self) -> Double {
    var best = min(projectedDistance(other), other.projectedDistance(self))
    for i in 0..<3 {
      let u = p[(i + 1) % 3] - p[i]
      let uu = dot(u, u)
      for j in 0..<3 {
        let v = other.p[(j + 1) % 3] - other.p[j]
        let w = p[i] - other.p[j]
        let vv = dot(v, v)
        let uv = dot(u, v)
        let wu = dot(w, u)
        let wv = dot(w, v)
        let d = length_squared(cross(u, v))
        func clamp(_ t: Double) -> Double { min(1, max(0, t)) }
        let s = d > 0 ? clamp((wv * uv - wu * vv) / d) : 0
        let t = clamp((wv + uv * s) / vv)
        let delta = w + u * clamp((t * uv - wu) / uu) - v * t
        best = min(best, length_squared(delta))
      }
    }
    return best
  }
}

extension PolygonSurface {
  fileprivate func checkWall(outerCount: Int, minimum: Float, skin: (Int) -> Int) throws {
    guard minimum.isFinite, minimum > 0 else { throw GeometryInputError.points }
    guard try halfEdges().allSatisfy({ $0.twin != nil }) else { throw GeometryInputError.topology }
    for (id, f) in primitives.enumerated() {
      let n = cross(points[f[1]] - points[f[0]], points[f[2]] - points[f[0]])
      guard !isCollapsed(n, points[f[0]], points[f[1]], points[f[2]])
      else { throw SurfaceConstructionError.folded(face: id) }
      if skin(id) == 1 {
        let a = points[f[0] + outerCount]
        let inner = cross(points[f[1] + outerCount] - a, points[f[2] + outerCount] - a)
        guard dot(n, inner) > 0, dot(n, points[f[0]] - a) > 0,
          (0..<3).allSatisfy({ j in
            let i = f[j]
            let k = f[(j + 1) % 3]
            return dot(points[i] - points[k], points[i + outerCount] - points[k + outerCount]) > 0
          })
        else { throw SurfaceConstructionError.folded(face: id) }
      }
    }

    // Prune triangle pairs with the same BVH as editable-surface queries.
    let tree = try SurfaceIndex(self)
    let required = Double(minimum) * Double(minimum)
    let slop = required * 1e-12
    for (i, t) in tree.triangles.enumerated() {
      let a = WallTriangle(t.ids, points)
      func visit(_ k: Int) throws {
        let node = tree.nodes[k]
        if node.range.upperBound <= i + 1 || any(node.lo .> t.hi + minimum)
          || any(t.lo .> node.hi + minimum)
        {
          return
        }
        if node.left >= 0 {
          try visit(node.left)
          try visit(node.right)
          return
        }
        for j in node.range where j > i {
          let u = tree.triangles[j]
          let opposing = skin(t.face) * skin(u.face) == -1
          let delta = simd_max(.zero, simd_max(t.lo - u.hi, u.lo - t.hi))
          if Double(length_squared(delta)) > (opposing ? required : slop) { continue }
          if (0..<3).contains(where: { any(t.ids[$0] .== u.ids) }) { continue }
          let gap = a.squaredDistance(WallTriangle(u.ids, points))
          if gap <= slop { throw SurfaceConstructionError.contact(first: t.face, second: u.face) }
          if opposing && gap < required * (1 - 1e-6) {
            throw SurfaceConstructionError.thinWall(
              first: t.face, second: u.face, distance: sqrt(gap))
          }
        }
      }
      try visit(0)
    }
  }
}

/// The panel's position, normal and derivatives at one place.
struct ShellFrame {
  let point, normal, du, dv: SIMD3<Float>

  init(_ panel: SurfacePanel, _ uv: SIMD2<Float>, _ reach: Float) throws {
    // A step of a fraction of a triangle, found from a first guess of the panel's stretch.
    func slope(_ d: SIMD2<Float>, _ first: Float) throws -> SIMD3<Float> {
      var h = first
      for _ in 0..<4 {
        let v = panel.point(uv.x + d.x * h, uv.y + d.y * h)
          - panel.point(uv.x - d.x * h, uv.y - d.y * h)
        let size = length(v)
        guard size.isFinite else { throw GeometryInputError.points }
        if size > reach * 0.1, size < reach { return v / (2 * h) }
        h *= size > reach * 1e-4 ? reach * 0.4 / size : 16
      }
      throw SurfaceConstructionError.tight(at: panel.point(uv.x, uv.y))
    }
    point = panel.point(uv.x, uv.y)
    du = try slope([1, 0], 1e-3)
    dv = try slope([0, 1], 1e-3)
    let n = cross(du, dv)
    guard length_squared(n) > length_squared(du) * length_squared(dv) * 1e-6 else {
      throw SurfaceConstructionError.tight(at: point)
    }
    normal = normalize(n)
  }

  /// The parameter step which moves the surface by `d`, by least squares.
  func step(_ d: SIMD3<Float>) -> SIMD2<Float> {
    let a = dot(du, du)
    let b = dot(du, dv)
    let c = dot(dv, dv)
    let r = SIMD2<Float>(dot(du, d), dot(dv, d))
    return SIMD2<Float>(c * r.x - b * r.y, a * r.y - b * r.x) / (a * c - b * b)
  }
}

/// One outline moved into the material, with the way its edge rolls at each point.
private struct ShellEdge {
  var uv: [SIMD2<Float>]
  var normals = [SIMD3<Float>]()
  /// Along the surface away from the material, longer in corners so that the edge keeps its radius.
  var away = [SIMD3<Float>]()
  let radii: [Float]

  init(
    _ panel: SurfacePanel, _ loop: [SIMD2<Float>], outwards: Float, radii: [Float], gaps: [Float],
    reach: Float
  ) throws {
    uv = loop
    self.radii = radii
    let before = loop.map { panel.point($0.x, $0.y) }
    if (gaps + radii).contains(where: { $0 > 0 }) {
      try measure(panel, outwards, reach)
      for i in loop.indices {
        // The first step is exact on a flat panel. The second corrects for the curve.
        let goal = before[i] - away[i] * (radii[i] + gaps[i])
        for _ in 0..<2 {
          let f = try ShellFrame(panel, uv[i], reach)
          uv[i] += f.step(goal - f.point)
        }
      }
      for i in loop.indices {
        let j = (i + 1) % loop.count
        let a = panel.point(uv[i].x, uv[i].y)
        let b = panel.point(uv[j].x, uv[j].y)
        guard dot(b - a, before[j] - before[i]) > length_squared(before[j] - before[i]) * 0.02 else {
          throw SurfaceConstructionError.tight(at: before[i])
        }
      }
    }
    try measure(panel, outwards, reach)
  }

  /// Points so close to a neighbour that a triangle with both neighbours, or on the rim between two,
  /// is too small to draw.
  /// Moving an outline into the material shrinks its corners, which brings their points together.
  func spare(_ panel: SurfacePanel, within reach: Float, segments: Int) -> [Int] {
    let p = uv.map { panel.point($0.x, $0.y) }
    var found = [Int]()
    for i in p.indices.dropLast() where found.last != i - 1 || i == 0 {
      let a = p[i] - p[(i + p.count - 1) % p.count]
      let b = p[i + 1] - p[i]
      let near = min(length(a), length(b))
      let row = radii[i] * 1.5 / Float(segments)
      if near < reach, length(cross(a, b)) < 1e-9 || radii[i] > 0 && near * row < 1e-9 {
        found.append(i)
      }
    }
    return found
  }

  private mutating func measure(_ panel: SurfacePanel, _ outwards: Float, _ reach: Float) throws {
    let p = uv.map { panel.point($0.x, $0.y) }
    let n = p.count
    normals.removeAll(keepingCapacity: true)
    away.removeAll(keepingCapacity: true)
    for i in p.indices {
      let f = try ShellFrame(panel, uv[i], reach)
      let before = p[i] - p[(i + n - 1) % n]
      let after = p[(i + 1) % n] - p[i]
      let a = normalize(cross(normalize(before), f.normal)) * outwards
      let b = normalize(cross(normalize(after), f.normal)) * outwards
      normals.append(f.normal)
      if dot(a, b) > 0.8 {
        // A smooth stretch: the nearer neighbour tells more about the direction here.
        away.append(normalize(a * length(after) + b * length(before)))
      } else {
        let middle = a + b
        guard length_squared(middle) > 0.2 else { throw SurfaceConstructionError.tight(at: p[i]) }
        let m = normalize(middle)
        away.append(m / max(0.45, dot(m, a)))
      }
    }
  }
}

/// The flat side of a shell: a regular grid of the panel, joined to the outlines around it. Long
/// thin triangles across a curved panel would show as facets.
private struct ShellSheet {
  typealias UV = SIMD2<Float>
  private(set) var uv = [UV]()
  private(set) var faces = [[Int]]()
  /// For each outline, the points of the sheet along it.
  private(set) var rims = [[Int]]()

  init(_ panel: SurfacePanel, _ loops: [[UV]], spacing: Float) throws {
    var lo = loops[0][0]
    var hi = lo
    for p in loops[0] {
      lo = simd_min(lo, p)
      hi = simd_max(hi, p)
    }
    // Cells as large as `spacing` where the panel stretches most.
    var size = UV.zero
    for i in 0...8 {
      for j in 0...8 {
        let p = lo + (hi - lo) * UV(Float(i), Float(j)) / 8
        if let f = try? ShellFrame(panel, p, spacing) {
          size = simd_max(size, UV(length(f.du), length(f.dv)))
        }
      }
    }
    let wanted = (hi - lo) * size / spacing
    guard wanted.x.isFinite, wanted.y.isFinite, wanted.x > 0, wanted.y > 0,
      wanted.x * wanted.y < 500_000
    else { throw GeometryInputError.points }
    let nx = max(1, Int(wanted.x.rounded(.up)))
    let ny = max(1, Int(wanted.y.rounded(.up)))
    let cell = (hi - lo) / UV(Float(nx), Float(ny))
    // From here on everything is flat, in cells.
    let flat = loops.map { $0.map { ($0 - lo) / cell } }

    // A grid point is free when it lies in the material, away from every outline.
    let width = nx + 1
    var free = [Bool](repeating: false, count: width * (ny + 1))
    for j in 0...ny {
      let y = Float(j) + 1e-4
      var cuts = [Float]()
      for loop in flat {
        for i in loop.indices {
          let a = loop[i]
          let b = loop[(i + 1) % loop.count]
          if (a.y > y) != (b.y > y) { cuts.append(a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)) }
        }
      }
      cuts.sort()
      for k in stride(from: 0, to: cuts.count - cuts.count % 2, by: 2) {
        let first = max(0, Int(cuts[k].rounded(.up)))
        let last = min(nx, Int(cuts[k + 1].rounded(.down)))
        if first <= last { for i in first...last { free[j * width + i] = true } }
      }
    }
    for loop in flat {
      for i in loop.indices {
        let a = loop[i]
        let b = loop[(i + 1) % loop.count]
        let steps = Int(distance(a, b) * 2) + 1
        for s in 0..<steps {
          let p = a + (b - a) * (Float(s) / Float(steps))
          let x = Int(p.x.rounded())
          let y = Int(p.y.rounded())
          for j in max(0, y - 1)...max(0, min(ny, y + 1)) {
            for i in max(0, x - 1)...max(0, min(nx, x + 1))
            where distance_squared(UV(Float(i), Float(j)), p) < 0.4 { free[j * width + i] = false }
          }
        }
      }
    }
    var full = [Bool](repeating: false, count: width * (ny + 1))
    for j in 0..<ny {
      for i in 0..<nx {
        let k = j * width + i
        full[k] = free[k] && free[k + 1] && free[k + width] && free[k + width + 1]
      }
    }
    // Cells which touch the rest at a corner only would pinch the outline of the grid.
    func holds(_ i: Int, _ j: Int) -> Bool {
      i >= 0 && j >= 0 && i < nx && j < ny && full[j * width + i]
    }
    var changed = true
    while changed {
      changed = false
      for j in 0..<ny {
        for i in 0..<nx where full[j * width + i] {
          let sides = (holds(i - 1, j) || holds(i + 1, j)) && (holds(i, j - 1) || holds(i, j + 1))
          let pinched = [-1, 1].contains { holds(i + $0, j + 1) && !holds(i + $0, j) && !holds(i, j + 1) }
          if !sides || pinched {
            full[j * width + i] = false
            changed = true
          }
        }
      }
    }

    var ids = [UV: Int]()
    func index(_ p: UV) -> Int {
      if let known = ids[p] { return known }
      ids[p] = uv.count
      uv.append(lo + p * cell)
      return uv.count - 1
    }
    for (loop, raw) in zip(flat, loops) {
      rims.append(
        loop.indices.map { i in
          let k = index(loop[i])
          uv[k] = raw[i]
          return k
        })
    }
    // Walk around the full cells with the material on the left.
    var next = [SIMD2<Int>: SIMD2<Int>]()
    for j in 0..<ny {
      for i in 0..<nx where full[j * width + i] {
        let a = SIMD2(i, j)
        let b = SIMD2(i + 1, j)
        let c = SIMD2(i + 1, j + 1)
        let d = SIMD2(i, j + 1)
        let q = [a, b, c, d].map { index(UV(Float($0.x), Float($0.y))) }
        // Alternate the diagonals, so that no direction stands out in the reflections.
        if (i + j).isMultiple(of: 2) {
          faces.append([q[0], q[1], q[2]])
          faces.append([q[0], q[2], q[3]])
        } else {
          faces.append([q[0], q[1], q[3]])
          faces.append([q[1], q[2], q[3]])
        }
        if !holds(i, j - 1) { next[a] = b }
        if !holds(i + 1, j) { next[b] = c }
        if !holds(i, j + 1) { next[c] = d }
        if !holds(i - 1, j) { next[d] = a }
      }
    }
    var stairs = [[UV]]()
    for start in next.keys.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
      var p = start
      var loop = [UV]()
      while let q = next.removeValue(forKey: p) {
        loop.append(UV(Float(p.x), Float(p.y)))
        p = q
      }
      if loop.count > 2 { stairs.append(loop) }
    }
    func area(_ loop: [UV]) -> Float {
      loop.indices.reduce(0) {
        let a = loop[$1]
        let b = loop[($1 + 1) % loop.count]
        return $0 + a.x * b.y - a.y * b.x
      }
    }
    func inside(_ loop: [UV], _ p: UV) -> Bool {
      var parity = false
      for i in loop.indices {
        let a = loop[i]
        let b = loop[(i + 1) % loop.count]
        if (a.y > p.y) != (b.y > p.y), p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) {
          parity.toggle()
        }
      }
      return parity
    }
    func strip(_ outer: [UV], _ holes: [[UV]]) throws {
      let grid = try ContourGrid(outer: outer, holes: holes, refinement: 0)
      let map = grid.vertices.map(index)
      for t in grid.triangles { faces.append(t.map { map[$0] }) }
    }
    // The grid's own holes each surround one or more openings. What is left lies between the
    // outline and the outside of the grid.
    var open = Set(flat.indices.dropFirst())
    let islands = stairs.filter { area($0) > 0 }
    for ring in stairs where area(ring) < 0 {
      let held = open.filter { inside(ring, flat[$0][0]) }
      // An island can lie inside a hole of the grid where a neck is too narrow for a cell.
      let within = islands.filter { $0[0] != ring[0] && inside(ring, $0[0] + 0.5) && !$0.contains(ring[0]) }
        .filter { area($0) < -area(ring) }
      open.subtract(held)
      try strip(ring.reversed(), held.sorted().map { flat[$0] } + within)
    }
    let outside = islands.filter { island in
      !stairs.contains { area($0) < 0 && -area($0) > area(island) && inside($0, island[0] + 0.5) }
    }
    try strip(flat[0], outside + open.sorted().map { flat[$0] })
  }
}
