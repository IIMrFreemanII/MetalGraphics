import simd

/// How a Tie or a Braid gathers hair and what it makes of it, in metres.
struct HairGather: Sendable {
  /// The width of the hair where it is held together. Of a braid: at its beginning.
  var width: Float = 0.024
  /// How long the hair is from there on. 0 keeps each at its own length. Of a braid: what hangs loose under its end.
  var tail: Float = 0
  /// By how much of its longer way over the head hair from further away ends higher.
  var uneven: Float = 0
  /// How wide it gets, by which part thinner it is at the end, and by which part less deep than wide.
  var full: Float = 0.07, taper: Float = 0.6, flat: Float = 0
  /// How thick it lies on the head where it comes together, and how far it stands off the head on its way there.
  var coat: Float = 0.005, lift: Float = 0.01
  /// How long it goes on the way that it was styled before it turns to where it is held.
  var sweep: Float = 0
  /// The radius that it turns down with.
  var bend: Float = 0.05
  /// The band around it: its loops, how thick each is, and its colour.
  var loops = 3, band: Float = 0.0032, color: SIMD3<Float> = [0.05, 0.04, 0.04]
  /// Whether it keeps its form against the head.
  var isFixed = false
  var seed: UInt32 = 1
  /// For a braid.
  var weave: Weave?
  /// Half of how wide and how thick the hair is where it is held: a braid begins flat.
  var ring: SIMD2<Float> { weave == nil ? [0.5 * width, 0.5 * width] : [0.46 * width, 0.25 * width] }
  struct Weave: Sendable {
    /// From where it is held to the band at its end.
    var length: Float = 0.3
    /// 0...1: strands that go across more steeply.
    var tight: Float = 0.5
  }
}

/// A Tie or a Braid on hair that is styled.
struct GuideTie: Sendable {
  let how: HairGather
  /// The place of the skin that it sits on, and goes with.
  let hold: HairRoot
  /// The line in the middle of the hair from there on, and half of how thick the hair is around it: a braid is moved as this one thick hair.
  let middle: [SIMD3<Float>], radius: Float
  /// The loops of the band, as strands.
  let band: [[SIMD4<Float>]]
}

/// How high hair lies on a head: the tips of guides that stand on it, one beside the other, are places on the surface of the hair. Hair that is gathered fills the room
/// under them.
struct HairShape: Sendable {
  private let grid: PlaceGrid
  /// How far the hair has come that passes under each place, at most: that lies on top.
  private var most: [Float]

  init(_ guides: GuideSet) { self.init((1...guides.count).map { guides.places[$0 * guides.points - 1] }) }
  init(_ places: [SIMD3<Float>]) { (grid, most) = (PlaceGrid(places, cell: 0.01), [Float](repeating: 1, count: places.count)) }

  /// How far the surface is above a place, how far the hair has come that lies there, and how much of this holds: nothing does beside the shape.
  func above(_ p: SIMD3<Float>, _ up: SIMD3<Float>) -> (height: Float, most: Float, share: Float) {
    let near = grid.nearest(p, 4).0
    var sum = SIMD3<Float>.zero, closest = Float.infinity
    for e in 0..<4 where near[e] >= 0 {
      let i = Int(near[e]), v = grid.places[i] - p, high = simd_dot(v, up), side = max(simd_length_squared(v) - high * high, 0), w = 1 / (side + 9e-6)
      sum += w * SIMD3(high, most[i], 1)
      closest = min(closest, side)
    }
    return sum.z > 0 ? (sum.x / sum.z, sum.y / sum.z, 1 - smooth((closest.squareRoot() - 0.008) / 0.012)) : (0, 1, 0)
  }

