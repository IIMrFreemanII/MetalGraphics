import Foundation
import simd

/// Three rows of a matrix that turns, scales and moves. As the shaders take it.
struct HairTurn {
  var x, y, z: SIMD4<Float>
  init(_ m: simd_float4x4) { let t = m.transpose; (x, y, z) = (t.columns.0, t.columns.1, t.columns.2) }
  init(_ x: SIMD4<Float>, _ y: SIMD4<Float>, _ z: SIMD4<Float>) { (self.x, self.y, self.z) = (x, y, z) }
  @inline(__always) func place(_ p: SIMD3<Float>) -> SIMD3<Float> { let q = SIMD4(p, 1); return [simd_dot(x, q), simd_dot(y, q), simd_dot(z, q)] }
  @inline(__always) func way(_ p: SIMD3<Float>) -> SIMD3<Float> { let q = SIMD4(p, 0); return [simd_dot(x, q), simd_dot(y, q), simd_dot(z, q)] }
  /// `v` times the matrix from the left: what a slope becomes on the other side of it.
  @inline(__always) func slope(_ v: SIMD3<Float>) -> SIMD3<Float> { let a = v.x * x + v.y * y + v.z * z; return [a.x, a.y, a.z] }
  @inline(__always) static func between(_ a: HairTurn, _ b: HairTurn, _ f: Float) -> HairTurn { HairTurn(a.x + f * (b.x - a.x), a.y + f * (b.y - a.y), a.z + f * (b.z - a.z)) }
}

/// Where everything that moves hair is at one moment, in the space that hair is moved in.
struct HairMoment: Sendable {
  /// What turned and moved the root of each guide, from its style.
  var roots: [HairTurn]
  /// Each obstacle's own space seen from where hair is, and the other way around.
  var into, out: [HairTurn]
}

/// The numbers of a move. As the shaders take them.
struct HairNumbers {
  var guides: UInt32 = 0, points: UInt32 = 0, obstacles: UInt32 = 0, bones: UInt32 = 0
  /// The tick that is gone to, and which part of the way between two moments it is.
  var tick: UInt32 = 0, spare: UInt32 = 0
  var from: Float = 0, to: Float = 1
  /// In w the seconds of a step.
  var gravity = SIMD4<Float>.zero
  /// In w how much of it comes and goes.
  var wind = SIMD4<Float>.zero
  /// How much air takes off the speed in a second, across a hair and along it, and what hairs around it and the body take.
  var rates = SIMD4<Float>.zero
  /// The cells of the grid, how strongly hair that is too dense is pushed apart, what is left of a bend's speed, and how large things are.
  var room = SIMD4<Float>.zero
}

/// What HairSolver.metal does, in Swift: slow, and easy to follow. The tests hold the two together.
///
/// Every guide is a chain of points. A step looks for where its points come to rest between their own way and all that pulls at them, bends and lengths included, by
/// solving for all points of the guide at once: down from the root and back up. So stiff hair needs no more rounds than soft hair.
enum HairKernel {
  /// How many steps a tick has, and how often each looks again.
  static let steps = 4, rounds = 2
  /// Whole numbers for a metre of hair, and for one that goes a metre a second.
  static let mass: Float = 1_048_576, speed: Float = 262_144

  @inline(__always) static func at(_ p: SIMD4<Float>) -> SIMD3<Float> { SIMD3(p.x, p.y, p.z) }

  static func numbers(_ guides: HairGuides, tick: Int, from: Float, to: Float, scale: Float, gravity: SIMD3<Float>) -> HairNumbers {
    let s = guides.settings, h: Float = 1 / Float(120 * steps)
    // A single hair falls 0.4 m/s fast.
    let air = 25 * s.air
    return HairNumbers(guides: UInt32(guides.count), points: UInt32(guides.points), obstacles: UInt32(guides.obstacles.count), bones: UInt32(guides.bones), tick: UInt32(tick),
                       from: from, to: to, gravity: SIMD4(gravity / scale, h), wind: SIMD4(s.wind / scale, s.gusts),
                       rates: [air, 0.1 * air, 40 * s.rub, 60 * s.rub], room: [guides.cell, 0.5 * s.volume, 0.02 * s.damping / h, scale])
  }

