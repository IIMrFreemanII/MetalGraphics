import simd

/// How a cloth bends, worked out once from how it is made: what each point does to the others around it.
///
/// It bends as a plate: what that costs goes by the square of how bent each triangle is, and that its three folds say. A fold belongs to two triangles; what is whose goes by how the sheet around both is
/// bent. So a sheet that is bent evenly costs the same whichever way it is bent and however its triangles lie, and nothing in it pushes a point to one side.
struct ClothBends {
  /// Where the others that a point has to do with begin, with the end of the last; and there each of them, and by how much it pulls, in N/m.
  private(set) var folds = [0], others = [(point: UInt32, by: Float)]()
  /// Where it was not made flat: the four points of an edge with a triangle on both sides, and by how much each is pushed along the way between those of the two, in N, so that it stays as it was made.
  struct Crease { var who: SIMD4<UInt32>, by: SIMD4<Float> }
  private(set) var creases = [Crease]()
  /// How fast it swings at most, in 1/s.
  private(set) var swing: Float = 0

  private typealias R2 = SIMD2<Float>
  /// Two triangles with an edge: its ends and the corner of each across from it, and how much each of the four has to do with how it is folded, times how long it is; and for the first and the second
  /// triangle three times which it is and which of its sides, from one corner to the next, and whether that goes from the first of the ends to the second.
  private struct Fold {
    var who: SIMD4<UInt32>, by: SIMD4<Float>, sides: (first: Int, second: Int), goes: (first: Bool, second: Bool)
    func side(_ isSecond: Bool) -> (n: Int, k: Int, goes: Bool) { isSecond ? (sides.second / 3, sides.second % 3, goes.second) : (sides.first / 3, sides.first % 3, goes.first) }
  }
  /// A triangle laid out flat. How bent it is, is said by three numbers: along, across, and √2 times both.
  private struct Flat {
    var along = (R2.zero, R2.zero, R2.zero), area: Float = 0, trust: Float = 0
    /// What a sheet that is bent evenly folds each side by, for each m² of the triangle; and what each fold adds to how the sheet is bent that fits all three.
    var takes = simd_float3x3(), fits = simd_float3x3()
    /// The way along a side, and the one from it into the triangle.
    func way(_ k: Int) -> (along: R2, into: R2) { let a = k == 0 ? along.0 : k == 1 ? along.1 : along.2; return (a, [-a.y, a.x]) }
  }
  /// How bent a triangle is, by up to sixteen things.
  private struct Seen {
    var who = SIMD16<Int32>(repeating: -1), by = (SIMD16<Float>.zero, SIMD16<Float>.zero, SIMD16<Float>.zero), count = 0
    mutating func add(_ one: Int32, _ much: R3) {
      var k = 0
      while k < count, who[k] != one { k += 1 }
      if k == count { who[k] = one; count += 1 }
      by.0[k] += much.x
      by.1[k] += much.y
      by.2[k] += much.z
    }
    func times(_ k: Int) -> SIMD16<Float> { by.0[k] * by.0 + by.1[k] * by.1 + by.2[k] * by.2 }
  }
  private static func both(_ a: R2, _ b: R2) -> R3 { R3(a.x * b.x, a.y * b.y, (a.x * b.y + a.y * b.x) * 0.70710678) }

