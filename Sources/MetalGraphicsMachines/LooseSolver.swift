import Foundation
import simd

/// The things that lie about around a vehicle. Whatever touches gives a little, as the springs of its tyres do, so that
/// what one gets the other loses at the same moment. Shapes are compared again only when they have moved a few millimetres
/// towards each other. What lies still sleeps and costs nothing until something touches it.
///
/// All it goes by is in its state: every tick begins by looking at everything anew.
///
/// Wheels roll on these things by their tyres, as on the ground: `GroundPlan` has a piece for each. Here a wheel only pushes with its side.
final class LooseSolver {
  /// Where it is and how it moves: its centre of mass, its turn, both speeds in the world, and how long it has been still.
  static let size = 14
  private static let turn = 3, flow = 7, spin = 10, still = 13
  /// Seconds after which it sleeps, and the speed below which it counts as still.
  private static let rests = 0.4, calm = 0.02
  /// How fast a contact swings, in rad/s: a thing of any weight sinks 0.015 mm into the ground. What others lead begins every tick anew where they have it, so there it has to bear a wheel at once:
  /// a brick of 4 kg gives by 0.2 mm under 2,000 N.
  private static let stiff = 800.0, stiffer = 1600.0
  /// Contacts are found this far ahead, and looked for again after moving a little less.
  private static let ahead = 0.004, again = 0.003
  /// What is drawn inside something else comes out slowly: past the depth at which a contact alone would throw it out at this
  /// speed, in m/s, it is ten times softer.
  private static let gentle = 0.5
  /// In m/s.
  private static let away = 3.0

  struct Thing {
    let hull: HullShape?
    let radius, mass: Double
    /// Where the centre of mass is in its own drawing, how it weighs against turning, and the inverse.
    let center: V3, inertia, light: M3
    let grip, bounce, calm: Double
    let place: V3, facing: simd_quatd, speed, spin: V3
    let pushes: [MachineLoose.Push]
    /// The box around it: its middle seen from the centre of mass, and how far it reaches to each side.
    let middle, half: V3
  }
  /// How something moves: a place of it is at `origin + turn * x`, and goes at `flow + spin × (place - pivot)`.
  struct Frame {
    var origin = V3.zero, turn = M3(1), flow = V3.zero, spin = V3.zero, pivot = V3.zero
    @inline(__always) func speed(_ x: V3) -> V3 { flow + simd_cross(spin, x - pivot) }
  }
  private enum Other: Equatable { case thing(Int), level, piece(Int), hull(Int) }
  private struct Contact {
    /// In the frames of both, and the normal in the other's: towards the first.
    var one, two, normal: V3
    /// N/m, N·s/m, the depth from which it is softer, the mass that friction has to stop, and the friction.
    var rate = 0.0, calm = 0.0, soft = 0.0, hold = 0.0, grip = 0.0
  }
  private struct Pair {
    let one: Int
    let two: Other
    /// How far they may still move before they are compared again.
    var left = 0.0
    /// How deep they are in each other by themselves where others lead them: only what is deeper pushes them apart.
    var rest = 0.0
    var contacts = [Contact]()
  }

  let count: Int
  /// All of them, and at the end the seconds since they began.
  let state: UnsafeMutablePointer<Double>
  var stateSize: Int { count * Self.size + 1 }
  private var clock: Double {
    get { state[count * Self.size] }
    set { state[count * Self.size] = newValue }
  }
  private let things: [Thing]
  /// The solids of the vehicle, each in the space of one of its `frames`, the first of which is that of its frame. A wheel's has
  /// an axle along which alone it pushes.
  private let hulls: [HullShape], solids: [(frame: Int, axle: V3?)], bodies: [V3]
  private let ground: GroundPlan
  private let gravity, up: V3
  private let bursts: [MachineBurst]
  /// The triangles of each piece of ground: the normals across their three sides, or their own where nothing follows.
  private let across: [[(V3, V3, V3)]]
  /// What stands among those that are only here for a tick, or goes its way whatever pushes it. The ground has them after the loose ones.
  private var fixed = [(frame: Frame, moves: Bool, form: MachineForm)]()
  /// Which of those that are only here for a tick each is, the loose ones first, and what it got, about its middle. Empty for things that lie about for good.
  private var order = [Int](), got = [MachinePush]()
  private var isLed: Bool { !order.isEmpty }
  private var frames: [Frame]
  private var force, torque: [V3]
  private var pairs = [Pair]()
  private var crowd: [Int]
  /// How far each may move before everything is looked at anew, and the vehicle.
  private var reach: [Double], reachVehicle = 0.0
  /// The vehicle: its frame and those of its wheels, what weighs there, and what the things do to it, in the world and about its frame's origin.
  private var vehicle: [Frame]
  private var bulk = (mass: 1.0, center: V3.zero, light: M3(1))
  private(set) var push = V3.zero, moment = V3.zero
  private var stale = true, span = 1 / 120.0
  /// While a machine settles before the first tick, nothing else moves.
  var frozen = false
  /// Comparisons of two shapes since it was made, to be measured.
  private(set) var compared = 0
  /// By thing, N·s that threw it while something touched it, while somebody listens. Whoever does sets them to 0.
  private var heard: UnsafeMutablePointer<Double>?
  func hear() -> UnsafeMutablePointer<Double> {
    if let heard { return heard }
    let p = UnsafeMutablePointer<Double>.allocate(capacity: max(1, count))
    p.initialize(repeating: 0, count: max(1, count))
    heard = p
    return p
  }
  /// Where their centres of mass are.
  var places: [V3] { frames.map(\.origin) }

