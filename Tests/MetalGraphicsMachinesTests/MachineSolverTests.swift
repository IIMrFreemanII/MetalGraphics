import MetalGraphicsMachines
import XCTest
import simd

/// The solver against formulas it does not contain.
final class MachineSolverTests: XCTestCase {
  func testFlywheelUnderConstantTorque() throws {
    let s = try MachineSolver(MachineModel(bodies: [.rotor("wheel", inertia: 0.02)], couplings: [.motor(0, torque: 3, speed: 1e12, control: nil)]))
    s.advance(0.5)
    XCTAssertEqual(s.read().speeds[0], 75, accuracy: 1e-6)
    XCTAssertEqual(s.read().positions[0], 18.75, accuracy: 1e-6)
  }

  func testTwistingShaftSwingsAtItsOwnFrequency() throws {
    for k in [2_000.0, 20_000] {
      let s = try MachineSolver(MachineModel(
        bodies: [.rotor("a", inertia: 0.01), .rotor("b", inertia: 0.02)], couplings: [.shaft(0, 1, stiffness: k, damping: 0)]))
      s.setSpeed(0, 2)
      s.setSpeed(1, -1)
      var crossings = [Double](), last = 0.0, step = 0
      while crossings.count < 41 {
        s.advance(5e-5)
        step += 1
        let r = s.read(), twist = r.positions[0] - r.positions[1]
        if last < 0, twist >= 0 { crossings.append(Double(step) * 5e-5 - 5e-5 * twist / (twist - last)) }
        last = twist
      }
      let measured = 40 / (crossings[40] - crossings[0]), exact = (k * (1 / 0.01 + 1 / 0.02)).squareRoot() / (2 * .pi)
      XCTAssertEqual(measured, exact, accuracy: exact * 0.002)
    }
  }

  /// Crank, rod and piston with nothing to slow them.
  static func slider(base: MachineBase? = nil, extra: [MachineCoupling] = [], controls: [MachineControl] = [], speed: Double = 314) -> MachineModel {
    MachineModel(
      base: base,
      bodies: [
        MachineBody("crank", mass: 4, inertia: simd_double3x3(diagonal: [0.02, 0.02, 0.03]), speed: speed),
        MachineBody("rod", on: 0, at: [0, 0.0336, 0], mass: 0.35, center: [0, 0.035, 0], inertia: simd_double3x3(diagonal: [9e-4, 1e-4, 1e-3])),
        MachineBody("piston", slides: true, at: [0, 0.1571, 0], axis: [0, 1, 0], mass: 0.32),
      ],
      couplings: [.rod(1, crank: 0, piston: 2, length: 0.1235)] + extra, controls: controls, gravity: .zero)
  }

  func testCrankKeepsItsEnergyAndThePistonFollows() throws {
    let s = try MachineSolver(Self.slider())
    s.reset(running: true)
    let start = s.motionEnergy
    var worst = 0.0
    for _ in 0..<100 {
      s.advance(0.2)
      worst = max(worst, abs(s.motionEnergy / start - 1))
    }
    let r = s.read(), a = r.positions[0]
    XCTAssertGreaterThan(a / (2 * .pi), 990)
    XCTAssertLessThan(worst, 1e-3)
    let exact = 0.0336 * cos(a) + (0.1235 * 0.1235 - pow(0.0336 * sin(a), 2)).squareRoot() - 0.1571
    XCTAssertEqual(r.positions[2], exact, accuracy: 1e-9)
    // The rod's end is on the piston's pin: its angle from the cylinder's line.
    XCTAssertEqual(sin(r.positions[1] + a), -0.0336 * sin(a) / 0.1235, accuracy: 1e-9)
  }

  func testShakingForceHasItsFirstAndSecondOrder() throws {
    let heavy = 500.0, w = 314.0
    let base = MachineBase(
      mass: heavy, center: .zero, inertia: simd_double3x3(diagonal: [1000, 1000, 1000]), mounts: [MachineMount(at: .zero, stiffness: [1, 1, 1], damping: .zero)])
    let s = try MachineSolver(Self.slider(base: base, extra: [.governor(0, torque: 1e6, gain: w, control: 0)], controls: [MachineControl("speed", 1)]))
    s.reset(running: true)
    s.advance(0.02)
    var first = 0.0, second = 0.0, last = s.baseSpeed.y
    let count = 2000, h = 20 * .pi / w / Double(count)
    for _ in 0..<count {
      let before = s.read().positions[0]
      s.advance(h)
      let v = s.baseSpeed.y, a = (before + s.read().positions[0]) / 2, force = (v - last) / h * (heavy + 4.67)
      last = v
      first += force * cos(a) * 2 / Double(count)
      second += force * cos(2 * a) * 2 / Double(count)
    }
    let r = 0.0336, l = r / 0.1235, up = 0.32 + 0.35 * 0.035 / 0.1235, round = 0.35 - 0.35 * 0.035 / 0.1235
    XCTAssertEqual(first, (up + round) * r * w * w, accuracy: 5)
    XCTAssertEqual(second, up * r * w * w * (l + pow(l, 3) / 4 + 15 * pow(l, 5) / 128), accuracy: 2)
  }