  /// The shape with what these routes, each with how far its hair has come, say about who lies on top.
  fileprivate func passed(by routes: [GuideSet.Route], _ shares: [Float]) -> HairShape {
    var found = [Float](repeating: 0, count: most.count), next = self
    for (route, share) in zip(routes, shares) { for p in route.places { let i = Int(grid.nearest(p, 1).0.x); if i >= 0 { found[i] = max(found[i], share) } } }
    for i in most.indices {
      var sum: Float = 0, count: Float = 0
      grid.each(near: grid.places[i], within: 0.012) { j, _ in if found[j] > 0 { sum += found[j]; count += 1 } }
      next.most[i] = count > 0 ? sum / count : 1
    }
    return next
  }
}

/// Which way hair goes from where it is held, with what is across it and away from the body.
private struct TailLine: Sendable {
  /// Every so many metres.
  static let step: Float = 0.0025
  var places = [SIMD3<Float>](), ways = [SIMD3<Float>](), across = [SIMD3<Float>](), out = [SIMD3<Float>]()
  func at(_ s: Float) -> (place: SIMD3<Float>, way: SIMD3<Float>, across: SIMD3<Float>, out: SIMD3<Float>) {
    let x = min(max(s / Self.step, 0), Float(places.count - 1)), i = min(Int(x), places.count - 2), f = SIMD3(repeating: x - Float(i))
    return (simd_mix(places[i], places[i + 1], f), unit(simd_mix(ways[i], ways[i + 1], f), or: ways[i]), unit(simd_mix(across[i], across[i + 1], f), or: across[i]),
            unit(simd_mix(out[i], out[i + 1], f), or: out[i]))
  }
  /// How it bends at each place: towards the inside, by one over the radius. Before and after a bend too, so that hair closes up bit by bit, but not in the ring.
  func turns() -> [SIMD3<Float>] {
    let far = 0.006 as Float, reach = 16
    let own = places.indices.map { k in (at(Float(k) * Self.step + far).way - at(Float(k) * Self.step - far).way) / (2 * far) }
    return own.indices.map { k in
      let s = Float(k) * Self.step
      var most = smooth(s / 0.005) * own[k]
      for j in max(k - reach, 0)...min(k + reach, own.count - 1) {
        let near = smooth(s / 0.03) * exp(-abs(Float(j - k)) * Self.step / 0.012) * own[j]
        if simd_length_squared(near) > simd_length_squared(most) { most = near }
      }
      return most
    }
  }
}

/// On the inside of a bend hair lies closer together, or it would fold there. `turn` is how its middle bends, and `to` which way it is off that.
private func packed(_ far: Float, _ to: SIMD3<Float>, _ turn: SIMD3<Float>) -> SIMD3<Float> { far / (1 + max(far * simd_dot(turn, to), 0)) * to }

