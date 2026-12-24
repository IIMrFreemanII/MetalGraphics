import Foundation
import simd

/// A machine worked out in parts. Where a shaft between two halves is soft, as the springs in a clutch are, each half can
/// go at its own pace: an engine in steps of half a degree, the gears behind it in steps four times as long. They meet
/// every quarter of a millisecond, tell each other what the shaft between them carries, and go on. What one part needs
/// grows with the cube of its contacts, so that two halves take far less time than the whole.
///
/// Parts share the housing. One of them moves it, the one with the most in it that is out of balance. The others feel it
/// shake, a meeting later, and give it what they change of their momentum and their spin, so that nothing of either is lost.
///
/// With a chassis all of them are carried in that, and a shaft that is apart may end at one of its wheels. With a housing on mounts in
/// the chassis some hang in the one and some in the other. The housing goes first, over ground that moves as the chassis did when they
/// met, and the chassis then takes what the mounts have pushed.
///
/// Without cuts and a chassis it is the one `MachineSolver`, bit for bit.
public final class MachineGroup {
  /// The longest time between two meetings.
  public static let interval = 2.5e-4

  public let model: MachineModel
  /// How many numbers a state has.
  public let stateSize: Int
  let parts: [Part]
  /// Where the part with the housing is in `parts`, or -1 without one.
  let owner: Int
  let chassis: ChassisSolver?
  /// All of it in one piece.
  private let lone: MachineSolver?
  /// Where the chassis has its state, and which bodies it moves.
  private let chassisFrom: Int
  private let hung: [Int: ChassisSolver.Part]
  private let links: [Link]
  private let rider: MachineRider?
  private let driver: MachineDriver?, course: DriveCourse?
  /// While it settles before the first tick, a driver waits.
  private var settling = false
  /// By body, by coupling and by cylinder of the whole: its part and its number there.
  private let bodies, couplings, cylinders: [(part: Int, index: Int)]
  /// What the cut shafts carry, what the rider has in mind, how the housing accelerated last, and the momentum of what is
  /// carried in it. They are the end of a state.
  private let own: UnsafeMutablePointer<Double>
  private let ownSize: Int
  /// The time between two meetings that the lightest end of a cut shaft can bear.
  let meeting: Double
  /// What writes down how it went, while it is set. Nothing the machine does depends on it.
  var tap: MachineTap? { didSet { lone?.tap = tap } }

  func takeSpent() -> AfterBurn.Spent { parts.reduce(.zero) { $0 + $1.solver.takeSpent() } }

  struct Part {
    let solver: MachineSolver
    /// Where its state begins.
    let from: Int
    /// What turns in the housing without moving it: each freedom with its axis there and what it weighs against turning.
    let turning: [(freedom: Int, axis: V3, inertia: Double)]
    /// Whether it hangs in the chassis, not in the housing.
    let inFrame: Bool
  }
  private struct Link {
    let coupling: Int
    /// A part and its freedom, or -1 and a wheel of the chassis.
    let first, second: (part: Int, freedom: Int)
    /// -1 where the two count their angles against each other.
    let way, stiffness, damping: Double
    /// The two axes where each end hangs, when one hangs in the housing and one in the chassis: then their own turning counts too.
    var axes: (V3, V3)?
    var firstInFrame = false
  }
  /// The housing's mass and centre, with all that hangs in it.
  private let load: MachineBase?

