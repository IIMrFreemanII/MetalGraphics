import XCTest
import simd

@testable import MetalGraphicsMachines

/// A vehicle's frame on wheels, arms, springs and tyres, against formulas.
final class ChassisSolverTests: XCTestCase {
  private static let radius = 0.289, half = 0.68, base = 2.3, g = 9.81, tick = 1.0 / 120
  private static let names = ["front left", "front right", "rear left", "rear right"]
  /// Controls of the car.
  private static let steer = 0, brake = 1, hill = 2
  private static let rack = 12

  // MARK: The car

  /// Front axle at x = 0, forwards is +x, the left side at -z. Bodies: wheels 0...3, lower arms 4...7, upper arms 8...11,
  /// the rack 12. `parallel` has arms and rod level, parallel and equally long, so that a wheel keeps its angles.
  static func car(parallel: Bool = false, tyre: MachineTyre = MachineTyre(radius: ChassisSolverTests.radius), speed: Double = 0) -> MachineModel {
    var wheels = [MachineBody](), lowers = [MachineBody](), uppers = [MachineBody](), corners = [MachineCorner]()
    for i in 0..<4 {
      let front = i < 2, s: Double = i % 2 == 0 ? -1 : 1, x = front ? 0 : -Self.base, name = Self.names[i]
      let rod = x + (front ? -0.11 : 0.12)
      let low: SIMD3<Double> = [x, 0.17, 0.30 * s], high: SIMD3<Double> = [x, 0.36, (parallel ? 0.30 : 0.36) * s]
      wheels.append(.rotor(name, at: [x, Self.radius, Self.half * s], mass: 20, inertia: 0.75))
      let arm = simd_double3x3(diagonal: [0.02, 0.02, 0.002])
      lowers.append(MachineBody(name + " lower", at: low, axis: [1, 0, 0], mass: 3, center: [0, 0, 0.14 * s], inertia: arm))
      uppers.append(MachineBody(name + " upper", at: high, axis: [1, 0, 0], mass: 2, center: [0, 0, 0.12 * s], inertia: arm))
      let out = (Self.half - 0.10) * s
      corners.append(MachineCorner(
        wheel: i, lower: 4 + i, upper: 8 + i,
        lowerBall: parallel ? [x, 0.17, out] : [x + 0.004, 0.16, (Self.half - 0.07) * s],
        upperBall: parallel ? [x, 0.36, out] : [x - 0.012, 0.40, out],
        rodOuter: parallel ? [rod, 0.22, out] : [rod, 0.215, (Self.half - 0.085) * s],
        rodInner: [rod, 0.22, (parallel ? 0.30 : 0.325) * s], steers: front,
        mass: 12, center: [x, Self.radius, (Self.half - 0.03) * s], inertia: simd_double3x3(diagonal: [0.1, 0.1, 0.1]),
        spring: MachineCoilover(
          top: [x, 0.52, 0.40 * s], bottom: [x, 0.165, (Self.half - 0.16) * s], rate: front ? 42000 : 36000, bump: front ? 3200 : 2800,
          rebound: front ? 3200 : 2800),
        tyre: tyre, brakes: [MachineWheelBrake(front ? 900 : 500, control: Self.brake)]))
    }
    let chassis = MachineChassis(
      mass: 492, center: [-1.20, 0.43, 0], inertia: simd_double3x3(diagonal: [110, 560, 520]), corners: corners,
      bars: [MachineBar(0, 1, rate: 6000), MachineBar(2, 3, rate: 1000)],
      rack: MachineRack(Self.rack, control: Self.steer, travel: 0.06, reach: 0.0075), speed: [speed, 0, 0])
    let slide = MachineBody("rack", slides: true, at: [-0.11, 0.22, 0], axis: [0, 0, 1], mass: 3)
    return MachineModel(
      chassis: chassis, bodies: wheels + lowers + uppers + [slide], couplings: [],
      controls: [MachineControl("steer", 0), MachineControl("brake", 0), MachineControl("hill", 0)])
  }

  private func stiffen(_ model: inout MachineModel, rate: Double, damping: Double) {
    for i in 0..<4 {
      model.chassis!.corners[i].spring.rate = rate
      model.chassis!.corners[i].spring.bump = damping
      model.chassis!.corners[i].spring.rebound = damping
    }
  }

  private func mass(_ m: MachineModel) -> Double {
    m.chassis!.mass + m.chassis!.corners.reduce(0) { $0 + $1.mass } + m.bodies.reduce(0) { $0 + $1.mass }
  }

  /// The centre of mass of all of it, as drawn.
  private func centre(_ m: MachineModel) -> SIMD3<Double> {
    var sum = m.chassis!.mass * m.chassis!.center
    for c in m.chassis!.corners { sum += c.mass * c.center }
    for b in m.bodies { sum += b.mass * (b.place + b.center) }
    return sum / mass(m)
  }

  private func group(_ model: MachineModel, running: Bool) throws -> MachineGroup {
    let g = try MachineGroup(model)
    g.reset(running: running)
    return g
  }

