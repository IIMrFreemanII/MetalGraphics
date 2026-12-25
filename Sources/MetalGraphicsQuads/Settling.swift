import Foundation
import simd

/// Evens the quads out along the surface. Points on a guide slide along it.
struct Settling {
  let mesh: TriangleMesh, quads: [SIMD4<Int32>], lines: [GuideLine]
  var points: [V3]
  private var faces: [Int32], weights: [V3]
  /// The guide that holds each point and the nearest of its places, or −1.
  private var held: [Int32], near: [Int32]
  private var beside: [Int32], besideStart: [Int32], round: [Int32], roundStart: [Int32]

  init(_ mesh: TriangleMesh, _ read: ReadQuads, lines: [GuideLine], edge: Double) {
    self.mesh = mesh
    self.lines = lines
    quads = read.quads
    faces = read.faces
    weights = read.points
    points = zip(read.points, read.faces).map { mesh.place(Int($1), $0) }
    let count = points.count
    held = [Int32](repeating: -1, count: count)
    near = held
    // Neighbours along the edges, and the quads round each point.
    var start = [Int32](repeating: 0, count: count + 1)
    for q in quads { for k in 0..<4 { start[Int(q[k]) + 1] += 1 } }
    for i in 0..<count { start[i + 1] += start[i] }
    var fill = start, beside = [Int32](repeating: 0, count: quads.count * 4), round = beside
    for (i, q) in quads.enumerated() {
      for k in 0..<4 {
        let at = Int(fill[Int(q[k])])
        beside[at] = q[(k + 1) & 3]
        round[at] = Int32(i)
        fill[Int(q[k])] += 1
      }
    }
    self.beside = beside
    self.round = round
    besideStart = start
    roundStart = start
    // Which points lie on a guide: looked for in cells of a hash, by the guides' places.
    let on = 0.12 * edge, cell = max(edge, lines.first?.step ?? edge)
    func key(_ p: V3) -> SIMD3<Int32> { SIMD3<Int32>((p / cell).rounded(.down)) }
    var cells = [SIMD3<Int32>: [Int32]]()
    for (i, p) in points.enumerated() { cells[key(p), default: []].append(Int32(i)) }
    var best = [Double](repeating: on * on, count: count)
    for (n, line) in lines.enumerated() {
      for (i, p) in line.points.enumerated() {
        let c = key(p)
        for x in -1...1 { for y in -1...1 { for z in -1...1 {
          for j in cells[c &+ [Int32(x), Int32(y), Int32(z)]] ?? [] where held[Int(j)] < 0 || held[Int(j)] == Int32(n) {
            let d = Self.foot(points[Int(j)], line, i).1
            if d < best[Int(j)] {
              best[Int(j)] = d
              held[Int(j)] = Int32(n)
              near[Int(j)] = Int32(i)
            }
          }
        } } }
      }
    }
  }

  /// The nearest place on the line's two parts next to its place i, and how far it is, squared.
  private static func foot(_ p: V3, _ line: GuideLine, _ i: Int) -> (V3, Double) {
    let n = line.points.count, a = line.points[i]
    var best = a, least = distance_squared(p, a)
    for j in [i - 1, i + 1] where line.closed || (0..<n).contains(j) {
      let b = line.points[(j + n) % n] - a, l = dot(b, b), t = l > 0 ? max(0, min(1, dot(p - a, b) / l)) : 0, q = a + b * t, d = distance_squared(p, q)
      if d < least { (best, least) = (q, d) }
    }
    return (best, least)
  }
  private static func slide(_ p: V3, _ line: GuideLine, _ start: Int) -> (V3, Int) {
    let n = line.points.count
    var i = start
    while true {
      var next = i
      for j in [i - 1, i + 1] where line.closed || (0..<n).contains(j) {
        let j = (j + n) % n
        if distance_squared(p, line.points[j]) < distance_squared(p, line.points[next]) { next = j }
      }
      if next == i { return (foot(p, line, i).0, i) }
      i = next
    }
  }