  /// 24 and 47 teeth, module 2 mm, 12 mm wide, 20°.
  static func mesh(backlash: Double = 8e-5, friction: Double = 0.07) -> GearMesh {
    let a = 20 * Double.pi / 180, m = 0.002, r1 = 24 * m / 2, r2 = 47 * m / 2, b1 = r1 * cos(a), b2 = r2 * cos(a)
    let span = (r1 + r2) * sin(a), e1 = (pow(r1 + m, 2) - b1 * b1).squareRoot(), e2 = (pow(r2 + m, 2) - b2 * b2).squareRoot(), pitch = .pi * m * cos(a)
    return GearMesh(0, 1, radii: [b1, b2], backlash: backlash, stiffness: 2.4e8, friction: friction, pitch: pitch, contactRatio: (e1 + e2 - span) / pitch, approach: span - e2, span: span)
  }
  static func pair(_ couplings: [MachineCoupling]) -> MachineModel {
    MachineModel(
      bodies: [.rotor("small", inertia: 1e-3), .rotor("large", at: [0, 0.071, 0], inertia: 3e-3)], couplings: [.gears(mesh())] + couplings,
      controls: [MachineControl("speed", 100)])
  }

  /// A housing starts as its weight presses its mounts, so that a machine at rest stays at rest.
  func testAHousingStartsAtRestOnItsMounts() throws {
    let mounts = [SIMD3<Double>(-0.1, -0.1, -0.05), [0.12, -0.1, -0.05], [-0.1, -0.1, 0.06], [0.12, -0.1, 0.06]].map {
      MachineMount(at: $0, stiffness: SIMD3(repeating: 1.2e5), damping: SIMD3(repeating: 150))
    }
    let base = MachineBase(mass: 20, center: [0.01, 0.1, -0.01], inertia: simd_double3x3(diagonal: [0.5, 0.3, 0.45]), mounts: mounts)
    var model = Self.slider(base: base, extra: [.friction(0, dry: 5, drag: 0.1)])
    model.gravity = [0, -9.81, 0]
    let s = try MachineSolver(model)
    s.reset()
    let start = try XCTUnwrap(s.read().base)
    XCTAssertEqual(start.position.y, -(20 + 0.32 + 0.35 + 4) * 9.81 / 4.8e5, accuracy: 6e-5)
    s.advance(1)
    let later = try XCTUnwrap(s.read().base)
    XCTAssertLessThan(simd_length(later.position - start.position), 1e-5)
    XCTAssertLessThan(s.baseSpeed.max(), 1e-4)
  }

  func testGearsKeepTheirRatioAndLoseLittle() throws {
    let s = try MachineSolver(Self.pair([.governor(0, torque: 100, gain: 1, control: 0), .brake(1, torque: 15, control: nil, grounded: false)]))
    s.advance(0.5)
    let a = s.read()
    var taken = 0.0, given = 0.0, tooth = 0.0
    for _ in 0..<4000 {
      s.advance(5e-5)
      let f = s.read().forces
      tooth += abs(f[0]) / 4000
      taken += abs(f[1]) / 4000
      given += abs(f[2]) / 4000
    }
    let b = s.read()
    XCTAssertEqual((b.positions[0] - a.positions[0]) / (b.positions[1] - a.positions[1]), -47.0 / 24, accuracy: 1e-4)
    XCTAssertEqual(given, 15, accuracy: 1e-9)
    // The force on the teeth is the torque over the base radius.
    XCTAssertEqual(tooth, 15 / Self.mesh().radii.y, accuracy: 15 / Self.mesh().radii.y * 0.01)
    XCTAssertGreaterThan(given / taken * 24 / 47, 0.98)
    XCTAssertLessThan(given / taken * 24 / 47, 0.997)
    XCTAssertEqual(s.unsettled, 0)
  }