  init(
    _ loose: [MachineLoose], bursts: [MachineBurst] = [], solids bumpers: [(frame: Int, axle: V3?, points: [V3])], ground: GroundPlan, gravity: V3
  ) throws {
    self.ground = ground
    self.gravity = gravity
    self.bursts = bursts
    up = simd_length(gravity) > 0 ? -simd_normalize(gravity) : [0, 1, 0]
    count = loose.count
    things = try loose.map(Self.thing)
    hulls = try bumpers.map { try HullShape($0.points, name: "A solid of the vehicle") }
    solids = bumpers.map { ($0.frame, $0.axle) }
    bodies = hulls.map(\.center)
    vehicle = .init(repeating: .init(), count: 1 + (bumpers.map(\.frame).max() ?? 0))
    try ground.hold(things.map { t in (t.hull.map { ($0.points, $0.triangles) } ?? HullShape.ball(t.radius), min(1.2, t.grip / 0.6)) })
    across = ground.pieces[..<ground.fixed].map { Self.neighbours($0.tree) }
    state = .allocate(capacity: loose.count * Self.size + 1)
    state.initialize(repeating: 0, count: loose.count * Self.size + 1)
    frames = .init(repeating: .init(), count: count)
    force = .init(repeating: .zero, count: count)
    torque = force
    crowd = .init(repeating: 0, count: count)
    reach = .init(repeating: 0, count: count)
    reset()
  }
  /// A side of the vehicle that pushes along its axle alone.
  struct Side { let hull: HullShape, frame: Int, axle: V3 }
  /// Things that others lead and that are near the wheels in one tick, in place of `own`, which has none. They go by themselves for as long as it lasts, on the ground and against each other, and
  /// `given` is what they got from the vehicle. Its seconds are `pace` times as long as those of whoever leads them.
  init(near all: [MachineNear], pace: Double, sides: [Side], in own: LooseSolver) {
    (ground, gravity, up, across, bursts) = (own.ground, own.gravity, own.up, own.across, [])
    let loose = all.indices.filter { all[$0].isLoose }, others = all.indices.filter { !all[$0].isLoose }
    order = loose + others
    got = .init(repeating: MachinePush(), count: all.count)
    count = loose.count
    let l = log(1e-3), calm = -l / (.pi * .pi + l * l).squareRoot()
    /// Where the middle is that its form has, and how that goes.
    func frame(_ t: MachineNear) -> Frame {
      let turn = t.turn.double, arm = turn.act(t.form.center), x = V3(t.place) + arm, w = V3(t.spin) / pace
      return Frame(origin: x, turn: M3(turn), flow: V3(t.speed) / pace + simd_cross(w, arm), spin: w, pivot: x)
    }
    things = loose.map { i in
      let t = all[i], f = t.form, inertia = M3(diagonal: V3(t.inertia)), at = frame(t)
      return Thing(
        hull: f.hull, radius: f.radius, mass: Double(t.mass), center: f.center, inertia: inertia, light: inertia.inverse, grip: Double(t.grip), bounce: 0, calm: calm, place: V3(t.place),
        facing: t.turn.double, speed: at.flow, spin: at.spin, pushes: [], middle: f.middle, half: f.half)
    }
    fixed = others.map { i in
      let f = frame(all[i])
      return (f, f.flow != .zero || f.spin != .zero, all[i].form)
    }
    hulls = sides.map(\.hull)
    solids = sides.map { ($0.frame, $0.axle) }
    bodies = hulls.map(\.center)
    vehicle = .init(repeating: .init(), count: 1 + (sides.map(\.frame).max() ?? 0))
    ground.lay(order.map { (all[$0].form.tree, min(1.2, Double(all[$0].grip) / 0.6)) })
    state = .allocate(capacity: count * Self.size + 1)
    state.initialize(repeating: 0, count: count * Self.size + 1)
    frames = .init(repeating: .init(), count: count)
    force = .init(repeating: .zero, count: count)
    torque = force
    crowd = .init(repeating: 0, count: count)
    reach = .init(repeating: 0, count: count)
    reset()
    for k in fixed.indices { ground.put(count + k, fixed[k].frame) }
  }
  deinit {
    state.deallocate()
    heard?.deallocate()
  }
  /// What each of those that are near the wheels got so far, in the order in which they were given.
  var given: [MachinePush] {
    var out = got
    for (k, i) in order.enumerated() {
      let (turn, center) = k < count ? (M3(things[k].facing), things[k].center) : (fixed[k - count].frame.turn, fixed[k - count].form.center)
      let g = got[k], arm = turn * center
      out[i] = MachinePush(push: g.push, twist: g.twist + simd_cross(arm, g.push), held: g.held, bound: g.bound + simd_cross(arm, g.held))
    }
    return out
  }
  /// Whether anything goes on here, or can push the vehicle.
  var isBusy: Bool { count > 0 || fixed.contains(where: \.moves) }

  static func thing(_ s: MachineLoose) throws -> Thing {
    guard s.mass > 0, s.mass.isFinite, s.grip >= 0, (0...1).contains(s.bounce) else { throw MachineError("\(s.name) needs a mass, a grip of zero or more and a bounce of 0 to 1.") }
    let l = log(max(1e-3, s.bounce)), calm = -l / (.pi * .pi + l * l).squareRoot()
    func made(_ hull: HullShape?, _ radius: Double, _ center: V3, _ inertia: M3) -> Thing {
      let (low, high) = hull.map { h in h.points.reduce((h.points[0], h.points[0])) { (simd_min($0.0, $1), simd_max($0.1, $1)) } } ?? (center - radius, center + radius)
      return Thing(
        hull: hull, radius: radius, mass: s.mass, center: center, inertia: inertia, light: inertia.inverse, grip: s.grip, bounce: s.bounce, calm: calm, place: s.place,
        facing: simd_normalize(s.turn), speed: s.speed, spin: s.spin, pushes: s.pushes, middle: (low + high) / 2 - center, half: (high - low) / 2)
    }
    switch s.shape {
    case .hull(let points):
      let h = try HullShape(points, name: s.name)
      return made(h, h.radius, h.center, h.inertia * s.mass)
    case .ball(let center, let radius):
      guard radius > 0.005 else { throw MachineError("\(s.name) is too small to be loose.") }
      return made(nil, radius, center, M3(diagonal: V3(repeating: 0.4 * s.mass * radius * radius)))
    }
  }

