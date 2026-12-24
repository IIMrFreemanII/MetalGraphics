import Foundation
import simd

/// Moves a machine forward in time. Joint angles are the unknowns, in double precision; stiff contacts are
/// solved implicitly, all together, once for each step. The same state and controls always give the same
/// next state, bit for bit. It allocates nothing after `init`. docs/Machines.md.
public final class MachineSolver {
  public let model: MachineModel
  let plan: MachinePlan
  /// Freedoms on joints, and all of them with the six of a base on mounts.
  let n, m, nb, nr: Int
  let moving: Bool
  /// How many numbers a state has.
  public let stateSize: Int
  // Places in the state.
  let oU, oA, oF, oS, oBase, oGas, oShared, oHook, oRing, oRide, oTime: Int
  let state: UnsafeMutablePointer<Double>
  let bodies: UnsafeMutablePointer<BodyPlan>
  let rows: UnsafeMutablePointer<RowPlan>
  let rods: UnsafeMutablePointer<RodPlan>
  let gases: UnsafeMutablePointer<CylinderPlan>
  let follows, columnParent, columnFreedom, envelope: UnsafeMutablePointer<Int>
  let touches, touchFrom: UnsafeMutablePointer<Int>
  let shares, shareFrom: UnsafeMutablePointer<Int32>
  // What each step works out: joints, bodies, masses, rows.
  // `controls` are as they were given, `acting` as the rider has them.
  let controls, acting, position, ratio, curve: UnsafeMutablePointer<Double>
  let frames: UnsafeMutablePointer<M3>
  let origins, spin, flow, turnRate, pull, columnSpin, columnFlow: UnsafeMutablePointer<V3>
  let fixedMass, mass, lower, load, half, fixed, y, gather, factor: UnsafeMutablePointer<Double>
  let jacobian, gap, room, soft, given, push, speedOf, aim: UnsafeMutablePointer<Double>
  /// Each row's part of `y` on the base, and the rows that `gather` has in this step.
  let baseWay: UnsafeMutablePointer<SIMD8<Double>>
  let gathered: UnsafeMutablePointer<Bool>
  let known: UnsafeMutablePointer<Int>
  private var knownCount = 0
  /// What all pushes together do, in the terms of `y`.
  let spread: UnsafeMutablePointer<Double>
  private var baseSpread = SIMD8<Double>.zero
  let active: UnsafeMutablePointer<Int>
  let fixedStep, right, pending, energies: UnsafeMutablePointer<Double>
  let meshes: UnsafeMutablePointer<(radius: Double, pitch: Double, friction: Double)>
  /// For each mesh the stiffness, then the arm of the friction on the first gear, then on the second.
  let meshTables: UnsafeMutablePointer<Double>
  let cams: UnsafeMutablePointer<CamLift>
  let dogs: UnsafeMutablePointer<DogPlan>
  let dogCount: Int
  /// Where the dogs are in this step.
  let teeth: UnsafeMutablePointer<DogPlace>
  let grips: UnsafeMutablePointer<Int>
  let rings: UnsafeMutablePointer<RingPlan>
  let ringCount: Int
  let levers: UnsafeMutablePointer<(arm: Double, angle: Double, lash: Double)>
  let stride: Int
  /// The base as one body with the rotors on it.
  let baseMass: Double, baseCenter: V3, baseInertia: M3
  let rotors: UnsafeMutablePointer<(freedom: Int, spin: V3)>
  let rotorCount: Int
  let springs: UnsafeMutablePointer<(body: Int, rate: Double, preload: Double, damping: Double)>
  let springCount: Int
  let motors: UnsafeMutablePointer<(body: Int, torque: Double, speed: Double, control: Int)>
  let motorCount: Int
  let mounts: UnsafeMutablePointer<MachineMount>
  let mountCount: Int
  let roads: UnsafeMutablePointer<(road: MachineRoad, freedom: Int, hill: Int)>
  let roadCount: Int
  let notches: UnsafeMutablePointer<NotchPlan>
  let notchCount: Int
  /// What another part of the machine does here, held from one meeting to the next: the torque on each freedom, and the
  /// moment and spin it has on the base. `MachineGroup` sets them.
  let outside: UnsafeMutablePointer<Double>
  var outsideForce = V3.zero, outsideMoment = V3.zero, outsideSpin = V3.zero
  /// What the mounts stand on when that moves: where it is and how it moves, in the world. `MachineGroup` sets it at each meeting, and
  /// takes what the mounts have given it since: how much push, and how much turning about its place.
  struct Footing {
    var place: V3, turn: simd_quatd
    var flow = V3.zero, spin = V3.zero
    var pushed = V3.zero, twisted = V3.zero
  }
  var footing: Footing?
  /// What the ground gave in turn, in N·m·s: counted when `grounds` names the rows it holds, by their axes in the housing.
  var fromGround = V3.zero
  /// For a part in a housing that another part moves: gravity less how that accelerates, and how fast its turning grows, both
  /// as the housing sees them.
  var pulled: V3, twisted = V3.zero
  /// The wheels that feel the housing turn faster under them: the way they turn, by what they weigh against it.
  private var carried = [(freedom: Int, spin: V3)]()
  /// By freedom, what slides, levers and shafts with something on them have of momentum and spin in the housing at a speed of 1.
  private var flowOf = [V3](), spinOf = [V3]()
  /// How long the faces of each dogs swing on each other.
  private var bounce = [Double]()
  private(set) var grounds = [(row: Int, axis: V3)]()
  /// What writes down how it went when it runs alone, and the sizes of the rows' impulses since they were last taken, for that.
  var tap: MachineTap?
  /// What went out through the exhaust valves since somebody asked last.
  private var spent = AfterBurn.Spent.zero
  func takeSpent() -> AfterBurn.Spent {
    defer { spent = .zero }
    return spent
  }
  private var heard: UnsafeMutablePointer<Double>?
  func hear() -> UnsafeMutablePointer<Double> {
    if let heard { return heard }
    let p = UnsafeMutablePointer<Double>.allocate(capacity: max(1, nr))
    p.initialize(repeating: 0, count: max(1, nr))
    heard = p
    return p
  }
  /// The row of the faces of the dogs that a coupling is.
  func faces(_ coupling: Int) -> Int? { (0..<dogCount).first { rows[dogs[$0].flanks].coupling == coupling }.map { dogs[$0].faces } }
  /// Steps taken since `init`, and how many of them had contacts that did not settle.
  public private(set) var steps = 0, unsettled = 0

