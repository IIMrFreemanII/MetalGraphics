import XCTest
import simd

@testable import MetalGraphicsMachines

/// A tyre's warmth, the air in it and its leaning, against formulas.
final class TyreHeatTests: XCTestCase {
  private static let radius = 0.289, half = 0.68, base = 2.3, g = 9.81, tick = 1.0 / 120
  private static let names = ["front left", "front right", "rear left", "rear right"]
  /// Controls of the car.
  private static let steer = 0, brake = 1, cold = 3
  private static let rack = 12
  private static let outside = 1.01325

  // MARK: The car

  /// The car of `ChassisSolverTests`: front axle at x = 0, forwards is +x, the left side at -z. `camber` tilts all four axles
  /// so that the tops of the wheels go towards +z.
  private func car(parallel: Bool = true, tyre: MachineTyre, speed: Double = 0, camber: Double = 0) -> MachineModel {
    var wheels = [MachineBody](), lowers = [MachineBody](), uppers = [MachineBody](), corners = [MachineCorner]()
    for i in 0..<4 {
      let front = i < 2, s: Double = i % 2 == 0 ? -1 : 1, x = front ? 0 : -Self.base, name = Self.names[i]
      let rod = x + (front ? -0.11 : 0.12)
      let low: SIMD3<Double> = [x, 0.17, 0.30 * s], high: SIMD3<Double> = [x, 0.36, (parallel ? 0.30 : 0.36) * s]
      wheels.append(.rotor(name, at: [x, Self.radius, Self.half * s], axis: [0, -sin(camber), cos(camber)], mass: 20, inertia: 0.75))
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
      controls: [MachineControl("steer", 0), MachineControl("brake", 0), MachineControl("hill", 0), MachineControl("cold", 0)])
  }

  private func mass(_ m: MachineModel) -> Double {
    m.chassis!.mass + m.chassis!.corners.reduce(0) { $0 + $1.mass } + m.bodies.reduce(0) { $0 + $1.mass }
  }

  /// Load sensitivity and rolling resistance off.
  private func tyre(
    fade: Double = 6, rolling: Double = 0, pressure: Double = 2, trail: Double = 1, lean: Double = 0, heat: MachineTyreHeat? = nil
  ) -> MachineTyre {
    MachineTyre(radius: Self.radius, fade: fade, less: 0, trail: trail, rolling: rolling, pressure: pressure, lean: lean, heat: heat)
  }

  private func group(_ model: MachineModel, running: Bool) throws -> MachineGroup {
    let g = try MachineGroup(model)
    g.reset(running: running)
    return g
  }

  private func run(_ g: MachineGroup, _ seconds: Double, _ each: () -> Void = {}) {
    for _ in 0..<Int((seconds / Self.tick).rounded()) {
      g.advance(Self.tick)
      each()
    }
  }

  private func vehicle(_ g: MachineGroup) -> MachineVehicle { g.read().vehicle! }
  private func place(_ g: MachineGroup) -> MachinePlacement { g.read().base! }
  private func loads(_ g: MachineGroup) -> [Double] { vehicle(g).corners.map(\.load) }
  private func warmth(_ g: MachineGroup) -> [MachineVehicle.Warmth] { vehicle(g).corners.map { $0.warmth! } }

  /// Coasting, then a turn each way, then the brakes hard on.
  private func drive(_ g: MachineGroup, _ each: () -> Void = {}) {
    for i in 0..<480 {
      let t = Double(i) * Self.tick
      g.setControl(Self.steer, t < 0.5 || t > 2.5 ? 0 : 0.025 * sin(.pi * (t - 0.5)))
      g.setControl(Self.brake, t < 2.75 ? 0 : 8)
      g.advance(Self.tick)
      each()
    }
  }

  // MARK: Where the heat goes

  func testHeatIsNeitherLostNorMade() throws {
    let heat = MachineTyreHeat()
    let g = try group(car(tyre: MachineTyre(radius: Self.radius, heat: heat), speed: 100 / 3.6), running: true)
    var burnt = 0.0
    drive(g) { burnt = max(burnt, self.warmth(g).map(\.burns).max()!) }
    for (i, w) in warmth(g).enumerated() {
      let kept = heat.tread * (w.tread - heat.start) + heat.inside * (w.inside - heat.start)
      XCTAssertGreaterThan(w.made, 1000, Self.names[i])
      XCTAssertEqual(w.made - w.given, kept, accuracy: 0.001 * w.made, Self.names[i])
    }
  }