  /// What the whole vehicle weighs, and against turning.
  func weigh(_ mass: Double, _ center: V3, _ inertia: M3) { bulk = (mass, center, inertia.inverse) }

  // MARK: State

  func reset() {
    clock = 0
    for (i, t) in things.enumerated() {
      let s = state + i * Self.size, x = t.place + t.facing.act(t.center)
      (s[0], s[1], s[2]) = (x.x, x.y, x.z)
      (s[3], s[4], s[5], s[6]) = (t.facing.imag.x, t.facing.imag.y, t.facing.imag.z, t.facing.real)
      for k in 0..<3 { (s[Self.flow + k], s[Self.spin + k]) = (t.speed[k], t.spin[k]) }
      s[Self.still] = 0
    }
    seat()
  }
  func save(into p: UnsafeMutablePointer<Double>) { p.update(from: state, count: stateSize) }
  func load(from p: UnsafePointer<Double>) {
    state.update(from: p, count: stateSize)
    seat()
  }
  private func seat() {
    for i in 0..<count { seat(i) }
    stale = true
  }
  @inline(__always) private func vector(_ i: Int, _ at: Int) -> V3 { let s = state + i * Self.size + at; return V3(s[0], s[1], s[2]) }
  @inline(__always) private func seat(_ i: Int) {
    let s = state + i * Self.size + Self.turn, x = vector(i, 0)
    frames[i] = Frame(origin: x, turn: M3(simd_quatd(ix: s[0], iy: s[1], iz: s[2], r: s[3])), flow: vector(i, Self.flow), spin: vector(i, Self.spin), pivot: x)
    ground.put(i, frames[i])
  }
  @inline(__always) func sleeps(_ i: Int) -> Bool { state[i * Self.size + Self.still] >= Self.rests }
  private func wake(_ i: Int) {
    if sleeps(i) { stale = true }
    state[i * Self.size + Self.still] = 0
  }
  /// Where each is drawn.
  func read() -> [MachinePlacement] {
    (0..<count).map { i in
      let s = state + i * Self.size + Self.turn, q = simd_quatd(ix: s[0], iy: s[1], iz: s[2], r: s[3])
      return MachinePlacement(position: vector(i, 0) - q.act(things[i].center), turn: q)
    }
  }
  /// The momentum of all, for tests.
  var momentum: V3 { (0..<count).reduce(.zero) { $0 + frames[$1].flow * things[$1].mass } }

  // MARK: Steps

  /// Begins a tick, or whatever time passes until the next call.
  func begin(_ seconds: Double) {
    span = seconds
    stale = true
  }
  /// Finds out what is near what, and how far everything may go until this is asked again.
  private func look() {
    stale = false
    // Those that others lead begin at 0.
    let begins = clock == 0, deep = isLed && !begins ? pairs.filter { $0.rest < 0 } : []
    pairs.removeAll(keepingCapacity: true)
    let body = vehicle[0], fast = simd_length(body.flow) + simd_length(body.spin) * 2.5, up = ground.up
    reachVehicle = fast * span * 1.2 + 0.01
    for i in 0..<count { reach[i] = simd_length(frames[i].flow) * span * 1.2 + 0.01 }
    let bumpers = hulls.indices.map { k in (vehicle[solids[k].frame].origin + vehicle[solids[k].frame].turn * bodies[k], hulls[k].radius + reachVehicle) }
    for i in 0..<count {
      let x = frames[i].origin, r = things[i].radius + reach[i], awake = !sleeps(i)
      for (k, b) in bumpers.enumerated() where simd_distance(b.0, x) < r + b.1 { pairs.append(Pair(one: i, two: .hull(k))) }
      for j in 0..<i where (awake || !sleeps(j)) && simd_distance(frames[j].origin, x) < r + things[j].radius + reach[j] { pairs.append(Pair(one: i, two: .thing(j))) }
      guard awake else { continue }
      if simd_dot(x, up) - ground.level < r { pairs.append(Pair(one: i, two: .level)) }
      func meet(_ k: Int) {
        let p = ground.pieces[k], c = p.turn.transpose * (x - p.move), wide = r + 0.05
        if all(c - wide .<= p.tree.upper), all(c + wide .>= p.tree.lower) { pairs.append(Pair(one: i, two: .piece(k))) }
      }
      for k in 0..<ground.fixed where !ground.pieces[k].gone { meet(k) }
      for k in fixed.indices { meet(ground.fixed + count + k) }
    }
    for k in pairs.indices {
      compare(k)
      guard isLed else { continue }
      if case .hull = pairs[k].two { continue }
      pairs[k].rest = begins ? min(0, touches.reduce(0) { min($0, $1.gap) }) : deep.first { $0.one == pairs[k].one && $0.two == pairs[k].two }?.rest ?? 0
    }
    count(pairs)
  }
  private func count(_ pairs: [Pair]) {
    for i in 0..<count { crowd[i] = 0 }
    for p in pairs where !p.contacts.isEmpty {
      crowd[p.one] += 1
      if case .thing(let j) = p.two { crowd[j] += 1 }
    }
  }
  @inline(__always) private func frame(_ o: Other) -> Frame {
    switch o {
    case .thing(let i): return frames[i]
    case .level: return Frame()
    case .piece(let k): return ground.frame(k)
    case .hull(let k):
      var f = vehicle[solids[k].frame]
      f.origin += f.turn * bodies[k]
      return f
    }
  }