extension GuideSet {
  /// Leads the guides of a mask along the skin to the first point of `path`, through a ring there, and on: as a tail, or woven into a braid. Those that are tied
  /// already stay as they are. `path` goes on where the hair does; after its end the hair falls. Under a shape the hair on the head lies as high as that says.
  mutating func gather(along path: [SIMD3<Float>], at hold: HairRoot, _ how: HairGather, under shape: HairShape? = nil, mask: HairMask) {
    let shares = mask.values(roots), taken = (0..<count).filter { !isTied($0) && (shares?[$0] ?? 1) >= 0.5 }, points = points
    guard taken.count >= 6, path.count >= 2 else { return }
    let foot = skin.place(hold), usual = skin.normal(hold), n = unit(near(foot + 0.01 * usual).way, or: usual)
    // Which way the hair leaves: that of the first centimetre of the path.
    let way = unit(path[path.dropFirst().firstIndex { simd_distance($0, path[0]) > 0.01 } ?? path.count - 1] - path[0], or: n)
    let ring = how.ring, flat = n - simd_dot(n, way) * way
    let out = simd_length(flat) > 0.05 ? simd_normalize(flat) : HairFrame.start(way).y, across = simd_cross(way, out)
    // It has room for the hair between it and the skin.
    var middle = path[0]
    let room = ring.y * simd_length(flat) + 0.002 + 0.5 * how.coat, now = near(middle)
    if now.distance < room { middle += (room - now.distance) * n }

    // Over the skin to where the ring begins, each as high as the hair that it comes to lie on there.
    let before = places, furthest = max(taken.reduce(0) { max($0, simd_distance(before[$1 * points], foot)) }, 0.001), stop = 1.2 * ring.x + 0.012, normals = normals, set = self
    let apart = taken.map { simd_distance(before[$0 * points], foot) / furthest }
    func lead(_ shape: HairShape?) -> [Route] {
      filled(taken.count, Route(), by: 8) { [taken] range, all in
        for e in range { let i = taken[e]; all[e] = set.route(Array(before[i * points..<(i + 1) * points]), normals[i], to: foot, within: stop, how, share: apart[e], under: shape) }
      }
    }
    // Who lies on top is known when all have been led once.
    let routes = lead(shape.map { $0.passed(by: lead($0), apart) })
    let longest = max(routes.reduce(0) { max($0, $1.length) }, 0.001)
    // What comes from further away lies over the rest. So it is on the outside where all of it turns into the ring, or on top where it goes straight on.
    let seen = routes.map { route -> SIMD2<Float> in
      let off = route.places.last! - foot, side = unit(off - simd_dot(off, n) * n, or: .zero)
      let w = route.length * (side + 0.5 * n)
      return [simd_dot(w, across), simd_dot(w, out)]
    }
    let disc = Self.disc(seen)

    // From there on.
    let line: TailLine, woven: Woven?, end: Float
    var lengths = [Float]()
    if let weave = how.weave {
      end = weave.length + how.tail
      line = tail(from: middle, way, across, along: path, end, bend: how.bend) { 0.31 * how.width * (1 - how.taper * min($0 / weave.length, 1)) + 0.002 }
      woven = Woven(line, how, weave, disc)
    } else {
      let least = routes.reduce(Float.infinity) { min($0, $1.length) }
      lengths = zip(taken, routes).map { i, route in max(how.tail > 0 ? how.tail - how.uneven * (route.length - least) : length(i) - route.length, 0.02) }
      end = lengths.max()!
      line = tail(from: middle, way, across, along: path, end, bend: how.bend) { 0.9 * how.half($0 / end).y + 0.002 }
      woven = nil
    }

    // All guides have the same points on the head, in the braid and in what hangs loose, or hairs between them would blend one with the other.
    let arrive = routes.reduce(0) { $0 + $1.length } / Float(routes.count) + 0.02
    let parts = woven.map { [arrive, 1.6 * $0.length, how.tail] } ?? [arrive, lengths.reduce(0, +) / Float(lengths.count), 0], whole = parts.reduce(0, +)
    let turns = woven == nil ? line.turns() : []
    let last = points - 1, knot = min(max(Int((parts[0] / whole * Float(last)).rounded()), 3), last - 3)
    let free = woven == nil ? knot : min(max(knot + Int((parts[1] / whole * Float(last)).rounded()), knot + 2), last - 1)
    var number = [Int32](repeating: -1, count: count)
    for (e, i) in taken.enumerated() { number[i] = Int32(e) }
    reform { [number, lengths, middle] i, p in
      let e = Int(number[i])
      guard e >= 0 else { return }
      let route = routes[e], q = disc[e], share = route.length / longest
      let start = set.head(route, share, how, to: middle + ring.x * q.x * across + ring.y * q.y * out, way, knot)
      for k in 1...knot { p[k] = start[k] }
      for k in knot + 1...last {
        if let woven {
          p[k] = k <= free ? woven.place(e, Float(k - knot) / Float(free - knot)) : woven.loose(e, Float(k - free) / Float(last - free))
        } else {
          let t = Float(k - knot) / Float(last - knot), s = t * lengths[e], at = line.at(s), turn = turns[min(Int((s / TailLine.step).rounded()), turns.count - 1)], half = how.half(s / end)
          p[k] = at.place + packed(half.x * q.x, at.across, turn) + packed(half.y * q.y, at.out, turn)
        }
      }
      for _ in 0..<2 {
        for k in 1...last {
          let near = set.near(p[k]), want: Float = 0.0006
          if near.distance < want { p[k] += (want - near.distance) * unit(near.way, or: [0, 1, 0]) }
        }
      }
    }
    let rounds = Int((end / TailLine.step).rounded(.up)), rod = woven == nil ? [] : (0...rounds).map { line.at(min(Float($0) * TailLine.step, end)).place }
    let band = woven.map { how.loops(around: line.at($0.length), $0.end) } ?? how.loops(around: (middle, way, across, out), ring.x)
    tie(taken, GuideTie(how: how, hold: hold, middle: rod, radius: woven == nil ? 0 : 0.31 * how.width * (1 - 0.5 * how.taper), band: band), knot: knot, free: free) { woven?.strand[$0] ?? 0 }
  }

