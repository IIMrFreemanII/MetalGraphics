import simd

/// The hairs that a groom is styled by: a thousand or so, which all others follow.
struct GuideSet: Sendable {
  let roots: HairRoots
  /// The skin as it is now, which has the triangles of the one that the roots were planted on.
  let skin: HairSkin
  let body: HairBody?
  /// Points of each.
  let points: Int
  /// The points of all of them, root first.
  private(set) var places: [SIMD3<Float>]
  let normals: [SIMD3<Float>]
  /// Where a parting combs each of them along the skin; the longer, the more.
  private var ways: [SIMD3<Float>]
  /// How far each is from the parting that it is combed away from.
  private var origins: [Float]
  private(set) var parts = [HairLine]()
  /// On which side of the partings each one is.
  private(set) var sides: [HairSides]
  /// Which of them are one lock, when they came sorted.
  private(set) var locks: HairLocks?
  /// What Tie and Braid nodes have made. What is tied keeps its form: the nodes after them change only what hangs loose.
  private(set) var ties = [GuideTie]()
  /// Which of them has each guide, −1 for none, and which of its points is in the ring, and the first that hangs loose from there or from the end of a braid.
  private var tied: [Int32], knots: [Int32], frees: [Int32]
  var count: Int { roots.count }

  /// They stand straight on the skin, 5 cm long.
  init(_ roots: HairRoots, skin: HairSkin, body: HairBody?, points: Int) {
    (self.roots, self.skin, self.body, self.points) = (roots, skin, body, points)
    let normals = roots.roots.map { skin.normal($0) }
    self.normals = normals
    let starts = roots.roots.map { skin.place($0) }
    places = (0..<roots.count * points).map { starts[$0 / points] + normals[$0 / points] * (0.05 * Float($0 % points) / Float(points - 1)) }
    ways = Array(repeating: .zero, count: roots.count)
    origins = Array(repeating: .infinity, count: roots.count)
    sides = Array(repeating: HairSides(), count: roots.count)
    (tied, knots, frees) = (Array(repeating: -1, count: roots.count), Array(repeating: 0, count: roots.count), Array(repeating: 0, count: roots.count))
  }

  /// They follow ready curves, one for each root: `offsets` has `each` points of every one, seen from its root. Hairs keep to their side of `line`, as with a Part, and to one of the `locks`.
  init(_ roots: HairRoots, skin: HairSkin, body: HairBody?, points: Int, offsets: [SIMD3<Float>], each: Int, parting line: HairLine?, locks: [Int]? = nil) {
    self.init(roots, skin: skin, body: body, points: points)
    self.locks = locks.map { HairLocks($0) }
    reform { i, p in
      let curve = offsets[i * each..<(i + 1) * each], first = curve.startIndex, root = p[0]
      let whole = (first + 1..<curve.endIndex).reduce(Float(0)) { $0 + simd_distance(curve[$1], curve[$1 - 1]) }
      // In even steps along it.
      var at = first, before: Float = 0, piece = simd_distance(curve[at], curve[at + 1])
      for k in 1..<p.count {
        let x = whole * Float(k) / Float(p.count - 1)
        while before + piece < x, at + 2 < curve.endIndex {
          before += piece
          at += 1
          piece = simd_distance(curve[at], curve[at + 1])
        }
        p[k] = root + simd_mix(curve[at], curve[at + 1], SIMD3(repeating: piece > 0 ? min((x - before) / piece, 1) : 0)) - curve[first]
      }
    }
    guard let line else { return }
    parts.append(line)
    for i in 0..<count { sides[i].set(0, line.side(roots.places[i]).side) }
  }