  /// Ticks of 1/120 s. `each` gets the time since this call began.
  private func run(_ g: MachineGroup, _ seconds: Double, _ each: (Double) -> Void = { _ in }) {
    let start = g.time
    for _ in 0..<Int((seconds / Self.tick).rounded()) {
      g.advance(Self.tick)
      each(g.time - start)
    }
  }

  private func vehicle(_ g: MachineGroup) -> MachineVehicle { g.read().vehicle! }
  private func place(_ g: MachineGroup) -> MachinePlacement { g.read().base! }
  private func loads(_ g: MachineGroup) -> [Double] { vehicle(g).corners.map(\.load) }

  /// A closed box with its faces outwards.
  private func box(_ name: String, _ a: SIMD3<Double>, _ b: SIMD3<Double>, grip: Double = 1) -> MachineGround {
    let corners = (0..<8).map { SIMD3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z) }
    let quads: [[UInt32]] = [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4], [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]]
    return MachineGround(name, corners: corners, indices: quads.flatMap { [$0[0], $0[1], $0[2], $0[0], $0[2], $0[3]] }, grip: grip)
  }

  /// A half sine across the road, closed just under the level ground.
  private func ridge(at x: Double, long: Double, high: Double) -> MachineGround {
    let n = 24
    var side: [SIMD2<Double>] = [[x, -0.01], [x + long, -0.01]]
    for i in 0...n {
      let s = 1 - Double(i) / Double(n)
      side.append([x + long * s, high * sin(.pi * s)])
    }
    let count = UInt32(side.count)
    let corners = [-3.0, 3.0].flatMap { z in side.map { SIMD3($0.x, $0.y, z) } }
    var indices = [UInt32]()
    for i in 0..<count {
      let j = (i + 1) % count
      indices += [i, j, j + count, i, j + count, i + count]
    }
    for i in 1..<(count - 1) { indices += [count, count + i, count + i + 1, 0, i + 1, i] }
    return MachineGround("ridge", corners: corners, indices: indices)
  }

  // MARK: Standing

  func testStandingCarriesItsWeightByTheMoments() throws {
    let model = Self.car(), g = try group(model, running: false)
    run(g, 0.5)
    let start = place(g)
    run(g, 2.5)
    let end = place(g), n = loads(g), weight = mass(model) * Self.g
    let total = n.reduce(0, +), front = (n[0] + n[1]) / total
    let expected = (centre(model).x + Self.base) / Self.base
    XCTAssertEqual(total, weight, accuracy: 0.001 * weight)
    XCTAssertEqual(n[0] + n[2], n[1] + n[3], accuracy: 0.001 * weight / 2)
    XCTAssertEqual(front, expected, accuracy: 0.005 * expected)
    XCTAssertLessThan(simd_length(end.position - start.position), 1e-5, "drift")
    XCTAssertLessThan(2 * simd_length((start.turn.inverse * end.turn).imag), 1e-5, "turn")
  }

  func testItHoldsOnAHillWithTheBrakesOn() throws {
    var model = Self.car()
    let angle = atan(0.2)
    var road = box("hill", [-10, -0.299, -5], [90, 0.001, 5])
    road.control = Self.hill
    road.place = [-10, 0.001, 0]
    road.axis = [0, 0, 1]
    road.gain = angle
    road.quick = 0.05
    model.chassis!.ground = [road]
    let g = try group(model, running: false)
    g.setControl(Self.brake, 1)
    run(g, 1)
    g.setControl(Self.hill, 1)
    while vehicle(g).ground[0] < 1 - 1e-9, g.time < 30 { run(g, 0.1) }
    XCTAssertEqual(vehicle(g).ground[0], 1, accuracy: 1e-9)
    run(g, 2)
    let start = place(g)
    run(g, 20)
    let end = place(g), v = vehicle(g), n = loads(g).reduce(0, +), weight = mass(model) * Self.g
    let ahead = end.turn.act([1, 0, 0]), tilt = asin(ahead.y)
    // The weight moves back on a slope, so the frame leans against the road: the rear wheels come up in it and the front
    // ones go down, and the rear tyres give more.
    let lifts = v.corners.map(\.lift), each = loads(g)
    let squat = (lifts[2] + lifts[3] - lifts[0] - lifts[1]) / 2 / Self.base
    let give = (each[2] + each[3] - each[0] - each[1]) / 2 / 190_000 / Self.base
    XCTAssertLessThan(simd_length(end.position - start.position), 1e-3, "it creeps")
    XCTAssertEqual(tilt - squat - give, angle, accuracy: 0.3 * .pi / 180)
    XCTAssertEqual(n, weight * cos(angle), accuracy: 0.005 * weight * cos(angle))
  }

  /// Drawn level with a slope already up under it, or a plank under one side, it starts on them and stays.
  func testItStartsStandingOnTheGroundUnderIt() throws {
    let angle = atan(0.2)
    var road = box("hill", [-10, -0.299, -5], [90, 0.001, 5])
    (road.control, road.place, road.axis, road.gain, road.quick) = (Self.hill, [-10, 0.001, 0], [0, 0, 1], angle, 0.05)
    var model = Self.car(), flat = [Double]()
    flat = loads(try group(model, running: false))
    model.chassis!.ground = [road]
    model.controls[Self.hill].value = 1
    let g = try group(model, running: false)
    g.setControl(Self.brake, 1)
    let start = place(g)
    XCTAssertEqual(asin(start.turn.act([1, 0, 0]).y), angle, accuracy: 1e-4)
    var most = 0.0
    run(g, 2) { _ in most = max(most, self.loads(g).max()!) }
    XCTAssertLessThan(most, 1.35 * flat.max()!, "it is thrown up")
    XCTAssertLessThan(simd_length(place(g).position - start.position), 0.02)
    XCTAssertEqual(loads(g).reduce(0, +), mass(model) * Self.g * cos(angle), accuracy: 0.005 * mass(model) * Self.g)

    // A plank 60 mm high under the left wheels.
    model = Self.car()
    model.chassis!.ground = [box("plank", [-3, -0.05, -1], [1, 0.06, -0.3])]
    let p = try group(model, running: false)
    XCTAssertEqual(abs(asin(place(p).turn.act([0, 0, 1]).y)), atan(0.06 / (2 * Self.half)), accuracy: 0.002)
    most = 0
    run(p, 2) { _ in most = max(most, self.loads(p).max()!) }
    XCTAssertLessThan(most, 1.35 * flat.max()!)
  }

  // MARK: Braking and coasting

  /// Drag, rolling resistance and load sensitivity off.
  private func plain(fade: Double = 6) -> MachineTyre {
    MachineTyre(radius: Self.radius, fade: fade, less: 0, rolling: 0)
  }

  func testLockedWheelsStopByTheirSlidingGrip() throws {
    let v = 100 / 3.6, g = try group(Self.car(tyre: plain(fade: 0.5), speed: v), running: true)
    g.setControl(Self.brake, 8)
    let from = place(g).position.x
    var locked = false
    while vehicle(g).speed.x > 0.02, g.time < 8 {
      g.advance(Self.tick)
      if !locked, g.time > 0.2 {
        locked = true
        for i in 0..<4 { XCTAssertLessThan(abs(g.read().speeds[i]), 0.5, Self.names[i] + " turns") }
      }
    }
    let way = place(g).position.x - from, expected = v * v / (2 * 0.8 * Self.g)
    XCTAssertEqual(way, expected, accuracy: 0.02 * expected)
  }

  func testWeakBrakesSlowItByTheirTorque() throws {
    let model = Self.car(tyre: plain(), speed: 30), g = try group(model, running: true)
    g.setControl(Self.brake, 0.2)
    run(g, 0.5)
    let a = vehicle(g).speed.x
    run(g, 2)
    let slowing = (a - vehicle(g).speed.x) / 2
    let torque = 0.2 * 2 * (900.0 + 500), r = Self.radius
    let heavy = mass(model) + 4 * 0.75 / (r * r)
    let expected = torque / r / heavy
    XCTAssertEqual(slowing, expected, accuracy: 0.02 * expected)
  }

  func testCoastingSlowsByTheDrag() throws {
    var model = Self.car(tyre: plain(), speed: 40)
    model.chassis!.drag = 0.75
    let g = try group(model, running: true)
    let heavy = mass(model) + 4 * 0.75 / (Self.radius * Self.radius)
    run(g, 5)
    let expected = 40 / (1 + 40 * 0.5 * 1.2 * 0.75 * 5 / heavy), v = vehicle(g).speed.x
    XCTAssertEqual(v, expected, accuracy: 0.005 * expected)
  }

  // MARK: Cornering

  /// The yaw rate for each radian of the front wheels, as a part of `v / L`, after a ramp to a steady turn of about 0.1 g.
  private func gain(speed: Double, trail: Double) throws -> Double {
    var tyre = plain()
    tyre.trail = trail
    var model = Self.car(parallel: true, tyre: tyre, speed: speed)
    stiffen(&model, rate: 2e6, damping: 2e4)
    let g = try group(model, running: true)
    let control = 0.981 * Self.base / (speed * speed) * 0.11 / 0.06
    var sum = 0.0, count = 0.0
    for i in 0..<960 {
      g.setControl(Self.steer, control * min(1, Double(i) * Self.tick / 2))
      g.advance(Self.tick)
      guard i >= 840 else { continue }
      let v = vehicle(g)
      let angle = v.corners[0..<2].reduce(0) {
        let ahead = $1.upright.turn.act([1, 0, 0])
        return $0 + atan2(-ahead.z, ahead.x) / 2
      }
      sum += v.turning.y / (v.speed.x * angle / Self.base)
      count += 1
    }
    return sum / count
  }

  func testAnEvenCarTurnsByItsWheelbase() throws {
    for speed in [10.0, 20, 30] {
      let part = try gain(speed: speed, trail: 0)
      XCTAssertEqual(part, 1, accuracy: 0.01, "\(speed) m/s")
    }
  }

  /// Each tyre's force acts `t = a/3` behind its middle, `a = √(2Rδ - δ²)` being half the length it lies flat. The moments
  /// about the centre of mass, p behind the front axle and q before the rear one, give the forces `F_f ∝ (q + t)` and
  /// `F_r ∝ (p - t)`, while the slips `F / (C · load)` are taken at the wheels, with loads `∝ q` and `∝ p`. Their
  /// difference adds `a_y · t L / (g C p q)` to the steering angle, so that the yaw rate is `v δ / L` over
  /// `1 + v² t / (g C p q)`.
  func testTheTyresTrailMakesItUndersteer() throws {
    let model = Self.car(parallel: true), p = -centre(model).x, q = Self.base - p, weight = mass(model) * Self.g
    let lying = weight / 4 / 190_000
    let t = (2 * Self.radius * lying - lying * lying).squareRoot() / 3
    for speed in [10.0, 20, 30] {
      let with = try gain(speed: speed, trail: 1), without = try gain(speed: speed, trail: 0)
      let extra = speed * speed * t / (Self.g * 16 * p * q), expected = 1 / (1 + extra)
      XCTAssertEqual(with, expected, accuracy: 0.03 * expected, "\(speed) m/s")
      if speed > 15 { XCTAssertEqual(without / with - 1, extra, accuracy: 0.03 * extra, "the extra term at \(speed) m/s") }
    }
  }

  /// It tips when the weight and the pull sideways meet the ground under the outer wheels. Until then the outer tyres have
  /// gone in by twice what they stand in by, δ, and the inner ones not at all, so it has rolled by `φ = 2δ / track` and its
  /// centre, h up, has gone `h φ` outwards. The spinning wheels, turned with the car, add `a Σ I / r` to the moment.
  func testATallCarTipsOverItsOuterWheels() throws {
    var tyre = plain()
    tyre.grip = 2
    tyre.sliding = 2
    var model = Self.car(parallel: true, tyre: tyre, speed: 15)
    stiffen(&model, rate: 1e7, damping: 1e5)
    model.chassis!.bars = []
    model.chassis!.center.y = 1.1
    let g = try group(model, running: true)
    let h = centre(model).y, m = mass(model), track = 2 * Self.half
    let roll = 2 * (m * Self.g / 4 / 190_000) / track
    let expected = Self.g * (Self.half - h * roll) / (h + 4 * 0.75 / Self.radius / m)
    var tipped: Double?
    for i in 0..<4800 where tipped == nil {
      g.setControl(Self.steer, 0.6 * Double(i) / 4800)
      g.advance(Self.tick)
      let v = vehicle(g), n = v.corners.map(\.load)
      if (n[0] == 0 && n[2] == 0) || (n[1] == 0 && n[3] == 0) {
        tipped = abs(v.turning.y) * v.speed.x
      }
    }
    let pull = try XCTUnwrap(tipped, "it never tips")
    XCTAssertEqual(pull, expected, accuracy: 0.05 * expected)
  }

  // MARK: The differential

  /// The car with a motor on a differential's ring, behind it, and two shafts to the rear wheels.
  private func driven(holds: Double) -> MachineModel {
    var model = Self.car()
    let ring = model.bodies.count, left = ring + 1, right = ring + 2
    model.bodies += [
      .rotor("ring", at: [-2.6, Self.radius, 0], inertia: 0.05), .rotor("left side", at: [-2.6, Self.radius, -0.2], inertia: 0.01),
      .rotor("right side", at: [-2.6, Self.radius, 0.2], inertia: 0.01),
    ]
    model.couplings = [
      .differential(ring, left, right, stiffness: 2e5, holds: holds, control: nil),
      .motor(ring, torque: -600, speed: -60, control: nil),
      .shaft(left, 2, stiffness: 6000, damping: 2), .shaft(right, 3, stiffness: 6000, damping: 2),
    ]
    model.cuts = [2, 3]
    return model
  }

  func testADifferentialLetsTheWheelsGoTheirOwnWay() throws {
    var model = driven(holds: 0)
    model.couplings[1] = .motor(13, torque: -200, speed: -40, control: nil)
    let g = try group(model, running: false)
    g.setControl(Self.steer, 0.2)
    run(g, 4)
    var worst = 0.0, apart = Double.infinity
    run(g, 2) { _ in
      let w = g.read().speeds, mean = (w[14] + w[15]) / 2
      worst = max(worst, abs(mean - w[13]) / abs(w[13]))
      apart = min(apart, abs(w[14] - w[15]) / abs(w[13]))
    }
    XCTAssertLessThan(worst, 1e-3)
    XCTAssertGreaterThan(apart, 0.01)
  }

  func testOnIceAnOpenDifferentialSpinsOneWheelAndOneThatHoldsGetsAway() throws {
    func start(holds: Double) throws -> (way: Double, torques: SIMD2<Double>, spins: SIMD2<Double>) {
      var model = driven(holds: holds)
      model.chassis!.ground = [box("ice", [-20, -0.05, -3], [200, 0.002, -0.2], grip: 0.1)]
      let g = try group(model, running: false)
      run(g, 0.5)
      let from = place(g).position.x
      var torques = SIMD2<Double>.zero, count = 0.0
      run(g, 3) { t in
        guard t > 0.5 else { return }
        let f = g.read().forces
        torques += SIMD2(f[2], f[3])
        count += 1
      }
      let w = g.read().speeds
      return (place(g).position.x - from, torques / count, [w[2], w[3]])
    }
    let open = try start(holds: 0), holding = try start(holds: 400)
    XCTAssertGreaterThan(abs(open.spins.x), 2 * abs(open.spins.y), "the wheel on the ice does not spin")
    XCTAssertEqual(open.torques.x, open.torques.y, accuracy: 0.01 * abs(open.torques.y))
    XCTAssertGreaterThan(holding.way, 1.2 * open.way)
  }

  // MARK: A housing on mounts in it

  private static let rubber = 2.5e5, unit = 90.0
  /// The car with a housing on four mounts, drawn with its z forwards. In it, `inside` hang by the housing's own axes; `more` hang in the frame.
  private func carrying(
    _ inside: [MachineBody], more: [MachineBody] = [], cuts: [Int] = [], heavier: Double = 1, couplings: (Int) -> [MachineCoupling]
  ) -> MachineModel {
    var model = Self.car()
    model.chassis!.mass *= heavier
    model.chassis!.inertia *= heavier
    let first = model.bodies.count
    model.bodies += inside + more
    model.couplings = couplings(first)
    model.cuts = cuts
    let places: [SIMD3<Double>] = [[-0.2, -0.05, -0.25], [0.2, -0.05, -0.25], [-0.2, -0.05, 0.25], [0.2, -0.05, 0.25]]
    model.base = MachineBase(
      mass: Self.unit, center: [0, 0.05, 0], inertia: simd_double3x3(diagonal: [5, 5, 2]),
      mounts: places.map { MachineMount(at: $0, stiffness: .init(repeating: Self.rubber), damping: .init(repeating: 900)) },
      place: [-0.55, 0.35, 0], turn: simd_quatd(angle: .pi / 2, axis: [0, 1, 0]), carries: Set(first..<(first + inside.count)))
    return model
  }
  /// Everything in such a car: its mass, its middle as drawn in the frame's space, and what it weighs against turning about the frame's y there.
  private func whole(_ m: MachineModel) -> (mass: Double, middle: SIMD3<Double>, around: Double) {
    let c = m.chassis!, base = m.base!, turn = simd_double3x3(base.turn)
    var parts: [(mass: Double, at: SIMD3<Double>, around: Double)] = [(c.mass, c.center, c.inertia[1][1])]
    parts.append((base.mass, base.place + turn * base.center, (turn * base.inertia * turn.transpose)[1][1]))
    for k in c.corners { parts.append((k.mass, k.center, k.inertia[1][1])) }
    for (i, b) in m.bodies.enumerated() {
      let inside = base.carries.contains(i), at = b.place + b.center
      let own = inside ? turn * b.inertia * turn.transpose : b.inertia
      parts.append((b.mass, inside ? base.place + turn * at : at, own[1][1]))
    }
    var mass = 0.0, sum = SIMD3<Double>.zero, around = 0.0
    for p in parts {
      mass += p.mass
      sum += p.at * p.mass
    }
    let middle = sum / mass
    for p in parts {
      let d = p.at - middle
      around += p.around + p.mass * (d.x * d.x + d.z * d.z)
    }
    return (mass, middle, around)
  }
  private func housing(_ g: MachineGroup) -> MachinePlacement { g.read().housing! }
  /// Turned from its rest, as a vector by the housing's axes.
  private func lean(_ g: MachineGroup) -> SIMD3<Double> { 2 * housing(g).turn.imag * (housing(g).turn.real < 0 ? -1 : 1) }

  func testAHousingInItRestsOnItsMountsAndItsWeightOnTheWheels() throws {
    let model = carrying([.rotor("crank", at: [0, 0, 0.1], mass: 10, inertia: 0.05)]) { [.friction($0, dry: 1, drag: 0)] }
    let g = try group(model, running: false), start = housing(g), own = Self.unit + 10
    XCTAssertEqual(start.position.y, -own * Self.g / (4 * Self.rubber), accuracy: 0.05 * own * Self.g / (4 * Self.rubber))
    var most = 0.0
    run(g, 2) { _ in most = max(most, simd_length(self.housing(g).position - start.position)) }
    XCTAssertLessThan(most, 0.1 * abs(start.position.y), "it drops at the start")
    let n = loads(g), all = whole(model), weight = all.mass * Self.g
    XCTAssertEqual(n.reduce(0, +), weight, accuracy: 0.002 * weight)
    XCTAssertEqual((n[0] + n[1]) / n.reduce(0, +), (all.middle.x + Self.base) / Self.base, accuracy: 0.004)
  }

  /// Far above the ground and without weight.
  private func afloat(_ model: MachineModel) throws -> MachineGroup {
    var model = model
    stiffen(&model, rate: 4e5, damping: 1e4)
    model.gravity = .zero
    model.chassis!.level = -50
    model.chassis!.drag = 0
    return try group(model, running: false)
  }

  /// A frame so heavy that nothing moves it is a stand.
  func testInAFrameThatNothingMovesItShakesAsOnAStand() throws {
    let shaker = MachineBody("shaker", at: [0.05, 0.1, 0], mass: 6, center: [0.01, 0, 0], inertia: simd_double3x3(diagonal: [0.02, 0.02, 0.03]))
    let model = carrying([shaker], heavier: 1000) { [.motor($0, torque: 20, speed: 260, control: nil)] }
    var stand = MachineModel(base: model.base, bodies: [shaker], couplings: [.motor(0, torque: 20, speed: 260, control: nil)])
    stand.base!.carries = []
    stand.gravity = .zero
    let a = try afloat(model), b = try group(stand, running: false)
    var size = SIMD3<Double>.zero, off = SIMD3<Double>.zero, turned = 0.0, wrong = 0.0
    for _ in 0..<1200 {
      a.advance(1 / 1200)
      b.advance(1 / 1200)
      let x = housing(a), y = b.read().base!
      size += y.position * y.position
      off += (x.position - y.position) * (x.position - y.position)
      turned += simd_length_squared(y.turn.imag)
      wrong += simd_length_squared(x.turn.imag - y.turn.imag)
    }
    for k in 0..<2 {
      XCTAssertGreaterThan((size[k] / 1200).squareRoot(), 1e-5)
      XCTAssertLessThan((off[k] / size[k]).squareRoot(), 0.05, "axis \(k)")
    }
    XCTAssertLessThan((wrong / turned).squareRoot(), 0.05)
  }

  /// Far from the ground and without weight, what the housing has the frame takes over, and no more.
  func testMountsNeitherMakeNorLoseMomentum() throws {
    // Pushed: all of it goes on with what the housing had.
    var model = carrying([.rotor("crank", at: [0, 0, 0.1], mass: 10, inertia: 0.05)]) { [.friction($0, dry: 1, drag: 0)] }
    var g = try afloat(model)
    let s = g.parts[g.owner].solver, own = Self.unit + 10, push = SIMD3(0.3, 0.2, 1)
    for k in 0..<3 { s.state[s.oU + s.n + k] = push[k] }
    // The two take this up at the housing's place, so the whole turns too: its middle goes straight.
    let all = whole(model), rest = all.middle
    func middle() -> SIMD3<Double> { let p = place(g); return p.position + p.turn.act(rest) }
    run(g, 1)
    let from = middle()
    run(g, 1)
    let went = middle() - from, wanted = model.base!.turn.act(push) * (own / all.mass)
    XCTAssertLessThan(simd_length(went - wanted), 0.01 * simd_length(wanted), "\(went) \(wanted)")

    // A motor in the housing winds up a wheel in the frame: all else turns the other way.
    let upright = simd_double3x3(diagonal: [0.2, 0.4, 0.2])
    model = carrying(
      [MachineBody("motor", at: .zero, axis: [0, 1, 0], mass: 5, inertia: 0.1 * upright)],
      more: [MachineBody("wheel", at: [-0.55, 0.6, 0], axis: [0, 1, 0], mass: 10, inertia: upright)], cuts: [1]
    ) { [.motor($0, torque: 60, speed: 300, control: nil), .shaft($0, $0 + 1, stiffness: 4000, damping: 2)] }
    g = try afloat(model)
    run(g, 1.5)
    let r = g.read(), w = r.vehicle!.turning.y
    let spun = 0.04 * r.speeds[13] + 0.4 * r.speeds[14]
    XCTAssertGreaterThan(spun, 50)
    XCTAssertEqual(whole(model).around * w, -spun, accuracy: 0.01 * spun)
  }

  /// A motor across the housing drives the rear axle: the housing leans against the shaft and lags behind.
  func testItDrivesAndLeansOnItsMounts() throws {
    // Along the frame's z, seen by the housing.
    let across = SIMD3<Double>(-1, 0, 0), turn = simd_quatd(angle: .pi / 2, axis: [0, 1, 0])
    XCTAssertLessThan(simd_distance(turn.act(across), [0, 0, 1]), 1e-9)
    var model = carrying(
      [MachineBody("motor", at: turn.inverse.act([0, Self.radius - 0.35, 0]), axis: across, mass: 5, inertia: simd_double3x3(diagonal: [0.02, 0.02, 0.02]))],
      more: [
        .rotor("ring", at: [-2.6, Self.radius, 0], inertia: 0.05), .rotor("left side", at: [-2.6, Self.radius, -0.2], inertia: 0.01),
        .rotor("right side", at: [-2.6, Self.radius, 0.2], inertia: 0.01),
      ], cuts: [1, 3, 4]
    ) { [
        .motor($0, torque: -500, speed: -4000, control: nil), .shaft($0, $0 + 1, stiffness: 8000, damping: 3),
        .differential($0 + 1, $0 + 2, $0 + 3, stiffness: 2e5, holds: 0, control: nil),
        .shaft($0 + 2, 2, stiffness: 6000, damping: 2), .shaft($0 + 3, 3, stiffness: 6000, damping: 2),
      ] }
    model.chassis!.drag = 0
    let g = try group(model, running: false)
    run(g, 1)
    let count = 120
    var torque = 0.0, faster = 0.0, leans = SIMD3<Double>.zero, lags = 0.0
    let still = housing(try group(model, running: false))
    run(g, Double(count) * Self.tick) { _ in
      let r = g.read()
      torque += r.forces[1] / Double(count)
      faster += r.vehicle!.faster.x / Double(count)
      leans += self.lean(g) / Double(count)
      lags += self.housing(g).position.z / Double(count)
    }
    XCTAssertGreaterThan(faster, 1)
    // It goes by what the shaft gives.
    let spins = (0.05 + 2 * 0.01 + 4 * 0.75) / (Self.radius * Self.radius), carried = whole(model).mass + spins
    XCTAssertEqual(faster, abs(torque) / Self.radius / carried, accuracy: 0.05 * faster)
    // Across it the mounts are 0.25 m out and 0.05 m under its place, and its weight, which lags too, is 0.1 m above them.
    let own = Self.unit + 5, stiff = 4 * Self.rubber * (0.25 * 0.25 + 0.05 * 0.05), tilt = turn.act(leans - 2 * still.turn.imag).z
    let wanted = (abs(torque) + own * faster * 0.1) / stiff
    XCTAssertEqual(tilt, wanted, accuracy: 0.05 * wanted, "it leans the way the motor pushes it")
    let behind = -own * faster / (4 * Self.rubber) - 0.05 * wanted
    XCTAssertEqual(lags - still.position.z, behind, accuracy: 0.05 * abs(behind))
  }

  func testAHousingInItGoesOnFromWhereItWasSavedAndRefusesWhatCannotBe() throws {
    let model = carrying(
      [.rotor("motor", at: .zero, inertia: 0.03)],
      more: [MachineBody("wheel", at: [-1.5, 0.35, 0], axis: [1, 0, 0], mass: 4, inertia: simd_double3x3(diagonal: [0.05, 0.05, 0.05]))], cuts: [1]
    ) { [.motor($0, torque: 60, speed: 300, control: nil), .shaft($0, $0 + 1, stiffness: 4000, damping: 2)] }
    let a = try group(model, running: false), b = try group(model, running: false)
    run(a, 0.5)
    b.snapshot = a.snapshot
    for g in [a, b] { run(g, 0.5) }
    XCTAssertEqual(a.snapshot, b.snapshot)
    // The motor turns the housing the other way.
    XCTAssertLessThan(lean(a).z, -1e-4)
    var bad = model
    bad.cuts = []
    refused(bad, "wheel and motor act on each other")
    bad = model
    bad.couplings.append(.brake(13, torque: 10, control: nil, grounded: true))
    refused(bad, "the ground")
    bad = model
    bad.base!.carries = []
    refused(bad, "Nothing moves in the housing")
  }

  // MARK: Energy and steps

  /// The frame's height alone says how much energy there is when nothing else moves: at the top of a bounce. So that
  /// nothing else does, the car is the same front and back (no pitch) and its suspension very stiff (next to no wheel hop
  /// apart from the frame), which leaves a mass on four tyres. It is thrown up at the speed that takes it 30 mm high, and
  /// not dropped, so that it starts with its springs at rest. Without any damping or grip each top is as high as the one
  /// before.
  func testWithNothingToTakeItEachBounceIsAsHigh() throws {
    let tyre = MachineTyre(radius: Self.radius, damping: 0, grip: 1e-9, sliding: 1e-9, less: 0, trail: 0, rolling: 0)
    var model = Self.car(parallel: true, tyre: tyre, speed: 5)
    stiffen(&model, rate: 2e7, damping: 0)
    model.chassis!.bars = []
    model.chassis!.rack = nil
    for i in 0..<4 {
      model.chassis!.corners[i].steers = false
      let x = i < 2 ? 0 : -Self.base, out = i < 2 ? -0.11 : 0.11
      model.chassis!.corners[i].rodInner.x = x + out
      model.chassis!.corners[i].rodOuter.x = x + out
    }
    model.bodies.removeLast()
    model.chassis!.center.x = -Self.base / 2
    model.chassis!.speed.y = (2 * Self.g * 0.03).squareRoot()
    let g = try group(model, running: true)
    var tops = [Double](), heights = [place(g).position.y], lowest = 0.0, pitch = 0.0
    while tops.count < 10, g.time < 10 {
      g.advance(1.0 / 960)
      let at = place(g)
      heights.append(at.position.y)
      lowest = min(lowest, at.position.y)
      pitch = max(pitch, abs(asin(at.turn.act([1, 0, 0]).y)))
      let n = heights.count
      if n > 2, heights[n - 2] > heights[n - 3], heights[n - 2] >= heights[n - 1] {
        // The top of the parabola through the three places around it.
        let a = heights[n - 3], b = heights[n - 2], c = heights[n - 1], bend = a - 2 * b + c
        if loads(g).allSatisfy({ $0 == 0 }) { tops.append(bend < 0 ? b - (a - c) * (a - c) / (8 * bend) : b) }
      }
    }
    XCTAssertEqual(tops.count, 10)
    guard tops.count == 10 else { return }
    XCTAssertGreaterThan(tops[0] - lowest, 0.03)
    XCTAssertEqual(tops[9], tops[0], accuracy: 0.01 * (tops[0] - lowest))
    XCTAssertLessThan(pitch, 1e-4, "it pitches")
  }

  private func slalom(_ g: MachineGroup, _ ticks: Range<Int>, parts: Int = 1) {
    for i in ticks {
      g.setControl(Self.steer, 0.05 * sin(.pi * Double(i) * Self.tick))
      for _ in 0..<parts { g.advance(Self.tick / Double(parts)) }
    }
  }

  func testAShorterStepEndsInTheSamePlace() throws {
    let model = Self.car(speed: 22)
    let a = try group(model, running: true), b = try group(model, running: true)
    slalom(a, 0..<480)
    slalom(b, 0..<480, parts: 8)
    let way = simd_length(place(a).position), split = simd_length(place(a).position - place(b).position)
    XCTAssertGreaterThan(way, 80)
    XCTAssertLessThan(split, 0.005 * way)
  }

  func testTheSameInputsGiveTheSameAndASavedStateGoesOn() throws {
    let model = Self.car(speed: 22)
    let a = try group(model, running: true), b = try group(model, running: true), c = try group(model, running: true)
    slalom(a, 0..<240)
    slalom(b, 0..<240)
    XCTAssertEqual(a.snapshot, b.snapshot, "the same inputs")
    XCTAssertEqual(a.snapshot.count, a.stateSize)
    c.snapshot = a.snapshot
    slalom(a, 240..<480)
    slalom(c, 240..<480)
    XCTAssertEqual(a.snapshot, c.snapshot, "from where it was saved")
  }

  // MARK: A bump

  func testItRidesOverARidgeAndSettles() throws {
    func ride(_ high: Double?) throws -> (before: [[Double]], most: [Double], rise: Double, after: [Double], end: SIMD3<Double>) {
      var model = Self.car(speed: 20)
      if let high { model.chassis!.ground = [ridge(at: 10, long: 0.5, high: high)] }
      let g = try group(model, running: true)
      var before = [[Double]](), most = [0.0, 0, 0, 0], rise = 0.0
      run(g, 3) { t in
        let v = vehicle(g)
        if t > 0.1, t < 0.45 { before.append(v.corners.map(\.load)) }
        most = zip(most, v.corners).map { max($0, $1.load) }
        rise = max(rise, (v.corners[0].lift + v.corners[1].lift) / 2)
      }
      return (before, most, rise, loads(g), place(g).position)
    }
    let flat = try ride(nil), bump = try ride(0.03), tiny = try ride(1e-7)
    let standing = bump.before.last!
    for i in 0..<4 {
      let each = bump.before.map { $0[i] }
      XCTAssertLessThan(each.max()! - each.min()!, 0.01 * standing[i], Self.names[i] + " is not steady")
      XCTAssertEqual(bump.after[i], standing[i], accuracy: 0.01 * standing[i], Self.names[i])
    }
    XCTAssertGreaterThan(bump.rise, 0.005)
    XCTAssertGreaterThan(bump.most[0], 1.3 * standing[0])
    XCTAssertLessThan(simd_length(tiny.end - flat.end), 1e-4)
  }

  // MARK: Refusals

  private func refused(_ model: MachineModel, _ part: String, line: UInt = #line) {
    XCTAssertThrowsError(try MachineGroup(model), line: line) {
      XCTAssertTrue("\($0)".contains(part), "\($0)", line: line)
    }
  }

  func testItRefusesWhatCannotBeByName() {
    var model = Self.car()
    model.couplings = [.friction(1, dry: 1, drag: 0)]
    refused(model, Self.names[1])
    model = Self.car()
    let c = model.chassis!.corners[0]
    model.chassis!.corners[0].rodOuter = (c.lowerBall + c.upperBall) / 2
    refused(model, Self.names[0])
    model = Self.car()
    model.bodies.append(.rotor("cap", on: 0, inertia: 1e-3))
    refused(model, "cap")
    model = Self.car()
    model.base = MachineBase(mass: 1, center: .zero, inertia: simd_double3x3(diagonal: [1, 1, 1]), mounts: [])
    refused(model, "Nothing moves in the housing")
  }
}