  /// What everything that touches does to each other now, in a step of `h`. `frames` are the vehicle's.
  func act(_ h: Double, vehicle frames: (Int) -> Frame) {
    for i in 0..<count { (force[i], torque[i]) = (.zero, .zero) }
    (push, moment) = (.zero, .zero)
    guard !frozen, count > 0 else { return }
    for k in vehicle.indices { vehicle[k] = frames(k) }
    if stale { look() }
    var changed = false
    for k in pairs.indices {
      let i = pairs[k].one, a = self.frames[i], b = frame(pairs[k].two)
      let runs = simd_length(a.flow - b.speed(a.origin)) + (simd_length(a.spin) + simd_length(b.spin)) * things[i].radius
      pairs[k].left -= runs * h
      if pairs[k].left < 0 {
        let had = pairs[k].contacts.isEmpty
        compare(k)
        changed = changed || had != pairs[k].contacts.isEmpty
      }
    }
    if changed { count(pairs) }
    for k in pairs.indices where !pairs[k].contacts.isEmpty { touch(k, h) }
    let body = vehicle[0]
    reachVehicle -= (simd_length(body.flow) + simd_length(body.spin) * 2.5) * h
    if reachVehicle < 0 { stale = true }
  }
  @inline(__always) private func touch(_ k: Int, _ h: Double) {
    let i = pairs[k].one, other = pairs[k].two, a = frames[i], b = frame(other), ball = things[i].hull == nil
    var most = crowd[i]
    if case .thing(let j) = other { most = max(most, crowd[j]) }
    let ease = min(1, 2 / Double(max(1, most)))
    for c in pairs[k].contacts {
      let n = b.turn * c.normal, xb = b.origin + b.turn * c.two, xa = ball ? a.origin - n * things[i].radius : a.origin + a.turn * c.one
      let gap = simd_dot(xa - xb, n) - pairs[k].rest
      guard gap < 1e-3 else { continue }
      let v = a.speed(xa) - b.speed(xb), closing = simd_dot(v, n), slides = v - n * closing, fast = simd_length(slides)
      if fast + abs(closing) > 2 * Self.calm {
        wake(i)
        if case .thing(let j) = other { wake(j) }
      }
      guard gap < 0 else { continue }
      let deep = -gap, spring = c.rate * (min(deep, c.soft) + 0.1 * max(0, deep - c.soft))
      let size = ease * (spring - c.calm * closing)
      guard size > 0 else { continue }
      var f = n * size
      if fast > 1e-12 { f -= slides * (min(c.grip * size, ease * c.hold * fast / h) / fast) }
      force[i] += f
      torque[i] += simd_cross(xa - a.origin, f)
      if ball {
        // What it rolls on gives.
        let w = simd_length(a.spin)
        if w > 1e-9 {
          let slows = a.spin * (min(0.01 * size * things[i].radius, 0.3 * things[i].inertia[0][0] * w / h) / w)
          torque[i] -= slows
          if isLed { got[i].bound -= slows * h }
        }
      }
      switch other {
      case .thing(let j):
        force[j] -= f
        torque[j] -= simd_cross(xb - b.origin, f)
        if isLed {
          bear(i, f * h, at: xa)
          bear(j, -f * h, at: xb)
        }
      case .hull:
        push -= f
        moment -= simd_cross(xb - vehicle[0].origin, f)
        if isLed { give(i, f * h, at: xa) }
      case .level, .piece:
        if isLed { bear(i, f * h, at: xa) }
      }
    }
  }
  /// N·s that one of them got from the vehicle.
  private func give(_ k: Int, _ push: V3, at x: V3) {
    got[k].push += push
    got[k].twist += simd_cross(x - (k < count ? frames[k] : fixed[k - count].frame).origin, push)
  }
  /// N·s that one of them got from the ground or from another one.
  private func bear(_ k: Int, _ push: V3, at x: V3) {
    got[k].held += push
    got[k].bound += simd_cross(x - frames[k].origin, push)
  }
  /// What a wheel, whose tread goes at `speed` there, does to one of them in a step of `h`.
  func pushed(_ i: Int, _ f: V3, at x: V3, speed: V3, _ h: Double) {
    guard !frozen else { return }
    var f = f
    if isLed {
      if i < count {
        // Something light that a tread catches by its side gets away no faster from it than this.
        let size = simd_length(f), n = f / max(1e-12, size), a = frames[i], lever = a.turn.transpose * simd_cross(x - a.origin, n)
        let bears = max(0, simd_dot(speed - a.speed(x), n) + Self.away) / (h * (1 / things[i].mass + simd_dot(lever, things[i].light * lever)))
        if size > bears { f *= bears / size }
      }
      give(i, f * h, at: x)
    }
    guard i < count else { return }
    force[i] += f
    torque[i] += simd_cross(x - frames[i].origin, f)
    if simd_length_squared(f) > 1e-6 { wake(i) }
  }
  /// Moves them on.
  func advance(_ h: Double) {
    guard !frozen else { return }
    for k in fixed.indices where fixed[k].moves {
      let f = fixed[k].frame, x = f.origin + f.flow * h, angle = simd_length(f.spin) * h
      fixed[k].frame = Frame(origin: x, turn: angle > 0 ? M3(simd_quatd(angle: angle, axis: simd_normalize(f.spin))) * f.turn : f.turn, flow: f.flow, spin: f.spin, pivot: x)
      ground.put(count + k, fixed[k].frame)
    }
    let time = clock
    clock = time + h
    for i in 0..<count {
      let t = things[i], s = state + i * Self.size
      func knock(_ impulse: V3, _ lever: V3) {
        wake(i)
        let v = impulse / t.mass, w = frames[i].turn * (t.light * (frames[i].turn.transpose * simd_cross(lever, impulse)))
        for k in 0..<3 {
          s[Self.flow + k] += v[k]
          s[Self.spin + k] += w[k]
        }
      }
      for p in t.pushes where p.time >= time && p.time < time + h { knock(p.impulse, p.lever) }
      for b in bursts where b.time >= time && b.time < time + h {
        let q = simd_quatd(ix: s[3], iy: s[4], iz: s[5], r: s[6]), x = vector(i, 0)
        if let hit = b.knock(mass: t.mass, at: x + q.act(t.middle), turn: q, half: t.half, isRound: t.hull == nil, up: up) { knock(hit.impulse, hit.at - x) }
      }
      guard !sleeps(i) else { continue }
      let turn = frames[i].turn, back = turn.transpose, was = back * vector(i, Self.spin)
      let v = vector(i, Self.flow) + (gravity + force[i] / t.mass) * h
      let w = turn * (was + t.light * (back * torque[i] - simd_cross(was, t.inertia * was)) * h), half = w * (h / 2)
      let x = vector(i, 0) + v * h, q = simd_normalize(simd_quatd(ix: half.x, iy: half.y, iz: half.z, r: 1) * simd_quatd(ix: s[3], iy: s[4], iz: s[5], r: s[6]))
      let fast = simd_length_squared(v) + simd_length_squared(w) * t.radius * t.radius, slow = fast < Self.calm * Self.calm
      // What only settles is not heard.
      if let heard, force[i] != .zero { heard[i] += simd_length(force[i] + gravity * t.mass) * h * min(1, max(0, (fast.squareRoot() - 0.04) / 0.1)) }
      s[Self.still] = slow ? s[Self.still] + h : 0
      let stops = sleeps(i)
      for k in 0..<3 {
        s[k] = x[k]
        s[Self.flow + k] = stops ? 0 : v[k]
        s[Self.spin + k] = stops ? 0 : w[k]
      }
      (s[3], s[4], s[5], s[6]) = (q.imag.x, q.imag.y, q.imag.z, q.real)
      seat(i)
      reach[i] -= simd_length(v) * h
      if stops || reach[i] < 0 { stale = true }
    }
  }