  func guide(_ i: Int) -> ArraySlice<SIMD3<Float>> { places[i * points..<(i + 1) * points] }
  /// The guide of each lock that runs closest to the middle of it.
  func middles(of locks: HairLocks) -> [Int] {
    locks.members.map { all in
      guard all.count > 2 else { return Int(all[0]) }
      let mean = (0..<points).map { k in all.reduce(SIMD3<Float>.zero) { $0 + places[Int($1) * points + k] } / Float(all.count) }
      let far = all.map { i in mean.indices.reduce(Float(0)) { $0 + simd_distance_squared(places[Int(i) * points + $1], mean[$1]) } }
      return Int(all[far.indices.min { far[$0] < far[$1] }!])
    }
  }
  func length(_ i: Int) -> Float { length(i, to: points - 1) }
  private func length(_ i: Int, to last: Int) -> Float { last < 1 ? 0 : (1...last).reduce(0) { $0 + simd_distance(places[i * points + $1], places[i * points + $1 - 1]) } }
  func isTied(_ i: Int) -> Bool { tied[i] >= 0 }
  /// The tie that a guide is in, the point of it that is in the ring, and how long it is up to there and up to where it hangs loose. Nil for one that is not tied.
  func tie(_ i: Int) -> (number: Int, knot: Int, held: Float, free: Float)? {
    tied[i] < 0 ? nil : (Int(tied[i]), Int(knots[i]), length(i, to: Int(knots[i])), length(i, to: Int(frees[i])))
  }
  /// Whether two guides of one tie go the same way around the body to get there.
  func goes(_ a: Int, with b: Int) -> Bool {
    guard tied[a] >= 0, tied[a] == tied[b] else { return true }
    let k = Int(knots[a]) / 2, a = a * points, b = b * points
    return simd_distance(places[a + k], places[b + k]) < 0.01 + 2.5 * simd_distance(places[a], places[b])
  }
  /// Takes note of what a node has tied. Hairs then blend only guides that are in the same tie, and in the same strand of a braid. What stays loose is a lock of its own
  /// wherever it grows: a wisp before one ear has nothing to do with that before the other.
  mutating func tie(_ taken: [Int], _ made: GuideTie, knot: Int, free: Int, strand: (Int) -> Int) {
    var numbers = locks.map { $0.of.map { 4 * Int($0) } } ?? Array(repeating: 0, count: count)
    for (e, i) in taken.enumerated() {
      (tied[i], knots[i], frees[i]) = (Int32(ties.count), Int32(knot), Int32(free))
      numbers[i] += 1 + strand(e)
    }
    let most = (numbers.max() ?? 0) + 4, loose = (0..<count).filter { tied[$0] < 0 }
    for (i, patch) in zip(loose, Self.patches(loose.map { roots.places[$0] }, reach: 3 * (roots.area / Float(max(count, 1))).squareRoot())) { numbers[i] += patch * most }
    ties.append(made)
    locks = HairLocks(numbers)
  }

  /// Which patch each place is in: from one to the next in it is never further than `reach`.
  private static func patches(_ places: [SIMD3<Float>], reach: Float) -> [Int] {
    let cells = places.map { SIMD3<Int32>(($0 / max(reach, 1e-6)).rounded(.down)) }, inside = Dictionary(grouping: places.indices) { cells[$0] }
    var patch = [Int](repeating: -1, count: places.count), number = 0
    for first in places.indices where patch[first] < 0 {
      var open = [first]
      patch[first] = number
      while let i = open.popLast() {
        for k in 0..<27 {
          for j in inside[cells[i] &+ SIMD3(Int32(k % 3) - 1, Int32(k / 3 % 3) - 1, Int32(k / 9) - 1)] ?? [] where patch[j] < 0 && simd_distance(places[i], places[j]) <= reach {
            patch[j] = number
            open.append(j)
          }
        }
      }
      number += 1
    }
    return patch
  }