  public init(_ model: MachineModel) throws {
    self.model = model
    guard model.driver == nil || model.chassis != nil else { throw MachineError("A driver needs a chassis with one axle that steers.") }
    guard !model.cuts.isEmpty || model.chassis != nil else {
      let one = try MachineSolver(model)
      (lone, chassis, chassisFrom, hung) = (one, nil, 0, [:])
      parts = [Part(solver: one, from: 0, turning: [], inFrame: false)]
      load = nil
      stateSize = one.stateSize
      (links, rider, driver, course, owner, meeting, ownSize) = ([], nil, nil, nil, -1, .infinity, 0)
      (bodies, couplings, cylinders) = ([], [], [])
      own = .allocate(capacity: 1)
      own.initialize(to: 0)
      return
    }
    lone = nil
    let count = model.bodies.count
    var hung = [Int: ChassisSolver.Part]()
    if let c = model.chassis {
      func take(_ i: Int, _ part: ChassisSolver.Part) throws {
        guard model.bodies.indices.contains(i), hung[i] == nil else { throw MachineError("Two parts of the chassis are the same body, or it does not exist.") }
        hung[i] = part
      }
      for (i, k) in c.corners.enumerated() {
        try take(k.wheel, .wheel(i))
        try take(k.lower, .lower(i))
        try take(k.upper, .upper(i))
      }
      if let r = c.rack { try take(r.body, .rack) }
      for (i, b) in model.bodies.enumerated() {
        if let p = b.parent, hung[i] != nil || hung[p] != nil { throw MachineError("\(b.name) cannot be mounted on \(model.bodies[p].name): one of them belongs to the chassis.") }
      }
      for (i, k) in model.couplings.enumerated() {
        guard let b = k.bodies.first(where: { hung[$0] != nil }) else { continue }
        guard model.cuts.contains(i), case .wheel = hung[b]! else {
          throw MachineError("The \(k.name(model.bodies)) cannot act on \(model.bodies[b].name): the chassis moves it. Only a shaft that is apart can drive a wheel.")
        }
      }
    }
    self.hung = hung
    // What hangs together without the cuts.
    var root = Array(0..<count)
    func find(_ i: Int) -> Int {
      var i = i
      while root[i] != i { i = root[i] }
      return i
    }
    func join(_ a: Int, _ b: Int) throws {
      guard root.indices.contains(a), root.indices.contains(b) else { throw MachineError("A coupling names a body that does not exist.") }
      let (x, y) = (find(a), find(b))
      root[max(x, y)] = min(x, y)
    }
    for (i, b) in model.bodies.enumerated() { if let p = b.parent { try join(i, p) } }
    var riding: MachineRider?
    for (i, c) in model.couplings.enumerated() {
      if case .rider(let r) = c {
        guard riding == nil else { throw MachineError("A machine has one rider.") }
        riding = r
        continue
      }
      if model.cuts.contains(i) {
        guard case .shaft(let a, let b, _, _) = c else { throw MachineError("Only a shaft can be apart, not the \(c.name(model.bodies)).") }
        guard model.bodies.indices.contains(a), model.bodies.indices.contains(b), model.bodies[a].parent == nil, model.bodies[b].parent == nil else {
          throw MachineError("The \(c.name(model.bodies)) can only be apart between two shafts in the housing.")
        }
        continue
      }
      let all = c.bodies
      for b in all.dropFirst() { try join(all[0], b) }
    }
    let roots = (0..<count).filter { find($0) == $0 && hung[$0] == nil }
    let both = model.base != nil && model.chassis != nil
    /// Whether a body hangs in the chassis.
    func framed(_ i: Int) -> Bool {
      guard model.chassis != nil else { return false }
      var i = i
      while let p = model.bodies[i].parent { i = p }
      return !(both && model.base!.carries.contains(i))
    }
    if both {
      for i in 0..<count where hung[i] == nil && framed(i) != framed(find(i)) {
        let other = (0..<count).first { find($0) == find(i) && framed($0) == framed(find(i)) }!
        throw MachineError("\(model.bodies[i].name) and \(model.bodies[other].name) act on each other, but one hangs in the housing and one in the chassis. Only a shaft that is apart can join them.")
      }
      guard roots.contains(where: { !framed($0) }) else { throw MachineError("Nothing moves in the housing on the chassis.") }
      for case .brake(let b, _, _, true) in model.couplings where !framed(b) { throw MachineError("The brake of \(model.bodies[b].name) holds on to the ground, which moves under a housing in a chassis.") }
    }
    for i in model.cuts {
      guard model.couplings.indices.contains(i), case .shaft(let a, let b, _, _) = model.couplings[i] else { throw MachineError("A cut names a shaft that does not exist.") }
      guard find(a) != find(b) else {
        throw MachineError("The \(model.couplings[i].name(model.bodies)) cannot be apart: its two ends are joined another way as well.")
      }
    }
    // The bodies and couplings of each, in their own order.
    var bodyAt = [(part: Int, index: Int)](), lists = [[Int]](repeating: [], count: roots.count)
    for i in 0..<count {
      if let h = hung[i] {
        if case .wheel(let k) = h { bodyAt.append((-1, k)) } else { bodyAt.append((-1, -1)) }
        continue
      }
      let p = roots.firstIndex(of: find(i))!
      bodyAt.append((p, lists[p].count))
      lists[p].append(i)
    }
    var couplingAt = [(part: Int, index: Int)](), cylinderAt = [(part: Int, index: Int)]()
    var acting = [[MachineCoupling]](repeating: [], count: roots.count), gases = [Int](repeating: 0, count: roots.count)
    for (i, c) in model.couplings.enumerated() {
      let all = c.bodies
      var isRider = false
      if case .rider = c { isRider = true }
      guard !model.cuts.contains(i), !isRider, let first = all.first else {
        couplingAt.append((-1, isRider ? -1 : model.cuts.firstIndex(of: i) ?? -1))
        continue
      }
      let p = bodyAt[first].part
      couplingAt.append((p, acting[p].count))
      acting[p].append(c.moved { bodyAt[$0].index })
      if case .cylinder = c {
        cylinderAt.append((p, gases[p]))
        gases[p] += 1
      }
    }
    // The housing goes with whatever shakes it most.
    let plans = try lists.indices.map { p in
      MachineModel(
        bodies: lists[p].map { i in
          var b = model.bodies[i]
          b.parent = b.parent.map { bodyAt[$0].index }
          return b
        }, couplings: acting[p], controls: model.controls, gravity: model.gravity, longestStep: model.longestStep, largestTurn: model.largestTurn,
        manifold: gases[p] > 0 ? model.manifold : nil)
    }
    var owner = -1
    if model.base != nil {
      let shaking = try plans.map { m in try MachinePlan(m).bodies.reduce(0.0) { $1.constant ? $0 : $0 + $1.mass } }
      owner = shaking.indices.filter { !framed(roots[$0]) }.max { shaking[$0] < shaking[$1] }!
    }
    var made = [Part](), from = 0
    var whole = model.base, carrying = model.chassis.map { MachineBase(mass: $0.mass, center: $0.center, inertia: $0.inertia, mounts: []) }
    for p in plans.indices where p != owner {
      let s = try MachineSolver(plans[p]), inFrame = framed(roots[p])
      if inFrame { carrying = s.weighing(on: carrying!) } else if whole != nil { whole = s.weighing(on: whole!) }
      made.append(Part(solver: s, from: 0, turning: whole == nil && carrying == nil ? [] : s.turnInHousing(), inFrame: inFrame))
    }
    if owner >= 0 {
      var m = plans[owner]
      m.base = whole
      let s = try MachineSolver(m)
      made.insert(Part(solver: s, from: 0, turning: [], inFrame: false), at: owner)
      if both { whole = s.weighing(on: whole!) }
    }
    made = made.map { p in
      defer { from += p.solver.stateSize }
      return Part(solver: p.solver, from: from, turning: p.turning, inFrame: p.inFrame)
    }
    parts = made
    self.owner = owner
    load = both ? whole : nil
    let frame = try model.chassis.map { try ChassisSolver($0, whole: carrying!, model: model) }
    if both, let l = whole { frame!.cargo = (l.mass, model.base!.place + model.base!.turn.act(l.center)) }
    chassis = frame
    chassisFrom = from
    from += frame?.stateSize ?? 0
    rider = riding
    driver = model.driver
    if let d = model.driver {
      guard let c = frame, c.axles != nil else { throw MachineError("A driver needs a chassis with one axle that steers.") }
      for i in [d.on, d.speed, d.throttle, d.clutch, d.gear] + [d.brake, d.steering, d.starter].compactMap({ $0 }) where !model.controls.indices.contains(i) {
        throw MachineError("The driver works a control that does not exist.")
      }
      guard bodyAt.indices.contains(d.engine), bodyAt[d.engine].part >= 0 else { throw MachineError("The driver needs an engine.") }
      guard !d.gears.isEmpty, d.gears.allSatisfy({ $0.ratio > 0 }), d.low > 0, d.high > d.low, d.easy > d.high, d.hard >= d.easy else {
        throw MachineError("The driver needs gears that go forwards, and engine speeds that rise from pulling away to shifting up.")
      }
      let grip = c.handling.grip * 9.81
      course = try model.world?.path.map { try DriveCourse($0, up: c.ground.up, side: d.bends * grip, stop: 0.45 * grip) }
    } else { course = nil }
    var most = min(Self.interval, model.chassis?.longestStep ?? Self.interval)
    links = model.cuts.map { i in
      guard case .shaft(let a, let b, let k, let c) = model.couplings[i] else { fatalError() }
      let one = model.bodies[a], two = model.bodies[b]
      func seen(_ v: V3, _ i: Int) -> V3 { both && !framed(i) ? model.base!.turn.act(v) : v }
      let way: Double = simd_dot(seen(one.turn.act(one.axis), a), seen(two.turn.act(two.axis), b)) < 0 ? -1 : 1
      for end in [a, b] {
        let at = bodyAt[end], inertia = at.part < 0 ? frame!.spin(at.index) : made[at.part].solver.turning(at.index)
        most = min(most, 0.6 * (inertia / k).squareRoot(), c > 0 ? 0.6 * inertia / c : .infinity)
      }
      func at(_ i: Int) -> (part: Int, freedom: Int) { bodyAt[i].part < 0 ? (-1, bodyAt[i].index) : (bodyAt[i].part, made[bodyAt[i].part].solver.bodies[bodyAt[i].index].freedom) }
      var link = Link(coupling: i, first: at(a), second: at(b), way: way, stiffness: k, damping: c)
      if both, framed(a) != framed(b) {
        link.axes = (one.turn.act(simd_normalize(one.axis)), two.turn.act(simd_normalize(two.axis)))
        link.firstInFrame = framed(a)
      }
      return link
    }
    meeting = most
    (bodies, couplings, cylinders) = (bodyAt, couplingAt, cylinderAt)
    ownSize = links.count + (riding == nil ? 0 : Ride.size) + (model.driver == nil ? 0 : Drive.size) + (both ? 24 : 12)
    stateSize = from + ownSize
    own = .allocate(capacity: ownSize)
    own.initialize(repeating: 0, count: ownSize)
  }
  deinit { own.deallocate() }