  public init(_ model: MachineModel) throws {
    self.model = model
    pulled = model.gravity
    let plan = try MachinePlan(model)
    self.plan = plan
    n = plan.freedoms
    moving = model.base != nil
    m = n + (moving ? 6 : 0)
    nb = plan.bodies.count
    nr = plan.rows.count
    stride = (m + 3) / 4 * 4
    oU = n
    oA = n + m
    oF = n + 2 * m
    oS = oF + nr
    oBase = oS + nr
    oGas = oBase + (moving ? 7 : 0)
    oShared = oGas + plan.cylinders.count * CylinderPlan.stateSize
    oHook = oShared + (model.manifold == nil ? 0 : 3)
    oRing = oHook + plan.ratchets.count
    oRide = oRing + 2 * plan.rings.count
    oTime = oRide + (plan.rider == nil ? 0 : Ride.size)
    stateSize = oTime + 1
    func doubles(_ count: Int) -> UnsafeMutablePointer<Double> {
      let p = UnsafeMutablePointer<Double>.allocate(capacity: max(1, count))
      p.initialize(repeating: 0, count: max(1, count))
      return p
    }
    func vectors(_ count: Int) -> UnsafeMutablePointer<V3> {
      let p = UnsafeMutablePointer<V3>.allocate(capacity: max(1, count))
      p.initialize(repeating: .zero, count: max(1, count))
      return p
    }
    func copy<T>(_ values: [T]) -> UnsafeMutablePointer<T> {
      let p = UnsafeMutablePointer<T>.allocate(capacity: max(1, values.count))
      p.initialize(from: values, count: values.count)
      return p
    }
    state = doubles(stateSize)
    bodies = copy(plan.bodies)
    rows = copy(plan.rows)
    rods = copy(plan.rods)
    gases = copy(plan.cylinders)
    follows = copy(plan.follows)
    columnParent = copy(plan.columnParent)
    columnFreedom = copy(plan.columnFreedom)
    touches = copy(plan.touches)
    touchFrom = copy(plan.touchFrom)
    shares = copy(plan.shares)
    shareFrom = copy(plan.shareFrom)
    controls = doubles(model.controls.count)
    acting = doubles(model.controls.count)
    position = doubles(nb)
    ratio = doubles(nb)
    curve = doubles(nb)
    frames = .allocate(capacity: nb)
    frames.initialize(repeating: matrix_identity_double3x3, count: nb)
    origins = vectors(nb)
    spin = vectors(nb)
    flow = vectors(nb)
    turnRate = vectors(nb)
    pull = vectors(nb)
    columnSpin = vectors(plan.columnFreedom.count)
    columnFlow = vectors(plan.columnFreedom.count)
    fixedMass = doubles(m * stride)
    mass = doubles(m * stride)
    lower = doubles(m * stride)
    load = doubles(stride)
    half = doubles(stride)
    fixed = doubles(stride)
    y = doubles(nr * stride)
    gather = doubles(nr * nr)
    let wide = (nr + 3) / 4 * 4
    factor = doubles(nr * wide)
    jacobian = doubles(nr * 2)
    gap = doubles(nr)
    room = doubles(nr)
    soft = doubles(nr)
    given = doubles(nr)
    push = doubles(nr)
    speedOf = doubles(nr)
    aim = doubles(nr)
    active = .allocate(capacity: max(1, nr))
    active.initialize(repeating: 0, count: max(1, nr))
    baseWay = .allocate(capacity: max(1, nr))
    baseWay.initialize(repeating: .zero, count: max(1, nr))
    gathered = .allocate(capacity: max(1, nr))
    gathered.initialize(repeating: false, count: max(1, nr))
    known = .allocate(capacity: max(1, nr))
    known.initialize(repeating: 0, count: max(1, nr))
    spread = doubles(stride)
    outside = doubles(n)

    fixedStep = doubles(stride)
    right = doubles(nr)
    pending = doubles(nr)
    for i in 0..<nr { pending[i] = .infinity }
    energies = doubles(plan.cylinders.count * 5)
    meshes = copy(plan.meshes.map { ($0.radius, $0.pitch, $0.friction) })
    meshTables = copy(plan.meshes.flatMap { $0.stiffness + $0.first + $0.second })
    cams = copy(plan.cams)
    levers = copy(plan.levers)

    dogs = copy(plan.dogs)
    dogCount = plan.dogs.count
    rings = copy(plan.rings)
    ringCount = plan.rings.count
    teeth = copy(plan.dogs.map { _ in DogPlace() })
    bounce = plan.dogs.map { _ in .infinity }
    grips = copy(plan.grips)
    notches = copy(plan.notches)
    notchCount = plan.notches.count
    // Rows of the mass matrix start where their first shared freedom is.
    envelope = copy(plan.envelope + [Int](repeating: 0, count: m - n))

    var springs = [(body: Int, rate: Double, preload: Double, damping: Double)]()
    var motors = [(body: Int, torque: Double, speed: Double, control: Int)]()
    for c in model.couplings {
      switch c {
      case .spring(let a, let rate, let preload, let damping): springs.append((a, rate, preload, damping))
      case .friction(let a, _, let drag) where drag > 0: springs.append((a, 0, 0, drag))
      case .motor(let a, let torque, let speed, let control): motors.append((a, torque, speed, control ?? -1))
      default: break
      }
    }
    self.springs = copy(springs)
    springCount = springs.count
    self.motors = copy(motors)
    motorCount = motors.count
    mounts = copy(model.base?.mounts ?? [])
    mountCount = model.base?.mounts.count ?? 0

    // Rotors in balance ride on the base as if they were part of it.
    var weight = model.base?.mass ?? 0, moment = (model.base?.center ?? .zero) * weight
    var parts = [(mass: Double, center: V3, inertia: M3)]()
    if let base = model.base { parts.append((base.mass, base.center, base.inertia)) }
    var rotors = [(freedom: Int, spin: V3)]()
    for b in plan.bodies where b.constant {
      let r = b.rest, c = b.place + r * b.center, inertia = r * b.inertia * r.transpose, a = r * b.axis
      parts.append((b.mass, c, inertia))
      weight += b.mass
      moment += c * b.mass
      let along = simd_dot(a, inertia * a)
      rotors.append((b.freedom, a * along))
      fixedMass[b.freedom * stride + b.freedom] += along
      if moving { for k in 0..<3 { fixedMass[(n + 3 + k) * stride + b.freedom] += a[k] * along } }
    }
    let middle = weight > 0 ? moment / weight : .zero
    var sum = M3(0)
    for p in parts {
      let d = p.center - middle
      sum += p.inertia + (M3(diagonal: V3(repeating: simd_dot(d, d))) - M3(d * d.x, d * d.y, d * d.z)) * p.mass
    }
    // A road's weight goes with its shaft. It does not turn, so it has no gyroscopic pull.
    for r in plan.roads {
      let b = plan.bodies[r.joint], f = b.freedom, carried = r.mass * r.reach * r.reach
      guard b.parent < 0, plan.follows[r.joint] < 0 else { throw MachineError("\(model.bodies[r.joint].name) must turn in the housing to carry a road.") }
      fixedMass[f * stride + f] += carried
      let a = b.rest * b.axis
      if moving { for k in 0..<3 { fixedMass[(n + 3 + k) * stride + f] += a[k] * carried } }
      sum += M3(a * a.x, a * a.y, a * a.z) * carried
    }
    roads = copy(plan.roads.map { ($0, plan.bodies[$0.joint].freedom, $0.hill ?? -1) })
    roadCount = plan.roads.count
    baseMass = weight
    baseCenter = middle
    baseInertia = sum
    self.rotors = copy(rotors)
    rotorCount = rotors.count
    if moving {
      guard weight > 0, simd_determinant(sum) > 0 else { throw MachineError("The machine's housing needs a mass.") }
      guard mountCount > 0 else { throw MachineError("A housing that moves needs mounts.") }
    }
    reset()
    // Every freedom needs something to accelerate.
    kinematics()
    assemble(0)
    for f in 0..<n where !(mass[f * stride + f] > 1e-12) {
      throw MachineError("\(model.bodies[plan.freedomBody[f]].name) has no mass or inertia.")
    }
    prepareRows()
  }

  deinit {
    heard?.deallocate()
    for p in [
      state, controls, acting, position, ratio, curve, fixedMass, mass, lower, load, half, fixed, y, gather, factor, jacobian, gap, room, soft, given,
      push, speedOf, aim, fixedStep, right, pending, energies, meshTables, outside,
    ] { p.deallocate() }
    for p in [origins, spin, flow, turnRate, pull, columnSpin, columnFlow] { p.deallocate() }
    for p in [follows, columnParent, columnFreedom, envelope, touches, touchFrom, active, grips] { p.deallocate() }
    for p in [shares, shareFrom] { p.deallocate() }
    baseWay.deallocate()
    gathered.deallocate()
    known.deallocate()
    spread.deallocate()
    dogs.deallocate()
    rings.deallocate()
    teeth.deallocate()
    roads.deallocate()
    notches.deinitialize(count: notchCount)
    notches.deallocate()
    bodies.deallocate()
    meshes.deallocate()
    cams.deallocate()
    levers.deallocate()
    rows.deallocate()
    rods.deallocate()
    gases.deallocate()
    frames.deallocate()
    rotors.deallocate()
    springs.deallocate()
    motors.deallocate()
    mounts.deallocate()
  }

  /// Back to the start, with the controls at their own values.
  public func reset(running: Bool = false) {
    for i in 0..<stateSize { state[i] = 0 }
    for (i, c) in model.controls.enumerated() { setControl(i, c.value) }
    for f in 0..<n { state[f] = model.bodies[plan.freedomBody[f]].position }
    if moving {
      let from = footing?.turn ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
      for k in 0..<3 { (state[oBase + k], state[oBase + 3 + k]) = (footing?.place[k] ?? 0, from.imag[k]) }
      state[oBase + 6] = from.real
      sink()
    }
    if running { for f in 0..<n { state[oU + f] = model.bodies[plan.freedomBody[f]].speed } }
    for i in 0..<plan.cylinders.count {
      startGas(i)
      state[oGas + i * CylinderPlan.stateSize + 18] = running ? gases[i].spec.tuning.wall : Self.airTemperature
    }
  }

  /// The time that a machine has already run, tick by tick, so that the step follows the speed. What turns at the start
  /// is kept up to that speed for the first third of it: a load would stop an engine before its first charge has burnt.
  func advance(settling seconds: Double) {
    let ticks = Int((seconds * MachineRun.rate).rounded(.up))
    for tick in 0..<ticks {
      advance(1 / MachineRun.rate)
      if tick < ticks / 3 { keepUp() }
    }
  }
  func keepUp() {
    for f in 0..<n {
      let speed = model.bodies[plan.freedomBody[f]].speed
      if state[oU + f] * speed < speed * speed { state[oU + f] = speed }
    }
  }

  /// What a body weighs against being moved by its joint, with all that goes with it.
  func turning(_ body: Int) -> Double {
    let f = bodies[body].freedom
    return mass[f * stride + f]
  }
  /// For a part that has a housing under it and does not move that: the wheels that turn in balance there, by their freedom,
  /// their axis and what they weigh against turning. It also counts from now on what the ground gives.
  func turnInHousing() -> [(freedom: Int, axis: V3, inertia: Double)] {
    grounds = (0..<nr).filter { rows[$0].grounded }.map { r in
      let b = bodies[rows[r].first]
      return (r, (b.parent < 0 ? b.rest : frames[b.parent] * b.rest) * b.axis * rows[r].ja)
    }
    let wheels = (0..<nb).filter(isWheel)
    carried = wheels.map { (bodies[$0].freedom, bodies[$0].rest * bodies[$0].axis * turning($0)) }
    (flowOf, spinOf) = ([V3](repeating: .zero, count: n), [V3](repeating: .zero, count: n))
    return wheels.map { (bodies[$0].freedom, bodies[$0].rest * bodies[$0].axis, turning($0)) }
  }
  /// What all but the wheels have of momentum and of spin about the housing's origin, as it sees them: as they stood in the
  /// middle of the last step, or `now`.
  func momentum(now: Bool = false) -> (flow: V3, spin: V3) {
    guard !flowOf.isEmpty else { return (.zero, .zero) }
    let u = state + oU
    if now {
      for i in 0..<m { half[i] = u[i] }
      kinematics()
      assemble(0)
    }
    var flow = V3.zero, spin = V3.zero
    for f in 0..<n {
      flow += flowOf[f] * u[f]
      spin += spinOf[f] * u[f]
    }
    return (flow, spin)
  }
  private func isWheel(_ b: Int) -> Bool {
    let p = bodies[b]
    return p.constant && p.parent < 0 && !p.slides && follows[b] < 0 && simd_length(p.center - p.axis * simd_dot(p.center, p.axis)) < 1e-3
  }
  /// The housing with the weight of this part on it. Its wheels do not turn with it.
  func weighing(on base: MachineBase) -> MachineBase {
    var parts = [(mass: base.mass, center: base.center, inertia: base.inertia)]
    for b in 0..<nb {
      let p = bodies[b], frame = p.constant ? p.rest : frames[b], origin = p.constant ? p.place : origins[b]
      var inertia = frame * p.inertia * frame.transpose
      if isWheel(b) {
        let a = p.rest * p.axis
        inertia -= M3(a * a.x, a * a.y, a * a.z) * simd_dot(a, inertia * a)
      }
      parts.append((p.mass, origin + frame * p.center, inertia))
    }
    let weight = parts.reduce(0) { $0 + $1.mass }, middle = parts.reduce(V3.zero) { $0 + $1.center * $1.mass } / weight
    var sum = M3(0)
    for p in parts {
      let d = p.center - middle
      sum += p.inertia + (M3(diagonal: V3(repeating: simd_dot(d, d))) - M3(d * d.x, d * d.y, d * d.z)) * p.mass
    }
    return MachineBase(mass: weight, center: middle, inertia: sum, mounts: base.mounts)
  }
  /// The housing already stands on its mounts as its weight presses them, so that it does not drop at the start.
  private func sink() {
    for i in 0..<m { half[i] = 0 }
    kinematics()
    assemble(0)
    // The mounts' stiffness against a small move and turn, and the weight.
    var k = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
    for i in 0..<mountCount {
      let mount = mounts[i], p = mount.place
      for axis in 0..<3 {
        var way = V3.zero
        way[axis] = 1
        let arm = simd_cross(p, way), row = [way.x, way.y, way.z, arm.x, arm.y, arm.z]
        for a in 0..<6 { for b in 0..<6 { k[a][b] += mount.stiffness[axis] * row[a] * row[b] } }
      }
    }
    for a in 0..<6 { k[a][6] = load[n + a] }
    for a in 0..<6 {
      let best = (a..<6).max { abs(k[$0][a]) < abs(k[$1][a]) }!
      k.swapAt(a, best)
      // Mounts in one line or at one point leave it free to turn: then it starts where it was made.
      guard abs(k[a][a]) > 1e-6 else { return }
      for b in 0..<6 where b != a {
        let f = k[b][a] / k[a][a]
        for c in a..<7 { k[b][c] -= f * k[a][c] }
      }
    }
    let x = (0..<6).map { k[$0][6] / k[$0][$0] }
    let turn = simd_normalize(simd_quatd(ix: x[3] / 2, iy: x[4] / 2, iz: x[5] / 2, r: 1))
    guard x.allSatisfy(\.isFinite) else { return }
    var down = V3(x[0], x[1], x[2]), whole = turn
    if let g = footing { (down, whole) = (g.place + g.turn.act(down), simd_normalize(g.turn * turn)) }
    for i in 0..<3 {
      state[oBase + i] = down[i]
      state[oBase + 3 + i] = whole.imag[i]
    }
    state[oBase + 6] = whole.real
  }

