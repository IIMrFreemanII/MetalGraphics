import Foundation
import simd

@testable import MetalGraphicsPhysics

extension R4 {
  var three: R3 {
    get { R3(x, y, z) }
    set { (x, y, z) = (newValue.x, newValue.y, newValue.z) }
  }
}

/// What the shaders of solid bodies do, once more in Swift and one after the other: slow, and only to check them by.
///
/// It follows Shaders/{Bodies,Contacts,Joints}.metal line for line, with the sums in the same order, so that both stay together as long as they can. Lists grow as they need to, so it never
/// halts for too little memory, and pairs are found by looking at all of them.
struct BodyReference {
  /// What the last tick counted, with the same meaning as in the shaders.
  struct Numbers: Equatable { var pairs = 0, rows = 0, points = 0, known = 0, colors = 0, left = 0; var deepest: Float = 0, error: Float = 0 }
  /// One point of a row: what pushed, where it is from the middle of both with how far apart they were and how fast they came apart, and where it lies in both.
  struct Point { var push, ra, rb: R4; var a, b: SIMD3<Float16> }
  struct Row {
    /// The two that move, and the number of the two that touch.
    var a, b: Int, number: UInt32
    /// `pushed` has a bit for each point that did.
    var colour: Int, pushed: UInt32 = 0
    var bounce: Float, total: Float = 0
    var normal: R4
    var points: [Point]
    /// How its points go along (`goesOf` in Bodies.h), how hard a round one rolls in metres, and what held it back.
    var goes = 0, rolling: Float = 0, twist = R3.zero
    /// How much stiffer all points of its pair would be than four, in thirds of a doubling (`bounced` in Bodies.h).
    var stiffer = 0
  }
  /// The last colour, of rows that found none, and no colour yet.
  static let last = 31, pale = 63
  private enum How { case rest, again, apart, bounce }

  let input: BodyInput
  let pull: R4
  private let steps: Int
  /// How contacts and joints give way: `soft[k]` when all points of a pair would be stiffer than four by k thirds of a doubling (`softened` in Bodies.h).
  private let soft: [R4], loose: R4

  /// As in a slice: four rows of `count` numbers each (place and 1 over the mass, turn, speed with friction, spin with bounce).
  private(set) var state: [R4]
  var numbers = Numbers()
  /// How many ticks were done.
  private(set) var ticks = 0
  /// The groups that no longer hold, with the tick from which on (the same number as `BodyWorld.broken(_:)` gives).
  private(set) var broken = [Int: Int]()
  /// The rows of the last tick, and for each pair that had some, as it was found, where they are.
  var rows = [Row](), places = [UInt64: Range<Int>]()
  /// What joints pushed with, two for each.
  private var pulls: [R4]

  init(_ input: BodyInput, gravity: R3, steps: Int) {
    (self.input, self.steps, state) = (input, steps, input.state)
    let h = BodySolver.tick / Float(steps)
    func soft(_ hertz: Float, _ damping: Float) -> R4 {
      let turns = 2 * .pi * hertz, a = 2 * damping + h * turns, b = h * turns * a, c = 1 / (1 + b)
      return R4(turns / a, b * c, c, 3)
    }
    (pull, self.soft, loose) = (R4(gravity, h), (0..<16).map { soft(0.25 / h * exp2(-Float($0) / 6), 2) }, soft(0.125 / h, 2))
    pulls = Array(repeating: .zero, count: input.joints.count / 3)
  }

  /// Goes on from where everything is there, with what pushed here.
  mutating func take(_ there: [R4]) { state = there }

  func position(_ body: Int) -> R3 { state[body].three }
  func rotation(_ body: Int) -> simd_quatf { simd_quatf(vector: state[input.count + body]) }

  /// One tick, with the pushes of `input.pushes` for it, and the ways of those that move by themselves. When a group breaks in it, the tick is done again from where it began with that group
  /// let go, as `BodyWorld.mend` has it done.
  mutating func tick(_ leads: [BodyLead] = []) {
    var frees = Set<Int>()
    while true {
      var next = self
      let breaking = next.run(frees, leads)
      if breaking.isEmpty {
        self = next
        ticks += 1
        return
      }
      for group in breaking { broken[group] = ticks + 1 }
      frees.formUnion(breaking)
    }
  }