  // MARK: hairs that feel each other

  /// Mass and speed of all hair on a grid that repeats itself: four numbers for each cell. Whole ones, so that it does not matter who comes first.
  static func gather(_ places: [SIMD4<Float>], _ speeds: [SIMD4<Float>], _ beads: [HairBead], _ cell: Float) -> [Int32] {
    let n = HairGuides.grid
    var grid = [Int32](repeating: 0, count: 4 * n * n * n)
    for i in places.indices {
      let v = simd_clamp(at(speeds[i]), SIMD3(repeating: -20), SIMD3(repeating: 20)), m = beads[i].more.x
      corners(at(places[i]), cell) { c, w, _ in
        let a = m * w
        grid[4 * c] &+= Int32((a * mass).rounded(.toNearestOrEven))
        for d in 0..<3 { grid[4 * c + 1 + d] &+= Int32((a * v[d] * speed).rounded(.toNearestOrEven)) }
      }
    }
    return grid
  }
  /// The eight cells around a place, how much of each it has, and how that changes from place to place.
  @inline(__always) private static func corners(_ p: SIMD3<Float>, _ cell: Float, _ body: (Int, Float, SIMD3<Float>) -> Void) {
    let q = p / cell, low = q.rounded(.down), f = q - low, i = SIMD3<Int32>(low), last = Int32(HairGuides.grid - 1)
    for e in 0..<8 {
      let o = SIMD3<Int32>(Int32(e & 1), Int32(e >> 1 & 1), Int32(e >> 2)), c = (i &+ o) & SIMD3(repeating: last)
      let a = o.x == 1 ? f.x : 1 - f.x, b = o.y == 1 ? f.y : 1 - f.y, d = o.z == 1 ? f.z : 1 - f.z
      let index = Int(c.x) + HairGuides.grid * (Int(c.y) + HairGuides.grid * Int(c.z))
      body(index, a * b * d, SIMD3((o.x == 1 ? 1 : -1) * b * d, (o.y == 1 ? 1 : -1) * a * d, (o.z == 1 ? 1 : -1) * a * b) / cell)
    }
  }
  /// How dense hair is at a place, in metres of it per cubic metre, which way that grows, and how fast it goes.
  static func feel(_ grid: [Int32], _ p: SIMD3<Float>, _ cell: Float) -> (dense: Float, slope: SIMD3<Float>, speed: SIMD3<Float>) {
    var all: Float = 0, slope = SIMD3<Float>.zero, moved = SIMD3<Float>.zero
    corners(p, cell) { c, w, d in
      let m = Float(grid[4 * c]) / mass
      all += w * m
      slope += m * d
      moved += w * SIMD3(Float(grid[4 * c + 1]), Float(grid[4 * c + 2]), Float(grid[4 * c + 3])) / speed
    }
    let room = cell * cell * cell
    return (all / room, slope / room, all > 1e-9 ? moved / all : .zero)
  }

  // MARK: the body

  /// How far a place is outside of an obstacle or the skin, the way out, and how fast what is there goes.
  struct Near { var distance: Float, out: SIMD3<Float>, speed: SIMD3<Float> }

