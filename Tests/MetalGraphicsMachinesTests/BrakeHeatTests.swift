import XCTest
import simd

@testable import MetalGraphicsMachines

/// A brake's disc and pads against formulas.
final class BrakeHeatTests: XCTestCase {
  private static let radius = 0.289, half = 0.68, base = 2.3, tick = 1.0 / 120, fast = 100 / 3.6
  private static let names = ["front left", "front right", "rear left", "rear right"]
  /// Controls of the car.
  private static let steer = 0, brake = 1, second = 2
  private static let rack = 12, whole = 625.0
  /// The control of a stop at about 0.8 g.
  private static let hard = 0.575
  private static let disc = MachineDisc(mass: 2.3, area: 0.071, across: 0.24)

  // MARK: The car

  /// The car of `ChassisSolverTests` with parallel arms, 625 kg with 48% of it on the front. `split` gives every wheel a second brake
  /// on its own control, with that much of the torque.
  private func car(disc: MachineDisc? = BrakeHeatTests.disc, speed: Double = 0, rolling: Double = 0.012, split: Double = 0) -> MachineModel {
    var wheels = [MachineBody](), lowers = [MachineBody](), uppers = [MachineBody](), corners = [MachineCorner]()
    for i in 0..<4 {
      let front = i < 2, s: Double = i % 2 == 0 ? -1 : 1, x = front ? 0 : -Self.base, name = Self.names[i]
      let rod = x + (front ? -0.11 : 0.12), out = (Self.half - 0.10) * s, torque = front ? 850.0 : 420
      wheels.append(.rotor(name, at: [x, Self.radius, Self.half * s], mass: 20, inertia: 0.75))
      let arm = simd_double3x3(diagonal: [0.02, 0.02, 0.002])
      lowers.append(MachineBody(name + " lower", at: [x, 0.17, 0.30 * s], axis: [1, 0, 0], mass: 3, center: [0, 0, 0.14 * s], inertia: arm))
      uppers.append(MachineBody(name + " upper", at: [x, 0.36, 0.30 * s], axis: [1, 0, 0], mass: 2, center: [0, 0, 0.12 * s], inertia: arm))
      var brakes = [MachineWheelBrake(torque * (1 - split), control: Self.brake)]
      if split > 0 { brakes.append(MachineWheelBrake(torque * split, control: Self.second)) }
      corners.append(MachineCorner(
        wheel: i, lower: 4 + i, upper: 8 + i, lowerBall: [x, 0.17, out], upperBall: [x, 0.36, out], rodOuter: [rod, 0.22, out],
        rodInner: [rod, 0.22, 0.30 * s], steers: front, mass: 12, center: [x, Self.radius, (Self.half - 0.03) * s],
        inertia: simd_double3x3(diagonal: [0.1, 0.1, 0.1]),
        spring: MachineCoilover(
          top: [x, 0.52, 0.40 * s], bottom: [x, 0.165, (Self.half - 0.16) * s], rate: front ? 42000 : 36000, bump: front ? 3200 : 2800,
          rebound: front ? 3200 : 2800),
        tyre: MachineTyre(radius: Self.radius, rolling: rolling), brakes: brakes, disc: disc))
    }
    let chassis = MachineChassis(
      mass: 474, center: [0, 0.43, 0], inertia: simd_double3x3(diagonal: [110, 560, 520]), corners: corners,
      bars: [MachineBar(0, 1, rate: 6000), MachineBar(2, 3, rate: 1000)],
      rack: MachineRack(Self.rack, control: Self.steer, travel: 0.06, reach: 0.0075), speed: [speed, 0, 0])
    let slide = MachineBody("rack", slides: true, at: [-0.11, 0.22, 0], axis: [0, 0, 1], mass: 3)
    var model = MachineModel(
      chassis: chassis, bodies: wheels + lowers + uppers + [slide], couplings: [],
      controls: [MachineControl("steer", 0), MachineControl("brake", 0), MachineControl("second", 0)])
    // The frame's middle goes where it puts 48% of all on the front.
    var moment = corners.reduce(0) { $0 + $1.mass * $1.center.x }
    for b in model.bodies { moment += b.mass * (b.place.x + b.center.x) }
    model.chassis!.center.x = (-0.52 * Self.base * Self.whole - moment) / chassis.mass
    return model
  }