  /// The groups that would no longer hold after it.
  private mutating func run(_ frees: Set<Int>, _ leads: [BodyLead]) -> [Int] {
    let n = input.count, first = input.first, before = state
    var hits = [UInt32](repeating: 0, count: n - first), given = [R4](repeating: .zero, count: 2 * n)
    free(frees)
    push(&hits, &given)
    lead(leads, 0, before)
    let pairs = found(!leads.isEmpty), lastRows = rows, lastPlaces = places
    (rows, places, numbers) = ([], [:], Numbers(pairs: pairs.count))
    var fresh = [(row: Int, rank: UInt32)](), used = [UInt32](repeating: 0, count: n)
    for (i, j) in pairs { meet(i, j, lastRows, lastPlaces, &fresh, &used) }
    numbers.rows = rows.count
    let order = colour(fresh, &used)
    solve(order, before, given, leads)
    follow()
    for row in rows { for body in [row.a, row.b] where body >= first { hits[body - first] &+= Self.hit(row.total, input.dims[2 * n + body]) } }
    return (first..<n).filter { state[$0].w > 0 && hits[$0 - first] > 65536 }.map { $0 - first }
  }

  // MARK: how it begins

  private mutating func free(_ frees: Set<Int>) {
    guard !frees.isEmpty else { return }
    let n = input.count, first = input.first
    for i in 0..<n {
      if i >= first { if frees.contains(i - first) { state[i].w = 0 } } else if state[i].w < 0 && frees.contains(Int(input.dims[2 * n + i].w) - first) { state[i].w = -state[i].w }
    }
  }
  /// What moves by itself takes on its speed before the first small step (0), and after each it is as far as it has come by then: after the last exactly where it has to be.
  private mutating func lead(_ leads: [BodyLead], _ step: Int, _ before: [R4]) {
    let n = input.count
    for l in leads {
      let i = Int(l.place.w.bitPattern)
      if step == 0 {
        state[2 * n + i].three = l.speed.three
        state[3 * n + i].three = l.spin.three
      } else if step < steps {
        state[i].three = before[i].three + (Float(step) * pull.w) * l.speed.three
        state[n + i] = Self.turned(state[n + i], pull.w * l.spin.three)
      } else {
        state[i].three = l.place.three
        state[n + i] = dot(l.turn, before[n + i]) < 0 ? -l.turn : l.turn
      }
    }
  }
  /// What pushes from outside: with all of it for the search, and in `given` how much faster each body goes by it and the N·m·s that turn it, of which each small step takes its share.
  private mutating func push(_ hits: inout [UInt32], _ given: inout [R4]) {
    let n = input.count, pushes = input.pushes[ticks] ?? [], dims = input.dims
    func stopping(_ i: Int, _ spin: R3) -> R3 { Self.turn(state[n + i], Self.turn(Self.back(state[n + i]), spin) / dims[n + i].three) }
    for p in pushes where state[p.body].w > 0 {
      let i = p.body, v = state[i].w * p.impulse.three + p.speed.three
      var t = p.turn.three
      if p.spin.three != .zero { t += stopping(i, p.spin.three) }
      given[i].three = v
      given[n + i].three = t
      state[2 * n + i].three += v
      state[3 * n + i].three += Self.turning(state[n + i], dims[n + i].three) * t
    }
    // What a group holds hands it on.
    for p in pushes where state[p.body].w < 0 {
      let i = p.body, c = owner(i)
      let v = p.impulse.three - p.speed.three / state[i].w, t = p.turn.three + stopping(i, p.spin.three) + cross(state[i].three - state[c].three, v)
      given[c].three += state[c].w * v
      given[n + c].three += t
      state[2 * n + c].three += state[c].w * v
      state[3 * n + c].three += Self.turning(state[n + c], dims[n + c].three) * t
      hits[c - input.first] &+= Self.hit(simd_length(v), dims[2 * n + c])
    }
  }
  private static func hit(_ push: Float, _ group: R4) -> UInt32 { UInt32(simd_clamp(push / max(group.x * group.y, 1e-9), 0, 2) * 65536) }

  // MARK: what may touch

