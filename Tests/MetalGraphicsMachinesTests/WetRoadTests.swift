import XCTest
import simd

@testable import MetalGraphicsMachines

/// Water on the road, and air that pushes from the side and lifts, against formulas.
final class WetRoadTests: XCTestCase {
  private static let radius = 0.289, half = 0.68, base = 2.3, gravity = 9.81, tick = 1.0 / 120
  private static let names = ["front left", "front right", "rear left", "rear right"]
  /// Controls of the car. `wet` holds the depth of the water in millimetres.
  private static let steer = 0, brake = 1, second = 2, wet = 3
  private static let rack = 12, whole = 625.0, air = 1.2, width = 0.165
  /// What the car weighs against speeding up while its wheels roll with it.
  private static let rolls = whole + 4 * 0.75 / (radius * radius)

  // MARK: The car

  /// The car of `BrakeHeatTests` without discs. `depth` puts a `MachineWater` on it, with that many millimetres.
  private func car(
    tyre: MachineTyre = MachineTyre(radius: WetRoadTests.radius), speed: SIMD3<Double> = .zero, depth: Double? = nil, drag: Double = 0,
    air: MachineAir? = nil
  ) -> MachineModel {
    var wheels = [MachineBody](), lowers = [MachineBody](), uppers = [MachineBody](), corners = [MachineCorner]()
    for i in 0..<4 {
      let front = i < 2, s: Double = i % 2 == 0 ? -1 : 1, x = front ? 0 : -Self.base, name = Self.names[i]
      let rod = x + (front ? -0.11 : 0.12), out = (Self.half - 0.10) * s
      wheels.append(.rotor(name, at: [x, Self.radius, Self.half * s], mass: 20, inertia: 0.75))
      let arm = simd_double3x3(diagonal: [0.02, 0.02, 0.002])
      lowers.append(MachineBody(name + " lower", at: [x, 0.17, 0.30 * s], axis: [1, 0, 0], mass: 3, center: [0, 0, 0.14 * s], inertia: arm))
      uppers.append(MachineBody(name + " upper", at: [x, 0.36, 0.30 * s], axis: [1, 0, 0], mass: 2, center: [0, 0, 0.12 * s], inertia: arm))
      corners.append(MachineCorner(
        wheel: i, lower: 4 + i, upper: 8 + i, lowerBall: [x, 0.17, out], upperBall: [x, 0.36, out], rodOuter: [rod, 0.22, out],
        rodInner: [rod, 0.22, 0.30 * s], steers: front, mass: 12, center: [x, Self.radius, (Self.half - 0.03) * s],
        inertia: simd_double3x3(diagonal: [0.1, 0.1, 0.1]),
        spring: MachineCoilover(
          top: [x, 0.52, 0.40 * s], bottom: [x, 0.165, (Self.half - 0.16) * s], rate: front ? 42000 : 36000, bump: front ? 3200 : 2800,
          rebound: front ? 3200 : 2800),
        tyre: tyre, brakes: [MachineWheelBrake(front ? 850 : 420, control: Self.brake)]))
    }
    let chassis = MachineChassis(
      mass: 474, center: [0, 0.43, 0], inertia: simd_double3x3(diagonal: [110, 560, 520]), corners: corners,
      bars: [MachineBar(0, 1, rate: 6000), MachineBar(2, 3, rate: 1000)],
      rack: MachineRack(Self.rack, control: Self.steer, travel: 0.06, reach: 0.0075), drag: drag, air: air,
      water: depth == nil ? nil : MachineWater(control: Self.wet), speed: speed)
    let slide = MachineBody("rack", slides: true, at: [-0.11, 0.22, 0], axis: [0, 0, 1], mass: 3)
    var model = MachineModel(
      chassis: chassis, bodies: wheels + lowers + uppers + [slide], couplings: [],
      controls: [MachineControl("steer", 0), MachineControl("brake", 0), MachineControl("second", 0), MachineControl("water", depth ?? 0)])
    // The frame's middle goes where it puts 48% of all on the front.
    var moment = corners.reduce(0) { $0 + $1.mass * $1.center.x }
    for b in model.bodies { moment += b.mass * (b.place.x + b.center.x) }
    model.chassis!.center.x = (-0.52 * Self.base * Self.whole - moment) / chassis.mass
    return model
  }