  private func group(_ model: MachineModel, running: Bool = true) throws -> MachineGroup {
    let g = try MachineGroup(model)
    g.reset(running: running)
    return g
  }

  private func run(_ g: MachineGroup, _ seconds: Double, step: Double = BrakeHeatTests.tick, _ each: () -> Void = {}) {
    for _ in 0..<Int((seconds / step).rounded()) {
      g.advance(step)
      each()
    }
  }

  private func vehicle(_ g: MachineGroup) -> MachineVehicle { g.read().vehicle! }
  private func place(_ g: MachineGroup) -> SIMD3<Double> { g.read().base!.position }
  private func discs(_ g: MachineGroup) -> [MachineVehicle.Disc] { vehicle(g).corners.map { $0.disc! } }

  /// Brakes until it stands. The way and the time it takes.
  @discardableResult
  private func stop(_ g: MachineGroup, _ control: Double, step: Double = BrakeHeatTests.tick, _ each: () -> Void = {}) -> (way: Double, time: Double) {
    let from = place(g).x, start = g.time
    g.setControl(Self.brake, control)
    while vehicle(g).speed.x > 0.05, g.time - start < 12 {
      g.advance(step)
      each()
    }
    XCTAssertLessThan(vehicle(g).speed.x, 0.05, "it does not stop")
    return (place(g).x - from, g.time - start)
  }

  private func heaviness(_ t: Double) -> Double { 449 * (1 + 0.1 * (t - 20) / 480) }

  // MARK: Where the heat goes

  func testHeatIsNeitherLostNorMade() throws {
    let g = try group(car(speed: Self.fast))
    g.setControl(Self.brake, Self.hard)
    run(g, 1.5)
    g.setControl(Self.brake, 0)
    run(g, 3)
    stop(g, 0.4)
    run(g, 2)
    for (i, d) in discs(g).enumerated() {
      let a = Self.disc.start - 20, b = d.celsius - 20
      let kept = Self.disc.mass * 449 * (b - a + 0.1 / 480 * (b * b - a * a) / 2)
      XCTAssertGreaterThan(d.made, 10_000, Self.names[i])
      XCTAssertEqual(d.made - d.given, kept, accuracy: 0.001 * d.made, Self.names[i])
    }
  }

  func testAllTheWorkOfAStopLandsInTheDiscs() throws {
    let g = try group(car(speed: Self.fast, rolling: 0))
    func energy() -> Double {
      let v = vehicle(g).speed, w = g.read().speeds
      return Self.whole * simd_length_squared(v) / 2 + (0..<4).reduce(0) { $0 + 0.75 * w[$1] * w[$1] / 2 }
    }
    let before = energy(), step = 1.0 / 480
    var slipped = 0.0, slowest = 1.0, last = 0.0
    stop(g, Self.hard, step: step) {
      let v = vehicle(g)
      let power = v.corners.reduce(0) { $0 - simd_dot($1.force, $1.slip) }
      slipped += step * (last + power) / 2
      last = power
      if v.speed.x > 3 { for i in 0..<4 { slowest = min(slowest, abs(g.read().speeds[i]) * Self.radius / v.speed.x) } }
    }
    XCTAssertGreaterThan(slowest, 0.7, "a wheel locks")
    let lost = before - energy(), taken = discs(g).reduce(0) { $0 + $1.made } / Self.disc.keeps
    XCTAssertEqual(taken, lost - slipped, accuracy: 0.01 * (lost - slipped))
  }

  // MARK: Cooling