  @inline(__always) private static func share(_ s: HairObstacle.Share, _ p: SIMD3<Float>) -> Float {
    let most = SIMD3<Float>(s.count &- 1), near = simd_clamp((p - s.origin) / s.cell, .zero, most), low = simd_min(near.rounded(.down), most - 1), f = near - low
    let i = Int(low.x) + s.count.x * (Int(low.y) + s.count.y * Int(low.z)), y = s.count.x, z = s.count.x * s.count.y
    func row(_ j: Int) -> Float { s.values[j] + f.x * (s.values[j + 1] - s.values[j]) }
    let a = row(i) + f.y * (row(i + y) - row(i)), b = row(i + z) + f.y * (row(i + y + z) - row(i + z))
    return a + f.z * (b - a)
  }
  /// What the skin is like at a place: its bones together. Nil where none has a share.
  static func skin(_ guides: HairGuides, _ p: SIMD3<Float>, _ into: [HairTurn], _ before: [HairTurn], _ h: Float) -> Near? {
    var sum: Float = 0, far: Float = 0, slope = SIMD3<Float>.zero, speed = SIMD3<Float>.zero
    for j in 0..<guides.bones {
      let q = into[j].place(p), w = guides.obstacles[j].share.map { share($0, q) } ?? 1
      guard w > 0 else { continue }
      let near = guides.obstacles[j].body.sample(q)
      sum += w
      far += w * near.distance
      slope += w * into[j].slope(unit(near.way, or: [0, 1, 0]))
      speed += w * (p - before[j].place(q))
    }
    return sum > 1e-4 ? near(far / sum, slope / sum, speed / (sum * h)) : nil
  }
  static func beside(_ guides: HairGuides, _ j: Int, _ p: SIMD3<Float>, _ into: HairTurn, _ before: HairTurn, _ h: Float) -> Near {
    let q = into.place(p), at = guides.obstacles[j].body.sample(q)
    return near(at.distance, into.slope(unit(at.way, or: [0, 1, 0])), (p - before.place(q)) / h)
  }
  @inline(__always) private static func near(_ distance: Float, _ slope: SIMD3<Float>, _ speed: SIMD3<Float>) -> Near {
    let steep = max(simd_length(slope), 1e-9)
    return Near(distance: distance / steep, out: slope / steep, speed: speed)
  }

  // MARK: a tick

  /// The points of all guides and their speeds, two numbers after each other for every point, a tick later. `a` and `b` are the moments that it lies between.
  ///
  /// A root is where it is, and the points after it are kept as seen from it: so far from the middle of the scene, a place has no digits left for how a hair bends.
  static func move(_ guides: HairGuides, _ state: [SIMD4<Float>], _ a: HairMoment, _ b: HairMoment, _ s: HairNumbers) -> [SIMD4<Float>] {
    let n = guides.points, old = state
    let grid = gather(places(old, n), guides.beads.indices.map { old[2 * $0 + 1] }, guides.beads, guides.cell)
    return filled(old.count, .zero, by: 8 * 2 * n) { range, out in
      for g in range.lowerBound / (2 * n)..<range.upperBound / (2 * n) {
        let moved = move(guides, g, Array(old[2 * g * n..<2 * (g + 1) * n]), grid, a, b, s)
        for k in 0..<2 * n { out[2 * g * n + k] = moved[k] }
      }
    }
  }
  /// Where the points are, each on its own.
  static func places(_ state: some RandomAccessCollection<SIMD4<Float>>, _ n: Int) -> [SIMD4<Float>] {
    (0..<state.count / 2).map { i in
      let p = state[state.index(state.startIndex, offsetBy: 2 * i)]
      return i % n == 0 ? p : p + state[state.index(state.startIndex, offsetBy: 2 * (i - i % n))]
    }
  }
  /// Hair at rest, that goes along with its root already.
  static func begun(_ guides: HairGuides, _ a: HairMoment, _ b: HairMoment, _ s: HairNumbers) -> [SIMD4<Float>] {
    let n = guides.points, time = s.to - s.from
    return (0..<2 * guides.beads.count).map { i in
      let g = i / 2 / n, p = at(guides.beads[i / 2].place), root = at(guides.beads[g * n].place)
      let from = HairTurn.between(a.roots[g], b.roots[g], s.from), to = HairTurn.between(a.roots[g], b.roots[g], s.to)
      if i % 2 == 1 { return SIMD4((to.place(p) - from.place(p)) * (time > 0 ? 120 : 0), 0) }
      return SIMD4(i / 2 % n == 0 ? from.place(p) : from.way(p - root), 0)
    }
  }