  func testFreePlayIsTheBacklash() throws {
    let s = try MachineSolver(Self.pair([.brake(1, torque: 50, control: nil, grounded: false), .motor(0, torque: 0.02, speed: 1e6, control: 0)]))
    var ends = [Double]()
    for way in [0.0001, -0.0001] {
      s.setControl(0, way * 1e4)
      for _ in 0..<400 { s.advance(1e-3) }
      ends.append(s.read().positions[0] * Self.mesh().radii.x + s.read().positions[1] * Self.mesh().radii.y)
    }
    XCTAssertEqual(ends[0] - ends[1], 8e-5, accuracy: 1e-6)
  }

  /// The speed at the end of a step is the one before the brakes have dealt with that step's forces, so it can
  /// be off by half a step's acceleration. Positions are not.
  func testClutchSlipsAboveItsLimitAndHoldsBelow() throws {
    func run(_ torque: Double) throws -> MachineReading {
      let s = try MachineSolver(MachineModel(
        bodies: [.rotor("engine", inertia: 0.02), .rotor("box", inertia: 0.05)],
        couplings: [.motor(0, torque: torque, speed: 1e9, control: nil), .clutch(0, 1, torque: 10, control: nil), .brake(1, torque: 8, control: nil, grounded: false)]))
      s.advance(0.4)
      return s.read()
    }
    func turned(_ torque: Double, _ inertia: Double) -> Double { torque / inertia * 0.4 * 0.4 / 2 }
    // Held by the brake: nothing turns, however long.
    let still = try run(7.9)
    XCTAssertEqual(still.positions[0], 0, accuracy: 1e-6)
    XCTAssertEqual(still.positions[1], 0, accuracy: 1e-6)
    // Turning as one, the clutch would carry 8 + (12.5-8)·0.05/0.07 = 11.2: too much, so it slips.
    let slipping = try run(12.5)
    XCTAssertEqual(slipping.positions[0], turned(2.5, 0.02), accuracy: 0.01)
    XCTAssertEqual(slipping.positions[1], turned(2, 0.05), accuracy: 0.01)
    let together = try run(10)
    XCTAssertEqual(together.positions[0], turned(2, 0.07), accuracy: 0.01)
    XCTAssertEqual(together.positions[0], together.positions[1], accuracy: 1e-6)
  }

  func testFreewheelDrivesOneWay() throws {
    let s = try MachineSolver(MachineModel(
      bodies: [.rotor("ring", inertia: 0.01), .rotor("crank", inertia: 0.03)],
      couplings: [.motor(0, torque: 4, speed: 100, control: 0), .freewheel(0, drives: 1), .friction(0, dry: 0.5, drag: 0)], controls: [MachineControl("on", 1)]))
    s.advance(0.5)
    let driven = s.read()
    XCTAssertEqual(driven.positions[0], driven.positions[1], accuracy: 1e-6)
    XCTAssertGreaterThan(driven.speeds[1], 10)
    s.setControl(0, 0)
    s.advance(2)
    let free = s.read()
    XCTAssertEqual(free.speeds[0], 0, accuracy: 0.01)
    XCTAssertEqual(free.positions[1] - driven.positions[1], driven.speeds[1] * 2, accuracy: 0.05)
  }

  func testValveFollowsItsCamAndSitsOnItsSeat() throws {
    let lift = CamLift(height: 0.2, center: 2, duration: 2.2)
    let s = try MachineSolver(MachineModel(
      bodies: [.rotor("cam", inertia: 1e-3), .rotor("rocker", at: [0.1, 0, 0], inertia: 3e-5), MachineBody("valve", slides: true, axis: [0, -1, 0], mass: 0.08)],
      couplings: [
        .governor(0, torque: 100, gain: 1, control: 0), .cam(0, follower: 1, lift: lift, stiffness: 4e4, damping: 3),
        .push(1, slide: 2, arm: 0.04, angle: -0.1, lash: 1e-4, stiffness: 3e7, damping: 300),
        .stop(2, limit: 0, above: false, stiffness: 6e7, damping: 900), .spring(2, rate: 34_000, preload: 300, damping: 4),
      ], controls: [MachineControl("speed", 100)]))
    s.advance(0.05)
    var highest = 0.0, lowest = 0.0, worst = 0.0
    for _ in 0..<2000 {
      s.advance(5e-5)
      let r = s.read()
      highest = max(highest, r.positions[2])
      lowest = min(lowest, r.positions[2])
      worst = max(worst, abs(r.positions[2] - max(0, 0.04 * (sin(lift.value(r.positions[0]).lift - 0.1) + sin(0.1)) - 1e-4)))
    }
    XCTAssertEqual(highest, 0.04 * 2 * sin(0.1) - 1e-4, accuracy: 5e-5)
    XCTAssertGreaterThan(lowest, -2e-5)
    XCTAssertLessThan(worst, 1.2e-4)
    XCTAssertEqual(s.unsettled, 0)
  }