  /// Load sensitivity and rolling resistance off.
  private func plain(pressure: Double = 2) -> MachineTyre { MachineTyre(radius: Self.radius, less: 0, rolling: 0, pressure: pressure) }
  /// A tyre that pushes next to nothing along the road, so that only the air acts. A grip of 0 itself is refused.
  private func ice() -> MachineTyre { MachineTyre(radius: Self.radius, grip: 1e-9, sliding: 1e-9, rolling: 0) }

  /// The centre of mass of all of it, as drawn.
  private func centre(_ m: MachineModel) -> SIMD3<Double> {
    var sum = m.chassis!.mass * m.chassis!.center
    for c in m.chassis!.corners { sum += c.mass * c.center }
    for b in m.bodies { sum += b.mass * (b.place + b.center) }
    return sum / Self.whole
  }

  private func group(_ model: MachineModel) throws -> MachineGroup {
    let g = try MachineGroup(model)
    g.reset(running: true)
    return g
  }

  private func run(_ g: MachineGroup, _ seconds: Double, step: Double = WetRoadTests.tick, _ each: () -> Void = {}) {
    for _ in 0..<Int((seconds / step).rounded()) {
      g.advance(step)
      each()
    }
  }

  private func vehicle(_ g: MachineGroup) -> MachineVehicle { g.read().vehicle! }
  private func place(_ g: MachineGroup) -> MachinePlacement { g.read().base! }
  /// The speed of the centre of mass in the frame's axes: the frame's own origin moves with its pitching as well.
  private func speed(_ g: MachineGroup, _ cg: SIMD3<Double>) -> SIMD3<Double> {
    let v = vehicle(g)
    return v.speed + simd_cross(v.turning, cg)
  }

  // MARK: The formulas

  private func wetting(_ d: Double) -> Double { 1 - exp(-d / 0.42) }
  private func falls(_ d: Double, _ bar: Double) -> Double { 4.39e-5 * pow(d / 1.5, 0.56) * (2 / bar) }
  private func hold(_ d: Double, _ bar: Double, _ v: Double) -> Double {
    d == 0 ? 1 : (1 - 0.28 * wetting(d)) * max(0.03, 1 - falls(d, bar) * pow(v * 3.6, 2))
  }
  /// N that the water holds one wheel back with.
  private func push(_ d: Double, _ bar: Double, _ v: Double) -> Double {
    guard d > 0 else { return 0 }
    let floats = 1 / falls(d, bar).squareRoot() / 3.6, k = 0.7 * 0.5 * 1000 * Self.width * d / 1000
    return v < floats ? k * v * v : k * pow(floats, 4) / (v * v)
  }

  // MARK: A dry road

  func testWaterAtNoDepthChangesNothing() throws {
    let tyre = MachineTyre(radius: Self.radius, heat: MachineTyreHeat())
    let a = try group(car(tyre: tyre, speed: [100 / 3.6, 0, 0])), b = try group(car(tyre: tyre, speed: [100 / 3.6, 0, 0], depth: 0))
    for i in 0..<420 {
      let t = Double(i) * Self.tick
      for g in [a, b] {
        g.setControl(Self.steer, t < 0.5 || t > 2.5 ? 0 : 0.02 * sin(.pi * (t - 0.5)))
        g.setControl(Self.brake, t < 0.5 ? 0 : t < 2 ? 0.15 : 0.575)
        g.advance(Self.tick)
      }
      let x = a.read(), y = b.read()
      XCTAssertEqual(x.base!.position, y.base!.position, "tick \(i)")
      XCTAssertEqual(x.speeds, y.speeds, "tick \(i)")
      XCTAssertEqual(x.vehicle!.speed, y.vehicle!.speed, "tick \(i)")
      XCTAssertEqual(x.vehicle!.corners.map(\.load), y.vehicle!.corners.map(\.load), "tick \(i)")
      if x.base!.position != y.base!.position || x.speeds != y.speeds { break }
    }
    XCTAssertEqual(vehicle(b).water, 0)
  }