  /// Gives every guide a new form, but for those that are tied. `body` gets its number and its points, and may change all but the first.
  mutating func reform(_ body: @Sendable (Int, UnsafeMutableBufferPointer<SIMD3<Float>>) -> Void) {
    let points = points, tied = tied
    places.withUnsafeMutableBufferPointer { all in
      let shared = Shared(all)
      everywhere(all.count / points, by: 32) { for i in $0 where tied[i] < 0 { body(i, UnsafeMutableBufferPointer(rebasing: shared.all[i * points..<(i + 1) * points])) } }
    }
  }
  private static func total(_ p: UnsafeMutableBufferPointer<SIMD3<Float>>) -> Float {
    var sum: Float = 0
    for k in 1..<p.count { sum += simd_distance(p[k], p[k - 1]) }
    return sum
  }

  // MARK: the nodes

  mutating func lengthen(to length: Float, spread: Float, seed: UInt32, mask: HairMask) {
    let shares = mask.values(roots)
    reform { i, p in
      let wanted = length * (1 - spread * share(scramble(UInt32(i), seed))) * (shares?[i] ?? 1), now = Self.total(p)
      let scale = now > 0 ? max(wanted, 0.0005) / now : 1, root = p[0]
      for k in 1..<p.count { p[k] = root + scale * (p[k] - root) }
    }
  }

  mutating func part(_ line: HairLine, reach: Float, lean: Float) {
    parts.append(line)
    let number = parts.count - 1
    for i in 0..<count {
      let near = line.side(roots.places[i]), much = 1 - smooth(near.distance / reach)
      if near.distance < reach { sides[i].set(number, near.side) }
      origins[i] = min(origins[i], near.distance)
      let n = normals[i], way = unit(near.way - simd_dot(near.way, n) * n, or: .zero) * much
      ways[i] = simd_length(way) > simd_length(ways[i]) ? way : ways[i]
    }
    // Without a Direction after it a parting leans the hair as it is.
    let ways = ways, normals = normals, tilt = sin(lean), up = cos(lean)
    reform { i, p in
      let much = simd_length(ways[i])
      guard much > 0 else { return }
      let from = unit(p[1] - p[0], or: normals[i]), to = unit(from + much * (up * normals[i] + tilt * ways[i] / much - from), or: from)
      let turn = simd_quatf(from: from, to: to), root = p[0]
      for k in 1..<p.count { p[k] = root + turn.act(p[k] - root) }
    }
  }