  // MARK: State

  public func reset(running: Bool = false) {
    chassis?.reset(running: running)
    if load != nil { parts[owner].solver.footing = footing() }
    for p in parts { p.solver.reset(running: running) }
    if load != nil, running {
      // It goes along from the start.
      let s = parts[owner].solver, g = s.footing!, q = turned(s).inverse, v = q.act(g.flow), w = q.act(g.spin)
      for k in 0..<3 { (s.state[s.oU + s.n + k], s.state[s.oU + s.n + 3 + k]) = (v[k], w[k]) }
    }
    for i in 0..<ownSize { own[i] = 0 }
    remember()
  }
  /// Takes what is carried in the housing as it moves now, so that this does not push it.
  private func remember() {
    guard owner >= 0 || chassis != nil else { return }
    func remember(_ inFrame: Bool) {
      let held = shake(inFrame) + 6
      var flow = V3.zero, spin = V3.zero
      for (i, p) in parts.enumerated() where i != owner && p.inFrame == inFrame {
        let m = p.solver.momentum(now: true)
        flow += m.flow
        spin += m.spin
      }
      for k in 0..<3 { (held[k], held[3 + k]) = (flow[k], spin[k]) }
    }
    if owner >= 0 { remember(false) }
    if chassis != nil { remember(true) }
  }
  /// How the housing, or the chassis, accelerated last, and the momentum of what it carries.
  @inline(__always) private func shake(_ inFrame: Bool) -> UnsafeMutablePointer<Double> { own + ownSize - (load != nil && !inFrame ? 24 : 12) }
  /// Where the chassis has the housing's place at rest, and how that moves.
  private func footing() -> MachineSolver.Footing {
    let c = chassis!, base = model.base!, q = c.facing, u = c.speeds, arm = q.act(base.place), w = q.act(V3(u[3], u[4], u[5]))
    return .init(
      place: V3(c.state[0], c.state[1], c.state[2]) + arm, turn: simd_normalize(q * base.turn), flow: q.act(V3(u[0], u[1], u[2])) + simd_cross(w, arm), spin: w)
  }
  private func turned(_ s: MachineSolver) -> simd_quatd {
    let p = s.state + s.oBase + 3
    return simd_quatd(ix: p[0], iy: p[1], iz: p[2], r: p[3])
  }
  public func save(into p: UnsafeMutablePointer<Double>) {
    for part in parts { part.solver.save(into: p + part.from) }
    chassis?.save(into: p + chassisFrom)
    (p + stateSize - ownSize).update(from: own, count: ownSize)
  }
  public func load(from p: UnsafePointer<Double>) {
    for part in parts { part.solver.load(from: p + part.from) }
    chassis?.load(from: p + chassisFrom)
    own.update(from: p + stateSize - ownSize, count: ownSize)
  }
  public var snapshot: [Double] {
    get { [Double](unsafeUninitializedCapacity: stateSize) { buffer, count in
      save(into: buffer.baseAddress!)
      count = stateSize
    } }
    set { newValue.withUnsafeBufferPointer { load(from: $0.baseAddress!) } }
  }
  public func setControl(_ i: Int, _ value: Double) {
    for p in parts { p.solver.setControl(i, value) }
    if let c = chassis { (c.controls[i], c.acting[i]) = (value, value) }
  }
  /// Changes a body's speed, as a knock does.
  public func setSpeed(_ body: Int, _ value: Double) {
    if let lone { return lone.setSpeed(body, value) }
    if let h = hung[body] {
      if case .wheel(let i) = h { chassis!.setSpin(i, value) }
      return
    }
    parts[bodies[body].part].solver.setSpeed(bodies[body].index, value)
    remember()
  }
  /// Seconds of the machine's own time.
  public var time: Double { chassis?.time ?? parts[0].solver.time }
  /// Steps taken in all parts since it was made, and how many of them had contacts that did not settle.
  public var steps: Int { parts.reduce(chassis?.steps ?? 0) { $0 + $1.solver.steps } }
  public var unsettled: Int { parts.reduce(0) { $0 + $1.solver.unsettled } }

