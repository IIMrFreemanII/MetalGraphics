import Foundation
import simd

/// Four directions at right angles in every face, as even as they can be, and along the guides where there are any.
///
/// A set of four is the complex number whose angle is four times that of any of them.
struct Directions {
  /// The angle of one of the four in each face.
  var angle: [Double]
  /// How many quarter turns further on that one is across each edge, from left to right.
  var quarters: [Int]
  /// How many quads meet at each point: 4, except at the breaks.
  var valence: [Int]
  var breaks: [Int] { valence.indices.filter { valence[$0] != 4 } }

  init?(_ mesh: TriangleMesh, lines: [GuideLine], rings: [QuadGuides.Rings], edge: Double, ease: Double) {
    let count = mesh.triangles.count, whole = mesh.area.reduce(0, +), size = whole.squareRoot()
    var pull = [C2](repeating: .zero, count: count)
    for line in lines {
      let n = line.points.count, taper = size / 30
      for i in 0..<n {
        let f = Int(line.faces[i]), end = Double(min(i, n - 1 - i)) * line.step
        let weight = line.strength * ease * 120 / size * line.step * (line.closed ? 1 : min(1, end / taper))
        pull[f] += turning(4 * mesh.angle(line.along[i], f)) * weight
      }
    }
    for ring in rings {
      let axis = normalize(ring.axis)
      for f in 0..<count {
        let q = mesh.middle[f] - ring.center, h = dot(q, axis), r = simd_length(q - axis * h)
        guard ring.along.contains(h), ring.radius.contains(r) else { continue }
        let d = cross(axis, q), up = mesh.normal[f], flat = d - up * dot(d, up)
        guard simd_length(flat) > 0.3 * r, dot(up, axis) > -0.2 else { continue }
        pull[f] += turning(4 * mesh.angle(flat, f)) * (ring.strength * ease * 600 / whole * mesh.area[f])
      }
    }
    // How unlike neighbours are: Σ w |z_right − r z_left|², and the guides: Σ p |z − g|².
    let edges = mesh.from.count
    var weight = [Double](repeating: 0, count: edges), diagonal = [Double](repeating: 0, count: count)
    for e in 0..<edges {
      let f = Int(mesh.left[e]), g = Int(mesh.right[e])
      weight[e] = mesh.length[e] / max(distance(mesh.middle[f], mesh.middle[g]), 1e-9 * size)
      diagonal[f] += weight[e]
      diagonal[g] += weight[e]
    }
    var strength = pull.map { simd_length($0) }
    var order: SparseSystem.Order?
    func system(_ time: Double, _ mass: Double) -> SparseSystem? {
      var entries = SparseEntries(count: count, block: 2)
      entries.rows.reserveCapacity(count + edges)
      entries.columns.reserveCapacity(count + edges)
      entries.values.reserveCapacity((count + edges) * 4)
      for f in 0..<count { entries.add(f, f, C2((diagonal[f] + strength[f]) * time + mesh.area[f] * mass, 0)) }
      for e in 0..<edges { entries.add(Int(mesh.right[e]), Int(mesh.left[e]), turning(4 * mesh.turn[e]) * (-weight[e] * time)) }
      return SparseSystem(entries, order: &order)
    }
    var z = [C2](repeating: .zero, count: count)
    func solve(_ system: SparseSystem, _ right: (Int) -> C2) {
      var b = [Double](repeating: 0, count: count * 2)
      for f in 0..<count {
        let v = right(f)
        b[2 * f] = v.x
        b[2 * f + 1] = v.y
      }
      system.solve(&b)
      for f in 0..<count {
        let v = C2(b[2 * f], b[2 * f + 1]), l = simd_length(v)
        z[f] = l > 1e-12 ? v / l : C2(1, 0)
      }
    }
    let guided = strength.contains { $0 > 0 }
    if guided {
      guard let first = system(1, 1e-9 / whole) else { return nil }
      solve(first) { pull[$0] }
    } else {
      // Nothing to follow: any start will do, and evening it out far finds the evenest.
      for f in 0..<count {
        let up = mesh.normal[f], d = abs(up.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0)
        z[f] = turning(4 * mesh.angle(d - up * dot(d, up), f))
      }
    }
    // Then spread and set to length again, over less and less far.
    func spread(_ reaches: [Double]) -> Bool {
      for reach in reaches {
        let time = whole / reach
        guard let spreading = system(time, 1) else { return false }
        for _ in 0..<12 {
          let old = z
          solve(spreading) { pull[$0] * time + old[$0] * mesh.area[$0] }
          if zip(old, z).allSatisfy({ distance_squared($0, $1) < 1e-6 }) { break }
        }
      }
      return true
    }
    guard spread(guided ? [150, 600, 2000] : [10, 60, 300, 2000]) else { return nil }
    (angle, quarters, valence) = Self.read(mesh, z)
    // A three-way point close to a five-way one serves nothing: a guide that has made such a pair, along a jagged edge
    // or against another guide, lets go there.
    var most = Int.max
    for _ in 0..<4 where guided {
      let few = breaks.filter { valence[$0] < 4 }.map { mesh.points[$0] }, many = breaks.filter { valence[$0] > 4 }.map { mesh.points[$0] }
      let close = few.flatMap { p in many.filter { distance($0, p) < 4 * edge }.map { ($0 + p) / 2 } }
      if close.isEmpty || close.count >= most { break }
      most = close.count
      var eased = false
      for f in 0..<count where strength[f] > 0 && close.contains(where: { distance($0, mesh.middle[f]) < 6 * edge }) {
        pull[f] *= 0.1
        strength[f] *= 0.1
        eased = true
      }
      guard eased, spread([600, 2000]) else { break }
      (angle, quarters, valence) = Self.read(mesh, z)
    }
  }

  /// The angles that the numbers stand for, how they go on across the edges, and the points where that does not close.
  private static func read(_ mesh: TriangleMesh, _ z: [C2]) -> ([Double], [Int], [Int]) {
    let angle = z.map { stepped(atan2($0.y, $0.x) / 4, 1 << 20) }
    var quarters = [Int](), twist = [Double](repeating: 2 * .pi, count: mesh.points.count)
    for e in mesh.from.indices {
      let over = angle[Int(mesh.left[e])] + mesh.turn[e] - angle[Int(mesh.right[e])], k = (over / (.pi / 2)).rounded()
      quarters.append(Int(k))
      let rest = k * .pi / 2 - over
      twist[Int(mesh.from[e])] -= rest
      twist[Int(mesh.to[e])] += rest
    }
    for (f, t) in mesh.triangles.enumerated() { for k in 0..<3 { twist[Int(t[k])] -= mesh.corner(f, k) } }
    var valence = twist.map { 4 - Int(($0 / (.pi / 2)).rounded()) }
    for v in valence.indices where mesh.corners(v).isEmpty { valence[v] = 4 }
    return (angle, quarters, valence)
  }
}