  func testATyreCoolsAtASteadySpeedByTheAirAndTheRoad() throws {
    var heat = MachineTyreHeat()
    (heat.keeps, heat.through) = (0, 0)
    for speed in [10.0, 30] {
      let g = try group(car(tyre: tyre(heat: heat), speed: speed), running: true)
      let long = 2 * Self.radius * heat.width / (2 * Self.radius + heat.width), all = 2 * .pi * Self.radius * heat.width
      var exponent = [0.0, 0, 0, 0]
      run(g, 5) {
        let v = vehicle(g), u = v.speed.x
        let air = 5 + 0.0239 * (0.0263 / long) * pow(u * long / 1.6e-5, 0.805)
        for (i, c) in v.corners.enumerated() {
          let area = c.load / (c.warmth!.pressure * 1e5)
          exponent[i] += Self.tick * (air * (all - area) + heat.road * u.squareRoot() * area) / heat.tread
        }
      }
      XCTAssertEqual(vehicle(g).speed.x, speed, accuracy: 0.001 * speed, "it does not keep its speed")
      for (i, w) in warmth(g).enumerated() {
        let expected = heat.around + (heat.start - heat.around) * exp(-exponent[i]), drop = heat.start - expected
        XCTAssertEqual(w.tread, expected, accuracy: 0.02 * drop, "\(Self.names[i]) at \(speed) m/s")
      }
    }
  }

  func testTheInsideGivesItsHeatThroughToTheTread() throws {
    var heat = MachineTyreHeat()
    (heat.keeps, heat.road, heat.inside) = (0, 0, 3000)
    let g = try group(car(tyre: tyre(heat: heat), speed: 20), running: true)
    let through = heat.through * 2 * .pi * Self.radius * heat.width
    run(g, 2)
    var last = warmth(g), flowed = [0.0, 0, 0, 0]
    let first = last
    run(g, 5) {
      let now = warmth(g)
      for i in 0..<4 { flowed[i] += Self.tick * through * (last[i].inside - last[i].tread + now[i].inside - now[i].tread) / 2 }
      last = now
    }
    for i in 0..<4 {
      let fell = heat.inside * (first[i].inside - last[i].inside)
      XCTAssertGreaterThan(flowed[i], 100, Self.names[i])
      XCTAssertEqual(fell, flowed[i], accuracy: 0.02 * flowed[i], Self.names[i])
    }
  }

  // MARK: Grip and pressure

  /// The way it takes to stop with locked wheels from 100 km/h, its tyres held at `celsius`.
  private func stopping(at celsius: Double) throws -> Double {
    var heat = MachineTyreHeat()
    (heat.start, heat.filled, heat.tread, heat.inside) = (celsius, celsius, 1e12, 1e12)
    let g = try group(car(parallel: false, tyre: tyre(fade: 0.5, heat: heat), speed: 100 / 3.6), running: true)
    g.setControl(Self.brake, 8)
    let from = place(g).position.x
    while vehicle(g).speed.x > 0.02, g.time < 8 { g.advance(Self.tick) }
    XCTAssertLessThan(vehicle(g).speed.x, 0.02, "it does not stop from \(celsius) °C")
    XCTAssertEqual(warmth(g)[0].tread, celsius, accuracy: 0.01)
    return place(g).position.x - from
  }

  func testGripFallsAwayFromTheBestTemperature() throws {
    func hold(_ t: Double) -> Double { 1 / (1 + pow((t - 80) / 137.5, 2)) }
    let best = try stopping(at: 80)
    for celsius in [20.0, 130] {
      let way = try stopping(at: celsius), expected = best / hold(celsius)
      XCTAssertEqual(way, expected, accuracy: 0.01 * expected, "\(celsius) °C")
    }
  }

  func testThePressureFollowsTheGasLaw() throws {
    var heat = MachineTyreHeat()
    (heat.start, heat.filled, heat.inside) = (90, 50, 1e12)
    let g = try group(car(tyre: tyre(heat: heat)), running: false)
    run(g, 0.1)
    let expected = (2 + Self.outside) * (90 + 273.15) / (50 + 273.15) - Self.outside
    for (i, w) in warmth(g).enumerated() {
      XCTAssertEqual(w.inside, 90, accuracy: 0.01, Self.names[i])
      XCTAssertEqual(w.pressure, expected, accuracy: 0.005 * expected, Self.names[i])
    }
  }