  struct Direction: Sendable {
    /// Metres, and radians.
    var lean, fall, coat, bend, whirl, split: Float
    var comb, crown: SIMD3<Float>
  }
  /// Lets the hair leave its crown and its partings, lie down on the body, and fall by its weight along it.
  mutating func direct(_ how: Direction, mask: HairMask) {
    guard count > 0 else { return }
    let shares = mask.values(roots), along = mask.along(points: points), places = places, points = points
    // The middle of the hair, unless a crown is given: the root that is furthest the way that the hair stands on the whole.
    let middle = (0..<count).reduce(SIMD3<Float>.zero) { $0 + places[$1 * points] } / Float(count)
    let up = unit(normals.reduce(.zero, +), or: [0, 1, 0])
    let crown = how.crown == .zero
      ? (0..<count).max { simd_dot(places[$0 * points] - middle, up) < simd_dot(places[$1 * points] - middle, up) }!
      : (0..<count).min { simd_distance(roots.places[$0], how.crown) < simd_distance(roots.places[$1], how.crown) }!
    let pole = places[crown * points], turn = simd_quatf(angle: how.whirl, axis: normals[crown])
    // How far each root is from where the hair is parted: what comes from there lies over what grows further down.
    let from = (0..<count).map { min(origins[$0], simd_distance(places[$0 * points], pole)) }
    let sorted = from.sorted(), whole = max(sorted[min(count - 1, count * 95 / 100)], 0.001)
    // Hair from the front of the head falls before the shoulders, the rest behind them.
    let depths = (0..<count).map { places[$0 * points].z }.sorted(), front = depths[min(count - 1, Int(Float(count) * (1 - min(max(how.split, 0), 1))))]
    let lowest = (0..<count).reduce(Float.infinity) { min($0, places[$1 * points].y) }
    let normals = normals, ways = ways, body = body
    reform { i, p in
      let n = normals[i], root = p[0], length = Self.total(p), much = shares?[i] ?? 1
      guard much > 0, length > 0 else { return }
      func flat(_ v: SIMD3<Float>) -> SIMD3<Float> { v - simd_dot(v, n) * n }
      let away = unit(flat(turn.act(root - pole)), or: unit(flat([0, -1, 0]), or: unit(flat([0, 0, -1]), or: [1, 0, 0])))
      let way = unit(flat(ways[i] + (1 - min(simd_length(ways[i]), 1)) * away + how.comb), or: away)
      var d = cos(how.lean) * n + sin(how.lean) * way, at = root
      let pieces = max(1, Int((length / Float(points - 1) / 0.003).rounded(.up))), step = length / Float((points - 1) * pieces)
      let beside = how.split >= 1 || root.z > front ? Float(1) : -1, cover = max(1 - from[i] / whole, 0.04)
      var x: Float = 0
      for k in 1..<points {
        for _ in 0..<pieces {
          d = unit(d + (how.fall * step / how.bend) * SIMD3(0, -1, 0), or: d)
          at += step * d
          x += step
          guard let body else { continue }
          // It rises off the skin as it goes over hair that grows there, up to where it leaves the scalp.
          let want = 0.0006 * min(x / 0.01, 1) + how.coat * min(x / whole, cover)
          for _ in 0..<2 {
            let near = body.sample(at)
            guard near.distance < want else { break }
            let out = unit(near.way, or: [0, 1, 0])
            at += min(want - near.distance, 1.5 * step) * out
            let into = simd_dot(d, out)
            if into < 0 { d = unit(d - into * out, or: way) }
            if at.y < lowest - 0.03, out.y > 0.2, how.split > 0 || beside < 0 { d = unit(d + SIMD3(0, 0, beside * how.fall * step / 0.03), or: d) }
          }
        }
        p[k] = root + (at - root)
      }
      if much < 1 || along.contains(where: { $0 < 1 }) {
        let old = places[i * points..<(i + 1) * points]
        for k in 1..<points { p[k] = simd_mix(old[old.startIndex + k], p[k], SIMD3(repeating: much * along[k])) }
        Self.settle(p, length)
      }
    }
  }

  mutating func lift(by height: Float, at top: Float, mask: HairMask) {
    let shares = mask.values(roots), along = mask.along(points: points), normals = normals
    reform { i, p in
      let length = Self.total(p)
      var x: Float = 0, last = p[0]
      for k in 1..<p.count {
        x += simd_distance(p[k], last)
        last = p[k]
        // Goes up to 1 at `top` and slowly down again.
        let t = x / max(top, 0.0001)
        p[k] += normals[i] * (height * t * exp(1 - t) * (shares?[i] ?? 1) * along[k])
      }
      Self.settle(p, length)
    }
  }

  /// Turns the ends about themselves, inwards.
  mutating func bend(by angle: Float, from start: Float, mask: HairMask) {
    let shares = mask.values(roots), along = mask.along(points: points), normals = normals
    reform { i, p in
      let old = Array(p), n = p.count
      var out = normals[i]
      for k in 1..<n {
        let piece = old[k] - old[k - 1], t = unit(piece, or: out), s = Float(k) / Float(n - 1)
        out = unit(out - simd_dot(out, t) * t, or: out)
        let much = max(0, (s - start) / max(1 - start, 0.001)) * (shares?[i] ?? 1) * along[k]
        p[k] = p[k - 1] + simd_quatf(angle: -angle * much, axis: unit(simd_cross(t, out), or: [1, 0, 0])).act(piece)
      }
    }
  }