  /// The softness of the rows: how stiff each is against the masses it moves.
  private func prepareRows() {
    placeDogs(0)
    linkRows(0)
    for r in 0..<nr {
      var a = 0.0
      for (body, side) in [(rows[r].first, 0), (rows[r].second, 1)] where body >= 0 {
        let f = bodies[body].freedom, j = jacobian[r * 2 + side]
        a += j * j / mass[f * stride + f]
      }
      if rows[r].third >= 0 {
        let f = bodies[rows[r].third].freedom
        a += rows[r].jc * rows[r].jc / mass[f * stride + f]
      }
      // A cam or lever may stand still where it starts; take its follower alone.
      guard rows[r].k > 0, a > 0 else { continue }
      if rows[r].shape == .faces { bounce[rows[r].source] = 2 * .pi / (rows[r].k * a).squareRoot() }
      switch rows[r].kind {
      case .backlash, .contact: if rows[r].zeta > 0 { rows[r].c = 2 * rows[r].zeta * (rows[r].k / a).squareRoot() }
      case .spring:
        // Slow springs keep their swing; ones much faster than a step come to rest instead.
        let fast = (rows[r].k * a).squareRoot() * model.longestStep
        rows[r].theta = min(1, max(0.5, 0.5 + (fast - 0.3) / 3.4))
      default: break
      }
    }
  }

  // MARK: State

  public func save(into p: UnsafeMutablePointer<Double>) { p.update(from: state, count: stateSize) }
  public func load(from p: UnsafePointer<Double>) { state.update(from: p, count: stateSize) }
  public var snapshot: [Double] {
    get { Array(UnsafeBufferPointer(start: state, count: stateSize)) }
    set { newValue.withUnsafeBufferPointer { load(from: $0.baseAddress!) } }
  }
  public func setControl(_ i: Int, _ value: Double) {
    controls[i] = value
    acting[i] = value
  }
  /// Changes a body's speed, as a knock does.
  public func setSpeed(_ body: Int, _ value: Double) { state[oU + bodies[body].freedom] = value }
  public func setPosition(_ body: Int, _ value: Double) { state[bodies[body].freedom] = value }
  /// Seconds of the machine's own time.
  public var time: Double { state[oTime] }

  // MARK: Steps

  /// The step the machine needs at its speed now.
  public var step: Double {
    var h = model.longestStep
    for f in 0..<n {
      let speed = abs(state[oU + f])
      if speed * h > plan.largest[f] { h = plan.largest[f] / speed }
    }
    // Whether dogs fall in or are thrown back hangs on how their faces bounce: a hundred steps for each swing of that.
    for i in 0..<dogCount {
      let d = dogs[i].spec, depth = state[bodies[d.slide].freedom] * dogs[i].way - abs(d.from)
      if depth > -0.9 * abs(d.from), depth < d.edge { h = min(h, bounce[i] / 100) }
    }
    return h
  }

  /// Runs for a time, in equal steps chosen by the speed at its start. A `part` of 0.4 does the first 40% of
  /// the same steps, and the last of them in part.
  public func advance(_ seconds: Double, part: Double = 1) {
    guard seconds > 0, part > 0 else { return }
    let count = max(1, Int((seconds / step).rounded(.up)))
    let h = seconds / Double(count), whole = part >= 1 ? Double(count) : part * Double(count)
    if let tap {
      // As many rows as a listener needs, not one for every step.
      let rows = max(1, Int((seconds * MachineTap.rate).rounded(.up))), every = max(1, count / rows)
      for i in 0..<Int(whole) {
        substep(h)
        if (count - 1 - i) % every == 0 { tap.tell(Double(i + 1) * h) }
      }
    } else { for _ in 0..<Int(whole) { substep(h) } }
    let rest = whole - whole.rounded(.down)
    if rest > 1e-9 { substep(h * rest) }
  }

  /// One step: half a step on at the speed it has, the forces and masses there, then the rest at the new speed.
  private func substep(_ h: Double) {
    let u = state + oU, last = state + oA
    if let r = plan.rider { ride(r, h) }
    for i in 0..<m { half[i] = u[i] + h / 2 * last[i] }
    for i in 0..<n { state[i] += h / 2 * u[i] }
    if moving { moveBase(h / 2) }
    if footing != nil { moveFooting(h / 2) }
    kinematics()
    placeDogs(h)
    placeRings()
    assemble(h)
    factorMass()
    for i in 0..<m { fixed[i] = load[i] }
    solveMass(fixed)
    // `fixed` is now the acceleration without the contacts; `half` becomes the mean speed over the step.
    for i in 0..<m { half[i] = u[i] + h / 2 * fixed[i] }
    linkRows(h)
    solveRows(h)
    for i in 0..<m { load[i] = 0 }
    for i in 0..<stride { fixedStep[i] = 0 }
    for r in 0..<nr where push[r] != 0 {
      addScaled(load, y + r * stride, push[r] / rows[r].theta, m)
      addScaled(fixedStep, y + r * stride, push[r], m)
    }
    solveUpper(load)
    solveUpper(fixedStep)
    for i in 0..<m {
      let before = u[i]
      u[i] = before + h * fixed[i] + load[i]
      last[i] = (u[i] - before) / h
      // Where a step ends follows from its mean speed; the first half was made at the old speed.
      half[i] += fixedStep[i] - before / 2
    }
    for i in 0..<n { state[i] += h * half[i] }
    if moving {
      for k in 0..<6 { load[k] = u[n + k] }
      for k in 0..<6 { u[n + k] = 2 * half[n + k] }
      moveBase(h / 2)
      for k in 0..<6 { u[n + k] = load[k] }
    }
    if footing != nil { moveFooting(h / 2) }
    for r in 0..<nr { state[oF + r] = push[r] / rows[r].theta / h }
    if let heard { for r in 0..<nr { heard[r] += abs(push[r] / rows[r].theta) } }
    for g in grounds { fromGround += g.axis * push[g.row] }
    if let m = model.manifold { breathe(m, h) }
    for i in 0..<plan.cylinders.count { burn(i, h) }
    state[oTime] += h
    steps += 1
  }

  /// The base keeps its speeds in its own frame.
  @inline(__always) private func moveBase(_ h: Double) {
    let p = state + oBase, u = state + oU + n
    var q = simd_quatd(ix: p[3], iy: p[4], iz: p[5], r: p[6])
    let v = q.act(V3(u[0], u[1], u[2])), w = V3(u[3], u[4], u[5])
    for k in 0..<3 { p[k] += v[k] * h }
    let turn = w * (h / 2)
    q = simd_normalize(q * simd_quatd(ix: turn.x, iy: turn.y, iz: turn.z, r: 1))
    p[3] = q.imag.x
    p[4] = q.imag.y
    p[5] = q.imag.z
    p[6] = q.real
  }

  /// What the mounts stand on goes on as it did when they last met.
  @inline(__always) private func moveFooting(_ h: Double) {
    let w = footing!.spin * (h / 2)
    footing!.place += footing!.flow * h
    footing!.turn = simd_normalize(simd_quatd(ix: w.x, iy: w.y, iz: w.z, r: 1) * footing!.turn)
  }

  @inline(__always) private func kinematics() {
    for b in 0..<nb {
      let f = follows[b]
      if f < 0 {
        position[b] = state[bodies[b].freedom]
        ratio[b] = 1
        curve[b] = 0
      } else if f & 1 == 0 {
        // A rod and its piston are worked out together.
        let rod = rods[f >> 1], v = rod.value(state[bodies[rod.crank].freedom])
        position[rod.rod] = v.rod
        ratio[rod.rod] = v.rodSlope
        curve[rod.rod] = v.rodCurve
        position[rod.piston] = v.piston
        ratio[rod.piston] = v.slope
        curve[rod.piston] = v.curve
      }
    }
  }