  /// Whatever its fullness a cam's speed is the slope of its lift, and it starts and ends without a jump in speed or push.
  func testAFullCamIsSmooth() {
    for full in [0, 1, 1.5] {
      let lift = CamLift(height: 0.008, center: 1, duration: 2.4, fullness: full), d = 1e-6
      var most = 0.0
      for i in 0...300 {
        let a = -0.5 + Double(i) / 100, (y, slope) = lift.value(a)
        XCTAssertEqual(slope, (lift.value(a + d).lift - lift.value(a - d).lift) / (2 * d), accuracy: 1e-7)
        most = max(most, y)
      }
      XCTAssertEqual(most, 0.008, accuracy: 1e-9)
      XCTAssertLessThan(abs(lift.value(1 - 1.2 + 1e-3).slope), 1e-6)
    }
    // The nose of the full one bends less, so a flat follower can ride it.
    func bend(_ full: Double) -> Double { -CamLift(height: 1, center: 0, duration: 2, fullness: full).value(1e-4).slope / 1e-4 }
    XCTAssertEqual(bend(0), 6, accuracy: 1e-3)
    XCTAssertEqual(bend(1), 4, accuracy: 1e-3)
  }

  /// A belt turns wheels the same way by their radii. Each length gives as a spring: of two, one is pulled and one let go.
  func testABeltTurnsAndGives() throws {
    let r = 0.03, k = 1e6
    let s = try MachineSolver(MachineModel(
      bodies: [.rotor("crank", inertia: 0.05), .rotor("cam", at: [0, 0.3, 0], inertia: 1e-3), .rotor("other cam", at: [0.1, 0.3, 0], axis: [0, 0, -1], inertia: 1e-3)],
      couplings: [
        .governor(0, torque: 200, gain: 5, control: 0), .belt(0, 1, radii: [r, 2 * r], stiffness: k, damping: 200), .belt(1, 2, radii: [2 * r, 2 * r], stiffness: k, damping: 200),
        .belt(2, 0, radii: [2 * r, r], stiffness: k, damping: 200), .friction(1, dry: 12, drag: 0),
      ], controls: [MachineControl("speed", 100)]))
    s.advance(1)
    let u = s.read()
    XCTAssertGreaterThan(u.positions[0], 400)
    XCTAssertEqual(u.positions[1], u.positions[0] / 2, accuracy: 0.01)
    XCTAssertEqual(u.positions[2], -u.positions[0] / 2, accuracy: 0.01)
    // 12 N·m at 60 mm: one length straight from the crank, and two behind each other by way of the other cam.
    let pull = 12 / (2 * r), lag = (u.positions[0] * r - u.positions[1] * 2 * r)
    XCTAssertEqual(lag, pull / (k + k / 2), accuracy: pull / k * 0.02)
    XCTAssertThrowsError(try MachineSolver(MachineModel(
      bodies: [.rotor("one", inertia: 1), .rotor("two", axis: [1, 0, 0], inertia: 1)], couplings: [.belt(0, 1, radii: [1, 1], stiffness: 1, damping: 0)])))
  }

  func testWhatCannotWorkIsRefusedByName() throws {
    func message(_ model: MachineModel) -> String {
      do {
        _ = try MachineSolver(model)
        return ""
      } catch { return error.localizedDescription }
    }
    var short = Self.slider()
    short.couplings = [.rod(1, crank: 0, piston: 2, length: 0.03)]
    XCTAssertTrue(message(short).contains("rod is too short"), message(short))
    var tight = Self.pair([])
    var teeth = Self.mesh()
    teeth.offset = 1e-3
    tight.couplings = [.gears(teeth)]
    XCTAssertTrue(message(tight).contains("overlap"), message(tight))
    var light = Self.pair([])
    light.bodies[1].inertia = simd_double3x3(0)
    light.bodies[1].mass = 0
    XCTAssertTrue(message(light).contains("large has no mass"), message(light))
  }