  /// How far a place is off the skin, and the way out.
  private func near(_ p: SIMD3<Float>) -> (distance: Float, way: SIMD3<Float>) {
    if let body { return body.sample(p) }
    let root = skin.nearest(p), n = skin.normal(root), off = p - skin.place(root)
    return (simd_dot(off, n), n)
  }

  /// A way over the skin, in short steps, and which way is out from there.
  struct Route: Sendable { var places = [SIMD3<Float>](), normals = [SIMD3<Float>](), length: Float = 0 }

  private func route(_ guide: [SIMD3<Float>], _ normal: SIMD3<Float>, to foot: SIMD3<Float>, within stop: Float, _ how: HairGather, share: Float, under shape: HairShape?) -> Route {
    let root = guide[0], step: Float = 0.003, start = simd_distance(root, foot), sweep = min(how.sweep, 0.7 * start), most = Int((4 * start + 0.1) / step)
    var made = Route(places: [root], normals: [normal]), at = root, x: Float = 0, piece = 0, passed: Float = 0
    while simd_distance(at, foot) > stop, made.places.count < most {
      let up = unit(near(at).way, or: normal)
      func flat(_ v: SIMD3<Float>) -> SIMD3<Float> { v - simd_dot(v, up) * up }
      let to = unit(flat(foot - at), or: unit(foot - at, or: normal))
      var d = to
      if x < sweep {
        while piece + 2 < guide.count, passed + simd_distance(guide[piece + 1], guide[piece]) < x { passed += simd_distance(guide[piece + 1], guide[piece]); piece += 1 }
        let own = unit(flat(guide[piece + 1] - guide[piece]), or: to)
        d = unit(own + smooth(x / sweep) * (to - own), or: to)
      }
      at += step * d
      // Up to its height at once, and down to that slowly: over a fold, not into it.
      let hit = near(at)
      var thick = share * how.coat
      if let above = shape?.above(at, unit(hit.way, or: up)) {
        thick = simd_mix(thick, max(hit.distance + above.height - 0.0006, 0) * min(share / max(above.most, 0.001), 1), above.share)
      }
      let off = 0.0006 + thick * smooth((x + step) / 0.03) - hit.distance
      at += max(off, -0.3 * step) * unit(hit.way, or: up)
      x += step
      made.places.append(at)
      made.normals.append(unit(near(at).way, or: up))
    }
    made.length = x + simd_distance(at, foot)
    return made
  }