  private func cooled(_ t: Double, speed: Double) -> Double {
    let d = Self.disc, h = max(8, 0.7 * 0.026 / d.across * pow(1.17 * speed * d.across / 1.8e-5, 0.55))
    let glow = d.glows * 5.670374e-8 * (pow(t + 273.15, 4) - pow(d.around + 273.15, 4))
    return -d.area * (h * (t - d.around) + glow) / (d.mass * heaviness(t))
  }

  private func assertCools(speed: Double) throws {
    var disc = Self.disc
    disc.start = 300
    let g = try group(car(disc: disc, speed: speed, rolling: 0), running: speed > 0)
    var expected = 300.0
    let h = Self.tick
    run(g, 10) {
      let u = abs(vehicle(g).speed.x)
      let a = cooled(expected, speed: u), b = cooled(expected + h * a / 2, speed: u), c = cooled(expected + h * b / 2, speed: u)
      expected += h * (a + 2 * b + 2 * c + cooled(expected + h * c, speed: u)) / 6
    }
    XCTAssertEqual(vehicle(g).speed.x, speed, accuracy: 0.001 * speed + 0.01, "it does not keep its speed")
    for (i, d) in discs(g).enumerated() {
      XCTAssertEqual(d.celsius, expected, accuracy: 0.02 * (300 - expected), "\(Self.names[i]) at \(speed) m/s")
    }
  }

  func testAHotDiscCoolsOnARollingCar() throws { try assertCools(speed: Self.fast) }
  func testAHotDiscCoolsOnAStandingCar() throws { try assertCools(speed: 0) }

  // MARK: Pads

  func testThePadsHoldBetterWarmAndFadeHot() throws {
    var slowing = [Double]()
    for start in [20.0, 400, 700] {
      var disc = Self.disc
      (disc.mass, disc.start) = (1e9, start)
      let g = try group(car(disc: disc, speed: Self.fast, rolling: 0))
      g.setControl(Self.brake, 0.2)
      run(g, 0.5)
      let a = vehicle(g).speed.x
      run(g, 2)
      slowing.append((a - vehicle(g).speed.x) / 2)
    }
    XCTAssertEqual(slowing[1] / slowing[0], 1.1, accuracy: 0.011, "400 °C")
    XCTAssertEqual(slowing[2] / slowing[0], 1.1 * 2 / 3, accuracy: 0.01 * 1.1 * 2 / 3, "700 °C")
  }

  // MARK: Stops

  func testOneStopWarmsTheDiscs() throws {
    let g = try group(car(speed: Self.fast))
    let took = stop(g, Self.hard), slowing = Self.fast / took.time / 9.81
    XCTAssertEqual(slowing, 0.8, accuracy: 0.05, "the set-up")
    for (i, d) in discs(g).enumerated() {
      let expected = i < 2 ? 70.0 : 35
      XCTAssertEqual(d.celsius - 20, expected, accuracy: 0.15 * expected, Self.names[i])
    }
  }

  /// Ten stops, one every 7 s. Each stop, and the rest of its 7 s at 100 km/h, are new cars whose discs start as warm as the last left them.
  func testTenStopsFadeTheBrakes() throws {
    var warm = [20.0, 20, 20, 20], ways = [Double](), front = [Double]()
    func drive(_ speed: Double) throws -> MachineGroup {
      var model = car(speed: speed)
      for i in 0..<4 { model.chassis!.corners[i].disc!.start = warm[i] }
      return try group(model)
    }
    for n in 1...10 {
      let g = try drive(Self.fast), took = stop(g, Self.hard)
      warm = discs(g).map(\.celsius)
      ways.append(took.way)
      front.append(warm[0])
      guard n < 10 else { break }
      let rest = try drive(Self.fast)
      run(rest, 7 - took.time)
      warm = discs(rest).map(\.celsius)
    }
    XCTAssertGreaterThan(front[9], 500)
    XCTAssertLessThan(front[9], 650)
    XCTAssertGreaterThan(ways[9], ways.min()!)
  }