  // MARK: Grip

  /// m/s² that a car with locked wheels loses when it slides past `kmh`, and what the water's own push is of it.
  private func sliding(_ d: Double, _ bar: Double, _ kmh: Double) throws -> (all: Double, push: Double) {
    let v = kmh / 3.6
    // Only to start far enough above the speed that the frame has settled from the first dive of the brakes when it gets there.
    let guess = hold(d, bar, v) * 0.8 * Self.gravity + 4 * push(d, bar, v) / Self.whole
    let model = car(tyre: plain(pressure: bar), speed: [v + 1.2 * guess + 0.3, 0, 0], depth: d), cg = centre(model), g = try group(model)
    g.setControl(Self.brake, 8)
    while speed(g, cg).x > v + 0.025 * guess, g.time < 8 { g.advance(Self.tick) }
    XCTAssertGreaterThan(g.time, 0.6, "\(d) mm at \(kmh): not settled")
    XCTAssertEqual(vehicle(g).water, d, accuracy: 1e-9)
    for i in 0..<4 { XCTAssertLessThan(abs(g.read().speeds[i]), 0.5, "\(Self.names[i]) turns, \(d) mm at \(kmh)") }
    let from = speed(g, cg).x, start = g.time
    run(g, 0.05)
    let to = speed(g, cg).x
    XCTAssertEqual((from + to) / 2, v, accuracy: 0.005 * v, "\(d) mm at \(kmh): measured at another speed")
    return ((from - to) / (g.time - start), 4 * push(d, bar, (from + to) / 2) / Self.whole)
  }

  /// The grip left as a part of the dry one at the same speed.
  private func left(_ d: Double, _ bar: Double, _ kmh: Double) throws -> Double {
    let wet = try sliding(d, bar, kmh), dry = try sliding(0, bar, kmh)
    return (wet.all - wet.push) / dry.all
  }

  private func assertGrip(_ d: Double, _ kmh: Double, michelin: Double) throws {
    let got = try left(d, 2, kmh)
    XCTAssertEqual(got, michelin, accuracy: 0.03, "\(d) mm at \(kmh) km/h against Michelin")
    XCTAssertEqual(got, hold(d, 2, kmh / 3.6), accuracy: 0.02, "\(d) mm at \(kmh) km/h against the formula")
  }

  func testDampRoadGripAsMichelinMeasured() throws {
    try assertGrip(0.3, 60, michelin: 0.8)
    try assertGrip(0.3, 100, michelin: 0.7)
  }

  func testWetRoadGripAsMichelinMeasured() throws {
    try assertGrip(1.5, 60, michelin: 0.6)
    try assertGrip(1.5, 100, michelin: 0.4)
  }

  func testFloodedRoadGripAsMichelinMeasured() throws {
    try assertGrip(5, 60, michelin: 0.5)
    try assertGrip(5, 100, michelin: 0.1)
  }

  func testSofterTyresFloatEarlier() throws {
    let soft = try left(5, 1.5, 95), hard = try left(5, 2, 95)
    XCTAssertEqual(soft, hold(5, 1.5, 95 / 3.6), accuracy: 0.02, "1.5 bar floats")
    XCTAssertEqual(hard, hold(5, 2, 95 / 3.6), accuracy: 0.02, "2 bar still holds")
    XCTAssertLessThan(soft, hard - 0.1)
  }

  // MARK: The water's push

  func testWaterHoldsACoastingCarBack() throws {
    for kmh in [60.0, 140] {
      let v = kmh / 3.6, model = car(tyre: MachineTyre(radius: Self.radius, rolling: 0), speed: [v, 0, 0], depth: 5), cg = centre(model)
      let g = try group(model)
      run(g, 0.5)
      let from = speed(g, cg).x, start = g.time
      run(g, 0.5)
      let to = speed(g, cg).x, slowing = (from - to) / (g.time - start)
      let expected = 4 * push(5, 2, (from + to) / 2) / Self.rolls
      XCTAssertEqual(slowing, expected, accuracy: 0.03 * expected, "\(kmh) km/h")
    }
  }