  func testRunsRepeatBitForBitAndKeepWhatCameBeforeAChange() throws {
    let model = Self.pair([.governor(0, torque: 5, gain: 1, control: 0), .brake(1, torque: 3, control: nil, grounded: false)])
    let steady: MachineRun.Controls = { _, out in out[0] = 100 }
    let change: MachineRun.Controls = { tick, out in out[0] = tick < 40 ? 100 : 20 }
    let run = try MachineRun(model, controls: steady), other = try MachineRun(model, controls: change)
    let far = run.reading(at: 90).reading, early = run.reading(at: 40).reading
    XCTAssertEqual(run.reading(at: 90).reading, far)
    run.steer(change)
    XCTAssertEqual(run.known, 40)
    XCTAssertEqual(run.reading(at: 40).reading, early)
    XCTAssertEqual(run.reading(at: 90).reading, other.reading(at: 90).reading)
    XCTAssertNotEqual(run.reading(at: 90).reading, far)
    // The way from one tick to the next ends where the next one is.
    let part = run.reading(at: 50, part: 0.5).reading, next = run.reading(at: 51).reading, now = run.reading(at: 50).reading
    XCTAssertGreaterThan(part.positions[0], now.positions[0])
    XCTAssertLessThan(part.positions[0], next.positions[0])
    XCTAssertEqual(part.positions[0], (now.positions[0] + next.positions[0]) / 2, accuracy: 0.02)
  }

  /// A switch for colours does not set a drive of minutes back to its start.
  func testAControlThatIsOnlyDrawnKeepsAllThatIsKnown() throws {
    var model = Self.pair([.governor(0, torque: 5, gain: 1, control: 0)])
    model.controls = [MachineControl("speed", 100), MachineControl("colours", 0)]
    model.drawn = [1]
    let run = try MachineRun(model, controls: { _, out in (out[0], out[1]) = (100, 0) })
    let far = run.reading(at: 90).reading
    run.steer { _, out in (out[0], out[1]) = (100, 1) }
    XCTAssertEqual(run.known, 90)
    XCTAssertEqual(run.reading(at: 90).reading, far)
    run.steer { tick, out in (out[0], out[1]) = (tick < 40 ? 100 : 20, 1) }
    XCTAssertEqual(run.known, 40)
  }

  func testALongWayIsGoneInTheBackground() throws {
    let run = try MachineRun(Self.pair([.governor(0, torque: 5, gain: 1, control: 0)]))
    let arrived = expectation(description: "arrived")
    let first = run.reading(at: 6000, patience: 0.002) { if $0 >= 6000 { arrived.fulfill() } }
    XCTAssertLessThan(first.tick, 6000)
    XCTAssertNotNil(run.catchingUp)
    wait(for: [arrived], timeout: 60)
    XCTAssertEqual(run.reading(at: 6000, patience: 0).tick, 6000)
    XCTAssertNil(run.catchingUp)
  }

  /// A machine that already runs is kept at its speed for the first third of the time it has run, so that a load
  /// does not stop an engine before its first charge has burnt.
  func testARunningMachineIsKeptAtItsSpeedAtFirst() throws {
    let model = MachineModel(
      bodies: [.rotor("wheel", inertia: 0.02), .rotor("loose", inertia: 0.02)], couplings: [.brake(0, torque: 1, control: 0, grounded: false)],
      controls: [MachineControl("load", 0.5)], settle: 1.5)
    var kept = model
    kept.bodies[0].speed = 100
    let r = try MachineRun(kept).reading(at: 0).reading
    XCTAssertEqual(r.speeds[0], 100 - 0.5 / 0.02 * 1, accuracy: 0.05)
    XCTAssertEqual(r.speeds[1], 0)
  }

  func testTimeScaleSlowsTheMachineAndNotItsPhysics() throws {
    var model = Self.slider(speed: 100)
    model.controls = [MachineControl("Time Scale", 1)]
    model.timeScale = 0
    let real = try MachineRun(model), slow = try MachineRun(model, controls: { _, out in out[0] = 0.01 })
    let a = real.reading(at: 1).reading, b = slow.reading(at: 100).reading
    XCTAssertEqual(a.time, b.time, accuracy: 1e-9)
    XCTAssertEqual(a.positions[0], b.positions[0], accuracy: 1e-5)
  }