  /// The solver that has a cylinder, a coupling or a body, and its number there.
  func cylinder(_ i: Int) -> (MachineSolver, Int)? {
    if let lone { return (0..<lone.plan.cylinders.count).contains(i) ? (lone, i) : nil }
    return cylinders.indices.contains(i) ? (parts[cylinders[i].part].solver, cylinders[i].index) : nil
  }
  func holder(_ coupling: Int) -> (MachineSolver, Int)? {
    if let lone { return (lone, coupling) }
    return couplings.indices.contains(coupling) && couplings[coupling].part >= 0 ? (parts[couplings[coupling].part].solver, couplings[coupling].index) : nil
  }
  func holder(ofBody i: Int) -> (MachineSolver, Int)? {
    if let lone { return model.bodies.indices.contains(i) ? (lone, i) : nil }
    return bodies.indices.contains(i) && bodies[i].part >= 0 ? (parts[bodies[i].part].solver, bodies[i].index) : nil
  }
  func acting(_ control: Int) -> UnsafePointer<Double>? {
    guard model.controls.indices.contains(control) else { return nil }
    return UnsafePointer((chassis?.acting ?? parts[0].solver.acting) + control)
  }

  // MARK: Steps

  /// Runs for a time. A `part` of 0.4 does the first 40% of the same steps, and the last of them in part.
  public func advance(_ seconds: Double, part: Double = 1) {
    if let lone { return lone.advance(seconds, part: part) }
    guard seconds > 0, part > 0 else { return }
    chassis?.begin(seconds)
    let count = max(1, Int((seconds / meeting - 1e-9).rounded(.up)))
    let h = seconds / Double(count), whole = part >= 1 ? Double(count) : part * Double(count)
    for i in 0..<Int(whole) {
      meet(h, 1)
      tap?.tell(Double(i + 1) * h)
    }
    let rest = whole - whole.rounded(.down)
    if rest > 1e-9 { meet(h, rest) }
  }
  func advance(settling seconds: Double) {
    if let lone { return lone.advance(settling: seconds) }
    let ticks = Int((seconds * MachineRun.rate).rounded(.up))
    // What lies about waits for the first tick.
    chassis?.loose.frozen = true
    settling = true
    defer {
      chassis?.loose.frozen = false
      settling = false
    }
    for tick in 0..<ticks {
      advance(1 / MachineRun.rate)
      if tick < ticks / 3 {
        for p in parts { p.solver.keepUp() }
        remember()
      }
    }
  }