  /// A loaded tyre rolls on a little less than its drawn radius, so each wheel's speed × radius is held against what it is on a dry road.
  func testWaterDoesNotSpinTheWheelsUpOrDown() throws {
    for kmh in [60.0, 140] {
      func rolling(_ depth: Double) throws -> [Double] {
        let g = try group(car(tyre: MachineTyre(radius: Self.radius, rolling: 0), speed: [kmh / 3.6, 0, 0], depth: depth))
        run(g, 2)
        return g.read().speeds.prefix(4).map { abs($0) * Self.radius / vehicle(g).speed.x }
      }
      let dry = try rolling(0), wet = try rolling(5)
      for i in 0..<4 {
        XCTAssertEqual(dry[i], 1, accuracy: 0.015, "\(Self.names[i]) on a dry road at \(kmh) km/h")
        // The water's push on a wheel that had to turn it would slip the tyre by half a percent.
        XCTAssertEqual(wet[i] / dry[i], 1, accuracy: 0.002, "\(Self.names[i]) at \(kmh) km/h")
      }
    }
  }

  // MARK: Heat

  func testAWetRoadCoolsTheTreadFaster() throws {
    var heat = MachineTyreHeat()
    (heat.start, heat.filled, heat.keeps, heat.through) = (100, 100, 0, 0)
    var fell = [Double]()
    for depth in [0.0, 0.3, 5] {
      let g = try group(car(tyre: MachineTyre(radius: Self.radius, rolling: 0, heat: heat), speed: [20, 0, 0], depth: depth))
      run(g, 1)
      let corners = vehicle(g).corners
      fell.append(corners.reduce(0) { $0 + heat.start - $1.warmth!.tread } / 4)
    }
    XCTAssertGreaterThan(fell[0], 0.1, "a dry road does not cool it")
    XCTAssertGreaterThanOrEqual(fell[1], fell[0], "0.3 mm against dry")
    XCTAssertGreaterThanOrEqual(fell[2], fell[1], "5 mm against 0.3 mm")
    XCTAssertGreaterThan(fell[2], 1.5 * fell[0], "5 mm against dry: \(fell)")
  }

  /// In the dry the locked wheels crumble. Under water, which boils at 100 °C, the rubber does not get hot enough, so there is neither
  /// a mark nor smoke.
  func testTyresDoNotBurnUnderWater() throws {
    func stop(_ depth: Double) throws -> (hottest: Double, burns: Double, marks: Int, smoke: Int) {
      let model = car(tyre: MachineTyre(radius: Self.radius, heat: MachineTyreHeat()), speed: [80 / 3.6, 0, 0], depth: depth)
      let run = try MachineRun(model) { t, out in (out[Self.steer], out[Self.brake], out[Self.second], out[Self.wet]) = (0, t < 12 ? 0 : 8, 0, depth) }
      var hottest = 0.0, burns = 0.0, puffs = [SmokePuff]()
      for t in 0...200 {
        for w in run.reading(at: t).0.vehicle!.corners { (hottest, burns) = (max(hottest, w.warmth!.contact), max(burns, w.warmth!.burns)) }
      }
      run.smoke(at: 200, into: &puffs)
      return (hottest, burns, run.marks(at: 200)!.count, puffs.count)
    }
    let dry = try stop(0), damp = try stop(0.3), wet = try stop(3)
    XCTAssertGreaterThan(dry.hottest, 200)
    XCTAssertGreaterThan(dry.marks, 100)
    XCTAssertGreaterThan(dry.smoke, 10)
    XCTAssertLessThan(damp.burns, dry.burns)
    XCTAssertGreaterThan(wet.hottest, 90, "it still rubs")
    XCTAssertLessThan(wet.hottest, 140)
    XCTAssertLessThan(wet.burns, 1)
    XCTAssertEqual(wet.marks, 0)
    XCTAssertEqual(wet.smoke, 0)
  }

  // MARK: The same again