  /// The springs take up what the two axles' tyres give differently, so a tyre's give is read at its wheel's middle, not at the frame.
  func testASoftTyreLetsTheStandingCarSinkFurther() throws {
    func stand(_ pressure: Double) throws -> (heights: [Double], loads: [Double]) {
      let g = try group(car(tyre: tyre(pressure: pressure)), running: false)
      run(g, 2)
      let p = place(g)
      let heights = vehicle(g).corners.enumerated().map { i, c in
        (p.position + p.turn.act([i < 2 ? 0 : -Self.base, Self.radius + c.lift, i % 2 == 0 ? -Self.half : Self.half])).y
      }
      return (heights, loads(g))
    }
    let hard = try stand(2), soft = try stand(1.2)
    for i in 0..<4 {
      let n = soft.loads[i]
      let expected = n / (190_000 * (0.2 + 0.8 * 1.2 / 2)) - n / 190_000, sunk = hard.heights[i] - soft.heights[i]
      XCTAssertEqual(sunk, expected, accuracy: 0.02 * expected, Self.names[i])
    }
  }

  func testASoftTyreRollsHarder() throws {
    for pressure in [1.2, 2] {
      let model = car(tyre: tyre(rolling: 0.012, pressure: pressure), speed: 20)
      let g = try group(model, running: true)
      run(g, 1)
      let a = vehicle(g).speed.x
      run(g, 3)
      let slowing = (a - vehicle(g).speed.x) / 3
      let heavy = mass(model) + 4 * 0.75 / (Self.radius * Self.radius)
      let expected = 0.012 * pow(pressure / 2, -0.4) * mass(model) * Self.g / heavy
      XCTAssertEqual(slowing, expected, accuracy: 0.02 * expected, "\(pressure) bar")
    }
  }

  // MARK: Leaning

  /// The angle off its nose at which a car with all its axles tilted by `camber` goes, positive towards +z, and how far its
  /// wheels then lean to the ground, on average. The frame rolls a little on its springs, which adds to the axles' tilt.
  private func drift(camber: Double, lean: Double) throws -> (angle: Double, leaning: Double) {
    let g = try group(car(tyre: tyre(trail: 0, lean: lean), speed: 20, camber: camber), running: true)
    run(g, 4)
    let v = vehicle(g), turn = place(g).turn, axle: SIMD3<Double> = [0, -sin(camber), cos(camber)]
    let leaning = v.corners.reduce(0) { $0 + asin(-turn.act($1.upright.turn.act(axle)).y) / 4 }
    return (atan2(v.speed.z, v.speed.x), leaning)
  }

  func testLeaningWheelsPushToTheSideTheyLeanTo() throws {
    for degrees in [2.0, -4] {
      let camber = degrees * .pi / 180
      let with = try drift(camber: camber, lean: 0.15), without = try drift(camber: camber, lean: 0)
      let expected = 0.15 * with.leaning
      XCTAssertEqual(with.leaning, camber, accuracy: 0.1 * abs(camber), "\(degrees)°: the wheels do not lean as set up")
      XCTAssertEqual(with.angle, expected, accuracy: 0.03 * abs(expected), "\(degrees)°")
      XCTAssertLessThan(abs(without.angle), 0.1 * abs(expected), "\(degrees)° without lean")
    }
  }

  // MARK: Crumbling

  func testALockedWheelBurnsItsRubber() throws {
    let g = try group(car(parallel: false, tyre: MachineTyre(radius: Self.radius, heat: MachineTyreHeat()), speed: 100 / 3.6), running: true)
    g.setControl(Self.brake, 8)
    var contact = [0.0, 0, 0, 0], burns = [0.0, 0, 0, 0]
    run(g, 2) {
      for (i, w) in warmth(g).enumerated() { (contact[i], burns[i]) = (max(contact[i], w.contact), max(burns[i], w.burns)) }
    }
    for i in 0..<4 {
      XCTAssertGreaterThan(contact[i], 200, Self.names[i])
      XCTAssertGreaterThan(burns[i], 0, Self.names[i])
    }
  }