  // MARK: Comparing shapes

  /// What two shapes have in common, in the second one's frame.
  private struct Touch {
    /// On the first and on the second, and the normal towards the first.
    var one, two, normal: V3
    var gap: Double
  }
  private var touches = [Touch](), moved = [V3](), clip = [V3](), spare = [V3](), list = [Int32](repeating: 0, count: 512)

  /// Compares the two of a pair as they are now.
  private func compare(_ k: Int) {
    compared += 1
    let i = pairs[k].one, a = frames[i], b = frame(pairs[k].two), back = b.turn.transpose
    let turn = back * a.turn, move = back * (a.origin - b.origin)
    touches.removeAll(keepingCapacity: true)
    var gap: Double
    let one = things[i], up = ground.up
    var grip = one.grip, calm = one.calm, bounce = one.bounce, eases = !isLed
    switch pairs[k].two {
    case .level:
      let height = simd_dot(move, up) - ground.level
      if let hull = one.hull {
        gap = .infinity
        for p in hull.points {
          let x = move + turn * p, g = simd_dot(x, up) - ground.level
          gap = min(gap, g)
          if g < Self.ahead { touches.append(Touch(one: x, two: x - up * g, normal: up, gap: g)) }
        }
      } else {
        gap = height - one.radius
        if gap < Self.ahead { touches.append(Touch(one: move - up * one.radius, two: move - up * height, normal: up, gap: gap)) }
      }
      thin(from: 0)
    case .piece(let p):
      grip *= ground.pieces[p].grip
      gap = mesh(ground.pieces[p].tree, p < ground.fixed ? across[p] : fixed[p - ground.fixed - count].form.across, one, turn, move)
    case .thing(let j):
      let two = things[j]
      grip = (grip * two.grip).squareRoot()
      calm = min(calm, two.calm)
      bounce = max(bounce, two.bounce)
      switch (one.hull, two.hull) {
      case (let x?, let y?): gap = solid(x, turn, move, y)
      case (nil, let y?): gap = ball(one.radius, move, y)
      case (let x?, nil):
        // The ball is the second here: seen from the first and turned about.
        let away = turn.transpose
        gap = ball(two.radius, -(away * move), x)
        for t in touches.indices {
          let c = touches[t]
          touches[t] = Touch(one: turn * c.two + move, two: turn * c.one + move, normal: -(turn * c.normal), gap: c.gap)
        }
      case (nil, nil):
        let far = simd_length(move), n = far > 1e-9 ? move / far : up
        gap = far - one.radius - two.radius
        if gap < Self.ahead { touches.append(Touch(one: move - n * one.radius, two: n * two.radius, normal: n, gap: gap)) }
      }
    case .hull(let h):
      // Of what a tread has rolled over a wheel's side is not to make more than it is: that comes out slowly.
      eases = true
      gap = one.hull.map { solid($0, turn, move, hulls[h]) } ?? ball(one.radius, move, hulls[h])
      if let axle = solids[h].axle { touches.removeAll { abs(simd_dot($0.normal, axle)) < 0.7 } }
    }
    pairs[k].left = gap > Self.ahead ? (gap - Self.ahead) * 0.9 + Self.again : Self.again
    pairs[k].contacts.removeAll(keepingCapacity: true)
    guard !touches.isEmpty else { return }
    let part = 1 / Double(touches.count), away = turn.transpose
    let light = a.turn * one.light * a.turn.transpose
    var other = (0.0, M3(0), V3.zero)
    switch pairs[k].two {
    case .thing(let j): other = (1 / things[j].mass, b.turn * things[j].light * b.turn.transpose, b.origin)
    case .hull: other = (1 / bulk.mass, vehicle[0].turn * bulk.light * vehicle[0].turn.transpose, vehicle[0].origin + vehicle[0].turn * bulk.center)
    default: break
    }
    let stiff = isLed ? Self.stiffer : Self.stiff, soft = eases ? (Self.gentle + 10 * bounce) * 2 * calm / stiff : .infinity
    for t in touches {
      let n = b.turn * t.normal, x = b.origin + b.turn * ((t.one + t.two) / 2), ra = x - a.origin, rb = x - other.2
      /// The mass that a push at this place along `d` has to move.
      func mass(_ d: V3) -> Double {
        let p = simd_cross(ra, d), q = simd_cross(rb, d)
        return 1 / (1 / one.mass + other.0 + simd_dot(p, light * p) + simd_dot(q, other.1 * q))
      }
      let m = mass(n), side = simd_normalize(abs(n.x) < 0.7 ? simd_cross(n, V3(1, 0, 0)) : simd_cross(n, V3(0, 1, 0)))
      pairs[k].contacts.append(Contact(
        one: away * (t.one - move), two: t.two, normal: t.normal, rate: stiff * stiff * m * part, calm: 2 * calm * stiff * m * part, soft: soft,
        hold: 0.35 * min(mass(side), mass(simd_cross(n, side))) * part, grip: grip))
    }
  }