  private func wetStop(_ step: Double) throws -> (way: Double, state: [Double]) {
    let g = try group(car(speed: [80 / 3.6, 0, 0], depth: 1.5))
    let from = place(g).position.x
    g.setControl(Self.brake, 0.575)
    while vehicle(g).speed.x > 0.05, g.time < 12 { g.advance(step) }
    XCTAssertLessThan(vehicle(g).speed.x, 0.05, "it does not stop")
    return (place(g).position.x - from, g.snapshot)
  }

  func testAWetStopIsTheSameAgainAndWithAShorterStep() throws {
    let a = try wetStop(Self.tick), b = try wetStop(Self.tick), c = try wetStop(Self.tick / 2)
    XCTAssertEqual(a.way.bitPattern, b.way.bitPattern)
    XCTAssertEqual(a.state.map(\.bitPattern), b.state.map(\.bitPattern))
    XCTAssertEqual(c.way, a.way, accuracy: 0.005 * a.way)
  }

  // MARK: The air's push

  /// What pushes on a car that nothing else holds, by its own axes, at the speed it then has.
  private func pushed(_ model: MachineModel) throws -> (force: SIMD3<Double>, speed: SIMD3<Double>) {
    let cg = centre(model), g = try group(model)
    run(g, 0.5)
    let from = speed(g, cg), start = g.time
    run(g, 0.1)
    let to = speed(g, cg)
    return ((to - from) * (Self.whole / (g.time - start)), (from + to) / 2)
  }

  func testDragAloneHoldsBackAsBefore() throws {
    let got = try pushed(car(tyre: ice(), speed: [30, 0, 0], drag: 0.75))
    let expected = -Self.air / 2 * 0.75 * simd_length_squared(got.speed)
    XCTAssertEqual(got.force.x, expected, accuracy: 0.01 * abs(expected))
  }

  func testTheAirPushesFromTheFrontAndTheSide() throws {
    let drag = 0.75, side = 1.8
    for start: SIMD3<Double> in [[30, 0, 0], [0, 0, 30], [0, 0, -30], [24, 0, 18], [-24, 0, 18]] {
      var model = car(tyre: ice(), speed: start, drag: drag)
      // At the centre of mass, so that it turns nothing.
      model.chassis!.air = MachineAir(place: centre(model), side: side)
      let got = try pushed(model), v = got.speed
      let k = -Self.air / 2 * (v.x * v.x + v.z * v.z).squareRoot()
      let expected = SIMD2(k * drag * v.x, k * side * v.z), size = simd_length(expected)
      XCTAssertEqual(got.force.x, expected.x, accuracy: 0.01 * size, "along, from \(start)")
      XCTAssertEqual(got.force.z, expected.y, accuracy: 0.01 * size, "sideways, from \(start)")
    }
  }

  func testASideWindTurnsItAboutItsPlace() throws {
    for ahead in [0.6, -0.6] {
      var model = car(tyre: ice(), speed: [0, 0, 30])
      let cg = centre(model)
      model.chassis!.air = MachineAir(place: cg + [ahead, 0, 0], side: 1.8)
      // The weight of all of it against turning about the upright axis through its middle.
      func far(_ p: SIMD3<Double>) -> Double { pow(p.x - cg.x, 2) + pow(p.z - cg.z, 2) }
      var heavy = model.chassis!.inertia[1][1] + model.chassis!.mass * far(model.chassis!.center)
      for c in model.chassis!.corners { heavy += c.inertia[1][1] + c.mass * far(c.center) }
      for b in model.bodies { heavy += b.inertia[1][1] + b.mass * far(b.place + b.center) }
      let g = try group(model)
      run(g, 0.1)
      // Moving towards +z it is pushed towards -z: ahead of the middle that turns it about +y.
      let expected = Self.air / 2 * 1.8 * 900 * ahead / heavy * g.time
      XCTAssertEqual(vehicle(g).turning.y, expected, accuracy: 0.03 * abs(expected), "\(ahead) m ahead")
    }
  }

  // MARK: Loads

  /// The mean loads on the two axles and the speed, once it has settled at about 30 m/s, and where its frame then is.
  private func axles(_ model: MachineModel) throws -> (front: Double, rear: Double, speed: Double, frame: MachinePlacement) {
    let g = try group(model)
    run(g, 1.5)
    var front = 0.0, rear = 0.0, v = 0.0, count = 0.0
    run(g, 0.2) {
      let c = vehicle(g).corners
      front += c[0].load + c[1].load
      rear += c[2].load + c[3].load
      v += vehicle(g).speed.x
      count += 1
    }
    return (front / count, rear / count, v / count, place(g))
  }