  /// The mass matrix and every force that does not depend on the contacts, in the base's frame.
  private func assemble(_ h: Double) {
    mass.update(from: fixedMass, count: m * stride)
    for i in 0..<m { load[i] = 0 }
    let tells = !flowOf.isEmpty
    if tells {
      for f in 0..<n {
        flowOf[f] = .zero
        spinOf[f] = .zero
      }
    }
    var baseSpin = V3.zero, baseFlow = V3.zero, down = pulled
    var mAll = 0.0, mc = V3.zero, about = M3(0), force = V3.zero, moment = V3.zero
    if moving {
      let p = state + oBase
      baseFlow = V3(half[n], half[n + 1], half[n + 2])
      baseSpin = V3(half[n + 3], half[n + 4], half[n + 5])
      down = simd_quatd(ix: p[3], iy: p[4], iz: p[5], r: p[6]).inverse.act(model.gravity)
      // The housing with its rotors, and the gyroscopic pull of their spin.
      mAll = baseMass
      mc = baseCenter * baseMass
      about = baseInertia + (M3(diagonal: V3(repeating: simd_dot(baseCenter, baseCenter))) - M3(baseCenter * baseCenter.x, baseCenter * baseCenter.y, baseCenter * baseCenter.z)) * baseMass
      var held = baseInertia * baseSpin
      for r in 0..<rotorCount { held += rotors[r].spin * half[rotors[r].freedom] }
      held += outsideSpin
      let vc = baseFlow + simd_cross(baseSpin, baseCenter)
      let f = (simd_cross(baseSpin, vc) - down) * baseMass
      force = f
      moment = simd_cross(baseCenter, f) + simd_cross(baseSpin, held)
    }
    for b in 0..<nb {
      let body = bodies[b]
      if body.constant { continue }
      let q = position[b], f = body.freedom, r1 = ratio[b], rate = half[f] * r1
      let base = body.columns
      var frame = body.rest, origin = body.place, w = baseSpin, v = baseFlow, al = V3.zero, a = V3.zero
      if body.parent >= 0 {
        let parent = frames[body.parent]
        frame = parent * frame
        origin = origins[body.parent] + parent * origin
        w = spin[body.parent]
        v = flow[body.parent]
        al = turnRate[body.parent]
        a = pull[body.parent]
        for k in 0..<body.columnCount {
          let up = columnParent[base + k]
          columnSpin[base + k] = up < 0 ? .zero : columnSpin[up]
          columnFlow[base + k] = up < 0 ? .zero : columnFlow[up]
        }
      } else {
        columnSpin[base] = .zero
        columnFlow[base] = .zero
      }
      let axis = frame * body.axis
      let sw: V3, sv: V3
      if body.slides {
        origin += axis * q
        sw = .zero
        sv = axis
      } else {
        let s = sin(q), c = cos(q)
        frame = M3(
          Self.rotated(frame.columns.0, axis, s, c), Self.rotated(frame.columns.1, axis, s, c), Self.rotated(frame.columns.2, axis, s, c))
        sw = axis
        sv = simd_cross(origin, axis)
      }
      columnSpin[base + body.own] += sw * r1
      columnFlow[base + body.own] += sv * r1
      // Its speed, and its acceleration when no freedom accelerates.
      let extra = curve[b] * half[f] * half[f]
      al += sw * extra + simd_cross(w, sw) * rate
      a += sv * extra + (simd_cross(w, sv) + simd_cross(v, sw)) * rate
      w += sw * rate
      v += sv * rate
      frames[b] = frame
      origins[b] = origin
      spin[b] = w
      flow[b] = v
      turnRate[b] = al
      pull[b] = a
      guard body.mass > 0 || body.inertia.columns.0.x + body.inertia.columns.1.y + body.inertia.columns.2.z > 0 else { continue }
      let c = origin + frame * body.center
      let inertia = frame * body.inertia * frame.transpose
      let vc = v + simd_cross(w, c)
      let turned = al + twisted
      let F = (a + simd_cross(turned, c) + simd_cross(w, vc) - down) * body.mass
      let N = inertia * turned + simd_cross(w, inertia * w)
      for k in 0..<body.columnCount {
        let fk = columnFreedom[base + k], cw = columnSpin[base + k], cv = columnFlow[base + k] + simd_cross(cw, c)
        let p = cv * body.mass, l = inertia * cw
        load[fk] -= simd_dot(cv, F) + simd_dot(cw, N)
        for j in 0...k {
          let fj = columnFreedom[base + j], ow = columnSpin[base + j], ov = columnFlow[base + j] + simd_cross(ow, c)
          mass[max(fk, fj) * stride + min(fk, fj)] += simd_dot(ov, p) + simd_dot(ow, l)
        }
        if tells {
          flowOf[fk] += p
          spinOf[fk] += simd_cross(c, p) + l
        }
        if moving {
          let t = simd_cross(c, p) + l
          for i in 0..<3 {
            mass[(n + i) * stride + fk] += p[i]
            mass[(n + 3 + i) * stride + fk] += t[i]
          }
        }
      }
      if moving {
        mAll += body.mass
        mc += c * body.mass
        about += inertia + (M3(diagonal: V3(repeating: simd_dot(c, c))) - M3(c * c.x, c * c.y, c * c.z)) * body.mass
        force += F
        moment += simd_cross(c, F) + N
      }
    }
    for i in 0..<n { load[i] += outside[i] }
    for r in carried { load[r.freedom] -= simd_dot(r.spin, twisted) }
    // Springs, drag and motors.
    for i in 0..<springCount {
      let s = springs[i], b = s.body, f = bodies[b].freedom
      load[f] -= (s.preload + s.rate * position[b] + s.damping * half[f] * ratio[b]) * ratio[b]
    }
    for i in 0..<motorCount {
      let s = motors[i], b = s.body, f = bodies[b].freedom
      let on = s.control < 0 ? 1 : acting[s.control]
      load[f] += s.torque * on * max(0, 1 - max(0, half[f] * ratio[b] / s.speed)) * ratio[b]
    }
    for i in 0..<notchCount { load[bodies[notches[i].body].freedom] += notchTorque(notches[i], position[notches[i].body]) }
    for i in plan.gates.indices { hand(i) }
    for i in 0..<roadCount {
      let (road, f, hill) = roads[i], v = half[f] * road.reach, rise = hill < 0 ? 0 : acting[hill] / 100
      load[f] -= (Self.airDensity / 2 * road.drag * v * abs(v) + road.mass * 9.81 * rise / (1 + rise * rise).squareRoot()) * road.reach
    }
    // The teeth slide on each other with the force the last step found.
    for r in 0..<nr where rows[r].shape == .teeth { rub(r, h) }
    for i in 0..<dogCount { throwOut(i, h) }
    for i in 0..<plan.cylinders.count where h > 0 {
      let g = gases[i], rod = rods[g.rod], f = bodies[rod.crank].freedom
      load[f] -= pressure(i) * g.area * rod.side * ratio[rod.piston]
    }
    if moving {
      let q = simd_quatd(ix: state[oBase + 3], iy: state[oBase + 4], iz: state[oBase + 5], r: state[oBase + 6])
      let x = V3(state[oBase], state[oBase + 1], state[oBase + 2])
      for i in 0..<mountCount {
        let k = mounts[i], arm = q.act(k.place)
        var speed = q.act(baseFlow + simd_cross(baseSpin, k.place)), f: V3
        if let g = footing {
          let out = x + arm - g.place, back = g.turn.inverse
          speed -= g.flow + simd_cross(g.spin, out)
          let push = g.turn.act(k.stiffness * (back.act(out) - k.place) + k.damping * back.act(speed))
          footing!.pushed += push * h
          footing!.twisted += simd_cross(out, push) * h
          f = q.inverse.act(-push)
        } else {
          f = q.inverse.act(-(k.stiffness * (x + arm - k.place) + k.damping * speed))
        }
        force -= f
        moment -= simd_cross(k.place, f)
      }
      // A brake on the ground holds the shaft but not the housing.
      for r in 0..<nr where rows[r].grounded {
        let b = bodies[rows[r].first]
        moment -= (b.parent < 0 ? b.rest : frames[b.parent] * b.rest) * b.axis * (state[oF + r] * rows[r].ja)
      }
      for i in 0..<3 {
        load[n + i] = outsideForce[i] - force[i]
        load[n + 3 + i] = outsideMoment[i] - moment[i]
        mass[(n + i) * stride + n + i] = mAll
        for j in 0...i { mass[(n + 3 + i) * stride + n + 3 + j] = about[j][i] }
      }
      // From the base's place to the centre of what moves with it.
      mass[(n + 3) * stride + n + 1] = -mc.z
      mass[(n + 3) * stride + n + 2] = mc.y
      mass[(n + 4) * stride + n] = mc.z
      mass[(n + 4) * stride + n + 2] = -mc.x
      mass[(n + 5) * stride + n] = -mc.y
      mass[(n + 5) * stride + n + 1] = mc.x
      mass[(n + 3) * stride + n] = 0
      mass[(n + 4) * stride + n + 1] = 0
      mass[(n + 5) * stride + n + 2] = 0
      mass[(n + 1) * stride + n] = 0
      mass[(n + 2) * stride + n] = 0
      mass[(n + 2) * stride + n + 1] = 0
    }
  }
  @inline(__always) private static func rotated(_ v: V3, _ a: V3, _ s: Double, _ c: Double) -> V3 {
    v * c + simd_cross(a, v) * s + a * (simd_dot(a, v) * (1 - c))
  }

  /// Friction on the flanks: it brakes both gears, by how far from the pitch point they touch.
  @inline(__always) private func rub(_ r: Int, _ h: Double) {
    let row = rows[r], force = abs(state[oF + r])
    let mesh = meshes[row.source]
    guard force > 0, mesh.friction > 0 else { return }
    let fa = bodies[row.first].freedom, fb = bodies[row.second].freedom
    // The other flank meets the teeth in the other order.
    let way: Double = state[oF + r] < 0 ? 1 : -1
    let at = arms(row.source, way * state[fa] * mesh.radius / mesh.pitch)
    let size = mesh.friction * force, w = half[fa]
    let calm = 0.5 + 2 * h * size * (at.first * at.first + at.second * at.second).squareRoot() / max(1e-9, min(mass[fa * stride + fa], mass[fb * stride + fb]))
    let sign = w / (abs(w) + calm)
    load[fa] -= size * at.first * sign
    // The second gear turns the other way outside a gear and the same way inside a ring.
    load[fb] += size * at.second * sign * (row.jb > 0 ? -1 : 1)
  }