  /// How good a quad is, 1 for a square: the least sine of its corners, seen from above the surface, or how short its
  /// shortest side is. Below 0 a corner is turned over.
  private func corner(_ q: Int, _ up: V3, _ moved: Int32 = -1, _ to: V3 = .zero) -> Double {
    let t = quads[q]
    var least = 1.0, short = Double.infinity, long = 0.0
    func at(_ i: Int32) -> V3 { i == moved ? to : points[Int(i)] }
    for k in 0..<4 {
      let p = at(t[k]), a = at(t[(k + 1) & 3]) - p, b = at(t[(k + 3) & 3]) - p, l = (length_squared(a) * length_squared(b)).squareRoot()
      least = min(least, l > 0 ? dot(cross(a, b), up) / l : -1)
      short = min(short, length_squared(a))
      long = max(long, length_squared(a))
    }
    return min(least, 1.5 * (short / long).squareRoot())
  }
  /// The surface's normal over a quad.
  private func up(_ q: Int) -> V3 {
    let t = quads[q], n = up(point: Int(t.x)) + up(point: Int(t.y)) + up(point: Int(t.z)) + up(point: Int(t.w)), l = simd_length(n)
    return l > 0.4 ? n / l : up(point: Int(t.x))
  }
  private func up(point i: Int) -> V3 { mesh.upward(Int(faces[i]), weights[i]) }
  private func least(_ i: Int, _ to: V3) -> Double {
    var least = 1.0
    for q in round[Int(roundStart[i])..<Int(roundStart[i + 1])] { least = min(least, corner(Int(q), up(Int(q)), Int32(i), to)) }
    return least
  }
  /// Quads with a corner that opens by more than half a turn, or hardly at all.
  var turned: Int { quads.indices.count { corner($0, up($0)) < 0.02 } }

  mutating func run() {
    let count = points.count
    for _ in 0..<30 {
      let me = self
      points.withUnsafeMutableBufferPointer { p in faces.withUnsafeMutableBufferPointer { f in weights.withUnsafeMutableBufferPointer { b in near.withUnsafeMutableBufferPointer { n in
        nonisolated(unsafe) let p = p, f = f, b = b, n = n
        spread(count) { i in
          // Longer edges pull harder, across the surface only.
          let o = me.points[i], up = me.up(point: i)
          var sum = V3.zero, whole = 0.0
          for j in me.beside[Int(me.besideStart[i])..<Int(me.besideStart[i + 1])] {
            let q = me.points[Int(j)], w = distance(o, q).squareRoot()
            sum += q * w
            whole += w
          }
          guard whole > 0 else { return }
          var d = (sum / whole - o) * 0.5
          d -= up * dot(d, up)
          (p[i], f[i], b[i], n[i]) = me.laid(i, o + d)
        }
      } } } }
    }
    repair()
    for i in points.indices { points[i] = mesh.curved(Int(faces[i]), weights[i]) }
  }
  /// Where a point that is to move lies on its guide and the surface.
  private func laid(_ i: Int, _ p: V3) -> (V3, Int32, V3, Int32) {
    var p = p, n = near[i]
    if held[i] >= 0 {
      let (q, at) = Self.slide(p, lines[Int(held[i])], Int(n))
      p = q
      n = Int32(at)
    }
    let found = mesh.walk(p, from: Int(faces[i]))
    return (mesh.place(found.face, found.weights), Int32(found.face), found.weights, n)
  }

  /// Round quads that evening out has squeezed or turned over, each point goes where its worst corner is best.
  private mutating func repair() {
    for round in 0..<60 {
      var some = Set<Int32>()
      for q in quads.indices where corner(q, up(q)) < 0.35 { for k in 0..<4 { some.insert(quads[q][k]) } }
      if some.isEmpty { return }
      var moved = false
      for i in some.sorted().map({ Int($0) }) {
        let up = up(point: i), o = points[i], own = beside[Int(besideStart[i])..<Int(besideStart[i + 1])]
        // A point that a guide holds in a turned quad is let go.
        if held[i] >= 0, round > 10, least(i, o) < 0.1 { held[i] = -1 }
        let size = own.reduce(0) { $0 + distance(points[Int($1)], o) } / Double(own.count), middle = own.reduce(V3.zero) { $0 + points[Int($1)] } / Double(own.count)
        let side = normalize(cross(up, abs(up.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0))), other = cross(up, side)
        var best = least(i, o) + 1e-4, to: (V3, Int32, V3, Int32)?
        var tries = [middle, (middle + o) / 2]
        for reach in [0.3, 0.1, 0.03] { for k in 0..<8 { let a = Double(k) * .pi / 4; tries.append(o + (side * cos(a) + other * sin(a)) * (reach * size)) } }
        for t in tries {
          let at = laid(i, t), l = least(i, at.0)
          if l > best { (best, to) = (l, at) }
        }
        if let (p, f, w, n) = to {
          points[i] = p
          faces[i] = f
          weights[i] = w
          near[i] = n
          moved = true
        }
      }
      if !moved, round > 10 { return }
    }
  }
}
