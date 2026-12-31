import simd

/// A surface cut into patches of up to 16 triangles that hang together, with up to 32 edges and 18 points: what lies near each other in a cloth is looked for patch by patch, and then within these.
/// Its triangles, points and edges get new numbers, patch by patch.
struct ClothPatches {
  /// As the shaders have it: where its triangles, points and edges begin; how many of each, 8 bits for each, and above that whether it may be flat; and up to 12 patches after it that share a point with it.
  struct Patch {
    var tri, point, edge, counts: UInt32
    var near: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32)
  }
  static let triangles = 16, edges = 32, corners = 18, near = 12, none = UInt32.max

  /// Which triangle and which point of the surface each one is. Points of no triangle come last.
  private(set) var tris = [Int](), points = [Int]()
  private(set) var list = [Patch]()
  /// All points of each patch, `corners` numbers for each, those that others have first included.
  private(set) var corners = [UInt32]()
  private(set) var edges = [SIMD2<UInt32>]()
  /// The triangles by the new numbers of their points.
  private(set) var corner = [SIMD3<UInt32>]()
  /// The new number of each point of the surface.
  private(set) var number: [UInt32]

  /// A side of a triangle, from its corner `k` on, by its two points, the lower one first.
  private struct Side { var i, j, t: UInt32, k: Int }

  init(_ x: [R3], _ t: [SIMD3<UInt32>]) {
    number = Array(repeating: Self.none, count: x.count)
    let (across, isOdd) = Self.neighbours(t, points: x.count), firsts = grow(x, t, across)
    var seen = Array(repeating: SIMD3<Int32>(repeating: -1), count: t.count), patches = Array(repeating: [UInt32](), count: x.count), own = [UInt32]()
    // Points and edges belong to the first patch that has them.
    for p in 0..<firsts.count - 1 {
      let mine = firsts[p]..<firsts[p + 1], point = points.count, edge = edges.count
      own.removeAll(keepingCapacity: true)
      for n in tris[mine] {
        for k in 0..<3 {
          let i = t[n][k]
          if number[Int(i)] == Self.none {
            number[Int(i)] = UInt32(points.count)
            points.append(Int(i))
          }
          if !own.contains(i) {
            own.append(i)
            patches[Int(i)].append(UInt32(p))
          }
        }
      }
      for n in tris[mine] {
        for k in 0..<3 where seen[n][k] < 0 {
          let a = t[n][k], b = t[n][(k + 1) % 3]
          seen[n][k] = Int32(edges.count)
          if across[n][k] >= 0 {
            let o = Int(across[n][k])
            for m in 0..<3 where across[o][m] == Int32(n) {
              let c = t[o][m], d = t[o][(m + 1) % 3]
              if (c == a && d == b) || (c == b && d == a) { seen[o][m] = Int32(edges.count) }
            }
          }
          edges.append(SIMD2(a, b))
        }
      }
      let counts = UInt32(mine.count) | UInt32(points.count - point) << 8 | UInt32(edges.count - edge) << 16 | (tris[mine].contains { isOdd[$0] } ? 0 : 1 << 24)
      list.append(Patch(tri: UInt32(mine.lowerBound), point: UInt32(point), edge: UInt32(edge), counts: counts, near: (.max, .max, .max, .max, .max, .max, .max, .max, .max, .max, .max, .max)))
      corners += own + Array(repeating: Self.none, count: Self.corners - own.count)
    }
    for p in list.indices {
      var all = [UInt32]()
      for i in corners[Self.corners * p..<Self.corners * (p + 1)] where i != Self.none { for o in patches[Int(i)] where o > UInt32(p) && !all.contains(o) { all.append(o) } }
      all.sort()
      withUnsafeMutableBytes(of: &list[p].near) { for (k, o) in all.prefix(Self.near).enumerated() { $0.storeBytes(of: o, toByteOffset: 4 * k, as: UInt32.self) } }
    }
    for i in x.indices where number[i] == Self.none {
      number[i] = UInt32(points.count)
      points.append(i)
    }
    for e in edges.indices { edges[e] = SIMD2(number[Int(edges[e].x)], number[Int(edges[e].y)]) }
    for i in corners.indices where corners[i] != Self.none { corners[i] = number[Int(corners[i])] }
    corner = tris.map { SIMD3(number[Int(t[$0].x)], number[Int(t[$0].y)], number[Int(t[$0].z)]) }
  }

  /// The triangle beyond each side of each triangle, or −1, and whether a triangle is at a place that no flat cloth has: where more than two share an edge, or two parts only share a point.
  private static func neighbours(_ t: [SIMD3<UInt32>], points: Int) -> (across: [SIMD3<Int32>], isOdd: [Bool]) {
    var sides = [Side]()
    sides.reserveCapacity(3 * t.count)
    for (n, c) in t.enumerated() { for k in 0..<3 { sides.append(Side(i: min(c[k], c[(k + 1) % 3]), j: max(c[k], c[(k + 1) % 3]), t: UInt32(n), k: k)) } }
    sides.sort { ($0.i, $0.j, $0.t) < ($1.i, $1.j, $1.t) }
    var across = Array(repeating: SIMD3<Int32>(repeating: -1), count: t.count), isOdd = Array(repeating: false, count: t.count), inner = Array(repeating: 0, count: points), used = inner
    var a = 0
    while a < sides.count {
      var b = a + 1
      while b < sides.count, sides[b].i == sides[a].i, sides[b].j == sides[a].j { b += 1 }
      if b - a == 2 {
        let (p, q) = (sides[a], sides[a + 1])
        across[Int(p.t)][p.k] = Int32(q.t)
        across[Int(q.t)][q.k] = Int32(p.t)
        inner[Int(p.i)] += 1
        inner[Int(p.j)] += 1
      } else if b - a > 2 { for s in sides[a..<b] { isOdd[Int(s.t)] = true } }
      a = b
    }
    for c in t { for k in 0..<3 { used[Int(c[k])] += 1 } }
    for (n, c) in t.enumerated() { for k in 0..<3 where inner[Int(c[k])] < used[Int(c[k])] - 1 { isOdd[n] = true } }
    return (across, isOdd)
  }

  /// Each patch grows from a triangle by the one that shares most sides with it, and of those the nearest to its middle. Fills `tris`, and says where each patch begins, with the end of the last.
  private mutating func grow(_ x: [R3], _ t: [SIMD3<UInt32>], _ across: [SIMD3<Int32>]) -> [Int] {
    let middles = t.map { (x[Int($0.x)] + x[Int($0.y)] + x[Int($0.z)]) / 3 }
    var owner = Array(repeating: Int32(-1), count: t.count), waiting = [Int](), head = 0, next = 0, firsts = [Int]()
    func beside(_ n: Int, _ id: Int32) -> Int { (0..<3).reduce(0) { let o = across[n][$1]; return $0 + (o >= 0 && owner[Int(o)] == id ? 1 : 0) } }
    while true {
      var seed = -1
      while seed < 0, head < waiting.count {
        if owner[waiting[head]] < 0 { seed = waiting[head] }
        head += 1
      }
      if seed < 0 {
        while next < t.count, owner[next] >= 0 { next += 1 }
        guard next < t.count else { break }
        seed = next
      }
      let id = Int32(firsts.count)
      firsts.append(tris.count)
      var sum = R3.zero, count = 0, lines = 0, rim = [seed]
      while count < Self.triangles, !rim.isEmpty {
        var best = 0, most = -1, near = Float.infinity
        for (at, n) in rim.enumerated() {
          // One that would be left alone comes first.
          let many = beside(n, id) + (beside(n, -1) == 0 ? 2 : 0), far = count == 0 ? 0 : distance(middles[n], sum / Float(count))
          if many > most || (many == most && far < near) { (best, most, near) = (at, many, far) }
        }
        let n = rim.remove(at: best), more = 3 - beside(n, id)
        guard lines + more <= Self.edges else { waiting.append(n); continue }
        lines += more
        owner[n] = id
        tris.append(n)
        sum += middles[n]
        count += 1
        for k in 0..<3 where across[n][k] >= 0 && owner[Int(across[n][k])] < 0 && !rim.contains(Int(across[n][k])) { rim.append(Int(across[n][k])) }
      }
      waiting += rim.map { (beside($0, -1), $0) }.sorted { $0 < $1 }.map(\.1)
    }
    return firsts + [tris.count]
  }
}