  /// Each pair once: the body on the lower level of the grid comes first, on the same level the one with the lower number.
  private func found(_ leads: Bool) -> [(Int, Int)] {
    let n = input.count, dt = BodySolver.tick
    var bounds = [(p: R3, h: R3, move: R3, level: Int)?](repeating: nil, count: n)
    for i in 0..<n {
      let kind = input.tags[i].x
      if kind == 0 || kind == 5 { continue }
      let q = state[n + i], d = input.dims[i].three, reach = input.dims[n + i].w, c = owner(i)
      var h: R3
      if kind == 1 { h = R3(repeating: d.x) } else if kind == 2 { h = simd_abs(Self.turn(q, R3(0, d.y, 0))) + d.x } else {
        h = simd_abs(Self.turn(q, R3(d.x, 0, 0))) + simd_abs(Self.turn(q, R3(0, d.y, 0))) + simd_abs(Self.turn(q, R3(0, 0, d.z)))
      }
      var move = R3.zero
      if state[c].w != 0 {
        let spin = state[3 * n + c].three
        move = (state[2 * n + c].three + pull.three * dt + cross(spin, state[i].three - state[c].three)) * dt
        if kind != 1 { h = simd_min(h + simd_length(spin) * reach * dt, R3(repeating: reach)) }
      } else if leads {
        let spin = state[3 * n + c].three
        move = (state[2 * n + c].three + cross(spin, state[i].three - state[c].three)) * dt
        if kind != 1 { h = simd_min(h + simd_length(spin) * reach * dt, R3(repeating: reach)) }
      }
      h += BodySolver.near + 0.5 * simd_abs(move)
      let size = 2 * h.max(), level = min(max(Int((size * (1 / input.cell)).bitPattern >> 23) - 111, 0), 31)
      bounds[i] = (state[i].three + 0.5 * move, h, move, level)
    }
    var pairs = [(Int, Int)]()
    for i in 0..<n {
      guard let a = bounds[i] else { continue }
      for k in 0..<input.planes {
        let j = Int(input.lists[k])
        if !mayMeet(i, j) { continue }
        // Whether all of its way stays above the plane.
        let N = Self.turn(state[n + j], R3(0, 1, 0)), p = a.p - 0.5 * a.move, h = a.h - 0.5 * simd_abs(a.move)
        if dot(N, p - state[j].three) - dot(simd_abs(N), h) + min(0, dot(N, a.move)) > 0 { continue }
        pairs.append((i, j))
      }
      for j in 0..<n {
        guard let b = bounds[j], b.level > a.level || (b.level == a.level && j > i), Self.passes(a.p, a.h, a.move, b.p, b.h, b.move), mayMeet(i, j) else { continue }
        pairs.append((i, j))
      }
    }
    return pairs
  }
  func owner(_ i: Int) -> Int { state[i].w < 0 ? Int(input.dims[2 * input.count + i].w) : i }
  private func mayMeet(_ i: Int, _ j: Int) -> Bool {
    if state[i].w == 0 && state[j].w == 0 { return false }
    let a = input.tags[i], b = input.tags[j]
    if a.z & b.w == 0 || b.z & a.w == 0 { return false }
    if state[i].w < 0 && state[j].w < 0 && owner(i) == owner(j) { return false }
    return !input.lists[Int(input.lists[input.planes + i])..<Int(input.lists[input.planes + i + 1])].contains(UInt32(j))
  }
  /// Whether two boxes meet on their ways.
  private static func passes(_ p: R3, _ hp: R3, _ a: R3, _ q: R3, _ hq: R3, _ b: R3) -> Bool {
    var h = hp + hq, d = q - p
    if abs(d.x) > h.x || abs(d.y) > h.y || abs(d.z) > h.z { return false }
    let m = b - a
    h -= 0.5 * (simd_abs(a) + simd_abs(b))
    d -= 0.5 * m
    var from: Float = 0, till: Float = 1
    for k in 0..<3 {
      let speed = abs(m[k]) < 1e-9 ? 1e-9 : m[k], x = (-h[k] - d[k]) / speed, y = (h[k] - d[k]) / speed
      from = max(from, min(x, y))
      till = min(till, max(x, y))
    }
    return from <= till
  }

  // MARK: colours