  private func height(_ frame: MachinePlacement, _ p: SIMD3<Double>) -> Double { (frame.position + frame.turn.act(p)).y }

  /// Two cars that the air holds back alike, at two heights: only the moment of the push differs.
  func testDragHigherUpMovesLoadToTheRear() throws {
    let tyre = MachineTyre(radius: Self.radius), drag = 1.2
    let low: SIMD3<Double> = [-1.2, 0.2, 0], high: SIMD3<Double> = [-1.2, 1.2, 0]
    let a = try axles(car(tyre: tyre, speed: [30, 0, 0], drag: drag, air: MachineAir(place: low, side: 0)))
    let b = try axles(car(tyre: tyre, speed: [30, 0, 0], drag: drag, air: MachineAir(place: high, side: 0)))
    XCTAssertEqual(a.speed, b.speed, accuracy: 0.02)
    let force = Self.air / 2 * drag * a.speed * a.speed, moved = force * (height(b.frame, high) - height(a.frame, low)) / Self.base
    XCTAssertEqual(b.front - a.front, -moved, accuracy: 0.03 * moved, "front")
    XCTAssertEqual(b.rear - a.rear, moved, accuracy: 0.03 * moved, "rear")
  }

  /// Against no drag at all the car also slows, so its own weight leans forward against the push.
  func testDragMovesLoadByItsHeightOverTheMiddle() throws {
    let tyre = MachineTyre(radius: Self.radius), drag = 1.2, high: SIMD3<Double> = [-1.2, 1.2, 0]
    let model = car(tyre: tyre, speed: [30, 0, 0], drag: drag, air: MachineAir(place: high, side: 0))
    let with = try axles(model), without = try axles(car(tyre: tyre, speed: [30, 0, 0]))
    let force = Self.air / 2 * drag * with.speed * with.speed
    // The frame's weight at its height, and the wheels' spin that the road takes down with it.
    let inertia = force / Self.rolls * (Self.whole * height(with.frame, centre(model)) + 4 * 0.75 / Self.radius)
    let moved = (force * height(with.frame, high) - inertia) / Self.base
    XCTAssertEqual(with.front - without.front, -moved, accuracy: 0.03 * moved, "front")
    XCTAssertEqual(with.rear - without.rear, moved, accuracy: 0.03 * moved, "rear")
  }

  func testLiftComesOffItsOwnAxle() throws {
    let tyre = MachineTyre(radius: Self.radius)
    let without = try axles(car(tyre: tyre, speed: [30, 0, 0]))
    for (front, rear) in [(0.6, 0.0), (0, 0.6), (-0.4, 0.8)] {
      let got = try axles(car(tyre: tyre, speed: [30, 0, 0], air: MachineAir(place: [-1.2, 0.4, 0], side: 1.8, front: front, rear: rear)))
      let k = Self.air / 2 * got.speed * got.speed, within = 0.03 * k * max(abs(front), abs(rear))
      XCTAssertEqual(got.front - without.front, -k * front, accuracy: within, "front with \(front), \(rear)")
      XCTAssertEqual(got.rear - without.rear, -k * rear, accuracy: within, "rear with \(front), \(rear)")
    }
  }

  func testThereIsNoLiftBackwards() throws {
    let tyre = MachineTyre(radius: Self.radius), lifting = MachineAir(place: [-1.2, 0.4, 0], side: 1.8, front: 0.6, rear: 0.8)
    let without = try axles(car(tyre: tyre, speed: [-30, 0, 0]))
    let with = try axles(car(tyre: tyre, speed: [-30, 0, 0], air: lifting))
    XCTAssertLessThan(with.speed, -20, "it does not drive backwards")
    XCTAssertEqual(with.front, without.front, accuracy: 3, "front")
    XCTAssertEqual(with.rear, without.rear, accuracy: 3, "rear")
  }
}
