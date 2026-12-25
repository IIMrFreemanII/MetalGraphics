import Foundation
import simd

typealias V3 = SIMD3<Double>
/// A pair of coordinates, or a complex number.
typealias C2 = SIMD2<Double>

@inline(__always) func times(_ a: C2, _ b: C2) -> C2 { C2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x) }
@inline(__always) func mirrored(_ a: C2) -> C2 { C2(a.x, -a.y) }
@inline(__always) func turning(_ angle: Double) -> C2 { C2(cos(angle), sin(angle)) }
@inline(__always) func across(_ a: C2, _ b: C2) -> Double { a.x * b.y - a.y * b.x }
/// Turned by quarters.
@inline(__always) func turned(_ a: C2, _ quarters: Int) -> C2 {
  switch quarters & 3 {
  case 0: a
  case 1: C2(-a.y, a.x)
  case 2: -a
  default: C2(a.y, -a.x)
  }
}

/// Work spread over the cores: the same result in any order.
@inline(__always) func spread(_ count: Int, _ work: @Sendable (Int) -> Void) {
  if count < 512 { for i in 0..<count { work(i) } } else {
    let parts = 64
    DispatchQueue.concurrentPerform(iterations: parts) { part in
      for i in part * count / parts..<(part + 1) * count / parts { work(i) }
    }
  }
}

/// A closed surface of triangles with everything the steps ask of it.
struct TriangleMesh {
  let points: [V3]
  let triangles: [SIMD3<Int32>]
  /// Per triangle: area, normal, middle, and two directions in its plane.
  let area: [Double], normal, middle, first, second: [V3]
  /// Per point: the faces' normals round it, by the angle they take.
  private(set) var pointNormal = [V3]()
  /// Per edge: it runs from `from` to `to` in face `left`, where it is side `leftSide`, and back in face `right`.
  let from, to, left, right: [Int32], leftSide, rightSide: [UInt8]
  let length: [Double]
  /// A direction at some angle in the left face is at this much more in the right one.
  let turn: [Double]
  /// Per triangle and side: the edge, and the face beyond.
  let edge, beyond: [SIMD3<Int32>]
  /// The corners round each point: 3 × face + corner.
  let cornerStart: [Int32], corner: [Int32]
  /// No two points are further apart than this.
  let reach: Double

  init(points: [V3], faces: [[Int]]) throws {
    guard !faces.isEmpty, points.count < 1 << 28, points.allSatisfy(finite) else { throw QuadLayingError.input }
    var triangles = [SIMD3<Int32>]()
    triangles.reserveCapacity(faces.count * 2)
    for face in faces {
      guard face.count >= 3, face.allSatisfy(points.indices.contains) else { throw QuadLayingError.input }
      let f = face.map { Int32($0) }
      if f.count == 4, distance_squared(points[face[1]], points[face[3]]) <= distance_squared(points[face[0]], points[face[2]]) {
        triangles.append([f[1], f[2], f[3]])
        triangles.append([f[1], f[3], f[0]])
      } else {
        for i in 2..<f.count { triangles.append([f[0], f[i - 1], f[i]]) }
      }
    }
    try self.init(points: points, triangles: triangles)
  }