  // MARK: What changes nothing

  /// Coasting, a turn each way with the brakes on lightly, then hard.
  private func drive(_ g: MachineGroup, _ ticks: Range<Int> = 0..<420, _ each: () -> Void = {}) {
    for i in ticks {
      let t = Double(i) * Self.tick
      g.setControl(Self.steer, t < 0.5 || t > 2.5 ? 0 : 0.02 * sin(.pi * (t - 0.5)))
      let control = t < 0.5 ? 0 : t < 2 ? 0.15 : Self.hard
      g.setControl(Self.brake, control)
      g.setControl(Self.second, control)
      g.advance(Self.tick)
      each()
    }
  }

  func testTwoBrakesOnAWheelAreOneWithTheirSum() throws {
    let one = try group(car(speed: Self.fast)), two = try group(car(speed: Self.fast, split: 0.3))
    drive(one)
    drive(two)
    XCTAssertEqual(simd_length(place(one) - place(two)), 0, accuracy: 1e-6)
    for (i, (a, b)) in zip(discs(one), discs(two)).enumerated() {
      XCTAssertGreaterThan(a.celsius, 40, Self.names[i])
      XCTAssertEqual(a.celsius, b.celsius, accuracy: 1e-6, Self.names[i])
    }
  }

  func testAShorterStepWarmsTheDiscsTheSame() throws {
    var model = car(speed: Self.fast)
    let a = try group(model)
    model.chassis!.longestStep /= 2
    let b = try group(model)
    drive(a)
    drive(b)
    for (i, (x, y)) in zip(discs(a), discs(b)).enumerated() {
      XCTAssertEqual(x.celsius, y.celsius, accuracy: 0.005 * (y.celsius - 20), Self.names[i])
    }
  }

  func testTheSameInputsWarmTheSameAndASavedStateGoesOn() throws {
    let model = car(speed: Self.fast)
    let a = try group(model), b = try group(model), c = try group(model)
    drive(a, 0..<180)
    drive(b, 0..<180)
    XCTAssertEqual(a.snapshot.map(\.bitPattern), b.snapshot.map(\.bitPattern), "the same inputs")
    c.snapshot = a.snapshot
    XCTAssertEqual(discs(a), discs(c), "as it was saved")
    drive(a, 180..<420)
    drive(c, 180..<420)
    XCTAssertEqual(a.snapshot.map(\.bitPattern), c.snapshot.map(\.bitPattern), "from where it was saved")
    XCTAssertEqual(discs(a), discs(c), "from where it was saved")
  }

  func testADiscThatNeverChangesDrivesAsNone() throws {
    var disc = Self.disc
    (disc.mass, disc.gains, disc.fades) = (1e12, 0, 0)
    let a = try group(car(disc: nil, speed: Self.fast)), b = try group(car(disc: disc, speed: Self.fast))
    XCTAssertNil(vehicle(a).corners[0].disc)
    var one = [SIMD3<Double>](), other = [SIMD3<Double>]()
    drive(a) { one.append(place(a)) }
    drive(b) { other.append(place(b)) }
    let apart = zip(one, other).map { simd_length($0 - $1) }.max()!
    XCTAssertLessThan(apart, 1e-6)
  }

  func testItRefusesABrakeThatCannotBe() {
    XCTAssertNoThrow(try MachineGroup(car()))
    var disc = Self.disc
    disc.mass = 0
    XCTAssertThrowsError(try MachineGroup(car(disc: disc)), "no mass")
    disc = Self.disc
    disc.area = 0
    XCTAssertThrowsError(try MachineGroup(car(disc: disc)), "no area")
    disc = Self.disc
    disc.fades = 1.5
    XCTAssertThrowsError(try MachineGroup(car(disc: disc)), "fades more than it holds")
  }
}