  /// A crank with its rod and piston, two gears, a cam, a rocker and a valve, over a spread of step sizes.
  func testHalfTheStepChangesLittle() throws {
    func run(_ turn: Double) throws -> (Double, Double) {
      var model = Self.slider(speed: 200)
      model.bodies.append(.rotor("wheel", at: [0, 0.071, 0], inertia: 3e-3, speed: -200 * 24.0 / 47))
      var mesh = Self.mesh()
      mesh.second = 3
      model.couplings += [.gears(mesh), .brake(3, torque: 4, control: nil, grounded: false), .motor(0, torque: 6, speed: 1e6, control: nil)]
      model.largestTurn = turn * .pi / 180
      model.longestStep = 5e-5 * turn / 0.5
      let s = try MachineSolver(model)
      s.reset(running: true)
      s.advance(0.25)
      return (s.read().speeds[0], s.read().positions[3])
    }
    let coarse = try run(0.5), fine = try run(0.25), finest = try run(0.125)
    XCTAssertEqual(coarse.0, fine.0, accuracy: abs(fine.0) * 0.01)
    XCTAssertEqual(coarse.1, fine.1, accuracy: abs(fine.1) * 0.01)
    XCTAssertEqual(fine.0, finest.0, accuracy: abs(fine.0) * 0.005)
  }

  /// It turns the other way with both numbers negative, and stops driving at its speed.
  func testAMotorTurnsEitherWay() throws {
    for way in [1.0, -1] {
      let s = try MachineSolver(MachineModel(bodies: [.rotor("wheel", inertia: 0.02)], couplings: [.motor(0, torque: 3 * way, speed: 50 * way, control: nil)]))
      s.advance(5)
      XCTAssertEqual(s.read().speeds[0], 50 * way, accuracy: 0.01)
    }
    XCTAssertThrowsError(try MachineSolver(MachineModel(bodies: [.rotor("wheel", inertia: 0.02)], couplings: [.motor(0, torque: -3, speed: 50, control: nil)])))
  }

  /// 399 cc without friction or heat to its walls.
  static func cylinder(_ change: (inout MachineCylinder) -> Void = { _ in }) -> MachineCylinder {
    var c = MachineCylinder(crank: 0, piston: 2, bore: 0.087, compression: 8.5)
    (c.tuning.heat, c.tuning.friction, c.tuning.frictionPressure, c.tuning.frictionSpeed, c.tuning.frictionSquare) = (0, 0, 0, 0, 0)
    change(&c)
    return c
  }

  /// Air shut in and pressed together without losing heat: its heat capacity rises as it warms, and it gives all of the work back.
  func testAirIsPressedTogetherByTheFormula() throws {
    var model = Self.slider(extra: [.cylinder(Self.cylinder { $0.tuning.limit = 0 })], speed: 150)
    model.bodies[0].position = .pi
    let s = try MachineSolver(model)
    s.reset(running: true)
    let start = s.motionEnergy + s.gasEnergy(0)
    s.advance(1)
    // cv dT / T = -R dv / v, with cv = 700 + 0.13 T.
    var hot = 600.0
    for _ in 0..<50 { hot -= (700 * log(hot / 300) + 0.13 * (hot - 300) - 287 * log(8.5)) / (700 / hot + 0.13) }
    let formula = 1e5 * 8.5 * hot / 300
    XCTAssertEqual(s.takeEnergy(0).peak, formula, accuracy: formula * 0.005)
    // Back at the bottom, wherever that is now, the crank and the air have what they began with.
    while cos(s.read().positions[0]) > -0.99999 { s.advance(1e-5) }
    XCTAssertEqual(s.motionEnergy + s.gasEnergy(0), start, accuracy: start * 0.002)
  }

  /// The slider as a four-stroke engine: a cam at half its speed and a valve on each lobe.
  private static func engine(_ load: Double, _ change: (inout MachineCylinder) -> Void = { _ in }) -> MachineModel {
    var model = slider(speed: 314)
    model.bodies[0].inertia = simd_double3x3(diagonal: [0.02, 0.02, 0.06])
    let turn = Double.pi / 180
    for (i, times) in [(330.0, 640.0), (115.0, 390.0)].enumerated() {
      model.bodies.append(.rotor("cam \(i)", inertia: 1e-3, speed: 157))
      model.bodies.append(MachineBody("valve \(i)", slides: true, axis: [0, -1, 0], mass: 0.05))
      let cam = 3 + 2 * i, valve = cam + 1
      model.couplings += [
        .governor(cam, torque: 1000, gain: 157, control: 0),
        .cam(cam, follower: valve, lift: CamLift(height: 0.009, center: (times.0 + times.1) / 4 * turn, duration: (times.1 - times.0) / 2 * turn), stiffness: 3e7, damping: 300),
        .stop(valve, limit: 0, above: false, stiffness: 6e7, damping: 900), .spring(valve, rate: 34_000, preload: 300, damping: 4),
      ]
    }
    model.couplings += [
      .governor(0, torque: load, gain: 314, control: 0),
      .cylinder(cylinder { c in
        (c.intake, c.exhaust, c.tuning.heat) = (4, 6, 1)
        change(&c)
      }),
    ]
    model.controls = [MachineControl("speed", 1), MachineControl("ignition", 1)]
    return model
  }