  /// The marks at a tick are those of a run that goes straight there, whatever was looked at or steered before.
  func testAStopLeavesTheSameMarksHoweverOneGetsThere() throws {
    let model = car(parallel: false, tyre: MachineTyre(radius: Self.radius, heat: MachineTyreHeat()), speed: 100 / 3.6)
    func braking(from tick: Int) -> MachineRun.Controls { { t, out in (out[Self.steer], out[Self.brake]) = (0, t < tick ? 0 : 8) } }
    func marks(_ run: MachineRun, _ tick: Int) throws -> [SkidMark] {
      _ = run.reading(at: tick)
      let (trail, count) = try XCTUnwrap(run.marks(at: tick))
      var all = [SkidMark]()
      trail.read(0..<count) { all = Array($0) }
      return all
    }
    let straight = try MachineRun(model, controls: braking(from: 30)), run = try MachineRun(model, controls: braking(from: 60))
    let end = try marks(straight, 180), half = try marks(straight, 90)
    XCTAssertGreaterThan(end.count, 200)
    XCTAssertGreaterThan(half.count, 40)
    XCTAssertEqual(half, Array(end.prefix(half.count)))
    // Four strips, each as long as the way it slid.
    let xs = end.map(\.to.x)
    XCTAssertGreaterThan(xs.max()! - xs.min()!, 20)
    XCTAssertEqual(try marks(run, 50), [])
    let late = try marks(run, 180), trail = run.marks(at: 180)!.trail
    XCTAssertGreaterThan(late.count, 100)
    XCTAssertNotEqual(late, end)
    // Earlier brakes: what was seen of the old marks stays with those who saw it.
    run.steer(braking(from: 30))
    XCTAssertEqual(try marks(run, 180), end)
    XCTAssertFalse(run.marks(at: 180)!.trail === trail)
    var kept = [SkidMark]()
    trail.read(0..<late.count) { kept = Array($0) }
    XCTAssertEqual(kept, late)
    XCTAssertEqual(try marks(run, 90), half)
  }

  func testAStopSmokesTheSameHoweverOneGetsThere() throws {
    let model = car(parallel: false, tyre: MachineTyre(radius: Self.radius, heat: MachineTyreHeat()), speed: 100 / 3.6)
    let braking: MachineRun.Controls = { t, out in (out[Self.steer], out[Self.brake]) = (0, t < 60 ? 0 : 8) }
    func smoke(_ run: MachineRun, _ tick: Int) -> [SmokePuff] {
      _ = run.reading(at: tick)
      var puffs = [SmokePuff]()
      run.smoke(at: tick, into: &puffs)
      return puffs
    }
    let played = try MachineRun(model, controls: braking), jumped = try MachineRun(model, controls: braking)
    let all = stride(from: 0, through: 180, by: 1).map { smoke(played, $0) }
    XCTAssertGreaterThan(all[180].count, 20)
    XCTAssertTrue(all[60].isEmpty, "it rolls until then")
    XCTAssertEqual(smoke(jumped, 180), all[180])
    XCTAssertEqual(smoke(jumped, 120), all[120])
    // It hangs over the way that the car slid, and is gone some seconds after it stands.
    XCTAssertGreaterThan(all[180].map(\.ball.x).max()! - all[180].map(\.ball.x).min()!, 10)
    XCTAssertTrue(all[180].allSatisfy { $0.ball.y > 0 && $0.ball.w > 0 })
    XCTAssertTrue(smoke(jumped, 1200).isEmpty)
  }

  func testARollingWheelInAGentleTurnDoesNotBurn() throws {
    let g = try group(car(parallel: false, tyre: MachineTyre(radius: Self.radius, heat: MachineTyreHeat()), speed: 100 / 3.6), running: true)
    var contact = 0.0, burns = 0.0, turning = 0.0
    for i in 0..<480 {
      g.setControl(Self.steer, 0.01 * min(1, max(0, Double(i) * Self.tick - 1)))
      g.advance(Self.tick)
      for w in warmth(g) { (contact, burns) = (max(contact, w.contact), max(burns, w.burns)) }
      turning = vehicle(g).turning.y
    }
    XCTAssertGreaterThan(abs(turning), 0.02, "it does not turn")
    XCTAssertLessThan(contact, 200)
    XCTAssertEqual(burns, 0)
  }

  // MARK: What changes nothing

