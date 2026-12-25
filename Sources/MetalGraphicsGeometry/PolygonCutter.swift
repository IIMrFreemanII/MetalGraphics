import simd

/// Turns an area with holes in it into polygons without: as few as it takes, each touching every point once.
struct PolygonCutter {
  /// The points, seen from the side that is out.
  let at: [Int32: SIMD2<Double>]

  /// `loops` run against the clock around an area and with it around a hole.
  func polygons(_ loops: [[Int32]]) -> [[Int32]] {
    guard loops.count > 1 else { return loops }
    let size = loops.map(area)
    var outer = loops.indices.filter { size[$0] > 0 }.sorted { size[$0] < size[$1] }
    let inner = loops.indices.filter { size[$0] <= 0 }
    guard !inner.isEmpty else { return loops }
    var holes = [Int: [[Int32]]](), out = [[Int32]]()
    for h in inner {
      // The smallest one around it. A hole that is in nothing has no width: it stays what it is.
      if let around = outer.first(where: { size[$0] >= -size[h] && contains(loops[$0], loops[h]) }) {
        holes[around, default: []].append(loops[h])
      } else { out.append(loops[h]) }
    }
    outer.sort()
    for o in outer {
      if let holes = holes[o] { out += merged(triangles(bridged(loops[o], holes))) } else { out.append(loops[o]) }
    }
    return out
  }

  private func area(_ loop: [Int32]) -> Double {
    let first = at[loop[0]]!
    return (1..<loop.count - 1).reduce(0) { $0 + cross(at[loop[$1]]! - first, at[loop[$1 + 1]]! - first).z }
  }
  private func turn(_ a: Int32, _ b: Int32, _ c: Int32) -> Double { cross(at[b]! - at[a]!, at[c]! - at[a]!).z }