  /// Gives the new rows their colours, and says in which order all rows are pushed: by colour, and those without one in an order that their numbers shuffle.
  private mutating func colour(_ fresh: [(row: Int, rank: UInt32)], _ used: inout [UInt32]) -> [Int] {
    func movers(_ row: Int) -> [Int] { [rows[row].a, rows[row].b].filter { state[$0].w > 0 } }
    for _ in 0..<10 {
      let bidding = fresh.filter { rows[$0.row].colour == Self.pale }
      var bids = [UInt32](repeating: 0, count: input.count)
      for f in bidding { for body in movers(f.row) { bids[body] = max(bids[body], f.rank) } }
      for f in bidding where movers(f.row).allSatisfy({ bids[$0] == f.rank }) {
        let taken = movers(f.row).reduce(0) { $0 | used[$1] }, c = min((~taken).trailingZeroBitCount, Self.last)
        rows[f.row].colour = c
        if c < Self.last { for body in movers(f.row) { used[body] |= 1 << c } }
      }
    }
    for k in rows.indices where rows[k].colour == Self.pale { rows[k].colour = Self.last }
    numbers.colors = rows.reduce(0) { $1.colour < Self.last ? max($0, $1.colour + 1) : $0 }
    numbers.left = rows.count { $0.colour == Self.last }
    let keys = rows.map { UInt64($0.colour) << 32 | UInt64($0.colour == Self.last ? Self.shuffle($0.number) : 0) }
    return rows.indices.sorted { keys[$0] < keys[$1] }
  }

  // MARK: small steps

  private mutating func solve(_ order: [Int], _ before: [R4], _ given: [R4], _ leads: [BodyLead]) {
    var base = [R4](repeating: .zero, count: 2 * input.count)
    for step in 0..<steps {
      pullAll(step > 0, &base, given)
      joints(.again, &base)
      if step == 0 { press(order, .again, before) }
      joints(.apart, &base)
      press(order, .apart, before)
      drift(&base)
      lead(leads, step + 1, before)
      joints(.rest, &base, telling: step == steps - 1)
      press(order, .rest, before)
    }
    if input.bounces { press(order, .bounce, before) }
  }
  private mutating func pullAll(_ repeating: Bool, _ base: inout [R4], _ given: [R4]) {
    let n = input.count, share = 1 / Float(steps) - (repeating ? 0 : 1)
    for i in 0..<n where state[i].w > 0 {
      var v = state[2 * n + i].three, spin = state[3 * n + i].three
      var more = R3.zero, turns = R3.zero
      if repeating { more = v - base[i].three; turns = spin - base[n + i].three }
      if input.pushes[ticks] != nil {
        v += share * given[i].three
        if given[n + i].three != .zero { spin += share * (Self.turning(state[n + i], input.dims[n + i].three) * given[n + i].three) }
      }
      v += pull.three * pull.w
      base[i] = R4(v, 0)
      base[n + i] = R4(spin, 0)
      state[2 * n + i].three = v + more
      state[3 * n + i].three = spin + turns
    }
  }
  private mutating func drift(_ base: inout [R4]) {
    let n = input.count, h = pull.w
    for i in 0..<n where state[i].w > 0 {
      let q = state[n + i], spin = state[3 * n + i].three, gives = input.dims[n + i].three
      state[i].three += h * state[2 * n + i].three
      let least = gives.min(), most = gives.max(), fast = h * simd_length(spin)
      if most - least < 1e-4 * most || fast < 1e-5 || fast > 0.5 { state[n + i] = Self.turned(q, h * spin); continue }
      let held = Self.turn(q, Self.turn(Self.back(q), spin) / gives), half = Self.turned(q, 0.5 * h * spin), mean = Self.turning(half, gives) * held
      let p = Self.turned(q, h * mean), then = Self.turning(p, gives) * held
      state[n + i] = p
      state[3 * n + i].three = then
      base[n + i].three += then - spin
    }
  }