  init(points given: [V3], triangles given2: [SIMD3<Int32>]) throws {
    var points = given, triangles = given2
    let count = triangles.count
    // Every edge between two faces, once each way.
    var head = [Int32](repeating: -1, count: points.count), next = [Int32](repeating: -1, count: count * 3)
    for h in 0..<count * 3 {
      let a = Int(triangles[h / 3][h % 3])
      next[h] = head[a]
      head[a] = Int32(h)
    }
    var twin = [Int32](repeating: -1, count: count * 3)
    for h in 0..<count * 3 {
      let t = triangles[h / 3], a = t[h % 3], b = t[(h % 3 + 1) % 3]
      guard a != b else { throw QuadLayingError.input }
      var o = head[Int(b)], found: Int32 = -1
      while o >= 0 {
        let u = triangles[Int(o) / 3]
        if u[(Int(o) % 3 + 1) % 3] == a {
          guard found < 0 else { throw QuadLayingError.open }
          found = o
        }
        o = next[Int(o)]
      }
      guard found >= 0 else { throw QuadLayingError.open }
      twin[h] = found
    }
    for h in 0..<count * 3 where Int(twin[Int(twin[h])]) != h { throw QuadLayingError.open }
    // Where sheets only touch in a point, each gets a point of its own.
    var seen = [Bool](repeating: false, count: count * 3), taken = [Bool](repeating: false, count: points.count)
    for start in 0..<count * 3 where !seen[start] {
      let v = Int(triangles[start / 3][start % 3])
      var own = Int32(v)
      if taken[v] {
        own = Int32(points.count)
        points.append(points[v])
      }
      taken[v] = true
      var h = start
      repeat {
        seen[h] = true
        triangles[h / 3][h % 3] = own
        h = Int(twin[h / 3 * 3 + (h % 3 + 2) % 3])
      } while h != start
    }
    // The measures.
    var area = [Double](), normal = [V3](), middle = [V3](), first = [V3](), second = [V3]()
    for t in triangles {
      let a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)], n = cross(b - a, c - a), l = simd_length(n)
      let longest = max(distance_squared(a, b), distance_squared(b, c), distance_squared(c, a))
      guard longest > 0 else { throw QuadLayingError.input }
      area.append(max(l, 1e-9 * longest) / 2)
      let up = l > 1e-12 * longest ? n / l : V3(0, 0, 1), e = normalize(b == a ? c - a : b - a)
      normal.append(up)
      middle.append((a + b + c) / 3)
      first.append(e)
      second.append(cross(up, e))
    }
    var from = [Int32](), to = [Int32](), left = [Int32](), right = [Int32](), leftSide = [UInt8](), rightSide = [UInt8](), length = [Double](), turn = [Double]()
    var edge = [SIMD3<Int32>](repeating: .zero, count: count), beyond = edge
    for h in 0..<count * 3 {
      let o = Int(twin[h]), f = h / 3, g = o / 3
      beyond[f][h % 3] = Int32(g)
      guard h < o else { continue }
      let a = triangles[f][h % 3], b = triangles[f][(h % 3 + 1) % 3], d = points[Int(b)] - points[Int(a)]
      edge[f][h % 3] = Int32(from.count)
      edge[g][o % 3] = Int32(from.count)
      from.append(a)
      to.append(b)
      left.append(Int32(f))
      right.append(Int32(g))
      leftSide.append(UInt8(h % 3))
      rightSide.append(UInt8(o % 3))
      length.append(simd_length(d))
      turn.append(atan2(dot(d, second[g]), dot(d, first[g])) - atan2(dot(d, second[f]), dot(d, first[f])))
    }
    var cornerStart = [Int32](repeating: 0, count: points.count + 1)
    for t in triangles { for k in 0..<3 { cornerStart[Int(t[k]) + 1] += 1 } }
    for i in 0..<points.count { cornerStart[i + 1] += cornerStart[i] }
    var fill = cornerStart, corner = [Int32](repeating: 0, count: count * 3)
    for h in 0..<count * 3 {
      let v = Int(triangles[h / 3][h % 3])
      corner[Int(fill[v])] = Int32(h)
      fill[v] += 1
    }
    self.points = points
    self.triangles = triangles
    self.area = area
    self.normal = normal
    self.middle = middle
    self.first = first
    self.second = second
    self.from = from
    self.to = to
    self.left = left
    self.right = right
    self.leftSide = leftSide
    self.rightSide = rightSide
    self.length = length
    self.turn = turn
    self.edge = edge
    self.beyond = beyond
    self.cornerStart = cornerStart
    pointNormal = [V3](repeating: .zero, count: points.count)
    reach = simd_length(points.reduce(points[0], simd_max) - points.reduce(points[0], simd_min))
    self.corner = corner
    finish()
  }

  /// Two things more that only the finished mesh can tell.
  private mutating func finish() {
    for f in triangles.indices { for k in 0..<3 { pointNormal[Int(triangles[f][k])] += normal[f] * corner(f, k) } }
    for v in pointNormal.indices {
      let l = simd_length(pointNormal[v])
      pointNormal[v] = l > 1e-9 ? pointNormal[v] / l : normal[Int(corners(v).first ?? 0) / 3]
    }
  }
  /// The normal at a place, as if the surface were smooth.
  func upward(_ f: Int, _ b: V3) -> V3 {
    let t = triangles[f], n = pointNormal[Int(t.x)] * b.x + pointNormal[Int(t.y)] * b.y + pointNormal[Int(t.z)] * b.z, l = simd_length(n)
    return l > 0.1 ? n / l : normal[f]
  }
  /// A place on the curved surface that the triangles stand for: halfway to the planes that touch it at the corners,
  /// which is exact for even curvature. A corner on a crisp edge has no such plane and leaves the triangle flat.
  func curved(_ f: Int, _ b: V3) -> V3 {
    let t = triangles[f], p = place(f, b)
    var out = p
    for k in 0..<3 {
      let v = Int(t[k]), n = pointNormal[v], crisp = max(0, min(1, (dot(n, normal[f]) - 0.7) / 0.2))
      out -= n * (0.5 * b[k] * crisp * dot(p - points[v], n))
    }
    return out
  }
  func corners(_ v: Int) -> ArraySlice<Int32> { corner[Int(cornerStart[v])..<Int(cornerStart[v + 1])] }
  /// Points less edges plus faces: 2 for a ball, 0 with a hole through it.
  var euler: Int { Set(triangles.flatMap { [$0.x, $0.y, $0.z] }).count - from.count + triangles.count }

  /// The angle at a face's corner.
  func corner(_ f: Int, _ k: Int) -> Double {
    let t = triangles[f], p = points[Int(t[k])], a = points[Int(t[(k + 1) % 3])] - p, b = points[Int(t[(k + 2) % 3])] - p
    return atan2(simd_length(cross(a, b)), dot(a, b))
  }
  /// The angle of a direction in a face, from its first one.
  func angle(_ d: V3, _ f: Int) -> Double { atan2(dot(d, second[f]), dot(d, first[f])) }
  func place(_ f: Int, _ b: V3) -> V3 {
    let t = triangles[f]
    return points[Int(t.x)] * b.x + points[Int(t.y)] * b.y + points[Int(t.z)] * b.z
  }

  /// The place in a triangle nearest to a point: its weights of the corners, and the distance squared.
  @inline(__always) static func nearest(_ p: V3, _ a: V3, _ b: V3, _ c: V3) -> (V3, Double) {
    let ab = b - a, ac = c - a, ap = p - a, d1 = dot(ab, ap), d2 = dot(ac, ap)
    func result(_ w: V3) -> (V3, Double) { (w, distance_squared(p, a * w.x + b * w.y + c * w.z)) }
    if d1 <= 0 && d2 <= 0 { return result(V3(1, 0, 0)) }
    let bp = p - b, d3 = dot(ab, bp), d4 = dot(ac, bp)
    if d3 >= 0 && d4 <= d3 { return result(V3(0, 1, 0)) }
    let vc = d1 * d4 - d3 * d2
    if vc <= 0 && d1 >= 0 && d3 <= 0 { let v = d1 / (d1 - d3); return result(V3(1 - v, v, 0)) }
    let cp = p - c, d5 = dot(ab, cp), d6 = dot(ac, cp)
    if d6 >= 0 && d5 <= d6 { return result(V3(0, 0, 1)) }
    let vb = d5 * d2 - d1 * d6
    if vb <= 0 && d2 >= 0 && d6 <= 0 { let w = d2 / (d2 - d6); return result(V3(1 - w, 0, w)) }
    let va = d3 * d6 - d5 * d4
    if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 { let w = (d4 - d3) / ((d4 - d3) + (d5 - d6)); return result(V3(0, 1 - w, w)) }
    let d = 1 / (va + vb + vc)
    return result(V3(1 - (vb + vc) * d, vb * d, vc * d))
  }
  func nearest(_ p: V3, _ f: Int) -> (V3, Double) {
    let t = triangles[f]
    return Self.nearest(p, points[Int(t.x)], points[Int(t.y)], points[Int(t.z)])
  }
  /// The nearest place on the surface, walking there from a face close by: it never jumps to the other side of a thin wall.
  func walk(_ p: V3, from start: Int) -> (face: Int, weights: V3) {
    var f = start, (w, d) = nearest(p, start)
    while true {
      var best = f, bw = w, bd = d
      for k in 0..<3 {
        for h in corners(Int(triangles[f][k])) where Int(h) / 3 != f {
          let (w2, d2) = nearest(p, Int(h) / 3)
          if d2 < bd - 1e-18 { (best, bw, bd) = (Int(h) / 3, w2, d2) }
        }
      }
      if best == f { return (f, w) }
      (f, w, d) = (best, bw, bd)
    }
  }

  /// The same triangles over a surface that is evened out a little. Meshed solids have small jags along their crisp
  /// edges, and each would turn the directions round it.
  func softened(_ rounds: Int) -> TriangleMesh {
    var points = points
    for _ in 0..<rounds {
      var sums = [SIMD4<Double>](repeating: .zero, count: points.count)
      for e in from.indices {
        let a = Int(from[e]), b = Int(to[e])
        sums[a] += SIMD4(points[b], 1)
        sums[b] += SIMD4(points[a], 1)
      }
      for i in points.indices where sums[i].w > 0 { points[i] = (points[i] + V3(sums[i].x, sums[i].y, sums[i].z) / sums[i].w) / 2 }
    }
    return (try? TriangleMesh(points: points, triangles: triangles)) ?? self
  }

  struct Piece {
    var mesh: TriangleMesh
    /// The faces of the whole surface that it is made of, in order.
    var faces: [Int32]
  }
  /// The surface's separate pieces.
  func pieces() -> [Piece] {
    var number = [Int32](repeating: -1, count: triangles.count), count: Int32 = 0
    for f in triangles.indices where number[f] < 0 {
      var todo = [f]
      number[f] = count
      while let g = todo.popLast() {
        for k in 0..<3 where number[Int(beyond[g][k])] < 0 {
          number[Int(beyond[g][k])] = count
          todo.append(Int(beyond[g][k]))
        }
      }
      count += 1
    }
    if count == 1 { return [Piece(mesh: self, faces: triangles.indices.map { Int32($0) })] }
    var faces = [[Int32]](repeating: [], count: Int(count))
    for f in triangles.indices { faces[Int(number[f])].append(Int32(f)) }
    return faces.compactMap { own in
      var at = [Int32: Int32](), points = [V3]()
      let triangles = own.map { f in
        let t = self.triangles[Int(f)]
        var u = SIMD3<Int32>()
        for k in 0..<3 {
          if let i = at[t[k]] { u[k] = i } else {
            u[k] = Int32(points.count)
            at[t[k]] = u[k]
            points.append(self.points[Int(t[k])])
          }
        }
        return u
      }
      return (try? TriangleMesh(points: points, triangles: triangles)).map { Piece(mesh: $0, faces: own) }
    }
  }
}

