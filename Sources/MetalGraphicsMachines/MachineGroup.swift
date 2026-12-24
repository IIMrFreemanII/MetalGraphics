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
/// Without cuts it is the one `MachineSolver`, bit for bit.
public final class MachineGroup {
  /// The longest time between two meetings.
  public static let interval = 2.5e-4

  public let model: MachineModel
  /// How many numbers a state has.
  public let stateSize: Int
  let parts: [Part]
  /// Where the part with the housing is in `parts`, or -1 without one.
  let owner: Int
  private let links: [Link]
  private let rider: MachineRider?
  /// By body, by coupling and by cylinder of the whole: its part and its number there.
  private let bodies, couplings, cylinders: [(part: Int, index: Int)]
  /// What the cut shafts carry, what the rider has in mind, how the housing accelerated last, and the momentum of what is
  /// carried in it. They are the end of a state.
  private let own: UnsafeMutablePointer<Double>
  private let ownSize: Int
  /// The time between two meetings that the lightest end of a cut shaft can bear.
  let meeting: Double

  struct Part {
    let solver: MachineSolver
    /// Where its state begins.
    let from: Int
    /// What turns in the housing without moving it: each freedom with its axis there and what it weighs against turning.
    let turning: [(freedom: Int, axis: V3, inertia: Double)]
  }
  private struct Link {
    let coupling: Int
    let first, second: (part: Int, freedom: Int)
    /// -1 where the two count their angles against each other.
    let way, stiffness, damping: Double
  }