  private mutating func press(_ order: [Int], _ how: How, _ before: [R4]) {
    let n = input.count
    for at in order {
      var row = rows[at]
      if how == .bounce && row.bounce == 0 { continue }
      let i = row.a, j = row.b, N = row.normal, u = N.three, soft = soft[row.stiffer]
      var a = mover(i), b = mover(j)
      if how == .again {
        for p in row.points { Self.push(&a, &b, p.ra.three, p.rb.three, p.push.three + p.push.w * u) }
        if row.goes > 1 { Self.twist(&a, &b, row.twist) }
      } else if how == .bounce {
        var sum: Float = 0
        for (k, p) in row.points.enumerated() {
          let ra = p.ra.three, rb = p.rb.three, fast = p.rb.w, f = p.push.w
          if row.pushed >> k & 1 == 0 || fast > -0.7 { continue }
          let more = max(-f, -(dot(u, Self.speedAt(a, b, ra, rb)) + row.bounce * fast) / Self.gives(a, b, ra, rb, u))
          Self.push(&a, &b, ra, rb, more * u)
          sum += more
        }
        rows[at].total = row.total + sum
      } else {
        let h = pull.w, ahead = how == .apart ? 0.5 * h : 0, da = Self.between(state[n + i], before[n + i]), db = Self.between(state[n + j], before[n + j])
        let ma = state[i].three - before[i].three, mb = state[j].three - before[j].three
        // How the points go along is seen as it begins.
        let ends = input.ends && row.goes > 1, spins = row.goes == 1 || ends ? ahead * a.w : .zero, spinsB = ends && row.goes > 2 ? ahead * b.w : .zero, slips = state[i].three - state[j].three + ahead * (a.v - b.v)
        /// What turns of the arm to where something round is touched: the way to the middle of its curve.
        func core(_ thing: UInt32, _ owner: Int, _ arm: R3, _ u: R3) -> R3 {
          let t = Int(thing), at = before[t].three - before[owner].three, form = input.dims[t]
          if form.y <= 0 { return at }
          let axis = Self.turn(before[n + t], R3(0, 1, 0))
          return at + axis * simd_clamp(dot(arm - at + form.x * u, axis), -form.y, form.y)
        }
        // Each point moves the others: when that is much it goes over them once more, and when something comes down fast until it is even.
        for round in 0..<(row.goes > 0 ? 16 : 2) {
          var most: Float = 0, changed: Float = 0, all: Float = 0
          for k in row.points.indices {
            let x = row.points[k].ra, f = row.points[k].push
            var ra = x.three, rb = row.points[k].rb.three
            let coreA = ends ? core(row.number >> 16, i, ra, u) : ra, coreB = ends && row.goes > 2 ? core(row.number & 0xffff, j, rb, -u) : rb
            let ta = row.goes > 1 && !ends ? ra : ra + Self.turn(da, coreA) - coreA, tb = row.goes > 2 && !ends ? rb : rb + Self.turn(db, coreB) - coreB
            let gap = x.w + dot(u, (ma + ta - ra) - (mb + tb - rb))
            if row.goes > 0 {
              // It pushes where the point is by the middle of the step.
              ra = ta + cross(spins, ends ? Self.turn(da, coreA) : ta)
              if row.goes < 3 { rb = slips + ra } else if ends { rb = tb + cross(spinsB, Self.turn(db, coreB)) }
            }
            var back: Float = 0, share: Float = 1, keep: Float = 0
            if gap > (input.ends ? 1e-6 : 0) { back = gap / h } else if how == .apart { back = max(soft.x * min(0, gap + 0.0002), -soft.w); share = soft.y; keep = soft.z }
            let to = max(0, f.w - share * (dot(u, Self.speedAt(a, b, ra, rb)) + back) / Self.gives(a, b, ra, rb, u) - keep * f.w)
            Self.push(&a, &b, ra, rb, (to - f.w) * u)
            // Friction: against the way it slides, but no more than its share of what presses.
            let v = Self.speedAt(a, b, ra, rb), slides = v - u * dot(u, v)
            var along = f.three - slides / Self.gives(a, b, ra, rb, Self.unit(slides, Self.beside(u)))
            along -= u * dot(u, along)
            along *= min(1, N.w * to / max(simd_length(along), 1e-10))
            Self.push(&a, &b, ra, rb, along - f.three)
            row.points[k].push = R4(along, to)
            all += to
            most = max(most, max(to, f.w))
            changed = max(changed, max(abs(to - f.w), simd_length(along - f.three)))
          }
          if row.goes > 1 {
            let spin = a.w - b.w, d = Self.unit(spin, u)
            var t = row.twist - spin / max(dot(d, a.turns * d + b.turns * d), 1e-10)
            t *= min(1, row.rolling * all / max(simd_length(t), 1e-10))
            Self.twist(&a, &b, t - row.twist)
            row.twist = t
          }
          if round == 0 || row.goes == 0 ? changed <= 0.1 * most : changed * (a.m + b.m) <= 0.05 { break }
        }
        if how == .rest {
          for (k, p) in row.points.enumerated() where p.push.w > 0 { row.pushed |= 1 << k }
          let sum = row.points.reduce(0) { $0 + $1.push.w }
          row.total += sum
          if row.goes == 1 && row.points.count > 1 {
            // What lies flat loses a little when it rocks.
            var spin = a.w - b.w
            spin -= u * dot(u, spin)
            let d = Self.unit(spin, Self.beside(u)), e = cross(u, d), wide = row.points.map { dot($0.ra.three, e) }
            let most = 0.5 * BodySolver.rocking * sum * (wide.max()! - wide.min()!)
            Self.twist(&a, &b, -min(simd_length(spin) / max(dot(d, a.turns * d + b.turns * d), 1e-10), most) * d)
          }
          rows[at] = row
        } else {
          rows[at].points = row.points
          rows[at].twist = row.twist
        }
      }
      leave(a, i)
      leave(b, j)
    }
  }