  mutating func soften(_ strength: Float, rounds: Int, around: Float, mask: HairMask) {
    let shares = mask.values(roots), along = mask.along(points: points), points = points, sides = sides, tied = tied
    let lengths = (0..<count).map { length($0) }
    var near = [SIMD4<Int32>]()
    if around > 0 {
      let grid = PlaceGrid(roots.places, cell: (roots.area / Float(max(count, 1))).squareRoot())
      near = (0..<count).map { i in grid.nearest(roots.places[i]) { $0 != i && tied[$0] < 0 && sides[$0].agrees(with: sides[i]) }.0 }
    }
    for _ in 0..<rounds {
      let old = places
      reform { [near] i, p in
        let much = strength * (shares?[i] ?? 1), first = i * points
        for k in 1..<points {
          var to = k + 1 < points ? 0.5 * (old[first + k - 1] + old[first + k + 1]) : old[first + k]
          if around > 0 {
            var sum = SIMD3<Float>.zero, n: Float = 0
            for e in 0..<4 where near[i][e] >= 0 { let j = Int(near[i][e]) * points; sum += old[j + k] - old[j]; n += 1 }
            if n > 0 { to += around * (old[first] + sum / n - to) }
          }
          p[k] = old[first + k] + much * along[k] * (to - old[first + k])
        }
      }
    }
    reform { i, p in Self.settle(p, lengths[i]) }
  }

  /// Keeps every point off the body.
  mutating func keepOut() {
    guard let body else { return }
    reform { _, p in
      let length = Self.total(p)
      for _ in 0..<2 {
        for k in 1..<p.count {
          let near = body.sample(p[k]), want: Float = 0.0006
          if near.distance < want { p[k] += (want - near.distance) * unit(near.way, or: [0, 1, 0]) }
        }
        Self.settle(p, length)
      }
    }
  }

  /// Goes along the points in even steps that make `length`.
  private static func settle(_ p: UnsafeMutableBufferPointer<SIMD3<Float>>, _ length: Float) {
    let old = p.map { SIMD4($0, 0) }
    let made = GroomKernel.settle(old, Array(repeating: length / Float(p.count - 1), count: p.count - 1))
    for k in 1..<p.count { p[k] = SIMD3(made[k].x, made[k].y, made[k].z) }
  }

  /// On which sides of the partings a hair is that grows at a place. `reach` is that of the nearest guide.
  func sides(at p: SIMD3<Float>, beside guide: Int) -> HairSides {
    var sides = HairSides()
    for (i, line) in parts.enumerated() {
      let near = line.side(p)
      // Where the guides around know no side the hair needs none.
      if self.sides[guide].knows(i) || near.distance < 0.02 { sides.set(i, near.side) }
    }
    return sides
  }
}

/// Which of some guides or hairs are one lock.
struct HairLocks: Equatable, Sendable {
  /// The lock of each, from 0 on.
  let of: [UInt32]
  /// Those in each lock.
  let members: [[UInt32]]

  /// Those with the same number are one lock.
  init(_ numbers: [Int]) {
    var known = [Int: UInt32]()
    let of = numbers.map { number -> UInt32 in
      if let lock = known[number] { return lock }
      known[number] = UInt32(known.count)
      return known[number]!
    }
    self.init(of: of, count: known.count)
  }
  init(of: [UInt32], count: Int) {
    var members = [[UInt32]](repeating: [], count: count)
    for (i, lock) in of.enumerated() { members[Int(lock)].append(UInt32(i)) }
    (self.of, self.members) = (of, members)
  }
}

/// On which side of each parting something is, of up to 32.
struct HairSides: Equatable, Sendable {
  var left: UInt32 = 0, right: UInt32 = 0
  mutating func set(_ part: Int, _ side: Float) {
    if side < 0 { left |= 1 << UInt32(part) } else if side > 0 { right |= 1 << UInt32(part) }
  }
  func knows(_ part: Int) -> Bool { (left | right) >> UInt32(part) & 1 != 0 }
  func agrees(with other: HairSides) -> Bool { left & other.right | right & other.left == 0 }
}