  private func contains(_ loop: [Int32], _ hole: [Int32]) -> Bool {
    let own = Set(loop)
    // A point that is not on the loop itself, or the middle of a side when all are.
    let p = hole.first { !own.contains($0) }.map { at[$0]! } ?? (at[hole[0]]! + at[hole[1]]!) / 2
    var inside = false
    for i in loop.indices {
      let a = at[loop[i]]!, b = at[loop[(i + 1) % loop.count]]!
      if (a.y > p.y) != (b.y > p.y), p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) { inside.toggle() }
    }
    return inside
  }

  /// One way around everything: over to each hole, around it and back.
  private func bridged(_ outer: [Int32], _ holes: [[Int32]]) -> [Int32] {
    var ring = outer
    // From the left, so that something already reached can always be seen.
    let order = holes.map { hole in (hole, hole.map { at[$0]!.x }.min()!) }.sorted { $0.1 < $1.1 }.map(\.0)
    for (k, hole) in order.enumerated() {
      let waiting = order[k...]
      func isFree(_ a: Int32, _ b: Int32) -> Bool {
        func crosses(_ loop: [Int32]) -> Bool {
          loop.indices.contains { i in
            let c = loop[i], d = loop[(i + 1) % loop.count]
            if c == a || c == b || d == a || d == b { return false }
            return turn(a, b, c) * turn(a, b, d) <= 0 && turn(c, d, a) * turn(c, d, b) <= 0
          }
        }
        return !crosses(ring) && !waiting.contains(where: crosses)
      }
      /// Whether the way from corner i of the ring to `b` starts into the area.
      func opens(_ i: Int, _ b: Int32) -> Bool {
        let a = ring[(i + ring.count - 1) % ring.count], c = ring[i], n = ring[(i + 1) % ring.count]
        return turn(a, c, n) >= 0 ? turn(c, n, b) >= 0 && turn(a, c, b) >= 0 : turn(c, n, b) >= 0 || turn(a, c, b) >= 0
      }
      var last = (-1.0, -1, -1), found: (Int, Int)?
      for _ in 0..<64 where found == nil {
        var best = (Double.infinity, -1, -1)
        for i in ring.indices {
          let p = at[ring[i]]!
          for j in hole.indices {
            let d = (simd_distance_squared(p, at[hole[j]]!), i, j)
            if d < best, d > last { best = d }
          }
        }
        guard best.1 >= 0 else { break }
        last = best
        let (a, b) = (ring[best.1], hole[best.2])
        if a == b || (opens(best.1, b) && isFree(a, b)) { found = (best.1, best.2) }
      }
      let (i, j) = found ?? (0, 0)
      let around = hole[j...] + hole[..<j]
      var longer = Array(ring[..<i])
      if ring[i] != hole[j] { longer.append(ring[i]) }
      longer += around
      if ring[i] != hole[j] { longer.append(hole[j]) }
      longer += ring[i...]
      ring = longer
    }
    return ring
  }

  /// Ears off the ring, the one with the shortest cut first.
  private func triangles(_ ring: [Int32]) -> [[Int32]] {
    var rest = ring, out = [[Int32]]()
    func ear(_ i: Int) -> Double {
      let a = rest[(i + rest.count - 1) % rest.count], b = rest[i], c = rest[(i + 1) % rest.count]
      guard a != c, turn(a, b, c) > 0 else { return .infinity }
      let p = at[a]!, q = at[b]!, r = at[c]!, low = simd_min(p, simd_min(q, r)), high = simd_max(p, simd_max(q, r))
      for d in rest where d != a && d != b && d != c {
        let s = at[d]!
        if s.x < low.x || s.y < low.y || s.x > high.x || s.y > high.y { continue }
        if turn(a, b, d) >= 0, turn(b, c, d) >= 0, turn(c, a, d) >= 0 { return .infinity }
      }
      return simd_distance_squared(p, r)
    }
    var cost = rest.indices.map(ear), isFresh = true
    while rest.count > 3 {
      var i = cost.indices.min { cost[$0] < cost[$1] }!
      if cost[i] == .infinity {
        if !isFresh {
          cost = rest.indices.map(ear)
          isFresh = true
          continue
        }
        // Nothing is an ear any more, by rounding: the corner that sticks out most goes.
        let n = rest.count
        i = rest.indices.filter { rest[($0 + n - 1) % n] != rest[($0 + 1) % n] }
          .max { turn(rest[($0 + n - 1) % n], rest[$0], rest[($0 + 1) % n]) < turn(rest[($1 + n - 1) % n], rest[$1], rest[($1 + 1) % n]) } ?? 0
      }
      let n = rest.count
      out.append([rest[(i + n - 1) % n], rest[i], rest[(i + 1) % n]])
      rest.remove(at: i)
      cost.remove(at: i)
      isFresh = false
      let next = i % rest.count, before = (i + rest.count - 1) % rest.count
      cost[next] = ear(next)
      cost[before] = ear(before)
    }
    out.append(rest)
    return out
  }

  /// Takes out the cuts that are not needed, the longest first.
  private func merged(_ triangles: [[Int32]]) -> [[Int32]] {
    var rings = triangles, owner = Array(triangles.indices)
    func find(_ i: Int) -> Int {
      var i = i
      while owner[i] != i { i = owner[i] }
      return i
    }
    var side = [SIMD2<Int32>: Int](), cuts = [(Double, Int32, Int32, Int, Int)]()
    for (t, ring) in triangles.enumerated() {
      for k in 0..<3 {
        let a = ring[k], b = ring[(k + 1) % 3]
        if let other = side.removeValue(forKey: [b, a]) { cuts.append((simd_distance_squared(at[a]!, at[b]!), a, b, t, other)) } else { side[[a, b]] = t }
      }
    }
    for (_, a, b, t, other) in cuts.sorted(by: { $0.0 == $1.0 ? ($0.1, $0.2) < ($1.1, $1.2) : $0.0 > $1.0 }) {
      let i = find(t), j = find(other)
      guard i != j else { continue }
      let one = rings[i], two = rings[j], own = Set(one)
      guard two.count(where: own.contains) == 2, let p = one.firstIndex(of: b), one[(p + one.count - 1) % one.count] == a,
            let q = two.firstIndex(of: a), two[(q + two.count - 1) % two.count] == b else { continue }
      // Around the first from b to a, then around the second between a and b.
      rings[i] = Array(one[p...] + one[..<p]) + (two[q...] + two[..<q]).dropFirst().dropLast()
      owner[j] = i
    }
    return rings.indices.filter { owner[$0] == $0 }.map { rings[$0] }
  }
}