  @inline(__always) private static func outer(_ a: SIMD3<Float>, _ s: Float) -> simd_float3x3 { simd_float3x3(s * a.x * a, s * a.y * a, s * a.z * a) }
  /// Of a matrix that is the same across its corner.
  @inline(__always) private static func inverse(_ m: simd_float3x3) -> simd_float3x3 {
    let (a, b, c) = m.columns, z = simd_cross(a, b), s = 1 / simd_dot(z, c)
    return simd_float3x3(s * simd_cross(b, c), s * simd_cross(c, a), s * z)
  }
  @inline(__always) private static func even(_ s: Float) -> simd_float3x3 { simd_float3x3(diagonal: [s, s, s]) }

  private static func move(_ guides: HairGuides, _ g: Int, _ state: [SIMD4<Float>], _ grid: [Int32], _ a: HairMoment, _ b: HairMoment, _ s: HairNumbers) -> [SIMD4<Float>] {
    let n = guides.points, h = s.gravity.w, beads = guides.beads[g * n..<(g + 1) * n], first = g * n
    var x = (0..<n).map { at(state[2 * $0]) }, v = (0..<n).map { at(state[2 * $0 + 1]) }, foot = x[0]
    x[0] = .zero
    let rootA = a.roots[g], rootB = b.roots[g], start = at(beads[first].place), next = at(beads[first + 1].place) - start

    // What the hair around does stays the same for the tick.
    var push = [SIMD3<Float>](repeating: .zero, count: n), along = push
    for k in 2..<n {
      let near = feel(grid, foot + x[k], s.room.x), usual = max(beads[first + k].more.z, 1e-3)
      along[k] = near.speed
      var a = -s.room.y * min(max(near.dense / usual - 1.05, 0), 2) / usual * near.slope
      let much = simd_length(a)
      if much > 50 { a *= 50 / much }
      push[k] = a
    }
    // The wind comes in gusts that go through the hair.
    let time = Float(s.tick) / 120, way = unit(at(s.wind), or: .zero)
    let gust = wander(77, 1.5 * time - 2 * simd_dot(foot, way))
    let wind = at(s.wind) + s.wind.w * simd_length(at(s.wind)) * SIMD3(gust.x, 0.5 * gust.y, gust.z)

    for step in 0..<steps {
      let f0 = s.from + (s.to - s.from) * Float(step) / Float(steps), f1 = s.from + (s.to - s.from) * Float(step + 1) / Float(steps)
      let before = HairTurn.between(rootA, rootB, f0), root = HairTurn.between(rootA, rootB, f1)
      let into = guides.obstacles.indices.map { HairTurn.between(a.into[$0], b.into[$0], f1) }, was = guides.obstacles.indices.map { HairTurn.between(a.out[$0], b.out[$0], f0) }
      // How each bend and each hold was, for what slows them down.
      let (bent, held) = bends(beads, first, x, before)
      let now = root.place(start), old = x.map { $0 + (foot - now) }
      foot = now
      for k in 2..<n { x[k] = old[k] + h * v[k] }
      x[1] = root.way(next)
      let aim = x
      for _ in 0..<rounds { solve(guides, first, &x, foot, old, aim, root, bent, held, push, along, wind, into, was, s) }
      // Nothing stays in the body.
      for k in 2..<n {
        if let near = skin(guides, foot + x[k], into, was, h), near.distance < beads[first + k].more.y { x[k] += (beads[first + k].more.y - near.distance) * near.out }
        for j in guides.bones..<guides.obstacles.count {
          let near = beside(guides, j, foot + x[k], into[j], was[j], h), gap = max(guides.settings.gap, beads[first + k].more.y)
          if near.distance < gap { x[k] += (gap - near.distance) * near.out }
        }
      }
      for k in 0..<n { v[k] = (x[k] - old[k]) / h }
    }
    return (0..<2 * n).map { $0 == 0 ? SIMD4(foot, 0) : $0 % 2 == 0 ? SIMD4(x[$0 / 2], 0) : SIMD4(v[$0 / 2], 0) }
  }