  /// How far one end of a shaft has turned, and how fast it does.
  @inline(__always) private func end(_ e: (part: Int, freedom: Int)) -> (angle: Double, speed: Double) {
    guard e.part >= 0 else { return chassis!.seen(e.freedom) }
    let s = parts[e.part].solver
    return (s.state[e.freedom], s.state[s.oU + e.freedom])
  }
  @inline(__always) private func twist(_ e: (part: Int, freedom: Int), _ torque: Double) {
    if e.part >= 0 { parts[e.part].solver.outside[e.freedom] += torque } else { chassis!.outside[e.freedom] += torque }
  }

  /// One meeting, and the time until the next, or a `part` of it.
  private func meet(_ h: Double, _ part: Double) {
    if let r = rider { ride(r, h * part) }
    if let d = driver { drive(d, h * part) }
    for p in parts { for f in 0..<p.solver.n { p.solver.outside[f] = 0 } }
    if let c = chassis {
      for i in 0..<c.count { c.outside[i] = 0 }
      if !links.isEmpty { c.pose() }
    }
    guard owner >= 0 || chassis != nil else {
      for (i, l) in links.enumerated() {
        let torque = pull(i, l, h, .zero, .zero)
        twist(l.first, -torque)
        twist(l.second, l.way * torque)
      }
      for p in parts { p.solver.advance(h, part: part) }
      return
    }
    // How the housing leans in the chassis, and how fast, by its own axes; and what a shaft between the two gives each.
    var lean = V3.zero, leaning = V3.zero, onHousing = V3.zero, onFrame = V3.zero
    if load != nil {
      let s = parts[owner].solver, g = footing(), q = turned(s), r = g.turn.inverse * q, u = s.state + s.oU + s.n + 3
      s.footing = g
      lean = r.imag * (r.real < 0 ? -2 : 2)
      leaning = V3(u[0], u[1], u[2]) - q.inverse.act(g.spin)
    }
    for (i, l) in links.enumerated() {
      let torque = pull(i, l, h, lean, leaning)
      twist(l.first, -torque)
      twist(l.second, l.way * torque)
      guard let axes = l.axes else { continue }
      if l.firstInFrame {
        onFrame -= axes.0 * torque
        onHousing += axes.1 * (l.way * torque)
      } else {
        onHousing -= axes.0 * torque
        onFrame += axes.1 * (l.way * torque)
      }
    }
    let span = h * part
    var pushed = V3.zero
    if owner >= 0 {
      let s = parts[owner].solver
      carry(false, s.state + s.oU + s.n, s.state + s.oBase + 3, h, part) { push, moment, spin in
        (s.outsideForce, s.outsideMoment, s.outsideSpin) = (push / span, moment / span + onHousing, spin)
        s.advance(h, part: part)
      }
      if load != nil, let c = chassis, let g = s.footing {
        // From the housing's place at rest to the chassis's own, in its axes.
        let back = c.facing.inverse
        pushed = back.act(g.pushed)
        onFrame += (back.act(g.twisted) + simd_cross(model.base!.place, pushed)) / span
      }
    }
    if let c = chassis {
      carry(true, c.speeds, c.state + ChassisSolver.turn, h, part) { push, moment, spin in
        (c.outsideForce, c.outsideMoment, c.outsideSpin) = ((push + pushed) / span, moment / span + onFrame, spin)
        c.advance(span)
      }
    }
  }
  /// What a cut shaft carries, by the twist it has half way.
  @inline(__always) private func pull(_ i: Int, _ l: Link, _ h: Double, _ lean: V3, _ leaning: V3) -> Double {
    var a = end(l.first), b = end(l.second)
    if let axes = l.axes {
      if l.firstInFrame {
        b.angle += simd_dot(axes.1, lean)
        b.speed += simd_dot(axes.1, leaning)
      } else {
        a.angle += simd_dot(axes.0, lean)
        a.speed += simd_dot(axes.0, leaning)
      }
    }
    let rate = a.speed - l.way * b.speed
    let torque = l.stiffness * (a.angle - l.way * b.angle + rate * h / 2) + l.damping * rate
    own[i] = -torque
    return torque
  }