  /// The points of a guide from its root to its place in the ring, in even steps.
  private func head(_ route: Route, _ share: Float, _ how: HairGather, to end: SIMD3<Float>, _ way: SIMD3<Float>, _ pieces: Int) -> [SIMD3<Float>] {
    var line = [route.places[0]]
    for k in 1..<route.places.count {
      let x = 0.003 * Float(k), t = x / route.length
      line.append(route.places[k] + share * how.lift * 6.75 * t * (1 - t) * (1 - t) * route.normals[k])
    }
    let from = line.last!, far = simd_distance(from, end)
    let go = line.count > 2 ? unit(from - line[line.count - 3], or: way) : unit(0.7 * route.normals[0] + unit(end - from, or: way), or: way)
    // A soft turn into the ring.
    let steps = max(4, Int(far / 0.003))
    for k in 1...steps {
      let t = Float(k) / Float(steps), a = t * t * (3 - 2 * t), b = t * (1 - t) * (1 - t), c = -t * t * (1 - t)
      line.append(from + a * (end - from) + far * (b * go + c * way))
    }
    // Drawn tight, as a comb leaves it: over an ear, not into its folds. It goes on straight behind the ring, so that it does not turn a corner there.
    let ring = line.count - 1
    for k in 1...6 { line.append(end + 0.003 * Float(k) * way) }
    for _ in 0..<40 {
      // Every second one swells what the one before has shrunk: wiggles go, and the long arc over the head keeps its height.
      for much in [Float(0.5), -0.53] {
        let old = line
        for k in 1..<line.count - 1 where k != ring {
          let far = min(k, line.count - 1 - k, 2)
          line[k] = old[k] + much * (0.5 * (old[k - far] + old[k + far]) - old[k])
        }
      }
      for k in 1..<ring {
        let hit = near(line[k])
        if hit.distance < 0.0006 { line[k] += (0.0006 - hit.distance) * unit(hit.way, or: way) }
      }
    }
    return Self.even(Array(line[...ring]), pieces)
  }

  /// A line in even steps, from its first place to its last.
  static func even(_ line: [SIMD3<Float>], _ pieces: Int) -> [SIMD3<Float>] {
    var ends = [Float(0)]
    for k in 1..<line.count { ends.append(ends[k - 1] + simd_distance(line[k], line[k - 1])) }
    var at = 0
    return (0...pieces).map { k in
      if k == 0 { return line[0] }
      if k == pieces { return line.last! }
      let x = ends.last! * Float(k) / Float(pieces)
      while at + 2 < line.count, ends[at + 1] < x { at += 1 }
      let l = ends[at + 1] - ends[at]
      return simd_mix(line[at], line[at + 1], SIMD3(repeating: l > 0 ? (x - ends[at]) / l : 0))
    }
  }

