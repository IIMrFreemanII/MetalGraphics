import Foundation
import simd

/// A solid without dents: flat faces around some points, about its own centre of mass.
struct HullShape {
  struct Face {
    var normal: V3
    var offset: Double
    /// Its corners, the way round that has its outside in front.
    var loop: [Int]
  }
  private(set) var points: [V3]
  private(set) var faces: [Face]
  /// The directions of its edges, each once.
  private(set) var edges: [V3]
  /// Every edge: its two corners, and which of `edges` it runs along.
  private(set) var rims: [(a: Int, b: Int, way: Int)]
  /// Where its centre of mass was among the points it was made of, its volume, how it weighs against turning for each kilogram, and how far it reaches.
  let center: V3, volume: Double, inertia: M3, radius: Double

  /// More corners than this are left out: what remains is what lies furthest in as many directions.
  static let most = 64

  init(_ given: [V3], name: String) throws {
    func fail(_ why: String) -> MachineError { MachineError("\(name) \(why)") }
    guard given.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }), !given.isEmpty else { throw fail("has a corner that is not finite, or none.") }
    var low = given[0], high = given[0]
    for p in given { (low, high) = (simd_min(low, p), simd_max(high, p)) }
    let size = simd_reduce_max(high - low), near = 1e-6 * size
    guard size > 1e-6 else { throw fail("is too small to be loose.") }
    var points = [V3]()
    func add(_ p: V3) { if !points.contains(where: { simd_distance($0, p) < near * 10 }) { points.append(p) } }
    if given.count <= Self.most { given.forEach(add) } else {
      // Evenly spread directions, and those along the axes, where flat sides mostly are.
      var ways = [V3]()
      for x in -1...1 { for y in -1...1 { for z in -1...1 where x != 0 || y != 0 || z != 0 { ways.append(V3(Double(x), Double(y), Double(z))) } } }
      let rest = Self.most - ways.count
      for i in 0..<rest {
        let y = 1 - 2 * (Double(i) + 0.5) / Double(rest), r = (1 - y * y).squareRoot(), a = Double(i) * 2.399963229728653
        ways.append(V3(r * cos(a), y, r * sin(a)))
      }
      for w in ways { add(given.max { simd_dot($0, w) < simd_dot($1, w) }!) }
    }
    // Four corners that are not in one plane.
    guard let a = points.indices.max(by: { points[$0].x < points[$1].x }), let b = points.indices.max(by: { simd_distance(points[$0], points[a]) < simd_distance(points[$1], points[a]) })
    else { throw fail("has no size.") }
    let along = points[b] - points[a]
    let c = points.indices.max { simd_length(simd_cross(points[$0] - points[a], along)) < simd_length(simd_cross(points[$1] - points[a], along)) }!
    let up = simd_cross(along, points[c] - points[a])
    let d = points.indices.max { abs(simd_dot(points[$0] - points[a], up)) < abs(simd_dot(points[$1] - points[a], up)) }!
    let high4 = simd_dot(points[d] - points[a], up)
    guard simd_length(up) > near * size, abs(high4) > 1e-4 * size * simd_length(up) else { throw fail("is flat: only what has a volume can be loose.") }
    var sides: [(Int, Int, Int)] = high4 < 0 ? [(a, b, c), (a, c, d), (c, b, d), (b, a, d)] : [(a, c, b), (a, d, c), (c, d, b), (b, d, a)]
    func plane(_ s: (Int, Int, Int)) -> (V3, Double) {
      let n = simd_normalize(simd_cross(points[s.1] - points[s.0], points[s.2] - points[s.0]))
      return (n, simd_dot(n, points[s.0]))
    }
    for i in points.indices where i != a && i != b && i != c && i != d {
      let p = points[i]
      let seen = sides.map { s -> Bool in let (n, o) = plane(s); return simd_dot(n, p) - o > near }
      guard seen.contains(true) else { continue }
      var rim = [(Int, Int)]()
      for (s, v) in zip(sides, seen) where v {
        for e in [(s.0, s.1), (s.1, s.2), (s.2, s.0)] {
          if let k = rim.firstIndex(where: { $0.0 == e.1 && $0.1 == e.0 }) { rim.remove(at: k) } else { rim.append(e) }
        }
      }
      sides = zip(sides, seen).filter { !$0.1 }.map(\.0) + rim.map { ($0.0, $0.1, i) }
    }
    // What lies in one plane is one face.
    var faces = [Face](), kept = [(V3, Double)]()
    for s in sides {
      let (n, o) = plane(s)
      if !n.x.isNaN, !kept.contains(where: { simd_dot($0.0, n) > 1 - 1e-7 && abs($0.1 - o) < near * 20 }) { kept.append((n, o)) }
    }
    for (n, o) in kept {
      let on = points.indices.filter { abs(simd_dot(points[$0], n) - o) < near * 20 }
      guard on.count >= 3 else { continue }
      let middle = on.reduce(V3.zero) { $0 + points[$1] } / Double(on.count), one = simd_normalize(points[on[0]] - middle), two = simd_cross(n, one)
      var loop = on.sorted { atan2(simd_dot(points[$0] - middle, two), simd_dot(points[$0] - middle, one)) < atan2(simd_dot(points[$1] - middle, two), simd_dot(points[$1] - middle, one)) }
      // Those in the middle of a side are no corners.
      loop = loop.indices.filter { k in
        let before = points[loop[(k + loop.count - 1) % loop.count]], here = points[loop[k]], after = points[loop[(k + 1) % loop.count]]
        return simd_dot(simd_cross(here - before, after - here), n) > 1e-7 * simd_length(here - before) * simd_length(after - here)
      }.map { loop[$0] }
      if loop.count >= 3 { faces.append(Face(normal: n, offset: o, loop: loop)) }
    }
    guard faces.count >= 4 else { throw fail("has no volume.") }
    // Only corners stay.
    let used = Set(faces.flatMap(\.loop)).sorted(), place = Dictionary(uniqueKeysWithValues: used.enumerated().map { ($1, $0) })
    points = used.map { points[$0] }
    for i in faces.indices { faces[i].loop = faces[i].loop.map { place[$0]! } }
    var volume = 0.0, first = V3.zero, second = M3(0)
    for f in faces {
      for k in 1..<(f.loop.count - 1) {
        let p = points[f.loop[0]], q = points[f.loop[k]], r = points[f.loop[k + 1]], v = simd_dot(p, simd_cross(q, r)) / 6, sum = p + q + r
        volume += v
        first += sum * (v / 4)
        for w in [p, q, r, sum] { second += M3(w * w.x, w * w.y, w * w.z) * (v / 20) }
      }
    }
    guard volume > 0 else { throw fail("has no volume.") }
    let middle = first / volume
    second = second * (1 / volume) - M3(middle * middle.x, middle * middle.y, middle * middle.z)
    let trace = second[0][0] + second[1][1] + second[2][2]
    inertia = M3(diagonal: V3(repeating: trace)) - second
    self.volume = volume
    center = middle
    points = points.map { $0 - middle }
    for i in faces.indices { faces[i].offset -= simd_dot(faces[i].normal, middle) }
    var rims = [(a: Int, b: Int, way: Int)](), edges = [V3]()
    for f in faces {
      for k in f.loop.indices {
        let a = f.loop[k], b = f.loop[(k + 1) % f.loop.count]
        guard a < b else { continue }
        let w = simd_normalize(points[b] - points[a])
        let way = edges.firstIndex { abs(simd_dot($0, w)) > 1 - 1e-7 } ?? edges.count
        if way == edges.count { edges.append(w) }
        rims.append((a, b, way))
      }
    }
    (self.points, self.faces, self.edges, self.rims) = (points, faces, edges, rims)
    radius = points.map { simd_length($0) }.max()!
  }

  /// Its faces as triangles, for whatever drives over it.
  var triangles: [UInt32] {
    faces.flatMap { f in (1..<(f.loop.count - 1)).flatMap { [UInt32(f.loop[0]), UInt32(f.loop[$0]), UInt32(f.loop[$0 + 1])] } }
  }
  /// A ball as a mesh that a wheel can climb.
  static func ball(_ radius: Double) -> (corners: [V3], indices: [UInt32]) {
    let rows = 8, columns = 16
    var corners = [V3(0, radius, 0)], indices = [UInt32]()
    for i in 1..<rows {
      let a = Double.pi * Double(i) / Double(rows)
      for j in 0..<columns {
        let b = 2 * Double.pi * Double(j) / Double(columns)
        corners.append(V3(sin(a) * sin(b), cos(a), sin(a) * cos(b)) * radius)
      }
    }
    corners.append(V3(0, -radius, 0))
    func at(_ i: Int, _ j: Int) -> UInt32 { UInt32(1 + (i - 1) * columns + j % columns) }
    for j in 0..<columns {
      indices += [0, at(1, j), at(1, j + 1)]
      for i in 1..<(rows - 1) { indices += [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j), at(i + 1, j + 1), at(i, j + 1)] }
      indices += [at(rows - 1, j), UInt32(corners.count - 1), at(rows - 1, j + 1)]
    }
    return (corners, indices)
  }
}