  @inline(__always) private func arms(_ mesh: Int, _ phase: Double) -> (first: Double, second: Double) {
    let x = (phase - phase.rounded(.down)) * Double(MeshTable.size)
    let i = min(MeshTable.size - 1, Int(x)), j = (i + 1) % MeshTable.size, t = x - Double(i)
    let a = meshTables + (mesh * 3 + 1) * MeshTable.size, b = a + MeshTable.size
    return (a[i] + (a[j] - a[i]) * t, b[i] + (b[j] - b[i]) * t)
  }
  /// How much stiffer or softer than their mean the teeth are where they touch now.
  @inline(__always) private func share(_ mesh: Int, _ phase: Double) -> Double {
    let x = (phase - phase.rounded(.down)) * Double(MeshTable.size)
    let i = min(MeshTable.size - 1, Int(x)), j = (i + 1) % MeshTable.size
    let a = meshTables + mesh * 3 * MeshTable.size
    return a[i] + (a[j] - a[i]) * (x - Double(i))
  }

  // MARK: Linear algebra

  private func factorMass() {
    for i in 0..<m {
      let a = mass + i * stride, l = lower + i * stride, start = envelope[i]
      for j in start..<i {
        let k = max(start, envelope[j]), lj = lower + j * stride
        l[j] = (a[j] - (j > k ? dot(l + k, lj + k, j - k) : 0)) * lj[j]
      }
      // The diagonal is kept as one over itself.
      l[i] = 1 / (a[i] - (i > start ? dot(l + start, l + start, i - start) : 0)).squareRoot()
    }
  }
  @inline(__always) private func solveLower(_ x: UnsafeMutablePointer<Double>) {
    for i in 0..<m {
      let l = lower + i * stride, start = envelope[i]
      x[i] = (x[i] - (i > start ? dot(l + start, x + start, i - start) : 0)) * l[i]
    }
  }
  @inline(__always) private func solveUpper(_ x: UnsafeMutablePointer<Double>) {
    var i = m - 1
    while i >= 0 {
      let l = lower + i * stride, v = x[i] * l[i]
      x[i] = v
      for j in envelope[i]..<i { x[j] -= l[j] * v }
      i -= 1
    }
  }
  private func solveMass(_ x: UnsafeMutablePointer<Double>) {
    solveLower(x)
    solveUpper(x)
  }

  // MARK: Rows

  /// How each row's gap depends on the freedoms, and how wide it was where the step began.
  private func linkRows(_ h: Double) {
    let u = state + oU, mark = state + oS
    for r in 0..<nr {
      let row = rows[r], a = row.first, b = row.second
      // `own` is how fast a face moves by the turning of its dogs, or a differential by its third shaft.
      var ja = row.ja, jb = row.jb, g = row.offset, own = 0.0
      room[r] = row.half
      switch row.shape {
      case .joints, .teeth:
        g += ja * position[a]
        if b >= 0 { g += jb * position[b] }
        if row.third >= 0 {
          g += row.jc * position[row.third]
          own = row.jc * u[bodies[row.third].freedom]
        }
      case .cam:
        let v = cams[row.source].value(position[b])
        g = position[a] - v.lift
        jb = -v.slope
      case .lever:
        let v = levers[row.source], t = position[b] + v.angle
        g = position[a] - v.arm * (sin(t) - sin(v.angle)) + v.lash
        jb = -v.arm * cos(t)
      case .groove:
        let v = plan.grooves[row.source].value(position[b])
        g = position[a] - v.place
        jb = -v.slope
      case .flanks:
        let at = teeth[row.source]
        g = at.angle
        room[r] = at.locked ? at.room : 1e6
        if !at.locked { mark[r] = 0 }
      case .faces:
        let at = teeth[row.source], dog = dogs[row.source]
        ja = -dog.way
        if at.open || at.locked {
          g = 1
          mark[r] = 0
        } else {
          let gear = dog.spec.gear, shaft = dog.spec.shaft
          own = at.slope * (u[bodies[gear].freedom] * ratio[gear] - u[bodies[shaft].freedom] * ratio[shaft])
          g = at.face - at.depth + h / 2 * own
        }
      case .ring:
        let ring = rings[row.source], s = ring.spec, memory = state + oRing + 2 * row.source
        ja = -ring.way
        if memory[0] == RingPlan.through {
          g = 1
          mark[r] = 0
        } else {
          g = -(position[a] * ring.way - abs(s.from))
          if memory[0] != RingPlan.before {
            // Aside it goes with the gear on it, by the lean of the points.
            let slope = memory[0] * s.points
            g += slope * (position[s.gear] - position[s.shaft] - memory[1])
            own = slope * (u[bodies[s.gear].freedom] * ratio[s.gear] - u[bodies[s.shaft].freedom] * ratio[s.shaft])
          }
        }
      case .finger:
        // The finger is in one rail. The others are locked where they are, in the middle.
        let gate = plan.gates[row.source]
        if picked(row.source) == a {
          g = position[a] - gate.arm * position[b]
          jb = -gate.arm
        } else {
          g = position[a]
          room[r] = Self.locked
        }
      case .ratchet:
        let hook = plan.ratchets[row.source], reach = hook.ratio * position[b], memory = state + oHook + row.source
        if abs(reach) <= hook.lead { memory[0] = position[a] }
        // The step the drum was on when the hook set out. A little short of one still counts as there.
        let from = (memory[0] - hook.start) / hook.step
        if reach >= 0 {
          g = position[a] - hook.start - (from + 0.2).rounded(.down) * hook.step - reach + hook.lead
          jb = -hook.ratio
        } else {
          g = hook.start + (from - 0.2).rounded(.up) * hook.step - position[a] + reach + hook.lead
          ja = -1
          jb = hook.ratio
        }
      }
      ja *= ratio[a]
      var before = ja * u[bodies[a].freedom] + own
      if b >= 0 {
        jb *= ratio[b]
        before += jb * u[bodies[b].freedom]
      }
      jacobian[r * 2] = ja
      jacobian[r * 2 + 1] = jb
      gap[r] = g - h / 2 * before
    }
  }

  // MARK: Gearbox

  /// Whether each gear's dogs are between its shaft's, on their faces or clear of them.
  @inline(__always) private func placeDogs(_ h: Double) {
    let u = state + oU
    for i in 0..<dogCount {
      let dog = dogs[i], d = dog.spec, turned = position[d.gear] - position[d.shaft]
      var at = DogPlace()
      at.angle = turned - (turned / dog.pitch).rounded() * dog.pitch
      at.depth = position[d.slide] * dog.way - abs(d.from)
      at.locked = at.depth > d.edge
      at.room = d.play / 2 + max(0, at.depth - d.edge) * tan(d.undercut) / d.radius
      // Beyond the free play comes the rounded edge, and then the flat face: from where the step starts to where it ends.
      let fg = bodies[d.gear].freedom, fs = bodies[d.shaft].freedom
      let from = at.angle - h / 2 * (u[fg] * ratio[d.gear] - u[fs] * ratio[d.shaft])
      let turn = h * (half[fg] * ratio[d.gear] - half[fs] * ratio[d.shaft])
      let first = face(d, from, dog.pitch), last = face(d, from + turn, dog.pitch)
      at.open = first == nil && last == nil
      at.face = first ?? d.edge
      if abs(turn) > 1e-9 { at.slope = ((last ?? d.edge) - at.face) / turn }
      teeth[i] = at
    }
  }

  /// What dogs do across the way they carry, by the forces the last step found: leaning flanks pull each other in, a
  /// rounded edge that throws the slide out is held back by it, and faces rub.
  /// How deep a dog goes at an angle, or nothing in front of a gap.
  @inline(__always) private func face(_ d: MachineDogs, _ angle: Double, _ pitch: Double) -> Double? {
    let past = abs(angle - (angle / pitch).rounded() * pitch) - d.play / 2
    return past < 0 ? nil : max(0, d.edge - past * d.radius)
  }
  @inline(__always) private func throwOut(_ i: Int, _ h: Double) {
    let dog = dogs[i], d = dog.spec, at = teeth[i], carried = abs(state[oF + dog.flanks]), pressed = state[oF + dog.faces]
    if at.locked { load[bodies[d.slide].freedom] += dog.way * carried / d.radius * tan(d.undercut) * ratio[d.slide] }
    guard pressed > 0 else { return }
    let fg = bodies[d.gear].freedom, fs = bodies[d.shaft].freedom
    let size = d.friction * pressed * d.radius, w = half[fg] - half[fs]
    let calm = 0.5 + 2 * h * size / max(1e-9, min(mass[fg * stride + fg], mass[fs * stride + fs]))
    let torque = -size * w / (abs(w) + calm)
    load[fg] += torque
    load[fs] -= torque
  }

  /// How far a rail that the stick has not picked can still move, and how near the middle the stick must be to pick another.
  static let locked = 0.0004, middle = 0.0006

