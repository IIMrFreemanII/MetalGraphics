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
  let oU, oA, oF, oS, oBase, oGas, oTime: Int
  let state: UnsafeMutablePointer<Double>
  let bodies: UnsafeMutablePointer<BodyPlan>
  let rows: UnsafeMutablePointer<RowPlan>
  let rods: UnsafeMutablePointer<RodPlan>
  let gases: UnsafeMutablePointer<CylinderPlan>
  let follows, columnParent, columnFreedom, envelope: UnsafeMutablePointer<Int>
  // What each step works out: joints, bodies, masses, rows.
  let controls, position, ratio, curve: UnsafeMutablePointer<Double>
  let frames: UnsafeMutablePointer<M3>
  let origins, spin, flow, turnRate, pull, columnSpin, columnFlow: UnsafeMutablePointer<V3>
  let fixedMass, mass, lower, load, half, fixed, y, gather, factor: UnsafeMutablePointer<Double>
  let jacobian, gap, soft, given, push, speedOf, aim: UnsafeMutablePointer<Double>
  let active: UnsafeMutablePointer<Int>
  let fixedStep, right, pending, energies: UnsafeMutablePointer<Double>
  let meshes: UnsafeMutablePointer<(radius: Double, pitch: Double, friction: Double)>
  /// For each mesh the stiffness, then the arm of the friction on the first gear, then on the second.
  let meshTables: UnsafeMutablePointer<Double>
  let cams: UnsafeMutablePointer<CamLift>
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
  /// Steps taken since `init`, and how many of them had contacts that did not settle.
  public private(set) var steps = 0, unsettled = 0

  public init(_ model: MachineModel) throws {
    self.model = model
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
    oTime = oGas + plan.cylinders.count * CylinderPlan.stateSize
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
    controls = doubles(model.controls.count)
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
    soft = doubles(nr)
    given = doubles(nr)
    push = doubles(nr)
    speedOf = doubles(nr)
    aim = doubles(nr)
    active = .allocate(capacity: max(1, nr))
    active.initialize(repeating: 0, count: max(1, nr))

    fixedStep = doubles(stride)
    right = doubles(nr)
    pending = doubles(nr)
    for i in 0..<nr { pending[i] = .infinity }
    energies = doubles(plan.cylinders.count * 5)
    meshes = copy(plan.meshes.map { ($0.radius, $0.pitch, $0.friction) })
    meshTables = copy(plan.meshes.flatMap { $0.stiffness + $0.first + $0.second })
    cams = copy(plan.cams)
    levers = copy(plan.levers)

    // Rows of the mass matrix start where their first shared freedom is.
    var first = Array(0..<m)
    for b in plan.bodies {
      let list = plan.columnFreedom[b.columns..<(b.columns + b.columnCount)]
      if let low = list.min() { for f in list { first[f] = min(first[f], low) } }
    }
    for i in n..<max(n, m) { first[i] = 0 }
    envelope = copy(first)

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
    try prepareRows()
  }

  deinit {
    for p in [state, controls, position, ratio, curve, fixedMass, mass, lower, load, half, fixed, y, gather, factor, jacobian, gap, soft, given, push, speedOf, aim, fixedStep, right, pending, energies, meshTables] { p.deallocate() }
    for p in [origins, spin, flow, turnRate, pull, columnSpin, columnFlow] { p.deallocate() }
    for p in [follows, columnParent, columnFreedom, envelope, active] { p.deallocate() }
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
    for (i, c) in model.controls.enumerated() { controls[i] = c.value }
    for f in 0..<n { state[f] = model.bodies[plan.freedomBody[f]].position }
    if moving {
      state[oBase + 6] = 1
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
      guard tick < ticks / 3 else { continue }
      for f in 0..<n {
        let speed = model.bodies[plan.freedomBody[f]].speed
        if state[oU + f] * speed < speed * speed { state[oU + f] = speed }
      }
    }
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
    for i in 0..<3 {
      state[oBase + i] = x[i]
      state[oBase + 3 + i] = turn.imag[i]
    }
    state[oBase + 6] = turn.real
  }

  /// The softness of the rows: how stiff each is against the masses it moves.
  private func prepareRows() throws {
    linkRows(0)
    for r in 0..<nr {
      var a = 0.0
      for (body, side) in [(rows[r].first, 0), (rows[r].second, 1)] where body >= 0 {
        let f = bodies[body].freedom, j = jacobian[r * 2 + side]
        a += j * j / mass[f * stride + f]
      }
      // A cam or lever may stand still where it starts; take its follower alone.
      guard rows[r].k > 0, a > 0 else { continue }
      switch rows[r].kind {
      case .backlash: rows[r].c = 2 * plan.meshes[rows[r].source].damping * (rows[r].k / a).squareRoot()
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
  public func setControl(_ i: Int, _ value: Double) { controls[i] = value }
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
    return h
  }

  /// Runs for a time, in equal steps chosen by the speed at its start. A `part` of 0.4 does the first 40% of
  /// the same steps, and the last of them in part.
  public func advance(_ seconds: Double, part: Double = 1) {
    guard seconds > 0, part > 0 else { return }
    let count = max(1, Int((seconds / step).rounded(.up)))
    let h = seconds / Double(count), whole = part >= 1 ? Double(count) : part * Double(count)
    for _ in 0..<Int(whole) { substep(h) }
    let rest = whole - whole.rounded(.down)
    if rest > 1e-9 { substep(h * rest) }
  }

  /// One step: half a step on at the speed it has, the forces and masses there, then the rest at the new speed.
  private func substep(_ h: Double) {
    let u = state + oU, last = state + oA
    for i in 0..<m { half[i] = u[i] + h / 2 * last[i] }
    for i in 0..<n { state[i] += h / 2 * u[i] }
    if moving { moveBase(h / 2) }
    kinematics()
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
    for r in 0..<nr { state[oF + r] = push[r] / rows[r].theta / h }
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
    var baseSpin = V3.zero, baseFlow = V3.zero, down = model.gravity
    var mAll = 0.0, mc = V3.zero, about = M3(0), force = V3.zero, moment = V3.zero
    if moving {
      let p = state + oBase
      baseFlow = V3(half[n], half[n + 1], half[n + 2])
      baseSpin = V3(half[n + 3], half[n + 4], half[n + 5])
      down = simd_quatd(ix: p[3], iy: p[4], iz: p[5], r: p[6]).inverse.act(down)
      // The housing with its rotors, and the gyroscopic pull of their spin.
      mAll = baseMass
      mc = baseCenter * baseMass
      about = baseInertia + (M3(diagonal: V3(repeating: simd_dot(baseCenter, baseCenter))) - M3(baseCenter * baseCenter.x, baseCenter * baseCenter.y, baseCenter * baseCenter.z)) * baseMass
      var held = baseInertia * baseSpin
      for r in 0..<rotorCount { held += rotors[r].spin * half[rotors[r].freedom] }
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
      let F = (a + simd_cross(al, c) + simd_cross(w, vc) - down) * body.mass
      let N = inertia * al + simd_cross(w, inertia * w)
      for k in 0..<body.columnCount {
        let fk = columnFreedom[base + k], cw = columnSpin[base + k], cv = columnFlow[base + k] + simd_cross(cw, c)
        let p = cv * body.mass, l = inertia * cw
        load[fk] -= simd_dot(cv, F) + simd_dot(cw, N)
        for j in 0...k {
          let fj = columnFreedom[base + j], ow = columnSpin[base + j], ov = columnFlow[base + j] + simd_cross(ow, c)
          mass[max(fk, fj) * stride + min(fk, fj)] += simd_dot(ov, p) + simd_dot(ow, l)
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
    // Springs, drag and motors.
    for i in 0..<springCount {
      let s = springs[i], b = s.body, f = bodies[b].freedom
      load[f] -= (s.preload + s.rate * position[b] + s.damping * half[f] * ratio[b]) * ratio[b]
    }
    for i in 0..<motorCount {
      let s = motors[i], b = s.body, f = bodies[b].freedom
      let on = s.control < 0 ? 1 : controls[s.control]
      load[f] += s.torque * on * max(0, 1 - max(0, half[f] * ratio[b] / s.speed)) * ratio[b]
    }
    // The teeth slide on each other with the force the last step found.
    for r in 0..<nr where rows[r].kind == .backlash { rub(r, h) }
    for i in 0..<plan.cylinders.count where h > 0 {
      let g = gases[i], rod = rods[g.rod], f = bodies[rod.crank].freedom
      load[f] -= pressure(i) * g.area * rod.side * ratio[rod.piston]
    }
    if moving {
      let q = simd_quatd(ix: state[oBase + 3], iy: state[oBase + 4], iz: state[oBase + 5], r: state[oBase + 6])
      let x = V3(state[oBase], state[oBase + 1], state[oBase + 2])
      for i in 0..<mountCount {
        let k = mounts[i], arm = q.act(k.place)
        let speed = q.act(baseFlow + simd_cross(baseSpin, k.place))
        let f = q.inverse.act(-(k.stiffness * (x + arm - k.place) + k.damping * speed))
        force -= f
        moment -= simd_cross(k.place, f)
      }
      // A brake on the ground holds the shaft but not the housing.
      for r in 0..<nr where rows[r].grounded {
        let b = bodies[rows[r].first]
        moment -= (b.parent < 0 ? b.rest : frames[b.parent] * b.rest) * b.axis * (state[oF + r] * rows[r].ja)
      }
      for i in 0..<3 {
        load[n + i] = -force[i]
        load[n + 3 + i] = -moment[i]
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
  @inline(__always) private func solveLower(_ x: UnsafeMutablePointer<Double>, from low: Int = 0) {
    for i in low..<m {
      let l = lower + i * stride, start = max(low, envelope[i])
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
    let u = state + oU
    for r in 0..<nr {
      let row = rows[r], a = row.first, b = row.second
      var ja = row.ja, jb = row.jb, g = row.offset
      switch row.kind {
      case .contact where b >= 0:
        // A follower on its cam, or a slide pushed by a lever.
        if row.onCam {
          let v = cams[row.source].value(position[b])
          g = position[a] - v.lift
          jb = -v.slope
        } else {
          let v = levers[row.source], t = position[b] + v.angle
          g = position[a] - v.arm * (sin(t) - sin(v.angle)) + v.lash
          jb = -v.arm * cos(t)
        }
      default:
        g += ja * position[a]
        if b >= 0 { g += jb * position[b] }
      }
      ja *= ratio[a]
      let fa = bodies[a].freedom
      var before = ja * u[fa]
      if b >= 0 {
        jb *= ratio[b]
        before += jb * u[bodies[b].freedom]
      }
      jacobian[r * 2] = ja
      jacobian[r * 2 + 1] = jb
      gap[r] = g - h / 2 * before
    }
  }

  /// Finds the impulses that make every contact push or stand off, and every brake hold or slip.
  private func solveRows(_ h: Double) {
    guard nr > 0 else { return }
    let mark = state + oS
    for r in 0..<nr {
      let v = y + r * stride, row = rows[r]
      for i in 0..<m { v[i] = 0 }
      let fa = bodies[row.first].freedom
      var low = fa, speed = jacobian[r * 2] * half[fa]
      v[fa] = jacobian[r * 2]
      if row.second >= 0 {
        let fb = bodies[row.second].freedom
        v[fb] += jacobian[r * 2 + 1]
        speed += jacobian[r * 2 + 1] * half[fb]
        low = min(fa, fb)
      }
      solveLower(v, from: low)
      speedOf[r] = speed
      var k = row.k
      soft[r] = 0
      aim[r] = 0
      switch row.kind {
      case .limited:
        var limit = row.limit
        if row.source >= 0 { limit = friction(row.source) } else if row.gain != 0 {
          aim[r] = controls[row.control] * row.gain
        } else if row.control >= 0 { limit *= max(0, controls[row.control]) }
        given[r] = limit * h
        if limit <= 0 { mark[r] = 2 } else if mark[r] == 2 { mark[r] = 0 }
      case .freewheel: break
      default:
        if row.kind == .backlash {
          let mesh = meshes[row.source]
          k *= share(row.source, (state[oF + r] < 0 ? 1 : -1) * state[fa] * mesh.radius / mesh.pitch)
        }
        let hard = row.theta * h * k + row.c
        soft[r] = 1 / (row.theta * h * hard)
        // What the spring asks for with its gap as it is.
        given[r] = k / hard
      }
    }
    for i in 0..<nr {
      for j in 0...i {
        let v = dot(y + i * stride, y + j * stride, m)
        gather[i * nr + j] = v
        gather[j * nr + i] = v
      }
    }
    // Contacts that would close on their own start closed.
    for r in 0..<nr {
      switch rows[r].kind {
      case .contact: if mark[r] == 0, given[r] * gap[r] + speedOf[r] < 0 { mark[r] = 1 }
      case .freewheel: if mark[r] == 0, speedOf[r] < 0 { mark[r] = 1 }
      case .backlash: 
        if mark[r] == 0 {
          if given[r] * (gap[r] - rows[r].half) + speedOf[r] > 0 { mark[r] = 1 } else if given[r] * (gap[r] + rows[r].half) + speedOf[r] < 0 { mark[r] = -1 }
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

  /// The rows in use, solved together. Those that slip push with what they have.
  private func solveActive(_ mark: UnsafeMutablePointer<Double>) {
    var count = 0
    for r in 0..<nr {
      push[r] = 0
      if rows[r].kind == .limited {
        if mark[r] == 0 { active[count] = r; count += 1 } else if mark[r] != 2 { push[r] = mark[r] * given[r] }
      } else if mark[r] != 0 { active[count] = r; count += 1 }
    }
    guard count > 0 else { return }
    let wide = (nr + 3) / 4 * 4
    for i in 0..<count {
      let r = active[i], a = gather + r * nr, l = factor + i * wide
      var b = aim[r] - speedOf[r]
      switch rows[r].kind {
      case .contact, .spring: b -= given[r] * gap[r]
      case .backlash: b -= given[r] * (gap[r] - mark[r] * rows[r].half)
      default: break
      }
      for s in 0..<nr where push[s] != 0 && mark[s] != 0 && rows[s].kind == .limited { b -= a[s] * push[s] }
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
          if given[r] * (gap[r] - row.half) + v > 0 { next = 1 } else if given[r] * (gap[r] + row.half) + v < 0 { next = -1 }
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
  @inline(__always) private func meanSpeed(_ r: Int) -> Double {
    speedOf[r] + dot(gather + r * nr, push, nr)
  }

  /// The softer answer for contacts that keep switching: each in turn, many times over.
  private func relax(_ mark: UnsafeMutablePointer<Double>, _ h: Double) {
    for r in 0..<nr {
      pending[r] = .infinity
      if rows[r].kind == .contact || rows[r].kind == .freewheel { push[r] = max(0, push[r]) }
      if rows[r].kind == .limited { push[r] = min(given[r], max(-given[r], push[r])) }
    }
    for _ in 0..<60 {
      for r in 0..<nr where mark[r] != 2 {
        let row = rows[r], own = gather[r * nr + r] + soft[r], v = meanSpeed(r) + soft[r] * push[r]
        switch row.kind {
        case .limited: push[r] = min(given[r], max(-given[r], push[r] + (aim[r] - v) / own))
        case .contact: push[r] = max(0, push[r] - (v + given[r] * gap[r]) / own)
        case .freewheel: push[r] = max(0, push[r] - v / own)
        case .spring: push[r] -= (v + given[r] * gap[r]) / own
        case .backlash:
          let low = push[r] - (v + given[r] * (gap[r] - row.half)) / own, high = push[r] - (v + given[r] * (gap[r] + row.half)) / own
          push[r] = low < 0 ? low : (high > 0 ? high : 0)
        }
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

  static let airGas = 287.0, airTemperature = 300.0, airPressure = 1e5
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
    g[3] = Self.airPressure * plan.spec.plenum / (Self.airGas * Self.airTemperature)
    g[5] = -1
    g[6] = volume
    g[7] = Self.airPressure
    g[14] = Self.airTemperature
    let angle = (state[bodies[rod.crank].freedom] - rod.topAngle) * 180 / .pi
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

  /// Moves one cylinder's gas on: flow through throttle and valves, the burn, and heat to the walls.
  private func burn(_ i: Int, _ h: Double) {
    let g = state + oGas + i * CylinderPlan.stateSize, c = gases[i], spec = c.spec, tune = spec.tuning, rod = rods[c.rod]
    let crank = bodies[rod.crank].freedom, q = state[crank], w = state[oU + crank]
    let v1 = volume(c, rod, q), p = g[7], t = g[14], inlet = Self.airGas * Self.airTemperature
    var filled = 0.0, heat = 0.0, fresh = 0.0
    let part = g[2] / g[0]
    var plenum = g[3] * inlet / spec.plenum
    if let valve = spec.intake {
      let area = tune.discharge * min(.pi * spec.intakeSeat * max(0, position[valve]), c.intakeMost)
      if area > 0 {
        if plenum > p {
          let f = min(Self.flow(plenum, Self.airTemperature, p, area) * h, g[3] * 0.2)
          filled += f
          fresh += f
          heat += f * Self.enthalpy(Self.airTemperature)
          g[3] -= f
        } else {
          let f = min(Self.flow(p, t, plenum, area) * h, g[0] * 0.2)
          filled -= f
          fresh -= f * part
          heat -= f * Self.enthalpy(t)
          g[3] += f
        }
      }
    }
    if let valve = spec.exhaust {
      let area = tune.discharge * min(.pi * spec.exhaustSeat * max(0, position[valve]), c.exhaustMost)
      if area > 0 {
        let back = Self.airPressure + tune.silencer * 1e5 * g[16] * g[16]
        var out = 0.0
        if p > back {
          out = min(Self.flow(p, t, back, area) * h, g[0] * 0.2)
          filled -= out
          fresh -= out * part
          heat -= out * Self.enthalpy(t)
        } else {
          let f = min(Self.flow(back, 700, p, area) * h, g[0] * 0.2)
          filled += f
          heat += f * Self.enthalpy(700)
        }
        g[16] += (out / h * 1000 - g[16]) * min(1, h / 0.004)
      } else { g[16] -= g[16] * min(1, h / 0.004) }
    }
    plenum = g[3] * inlet / spec.plenum
    let open = spec.throttle.map { min(1, max(0, controls[$0])) } ?? 1
    let throat = c.throatArea * (spec.idle + (1 - spec.idle) * (1 - cos(open * .pi / 2))) * tune.discharge
    if plenum < Self.airPressure {
      g[3] += min(Self.flow(Self.airPressure, Self.airTemperature, plenum, throat) * h, (1 - plenum / Self.airPressure) * Self.airPressure * spec.plenum / inlet)
    }

    // The spark, once every two turns, and the burn that follows it.
    let rpm = abs(w) * 60 / (2 * .pi)
    var released = 0.0
    var angle = (q - rod.topAngle) * 180 / .pi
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
      let lit = spec.ignition.map { controls[$0] > 0.5 } ?? true, share = g[2] / g[0]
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
    for r in 0..<nr { forces[rows[r].coupling] = state[oF + r] }
    return MachineReading(
      time: state[oTime],
      positions: (0..<nb).map { position[$0] }, speeds: (0..<nb).map { u[bodies[$0].freedom] * ratio[$0] },
      forces: forces,
      base: moving
        ? MachinePlacement(
          position: V3(state[oBase], state[oBase + 1], state[oBase + 2]),
          turn: simd_quatd(ix: state[oBase + 3], iy: state[oBase + 4], iz: state[oBase + 5], r: state[oBase + 6])) : nil,
      cylinders: (0..<plan.cylinders.count).map {
        let g = state + oGas + $0 * CylinderPlan.stateSize
        return .init(
          pressure: g[7], temperature: g[14], burning: g[5] >= 0 && g[5] < 0.99, intake: g[3] * Self.airGas * Self.airTemperature / gases[$0].spec.plenum,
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
  public var base: MachinePlacement?
  public var cylinders: [Cylinder]
}
