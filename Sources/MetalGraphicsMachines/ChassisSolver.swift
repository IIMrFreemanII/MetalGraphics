import Foundation
import simd

/// Where the arms, the rod and the rack put an upright, and how it moves with them.
struct LinkagePlan {
  let pivot, axis, ball, highOne, highTwo, top, outer, inner, rack: V3
  let one, two, three: Double

  init(lower: MachineBody, upper: MachineBody, corner c: MachineCorner, rack: MachineBody?) {
    pivot = lower.place
    axis = simd_normalize(lower.turn.act(lower.axis))
    ball = c.lowerBall - lower.place
    let high = simd_normalize(upper.turn.act(upper.axis))
    (highOne, highTwo) = (upper.place + high * 0.1, upper.place - high * 0.1)
    top = c.upperBall - c.lowerBall
    outer = c.rodOuter - c.lowerBall
    inner = c.rodInner
    self.rack = rack.map { simd_normalize($0.turn.act($0.axis)) } ?? .zero
    one = simd_length_squared(c.upperBall - highOne)
    two = simd_length_squared(c.upperBall - highTwo)
    three = simd_length_squared(c.rodOuter - c.rodInner)
  }

  /// The upright's turn from how it is drawn, and how it changes with the arm and the rack.
  struct Pose {
    var at = V3.zero, turn = M3(1), whole = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    /// How fast the ball and the upright's angles go with the arm, and the angles with the rack; and what they gain without either speeding up.
    var ballWay = V3.zero, armTurn = V3.zero, rackTurn = V3.zero, ballBend = V3.zero, bend = V3.zero, spin = V3.zero
    /// False where the arms do not reach.
    var closed = true
  }
  func pose(_ q: Double, _ s: Double, _ qv: Double, _ sv: Double, from guess: simd_quatd) -> Pose {
    var p = Pose()
    let arm = simd_quatd(angle: q, axis: axis).act(ball), end = inner + rack * s
    p.at = pivot + arm
    p.whole = guess
    var inverse = M3(1), rd = V3.zero, ru = V3.zero, d1 = V3.zero, d2 = V3.zero, d3 = V3.zero
    p.closed = false
    for _ in 0..<12 {
      p.turn = M3(p.whole)
      rd = p.turn * top
      ru = p.turn * outer
      d1 = p.at + rd - highOne
      d2 = p.at + rd - highTwo
      d3 = p.at + ru - end
      inverse = M3(rows: [simd_cross(rd, d1), simd_cross(rd, d2), simd_cross(ru, d3)]).inverse
      let miss = V3(simd_length_squared(d1) - one, simd_length_squared(d2) - two, simd_length_squared(d3) - three) / 2
      if simd_reduce_max(simd_abs(miss)) < 1e-14 {
        p.closed = true
        break
      }
      let e = inverse * miss
      p.whole = simd_normalize(simd_quatd(ix: -e.x / 2, iy: -e.y / 2, iz: -e.z / 2, r: 1) * p.whole)
    }
    p.ballWay = simd_cross(axis, arm)
    p.armTurn = inverse * V3(-simd_dot(d1, p.ballWay), -simd_dot(d2, p.ballWay), -simd_dot(d3, p.ballWay))
    p.rackTurn = inverse * V3(0, 0, simd_dot(d3, rack))
    p.spin = p.armTurn * qv + p.rackTurn * sv
    p.ballBend = simd_cross(axis, p.ballWay) * (qv * qv)
    let topIn = p.ballBend + simd_cross(p.spin, simd_cross(p.spin, rd)), outerIn = p.ballBend + simd_cross(p.spin, simd_cross(p.spin, ru))
    let topRuns = p.ballWay * qv + simd_cross(p.spin, rd), outerRuns = p.ballWay * qv + simd_cross(p.spin, ru) - rack * sv
    let runs = simd_length_squared(topRuns)
    p.bend = inverse * V3(-runs - simd_dot(d1, topIn), -runs - simd_dot(d2, topIn), -simd_length_squared(outerRuns) - simd_dot(d3, outerIn))
    return p
  }
}

/// A vehicle: its frame with six freedoms, an arm and a wheel at each corner, and the rack. It takes one step from one
/// meeting with the machine it carries to the next.
final class ChassisSolver {
  let spec: MachineChassis
  let count: Int
  let state: UnsafeMutablePointer<Double>
  let stateSize: Int
  /// The torque that a shaft puts on each wheel, held from one meeting to the next.
  let outside: UnsafeMutablePointer<Double>
  /// What the machine it carries gives it. `MachineGroup` sets them.
  var outsideForce = V3.zero, outsideMoment = V3.zero, outsideSpin = V3.zero
  /// What others do to it all through a tick, in the world: N, N·m about the middle of all that it weighs, and how much faster than by its speeds it gets on and turns, in m/s and 1/s.
  var others: (force: V3, moment: V3, shift: V3, turn: V3)?
  /// All that it weighs, where the middle of that is and how hard it is to turn about it, as it is drawn.
  private(set) var whole = (mass: 0.0, center: V3.zero, inertia: M3(0))
  /// What stands on mounts in it, for how it sits at the start: its mass and where that is.
  var cargo: (mass: Double, center: V3)? { didSet { weigh() } }
  /// As they were given, and as a driver has them.
  let controls, acting: UnsafeMutablePointer<Double>
  private(set) var steps = 0
  /// N·s with which its frame hit something, and J that it rubbed there, while somebody listens. Whoever does sets them to 0.
  private var heard: UnsafeMutablePointer<Double>?
  func hear() -> UnsafeMutablePointer<Double> {
    if let heard { return heard }
    let p = UnsafeMutablePointer<Double>.allocate(capacity: 2)
    p.initialize(repeating: 0, count: 2)
    heard = p
    return p
  }

  /// A state: the frame's place and turn, the speeds of every freedom and how fast those changed last, in the order of the
  /// matrix, then the places of arms, wheels and rack, what each corner remembers, the ground, and the time.
  static let place = 0, turn = 3
  let oU, oA, oQ, oCorner, oGround, oTime: Int
  /// What a corner remembers: its tread's springs, the wheel's turn as the frame sees it, its upright's turn, and to be read
  /// its load, slip, force and use, what the brake held, where it touches, and how warm the tyre and the disc are.
  static let bristle = 0, seen = 2, whole = 3, shown = 7, brake = 13, spot = 14, warm = 17, disc = 17 + TyreHeat.size, cornerSize = 17 + TyreHeat.size + BrakeHeat.size

  private struct CornerPlan {
    let linkage: LinkagePlan
    let tyre: MachineTyre
    /// The upright with the wheel and what the arms weigh at their ends, about the lower ball.
    let mass: Double, center: V3, inertia: M3
    let hub, axle: V3, spin: Double
    let springTop, springArm: V3
    let rate, bump, rebound, shortest, longest, stop: Double
    var free: Double
    let brakes: [MachineWheelBrake]
    let disc: MachineDisc?
    let steers: Bool
    /// The upper arm's hinge, to be read.
    let highPivot, highAxis, highArm: V3
    let reach: Double
  }
  private var corners: [CornerPlan]
  private let bars: [(first: Int, second: Int, rate: Double)]
  private let rack: MachineRack?
  private let rackMass, rackHold, rackCalm: Double
  private let baseMass: Double, baseCenter: V3, baseInertia: M3
  private let gravity: V3
  let ground: GroundPlan
  /// What lies about. Its state comes after the vehicle's own.
  let loose: LooseSolver
  /// In place of that what is near the wheels in this tick, of the things that others lead.
  private var near: LooseSolver?
  private var lying: LooseSolver { near ?? loose }
  private let ownSize: Int
  /// The matrix: two rows for each corner, the rack's and the frame's six.
  private let m, r0, b0: Int
  private let mass, load, half, x, w: UnsafeMutablePointer<Double>
  private var poses: [LinkagePlan.Pose]
  /// How high each wheel is above its arm's pivot, as it is drawn and in this step, and how that goes with the arm and the rack.
  private let drawn: [Double]
  private var rises: [(lift: Double, arm: Double, rack: Double)]