  /// The frame of the first piece of a hair, `d` along it now.
  private static func start(_ bead: HairBead, _ d: SIMD3<Float>, _ root: HairTurn) -> HairFrame {
    let frame = HairFrame.start(at(bead.way)), x = unit(d, or: frame.x), y = root.way(frame.y)
    return HairFrame(x: x, y: unit(y - simd_dot(y, x) * x, or: HairFrame.start(x).y))
  }
  /// How far each piece is from where its bend and its hold want it.
  private static func bends(_ beads: ArraySlice<HairBead>, _ first: Int, _ x: [SIMD3<Float>], _ root: HairTurn) -> ([SIMD3<Float>], [SIMD3<Float>]) {
    var bent = [SIMD3<Float>](repeating: .zero, count: x.count), held = bent, frame = start(beads[first], x[1], root), last = x[1] / beads[first].place.w
    for i in 1..<x.count - 1 {
      let bead = beads[first + i], e = (x[i + 1] - x[i]) / bead.place.w
      bent[i] = e - HairFrame.turn(from: frame.x, to: frame.world(at(bead.way))) * last
      held[i] = e - root.way(at(bead.hold))
      last = e
      frame = frame.turned(to: unit(e, or: frame.x))
    }
    return (bent, held)
  }

  /// Goes to where all forces come to nothing, as they are close to `x`.
  ///
  /// What it looks for is how each piece changes, not each point: a stiff bend then only says that a piece turns as the one before does, and no large numbers have to
  /// cancel out. From the tip to the root it works out what all hair beyond a piece wants, as a sum of squares in how far the piece's near end moves and how the piece
  /// changes; and from the root to the tip what comes of it.
  private static func solve(_ guides: HairGuides, _ first: Int, _ x: inout [SIMD3<Float>], _ foot: SIMD3<Float>, _ old: [SIMD3<Float>], _ aim: [SIMD3<Float>], _ root: HairTurn,
                            _ bent: [SIMD3<Float>], _ held: [SIMD3<Float>], _ push: [SIMD3<Float>], _ along: [SIMD3<Float>], _ wind: SIMD3<Float>,
                            _ into: [HairTurn], _ was: [HairTurn], _ s: HairNumbers) {
    let n = x.count, h = s.gravity.w, slow = s.room.z, beads = guides.beads
    // How each piece wants to turn from the one before.
    var turns = [simd_float3x3](repeating: simd_float3x3(), count: n), frame = start(beads[first], x[1], root)
    for i in 1..<n - 1 {
      turns[i] = HairFrame.turn(from: frame.x, to: frame.world(at(beads[first + i].way)))
      frame = frame.turned(to: unit(x[i + 1] - x[i], or: frame.x))
    }
    // How a piece changes: `still`, less `byEnd` of how its near end moves, and `byLast` of how the one before changes.
    var still = [SIMD3<Float>](repeating: .zero, count: n), byEnd = turns, byLast = turns
    /// What is beyond the far end: by how that end moves (v) and how the piece before it changes (p).
    var vv = simd_float3x3(), vp = vv, pp = vv, jv = SIMD3<Float>.zero, jp = jv
    for i in (1..<n - 1).reversed() {
      let k = i + 1, bead = beads[first + i], tip = beads[first + k], l = bead.place.w, before = beads[first + i - 1].place.w
      let d = x[k] - x[i], long = max(simd_length(d), 1e-9), way = d / long, e = d / l
      // The point at its far end.
      let m = tip.more.x, speed = (x[k] - old[k]) / h, across = m * s.rates.x, less = across - m * s.rates.y, near = m * s.rates.z, off = speed - wind
      var force = m * (at(s.gravity) + push[k]) - (m / (h * h)) * (x[k] - aim[k]) - across * off + less * simd_dot(way, off) * way - near * (speed - along[k])
      var A = even(m / (h * h) + (across + near) / h) + outer(way, -less / h)
      func touch(_ hit: Near, _ room: Float) {
        guard hit.distance < room else { return }
        let stiff = 4e6 * m, rub = m * s.rates.w, slide = speed - hit.speed
        force += stiff * (room - hit.distance) * hit.out - rub * (slide - simd_dot(slide, hit.out) * hit.out)
        A += outer(hit.out, stiff - rub / h) + even(rub / h)
      }
      if let hit = skin(guides, foot + x[k], into, was, h) { touch(hit, tip.more.y) }
      for j in guides.bones..<guides.obstacles.count { touch(beside(guides, j, foot + x[k], into[j], was[j], h), max(guides.settings.gap, tip.more.y)) }
      // Its length, its hold and its bend.
      let keep = bead.more.w, loose = keep * max(1 - l / long, 0), c = bead.hold.w * (1 + slow), b = bead.way.w * (1 + slow)
      let own = keep * (long - l) * way + (c * (e - root.way(at(bead.hold))) - bead.hold.w * slow * held[i]) / l
      let bend = (b * (e - turns[i] * ((x[i] - x[i - 1]) / before)) - bead.way.w * slow * bent[i]) / l
      let P = A + vv, X = P + vp, Q = X + vp.transpose + pp + outer(way, keep - loose) + even(loose + c / (l * l))
      let wu = jv - force, wq = wu + jp + own
      let stiff = b / (l * l), D = inverse(Q + even(stiff)), T = (l / before) * turns[i], all = D * (bend + wq)
      still[i] = -all
      byEnd[i] = D * X.transpose
      byLast[i] = stiff * D * T
      vv = P - X * byEnd[i]
      vp = X * byLast[i]
      pp = T.transpose * (Q * byLast[i])
      jv = wu - X * all
      jp = T.transpose * (wq - Q * all)
    }
    var end = SIMD3<Float>.zero, change = end
    for i in 1..<n - 1 {
      change = still[i] - byEnd[i] * end + byLast[i] * change
      end += change
      x[i + 1] += end
    }
  }