  /// All that hangs in the housing or in the chassis, and then that itself: `v` is how it moves and turns, `place` which way it faces.
  @inline(__always) private func carry(
    _ inFrame: Bool, _ v: UnsafeMutablePointer<Double>, _ place: UnsafeMutablePointer<Double>, _ h: Double, _ part: Double, _ advance: (V3, V3, V3) -> Void
  ) {
    let w = v + 3
    let before = V3(w[0], w[1], w[2]), flow = V3(v[0], v[1], v[2]), shake = shake(inFrame), held = shake + 6
    let twisted = V3(shake[3], shake[4], shake[5])
    let down = simd_quatd(ix: place[0], iy: place[1], iz: place[2], r: place[3]).inverse.act(model.gravity) - V3(shake[0], shake[1], shake[2])
    // What turns in the housing goes first, as if that stood still. What its spin changes by, the housing gets.
    let heldFlow = V3(held[0], held[1], held[2]), heldSpin = V3(held[3], held[4], held[5])
    var moment = heldSpin, spin = heldSpin / 2, push = heldFlow, newFlow = V3.zero, newSpin = V3.zero
    for (i, p) in parts.enumerated() where i != owner && p.inFrame == inFrame {
      let u = p.solver.state + p.solver.oU
      for t in p.turning {
        let l = t.axis * (t.inertia * u[t.freedom])
        moment += l
        spin += l / 2
      }
      p.solver.fromGround = .zero
      p.solver.pulled = down
      p.solver.twisted = twisted
      p.solver.advance(h, part: part)
      for t in p.turning {
        let l = t.axis * (t.inertia * u[t.freedom])
        // What they lag behind the housing by is nothing it has given them.
        moment -= l + t.axis * (t.inertia * simd_dot(t.axis, twisted) * h * part)
        spin += l / 2
      }
      moment += p.solver.fromGround
      let m = p.solver.momentum()
      newFlow += m.flow
      newSpin += m.spin
    }
    for k in 0..<3 { (held[k], held[3 + k]) = (newFlow[k], newSpin[k]) }
    push -= newFlow
    moment -= newSpin
    spin += newSpin / 2
    advance(push, moment, spin)
    let gained = V3(w[0], w[1], w[2]) - before, faster = V3(v[0], v[1], v[2]) - flow
    let moved = faster / (h * part) + simd_cross(before + gained / 2, flow + faster / 2)
    for k in 0..<3 {
      shake[k] = moved[k]
      shake[3 + k] = gained[k] / (h * part)
    }
  }