  static let airDensity = 1.2
  /// Speeds in m/s and rad/s below which friction fades.
  private static let calm = 0.02

  init(_ c: MachineChassis, whole base: MachineBase, model: MachineModel) throws {
    spec = c
    let count = c.corners.count
    self.count = count
    guard (1...8).contains(count) else { throw MachineError("A chassis has 1 to 8 wheels, not \(count).") }
    guard c.mass > 0, c.drag >= 0, (c.air?.side ?? 0) >= 0 else { throw MachineError("The chassis needs a mass, and a drag of zero or more.") }
    func body(_ i: Int) throws -> MachineBody {
      guard model.bodies.indices.contains(i) else { throw MachineError("The chassis names a body that does not exist.") }
      return model.bodies[i]
    }
    func control(_ i: Int) throws {
      guard model.controls.indices.contains(i) else { throw MachineError("The chassis names a control that does not exist.") }
    }
    rack = c.rack
    let slide = try c.rack.map { try body($0.body) }
    if let r = c.rack {
      try control(r.control)
      guard slide!.slides, r.travel > 0, r.reach > 0, r.stiffness > 0, r.wheel > 0 else { throw MachineError("The rack \(slide!.name) must slide, and needs sizes above zero.") }
    }
    rackMass = c.rack.map { max(0, slide!.mass) + $0.wheel / ($0.reach * $0.reach) } ?? 1
    rackHold = c.rack.map { $0.stiffness / ($0.reach * $0.reach) } ?? 0
    rackCalm = c.rack.map { $0.damping / ($0.reach * $0.reach) } ?? 0
    var weights = [(mass: base.mass, center: base.center, inertia: base.inertia)]
    if let s = slide { weights.append((s.mass, s.place + s.turn.act(s.center), M3(s.turn) * s.inertia * M3(s.turn).transpose)) }
    corners = try c.corners.map { k in
      let wheel = try body(k.wheel), lower = try body(k.lower), upper = try body(k.upper)
      guard !wheel.slides, !lower.slides, !upper.slides else { throw MachineError("\(wheel.name) and its arms must turn, not slide.") }
      guard !k.steers || slide != nil else { throw MachineError("\(wheel.name) steers, but the chassis has no rack.") }
      let t = k.tyre
      guard t.radius > 0.02, t.crown > 0, t.crown < t.radius, t.stiffness > 0, t.along > 0, t.across > 0, t.grip > 0, t.sliding > 0, t.fade > 0, t.load > 0, t.settleAlong > 0,
        t.settleAcross > 0
      else { throw MachineError("The tyre of \(wheel.name) needs sizes above zero.") }
      guard (0.3...10).contains(t.pressure) else { throw MachineError("The tyre of \(wheel.name) needs a pressure of 0.3 to 10 bar.") }
      if let heat = t.heat {
        guard min(heat.tread, heat.inside, heat.width, heat.range) > 0, min(heat.through, heat.road, heat.keeps) >= 0 else {
          throw MachineError("The tyre of \(wheel.name) needs something to warm up.")
        }
        if let c = heat.cold { try control(c) }
      }
      guard k.spring.rate > 0, k.spring.stop > 0, k.spring.bump >= 0, k.spring.rebound >= 0 else { throw MachineError("The spring of \(wheel.name) needs a rate.") }
      for b in k.brakes {
        guard b.torque >= 0 else { throw MachineError("The brake of \(wheel.name) needs a torque of zero or more.") }
        try control(b.control)
      }
      if let d = k.disc {
        guard min(d.mass, d.area, d.across, d.fall) > 0, min(d.keeps, d.glows) >= 0, d.best > 20, (0...1).contains(d.fades) else {
          throw MachineError("The disc of \(wheel.name) needs a weight and a size.")
        }
      }
      // An arm weighs at its ball what it takes to swing it; the rest hangs on the frame.
      func arm(_ a: MachineBody, _ ball: V3) -> Double {
        let axis = simd_normalize(a.axis), out = a.turn.inverse.act(ball - a.place), far = simd_length(out - axis * simd_dot(out, axis))
        let c = a.center - axis * simd_dot(a.center, axis)
        let swing = simd_dot(axis, a.inertia * axis) + a.mass * simd_length_squared(c)
        let end = min(a.mass * 0.9, swing / (far * far))
        if a.mass > end { weights.append((a.mass - end, (a.place + a.turn.act(a.center) - ball * (end / a.mass)) * (a.mass / (a.mass - end)), M3(0))) }
        return end
      }
      let ends = (arm(lower, k.lowerBall), arm(upper, k.upperBall))
      let axle = simd_normalize(wheel.turn.act(wheel.axis)), hub = wheel.place + wheel.turn.act(wheel.center)
      let turned = M3(wheel.turn) * wheel.inertia * M3(wheel.turn).transpose, spin = simd_dot(axle, turned * axle)
      guard spin > 0 else { throw MachineError("\(wheel.name) has no weight to turn.") }
      let parts: [(Double, V3, M3)] = [(k.mass, k.center, k.inertia), (wheel.mass, hub, turned), (ends.0, k.lowerBall, M3(0)), (ends.1, k.upperBall, M3(0))]
      let all = parts.reduce(0) { $0 + $1.0 }, middle = parts.reduce(V3.zero) { $0 + $1.1 * $1.0 } / all
      var inertia = M3(0)
      for p in parts { inertia += p.2 + Self.point(p.1 - middle) * p.0 }
      let high = simd_normalize(upper.turn.act(upper.axis)), long = simd_distance(k.spring.top, k.spring.bottom)
      let plan = CornerPlan(
        linkage: LinkagePlan(lower: lower, upper: upper, corner: k, rack: k.steers ? slide : nil), tyre: t, mass: all, center: middle - k.lowerBall, inertia: inertia,
        hub: hub - k.lowerBall, axle: axle, spin: spin, springTop: k.spring.top, springArm: k.spring.bottom - lower.place, rate: k.spring.rate, bump: k.spring.bump,
        rebound: k.spring.rebound, shortest: long - k.spring.inward, longest: long + k.spring.outward, stop: k.spring.stop, free: k.spring.free ?? long, brakes: k.brakes, disc: k.disc,
        steers: k.steers, highPivot: upper.place, highAxis: high, highArm: Self.square(k.upperBall - upper.place, high), reach: simd_length(k.lowerBall - lower.place))
      let p = plan.linkage.pose(0, 0, 0, 0, from: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))
      guard p.closed, simd_length(p.armTurn).isFinite, simd_length(p.armTurn) < 100, simd_length(p.rackTurn) < 1000 else {
        throw MachineError("The arms and the rod of \(wheel.name) do not hold its upright: two of them lie in one line.")
      }
      return plan
    }
    let all = weights.reduce(0) { $0 + $1.mass }, middle = weights.reduce(V3.zero) { $0 + $1.center * $1.mass } / all
    var inertia = M3(0)
    for p in weights { inertia += p.inertia + Self.point(p.center - middle) * p.mass }
    (baseMass, baseCenter, baseInertia) = (all, middle, inertia)
    gravity = model.gravity
    let up = simd_length(model.gravity) > 1e-6 ? -simd_normalize(model.gravity) : V3(0, 1, 0)
    var land = c
    if let w = model.world {
      land.ground += w.ground
      land.level = w.level ?? c.level
    }
    ground = try GroundPlan(land, up: up, controls: model.controls.count)
    if model.world?.ends == true { ground.end(own: c.ground.count, under: corners.map { $0.linkage.pivot + $0.linkage.ball + $0.hub }) }
    // The frame, and the sides of its wheels.
    var solids = [(frame: Int, axle: V3?, points: [V3])]()
    if let w = model.world, !w.loose.isEmpty {
      for h in c.solids { solids.append((0, nil, h)) }
      for (i, k) in corners.enumerated() { solids.append((i + 1, k.axle, Self.sides(k))) }
    }
    loose = try LooseSolver(model.world?.loose ?? [], bursts: model.world?.bursts ?? [], solids: solids, ground: ground, gravity: model.gravity)
    r0 = 2 * count
    b0 = r0 + 1
    m = b0 + 6
    oU = 7
    oA = oU + m
    oQ = oA + m
    oCorner = oQ + 2 * count + 1
    oGround = oCorner + Self.cornerSize * count
    oTime = oGround + ground.fixed
    ownSize = oTime + 1
    stateSize = ownSize + loose.stateSize
    func doubles(_ n: Int) -> UnsafeMutablePointer<Double> {
      let p = UnsafeMutablePointer<Double>.allocate(capacity: max(1, n))
      p.initialize(repeating: 0, count: max(1, n))
      return p
    }
    state = doubles(ownSize)
    outside = doubles(count)
    controls = doubles(model.controls.count)
    acting = doubles(model.controls.count)
    for (i, c) in model.controls.enumerated() { (controls[i], acting[i]) = (c.value, c.value) }
    mass = doubles(m * m)
    load = doubles(m)
    half = doubles(m)
    x = doubles(m)
    w = doubles(m * count)
    poses = .init(repeating: .init(), count: count)
    rises = .init(repeating: (0, 0, 0), count: count)
    let above = ground.up
    drawn = corners.map { simd_dot($0.linkage.ball + $0.hub, above) }
    bars = try c.bars.map { b in
      guard (0..<count).contains(b.first), (0..<count).contains(b.second), b.first != b.second, b.rate >= 0 else { throw MachineError("A bar must join two wheels.") }
      return (b.first, b.second, b.rate)
    }
    weigh()
  }
  /// The corners of both sides of a wheel.
  private static func sides(_ k: CornerPlan) -> [V3] {
    let one = simd_normalize(simd_cross(k.axle, abs(k.axle.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0))), two = simd_cross(k.axle, one)
    return (0..<32).map { j in
      let a = Double(j / 2) * .pi / 8
      return k.axle * (j % 2 == 0 ? k.tyre.crown : -k.tyre.crown) + (one * cos(a) + two * sin(a)) * (k.tyre.radius - 0.005)
    }
  }
  private lazy var sides = corners.enumerated().compactMap { i, k in (try? HullShape(Self.sides(k), name: "A wheel")).map { LooseSolver.Side(hull: $0, frame: i + 1, axle: k.axle) } }
  /// Takes what is near its wheels in a tick, of the things that others lead, in place of what was there before. Its seconds are `pace` times as long as theirs.
  func lay(_ things: [MachineNear], pace: Double) {
    guard !things.isEmpty else {
      if near != nil { ground.lay([]) }
      near = nil
      return
    }
    near = LooseSolver(near: things, pace: pace, sides: sides, in: loose)
    near!.weigh(whole.mass, whole.center, whole.inertia)
  }
  /// What each of those got from its wheels since then, in its own seconds.
  var given: [MachinePush] { near?.given ?? [] }
  /// Where its wheels may touch something within so many seconds.
  func reaches(_ seconds: Double) -> [MachineReach] {
    pose()
    let u = state + oU, q = facing, v = V3(u[b0], u[b0 + 1], u[b0 + 2]), w = V3(u[b0 + 3], u[b0 + 4], u[b0 + 5])
    return (0..<count).map { i in
      let k = corners[i], p = poses[i], hub = p.at + p.turn * k.hub, way = simd_length(v + simd_cross(w, hub)) * seconds
      return MachineReach(place: at + q.act(hub), axle: simd_normalize(q.act(p.turn * k.axle)), radius: k.tyre.radius + way, half: k.tyre.crown + way)
    }
  }
  private func weigh() {
    let parts = [(baseMass, baseCenter)] + corners.map { ($0.mass, $0.linkage.pivot + $0.linkage.ball + $0.center) } + (cargo.map { [($0.mass, $0.center)] } ?? [])
    let all = parts.reduce(0) { $0 + $1.0 }, middle = parts.reduce(V3.zero) { $0 + $1.1 * $1.0 } / all
    whole = (all, middle, parts.reduce(baseInertia) { $0 + Self.point($1.1 - middle) * $1.0 })
    loose.weigh(all, middle, whole.inertia)
  }
  // MARK: State

  func save(into p: UnsafeMutablePointer<Double>) {
    p.update(from: state, count: ownSize)
    loose.save(into: p + ownSize)
  }
  func load(from p: UnsafePointer<Double>) {
    state.update(from: p, count: ownSize)
    loose.load(from: p + ownSize)
  }
  /// Begins a tick of so many seconds.
  func begin(_ seconds: Double) {
    guard lying.count > 0 else { return }
    pose()
    lying.begin(seconds)
  }
  var time: Double { state[oTime] }
  /// The frame's speeds, along its own axes: moving, then turning.
  var speeds: UnsafeMutablePointer<Double> { state + oU + b0 }
  var facing: simd_quatd {
    get { simd_quatd(ix: state[3], iy: state[4], iz: state[5], r: state[6]) }
    set { (state[3], state[4], state[5], state[6]) = (newValue.imag.x, newValue.imag.y, newValue.imag.z, newValue.real) }
  }
  private var at: V3 {
    get { V3(state[0], state[1], state[2]) }
    set { for k in 0..<3 { state[k] = newValue[k] } }
  }
  /// How far a wheel has turned as the frame sees it, and how fast: what a shaft from the frame feels.
  func seen(_ i: Int) -> (angle: Double, speed: Double) {
    let u = state + oU, p = poses[i], a = p.turn * corners[i].axle
    return (state[oCorner + i * Self.cornerSize + Self.seen], u[2 * i + 1] + simd_dot(a, p.armTurn * u[2 * i] + p.rackTurn * u[r0]))
  }
  func spin(_ i: Int) -> Double { corners[i].spin }
  func setSpin(_ i: Int, _ speed: Double) { state[oU + 2 * i + 1] = speed }
  /// Poses what hangs from the frame as the state has it, for whoever asks before the next step.
  func pose() {
    let u = state + oU
    for i in 0..<count {
      let g = state + oCorner + i * Self.cornerSize + Self.whole, k = corners[i]
      poses[i] = k.linkage.pose(state[oQ + 2 * i], state[oQ + 2 * count], u[2 * i], u[r0], from: simd_quatd(ix: g[0], iy: g[1], iz: g[2], r: g[3]))
    }
  }

  /// At rest where it is drawn, its wheels as far into their springs as its weight presses them, and the ground where its
  /// controls have it now.
  func reset(running: Bool) {
    for i in 0..<ownSize { state[i] = 0 }
    state[6] = 1
    loose.reset()
    for i in 0..<ground.fixed {
      let c = ground.pieces[i].control
      state[oGround + i] = c < 0 ? 0 : controls[c]
      ground.place(i, state[oGround + i], 0)
    }
    if let r = rack { state[oQ + 2 * count] = min(1, max(-1, acting[r.control])) * r.travel }
    for i in 0..<count {
      let memory = state + oCorner + i * Self.cornerSize
      memory[Self.whole + 3] = 1
      if let heat = corners[i].tyre.heat {
        let start = heat.cold.map { controls[$0] > 0.5 } == true ? heat.around : heat.start
        (memory[Self.warm + TyreHeat.tread], memory[Self.warm + TyreHeat.inside]) = (start, start)
      }
      if let d = corners[i].disc { memory[Self.disc + BrakeHeat.disc] = d.start }
    }
    pose()
    stand()
    land()
    guard running, simd_length(spec.speed) > 0 else { return }
    for k in 0..<3 { state[oU + b0 + k] = spec.speed[k] }
    for i in 0..<count {
      let ahead = simd_cross(poses[i].turn * corners[i].axle, ground.up), t = corners[i].tyre
      state[oU + 2 * i + 1] = simd_dot(simd_normalize(ahead), spec.speed) / (t.radius - state[oCorner + i * Self.cornerSize + Self.shown] / stiffness(i) / 3)
    }
  }

  /// On the floor it is drawn on: the loads that keep it level, the frame as much lower as its tyres give, the arms where each carries its load, and
  /// springs that hold it there.
  private func stand() {
    let up = ground.up, g = simd_length(gravity)
    let one = simd_normalize(simd_cross(up, abs(up.x) < 0.9 ? V3(1, 0, 0) : V3(0, 0, 1))), two = simd_cross(up, one)
    var total = baseMass + (cargo?.mass ?? 0), middle = baseCenter * baseMass + (cargo.map { $0.center * $0.mass } ?? .zero)
    for i in 0..<count {
      total += corners[i].mass
      middle += (poses[i].at + poses[i].turn * corners[i].center) * corners[i].mass
    }
    middle /= total
    // Of all loads that do, the smallest: opposite wheels share.
    var sum = M3(0)
    let feet = (0..<count).map { i -> V3 in
      let hub = poses[i].at + poses[i].turn * corners[i].hub, row = V3(1, simd_dot(hub, one), simd_dot(hub, two))
      sum += M3(row * row.x, row * row.y, row * row.z)
      return row
    }
    guard abs(sum.determinant) > 1e-9, g > 0 else { return }
    let share = sum.inverse * (V3(1, simd_dot(middle, one), simd_dot(middle, two)) * (total * g))
    let sinks = (0..<count).reduce(0) { $0 + max(0, simd_dot(feet[$1], share)) / stiffness($1) } / Double(count)
    at = -up * sinks
    for i in 0..<count {
      let k = corners[i], n = max(0, simd_dot(feet[i], share))
      let memory = state + oCorner + i * Self.cornerSize
      for _ in 0..<8 {
        let p = poses[i], hub = p.turn * k.hub, rises = simd_dot(p.ballWay + simd_cross(p.armTurn, hub), up)
        guard abs(rises) > 1e-3 else { break }
        let steep = simd_dot(p.turn * k.axle, up), lean = max(0.3, (1 - steep * steep).squareRoot())
        let high = spec.level + sinks + (k.tyre.radius - k.tyre.crown) * lean + k.tyre.crown - n / stiffness(i)
        state[oQ + 2 * i] -= max(-0.05, min(0.05, (simd_dot(p.at + hub, up) - high) / rises))
        poses[i] = k.linkage.pose(state[oQ + 2 * i], state[oQ + 2 * count], 0, 0, from: p.whole)
      }
      let p = poses[i]
      remember(memory, p.whole)
      memory[Self.shown] = n
      guard spec.corners[i].spring.free == nil else { continue }
      let hub = p.turn * k.hub, axle = p.turn * k.axle, across = axle - up * simd_dot(axle, up)
      let lean = max(0.3, simd_length(across)), foot = hub - (up - axle * simd_dot(axle, up)) / lean * (k.tyre.radius - k.tyre.crown) - up * k.tyre.crown
      let turn = simd_dot(up * n, p.ballWay + simd_cross(p.armTurn, foot)) - k.mass * g * simd_dot(up, p.ballWay + simd_cross(p.armTurn, p.turn * k.center))
      let s = spring(i, state[oQ + 2 * i])
      if abs(s.way) > 1e-4 { corners[i].free = s.long - turn / (s.way * k.rate) }
    }
  }
  /// Puts it, as it stands, on what is under its wheels: up and tilted as a slope takes it, and on uneven ground so high that
  /// no wheel is in it.
  private func land() {
    let up = ground.up, one = simd_normalize(simd_cross(up, abs(up.x) < 0.9 ? V3(1, 0, 0) : V3(0, 0, 1))), two = simd_cross(up, one)
    let hubs = (0..<count).map { poses[$0].at + poses[$0].turn * corners[$0].hub }, stands = hubs.map { simd_dot(at + $0, up) - spec.level }
    guard hubs.contains(where: { ground.under(at + $0) != nil }) else { return }
    func misses(_ x: [V3]) -> [Double] {
      x.indices.map { i in
        let g = ground.under(x[i]) ?? (ground.level, up)
        return g.height + stands[i] / simd_dot(g.normal, up) - simd_dot(x[i], up)
      }
    }
    for _ in 0..<12 {
      let x = hubs.map { at + facing.act($0) }, miss = misses(x), middle = x.reduce(V3.zero, +) / Double(count)
      var sum = M3(0), want = V3.zero
      for i in 0..<count {
        let r = x[i] - middle, row = V3(1, simd_dot(r, one), simd_dot(r, two))
        sum += M3(row * row.x, row * row.y, row * row.z)
        want += row * miss[i]
      }
      let plane = sum.inverse * want, lean = one * plane.z - two * plane.y, a = simd_length(lean)
      let turn = a > 1e-12 ? simd_quatd(angle: a, axis: lean / a) : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
      at = middle + turn.act(at - middle) + up * plane.x
      facing = simd_normalize(turn * facing)
      if abs(plane.x) + a < 1e-9 { break }
    }
    at += up * max(0, misses(hubs.map { at + facing.act($0) }).max() ?? 0)
  }
  /// A tyre's, with the air it has now.
  private func stiffness(_ i: Int) -> Double {
    let t = corners[i].tyre
    return TyreHeat.stiffness(t, TyreHeat.pressure(t, inside: state[oCorner + i * Self.cornerSize + Self.warm + TyreHeat.inside]))
  }
  @inline(__always) private func remember(_ memory: UnsafeMutablePointer<Double>, _ q: simd_quatd) {
    let g = memory + Self.whole
    (g[0], g[1], g[2], g[3]) = (q.imag.x, q.imag.y, q.imag.z, q.real)
  }
  /// How long a spring is, and how that changes with the arm.
  @inline(__always) private func spring(_ i: Int, _ q: Double) -> (long: Double, way: Double) {
    let k = corners[i], arm = simd_quatd(angle: q, axis: k.linkage.axis).act(k.springArm), d = k.linkage.pivot + arm - k.springTop, long = simd_length(d)
    return (long, simd_dot(simd_cross(k.linkage.axis, arm), d) / long)
  }

  // MARK: Steps

  /// One step: half a step on at the speed it has, the forces and masses there, then the rest at the new speed.
  func advance(_ h: Double) {
    let u = state + oU, last = state + oA
    for i in 0..<m { half[i] = u[i] + h / 2 * last[i] }
    for i in 0..<ground.fixed {
      let p = ground.pieces[i], now = state[oGround + i]
      let speed = p.control < 0 ? 0 : max(-p.quick, min(p.quick, (controls[p.control] - now) / max(h, 0.05)))
      ground.place(i, now + speed * h / 2, speed)
      state[oGround + i] = now + speed * h
    }
    move(h / 2)
    let lying = lying
    if lying.count > 0 { lying.act(h, vehicle: solidFrame) }
    assemble(h)
    factor()
    for i in 0..<m { x[i] = load[i] }
    solve(x)
    brake(h)
    for i in 0..<count {
      let p = poses[i], a = p.turn * corners[i].axle
      let arm = u[2 * i] + h / 2 * x[2 * i], slide = u[r0] + h / 2 * x[r0]
      state[oCorner + i * Self.cornerSize + Self.seen] += h * (u[2 * i + 1] + h / 2 * x[2 * i + 1] + simd_dot(a, p.armTurn * arm + p.rackTurn * slide))
    }
    for i in 0..<m {
      last[i] = x[i]
      u[i] += h * x[i]
    }
    move(h / 2)
    if lying.isBusy { lying.advance(h) }
    state[oTime] += h
    steps += 1
  }
  @inline(__always) private func move(_ h: Double) {
    let u = state + oU
    for i in 0..<(2 * count + 1) { state[oQ + i] += h * u[i] }
    let v = V3(u[b0], u[b0 + 1], u[b0 + 2]), w = V3(u[b0 + 3], u[b0 + 4], u[b0 + 5]) * (h / 2)
    let q = facing
    at += q.act(v) * h
    facing = simd_normalize(q * simd_quatd(ix: w.x, iy: w.y, iz: w.z, r: 1))
    guard let others else { return }
    let half = others.turn * (h / 2), middle = facing.act(whole.center)
    facing = simd_normalize(simd_quatd(ix: half.x, iy: half.y, iz: half.z, r: 1) * facing)
    at += others.shift * h + middle - facing.act(whole.center)
  }

  /// Where the frame is at the middle of a step and how it moves, or one of the wheels on its upright.
  private func solidFrame(_ k: Int) -> LooseSolver.Frame {
    let v = V3(half[b0], half[b0 + 1], half[b0 + 2]), w = V3(half[b0 + 3], half[b0 + 4], half[b0 + 5]), frame = M3(facing)
    guard k > 0 else { return .init(origin: at, turn: frame, flow: frame * v, spin: frame * w, pivot: at) }
    let i = k - 1, p = poses[i], hub1 = p.turn * corners[i].hub, hub = p.at + hub1, x = at + frame * hub
    let along = (p.ballWay + simd_cross(p.armTurn, hub1)) * half[2 * i] + simd_cross(p.rackTurn, hub1) * half[r0]
    return .init(origin: x, turn: frame * p.turn, flow: frame * (v + simd_cross(w, hub) + along), spin: frame * (w + p.spin), pivot: x)
  }

  /// The masses and the loads at the middle of a step. With `h` of zero nothing that has a memory pushes.
  private func assemble(_ h: Double) {
    for i in 0..<(m * m) { mass[i] = 0 }
    for i in 0..<m { load[i] = 0 }
    let v = V3(half[b0], half[b0 + 1], half[b0 + 2]), w = V3(half[b0 + 3], half[b0 + 4], half[b0 + 5]), sv = half[r0], s = state[oQ + 2 * count]
    let place = at, frame = M3(facing), back = frame.transpose, down = back * gravity, up = ground.up
    // The frame itself.
    let vc = v + simd_cross(w, baseCenter)
    var force = (down - simd_cross(w, vc)) * baseMass + outsideForce
    if spec.air == nil { force -= vc * (Self.airDensity / 2 * spec.drag * simd_length(vc)) }
    var moment = simd_cross(baseCenter, force - outsideForce) - simd_cross(w, baseInertia * w + outsideSpin) + outsideMoment
    if let a = spec.air {
      let wind = blow(a, v, w)
      force += wind.force
      moment += wind.moment
    }
    var all = baseMass, middle = baseCenter * baseMass, about = baseInertia + Self.point(baseCenter) * baseMass
    let lying = lying
    if h > 0, lying.count > 0 {
      force += back * lying.push
      moment += back * lying.moment
    }
    if h > 0, let others {
      let push = back * others.force
      force += push
      moment += back * others.moment + simd_cross(whole.center, push)
    }
    for f in spec.feelers {
      let outer = place + frame * f.outer
      guard let hit = ground.pierced(from: place + frame * f.inner, to: outer) else { continue }
      let speed = frame * (v + simd_cross(w, f.outer)) - hit.flow, closing = -simd_dot(speed, hit.normal)
      let size = max(0, f.stiffness * hit.depth + f.damping * closing), along = speed + hit.normal * closing
      let push = back * (hit.normal * size - along * (f.grip * hit.grip * size / (simd_length(along) + 0.05)))
      force += push
      moment += simd_cross(f.outer, push)
      if let heard {
        heard[0] += size * h
        heard[1] += f.grip * hit.grip * size * simd_length(along) * h
      }
    }
    if let heard { heard[0] += (simd_length(lying.push) + (others.map { simd_length($0.force) } ?? 0)) * h }
    // The rack in its hands.
    if let r = rack {
      let hand = rackHold * (min(1, max(-1, acting[r.control])) * r.travel - s) - rackCalm * sv, over = abs(s) - r.travel
      load[r0] = hand - (over > 0 ? (s > 0 ? 1 : -1) * 2e6 * over : 0)
      mass[r0 * m + r0] = rackMass
    } else { mass[r0 * m + r0] = 1 }
    for i in 0..<count {
      let k = corners[i], memory = state + oCorner + i * Self.cornerSize, g = memory + Self.whole
      let iq = 2 * i, it = iq + 1, q = state[oQ + iq], qv = half[iq], spin = half[it]
      let p = k.linkage.pose(q, s, qv, sv, from: simd_quatd(ix: g[0], iy: g[1], iz: g[2], r: g[3]))
      poses[i] = p
      remember(memory, p.whole)
      let c1 = p.turn * k.center, c = p.at + c1, axle = p.turn * k.axle, turned = p.turn * k.inertia * p.turn.transpose
      let arm = p.ballWay + simd_cross(p.armTurn, c1), slide = simd_cross(p.rackTurn, c1)
      let whole = w + p.spin, along = arm * qv + slide * sv
      let bend = p.ballBend + simd_cross(p.bend, c1) + simd_cross(p.spin, simd_cross(p.spin, c1))
      var f = (down - simd_cross(w, v + simd_cross(w, c)) - 2 * simd_cross(w, along) - bend) * k.mass
      let gains = simd_cross(w, p.spin) + p.bend
      let n = -(turned * gains + simd_cross(whole, turned * whole + axle * (k.spin * spin)))
      // The masses.
      let pa = arm * k.mass, ps = slide * k.mass, la = turned * p.armTurn, ls = turned * p.rackTurn, le = axle * k.spin
      mass[iq * m + iq] = simd_dot(arm, pa) + simd_dot(p.armTurn, la)
      mass[it * m + iq] = simd_dot(le, p.armTurn)
      mass[it * m + it] = k.spin
      mass[r0 * m + iq] = simd_dot(slide, pa) + simd_dot(p.rackTurn, la)
      mass[r0 * m + it] = simd_dot(le, p.rackTurn)
      mass[r0 * m + r0] += simd_dot(slide, ps) + simd_dot(p.rackTurn, ls)
      let ta = simd_cross(c, pa) + la, ts = simd_cross(c, ps) + ls
      for j in 0..<3 {
        mass[(b0 + j) * m + iq] = pa[j]
        mass[(b0 + j) * m + r0] += ps[j]
        mass[(b0 + 3 + j) * m + iq] = ta[j]
        mass[(b0 + 3 + j) * m + it] = le[j]
        mass[(b0 + 3 + j) * m + r0] += ts[j]
      }
      all += k.mass
      middle += c * k.mass
      about += turned + Self.point(c) * k.mass
      load[iq] += simd_dot(arm, f) + simd_dot(p.armTurn, n)
      load[it] -= simd_dot(le, gains)
      load[r0] += simd_dot(slide, f) + simd_dot(p.rackTurn, n)
      moment += simd_cross(c, f) + n
      // The tyre.
      let hub1 = p.turn * k.hub, hub = p.at + hub1, hubArm = p.ballWay + simd_cross(p.armTurn, hub1), hubSlide = simd_cross(p.rackTurn, hub1)
      if h > 0 {
        let centre = place + frame * hub, runs = frame * (v + simd_cross(w, hub) + hubArm * qv + hubSlide * sv)
        let t = touch(i, memory, centre, frame * axle, runs, frame * (whole + axle * spin), spin, h)
        if t.load > 0 {
          let push = back * t.force, twist = back * t.moment
          f += push
          moment += simd_cross(hub, push) + twist
          load[iq] += simd_dot(hubArm, push) + simd_dot(p.armTurn, twist)
          load[it] += simd_dot(axle, twist)
          load[r0] += simd_dot(hubSlide, push) + simd_dot(p.rackTurn, twist)
        }
      }
      force += f
      // The shaft that drives it stands on the frame, not on the upright.
      let drive = outside[i]
      load[it] += drive
      load[iq] += drive * simd_dot(axle, p.armTurn)
      load[r0] += drive * simd_dot(axle, p.rackTurn)
      load[iq] -= pull(i, q, qv)
      rises[i] = (simd_dot(hub - k.linkage.pivot, up), simd_dot(hubArm, up), simd_dot(hubSlide, up))
    }
    for b in bars {
      let one = rises[b.first], two = rises[b.second], twist = b.rate * ((one.lift - drawn[b.first]) - (two.lift - drawn[b.second]))
      load[2 * b.first] -= twist * one.arm
      load[2 * b.second] += twist * two.arm
      load[r0] -= twist * (one.rack - two.rack)
    }
    for j in 0..<3 {
      load[b0 + j] = force[j]
      load[b0 + 3 + j] = moment[j]
      mass[(b0 + j) * m + b0 + j] = all
      for i in 0...j { mass[(b0 + 3 + j) * m + b0 + 3 + i] = about[i][j] }
    }
    // From the frame's place to the centre of all.
    mass[(b0 + 3) * m + b0 + 1] = -middle.z
    mass[(b0 + 3) * m + b0 + 2] = middle.y
    mass[(b0 + 4) * m + b0] = middle.z
    mass[(b0 + 4) * m + b0 + 2] = -middle.x
    mass[(b0 + 5) * m + b0] = -middle.y
    mass[(b0 + 5) * m + b0 + 1] = middle.x
  }

  /// The torque of a spring, its damper and its stops against the arm.
  @inline(__always) private func pull(_ i: Int, _ q: Double, _ qv: Double) -> Double {
    let k = corners[i], s = spring(i, q), speed = s.way * qv
    var f = k.rate * (s.long - k.free) + (speed < 0 ? k.bump : k.rebound) * speed
    if s.long < k.shortest { f += k.stop * ((s.long - k.shortest) + 0.002 * speed) }
    if s.long > k.longest { f += k.stop * ((s.long - k.longest) + 0.002 * speed) }
    return f * s.way
  }

  /// What the ground does to a tyre: its force at the wheel's middle and its moment about that, in the world.
  @inline(__always)
  private func touch(_ i: Int, _ memory: UnsafeMutablePointer<Double>, _ centre: V3, _ axle: V3, _ runs: V3, _ turns: V3, _ spin: Double, _ h: Double) -> (load: Double, force: V3, moment: V3) {
    let t = corners[i].tyre, up = ground.up, steep = simd_dot(axle, up), level = (1 - steep * steep).squareRoot()
    var bristle = SIMD2(memory[0], memory[1])
    let warm = memory + Self.warm, air = TyreHeat.pressure(t, inside: warm[TyreHeat.inside])
    func off() -> (Double, V3, V3) {
      for j in 0..<2 { memory[j] = 0 }
      for j in 0..<6 { memory[Self.shown + j] = 0 }
      if let heat = t.heat { TyreHeat.step(heat, warm, radius: t.radius, slips: 0, bends: 0, area: 0, patch: 1, holds: 0, rolls: 0, air: simd_length(runs), h) }
      return (0, .zero, .zero)
    }
    guard level > 0.05 else { return off() }
    let rise = (up - axle * steep) / level, forth = simd_cross(axle, rise)
    // A round shoulder reaches further down than a disc that leans.
    @inline(__always) func reach(_ lean: Double) -> Double { t.radius + t.crown * (1 - lean) / lean }
    var lean = max(0.3, level), radius = reach(lean)
    var o = ground.overlap(i, center: centre, axle: axle, forth: forth, rise: rise, lean: level, radius: radius)
    var size = simd_length(o.pull)
    guard o.area > 0, size > 0 else { return off() }
    var n = o.pull / size
    if !o.plain {
      let across = simd_dot(n, axle)
      lean = max(0.3, (1 - across * across).squareRoot())
      radius = reach(lean)
      o = ground.overlap(i, center: centre, axle: axle, forth: forth, rise: rise, lean: level, radius: radius)
      size = simd_length(o.pull)
      guard o.area > 0, size > 0 else { return off() }
      n = o.pull / size
    }
    let deep = o.plain ? radius - o.height : Tyre.depth(o.area, radius), patch = max(1e-6, 2 * radius * deep - deep * deep).squareRoot()
    let sink = deep * lean, share = min(4, size * lean / (2 * patch)), inward = (n - axle * simd_dot(n, axle)) / lean
    let foot = -inward * (t.radius - t.crown) - n * (t.crown - sink / 3)
    let speed = runs + simd_cross(turns, foot) - o.flow / o.length
    let weight = max(0, TyreHeat.stiffness(t, air) * sink - t.damping * simd_dot(speed, n)) * share
    let ahead = simd_normalize(simd_cross(axle, n)), side = simd_cross(ahead, n)
    let slip = SIMD2(simd_dot(speed, ahead), simd_dot(speed, side))
    let rolls = abs(spin) * t.radius
    var holds = t.heat.map { TyreHeat.hold($0, warm[TyreHeat.tread]) } ?? 1, drags = V3.zero, wet = 0.0
    let depth = depth
    if depth > 0, let water = spec.water {
      let way = runs - o.flow / o.length, over = way - n * simd_dot(way, n), fast = simd_length(over)
      holds *= WetRoad.hold(depth, pressure: air, speed: fast)
      drags = over * (-WetRoad.holdsBack(depth, width: water.width, pressure: air, speed: fast) / max(0.1, fast))
      wet = WetRoad.covers(depth)
    }
    // It leans as if it slipped a little to the other side.
    let pulled = t.lean == 0 ? slip : slip - SIMD2(0, t.lean * asin(min(1, max(-1, simd_dot(axle, n)))) * rolls)
    let grip = Tyre.pull(t, bristle: &bristle, slip: pulled, rolls: rolls, load: weight, grip: o.grip / o.length * holds, patch: patch, h)
    (memory[0], memory[1]) = (bristle.x, bristle.y)
    let spot = centre + foot
    for j in 0..<3 { memory[Self.spot + j] = spot[j] }
    let shown = memory + Self.shown
    (shown[0], shown[1], shown[2], shown[3], shown[4], shown[5]) = (weight, slip.x, slip.y, grip.force.x, grip.force.y, grip.use)
    let rub = ahead * grip.force.x + side * grip.force.y, force = n * weight + rub
    // What lies about gets its part of that back.
    for q in ground.touched { lying.pushed(q.piece - ground.fixed, -(q.pull * (weight / size) + rub * (q.length / o.length)), at: q.at, speed: runs + simd_cross(turns, q.at - centre), h) }
    let resist = -TyreHeat.rolling(t, air) * weight * t.radius * tanh(spin * 5), trail = grip.moment * spin / (abs(spin) + 0.5)
    if let heat = t.heat {
      TyreHeat.step(
        heat, warm, radius: t.radius, slips: -simd_dot(grip.force, slip), bends: -resist * spin, area: weight / (air * 1e5), patch: patch, holds: 1 - grip.use, rolls: rolls,
        air: simd_length(runs), wet: wet, h)
    }
    // Water presses on a round tyre towards its axle, so it does not turn the wheel.
    return (max(weight, 1e-12), spec.water == nil ? force : force + drags, simd_cross(foot, force) + n * trail + axle * resist)
  }

  /// What the air does to the frame, about its origin.
  private func blow(_ a: MachineAir, _ v: V3, _ w: V3) -> (force: V3, moment: V3) {
    let past = v + simd_cross(w, a.place), fast = simd_length(past), up = ground.up, k = Self.airDensity / 2 * fast
    guard let along = axles else {
      let push = -past * (k * spec.drag)
      return (push, simd_cross(a.place, push))
    }
    // Each way it takes hold of another area.
    let side = simd_cross(up, along.ahead), across = simd_dot(past, side)
    let push = -(past - side * across) * (k * spec.drag) - side * (across * k * a.side)
    let ahead = simd_dot(past, along.ahead), rises = Self.airDensity / 2 * ahead * abs(ahead), way = along.ahead * (along.base / 2)
    // Backwards it lifts as little as it would press.
    let front = up * max(0, rises) * a.front, rear = up * max(0, rises) * a.rear
    return (push + front + rear, simd_cross(a.place, push) + simd_cross(along.middle + way, front) + simd_cross(along.middle - way, rear))
  }

  /// Brakes hold with what they have, and no more than it takes to stop a wheel within the step.
  private func brake(_ h: Double) {
    rub(h)
    for i in 0..<count {
      guard let d = corners[i].disc else { continue }
      let memory = state + oCorner + i * Self.cornerSize
      // The speed in the middle of the step, as the torque works on it.
      let turns = state[oU + 2 * i + 1] + h / 2 * x[2 * i + 1]
      BrakeHeat.step(d, memory + Self.disc, rubs: abs(memory[Self.brake] * turns), air: simd_length(V3(half[b0], half[b0 + 1], half[b0 + 2])), h)
    }
  }
  /// The part of its torque that a brake has as warm as it is.
  private func holds(_ i: Int) -> Double { corners[i].disc.map { BrakeHeat.hold($0, state[oCorner + i * Self.cornerSize + Self.disc + BrakeHeat.disc]) } ?? 1 }
  private func rub(_ h: Double) {
    var any = false
    for i in 0..<count {
      let most = corners[i].brakes.reduce(0) { $0 + $1.torque * max(0, acting[$1.control]) } * holds(i) * h
      load[2 * i + 1] = most
      load[2 * i] = 0
      state[oCorner + i * Self.cornerSize + Self.brake] = 0
      guard most > 0 else { continue }
      any = true
      let column = w + i * m
      for j in 0..<m { column[j] = 0 }
      column[2 * i + 1] = 1
      solve(column)
    }
    guard any else { return }
    for _ in 0..<30 {
      var change = 0.0
      for i in 0..<count where load[2 * i + 1] > 0 {
        var speed = state[oU + 2 * i + 1] + h * x[2 * i + 1]
        for j in 0..<count where load[2 * j + 1] > 0 { speed += w[j * m + 2 * i + 1] * load[2 * j] }
        let was = load[2 * i], own = w[i * m + 2 * i + 1]
        load[2 * i] = max(-load[2 * i + 1], min(load[2 * i + 1], was - speed / own))
        change = max(change, abs(load[2 * i] - was) * own)
      }
      if change < 1e-13 { break }
    }
    for i in 0..<count where load[2 * i] != 0 {
      let size = load[2 * i] / h, column = w + i * m
      for j in 0..<m { x[j] += size * column[j] }
      state[oCorner + i * Self.cornerSize + Self.brake] = size
    }
  }

  /// Two corners share nothing but the frame and the rack.
  private func factor() {
    for i in 0..<m {
      let row = mass + i * m
      for j in (i < r0 ? i & ~1 : 0)...i {
        let other = mass + j * m
        var sum = row[j]
        for k in (j < r0 ? j & ~1 : 0)..<j { sum -= row[k] * other[k] }
        row[j] = i == j ? 1 / max(1e-12, sum).squareRoot() : sum * other[j]
      }
    }
  }
  private func solve(_ x: UnsafeMutablePointer<Double>) {
    for i in 0..<m {
      let row = mass + i * m
      var sum = x[i]
      for k in (i < r0 ? i & ~1 : 0)..<i { sum -= row[k] * x[k] }
      x[i] = sum * row[i]
    }
    for i in (0..<m).reversed() {
      x[i] *= mass[i * m + i]
      let row = mass + i * m
      for k in (i < r0 ? i & ~1 : 0)..<i { x[k] -= row[k] * x[i] }
    }
  }

  // MARK: What a driver knows

  /// The middle between the axles and the way from the rear to the front one, in the frame as drawn, by which wheels steer. Nil
  /// when all or none of them do.
  private(set) lazy var axles: (middle: V3, ahead: V3, base: Double)? = {
    let hubs = corners.map { $0.linkage.pivot + $0.linkage.ball + $0.hub }, up = ground.up
    let front = corners.indices.filter { corners[$0].steers }, rear = corners.indices.filter { !corners[$0].steers }
    guard !front.isEmpty, !rear.isEmpty else { return nil }
    func mean(_ of: [Int]) -> V3 { of.reduce(V3.zero) { $0 + hubs[$1] } / Double(of.count) }
    let between = Self.square(mean(front) - mean(rear), up), base = simd_length(between)
    return base > 0.1 ? ((mean(front) + mean(rear)) / 2, between / base, base) : nil
  }()
  /// How far the front wheels turn to the left for all of the steering, its weight, and its grip at the start.
  private(set) lazy var handling: (steers: Double, mass: Double, grip: Double) = {
    let front = corners.indices.filter { corners[$0].steers }, still = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    var turn = 0.0
    if let r = rack {
      for i in front { turn += simd_dot(corners[i].linkage.pose(0, 0, 0, 0, from: still).rackTurn, ground.up) * r.travel / Double(front.count) }
    }
    let all = baseMass + (cargo?.mass ?? 0) + corners.reduce(0) { $0 + $1.mass }
    return (turn, all, corners.map { k in k.tyre.grip * (k.tyre.heat.map { TyreHeat.hold($0, $0.start) } ?? 1) }.min() ?? 1)
  }()
  /// How much all of a brake slows it, as warm as its discs are.
  func stops(by control: Int?) -> Double {
    (0..<count).reduce(0) { sum, i in
      let k = corners[i]
      return sum + k.brakes.reduce(0) { $0 + ($1.control == control ? $1.torque : 0) } * holds(i) / k.tyre.radius
    } / handling.mass
  }
  /// Millimetres of water on the ground.
  var depth: Double { spec.water.map { max(0, acting[$0.control]) } ?? 0 }
  /// What the water leaves of the grip while it stands, and how much of that it takes for each (m/s)². Nil in the dry.
  var wet: (share: Double, lifts: Double)? {
    let depth = depth
    guard depth > 0 else { return nil }
    let soft = (0..<count).map { TyreHeat.pressure(corners[$0].tyre, inside: state[oCorner + $0 * Self.cornerSize + Self.warm + TyreHeat.inside]) }.min() ?? 2
    return (WetRoad.share(depth), WetRoad.lifts(depth, soft))
  }
  /// What its tyres hold on a dry road as warm as they are.
  var grip: Double {
    (0..<count).map { i in
      let t = corners[i].tyre
      return t.grip * (t.heat.map { TyreHeat.hold($0, state[oCorner + i * Self.cornerSize + Self.warm + TyreHeat.tread]) } ?? 1)
    }.min() ?? 1
  }
  /// How the middle between the axles moves now.
  func seenByDriver() -> (place: V3, way: V3, speed: Double, turning: Double)? {
    guard let a = axles else { return nil }
    let u = state + oU, q = facing, w = V3(u[b0 + 3], u[b0 + 4], u[b0 + 5]), v = V3(u[b0], u[b0 + 1], u[b0 + 2]) + simd_cross(w, a.middle), up = ground.up
    let ahead = Self.square(q.act(a.ahead), up), flow = Self.square(q.act(v), up), speed = simd_dot(flow, simd_normalize(ahead)), x = at + q.act(a.middle)
    // Too slow to see where it goes: where it points.
    return (x - up * simd_dot(x, up), speed > 1 ? simd_normalize(flow) : simd_normalize(ahead), speed, simd_dot(q.act(w), up))
  }

  // MARK: Readings

  /// Where its frame is.
  var frame: MachinePlacement { MachinePlacement(position: at, turn: facing) }
  /// How it goes as one thing, in its own seconds.
  var motion: MachineMotion {
    let u = speeds, q = facing, w = V3(u[3], u[4], u[5])
    return MachineMotion(place: at + q.act(whole.center), turn: q, speed: q.act(V3(u[0], u[1], u[2]) + simd_cross(w, whole.center)), spin: q.act(w))
  }
  func read() -> (frame: MachinePlacement, vehicle: MachineVehicle) {
    pose()
    let u = state + oU, last = state + oA
    func vector(_ p: UnsafeMutablePointer<Double>) -> V3 { V3(p[0], p[1], p[2]) }
    var hands = 0.0
    if let r = rack { hands = (rackHold * (min(1, max(-1, acting[r.control])) * r.travel - state[oQ + 2 * count]) - rackCalm * u[r0]) * r.reach }
    let v = vector(u + b0), w = vector(u + b0 + 3)
    return (
      MachinePlacement(position: at, turn: facing),
      MachineVehicle(
        corners: (0..<count).map { i in
          let k = corners[i], p = poses[i], memory = state + oCorner + i * Self.cornerSize, g = memory + Self.shown, warm = memory + Self.warm
          let warmth = k.tyre.heat.map { _ in
            MachineVehicle.Warmth(
              tread: warm[TyreHeat.tread], inside: warm[TyreHeat.inside], contact: warm[TyreHeat.tread] + warm[TyreHeat.flash].squareRoot(),
              pressure: TyreHeat.pressure(k.tyre, inside: warm[TyreHeat.inside]), burns: warm[TyreHeat.burns], made: warm[TyreHeat.made], given: warm[TyreHeat.given])
          }
          return .init(
            upright: MachinePlacement(position: p.at - p.turn * spec.corners[i].lowerBall, turn: p.whole), lift: simd_dot(p.at + p.turn * k.hub - k.linkage.pivot, ground.up) - drawn[i],
            spring: spring(i, state[oQ + 2 * i]).long, load: g[0], slip: [g[1], g[2]], force: [g[3], g[4]], use: g[5], touch: g[0] > 0 ? vector(memory + Self.spot) : nil, warmth: warmth,
            disc: k.disc.map { _ in
              let m = memory + Self.disc
              return .init(celsius: m[BrakeHeat.disc], made: m[BrakeHeat.made], given: m[BrakeHeat.given])
            })
        }, speed: v, turning: w, faster: vector(last + b0) + simd_cross(w, v), swinging: vector(last + b0 + 3), hands: hands, ground: (0..<ground.fixed).map { state[oGround + $0] }, water: depth))
  }
  /// Where a number of a wheel is kept.
  func wire(_ i: Int, _ sign: MachineWheelSign) -> UnsafePointer<Double>? {
    guard (0..<count).contains(i) else { return nil }
    let memory = state + oCorner + i * Self.cornerSize
    switch sign {
    case .load, .slipAlong, .slipAcross, .forceAlong, .forceAcross, .use: return UnsafePointer(memory + Self.shown + sign.rawValue)
    case .brake: return UnsafePointer(memory + Self.brake)
    case .place: return UnsafePointer(state + oQ + 2 * i + 1)
    case .speed: return UnsafePointer(state + oU + 2 * i + 1)
    }
  }
  /// What each tyre does to the ground now.
  func scuffs(_ out: inout [Scuff]) {
    pose()
    let q = facing, up = ground.up
    for i in 0..<count {
      let memory = state + oCorner + i * Self.cornerSize, g = memory + Self.shown
      guard g[0] > 0 else { out[i] = .air; continue }
      // As on level ground: marks and smoke are not so particular.
      let ahead = simd_normalize(simd_cross(q.act(poses[i].turn * corners[i].axle), up)), side = simd_cross(ahead, up), slides = ahead * g[1] + side * g[2]
      out[i] = Scuff(
        at: SIMD3(Float(memory[Self.spot]), Float(memory[Self.spot + 1]), Float(memory[Self.spot + 2])),
        burns: corners[i].tyre.heat == nil ? 0 : Float(max(0, memory[Self.warm + TyreHeat.burns])),
        ahead: SIMD2(Float(ahead.x), Float(ahead.z)), slides: SIMD2(Float(slides.x), Float(slides.z)))
    }
  }
  /// The box around each of the frame's solids.
  private lazy var rooms = spec.solids.compactMap { points in points.first.map { p in (low: points.reduce(p, simd_min), high: points.reduce(p, simd_max)) } }
  /// What of it is in the way of the air: a box around the frame's solids, and each wheel.
  func stirs() -> (bodies: [MachineStir.Body], speed: SIMD3<Float>) {
    pose()
    func vector(_ p: UnsafeMutablePointer<Double>) -> V3 { V3(p[0], p[1], p[2]) }
    let q = facing, u = state + oU, v = vector(u + b0), w = vector(u + b0 + 3), here = SIMD3<Double>(state[0], state[1], state[2])
    func body(_ form: MachineStir.Body.Form, _ at: V3, _ turn: simd_quatd, _ spin: V3) -> MachineStir.Body {
      let t = (q * turn).normalized
      return .init(form: form, place: SIMD3<Float>(here + q.act(at)), speed: SIMD3<Float>(q.act(v + simd_cross(w, at))),
                   turn: simd_quatf(ix: Float(t.imag.x), iy: Float(t.imag.y), iz: Float(t.imag.z), r: Float(t.real)), spin: SIMD3<Float>(q.act(w + spin)))
    }
    var bodies = [MachineStir.Body]()
    for (low, high) in rooms { bodies.append(body(.box(half: SIMD3<Float>((high - low) / 2)), (low + high) / 2, simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), .zero)) }
    for i in 0..<count {
      let k = corners[i], p = poses[i], axle = simd_normalize(p.turn * k.axle)
      bodies.append(body(.wheel(radius: Float(k.tyre.radius), half: Float(max(k.tyre.crown, 0.05))), p.at + p.turn * k.hub, simd_quatd(from: V3(0, 1, 0), to: axle), axle * u[2 * i + 1]))
    }
    return (bodies, SIMD3<Float>(q.act(v)))
  }
  /// A wheel's, an arm's or the rack's place and speed.
  enum Part: Equatable { case wheel(Int), lower(Int), upper(Int), rack }
  func read(_ part: Part) -> (place: Double, speed: Double) {
    let u = state + oU
    switch part {
    case .wheel(let i): return (state[oQ + 2 * i + 1], u[2 * i + 1])
    case .lower(let i): return (state[oQ + 2 * i], u[2 * i])
    case .rack: return (state[oQ + 2 * count], u[r0])
    case .upper(let i):
      let k = corners[i], p = poses[i], arm = p.at + p.turn * k.linkage.top - k.highPivot, out = Self.square(arm, k.highAxis)
      let angle = atan2(simd_dot(k.highAxis, simd_cross(k.highArm, out)), simd_dot(k.highArm, out))
      let speed = p.ballWay * u[2 * i] + simd_cross(p.spin, p.turn * k.linkage.top)
      return (angle, simd_dot(speed, simd_cross(k.highAxis, out)) / simd_length_squared(out))
    }
  }

  /// In joules: its motion, its height, its springs, bars and level tyres. Without dampers, grip and drag it stays.
  var energy: Double {
    let u = state + oU
    for i in 0..<m { half[i] = u[i] }
    assemble(0)
    var sum = 0.0
    for i in 0..<m { for j in 0...i { sum += mass[i * m + j] * u[i] * u[j] * (i == j ? 0.5 : 1) } }
    let frame = M3(facing), up = ground.up, g = simd_length(gravity)
    var lifts = [Double]()
    sum += baseMass * g * simd_dot(at + frame * baseCenter, up)
    for i in 0..<count {
      let k = corners[i], p = poses[i], hub = p.at + p.turn * k.hub
      sum += k.mass * g * simd_dot(at + frame * (p.at + p.turn * k.center), up)
      let s = spring(i, state[oQ + 2 * i]).long
      sum += k.rate / 2 * (s - k.free) * (s - k.free) + k.stop / 2 * (pow(min(0, s - k.shortest), 2) + pow(max(0, s - k.longest), 2))
      let axle = frame * (p.turn * k.axle), steep = simd_dot(axle, up), lean = max(0.3, (1 - steep * steep).squareRoot())
      let sink = max(0, (k.tyre.radius - k.tyre.crown) * lean + k.tyre.crown - (simd_dot(at + frame * hub, up) - ground.level))
      sum += stiffness(i) / 2 * sink * sink
      lifts.append(simd_dot(hub - k.linkage.pivot, up) - drawn[i])
    }
    for b in bars { sum += b.rate / 2 * pow(lifts[b.first] - lifts[b.second], 2) }
    return sum
  }

  /// Of all that hangs from the frame, and the frame, in the world. Like the energy for tests.
  var momentum: V3 {
    let u = state + oU
    for i in 0..<m { half[i] = u[i] }
    assemble(0)
    var sum = V3.zero
    for k in 0..<3 { for j in 0..<m { sum[k] += mass[max(b0 + k, j) * m + min(b0 + k, j)] * u[j] } }
    return facing.act(sum)
  }

  deinit {
    for p in [state, outside, controls, acting, mass, load, half, x, w] { p.deallocate() }
    heard?.deallocate()
  }

  /// What a point of 1 kg at `d` weighs against turning about the origin.
  private static func point(_ d: V3) -> M3 { M3(diagonal: V3(repeating: simd_dot(d, d))) - M3(d * d.x, d * d.y, d * d.z) }
  private static func square(_ v: V3, _ axis: V3) -> V3 { v - axis * simd_dot(v, axis) }
}