  public init(_ model: MachineModel) throws {
    self.model = model
    guard !model.cuts.isEmpty else {
      let one = try MachineSolver(model)
      parts = [Part(solver: one, from: 0, turning: [])]
      stateSize = one.stateSize
      (links, rider, owner, meeting, ownSize) = ([], nil, -1, .infinity, 0)
      (bodies, couplings, cylinders) = ([], [], [])
      own = .allocate(capacity: 1)
      own.initialize(to: 0)
      return
    }
    let count = model.bodies.count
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
    let roots = (0..<count).filter { find($0) == $0 }
    for i in model.cuts {
      guard model.couplings.indices.contains(i), case .shaft(let a, let b, _, _) = model.couplings[i] else { throw MachineError("A cut names a shaft that does not exist.") }
      guard find(a) != find(b) else {
        throw MachineError("The \(model.couplings[i].name(model.bodies)) cannot be apart: its two ends are joined another way as well.")
      }
    }
    // The bodies and couplings of each, in their own order.
    var bodyAt = [(part: Int, index: Int)](), lists = [[Int]](repeating: [], count: roots.count)
    for i in 0..<count {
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
        }, couplings: acting[p], controls: model.controls, gravity: model.gravity, longestStep: model.longestStep, largestTurn: model.largestTurn)
    }
    var owner = -1
    if model.base != nil {
      let shaking = try plans.map { m in try MachinePlan(m).bodies.reduce(0.0) { $1.constant ? $0 : $0 + $1.mass } }
      owner = shaking.indices.max { shaking[$0] < shaking[$1] }!
    }
    var made = [Part](), from = 0
    var whole = model.base
    for p in plans.indices where p != owner {
      let s = try MachineSolver(plans[p])
      if whole != nil { whole = s.weighing(on: whole!) }
      made.append(Part(solver: s, from: 0, turning: whole == nil ? [] : s.turnInHousing()))
    }
    if owner >= 0 {
      var m = plans[owner]
      m.base = whole
      made.insert(Part(solver: try MachineSolver(m), from: 0, turning: []), at: owner)
    }
    made = made.map { p in
      defer { from += p.solver.stateSize }
      return Part(solver: p.solver, from: from, turning: p.turning)
    }
    parts = made
    self.owner = owner
    rider = riding
    var most = Self.interval
    links = model.cuts.map { i in
      guard case .shaft(let a, let b, let k, let c) = model.couplings[i] else { fatalError() }
      let one = model.bodies[a], two = model.bodies[b]
      let way: Double = simd_dot(one.turn.act(one.axis), two.turn.act(two.axis)) < 0 ? -1 : 1
      for end in [a, b] {
        let at = bodyAt[end], inertia = made[at.part].solver.turning(at.index)
        most = min(most, 0.6 * (inertia / k).squareRoot(), c > 0 ? 0.6 * inertia / c : .infinity)
      }
      func at(_ i: Int) -> (part: Int, freedom: Int) { (bodyAt[i].part, made[bodyAt[i].part].solver.bodies[bodyAt[i].index].freedom) }
      return Link(coupling: i, first: at(a), second: at(b), way: way, stiffness: k, damping: c)
    }
    meeting = most
    (bodies, couplings, cylinders) = (bodyAt, couplingAt, cylinderAt)
    ownSize = links.count + (riding == nil ? 0 : Ride.size) + 12
    stateSize = from + ownSize
    own = .allocate(capacity: ownSize)
    own.initialize(repeating: 0, count: ownSize)
  }
  deinit { own.deallocate() }

  // MARK: State

  public func reset(running: Bool = false) {
    for p in parts { p.solver.reset(running: running) }
    for i in 0..<ownSize { own[i] = 0 }
    remember()
  }
  /// Takes what is carried in the housing as it moves now, so that this does not push it.
  private func remember() {
    guard owner >= 0 else { return }
    let held = own + ownSize - 6
    var flow = V3.zero, spin = V3.zero
    for (i, p) in parts.enumerated() where i != owner {
      let m = p.solver.momentum(now: true)
      flow += m.flow
      spin += m.spin
    }
    for k in 0..<3 { (held[k], held[3 + k]) = (flow[k], spin[k]) }
  }
  public func save(into p: UnsafeMutablePointer<Double>) {
    for part in parts { part.solver.save(into: p + part.from) }
    (p + stateSize - ownSize).update(from: own, count: ownSize)
  }
  public func load(from p: UnsafePointer<Double>) {
    for part in parts { part.solver.load(from: p + part.from) }
    own.update(from: p + stateSize - ownSize, count: ownSize)
  }
  public var snapshot: [Double] {
    get { [Double](unsafeUninitializedCapacity: stateSize) { buffer, count in
      save(into: buffer.baseAddress!)
      count = stateSize
    } }
    set { newValue.withUnsafeBufferPointer { load(from: $0.baseAddress!) } }
  }
  public func setControl(_ i: Int, _ value: Double) { for p in parts { p.solver.setControl(i, value) } }
  /// Changes a body's speed, as a knock does.
  public func setSpeed(_ body: Int, _ value: Double) {
    guard links.count > 0 else { return parts[0].solver.setSpeed(body, value) }
    parts[bodies[body].part].solver.setSpeed(bodies[body].index, value)
    remember()
  }
  /// Seconds of the machine's own time.
  public var time: Double { parts[0].solver.time }
  /// Steps taken in all parts since it was made, and how many of them had contacts that did not settle.
  public var steps: Int { parts.reduce(0) { $0 + $1.solver.steps } }
  public var unsettled: Int { parts.reduce(0) { $0 + $1.solver.unsettled } }

  // MARK: Steps

  /// Runs for a time. A `part` of 0.4 does the first 40% of the same steps, and the last of them in part.
  public func advance(_ seconds: Double, part: Double = 1) {
    guard links.count > 0 else { return parts[0].solver.advance(seconds, part: part) }
    guard seconds > 0, part > 0 else { return }
    let count = max(1, Int((seconds / meeting - 1e-9).rounded(.up)))
    let h = seconds / Double(count), whole = part >= 1 ? Double(count) : part * Double(count)
    for _ in 0..<Int(whole) { meet(h, 1) }
    let rest = whole - whole.rounded(.down)
    if rest > 1e-9 { meet(h, rest) }
  }
  func advance(settling seconds: Double) {
    guard links.count > 0 else { return parts[0].solver.advance(settling: seconds) }
    let ticks = Int((seconds * MachineRun.rate).rounded(.up))
    for tick in 0..<ticks {
      advance(1 / MachineRun.rate)
      if tick < ticks / 3 {
        for p in parts { p.solver.keepUp() }
        remember()
      }
    }
  }

  /// One meeting, and the time until the next, or a `part` of it.
  private func meet(_ h: Double, _ part: Double) {
    if let r = rider { ride(r, h * part) }
    for p in parts { for f in 0..<p.solver.n { p.solver.outside[f] = 0 } }
    for (i, l) in links.enumerated() {
      let a = parts[l.first.part].solver, b = parts[l.second.part].solver
      let twist = a.state[l.first.freedom] - l.way * b.state[l.second.freedom]
      let rate = a.state[a.oU + l.first.freedom] - l.way * b.state[b.oU + l.second.freedom]
      // By the twist it has half way.
      let torque = l.stiffness * (twist + rate * h / 2) + l.damping * rate
      own[i] = -torque
      a.outside[l.first.freedom] -= torque
      b.outside[l.second.freedom] += l.way * torque
    }
    guard owner >= 0 else {
      for p in parts { p.solver.advance(h, part: part) }
      return
    }
    let base = parts[owner].solver, v = base.state + base.oU + base.n, w = v + 3, place = base.state + base.oBase + 3
    let before = V3(w[0], w[1], w[2]), flow = V3(v[0], v[1], v[2]), shake = own + ownSize - 12, held = shake + 6
    let twisted = V3(shake[3], shake[4], shake[5])
    let down = simd_quatd(ix: place[0], iy: place[1], iz: place[2], r: place[3]).inverse.act(model.gravity) - V3(shake[0], shake[1], shake[2])
    // What turns in the housing goes first, as if that stood still. What its spin changes by, the housing gets.
    let heldFlow = V3(held[0], held[1], held[2]), heldSpin = V3(held[3], held[4], held[5])
    var moment = heldSpin, spin = heldSpin / 2, push = heldFlow, newFlow = V3.zero, newSpin = V3.zero
    for (i, p) in parts.enumerated() where i != owner {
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
    base.outsideForce = push / (h * part)
    base.outsideMoment = moment / (h * part)
    base.outsideSpin = spin
    base.advance(h, part: part)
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

  // MARK: Readings

  /// Heat released, heat lost to the walls, work on the piston, heat out through the valves less what came
  /// in, in joules since the last call, and the highest pressure. Then it starts from nothing again.
  public func takeEnergy(_ cylinder: Int) -> (heat: Double, wall: Double, work: Double, exhaust: Double, peak: Double) {
    guard links.count > 0 else { return parts[0].solver.takeEnergy(cylinder) }
    return parts[cylinders[cylinder].part].solver.takeEnergy(cylinders[cylinder].index)
  }

  /// What a machine is doing, as one state has it.
  public func read() -> MachineReading {
    guard links.count > 0 else { return parts[0].solver.read() }
    let all = parts.map { $0.solver.read() }
    let mind = own + links.count
    return MachineReading(
      time: all[0].time, positions: bodies.map { all[$0.part].positions[$0.index] }, speeds: bodies.map { all[$0.part].speeds[$0.index] },
      forces: couplings.map { $0.part >= 0 ? all[$0.part].forces[$0.index] : $0.index >= 0 ? own[$0.index] : 0 },
      gear: all.lazy.compactMap(\.gear).first, road: all.lazy.compactMap(\.road).first, ridden: rider.map { Ride.worked($0, mind) } ?? [:],
      base: owner >= 0 ? all[owner].base : nil, cylinders: cylinders.map { all[$0.part].cylinders[$0.index] })
  }
}

extension MachineCoupling {
  /// The bodies it acts on.
  var bodies: [Int] {
    switch self {
    case .rod(let r, let c, let p, _): [r, c, p]
    case .gears(let g): [g.first, g.second]
    case .cam(let a, let b, _, _, _), .push(let a, let b, _, _, _, _, _), .shaft(let a, let b, _, _), .clutch(let a, let b, _, _), .pulledClutch(let a, let b, _, _, _),
      .freewheel(let a, let b), .groove(let a, let b, _, _, _, _), .ratchet(let a, let b, _, _, _, _): [a, b]
    case .spring(let a, _, _, _), .stop(let a, _, _, _, _), .friction(let a, _, _), .motor(let a, _, _, _), .governor(let a, _, _, _), .brake(let a, _, _, _),
      .notches(let a, _, _): [a]
    case .cylinder(let c): [c.crank, c.piston] + [c.intake, c.exhaust].compactMap { $0 }
    case .dogs(let d): [d.gear, d.shaft, d.slide]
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
    case .spring(let a, let rate, let preload, let c): return .spring(to(a), rate: rate, preload: preload, damping: c)
    case .stop(let a, let limit, let above, let k, let c): return .stop(to(a), limit: limit, above: above, stiffness: k, damping: c)
    case .friction(let a, let dry, let drag): return .friction(to(a), dry: dry, drag: drag)
    case .motor(let a, let torque, let speed, let c): return .motor(to(a), torque: torque, speed: speed, control: c)
    case .governor(let a, let torque, let gain, let c): return .governor(to(a), torque: torque, gain: gain, control: c)
    case .brake(let a, let torque, let c, let grounded): return .brake(to(a), torque: torque, control: c, grounded: grounded)
    case .clutch(let a, let b, let torque, let c): return .clutch(to(a), to(b), torque: torque, control: c)
    case .pulledClutch(let a, let b, let torque, let drag, let c): return .pulledClutch(to(a), to(b), torque: torque, drag: drag, control: c)
    case .freewheel(let a, let b): return .freewheel(to(a), drives: to(b))
    case .cylinder(var c):
      (c.crank, c.piston) = (to(c.crank), to(c.piston))
      (c.intake, c.exhaust) = (c.intake.map(to), c.exhaust.map(to))
      return .cylinder(c)
    case .dogs(var d):
      (d.gear, d.shaft, d.slide) = (to(d.gear), to(d.shaft), to(d.slide))
      return .dogs(d)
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