  /// Leaves the four that hold best of those after a place in `touches`, which all have one normal.
  private func thin(from first: Int) {
    guard touches.count - first > 4 else { return }
    let all = first..<touches.count, n = touches[first].normal
    let a = all.min { touches[$0].gap < touches[$1].gap }!, pa = touches[a].two
    let b = all.max { simd_distance_squared(touches[$0].two, pa) < simd_distance_squared(touches[$1].two, pa) }!, ab = touches[b].two - pa
    func side(_ i: Int) -> Double { simd_dot(simd_cross(ab, touches[i].two - pa), n) }
    let c = all.max { side($0) < side($1) }!, d = all.min { side($0) < side($1) }!
    var kept = [touches[a]]
    if b != a { kept.append(touches[b]) }
    if c != a, c != b, side(c) > 1e-9 { kept.append(touches[c]) }
    if d != a, d != b, d != c, side(d) < -1e-9 { kept.append(touches[d]) }
    touches.removeSubrange(all)
    touches += kept
  }

  /// Cuts the flat piece in `clip` with the sides of a face that has its corners in `loop`.
  private func cut(_ normal: V3, _ corners: Int, _ corner: (Int) -> V3) {
    for k in 0..<corners {
      guard !clip.isEmpty else { return }
      let p = corner(k), q = corner((k + 1) % corners), out = simd_cross(q - p, normal), far = simd_dot(out, p)
      spare.removeAll(keepingCapacity: true)
      var x = clip[clip.count - 1], dx = simd_dot(out, x) - far
      for y in clip {
        let dy = simd_dot(out, y) - far
        if (dx <= 0) != (dy <= 0) { spare.append(x + (y - x) * (dx / (dx - dy))) }
        if dy <= 0 { spare.append(y) }
        (x, dx) = (y, dy)
      }
      swap(&clip, &spare)
    }
  }

  /// Two solids: the direction in which they are furthest apart, or least in each other, and what touches there. `turn` and `move` bring
  /// the first into the second's frame. Gives how far apart they are, at least.
  private func solid(_ a: HullShape, _ turn: M3, _ move: V3, _ b: HullShape) -> Double {
    let far = Self.ahead
    moved.removeAll(keepingCapacity: true)
    for p in a.points { moved.append(move + turn * p) }
    var bestB = -Double.infinity, faceB = 0
    for (k, f) in b.faces.enumerated() {
      var low = Double.infinity
      for p in moved { low = min(low, simd_dot(f.normal, p)) }
      if low - f.offset > bestB { (bestB, faceB) = (low - f.offset, k) }
    }
    if bestB > far { return bestB }
    var bestA = -Double.infinity, faceA = 0
    for (k, f) in a.faces.enumerated() {
      let n = turn * f.normal
      var low = Double.infinity
      for p in b.points { low = min(low, simd_dot(n, p)) }
      let gap = low - f.offset - simd_dot(n, move)
      if gap > bestA { (bestA, faceA) = (gap, k) }
    }
    if bestA > far { return bestA }
    var bestE = -Double.infinity, edgeA = 0, edgeB = 0, axis = V3.zero
    for (i, e) in a.edges.enumerated() {
      let u = turn * e
      for (j, w) in b.edges.enumerated() {
        var n = simd_cross(u, w)
        let long = simd_length_squared(n)
        guard long > 1e-6 else { continue }
        n /= long.squareRoot()
        if simd_dot(n, move) < 0 { n = -n }
        var low = Double.infinity, high = -Double.infinity
        for p in moved { low = min(low, simd_dot(n, p)) }
        for p in b.points { high = max(high, simd_dot(n, p)) }
        if low - high > bestE { (bestE, edgeA, edgeB, axis) = (low - high, i, j, n) }
      }
    }
    if bestE > far { return bestE }
    let flat = max(bestA, bestB)
    if bestE > flat + 0.1 * abs(flat) + 1e-4 {
      // Edge across edge.
      var p = (V3.zero, V3.zero), q = p, low = Double.infinity, high = -Double.infinity
      for r in a.rims where r.way == edgeA {
        let s = simd_dot(axis, moved[r.a] + moved[r.b])
        if s < low { (low, p) = (s, (moved[r.a], moved[r.b])) }
      }
      for r in b.rims where r.way == edgeB {
        let s = simd_dot(axis, b.points[r.a] + b.points[r.b])
        if s > high { (high, q) = (s, (b.points[r.a], b.points[r.b])) }
      }
      let (x, y) = Self.nearest(p.0, p.1, q.0, q.1)
      touches.append(Touch(one: x, two: y, normal: axis, gap: simd_dot(x - y, axis)))
      return bestE
    }
    clip.removeAll(keepingCapacity: true)
    if bestB >= bestA - 1e-4 {
      let f = b.faces[faceB], facing = turn.transpose * f.normal
      let g = a.faces.indices.min { simd_dot(a.faces[$0].normal, facing) < simd_dot(a.faces[$1].normal, facing) }!
      for p in a.faces[g].loop { clip.append(moved[p]) }
      cut(f.normal, f.loop.count) { b.points[f.loop[$0]] }
      for p in clip {
        let gap = simd_dot(f.normal, p) - f.offset
        if gap < far { touches.append(Touch(one: p, two: p - f.normal * gap, normal: f.normal, gap: gap)) }
      }
    } else {
      let f = a.faces[faceA], n = turn * f.normal, offset = f.offset + simd_dot(n, move)
      let g = b.faces.indices.min { simd_dot(b.faces[$0].normal, n) < simd_dot(b.faces[$1].normal, n) }!
      for p in b.faces[g].loop { clip.append(b.points[p]) }
      cut(n, f.loop.count) { moved[f.loop[$0]] }
      for p in clip {
        let gap = simd_dot(n, p) - offset
        if gap < far { touches.append(Touch(one: p - n * gap, two: p, normal: -n, gap: gap)) }
      }
    }
    thin(from: 0)
    return flat
  }
  /// The nearest places of two edges.
  private static func nearest(_ p0: V3, _ p1: V3, _ q0: V3, _ q1: V3) -> (V3, V3) {
    let u = p1 - p0, v = q1 - q0, r = p0 - q0, a = simd_dot(u, u), e = simd_dot(v, v), f = simd_dot(v, r), c = simd_dot(u, r), b = simd_dot(u, v), d = a * e - b * b
    var s = d > 1e-12 * a * e ? min(1, max(0, (b * f - c * e) / d)) : 0.5
    let t = min(1, max(0, (b * s + f) / e))
    s = min(1, max(0, (b * t - c) / a))
    return (p0 + u * s, q0 + v * t)
  }