  /// The line in the middle of what hangs from a ring: along the path, then down, and as far off the body as `room` says.
  private func tail(from middle: SIMD3<Float>, _ way: SIMD3<Float>, _ across: SIMD3<Float>, along path: [SIMD3<Float>], _ length: Float, bend: Float,
                    room: (Float) -> Float) -> TailLine {
    let step = TailLine.step, lead = zip(path, path.dropFirst()).reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }
    let own = Self.even(path, max(1, Int((lead / step).rounded()))), first = near(middle).distance
    var line = TailLine(), at = middle, d = way, side = across, x: Float = 0
    func add() {
      side = unit(side - simd_dot(side, d) * d, or: HairFrame.start(d).y)
      line.places.append(at); line.ways.append(d); line.across.append(side); line.out.append(simd_cross(side, d))
    }
    add()
    while x < length + step {
      let k = line.places.count
      // As the path goes, for as long as it does.
      if k < own.count { d = unit(own[k] - own[k - 1], or: d) } else { d = unit(d + step / max(bend, 0.55 * room(x)) * SIMD3(0, -1, 0), or: d) }
      at += step * d
      x += step
      let want = min(room(x), first + 0.7 * x)
      for _ in 0..<2 {
        let hit = near(at)
        guard hit.distance < want else { break }
        let out = unit(hit.way, or: [0, 1, 0])
        at += min(want - hit.distance, 1.5 * step) * out
        let into = simd_dot(d, out)
        if into < 0 { d = unit(d - into * out, or: way) }
      }
      add()
    }
    // Thick hair does not follow every turn that its middle makes where it slides over the body.
    let much = line.places.indices.map { min(max((room(step * Float($0)) - 0.025) / 0.015, 0), 1) }
    guard let first = much.firstIndex(where: { $0 > 0 }), first > 0 else { return line }
    for _ in 0..<40 {
      let old = line.places
      for k in first..<old.count - 1 { line.places[k] = simd_mix(old[k], 0.5 * (old[k - 1] + old[k + 1]), SIMD3(repeating: 0.5 * much[k])) }
    }
    for k in first..<line.places.count {
      let d = unit(line.places[k] - line.places[k - 1], or: line.ways[k])
      side = unit(line.across[k - 1] - simd_dot(line.across[k - 1], d) * d, or: line.across[k])
      (line.ways[k], line.across[k], line.out[k]) = (d, side, simd_cross(side, d))
    }
    return line
  }

  /// Spreads places over a disc, evenly and with as little change to who is beside whom as can be: along one way after the other each goes towards where one of its
  /// rank belongs.
  static func disc(_ places: [SIMD2<Float>]) -> [SIMD2<Float>] {
    let n = places.count
    guard n > 1 else { return places.map { _ in .zero } }
    let mean = places.reduce(.zero, +) / Float(n), size = (places.reduce(Float(0)) { $0 + simd_distance_squared($1, mean) } / Float(n)).squareRoot()
    var all = places.map { ($0 - mean) / max(size, 1e-6) * Float(0.5).squareRoot() }
    // Where along a line the shares of a disc are.
    let ranks = (0..<n).map { i -> Float in
      let share = (Float(i) + 0.5) / Float(n)
      var low: Float = -1, high: Float = 1
      for _ in 0..<24 {
        let x = 0.5 * (low + high)
        if 0.5 + (x * (1 - x * x).squareRoot() + asin(x)) / .pi < share { low = x } else { high = x }
      }
      return 0.5 * (low + high)
    }
    for round in 0..<64 {
      let angle = Float(round) * 2.399_963, way = SIMD2(cos(angle), sin(angle)), seen = all.map { simd_dot($0, way) }
      let order = seen.indices.sorted { seen[$0] != seen[$1] ? seen[$0] < seen[$1] : $0 < $1 }
      for (rank, i) in order.enumerated() { all[i] += 0.6 * (ranks[rank] - seen[i]) * way }
    }
    return all.map { $0 / max(simd_length($0), 1) }
  }
}

extension HairGather {
  /// Half of how wide and how deep a tail is at a share of its length. It is round where it is held.
  func half(_ t: Float) -> SIMD2<Float> {
    let ring = 0.5 * width, wide = max(0.5 * full, ring)
    let r = t < 0.45 ? ring + (wide - ring) * smooth(t / 0.45) : wide * (1 - taper * smooth((t - 0.45) / 0.55))
    return [r, r * (1 - flat * smooth(t / 0.3))]
  }
  /// The band around hair `radius` thick: loops beside each other, none quite like the next.
  fileprivate func loops(around at: (place: SIMD3<Float>, way: SIMD3<Float>, across: SIMD3<Float>, out: SIMD3<Float>), _ radius: Float) -> [[SIMD4<Float>]] {
    let n = 40, thick = 0.5 * band
    return (0..<loops).map { loop in
      let key = scramble(UInt32(loop), seed &+ 0x71e), off = (Float(loop) - 0.5 * Float(loops - 1)) * 0.96 * band, tilt = 0.12 * three(key), begin = 2 * Float.pi * share(scramble(key, 5))
      return (0..<n).map { k in
        // Once around, and a little further.
        let angle = begin + 2 * .pi * Float(k) / Float(n - 3), c = cos(angle), s = sin(angle), r = radius + 0.85 * thick * (1 + 0.15 * sin(2 * angle + 6 * tilt.z))
        return SIMD4(at.place + r * (c * at.across + s * at.out) + (off + thick * (tilt.x * c + tilt.y * s) * 2) * at.way, thick)
      }
    }
  }
}

/// Three strands woven around a line. Seen from the front each goes from side to side, and over and under the two others in turn.
private struct Woven: Sendable {
  let line: TailLine, how: HairGather
  /// As far as it goes, and half as wide as the hair is in the band there.
  let length: Float, end: Float
  /// The strand that each guide is in, and its place in that, in the ring before, and in the band.
  let strand: [Int]
  private let own, ring: [SIMD2<Float>]
  private var last = [SIMD2<Float>]()
  /// How far along the line each part of a turn is.
  private var turns = [Float]()
  private let tuft: Float