  // MARK: joints

  private mutating func joints(_ how: How, _ base: inout [R4], telling: Bool = false) {
    for k in 0..<input.joints.count / 6 {
      let wrong = joint(k, how, &base)
      if telling && wrong > 0 { numbers.error = max(numbers.error, wrong) }
    }
  }
  private static func answer(_ a: Mover, _ b: Mover, _ ra: R3, _ rb: R3, _ f: R3) -> R3 {
    f * (a.m + b.m) + cross(a.turns * cross(ra, f), ra) + cross(b.turns * cross(rb, f), rb)
  }
  private static func twist(_ a: inout Mover, _ b: inout Mover, _ t: R3) { a.w += a.turns * t; b.w -= b.turns * t }
  /// 1 over a matrix that is the same across.
  private static func inverse(_ m: simd_float3x3) -> simd_float3x3 {
    let x = cross(m[1], m[2]), y = cross(m[2], m[0]), z = cross(m[0], m[1])
    let s = 1 / max(dot(m[0], x), 1e-24)
    return simd_float3x3(x * s, y * s, z * s)
  }
  private mutating func settle(_ b: Mover, _ v: R3, _ spin: R3, _ i: Int, _ base: inout [R4]) {
    if b.m <= 0 { return }
    leave(b, i)
    base[i].three += b.v - v
    base[input.count + i].three += b.w - spin
  }
  /// How much is wrong by now, in metres and radians.
  private mutating func joint(_ number: Int, _ how: How, _ base: inout [R4]) -> Float {
    let j = Array(input.joints[6 * number..<6 * number + 6]), n = input.count, i = Int(j[0].x), k = Int(j[0].y), kind = Int(j[0].z)
    let (point, distance, hinge, slider) = (0, 1, 2, 4)
    let h = pull.w, rate = how == .apart ? loose.x : 0, share: Float = how == .apart ? loose.y : 1, keep = how == .apart ? loose.z : 0, most = loose.w
    let qa = state[n + i], qb = state[n + k]
    let ra = Self.turn(qa, j[1].three), rb = Self.turn(qb, j[2].three), d = (state[i].three - state[k].three) + (ra - rb), z = Self.turn(qa, j[3].three), x = Self.beside(z), y = cross(z, x)
    var a = mover(i), b = mover(k)
    let va = a.v, wa = a.w, vb = b.v, wb = b.w
    var f = pulls[2 * number].three, t = pulls[2 * number + 1].three, motor = pulls[2 * number].w, wrong: Float = 0
    if kind == distance {
      let u = Self.unit(d, R3(0, 1, 0)), e = simd_length(d) - j[1].w
      if how == .again { Self.push(&a, &b, ra, rb, f.x * u) } else {
        let more = -share * (dot(u, Self.speedAt(a, b, ra, rb)) + simd_clamp(rate * e, -most, most)) / Self.gives(a, b, ra, rb, u) - keep * f.x
        Self.push(&a, &b, ra, rb, more * u)
        f.x += more
      }
      wrong = abs(e)
    } else {
      // How the first is turned beside how it should be, and around the axis.
      let off = Self.between(qa, Self.times(qb, j[4]))
      var lean = 2 * off.three
      if kind == hinge {
        let about = R4(z * dot(off.three, z), off.w)
        if simd_length(about) > 1e-7 { lean = 2 * Self.times(Self.back(simd_normalize(about)), off).three }
        lean -= z * dot(z, lean)
      }
      let now = kind == hinge ? 2 * atan2(dot(off.three, z), off.w) : kind == slider ? dot(d, z) : 0
      let beyond = kind == hinge || kind == slider ? now - simd_clamp(now, j[5].x, j[5].y) : 0, cap = j[2].w * h
      let low: Float = beyond < 0 ? 0 : beyond > 0 ? -1e30 : -cap, high: Float = beyond > 0 ? 0 : beyond < 0 ? 1e30 : cap
      motor = simd_clamp(motor, low, high)
      wrong = max(kind == slider ? max(abs(dot(d, x)), abs(dot(d, y))) : simd_length(d), max(kind == point ? 0 : simd_length(lean), abs(beyond)))
      if how == .again {
        if kind == slider { Self.push(&a, &b, ra, rb, f.x * x + f.y * y + motor * z) } else { Self.push(&a, &b, ra, rb, f) }
        if kind == hinge { t -= z * dot(z, t) }
        if kind != point { Self.twist(&a, &b, t) }
        if kind == hinge { Self.twist(&a, &b, motor * z) }
      } else if kind == slider {
        let more = -share * (Self.inverse(a.turns + b.turns) * (a.w - b.w + simd_clamp(rate * lean, R3(repeating: -most), R3(repeating: most)))) - keep * t
        Self.twist(&a, &b, more)
        t += more
        for c in 0..<2 {
          let u = c == 0 ? x : y
          let one = -share * (dot(u, Self.speedAt(a, b, ra, rb)) + simd_clamp(rate * dot(d, u), -most, most)) / Self.gives(a, b, ra, rb, u) - keep * f[c]
          Self.push(&a, &b, ra, rb, one * u)
          f[c] += one
        }
        let goal = beyond == 0 ? j[3].w : -simd_clamp(rate * beyond, -most, most)
        let to = simd_clamp(motor + (goal - dot(z, Self.speedAt(a, b, ra, rb))) / Self.gives(a, b, ra, rb, z), low, high)
        Self.push(&a, &b, ra, rb, (to - motor) * z)
        motor = to
      } else {
        let at = Self.inverse(simd_float3x3(Self.answer(a, b, ra, rb, R3(1, 0, 0)), Self.answer(a, b, ra, rb, R3(0, 1, 0)), Self.answer(a, b, ra, rb, R3(0, 0, 1))))
        let more = -share * (at * (Self.speedAt(a, b, ra, rb) + simd_clamp(rate * d, R3(repeating: -most), R3(repeating: most)))) - keep * f
        Self.push(&a, &b, ra, rb, more)
        f += more
        if kind != point {
          // To turn them against each other would move the point: so the point holds against it at once, and all of it is solved in one go.
          let turns = a.turns + b.turns
          func moved(_ c: Int) -> R3 { cross(a.turns[c], ra) + cross(b.turns[c], rb) }
          let moves = simd_float3x3(moved(0), moved(1), moved(2))
          let left = turns - moves.transpose * (at * moves)
          let goal = -share * (a.w - b.w + simd_clamp(rate * lean, R3(repeating: -most), R3(repeating: most)))
          var turnsBy: R3
          if kind == hinge {
            let xx = dot(x, left * x), xy = dot(x, left * y), yy = dot(y, left * y), gx = dot(x, goal), gy = dot(y, goal)
            turnsBy = ((yy * gx - xy * gy) * x + (xx * gy - xy * gx) * y) / max(xx * yy - xy * xy, 1e-20) - keep * (t - z * dot(z, t))
          } else {
            turnsBy = Self.inverse(left) * goal - keep * t
          }
          let holds = -(at * (moves * turnsBy))
          Self.twist(&a, &b, turnsBy)
          Self.push(&a, &b, ra, rb, holds)
          t += turnsBy
          f += holds
          if kind == hinge {
            let along = moves * z, against = -(at * along)
            let gain = max(dot(z, turns * z) + dot(along, against), 1e-9), aim = beyond == 0 ? j[3].w : -simd_clamp(rate * beyond, -most, most)
            let to = simd_clamp(motor + (aim - dot(z, a.w - b.w)) / gain, low, high), extra = to - motor
            Self.twist(&a, &b, extra * z)
            Self.push(&a, &b, ra, rb, extra * against)
            f += extra * against
            motor = to
          }
        }
      }
    }
    settle(a, va, wa, i, &base)
    settle(b, vb, wb, k, &base)
    pulls[2 * number] = R4(f, motor)
    pulls[2 * number + 1] = R4(t, 0)
    return wrong
  }