  func testWarmthThatCannotMatterChangesNothing() throws {
    var heat = MachineTyreHeat()
    (heat.range, heat.tread, heat.inside, heat.filled) = (1e12, 1e12, 1e12, heat.start)
    let speed = 100 / 3.6
    let a = try group(car(parallel: false, tyre: MachineTyre(radius: Self.radius), speed: speed), running: true)
    let b = try group(car(parallel: false, tyre: MachineTyre(radius: Self.radius, heat: heat), speed: speed), running: true)
    var one = [SIMD3<Double>](), other = [SIMD3<Double>]()
    drive(a) { one.append(place(a).position) }
    drive(b) { other.append(place(b).position) }
    let apart = zip(one, other).map { simd_length($0 - $1) }.max()!
    XCTAssertLessThan(apart, 1e-6)
  }

  func testAShorterStepWarmsTheTyresTheSame() throws {
    let heat = MachineTyreHeat(start: 20)
    var model = car(parallel: false, tyre: MachineTyre(radius: Self.radius, heat: heat), speed: 100 / 3.6)
    let a = try group(model, running: true)
    model.chassis!.longestStep /= 2
    let b = try group(model, running: true)
    drive(a)
    drive(b)
    for (i, (x, y)) in zip(warmth(a), warmth(b)).enumerated() {
      XCTAssertGreaterThan(y.tread - heat.start, 1, Self.names[i])
      XCTAssertEqual(x.tread, y.tread, accuracy: 0.005 * abs(y.tread - heat.start), Self.names[i] + " tread")
      XCTAssertEqual(x.inside, y.inside, accuracy: 0.005 * abs(y.inside - heat.start), Self.names[i] + " inside")
    }
  }

  func testTheSameInputsWarmTheSameAndASavedStateGoesOn() throws {
    let model = car(parallel: false, tyre: MachineTyre(radius: Self.radius, heat: MachineTyreHeat()), speed: 100 / 3.6)
    let a = try group(model, running: true), b = try group(model, running: true), c = try group(model, running: true)
    func go(_ g: MachineGroup, _ ticks: Range<Int>) {
      for i in ticks {
        g.setControl(Self.steer, 0.03 * sin(.pi * Double(i) * Self.tick))
        g.setControl(Self.brake, i < 180 ? 0 : 8)
        g.advance(Self.tick)
      }
    }
    go(a, 0..<240)
    go(b, 0..<240)
    XCTAssertEqual(a.snapshot, b.snapshot, "the same inputs")
    XCTAssertEqual(warmth(a), warmth(b), "the same inputs")
    c.snapshot = a.snapshot
    XCTAssertEqual(warmth(a), warmth(c), "as it was saved")
    go(a, 240..<360)
    go(c, 240..<360)
    XCTAssertEqual(a.snapshot, c.snapshot, "from where it was saved")
    XCTAssertEqual(warmth(a), warmth(c), "from where it was saved")
  }

  // MARK: Cold, and refusals

  func testColdTyresStartAtTheTemperatureAround() throws {
    var heat = MachineTyreHeat()
    heat.cold = Self.cold
    for (on, expected) in [(1.0, 20.0), (0, 50)] {
      var model = car(tyre: tyre(heat: heat))
      model.controls[Self.cold].value = on
      let g = try group(model, running: false)
      for (i, w) in warmth(g).enumerated() {
        XCTAssertEqual(w.tread, expected, accuracy: 1e-9, "\(Self.names[i]) tread, cold \(on)")
        XCTAssertEqual(w.inside, expected, accuracy: 1e-9, "\(Self.names[i]) inside, cold \(on)")
      }
    }
  }

  func testItRefusesATyreThatCannotBe() {
    XCTAssertNoThrow(try MachineGroup(car(tyre: tyre(heat: MachineTyreHeat()))))
    for pressure in [0.1, 20] {
      XCTAssertThrowsError(try MachineGroup(car(tyre: tyre(pressure: pressure))), "\(pressure) bar")
    }
    var heat = MachineTyreHeat()
    heat.tread = 0
    XCTAssertThrowsError(try MachineGroup(car(tyre: tyre(heat: heat))), "no tread")
    heat = MachineTyreHeat()
    heat.cold = 99
    XCTAssertThrowsError(try MachineGroup(car(tyre: tyre(heat: heat))), "no such control")
  }
}