  /// `laid`: the second and third corner of each triangle in its plane, seen from the first. No point that is free swings faster than `most`: triangles that would make one do so get softer.
  init(_ x: [R3], _ t: [SIMD3<Int>], laid: [(b: SIMD2<Float>, c: SIMD2<Float>)], bend: Float, mass: [Float], held: Set<Int>, most: Float) {
    guard bend > 0 else { folds = Array(repeating: 0, count: x.count + 1); return }
    let (all, of) = Self.fold(x, t), flats = Self.lay(all, of, laid)
    let seen = ClothMesh.each(t.count) { Self.see($0, all, of, flats) }
    let plates = ClothMesh.each(t.count) { n in
      var plate = Seen()
      for k in 0..<seen[n].count {
        let f = all[Int(seen[n].who[k])], much = R3(seen[n].by.0[k], seen[n].by.1[k], seen[n].by.2[k])
        for q in 0..<4 { plate.add(Int32(f.who[q]), f.by[q] * much) }
      }
      return plate
    }
    var next = Array(repeating: 0, count: x.count + 1)
    for p in plates { for a in 0..<p.count { next[Int(p.who[a]) + 1] += 1 } }
    for i in x.indices { next[i + 1] += next[i] }
    let starts = next
    var places = Array(repeating: UInt32(0), count: starts[x.count])
    for (n, p) in plates.enumerated() {
      for a in 0..<p.count {
        places[next[Int(p.who[a])]] = UInt32(16 * n + a)
        next[Int(p.who[a])] += 1
      }
    }
    func gathered(_ share: [Float]) -> [(others: [(point: UInt32, by: Float)], own: Float)] {
      ClothMesh.each(x.count) { [places] i in
        var row = [(point: UInt32, by: Float)](), own: Float = 0
        row.reserveCapacity(40)
        for place in places[starts[i]..<starts[i + 1]] {
          let n = Int(place >> 4), p = plates[n], from = bend * flats[n].area * share[n] * p.times(Int(place & 15))
          for b in 0..<p.count {
            let j = UInt32(p.who[b])
            if j == UInt32(i) { own += from[b] } else if let k = row.firstIndex(where: { $0.point == j }) { row[k].by += from[b] } else { row.append((j, from[b])) }
          }
        }
        row.removeAll { abs($0.by) < 1e-6 * own }
        row.sort { $0.point < $1.point }
        return (row, own)
      }
    }
    // First by what all triangles do to a point together, a few times, as that changes with each; and if that is not enough by what each does, which surely is.
    let limit = most * most, free = x.indices.map { mass[$0] > 0 && !held.contains($0) }, tries = 6
    func size(_ row: (others: [(point: UInt32, by: Float)], own: Float)) -> Float { row.others.reduce(abs(row.own)) { $0 + abs($1.by) } }
    var share = Array(repeating: Float(1), count: t.count), rows = gathered(share)
    for k in 0..<tries {
      var over = x.indices.map { free[$0] ? size(rows[$0]) / (limit * mass[$0]) : 0 }
      guard over.contains(where: { $0 > 1 }) else { break }
      if k == tries - 1 {
        over = Array(repeating: 0, count: x.count)
        for (n, p) in plates.enumerated() {
          for a in 0..<p.count where free[Int(p.who[a])] {
            let row = p.times(a)
            over[Int(p.who[a])] += bend * flats[n].area * row.replacing(with: -row, where: row .< 0).sum() / (limit * mass[Int(p.who[a])])
          }
        }
        share = Array(repeating: 1, count: t.count)
      }
      for (n, p) in plates.enumerated() { share[n] /= (0..<p.count).reduce(Float(1)) { max($0, 1.01 * over[Int(p.who[$1])]) } }
      rows = gathered(share)
    }
    others.reserveCapacity(rows.reduce(0) { $0 + $1.others.count })
    for (i, row) in rows.enumerated() {
      others += row.others
      folds.append(others.count)
      if free[i] { swing = max(swing, (size(row) / mass[i]).squareRoot()) }
    }
    crease(x, all, seen, flats.indices.map { bend * flats[$0].area * share[$0] }, flats)
  }