  /// The air in a pipe swings against the space before a shut valve as a mass on a spring does.
  func testAirSwingsInItsPipeByTheFormula() throws {
    var model = Self.engine(400) {
      $0.runner = MachinePipe(length: 0.3, area: 1e-3, loss: 0)
      $0.plenum = 6e-5
      $0.tuning.limit = 0
    }
    model.manifold = MachineManifold(throat: 0.1, volume: 0.02)
    let s = try MachineSolver(model)
    s.reset(running: true)
    s.advance(0.1)
    while s.read().positions[4] > 1e-4 { s.advance(1e-5) }
    while s.read().positions[4] < 1e-4 {
      s.advance(1e-5)
      if s.read().cylinders[0].intake > 1e5 { break }
    }
    var last = 1e5 + 1, crossings = [Double]()
    while s.read().positions[4] < 1e-4 {
      s.advance(1e-5)
      let p = s.read().cylinders[0].intake
      if last < 1e5, p >= 1e5 { crossings.append(s.read().time - 1e-5 * (p - 1e5) / (p - last)) }
      last = p
    }
    // Half of the pipe's air counts to the space at either end. The air stays as warm as outside.
    let before = 6e-5 + 0.15 * 1e-3, chamber = 0.02 + 0.15 * 1e-3
    let period = 2 * Double.pi / (287 * 300 * 1e-3 / 0.3 * (1 / before + 1 / chamber)).squareRoot()
    XCTAssertGreaterThan(crossings.count, 2)
    XCTAssertEqual((crossings.last! - crossings[0]) / Double(crossings.count - 1), period, accuracy: period * 0.02)
  }

  /// Of two that are at the top together one fires a turn later: with its cams a half turn on it gives the same.
  func testTheLaterOfTwoGivesTheSame() throws {
    func torque(_ late: Bool) throws -> Double {
      var model = Self.engine(400) {
        $0.runner = MachinePipe(length: 0.3, area: 1e-3)
        $0.header = MachinePipe(length: 0.8, area: 1.2e-3)
        ($0.plenum, $0.valves, $0.phase) = (6e-5, 2, late ? 360 : 0)
      }
      model.manifold = MachineManifold(throat: 0.05, volume: 2e-3)
      if late { for k in model.couplings.indices { if case .cam(let a, let b, var lift, let c, let d) = model.couplings[k] {
        lift.center += .pi
        model.couplings[k] = .cam(a, follower: b, lift: lift, stiffness: c, damping: d)
      } } }
      let s = try MachineSolver(model)
      s.reset(running: true)
      s.advance(0.4)
      _ = s.takeEnergy(0)
      s.advance(0.2)
      return s.takeEnergy(0).work
    }
    let one = try torque(false), other = try torque(true)
    XCTAssertGreaterThan(one, 1000)
    XCTAssertEqual(other, one, accuracy: one * 0.01)
    var alone = Self.engine(400) { $0.runner = MachinePipe(length: 0.3, area: 1e-3) }
    XCTAssertThrowsError(try MachineSolver(alone), "a pipe that starts from nowhere")
    alone.manifold = MachineManifold(throat: 0.05, volume: 2e-3)
    XCTAssertNoThrow(try MachineSolver(alone))
  }

  /// A crankpin that points down is half a turn from the top either way. A hair to one side or the other changes nothing.
  func testAPinThatPointsDownFiresHalfATurnOn() throws {
    func burning(_ aside: Double) throws -> [Bool] {
      let from = Self.engine(100) { _ in }, rod = from.couplings.lazy.compactMap { if case .rod(let r, _, _, _) = $0 { r } else { nil } }.first!
      var model = from
      let place = model.bodies[rod].place, up = simd_length(place)
      model.bodies[rod].place = SIMD3(aside, -up, place.z)
      for i in model.bodies.indices where model.bodies[i].slides && model.bodies[i].name.contains("piston") { model.bodies[i].place.y -= 2 * up }
      let s = try MachineSolver(model)
      s.reset(running: true)
      return (0..<240).map { _ in s.advance(1e-3); return s.read().cylinders[0].burning }
    }
    let one = try burning(1e-12)
    XCTAssertTrue(one.contains(true))
    XCTAssertEqual(try burning(-1e-12), one)
  }