  /// Whether each ring still stands before its sleeve, by the forces the last step found.
  @inline(__always) private func placeRings() {
    for i in 0..<ringCount {
      let ring = rings[i], s = ring.spec, memory = state + oRing + 2 * i
      let depth = position[s.slide] * ring.way - abs(s.from), turned = position[s.gear] - position[s.shaft]
      if depth < 0 { memory[0] = RingPlan.before } else if memory[0] == RingPlan.before {
        let pressed = state[oF + ring.stop], held = state[oF + ring.cone]
        guard pressed > 0 else { continue }
        if state[oS + ring.cone] == 0 {
          // The gear turns with the shaft. The points only have to turn it a little further, the way the friction did.
          if abs(held) < s.points * pressed {
            memory[0] = held < 0 ? -1 : 1
            memory[1] = turned
          }
        } else if s.points > s.cone { memory[0] = RingPlan.through }
      } else if memory[0] != RingPlan.through, depth > s.through || memory[0] * (turned - memory[1]) * s.points > s.through {
        memory[0] = RingPlan.through
      }
    }
  }
  /// The rail that the stick is in: the nearest across.
  private func picked(_ gate: Int) -> Int {
    let g = plan.gates[gate], x = position[g.across]
    var best = 0
    for i in 1..<g.at.count where abs(g.at[i] - x) < abs(g.at[best] - x) { best = i }
    return g.rails[best]
  }
  /// The hand on the stick: to the middle, across, and into the gear, with no more than it has. It goes by where the stick is
  /// and keeps nothing in mind.
  private func hand(_ gate: Int) {
    let g = plan.gates[gate], x = position[g.across], y = position[g.stick], wanted = Int(acting[g.gear].rounded())
    let place = g.places.first { $0.gear == wanted }
    let there = place.map { g.at[$0.rail] } ?? x, wide = g.at.count > 1 ? abs(g.at[1] - g.at[0]) : 1
    let long = g.places.reduce(0) { max($0, abs($1.stick)) }
    let inPlane = abs(there - x) < 0.06 * wide, middle = abs(y * g.arm) < Self.middle
    let along = inPlane ? place?.stick ?? 0 : 0
    // Without a gear to go to it stays in its plane.
    let aside = middle ? there : g.at.min { abs($0 - x) < abs($1 - x) }!
    func push(_ body: Int, _ way: Double, _ most: Double, _ over: Double) {
      let f = bodies[body].freedom, k = most / over, c = 1.4 * (k * mass[f * stride + f]).squareRoot()
      load[f] += min(most, max(-most, k * way)) - c * half[f]
    }
    push(g.stick, along - y, g.push, long * 0.25)
    push(g.across, aside - x, g.side, wide * 0.25)
  }

  /// A roller's spring on a star: nothing in a notch and on the tip between two, most half way.
  @inline(__always) private func notchTorque(_ n: NotchPlan, _ angle: Double) -> Double {
    var i = 0
    while i < n.at.count - 2, angle >= n.at[i + 1] { i += 1 }
    return -n.torque * sin(2 * .pi * (angle - n.at[i]) / (n.at[i + 1] - n.at[i]))
  }

  /// Finds the impulses that make every contact push or stand off, and every brake hold or slip.
  private func solveRows(_ h: Double) {
    guard nr > 0 else { return }
    let mark = state + oS
    for r in 0..<nr {
      let v = y + r * stride, row = rows[r], from = touchFrom[r], to = touchFrom[r + 1]
      for i in 0..<m { v[i] = 0 }
      let fa = bodies[row.first].freedom
      var speed = jacobian[r * 2] * half[fa]
      v[fa] = jacobian[r * 2]
      if row.second >= 0 {
        let fb = bodies[row.second].freedom
        v[fb] += jacobian[r * 2 + 1]
        speed += jacobian[r * 2 + 1] * half[fb]
      }
      if row.third >= 0 {
        let fc = bodies[row.third].freedom
        v[fc] += row.jc
        speed += row.jc * half[fc]
      }
      if row.shape == .faces, !teeth[row.source].open, !teeth[row.source].locked {
        let d = dogs[row.source].spec, slope = teeth[row.source].slope
        for (b, way) in [(d.gear, slope * ratio[d.gear]), (d.shaft, -slope * ratio[d.shaft])] {
          v[bodies[b].freedom] += way
          speed += way * half[bodies[b].freedom]
        }
      }
      if row.shape == .ring, abs(state[oRing + 2 * row.source]) == 1 {
        let s = rings[row.source].spec, slope = state[oRing + 2 * row.source] * s.points
        for (b, way) in [(s.gear, slope * ratio[s.gear]), (s.shaft, -slope * ratio[s.shaft])] {
          v[bodies[b].freedom] += way
          speed += way * half[bodies[b].freedom]
        }
      }
      // Forward through the masses, only where the row reaches.
      for t in from..<to {
        let i = touches[t], l = lower + i * stride
        var x = v[i]
        for q in from..<t { x -= l[touches[q]] * v[touches[q]] }
        v[i] = x * l[i]
      }
      var way = SIMD8<Double>.zero
      for i in n..<m {
        let l = lower + i * stride
        var x = v[i]
        for q in from..<to { x -= l[touches[q]] * v[touches[q]] }
        for q in n..<i { x -= l[q] * v[q] }
        v[i] = x * l[i]
        way[i - n] = v[i]
      }
      baseWay[r] = way
      gathered[r] = false
      speedOf[r] = speed
      var k = row.k
      soft[r] = 0
      aim[r] = 0
      switch row.kind {
      case .limited:
        var limit = row.limit
        let hand = row.control < 0 ? 1 : max(0, acting[row.control])
        switch row.rule {
        case .own: limit *= hand
        case .cylinder: limit = friction(row.source)
        case .speed: aim[r] = acting[row.control] * row.more
        // The lever has some way to go before its plates part, and some after.
        case .pulled: limit = max(row.more, limit * min(1, max(0, (0.85 - hand) / 0.7)))
        case .road: if row.control >= 0 { limit += row.more * hand }
        // A ring that has been turned aside turns with the gear, and holds nothing.
        case .cone: limit *= state[oRing + 2 * row.source] == RingPlan.before ? max(0, state[oF + rings[row.source].stop]) : 0
        }
        for g in row.grip..<(row.grip + row.grips) {
          let dog = dogs[grips[g]]
          limit += dog.spec.friction * abs(state[oF + dog.flanks]) / dog.spec.radius
        }
        given[r] = limit * h
        if limit <= 0 { mark[r] = 2 } else if mark[r] == 2 { mark[r] = 0 }
      case .freewheel: break
      default:
        if row.shape == .teeth {
          let mesh = meshes[row.source]
          k *= share(row.source, (state[oF + r] < 0 ? 1 : -1) * state[fa] * mesh.radius / mesh.pitch)
        }
        let hard = row.theta * h * k + row.c
        soft[r] = 1 / (row.theta * h * hard)
        // What the spring asks for with its gap as it is.
        given[r] = k / hard
      }
    }
    knownCount = 0
    // Contacts that would close on their own start closed.
    for r in 0..<nr {
      switch rows[r].kind {
      case .contact: if mark[r] == 0, given[r] * gap[r] + speedOf[r] < 0 { mark[r] = 1 }
      case .freewheel: if mark[r] == 0, speedOf[r] < 0 { mark[r] = 1 }
      case .backlash: 
        if mark[r] == 0 {
          if given[r] * (gap[r] - room[r]) + speedOf[r] > 0 { mark[r] = 1 } else if given[r] * (gap[r] + room[r]) + speedOf[r] < 0 { mark[r] = -1 }
        }
      case .spring: mark[r] = 1
      case .limited: break
      }
    }
    var settled = false
    for round in 0..<16 {
      solveActive(mark)
      if check(mark, h, all: round < 6) {
        settled = true
        break
      }
    }
    if !settled {
      unsettled += 1
      relax(mark, h)
    }
  }

  /// How much a push on one row speeds up another, for this one and those in use before it.
  @inline(__always) private func gatherRow(_ i: Int) {
    guard !gathered[i] else { return }
    gathered[i] = true
    known[knownCount] = i
    knownCount += 1
    let mine = y + i * stride, way = baseWay[i]
    for k in 0..<knownCount {
      let j = known[k], pair = i >= j ? i * (i + 1) / 2 + j : j * (j + 1) / 2 + i, other = y + j * stride
      var sum = (way * baseWay[j]).sum()
      for q in Int(shareFrom[pair])..<Int(shareFrom[pair + 1]) { sum += mine[Int(shares[q])] * other[Int(shares[q])] }
      gather[i * nr + j] = sum
      gather[j * nr + i] = sum
    }
  }
  @inline(__always) private func spreadPush(_ r: Int, _ size: Double) {
    let mine = y + r * stride
    for t in touchFrom[r]..<touchFrom[r + 1] { spread[touches[t]] += size * mine[touches[t]] }
    baseSpread += size * baseWay[r]
  }
  @inline(__always) private func clearSpread() {
    for i in 0..<n { spread[i] = 0 }
    baseSpread = .zero
  }
  /// How fast a row's gap opens over the step, with everything that pushes.
  @inline(__always) private func meanSpeed(_ r: Int) -> Double {
    let mine = y + r * stride
    var sum = speedOf[r] + (baseWay[r] * baseSpread).sum()
    for t in touchFrom[r]..<touchFrom[r + 1] { sum += mine[touches[t]] * spread[touches[t]] }
    return sum
  }

  /// The rows in use, solved together. Those that slip push with what they have.
  private func solveActive(_ mark: UnsafeMutablePointer<Double>) {
    var count = 0
    clearSpread()
    for r in 0..<nr {
      push[r] = 0
      if rows[r].kind == .limited, mark[r] != 0 {
        if mark[r] != 2 {
          push[r] = mark[r] * given[r]
          spreadPush(r, push[r])
        }
      } else if rows[r].kind == .limited || mark[r] != 0 {
        active[count] = r
        count += 1
        gatherRow(r)
      }
    }
    guard count > 0 else { return }
    let wide = (nr + 3) / 4 * 4
    for i in 0..<count {
      let r = active[i], a = gather + r * nr, l = factor + i * wide
      var b = aim[r] - meanSpeed(r)
      switch rows[r].kind {
      case .contact, .spring: b -= given[r] * gap[r]
      case .backlash: b -= given[r] * (gap[r] - mark[r] * room[r])
      default: break
      }
      for j in 0..<i {
        let lj = factor + j * wide
        l[j] = (a[active[j]] - dot(l, lj, j)) * lj[j]
      }
      let own = a[r] + soft[r]
      l[i] = 1 / max(own * 1e-12, own + a[r] * 1e-10 - dot(l, l, i)).squareRoot()
      for j in 0..<i { b -= l[j] * right[j] }
      right[i] = b * l[i]
    }
    var i = count - 1
    while i >= 0 {
      let l = factor + i * wide, v = right[i] * l[i]
      for j in 0..<i { right[j] -= l[j] * v }
      push[active[i]] = v
      i -= 1
    }
    for i in 0..<count { spreadPush(active[i], push[active[i]]) }
  }