/// Boxes round the triangles, to find the nearest one or the first one along a line.
struct TriangleBoxes {
  private struct Node { var low, high: V3; var start, count: Int32 }   // a branch has count 0 and its second child at `start`
  private var nodes = [Node](), order: [Int32]
  private let mesh: TriangleMesh
  init(_ mesh: TriangleMesh) {
    self.mesh = mesh
    order = mesh.triangles.indices.map { Int32($0) }
    build(0, order.count)
  }
  private mutating func build(_ a: Int, _ b: Int) {
    var low = V3(repeating: .infinity), high = -low, ml = low, mh = high
    for i in a..<b {
      let f = Int(order[i]), t = mesh.triangles[f]
      for k in 0..<3 {
        low = simd_min(low, mesh.points[Int(t[k])])
        high = simd_max(high, mesh.points[Int(t[k])])
      }
      ml = simd_min(ml, mesh.middle[f])
      mh = simd_max(mh, mesh.middle[f])
    }
    let me = nodes.count
    nodes.append(Node(low: low, high: high, start: Int32(a), count: Int32(b - a)))
    if b - a <= 6 { return }
    let size = mh - ml, axis = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2), at = (ml[axis] + mh[axis]) / 2, middle = mesh.middle
    var m = order[a..<b].partition { middle[Int($0)][axis] >= at }
    if m == a || m == b {
      order[a..<b].sort { (middle[Int($0)][axis], $0) < (middle[Int($1)][axis], $1) }
      m = (a + b) / 2
    }
    nodes[me].count = 0
    build(a, m)
    nodes[me].start = Int32(nodes.count)
    build(m, b)
  }
  func nearest(_ p: V3) -> (face: Int, weights: V3) {
    var best = Double.infinity, found = 0, weights = V3(1, 0, 0), stack = [Int32(0)]
    func far(_ n: Node) -> Double { length_squared(simd_max(simd_max(n.low - p, p - n.high), .zero)) }
    while let i = stack.popLast() {
      let n = nodes[Int(i)]
      if far(n) >= best { continue }
      if n.count > 0 {
        for j in Int(n.start)..<Int(n.start + n.count) {
          let f = Int(order[j]), (w, d) = mesh.nearest(p, f)
          if d < best { (best, found, weights) = (d, f, w) }
        }
      } else {
        let l = i + 1, r = n.start
        if far(nodes[Int(l)]) < far(nodes[Int(r)]) { stack += [r, l] } else { stack += [l, r] }
      }
    }
    return (found, weights)
  }
  /// The first face met from the outside on the way along `d`.
  func first(_ p: V3, _ d: V3) -> (face: Int, weights: V3)? {
    var best = Double.infinity, found: (Int, V3)?, stack = [Int32(0)]
    while let i = stack.popLast() {
      let n = nodes[Int(i)], a = (n.low - p) / d, b = (n.high - p) / d
      var near = -Double.infinity, far = Double.infinity
      for k in 0..<3 {
        if d[k] == 0 { if p[k] < n.low[k] || p[k] > n.high[k] { far = -.infinity } } else {
          near = max(near, min(a[k], b[k]))
          far = min(far, max(a[k], b[k]))
        }
      }
      if near > far || near >= best { continue }
      if n.count == 0 { stack += [i + 1, n.start]; continue }
      for j in Int(n.start)..<Int(n.start + n.count) {
        let f = Int(order[j]), t = mesh.triangles[f], a = mesh.points[Int(t.x)], u = mesh.points[Int(t.y)] - a, v = mesh.points[Int(t.z)] - a
        let c = cross(u, v), s = -dot(d, c)
        if s <= 0 { continue }
        let q = p - a, e = cross(q, d), x = dot(v, e) / s, y = -dot(u, e) / s, z = dot(q, c) / s
        if x < 0 || y < 0 || x + y > 1 || z >= best { continue }
        best = z
        found = (f, V3(1 - x - y, x, y))
      }
    }
    return found
  }
}