  /// What the fuel gives goes into work, the walls and the exhaust, and all the work reaches the crankshaft's brake.
  func testFuelBecomesWorkHeatAndExhaust() throws {
    try balance(Self.engine(400) { $0.ignition = 1 })
    var piped = Self.engine(400) {
      ($0.ignition, $0.plenum) = (1, 6e-5)
      $0.runner = MachinePipe(length: 0.3, area: 1e-3)
      $0.header = MachinePipe(length: 0.8, area: 1.2e-3)
    }
    piped.manifold = MachineManifold(throat: 0.05, volume: 2e-3)
    try balance(piped)
  }
  private func balance(_ model: MachineModel) throws {
    let s = try MachineSolver(model)
    s.reset(running: true)
    s.advance(0.4)
    _ = s.takeEnergy(0)
    var held = 0.0
    let h = 2e-5, count = 50, before = s.gasEnergy(0), moved = s.motionEnergy
    let brake = 9
    for _ in 0..<count * Int((4 * Double.pi / 314 / h / Double(count) * 10).rounded()) {
      s.advance(h)
      let r = s.read()
      held -= r.forces[brake] * r.speeds[0] * h
    }
    let e = s.takeEnergy(0)
    XCTAssertGreaterThan(e.heat, 5000)
    XCTAssertEqual(e.heat, e.work + e.wall + e.exhaust + s.gasEnergy(0) - before, accuracy: e.heat * 0.01)
    // Below what an engine of this compression could do at best.
    XCTAssertLessThan(e.work / e.heat, 1 - pow(8.5, -0.35))
    XCTAssertGreaterThan(e.work / e.heat, 0.3)
    XCTAssertEqual(held + s.motionEnergy - moved, e.work, accuracy: e.work * 0.03, "work on the piston and at the shaft")
    // Nothing burns without a spark, or above the speed it is cut at.
    s.setControl(1, 0)
    s.advance(0.1)
    _ = s.takeEnergy(0)
    s.advance(0.1)
    XCTAssertEqual(s.takeEnergy(0).heat, 0)
    let cut = try MachineSolver(Self.engine(400) { $0.tuning.limit = 2500 })
    cut.reset(running: true)
    cut.advance(0.2)
    XCTAssertEqual(cut.takeEnergy(0).heat, 0)
  }

  /// With its throttle nearly shut an engine draws its own exhaust back in. It has no oxygen left: no more burns than new air allows.
  func testExhaustThatComesBackDoesNotBurnAgain() throws {
    var model = Self.engine(400) {
      $0.plenum = 6e-5
      $0.runner = MachinePipe(length: 0.3, area: 1e-3)
    }
    let throat = 0.05, idle = 0.005
    model.manifold = MachineManifold(throat: throat, volume: 5e-4, idle: idle, throttle: 2)
    model.controls.append(MachineControl("throttle", 0))
    let s = try MachineSolver(model)
    s.reset(running: true)
    s.advance(1)
    _ = s.takeEnergy(0)
    s.advance(1)
    // Air at the speed of sound through the gap: the most that can come in.
    let k = 1.35, most = .pi * throat * throat / 4 * idle * 0.8 * 1e5 * (k / (287 * 293) * pow(2 / (k + 1), (k + 1) / (k - 1))).squareRoot()
    let heat = s.takeEnergy(0).heat
    XCTAssertLessThan(heat, most / 15 * 44e6 * 0.93)
    XCTAssertGreaterThan(heat, most / 15 * 44e6 * 0.93 * 0.4)
  }

  /// An engine that stands is as cold as the air: nothing pushes its piston away. Burning warms its walls.
  func testAnEngineStartsCold() throws {
    var model = Self.slider(extra: [.friction(0, dry: 0.01, drag: 0), .cylinder(Self.cylinder { $0.tuning.heat = 1 })])
    model.bodies[0].position = 1.5
    let s = try MachineSolver(model)
    s.reset()
    s.advance(5)
    XCTAssertEqual(s.read().positions[0], 1.5, accuracy: 1e-6)
    XCTAssertEqual(s.read().cylinders[0].pressure, 1e5, accuracy: 1)
  }
}
