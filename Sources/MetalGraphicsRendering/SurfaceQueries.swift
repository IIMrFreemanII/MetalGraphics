import Foundation
import simd

/// Immutable triangle BVH. Leaves reference editable vertices and owner
/// faces, so interpolation never crosses a duplicated render seam.
public struct SurfaceIndex: Sendable {
  public typealias V = SIMD3<Float>
  public struct Hit: Sendable {
    public let face: Int
    public let vertices: SIMD3<Int>
    public let position, barycentric: V
    public let distance: Float
    public let ambiguous: Bool
  }
  struct Triangle: Sendable {
    let ids: SIMD3<Int>
    let face: Int
    let lo, hi: V
  }
  struct Node: Sendable {
    let lo, hi: V
    var left = -1, right = -1
    let range: Range<Int>
  }
  let points: [V]
  var triangles = [Triangle](), nodes = [Node]()
  public init(_ surface: PolygonSurface) throws {
    _ = try surface.halfEdges()
    points = surface.points
    for (i, f) in surface.primitives.enumerated() {
      for j in 2..<f.count {
        let a = points[f[0]]
        let b = points[f[j - 1]]
        let c = points[f[j]]
        triangles.append(
          Triangle(
            ids: [f[0], f[j - 1], f[j]], face: i, lo: simd_min(a, simd_min(b, c)),
            hi: simd_max(a, simd_max(b, c))))
      }
    }
    _ = split(triangles.indices)
  }
  mutating func split(_ r: Range<Int>) -> Int {
    var lo = triangles[r.lowerBound].lo
    var hi = triangles[r.lowerBound].hi
    for t in triangles[r] {
      lo = simd_min(lo, t.lo)
      hi = simd_max(hi, t.hi)
    }
    let i = nodes.count
    nodes.append(Node(lo: lo, hi: hi, range: r))
    if r.count > 8 {
      let d = hi - lo
      let axis = d.x >= d.y && d.x >= d.z ? 0 : d.y > d.z ? 1 : 2
      triangles[r].sort { ($0.lo[axis] + $0.hi[axis]) < ($1.lo[axis] + $1.hi[axis]) }
      let mid = r.lowerBound + r.count / 2
      let a = split(r.lowerBound..<mid)
      let b = split(mid..<r.upperBound)
      nodes[i].left = a
      nodes[i].right = b
    }
    return i
  }
  func closest(_ p: V, _ tri: Triangle) -> (V, V) {
    let a = points[tri.ids.x]
    let b = points[tri.ids.y]
    let c = points[tri.ids.z]
    let ab = b - a
    let ac = c - a
    let n = cross(ab, ac)
    let m = max(1e-24, length_squared(n))
    let v = dot(cross(p - a, ac), n) / m
    let w = dot(cross(ab, p - a), n) / m
    if length_squared(n) > 1e-24 && v >= 0 && w >= 0 && v + w <= 1 {
      return (a + ab * v + ac * w, [1 - v - w, v, w])
    }
    func frac(_ a: V, _ b: V) -> Float {
      min(1, max(0, dot(p - a, b - a) / max(1e-20, length_squared(b - a))))
    }
    let x = frac(a, b)
    let y = frac(b, c)
    let z = frac(c, a)
    let u = a + ab * x
    let r = b + (c - b) * y
    let s = c - ac * z
    let du = distance_squared(p, u)
    let dr = distance_squared(p, r)
    let ds = distance_squared(p, s)
    if du <= dr && du <= ds { return (u, [1 - x, x, 0]) }
    return dr < ds ? (r, [0, 1 - y, y]) : (s, [z, 0, 1 - z])
  }
  public func nearest(_ p: V, within radius: Float = .infinity) -> Hit? {
    guard radius >= 0 else { return nil }
    var best = radius * radius
    var index = -1
    var position = V.zero
    var weights = V.zero
    var tie = false
    func lower(_ node: Node) -> Float {
      length_squared(simd_max(.zero, simd_max(node.lo - p, p - node.hi)))
    }
    func visit(_ i: Int) {
      let node = nodes[i]
      if lower(node) > best + 1e-10 { return }
      if node.left >= 0 {
        if lower(nodes[node.left]) < lower(nodes[node.right]) {
          visit(node.left)
          visit(node.right)
        } else {
          visit(node.right)
          visit(node.left)
        }
        return
      }
      for k in node.range {
        let (q, w) = closest(p, triangles[k])
        let d = distance_squared(q, p)
        if index >= 0 && abs(d - best) < 1e-10 && distance_squared(q, position) > 1e-9 {
          tie = true
        }
        if d < best || index < 0 && d <= best {
          if d < best - 1e-10 { tie = false }
          best = d
          index = k
          weights = w
          position = q
        }
      }
    }
    visit(0)
    guard index >= 0 else { return nil }
    let t = triangles[index]
    return Hit(
      face: t.face, vertices: t.ids, position: position, barycentric: weights, distance: sqrt(best),
      ambiguous: tie)
  }
  /// Count strict triangle crossings, excluding adjacent faces and tangencies.
  public func crossings(limit: Int = 128, report: ((Int, Int) -> Void)? = nil) -> Int {
    var count = 0
    func pierces(_ e: SIMD3<Int>, _ t: SIMD3<Int>) -> Bool {
      let a = points[t.x]
      let b = points[t.y]
      let c = points[t.z]
      let x = b - a
      let y = c - a
      let n = cross(x, y)
      for j in 0..<3 {
        let u = points[e[j]] - a
        let v = points[e[(j + 1) % 3]] - a
        let s = dot(u, n)
        let f = dot(v, n)
        if s * f >= 0 { continue }
        let p = u + (v - u) * (s / (s - f))
        let r = dot(cross(p, y), n)
        let q = dot(cross(x, p), n)
        if r > 0 && q > 0 && r + q < dot(n, n) { return true }
      }
      return false
    }
    for (i, t) in triangles.enumerated() {
      func test(_ k: Int) {
        if count >= limit { return }
        let node = nodes[k]
        if node.range.upperBound <= i + 1 || any(t.lo .> node.hi) || any(t.hi .< node.lo) { return }
        if node.left >= 0 {
          test(node.left)
          test(node.right)
          return
        }
        for j in node.range where j > i {
          let u = triangles[j]
          if t.face == u.face || any(t.lo .> u.hi) || any(t.hi .< u.lo) { continue }
          if (0..<3).contains(where: { any(u.ids .== t.ids[$0]) }) { continue }
          if pierces(t.ids, u.ids) || pierces(u.ids, t.ids) {
            report?(t.face, u.face)
            count += 1
            if count >= limit { return }
          }
        }
      }
      test(0)
      if count >= limit { break }
    }
    return count
  }
}