  /// The folds in order of their ends, and for each side of each triangle twice the number of its fold and one more where it is the second of its triangles, or -1.
  private static func fold(_ x: [R3], _ t: [SIMD3<Int>]) -> (all: [Fold], of: [SIMD3<Int32>]) {
    var next = Array(repeating: 0, count: x.count + 1)
    for c in t { for k in 0..<3 { next[min(c[k], c[(k + 1) % 3]) + 1] += 1 } }
    for i in x.indices { next[i + 1] += next[i] }
    let starts = next
    var sides = Array(repeating: SIMD2<Int32>.zero, count: 3 * t.count), all = [Fold](), of = Array(repeating: SIMD3<Int32>(-1, -1, -1), count: t.count)
    for (n, c) in t.enumerated() {
      for k in 0..<3 {
        let i = min(c[k], c[(k + 1) % 3])
        sides[next[i]] = SIMD2(Int32(max(c[k], c[(k + 1) % 3])), Int32(3 * n + k))
        next[i] += 1
      }
    }
    all.reserveCapacity(3 * t.count / 2)
    func cot(_ a: R3, _ b: R3) -> Float { dot(a, b) / max(length(cross(a, b)), 1e-3 * length(a) * length(b)) }
    for i in x.indices {
      let end = starts[i + 1]
      sides[starts[i]..<end].sort { ($0.x, $0.y) < ($1.x, $1.y) }
      var a = starts[i]
      while a < end {
        var b = a + 1
        while b < end, sides[b].x == sides[a].x { b += 1 }
        defer { a = b }
        guard b - a == 2 else { continue }
        let j = Int(sides[a].x), p = Int(sides[a].y), q = Int(sides[a + 1].y), k = t[p / 3][(p % 3 + 2) % 3], l = t[q / 3][(q % 3 + 2) % 3]
        let e0 = x[j] - x[i], e1 = x[k] - x[i], e2 = x[l] - x[i], e3 = x[k] - x[j], e4 = x[l] - x[j]
        let c01 = cot(e0, e1), c02 = cot(e0, e2), c03 = cot(-e0, e3), c04 = cot(-e0, e4)
        of[p / 3][p % 3] = Int32(2 * all.count)
        of[q / 3][q % 3] = Int32(2 * all.count + 1)
        all.append(Fold(who: [UInt32(i), UInt32(j), UInt32(k), UInt32(l)], by: SIMD4(-c03 - c04, -c01 - c02, c01 + c03, c02 + c04), sides: (p, q), goes: (t[p / 3][p % 3] == i, t[q / 3][q % 3] == i)))
      }
    }
    return (all, of)
  }
  private static func lay(_ all: [Fold], _ of: [SIMD3<Int32>], _ laid: [(b: SIMD2<Float>, c: SIMD2<Float>)]) -> [Flat] {
    @Sendable func corner(_ n: Int, _ k: Int) -> R2 { k % 3 == 0 ? .zero : k % 3 == 1 ? laid[n].b : laid[n].c }
    @Sendable func side(_ n: Int, _ k: Int) -> R2 { corner(n, k + 1) - corner(n, k) }
    return ClothMesh.each(of.count) { n in
      var flat = Flat()
      let b = laid[n].b, c = laid[n].c
      flat.area = abs(b.x * c.y - c.x * b.y) / 2
      flat.along = (normalize(side(n, 0)), normalize(side(n, 1)), normalize(side(n, 2)))
      // 1 where all sides are alike, 0.87 for half a square, 0.3 for one that is six times as long as wide: such say little about how what is around them is bent.
      let shape = 6.928 * flat.area / (length_squared(side(n, 0)) + length_squared(side(n, 1)) + length_squared(side(n, 2)))
      flat.trust = simd_smoothstep(0.3, 0.6, shape)
      var into = simd_double3x3(), sees = simd_double3x3(), sum = 0.0
      for k in 0..<3 {
        let way = flat.way(k)
        into[k] = SIMD3<Double>(both(way.into, way.into))
        guard of[n][k] >= 0 else { continue }
        // Seen from the first end of the fold. The sheet goes on flat beside it: the corner across from this side in the other triangle is as far out there.
        let isSecond = of[n][k] & 1 == 1, f = all[Int(of[n][k] >> 1)], here = f.side(isSecond), there = f.side(!isSecond), m = there.n, j = there.k
        let line = side(n, k) * (here.goes ? 1 : -1), own = corner(n, k + 2) - corner(n, here.goes ? k : k + 1), beside = normalize(side(m, j)), far = corner(m, j + 2) - corner(m, there.goes ? j : j + 1)
        let along = dot(far, beside) * (there.goes ? 1 : -1), other = along * normalize(line) - abs(beside.x * far.y - beside.y * far.x) * way.into
        sees[k] = SIMD3<Double>(f.by.y * both(line, line) + (isSecond ? f.by.w : f.by.z) * both(own, own) + (isSecond ? f.by.z : f.by.w) * both(other, other)) / 2
        sum += length_squared(sees[k])
      }
      flat.takes = simd_float3x3(into.transpose.inverse)
      // With fewer than three folds it is bent as little as fits them.
      var all = sees.transpose * sees
      for k in 0..<3 { all[k][k] += of[n][k] < 0 ? 1 : 3e-3 * sum }
      flat.fits = simd_float3x3(sees * all.inverse)
      return flat
    }
  }
  /// How bent a triangle is, by its folds and where it lies beside others that are not its mirror through the middle of their side also by theirs.
  private static func see(_ n: Int, _ all: [Fold], _ of: [SIMD3<Int32>], _ flats: [Flat]) -> Seen {
    var seen = Seen()
    let own = flats[n]
    for k in 0..<3 where of[n][k] >= 0 {
      let g = of[n][k] >> 1, isSecond = of[n][k] & 1 == 1, f = all[Int(g)], (m, j, goes) = f.side(!isSecond), other = flats[m]
      let way = own.way(k), out = other.way(j), along = goes == f.side(isSecond).goes ? out.along : -out.along, across = both(way.into, way.into) / own.area
      /// What is said in the plane of the other triangle, said in that of this one.
      func here(_ by: R3) -> R3 { dot(by, both(along, along)) * both(way.along, way.along) + dot(by, both(out.into, out.into)) * both(way.into, way.into) - 2 * dot(by, both(along, out.into)) * both(way.along, way.into) }
      seen.add(g, 0.5 * across)
      let more = 0.25 * min(own.trust, other.trust) * (own.area * own.takes[k] - other.area * here(other.takes[j]))
      guard length(more) > 1e-3 * own.area else { continue }
      for q in 0..<3 where of[n][q] >= 0 { seen.add(of[n][q] >> 1, dot(more, own.fits[q]) * across) }
      for q in 0..<3 where of[m][q] >= 0 { seen.add(of[m][q] >> 1, dot(more, here(other.fits[q])) * across) }
    }
    return seen
  }