  private func ride(_ r: MachineRider, _ h: Double) {
    func speed(_ i: Int) -> Double { let (p, k) = bodies[i], s = parts[p].solver; return s.state[s.oU + s.bodies[k].freedom] }
    func place(_ i: Int) -> Double { let (p, k) = bodies[i], s = parts[p].solver; return s.state[s.bodies[k].freedom] }
    let box = parts[bodies[r.drum].part].solver
    Ride.go(
      r, .init(engine: abs(speed(r.engine)), output: speed(r.output), drum: place(r.drum), lever: place(r.lever), gear: box.gearIn()),
      mind: own + links.count, controls: box.controls, acting: box.acting, h)
    for c in [r.clutch, r.up, r.down] { for p in parts { p.solver.acting[c] = box.acting[c] } }
    if let c = r.throttle { for p in parts { p.solver.acting[c] = box.acting[c] } }
  }

  private var driving: UnsafeMutablePointer<Double> { own + links.count + (rider == nil ? 0 : Ride.size) }
  private func drive(_ d: MachineDriver, _ h: Double) {
    guard let c = chassis else { return }
    let mind = driving, given = c.controls, on = given[d.on] > 0.5
    if on, let a = c.axles, let seen = c.seenByDriver() {
      let grip = c.grip, (p, k) = bodies[d.engine], s = parts[p].solver, box = parts.first { $0.solver.dogCount > 0 }?.solver
      Drive.go(
        d, .init(engine: abs(s.state[s.oU + s.bodies[k].freedom]), gear: box?.gearIn() ?? 0, speed: seen.speed, place: seen.place, way: seen.way, turning: seen.turning),
        .init(base: a.base, steers: c.handling.steers, stops: c.stops(by: d.brake), side: d.bends * grip * 9.81, grip: grip, holds: grip / c.handling.grip, wet: c.wet), course, up: c.ground.up, waiting: settling, mind: mind, given: given, h)
    } else { mind[Drive.phase] = Drive.off }
    for (i, v) in Self.worked(d, mind) {
      let value = on ? v : given[i]
      c.acting[i] = value
      for p in parts { p.solver.acting[i] = value }
    }
  }
  /// The controls that a driver works, as they have them.
  private static func worked(_ d: MachineDriver, _ mind: UnsafePointer<Double>) -> [(Int, Double)] {
    var out = [(d.throttle, mind[Drive.throttle]), (d.clutch, mind[Drive.clutch]), (d.gear, mind[Drive.gear])]
    if let b = d.brake { out.append((b, mind[Drive.brake])) }
    if let s = d.steering { out.append((s, mind[Drive.steering])) }
    if let s = d.starter { out.append((s, mind[Drive.starter])) }
    return out
  }

  // MARK: Readings

  /// How far the housing is from its place at rest in the chassis, by its own axes.
  private func leaned(_ now: MachinePlacement) -> MachinePlacement {
    let g = footing(), back = g.turn.inverse
    return MachinePlacement(position: back.act(now.position - g.place), turn: simd_normalize(back * now.turn))
  }
  /// Heat released, heat lost to the walls, work on the piston, heat out through the valves less what came
  /// in, in joules since the last call, and the highest pressure. Then it starts from nothing again.
  public func takeEnergy(_ cylinder: Int) -> (heat: Double, wall: Double, work: Double, exhaust: Double, peak: Double) {
    if let lone { return lone.takeEnergy(cylinder) }
    return parts[cylinders[cylinder].part].solver.takeEnergy(cylinders[cylinder].index)
  }

  /// What a machine is doing, as one state has it.
  public func read() -> MachineReading {
    if let lone { return lone.read() }
    let all = parts.map { $0.solver.read() }
    var hands = rider.map { Ride.worked($0, own + links.count) } ?? [:], getsOn: MachineDrive?
    if let d = driver, driving[Drive.phase] != Drive.off {
      for (i, v) in Self.worked(d, driving) { hands[i] = v }
      getsOn = MachineDrive(along: course.map { _ in driving[Drive.along] }, aside: course.map { _ in driving[Drive.aside] }, wanted: driving[Drive.wanted])
    }
    let vehicle = chassis?.read()
    let moves = bodies.enumerated().map { i, b in b.part >= 0 ? (all[b.part].positions[b.index], all[b.part].speeds[b.index]) : chassis!.read(hung[i]!) }
    return MachineReading(
      time: time, positions: moves.map(\.0), speeds: moves.map(\.1),
      forces: couplings.map { $0.part >= 0 ? all[$0.part].forces[$0.index] : $0.index >= 0 ? own[$0.index] : 0 },
      gear: all.lazy.compactMap(\.gear).first, road: all.lazy.compactMap(\.road).first, ridden: hands,
      base: vehicle?.frame ?? (owner >= 0 ? all[owner].base : nil), vehicle: vehicle?.vehicle, housing: load.flatMap { _ in leaned(all[owner].base!) }, loose: chassis?.loose.read() ?? [], drive: getsOn,
      cylinders: cylinders.map { all[$0.part].cylinders[$0.index] })
  }
}