extension SurfaceModel {
  /// Transfer all point layers. Explicit target-ID to source-ID landmarks
  /// take precedence over nearest-face projection. Failed rows stay untouched.
  @discardableResult public mutating func transfer(
    from source: Self, landmarks: [UInt64: UInt64] = [:], within radius: Float = .infinity,
    project: Bool = false
  ) throws -> [UInt64] {
    let tree = try SurfaceIndex(source.surface)
    let ids = Dictionary(uniqueKeysWithValues: source.data.pointIDs.enumerated().map { ($1, $0) })
    var out = self
    var failed = [UInt64]()
    var rows = [(Int, SIMD3<Int>, V)]()
    for (i, p) in surface.points.enumerated() {
      let id = data.pointIDs[i]
      if let named = landmarks[id] {
        guard let j = ids[named] else { throw GeometryInputError.points }
        rows.append((i, [j, j, j], [1, 0, 0]))
        if project { out.surface.points[i] = source.surface.points[j] }
      } else if let hit = tree.nearest(p, within: radius), !hit.ambiguous {
        rows.append((i, hit.vertices, hit.barycentric))
        if project { out.surface.points[i] = hit.position }
      } else {
        failed.append(id)
      }
    }
    for (name, values) in source.data.scalars {
      var col = data.scalars[name] ?? Array(repeating: 0, count: surface.points.count)
      for (i, v, b) in rows { col[i] = dot(b, V(values[v.x], values[v.y], values[v.z])) }
      out.data.scalars[name] = col
    }
    for (name, values) in source.data.vectors ?? [:] {
      var col = data.vectors?[name] ?? Array(repeating: V.zero, count: surface.points.count)
      for (i, v, b) in rows { col[i] = values[v.x] * b.x + values[v.y] * b.y + values[v.z] * b.z }
      try out.set(AttributeKey<PointDomain, V>(name), col)
    }
    for (name, group) in source.data.groups {
      let members = Set(group)
      var result = Set(data.groups[name] ?? [])
      for (i, v, b) in rows {
        var sum: Float = 0
        for j in 0..<3 where members.contains(source.data.pointIDs[v[j]]) { sum += b[j] }
        if sum >= 0.5 { result.insert(data.pointIDs[i]) } else { result.remove(data.pointIDs[i]) }
      }
      out.data.groups[name] = result.sorted()
    }
    try out.data.validate(out.surface)
    self = out
    return failed
  }
}

extension SurfaceIndex {
  // A skew ray avoids grid-aligned edges. Collapse coincident hits at
  // shared edges so both halves of a triangulated quad count once.
  func inside(_ p: V) -> Bool {
    let ray = V(1, 0.33673, 0.17841)
    var hits = [Float]()
    func visit(_ i: Int) {
      let node = nodes[i]
      let lo = (node.lo - p) / ray
      let hi = (node.hi - p) / ray
      if max(0, lo.max()) > hi.min() { return }
      if node.left >= 0 {
        visit(node.left)
        visit(node.right)
        return
      }
      for j in node.range {
        let t = triangles[j].ids
        let a = points[t.x]
        let b = points[t.y] - a
        let c = points[t.z] - a
        let h = cross(ray, c)
        let det = dot(b, h)
        if abs(det) < 1e-12 { continue }
        let s = p - a
        let u = dot(s, h) / det
        if u < 0 || u > 1 { continue }
        let q = cross(s, b)
        let v = dot(ray, q) / det
        if v < 0 || u + v > 1 { continue }
        let d = dot(c, q) / det
        if d > 0 && !hits.contains(where: { abs($0 - d) < 1e-6 }) { hits.append(d) }
      }
    }
    visit(0)
    return hits.count % 2 == 1
  }
}
extension SignedVolume {
  /// The input must enclose a volume. Convex polygon faces are triangulated
  /// as fans. Triangulate concave faces before passing them here.
  public init(closed surface: PolygonSurface) throws {
    guard try surface.halfEdges().allSatisfy({ $0.twin != nil }) else {
      throw GeometryInputError.topology
    }
    let tree = try SurfaceIndex(surface)
    self.init { p in
      guard let hit = tree.nearest(p) else { return .infinity }
      return tree.inside(p) ? -hit.distance : hit.distance
    }
  }
}