  init(_ line: TailLine, _ how: HairGather, _ weave: HairGather.Weave, _ disc: [SIMD2<Float>]) {
    (self.line, self.how, length, tuft, ring) = (line, how, weave.length, how.tail, disc)
    end = 0.2 * how.width * (1 - how.taper)
    // A third of the hair for each: that on the left, in the middle and on the right.
    let order = disc.indices.sorted { disc[$0].x != disc[$1].x ? disc[$0].x < disc[$1].x : $0 < $1 }
    var strand = [Int](repeating: 0, count: disc.count), own = [SIMD2<Float>](repeating: .zero, count: disc.count)
    for third in 0..<3 {
      let all = Array(order[order.count * third / 3..<order.count * (third + 1) / 3])
      for (i, p) in zip(all, GuideSet.disc(all.map { disc[$0] })) { (strand[i], own[i]) = ([2, 0, 1][third], p) }
    }
    (self.strand, self.own) = (strand, own)
    var phase: Float = 0, x: Float = 0
    let step = length / 1000
    turns = [0]
    for _ in 0..<1000 { phase += step / (width(x + 0.5 * step) * (2.6 - 1.3 * weave.tight)); x += step; turns.append(phase) }
    last = GuideSet.disc(disc.indices.map { let p = across($0, length); return [p.x, p.y] })
  }
  private func width(_ x: Float) -> Float { how.width * (1 - how.taper * min(x / length, 1)) }
  /// In whole turns.
  private func phase(_ x: Float) -> Float {
    let i = min(max(x / length, 0), 1) * 1000, k = min(Int(i), 999)
    return turns[k] + (i - Float(k)) * (turns[k + 1] - turns[k])
  }
  /// Where the middle of a strand is, seen from the line: across, and away from the body.
  private func middle(_ strand: Int, _ x: Float) -> SIMD2<Float> {
    let angle = 2 * Float.pi * (phase(x) + Float(strand) / 3), w = width(x)
    return [0.286 * w * sin(angle), 0.173 * w * sin(2 * angle)]
  }
  /// Where a guide is, seen from the line: across it, away from the body, and along it.
  private func across(_ e: Int, _ x: Float) -> SIMD3<Float> {
    let d: Float = 0.001, a = middle(strand[e], x - d), b = middle(strand[e], x + d), m = middle(strand[e], x), w = width(x), slope = (b - a) / (2 * d)
    // The strand's own way, what is out from it, and what is beside it.
    let way = simd_normalize(SIMD3(slope, 1)), up = SIMD3<Float>(0, 1, 0), out = simd_normalize(up - simd_dot(up, way) * way), side = simd_cross(out, way)
    let turn = SIMD3((a + b - 2 * m) / (d * d), 0) / (1 + simd_length_squared(slope))
    return SIMD3(m, 0) + packed(0.23 * w * own[e].x, side, turn) + packed(0.15 * w * own[e].y, out, turn)
  }
  private func seat(_ p: SIMD3<Float>, _ x: Float) -> SIMD3<Float> { let at = line.at(x); return at.place + p.x * at.across + p.y * at.out + p.z * at.way }