  /// As it was made nothing bends it: so each fold pulls the other way by what all triangles that see it do to it then.
  private mutating func crease(_ x: [R3], _ all: [Fold], _ seen: [Seen], _ stiff: [Float], _ flats: [Flat]) {
    let far = x.reduce(Float(0)) { max($0, simd_reduce_max(simd_abs($1))) }
    let folded = ClothMesh.each(all.count) { n -> (as: R3, way: R3) in
      let f = all[n], p = (x[Int(f.who.x)], x[Int(f.who.y)], x[Int(f.who.z)], x[Int(f.who.w)]), area = flats[f.sides.first / 3].area + flats[f.sides.second / 3].area
      let as_ = f.by.x * p.0 + f.by.y * p.1 + (f.by.z * p.2 + f.by.w * p.3), noise = 4e-7 * far * simd_reduce_add(simd_abs(f.by)), way = Self.between(p.1 - p.0, p.2 - p.0, p.3 - p.0)
      return abs(dot(as_, way)) > max(0.02 * area, noise) ? (as_, way) : (.zero, way)
    }
    guard folded.contains(where: { $0.as != .zero }) else { return }
    var pulls = Array(repeating: Float(0), count: all.count)
    for (n, s) in seen.enumerated() {
      var bent = (R3.zero, R3.zero, R3.zero)
      for k in 0..<s.count {
        let one = folded[Int(s.who[k])].as
        bent.0 += s.by.0[k] * one
        bent.1 += s.by.1[k] * one
        bent.2 += s.by.2[k] * one
      }
      for k in 0..<s.count { pulls[Int(s.who[k])] += stiff[n] * dot(s.by.0[k] * bent.0 + s.by.1[k] * bent.1 + s.by.2[k] * bent.2, folded[Int(s.who[k])].way) }
    }
    creases = all.indices.compactMap { pulls[$0] == 0 ? nil : Crease(who: all[$0].who, by: pulls[$0] * all[$0].by) }
  }
  /// The way between those that two triangles look which have an edge: that, and the corner of either across from it, all from one of its ends. Nothing where the one lies on the other.
  static func between(_ e: R3, _ one: R3, _ other: R3) -> R3 {
    let n = cross(e, one), m = cross(other, e), way = n / max(length(n), 1e-20) + m / max(length(m), 1e-20), size = length(way)
    return size > 0.01 ? way / size : .zero
  }
}
extension simd_float3x3 { fileprivate init(_ m: simd_double3x3) { self.init(columns: (R3(m.columns.0), R3(m.columns.1), R3(m.columns.2))) } }