  // MARK: how it ends

  /// What a group holds goes where that has it.
  private mutating func follow() {
    let n = input.count
    for i in 0..<n where state[i].w < 0 {
      let c = owner(i), r = Self.turn(state[n + c], input.dims[2 * n + i].three)
      state[i].three = state[c].three + r
      state[n + i] = simd_normalize(Self.times(state[n + c], input.dims[3 * n + i]))
      state[2 * n + i].three = state[2 * n + c].three + cross(state[3 * n + c].three, r)
      state[3 * n + i].three = state[3 * n + c].three
    }
  }

  // MARK: what the shaders share (Bodies.h)

  struct Mover { var v, w: R3; var m: Float; var turns: simd_float3x3 }
  private func mover(_ i: Int) -> Mover {
    let n = input.count, m = state[i].w
    return Mover(v: state[2 * n + i].three, w: state[3 * n + i].three, m: m, turns: m > 0 ? Self.turning(state[n + i], input.dims[n + i].three) : simd_float3x3())
  }
  private mutating func leave(_ b: Mover, _ i: Int) {
    if b.m > 0 { state[2 * input.count + i].three = b.v; state[3 * input.count + i].three = b.w }
  }
  private static func push(_ a: inout Mover, _ b: inout Mover, _ ra: R3, _ rb: R3, _ f: R3) {
    a.v += a.m * f; a.w += a.turns * cross(ra, f)
    b.v -= b.m * f; b.w -= b.turns * cross(rb, f)
  }
  private static func speedAt(_ a: Mover, _ b: Mover, _ ra: R3, _ rb: R3) -> R3 { a.v + cross(a.w, ra) - b.v - cross(b.w, rb) }
  private static func gives(_ a: Mover, _ b: Mover, _ ra: R3, _ rb: R3, _ d: R3) -> Float {
    let x = cross(ra, d), y = cross(rb, d)
    return max(a.m + b.m + dot(x, a.turns * x) + dot(y, b.turns * y), 1e-10)
  }
  static func turn(_ q: R4, _ v: R3) -> R3 { v + 2 * cross(q.three, cross(q.three, v) + q.w * v) }
  static func back(_ q: R4) -> R4 { R4(-q.three, q.w) }
  static func times(_ a: R4, _ b: R4) -> R4 { R4(a.three * b.w + b.three * a.w + cross(a.three, b.three), a.w * b.w - dot(a.three, b.three)) }
  private static func between(_ p: R4, _ q: R4) -> R4 { let d = times(p, back(q)); return d.w < 0 ? -d : d }
  private static func turned(_ q: R4, _ by: R3) -> R4 { simd_normalize(q + 0.5 * times(R4(by, 0), q)) }
  static func unit(_ v: R3, _ other: R3) -> R3 { let l = simd_length(v); return l > 1e-7 ? v / l : other }
  static func beside(_ n: R3) -> R3 { simd_normalize(cross(n, abs(n.x) < 0.8 ? R3(1, 0, 0) : R3(0, 1, 0))) }
  private static func turning(_ q: R4, _ d: R3) -> simd_float3x3 {
    let x = turn(q, R3(1, 0, 0)), y = turn(q, R3(0, 1, 0)), z = turn(q, R3(0, 0, 1))
    let u = x * d.x, v = y * d.y, w = z * d.z
    return simd_float3x3(u * x.x + v * y.x + w * z.x, u * x.y + v * y.y + w * z.y, u * x.z + v * y.z + w * z.z)
  }
  static func shuffle(_ value: UInt32) -> UInt32 {
    var x = value
    x ^= x >> 16
    x &*= 0x7feb352d
    x ^= x >> 15
    x &*= 0x846ca68b
    return x ^ (x >> 16)
  }
}