  /// A ball at `x` and a solid.
  private func ball(_ radius: Double, _ x: V3, _ b: HullShape) -> Double {
    var best = -Double.infinity, face = 0
    for (k, f) in b.faces.enumerated() {
      let d = simd_dot(f.normal, x) - f.offset
      if d > best { (best, face) = (d, k) }
    }
    if best - radius > Self.ahead { return best - radius }
    if best <= 1e-9 {
      let n = b.faces[face].normal
      touches.append(Touch(one: x - n * radius, two: x - n * best, normal: n, gap: best - radius))
      return best - radius
    }
    var near = V3.zero, far = Double.infinity
    for f in b.faces where simd_dot(f.normal, x) > f.offset {
      let p = Self.onto(x, f.normal, f.loop.count) { b.points[f.loop[$0]] }, d = simd_distance(p, x)
      if d < far { (far, near) = (d, p) }
    }
    if far - radius < Self.ahead {
      let n = (x - near) / far
      touches.append(Touch(one: x - n * radius, two: near, normal: n, gap: far - radius))
    }
    return far - radius
  }
  /// The place of a flat face that is nearest to another place.
  private static func onto(_ x: V3, _ normal: V3, _ corners: Int, _ corner: (Int) -> V3) -> V3 {
    var inside = true, best = V3.zero, far = Double.infinity
    for k in 0..<corners {
      let p = corner(k), d = corner((k + 1) % corners) - p
      if simd_dot(simd_cross(d, normal), x - p) > 0 { inside = false }
      let y = p + d * min(1, max(0, simd_dot(x - p, d) / simd_length_squared(d))), away = simd_distance_squared(y, x)
      if away < far { (far, best) = (away, y) }
    }
    return inside ? x - normal * simd_dot(normal, x - corner(0)) : best
  }