  /// A guide at a share of the turns.
  func place(_ e: Int, _ t: Float) -> SIMD3<Float> {
    let wanted = t * turns[1000]
    var low = 0, high = 1000
    while high - low > 1 { let k = (low + high) / 2; if turns[k] <= wanted { low = k } else { high = k } }
    let x = length * (Float(low) + (wanted - turns[low]) / max(turns[low + 1] - turns[low], 1e-9)) / 1000
    let first = 0.3 / max(turns[1], 1e-9) * length / 1000, before = 0.35 / max(turns[1000] - turns[999], 1e-9) * length / 1000
    var p = across(e, x)
    // Out of the ring, and into the band.
    let a = 1 - smooth(x / first), b = smooth((x - length + before) / before)
    if a > 0 { p += a * (SIMD3(how.ring * ring[e], 0) - p) }
    if b > 0 { p += b * (SIMD3(end * last[e], 0) - p) }
    return seat(p, x)
  }
  /// The same under the band, where it opens like a brush.
  func loose(_ e: Int, _ t: Float) -> SIMD3<Float> {
    let wide = max(0.48 * width(length), 1.6 * end), r = t < 0.7 ? end + (wide - end) * smooth(t / 0.7) : wide * (1 - 0.35 * smooth((t - 0.7) / 0.3))
    return seat(SIMD3(r * last[e], 0), length + t * tuft)
  }
}

extension GuideTie {
  /// Dark ones are made of what makes hair dark, others are dyed.
  var look: HairLook { HairLook(melanin: max(0, 0.95 - 3 * max(how.color.max(), 0)), redness: 0.2, dye: how.color, roughness: 0.55, roughnessAround: 0.6, tilt: 0, vary: 0) }
}

/// What moves when hair with ties does: every guide that hangs loose, every tail from its tie on, and one thick guide for each braid.
struct HairChains {
  /// So many points at most: a tail has none of its guide's on the head.
  static let most = 48
  let points: Int
  private(set) var places = [SIMD3<Float>](), kinds = [HairGuides.Kind]()
  /// What each hangs on.
  private(set) var roots = [HairRoot]()
  /// The guides by their new numbers: those in braids come last, since they do not move by themselves.
  let order: [Int]
  /// For each guide its new number, and which of the thick ones it goes with, from 1 on.
  private let number: [UInt32], rod: [UInt32]
  /// The ties with a band, and what those go with.
  private(set) var bands = [(tie: GuideTie, chain: Int)]()

  init(_ set: GuideSet) {
    let points = min(set.points, Self.most), braided = (0..<set.count).map { i in set.tie(i).map { set.ties[$0.number].how.weave != nil } ?? false }
    order = (0..<set.count).filter { !braided[$0] } + (0..<set.count).filter { braided[$0] }
    let own = order.count { !braided[$0] }
    var number = [UInt32](repeating: 0, count: set.count), rod = number, middle = [Int: Int]()
    for (new, i) in order.enumerated() { number[i] = UInt32(new) }
    for i in order.prefix(own) {
      let all = Array(set.guide(i)), tie = set.tie(i)
      places += GuideSet.even(Array(all[(tie?.knot ?? 0)...]), points - 1)
      roots.append(tie.map { set.ties[$0.number].hold } ?? set.roots.roots[i])
      kinds.append(.init(isFixed: tie.map { set.ties[$0.number].how.isFixed } ?? false))
      if let tie, middle[tie.number] == nil { middle[tie.number] = Int(number[i]) }
    }
    for (t, tie) in set.ties.enumerated() where tie.how.weave != nil {
      middle[t] = roots.count
      for i in 0..<set.count where set.tie(i)?.number == t { rod[i] = UInt32(roots.count + 1) }
      places += GuideSet.even(tie.middle, points - 1)
      roots.append(tie.hold)
      kinds.append(.init(radius: tie.radius, isFixed: tie.how.isFixed))
    }
    bands = set.ties.enumerated().compactMap { t, tie in tie.band.isEmpty ? nil : middle[t].map { (tie, $0) } }
    (self.points, self.number, self.rod) = (points, number, rod)
  }

  /// The seats of hairs with the new numbers.
  func seats(_ seats: [HairSeat]) -> [HairSeat] {
    filled(seats.count, seats[0]) { range, out in
      for i in range {
        var seat = seats[i]
        let first = Int(seat.guides.x)
        for e in 0..<3 where seat.weights[e] > 0 { seat.guides[e] = number[Int(seat.guides[e])] }
        seat.guides.w = rod[first]
        out[i] = seat
      }
    }
  }
}
