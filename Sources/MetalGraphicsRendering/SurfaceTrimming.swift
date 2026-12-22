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
  public var errorDescription: String? {
    switch self {
    case .contour: return "Use simple, disjoint loops with holes strictly inside the outer contour."
    case .folded(let face): return "The surface folds or collapses near face \(face)."
    case .contact(let a, let b): return "Shell faces \(a) and \(b) intersect."
    case .thinWall(let a, let b, let d): return "Shell faces \(a) and \(b) are only \(d) apart."
    case .nonTransverse: return "The surfaces do not have a unique transverse contact direction."
    case .convergence: return "The contact solver could not meet the requested tolerance."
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