  // MARK: all hairs along

  /// What turned and moved every bead of the guides, from the style to where it is now.
  static func turns(_ guides: HairGuides, _ state: [SIMD4<Float>], _ now: HairMoment) -> [HairTurn] {
    let n = guides.points
    return (0..<guides.count).flatMap { g -> [HairTurn] in
      let rest = (0..<n).map { at(guides.beads[g * n + $0].place) }, x = (0..<n).map { $0 == 0 ? .zero : at(state[2 * (g * n + $0)]) }, foot = at(state[2 * g * n])
      let a = frames(rest, HairFrame.start(at(guides.beads[g * n].way))), b = frames(x, start(guides.beads[g * n], x[1], now.roots[g]))
      return (0..<n).map { k in
        let turn = b[k] * a[k].transpose, off = foot + x[k] - turn * rest[k]
        return HairTurn(simd_float4x4(SIMD4(turn.columns.0, 0), SIMD4(turn.columns.1, 0), SIMD4(turn.columns.2, 0), SIMD4(off, 1)))
      }
    }
  }
  /// How a hair lies at each of its points, between the pieces before and after it.
  private static func frames(_ p: [SIMD3<Float>], _ start: HairFrame) -> [simd_float3x3] {
    var frame = start
    return p.indices.map { k in
      let before = frame
      if k > 0, k + 1 < p.count { frame = frame.turned(to: unit(p[k + 1] - p[k], or: frame.x)) }
      let x = unit(before.x + frame.x, or: frame.x), sum = before.y + frame.y, y = unit(sum - simd_dot(sum, x) * x, or: HairFrame.start(x).y)
      return simd_float3x3(x, y, simd_cross(x, y))
    }
  }