  /// Whether every row does what its kind allows. Rows that do not are switched: all of them at first, then one
  /// at a time, which cannot go round in circles as easily.
  private func check(_ mark: UnsafeMutablePointer<Double>, _ h: Double, all: Bool) -> Bool {
    for r in 0..<nr {
      let row = rows[r]
      var next = mark[r]
      if mark[r] == 2 { continue }
      switch row.kind {
      case .spring: continue
      case .limited:
        if mark[r] == 0 {
          if push[r] > given[r] { next = 1 } else if push[r] < -given[r] { next = -1 }
        } else if (meanSpeed(r) - aim[r]) * mark[r] > 1e-12 { next = 0 }
      case .contact, .freewheel:
        if mark[r] == 1 {
          if push[r] < 0 { next = 0 }
        } else if row.kind == .contact ? given[r] * gap[r] + meanSpeed(r) < 0 : meanSpeed(r) < -1e-12 { next = 1 }
      case .backlash:
        if mark[r] != 0 {
          if push[r] * mark[r] > 0 { next = 0 }
        } else {
          // It closes when its spring and damper together would push: never pull while the teeth part.
          let v = meanSpeed(r)
          if given[r] * (gap[r] - room[r]) + v > 0 { next = 1 } else if given[r] * (gap[r] + room[r]) + v < 0 { next = -1 }
        }
      }
      guard next != mark[r] else { continue }
      pending[r] = next
      if !all {
        mark[r] = next
        return false
      }
      changed = true
    }
    guard changed else { return true }
    changed = false
    for r in 0..<nr where pending[r] != .infinity {
      mark[r] = pending[r]
      pending[r] = .infinity
    }
    return false
  }
  private var changed = false

  /// The softer answer for contacts that keep switching: each in turn, many times over.
  private func relax(_ mark: UnsafeMutablePointer<Double>, _ h: Double) {
    clearSpread()
    for r in 0..<nr {
      gatherRow(r)
      pending[r] = .infinity
      if rows[r].kind == .contact || rows[r].kind == .freewheel { push[r] = max(0, push[r]) }
      if rows[r].kind == .limited { push[r] = min(given[r], max(-given[r], push[r])) }
      spreadPush(r, push[r])
    }
    for _ in 0..<60 {
      for r in 0..<nr where mark[r] != 2 {
        let row = rows[r], own = gather[r * nr + r] + soft[r], v = meanSpeed(r) + soft[r] * push[r], before = push[r]
        switch row.kind {
        case .limited: push[r] = min(given[r], max(-given[r], push[r] + (aim[r] - v) / own))
        case .contact: push[r] = max(0, push[r] - (v + given[r] * gap[r]) / own)
        case .freewheel: push[r] = max(0, push[r] - v / own)
        case .spring: push[r] -= (v + given[r] * gap[r]) / own
        case .backlash:
          let low = push[r] - (v + given[r] * (gap[r] - room[r])) / own, high = push[r] - (v + given[r] * (gap[r] + room[r])) / own
          push[r] = low < 0 ? low : (high > 0 ? high : 0)
        }
        if push[r] != before { spreadPush(r, push[r] - before) }
      }
    }
    for r in 0..<nr where mark[r] != 2 {
      switch rows[r].kind {
      case .limited: mark[r] = push[r] >= given[r] ? 1 : (push[r] <= -given[r] ? -1 : 0)
      case .spring: mark[r] = 1
      case .backlash: mark[r] = push[r] == 0 ? 0 : (push[r] < 0 ? 1 : -1)
      default: mark[r] = push[r] > 0 ? 1 : 0
      }
    }
  }

  // MARK: Gas

  static let airGas = 287.0, airTemperature = 300.0, airPressure = 1e5, airDensity = 1.2
  /// What flows back into a cylinder from its exhaust.
  static let exhaustTemperature = 700.0
  // The heat capacity of the gas at constant volume rises with its temperature.
  static let c0 = 700.0, c1 = 0.13, fuelHeat = 44e6
  @inline(__always) static func energy(_ t: Double) -> Double { c0 * t + c1 / 2 * t * t }
  @inline(__always) static func temperature(_ u: Double) -> Double { ((c0 * c0 + 2 * c1 * u).squareRoot() - c0) / c1 }
  @inline(__always) static func enthalpy(_ t: Double) -> Double { energy(t) + airGas * t }

  private func startGas(_ i: Int) {
    let g = state + oGas + i * CylinderPlan.stateSize, plan = gases[i], rod = rods[plan.rod]
    let volume = volume(plan, rod, state[bodies[rod.crank].freedom])
    let mass = Self.airPressure * volume / (Self.airGas * Self.airTemperature)
    g[0] = mass
    g[1] = mass * Self.energy(Self.airTemperature)
    g[2] = mass
    g[3] = Self.airPressure * plan.before / (Self.airGas * Self.airTemperature)
    g[5] = -1
    g[6] = volume
    g[7] = Self.airPressure
    g[14] = Self.airTemperature
    for k in 19..<CylinderPlan.stateSize { g[k] = 0 }
    g[23] = g[3]
    if plan.behind > 0 {
      g[20] = Self.airPressure * plan.behind / (Self.airGas * Self.exhaustTemperature)
      g[21] = g[20] * Self.energy(Self.exhaustTemperature)
    }
    if model.manifold != nil {
      state[oShared] = Self.airPressure * chamber / (Self.airGas * Self.airTemperature)
      state[oShared + 1] = 0
      state[oShared + 2] = state[oShared]
    }
    let angle = (state[bodies[rod.crank].freedom] - rod.topAngle) * 180 / .pi + plan.spec.phase
    g[17] = angle - (angle / 720).rounded() * 720
  }
  @inline(__always) private func volume(_ g: CylinderPlan, _ rod: RodPlan, _ q: Double) -> Double {
    g.clearance + g.area * rod.side * (rod.top - (rod.value(q).piston + rod.along))
  }
  /// The gas pressure above the piston, less the air below it, half a step on.
  @inline(__always) private func pressure(_ i: Int) -> Double {
    let g = state + oGas + i * CylinderPlan.stateSize, c = gases[i], rod = rods[c.rod]
    let v = c.clearance + c.area * rod.side * (rod.top - (position[rod.piston] + rod.along))
    let cv = Self.c0 + Self.c1 * g[14]
    let p = g[7] * pow(g[6] / v, 1 + Self.airGas / cv)
    g[15] = p
    return p - Self.airPressure
  }
  /// The engine's friction torque: rings, bearings and pumping of oil, by gas pressure and piston speed.
  @inline(__always) private func friction(_ i: Int) -> Double {
    let c = gases[i], t = c.spec.tuning, rod = rods[c.rod], g = state + oGas + i * CylinderPlan.stateSize
    let speed = 2 * rod.stroke * abs(half[bodies[rod.crank].freedom]) / (2 * .pi)
    let mean = t.friction + t.frictionPressure * min(80, g[7] / 1e5) + (t.frictionSpeed + t.frictionSquare * speed) * speed
    return mean * 1e5 * c.displaced / (4 * .pi)
  }
  /// kg/s through an opening from a higher pressure to a lower one; no faster than sound.
  @inline(__always) private static func flow(_ high: Double, _ t: Double, _ low: Double, _ area: Double) -> Double {
    let k = 1.35, r = max(low / high, 0.5367)
    let a = pow(r, 1 / k)
    return area * high / (airGas * t).squareRoot() * a * (2 * k / (k - 1) * max(0, 1 - r / a)).squareRoot()
  }

  private var chamber: Double { plan.chamber + (model.manifold?.volume ?? 0) }
  /// Air through the shared throttle, and along each cylinder's pipes. What is in a pipe moves as one piece.
  private func breathe(_ m: MachineManifold, _ h: Double) {
    let inlet = Self.airGas * Self.airTemperature, space = chamber, s = state + oShared
    let open = m.throttle.map { min(1, max(0, acting[$0])) } ?? 1
    let throat = .pi * m.throat * m.throat / 4 * (m.idle + (1 - m.idle) * (1 - cos(open * .pi / 2)))
    var pressure = s[0] * inlet / space
    if pressure < Self.airPressure {
      let f = min(Self.flow(Self.airPressure, Self.airTemperature, pressure, throat * 0.8) * h, (1 - pressure / Self.airPressure) * Self.airPressure * space / inlet)
      s[0] += f
      s[2] += f
    } else {
      let f = min(Self.flow(pressure, Self.airTemperature, Self.airPressure, throat * 0.8) * h, (1 - Self.airPressure / pressure) * s[0])
      s[2] -= f * s[2] / s[0]
      s[0] -= f
    }
    pressure = s[0] * inlet / space
    let back = Self.airPressure + m.silencer * 1e5 * s[1] * s[1]
    var out = 0.0
    for i in 0..<plan.cylinders.count {
      let g = state + oGas + i * CylinderPlan.stateSize, c = gases[i]
      if let p = c.spec.runner {
        let port = g[3] * inlet / c.before
        g[19] = Self.push(g[19], from: pressure, to: port, density: max(pressure, port) / inlet, p, h)
        let f = max(-g[3] * 0.2, min(s[0] * 0.2, g[19] * h)), clean = f * (f > 0 ? s[2] / s[0] : g[23] / g[3])
        s[0] -= f
        s[2] -= clean
        g[3] += f
        g[23] += clean
      }
      if let p = c.spec.header {
        let t = Self.temperature(g[21] / g[20]), port = g[20] * Self.airGas * t / c.behind
        g[22] = Self.push(g[22], from: port, to: back, density: g[20] / c.behind, p, h)
        let f = max(-g[20] * 0.2, min(g[20] * 0.2, g[22] * h))
        g[20] -= f
        g[21] = max(g[20] * Self.energy(200), g[21] - f * Self.enthalpy(f > 0 ? t : Self.exhaustTemperature))
        out += f
      }
    }
    s[1] += (max(0, out) / h * 1000 - s[1]) * min(1, h / 0.004)
  }
  /// The flow in a pipe a step on, kg/s, by the pressure at its ends less what its walls and bends take.
  @inline(__always) private static func push(_ f: Double, from a: Double, to b: Double, density: Double, _ p: MachinePipe, _ h: Double) -> Double {
    // What it loses by its own speed is taken as it is after the step, so that it cannot turn the flow round.
    let next = f + h * p.area / p.length * (a - b)
    return next / (1 + h * p.loss * abs(f) / (2 * density * p.area * p.length))
  }

