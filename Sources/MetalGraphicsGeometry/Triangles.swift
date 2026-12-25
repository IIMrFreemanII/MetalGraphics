import simd

extension PolyMesh {
  /// A face in triangles, by the numbers of its corners.
  public func triangles(of f: Int) -> [SIMD3<Int>] {
    let range = face(f), a = range.lowerBound
    if range.count == 3 { return [[a, a + 1, a + 2]] }
    let normal = areaVector(f)
    func side(_ i: Int, _ j: Int, _ k: Int) -> Float {
      let p = positions[Int(corners[i])]
      return dot(normal, cross(positions[Int(corners[j])] - p, positions[Int(corners[k])] - p))
    }
    if range.count == 4 {
      // Along the other diagonal only where the first would fold the face over.
      if min(side(a, a + 1, a + 2), side(a, a + 2, a + 3)) < min(0, min(side(a, a + 1, a + 3), side(a + 1, a + 2, a + 3))) {
        return [[a, a + 1, a + 3], [a + 1, a + 2, a + 3]]
      }
      return [[a, a + 1, a + 2], [a, a + 2, a + 3]]
    }
    var rest = Array(range), out = [SIMD3<Int>]()
    // Cuts off one corner after another that has no other in it.
    func ears(_ rest: inout [Int]) -> [SIMD3<Int>] {
      var out = [SIMD3<Int>]()
      while rest.count > 3 {
        let ear = rest.indices.first { i in
          let p = rest[(i + rest.count - 1) % rest.count], c = rest[i], n = rest[(i + 1) % rest.count]
          return side(p, c, n) > 0 && !rest.contains { q in
            q != p && q != c && q != n && side(p, c, q) >= 0 && side(c, n, q) >= 0 && side(n, p, q) >= 0
          }
        } ?? 1
        out.append([rest[(ear + rest.count - 1) % rest.count], rest[ear], rest[(ear + 1) % rest.count]])
        rest.remove(at: ear)
      }
      out.append([rest[0], rest[1], rest[2]])
      return out
    }
    let convex = range.allSatisfy { side($0 == a ? range.upperBound - 1 : $0 - 1, $0, $0 + 1 == range.upperBound ? a : $0 + 1) >= 0 }
    // Large round caps are convex: a strip across them is quick and even.
    if convex {
      var low = 0, high = rest.count - 1
      out.reserveCapacity(rest.count - 2)
      while high - low >= 2 {
        out.append([rest[low], rest[low + 1], rest[high]])
        low += 1
        guard high - low >= 2 else { break }
        out.append([rest[low], rest[high - 1], rest[high]])
        high -= 1
      }
      return out
    }
    out = ears(&rest)
    guard out.contains(where: { side($0.x, $0.y, $0.z) < 0 }) else { return out }
    // It runs over itself somewhere, as along a fold that lies back on itself. Without such needles the rest can be cut cleanly.
    rest = Array(range)
    let whole = length_squared(normal)
    var needles = [SIMD3<Int>]()
    while rest.count > 3 {
      var thin = (size: whole * 0.01, at: -1)
      for i in rest.indices {
        let p = rest[(i + rest.count - 1) % rest.count], c = rest[i], n = rest[(i + 1) % rest.count], size = -side(p, c, n)
        let at = positions[Int(corners[c])]
        if size >= 0, size < thin.size, dot(positions[Int(corners[p])] - at, positions[Int(corners[n])] - at) > 0 { thin = (size, i) }
      }
      guard thin.at >= 0 else { break }
      needles.append([rest[(thin.at + rest.count - 1) % rest.count], rest[thin.at], rest[(thin.at + 1) % rest.count]])
      rest.remove(at: thin.at)
    }
    let other = needles + ears(&rest)
    func folded(_ all: [SIMD3<Int>]) -> Float { all.reduce(0) { $0 - min(0, side($1.x, $1.y, $1.z)) } }
    return folded(other) < folded(out) ? other : out
  }
}