  /// Every hair where its guides have gone: `into` takes it to where guides are moved, and `out` from there to what the hair is drawn in. `skin` has the points that the
  /// holds name, there too, or none.
  static func carry(_ hair: HairStrands, _ follow: Groomed.Follow, _ guides: HairGuides, _ turns: [HairTurn], _ now: HairMoment, _ skin: [SIMD3<Float>], _ into: HairTurn,
                    _ out: HairTurn) -> [SIMD4<Float>] {
    let n = hair.points, stride = hair.stride, each = guides.points
    return hair.read { all in
      let from = Shared(UnsafeMutableBufferPointer(mutating: all))
      return filled(hair.count * n, .zero, by: 256 * n) { range, to in
        for h in range.lowerBound / n..<range.upperBound / n {
          let seat = follow.seats[h], isRod = seat.guides.w > 0, chain = follow.chain(seat), lead = chain * each, tie = seat.normal.w
          func held(_ q: SIMD3<Float>) -> SIMD3<Float> {
            let hold = follow.holds[h], a = skin[Int(hold.a)]
            return a + hold.u * (skin[Int(hold.b)] - a) + hold.v * (skin[Int(hold.c)] - a) - q
          }
          var j = 0, f: Float = 0, off = SIMD3<Float>.zero, x: Float = 0, last = SIMD3<Float>.zero
          for k in 0..<n {
            let old = from.all[h * stride + 1 + k], p = into.place(at(old))
            var q = SIMD3<Float>.zero
            if k > 0 { x += simd_distance(p, last) }
            last = p
            if tie > 0, x < tie {
              // From the skin over to where it is tied.
              for e in 0..<3 where seat.weights[e] > 0 { q += seat.weights[e] * now.roots[follow.first + Int(seat.guides[e])].place(p) }
              if k == 0, !skin.isEmpty { off = held(q) }
              q += off
              q += smooth(x / tie) * (now.roots[chain].place(p) - q)
            } else {
              // How far along its guide it is: never back.
              while true {
                let a = at(guides.beads[lead + j].place), d = at(guides.beads[lead + j + 1].place) - a, now = simd_dot(p - a, d) / max(simd_dot(d, d), 1e-12)
                if now > 1, j + 2 < each { j += 1; f = 0; continue }
                f = min(max(max(now, f), 0), 1)
                break
              }
              if isRod { q = HairTurn.between(turns[lead + j], turns[lead + j + 1], f).place(p) } else {
                for e in 0..<3 where seat.weights[e] > 0 {
                  let i = Int(seat.guides[e]) * each + j
                  q += seat.weights[e] * HairTurn.between(turns[i], turns[i + 1], f).place(p)
                }
              }
              if tie == 0 {
                if k == 0, !skin.isEmpty { off = held(q) }
                q += off
              }
            }
            if k > 0 {
              let want = min(0.0005, 0.1 * x)
              if let near = Self.skin(guides, q, now.into, now.out, 1), near.distance < want { q += (want - near.distance) * near.out }
              for o in guides.bones..<guides.obstacles.count {
                let near = beside(guides, o, q, now.into[o], now.out[o], 1)
                if near.distance < 0.0005 { q += (0.0005 - near.distance) * near.out }
              }
            }
            to[h * n + k] = SIMD4(out.place(q), old.w)
          }
        }
      }
    }
  }
}

/// Moves hair on the processor.
enum HairProcessor {
  static func begin(_ guides: HairGuides, _ a: HairMoment, _ b: HairMoment, _ s: HairNumbers) -> HairState { HairState(HairKernel.begun(guides, a, b, s)) }
  static func move(_ guides: HairGuides, _ state: HairState, _ a: HairMoment, _ b: HairMoment, _ ticks: [HairNumbers]) -> (HairState, Double) {
    (HairState(ticks.reduce(state.memory!) { HairKernel.move(guides, $0, a, b, $1) }), 0)
  }
  static func carry(_ hair: Groomed, _ guides: HairGuides, _ state: HairState, _ now: HairMoment, _ skin: [SIMD3<Float>], _ into: HairTurn, _ out: HairTurn) throws -> HairStrands {
    try HairStrands(HairKernel.carry(hair.strands, hair.follow, guides, HairKernel.turns(guides, state.memory!, now), now, skin, into, out), perHair: hair.strands.points)
  }
}