  /// Moves one cylinder's gas on: flow through throttle and valves, the burn, and heat to the walls.
  private func burn(_ i: Int, _ h: Double) {
    let g = state + oGas + i * CylinderPlan.stateSize, c = gases[i], spec = c.spec, tune = spec.tuning, rod = rods[c.rod]
    let crank = bodies[rod.crank].freedom, q = state[crank], w = state[oU + crank]
    let v1 = volume(c, rod, q), p = g[7], t = g[14], inlet = Self.airGas * Self.airTemperature
    var filled = 0.0, heat = 0.0, fresh = 0.0
    let part = g[2] / g[0]
    let several = Double(spec.valves)
    var plenum = g[3] * inlet / c.before
    if let valve = spec.intake {
      let area = tune.discharge * min(.pi * spec.intakeSeat * max(0, position[valve]) * several, c.intakeMost)
      if area > 0 {
        if plenum > p {
          let f = min(Self.flow(plenum, Self.airTemperature, p, area) * h, g[3] * 0.2)
          let clean = f * g[23] / g[3]
          filled += f
          fresh += clean
          heat += f * Self.enthalpy(Self.airTemperature)
          g[3] -= f
          g[23] -= clean
        } else {
          let f = min(Self.flow(p, t, plenum, area) * h, g[0] * 0.2)
          filled -= f
          fresh -= f * part
          heat -= f * Self.enthalpy(t)
          g[3] += f
          g[23] += f * part
        }
      }
    }
    if let valve = spec.exhaust {
      let area = tune.discharge * min(.pi * spec.exhaustSeat * max(0, position[valve]) * several, c.exhaustMost)
      if area > 0 {
        let piped = c.behind > 0, hot = piped ? Self.temperature(g[21] / g[20]) : Self.exhaustTemperature
        let back = piped ? g[20] * Self.airGas * hot / c.behind : Self.airPressure + tune.silencer * 1e5 * g[16] * g[16]
        var out = 0.0
        if p > back {
          out = min(Self.flow(p, t, back, area) * h, g[0] * 0.2)
          filled -= out
          fresh -= out * part
          heat -= out * Self.enthalpy(t)
          spent += AfterBurn.Spent(out, out * part, out * t, t > AfterBurn.lights ? out : 0)
          if piped {
            g[20] += out
            g[21] += out * Self.enthalpy(t)
          }
        } else {
          let f = min(Self.flow(back, hot, p, area) * h, g[0] * 0.2, piped ? g[20] * 0.2 : .infinity)
          filled += f
          heat += f * Self.enthalpy(hot)
          if piped {
            g[20] -= f
            g[21] -= f * Self.enthalpy(hot)
          }
        }
        g[16] += (out / h * 1000 - g[16]) * min(1, h / 0.004)
      } else { g[16] -= g[16] * min(1, h / 0.004) }
    }
    if tune.leak > 0, p > Self.airPressure {
      let out = min(Self.flow(p, t, Self.airPressure, tune.leak) * h, g[0] * 0.2)
      filled -= out
      fresh -= out * part
      heat -= out * Self.enthalpy(t)
    }
    plenum = g[3] * inlet / c.before
    let open = spec.throttle.map { min(1, max(0, acting[$0])) } ?? 1
    let throat = c.throatArea * (spec.idle + (1 - spec.idle) * (1 - cos(open * .pi / 2))) * tune.discharge
    if spec.runner == nil, plenum < Self.airPressure {
      let f = min(Self.flow(Self.airPressure, Self.airTemperature, plenum, throat) * h, (1 - plenum / Self.airPressure) * Self.airPressure * spec.plenum / inlet)
      g[3] += f
      g[23] += f
    }

    // The spark, once every two turns, and the burn that follows it.
    let rpm = abs(w) * 60 / (2 * .pi)
    var released = 0.0
    var angle = (q - rod.topAngle) * 180 / .pi + spec.phase
    let advance = tune.sparkIdle + tune.sparkMore * min(1, max(0, (rpm - tune.sparkFrom) / (tune.sparkFull - tune.sparkFrom)))
    if g[5] >= 0 {
      let done = angle - g[8]
      let x = done > 0 ? 1 - exp(-5 * pow(done / g[9], 3)) : 0
      if x > g[5] {
        released = (x - g[5]) * g[4]
        g[5] = x
      }
      if done > g[9] || done < -90 { g[5] = -1 }
    }
    let turns = (angle / 720).rounded()
    angle -= turns * 720
    let was = g[17]
    g[17] = angle
    if g[5] < 0, w > 5, was < -advance, angle >= -advance, angle < 0, was > -200 {
      let lit = spec.ignition.map { acting[$0] > 0.5 } ?? true, share = g[2] / g[0]
      if lit, rpm < tune.limit, p > 1.5e5, share > 0.4 {
        let full = Self.airPressure * (c.displaced + c.clearance) / inlet
        g[4] = g[2] / (tune.mixture + 1) * Self.fuelHeat * tune.efficiency * min(1, tune.mixture / 14.7)
        g[5] = 0
        g[8] = turns * 720 - advance
        g[9] = tune.burn + tune.burnThin * max(0, 1 - g[0] / full) + 40 * max(0, 1 - share - 0.08)
        g[2] = 0
        fresh = 0
      }
    }
    let speed = 2 * rod.stroke * rpm / 60
    let gas = 2.28 * speed + 1 + (g[5] >= 0 ? 0.00324 * max(0, t - 500) * speed * 0.5 + 2 : 0)
    let film = c.heatSize * pow(p / 1000, 0.8) * pow(t, -0.55) * pow(gas, 0.8)
    let wall = film * (2 * c.area + 4 * (v1 - c.clearance) / spec.bore) * (t - g[18]) * h
    if g[5] >= 0 { g[18] += (tune.wall - g[18]) * min(1, h / tune.warming) }
    let work = g[15] * (v1 - g[6])
    g[0] = max(1e-9, g[0] + filled)
    g[2] = min(g[0], max(0, g[2] + fresh))
    g[1] = max(g[0] * Self.energy(150), g[1] + released - wall - work + heat)
    g[14] = Self.temperature(g[1] / g[0])
    g[6] = v1
    g[7] = g[0] * Self.airGas * g[14] / v1
    let e = energies + i * 5
    e[0] += released
    e[1] += wall
    e[2] += work
    e[3] -= heat
    e[4] = max(e[4], g[7])
  }

  // MARK: Readings

  /// Heat released, heat lost to the walls, work on the piston, heat out through the valves less what came
  /// in, in joules since the last call, and the highest pressure. Then it starts from nothing again.
  public func takeEnergy(_ cylinder: Int) -> (heat: Double, wall: Double, work: Double, exhaust: Double, peak: Double) {
    let e = energies + cylinder * 5
    defer { for i in 0..<5 { e[i] = 0 } }
    return (e[0], e[1], e[2], e[3], e[4])
  }
  /// The energy the gas holds, in joules.
  public func gasEnergy(_ cylinder: Int) -> Double { state[oGas + cylinder * CylinderPlan.stateSize + 1] }

  /// What a machine is doing, as one state has it.
  public func read() -> MachineReading {
    kinematics()
    let u = state + oU
    var forces = [Double](repeating: 0, count: model.couplings.count)
    for r in 0..<nr where rows[r].coupling >= 0 { forces[rows[r].coupling] = state[oF + r] }
    return MachineReading(
      time: state[oTime],
      positions: (0..<nb).map { position[$0] }, speeds: (0..<nb).map { u[bodies[$0].freedom] * ratio[$0] },
      forces: forces, gear: dogCount > 0 ? gearIn() : nil, road: roadCount > 0 ? u[roads[0].freedom] * roads[0].road.reach : nil, ridden: plan.rider.map { Ride.worked($0, state + oRide) } ?? [:],
      base: moving
        ? MachinePlacement(
          position: V3(state[oBase], state[oBase + 1], state[oBase + 2]),
          turn: simd_quatd(ix: state[oBase + 3], iy: state[oBase + 4], iz: state[oBase + 5], r: state[oBase + 6])) : nil,
      cylinders: (0..<plan.cylinders.count).map {
        let g = state + oGas + $0 * CylinderPlan.stateSize
        return .init(
          pressure: g[7], temperature: g[14], burning: g[5] >= 0 && g[5] < 0.99, intake: g[3] * Self.airGas * Self.airTemperature / gases[$0].before,
          mass: g[0])
      })
  }
  /// How fast the base moves, along its own axes.
  public var baseSpeed: SIMD3<Double> { moving ? [state[oU + n], state[oU + n + 1], state[oU + n + 2]] : .zero }
  /// The energy of motion, in joules.
  public var motionEnergy: Double {
    let u = state + oU
    for i in 0..<m { half[i] = u[i] }
    kinematics()
    assemble(0)
    var sum = 0.0
    for i in 0..<m { for j in 0...i { sum += mass[i * stride + j] * u[i] * u[j] * (i == j ? 0.5 : 1) } }
    return sum
  }
}

public struct MachinePlacement: Equatable, Sendable {
  public var position: SIMD3<Double>
  public var turn: simd_quatd
}
public struct MachineReading: Equatable, Sendable {
  public struct Cylinder: Equatable, Sendable {
    public var pressure, temperature: Double
    public var burning: Bool
    /// The pressure between throttle and valve.
    public var intake: Double
    public var mass: Double
  }
  public var time: Double
  /// By body, in radians and metres.
  public var positions, speeds: [Double]
  /// By coupling: the force along its line, or the torque.
  public var forces: [Double]
  /// The number of the gear that is in, 0 for none, or nil without dogs.
  public var gear: Int?
  /// Metres a second on the road, forwards when its joint turns that way.
  public var road: Double?
  /// The controls that a rider works, as they have them: by control. Empty while they do not ride.
  public var ridden: [Int: Double] = [:]
  public var base: MachinePlacement?
  /// What a chassis does. Then `base` is its frame's place, and `housing` how far a housing on mounts in it has moved there.
  public var vehicle: MachineVehicle?
  public var housing: MachinePlacement?
  /// Where the things are that lie about around a vehicle, by their place in the model's world.
  public var loose: [MachinePlacement] = []
  /// How its driver gets on, while they drive.
  public var drive: MachineDrive?
  public var cylinders: [Cylinder]
}