  /// Something and a piece of ground, triangle by triangle.
  private func mesh(_ tree: MeshTree, _ across: [(V3, V3, V3)], _ one: Thing, _ turn: M3, _ move: V3) -> Double {
    let reach = V3(repeating: one.radius + 0.05)
    var found = list.withUnsafeMutableBufferPointer { tree.near(move - reach, move + reach, into: $0) }
    if found > list.count {
      list = .init(repeating: 0, count: found * 2)
      found = list.withUnsafeMutableBufferPointer { tree.near(move - reach, move + reach, into: $0) }
    }
    if let hull = one.hull {
      moved.removeAll(keepingCapacity: true)
      for p in hull.points { moved.append(move + turn * p) }
    }
    // Nothing nearer than what was looked at.
    var least = 0.05
    for k in 0..<found {
      let number = Int(list[k]), t = tree.triangle(number)
      let gap = one.hull.map { side($0, turn, move, t, across[number]) } ?? {
        let height = simd_dot(t.normal, move - t.a)
        guard height > -one.radius else { return .infinity }
        let near = Self.onto(move, t.normal, 3) { $0 == 0 ? t.a : $0 == 1 ? t.b : t.c }, d = simd_distance(near, move)
        guard d > 1e-9, d - one.radius < Self.ahead, height > 0 else { return height > 0 ? d - one.radius : .infinity }
        let n = (move - near) / d
        touches.append(Touch(one: move - n * one.radius, two: near, normal: n, gap: d - one.radius))
        return d - one.radius
      }()
      least = min(least, gap)
    }
    // Those with one normal hold together.
    var first = 0
    while first < touches.count {
      let n = touches[first].normal
      var end = first + 1
      for k in (first + 1)..<max(first + 1, touches.count) where simd_dot(touches[k].normal, n) > 0.999 {
        touches.swapAt(k, end)
        end += 1
      }
      let rest = Array(touches[end...])
      touches.removeSubrange(end...)
      thin(from: first)
      first = touches.count
      touches += rest
    }
    return least
  }
  /// One triangle, which has a front only.
  private func side(_ a: HullShape, _ turn: M3, _ move: V3, _ t: (a: V3, b: V3, c: V3, normal: V3), _ across: (V3, V3, V3)) -> Double {
    let far = Self.ahead, n = t.normal, offset = simd_dot(n, t.a)
    guard simd_dot(n, move) > offset - a.radius * 0.5 else { return .infinity }
    var front = Double.infinity
    for p in moved { front = min(front, simd_dot(n, p)) }
    front -= offset
    if front > far { return front }
    var best = -Double.infinity, face = -1
    for (k, f) in a.faces.enumerated() {
      let m = turn * f.normal, gap = min(simd_dot(m, t.a), simd_dot(m, t.b), simd_dot(m, t.c)) - f.offset - simd_dot(m, move)
      if gap > best { (best, face) = (gap, k) }
    }
    if best > far { return best }
    var axis = V3.zero, edge = -1, own = -1
    let sides = [(t.a, t.b), (t.b, t.c), (t.c, t.a)], middle = (t.a + t.b + t.c) / 3
    for (i, e) in a.edges.enumerated() {
      let u = turn * e
      for (j, s) in sides.enumerated() {
        var m = simd_cross(u, s.1 - s.0)
        let long = simd_length_squared(m)
        guard long > 1e-6 * simd_length_squared(s.1 - s.0) else { continue }
        m /= long.squareRoot()
        if simd_dot(m, move - middle) < 0 { m = -m }
        var low = Double.infinity
        for p in moved { low = min(low, simd_dot(m, p)) }
        let gap = low - max(simd_dot(m, t.a), simd_dot(m, t.b), simd_dot(m, t.c))
        if gap > best + 1e-4 { (best, axis, edge, own, face) = (gap, m, i, j, -1) }
      }
    }
    if best > far { return best }
    if front >= best - 1e-3 {
      let facing = turn.transpose * n
      let g = a.faces.indices.min { simd_dot(a.faces[$0].normal, facing) < simd_dot(a.faces[$1].normal, facing) }!
      clip.removeAll(keepingCapacity: true)
      for p in a.faces[g].loop { clip.append(moved[p]) }
      cut(n, 3) { sides[$0].0 }
      for p in clip {
        let gap = simd_dot(n, p) - offset
        if gap < far { touches.append(Touch(one: p, two: p - n * gap, normal: n, gap: gap)) }
      }
      return front
    }
    /// Whether a push along `m` comes from this side of the edge and not from the face behind it.
    func fits(_ m: V3, _ j: Int) -> Bool {
      let next = j == 0 ? across.0 : j == 1 ? across.1 : across.2, out = simd_cross(sides[j].1 - sides[j].0, n)
      let toward = simd_dot(m, simd_normalize(out)), up = simd_dot(m, n)
      // Between the two normals, seen along the edge.
      return toward > -0.05 && atan2(toward, up) <= atan2(simd_dot(next, simd_normalize(out)), simd_dot(next, n)) + 0.1
    }
    if face >= 0 {
      // A flat side of it lies on an edge or a corner.
      let f = a.faces[face], m = -(turn * f.normal)
      clip.removeAll(keepingCapacity: true)
      clip += [t.a, t.b, t.c]
      cut(-m, f.loop.count) { moved[f.loop[$0]] }
      let top = -f.offset + simd_dot(m, move)
      for p in clip {
        let gap = top - simd_dot(m, p)
        guard gap < far, let j = sides.indices.min(by: { Self.off(p, sides[$0]) < Self.off(p, sides[$1]) }), fits(m, j) else { continue }
        touches.append(Touch(one: p + m * gap, two: p, normal: m, gap: gap))
      }
    } else if edge >= 0, fits(axis, own) {
      var p = (V3.zero, V3.zero), low = Double.infinity
      for r in a.rims where r.way == edge {
        let s = simd_dot(axis, moved[r.a] + moved[r.b])
        if s < low { (low, p) = (s, (moved[r.a], moved[r.b])) }
      }
      let (x, y) = Self.nearest(p.0, p.1, sides[own].0, sides[own].1)
      touches.append(Touch(one: x, two: y, normal: axis, gap: simd_dot(x - y, axis)))
    }
    return best
  }
  private static func off(_ p: V3, _ s: (V3, V3)) -> Double { simd_length_squared(simd_cross(p - s.0, simd_normalize(s.1 - s.0))) }

  /// The normal on the other side of each edge. Past the rim of a sheet, and over a dent, there is none: then an edge has only its own.
  static func neighbours(_ tree: MeshTree) -> [(V3, V3, V3)] {
    struct Rim: Hashable { let a, b: SIMD3<Int64> }
    let size = max(1e-6, simd_reduce_max(tree.upper - tree.lower)), grid = 1e7 / size
    func key(_ p: V3) -> SIMD3<Int64> {
      let q = ((p - tree.lower) * grid).rounded(.toNearestOrAwayFromZero)
      return [Int64(q.x), Int64(q.y), Int64(q.z)]
    }
    var from = [Rim: V3]()
    for i in 0..<tree.triangleCount {
      let t = tree.triangle(i)
      for (p, q) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] { from[Rim(a: key(p), b: key(q))] = t.normal }
    }
    return (0..<tree.triangleCount).map { i in
      let t = tree.triangle(i)
      func over(_ p: V3, _ q: V3) -> V3 {
        let out = simd_normalize(simd_cross(q - p, t.normal))
        // A sheet's rim can be hit from outside and from above.
        guard let n = from[Rim(a: key(q), b: key(p))] else { return out }
        return simd_dot(n, out) > 0 ? n : t.normal
      }
      return (over(t.a, t.b), over(t.b, t.c), over(t.c, t.a))
    }
  }
}

extension simd_quatf {
  /// As exact as it is, and one long.
  var double: simd_quatd { simd_normalize(simd_quatd(ix: Double(imag.x), iy: Double(imag.y), iz: Double(imag.z), r: Double(real))) }
}