extension MachineCoupling {
  /// The bodies it acts on.
  var bodies: [Int] {
    switch self {
    case .rod(let r, let c, let p, _): [r, c, p]
    case .gears(let g): [g.first, g.second]
    case .cam(let a, let b, _, _, _), .push(let a, let b, _, _, _, _, _), .shaft(let a, let b, _, _), .belt(let a, let b, _, _, _), .clutch(let a, let b, _, _),
      .pulledClutch(let a, let b, _, _, _),
      .freewheel(let a, let b), .groove(let a, let b, _, _, _, _), .ratchet(let a, let b, _, _, _, _): [a, b]
    case .spring(let a, _, _, _), .stop(let a, _, _, _, _), .friction(let a, _, _), .motor(let a, _, _, _), .governor(let a, _, _, _), .brake(let a, _, _, _),
      .notches(let a, _, _): [a]
    case .differential(let a, let b, let c, _, _, _): [a, b, c]
    case .cylinder(let c): [c.crank, c.piston] + [c.intake, c.exhaust].compactMap { $0 }
    case .dogs(let d): [d.gear, d.shaft, d.slide]
    case .synchro(let s): [s.gear, s.shaft, s.slide]
    case .gate(let g): [g.stick, g.across] + g.rails
    case .road(let r): [r.joint]
    case .rider(let r): [r.drum, r.lever, r.engine, r.output]
    }
  }
  /// The same with its bodies numbered anew.
  func moved(_ to: (Int) -> Int) -> MachineCoupling {
    switch self {
    case .rod(let r, let c, let p, let l): return .rod(to(r), crank: to(c), piston: to(p), length: l)
    case .gears(var g):
      (g.first, g.second) = (to(g.first), to(g.second))
      return .gears(g)
    case .cam(let a, let b, let lift, let k, let c): return .cam(to(a), follower: to(b), lift: lift, stiffness: k, damping: c)
    case .push(let a, let b, let arm, let angle, let lash, let k, let c): return .push(to(a), slide: to(b), arm: arm, angle: angle, lash: lash, stiffness: k, damping: c)
    case .shaft(let a, let b, let k, let c): return .shaft(to(a), to(b), stiffness: k, damping: c)
    case .belt(let a, let b, let radii, let k, let c): return .belt(to(a), to(b), radii: radii, stiffness: k, damping: c)
    case .spring(let a, let rate, let preload, let c): return .spring(to(a), rate: rate, preload: preload, damping: c)
    case .stop(let a, let limit, let above, let k, let c): return .stop(to(a), limit: limit, above: above, stiffness: k, damping: c)
    case .friction(let a, let dry, let drag): return .friction(to(a), dry: dry, drag: drag)
    case .motor(let a, let torque, let speed, let c): return .motor(to(a), torque: torque, speed: speed, control: c)
    case .governor(let a, let torque, let gain, let c): return .governor(to(a), torque: torque, gain: gain, control: c)
    case .brake(let a, let torque, let c, let grounded): return .brake(to(a), torque: torque, control: c, grounded: grounded)
    case .clutch(let a, let b, let torque, let c): return .clutch(to(a), to(b), torque: torque, control: c)
    case .pulledClutch(let a, let b, let torque, let drag, let c): return .pulledClutch(to(a), to(b), torque: torque, drag: drag, control: c)
    case .freewheel(let a, let b): return .freewheel(to(a), drives: to(b))
    case .differential(let a, let b, let c, let k, let holds, let hand): return .differential(to(a), to(b), to(c), stiffness: k, holds: holds, control: hand)
    case .cylinder(var c):
      (c.crank, c.piston) = (to(c.crank), to(c.piston))
      (c.intake, c.exhaust) = (c.intake.map(to), c.exhaust.map(to))
      return .cylinder(c)
    case .dogs(var d):
      (d.gear, d.shaft, d.slide) = (to(d.gear), to(d.shaft), to(d.slide))
      return .dogs(d)
    case .synchro(var s):
      (s.gear, s.shaft, s.slide) = (to(s.gear), to(s.shaft), to(s.slide))
      return .synchro(s)
    case .gate(var g):
      (g.stick, g.across, g.rails) = (to(g.stick), to(g.across), g.rails.map(to))
      return .gate(g)
    case .groove(let a, let b, let path, let play, let k, let c): return .groove(to(a), slide: to(b), path: path, play: play, stiffness: k, damping: c)
    case .notches(let a, let at, let torque): return .notches(to(a), at: at, torque: torque)
    case .ratchet(let a, let b, let step, let ratio, let lead, let start): return .ratchet(to(a), drum: to(b), step: step, ratio: ratio, lead: lead, start: start)
    case .road(var r):
      r.joint = to(r.joint)
      return .road(r)
    case .rider: return self
    }
  }
}
