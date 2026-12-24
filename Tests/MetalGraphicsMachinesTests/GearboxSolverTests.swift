import MetalGraphicsMachines
import XCTest
import simd

/// Dogs, drum, clutch, road and rider, alone and as a gearbox of five speeds without its shapes.
final class GearboxSolverTests: XCTestCase {
  static let turn = Double.pi / 180, rpm = 2 * Double.pi / 60

  // MARK: One part at a time

  func testAClutchBringsTwoFlywheelsTogether() throws {
    let one = 0.05, two = 0.02, w = 100.0, both = one * two / (one + two)
    // Its lever half way leaves half of its torque.
    let s = try MachineSolver(MachineModel(
      bodies: [.rotor("a", inertia: one), .rotor("b", inertia: two)], couplings: [.pulledClutch(0, 1, torque: 20, drag: 0.5, control: 0)],
      controls: [MachineControl("lever", 0.5)]))
    s.setSpeed(0, w)
    let start = s.motionEnergy, time = both * w / 10
    s.advance(time * 0.98)
    XCTAssertGreaterThan(s.read().speeds[0] - s.read().speeds[1], 1)
    s.advance(time * 0.04)
    XCTAssertEqual(s.read().speeds[0], s.read().speeds[1], accuracy: 1e-9)
    XCTAssertEqual(start - s.motionEnergy, both * w * w / 2, accuracy: both * w * w / 2 * 1e-3)
    // Pulled all the way only the oil drags.
    s.setControl(0, 1)
    s.setSpeed(0, w)
    let before = s.read().speeds[1]
    s.advance(0.01)
    XCTAssertEqual((s.read().speeds[1] - before) * two / 0.01, 0.5, accuracy: 1e-3)
  }

  func testRollingToAStopFollowsTheFormula() throws {
    let mass = 249.0, reach = 0.12, drag = 0.6, rolling = 0.015, from = 30.0
    let s = try MachineSolver(MachineModel(
      bodies: [.rotor("shaft", inertia: 1e-3)], couplings: [.road(MachineRoad(0, mass: mass, reach: reach, drag: drag, rolling: rolling))]))
    s.setSpeed(0, from / reach)
    let force = mass * 9.81 * rolling, still = (force / (0.6 * drag)).squareRoot(), all = mass + 1e-3 / (reach * reach)
    let quick = (force * 0.6 * drag).squareRoot() / all
    for _ in 0..<5 {
      s.advance(8)
      let exact = still * tan(max(0, atan(from / still) - quick * s.time))
      XCTAssertEqual(try XCTUnwrap(s.read().road), exact, accuracy: from * 2e-4, "\(s.time)")
    }
    s.advance(200)
    XCTAssertEqual(try XCTUnwrap(s.read().road), 0, accuracy: 1e-9)
  }

  func testAHillHoldsAndRollsBack() throws {
    let s = try MachineSolver(MachineModel(
      bodies: [.rotor("shaft", inertia: 1e-3)], couplings: [.road(MachineRoad(0, mass: 200, reach: 0.1, rolling: 0.015, hill: 0, brake: 1))],
      controls: [MachineControl("hill", 20), MachineControl("brake", 1)]))
    s.advance(1)
    XCTAssertEqual(s.read().positions[0], 0, accuracy: 1e-9)
    s.setControl(1, 0)
    s.advance(1)
    let rise = 0.2 / (1.04).squareRoot()
    XCTAssertEqual(try XCTUnwrap(s.read().road), -9.81 * (rise - 0.015), accuracy: 0.01)
  }

  /// A gear that turns past its shaft at `speed`, and a slide pushed into it with 100 N from where their faces meet.
  private func dogs(speed: Double, undercut: Double = 0, more: [MachineBody] = [], extra: [MachineCoupling] = [], controls: [MachineControl] = []) throws -> MachineSolver {
    var model = MachineModel(
      bodies: [.rotor("gear", inertia: 0.5), .rotor("shaft", inertia: 5), MachineBody("slide", slides: true, axis: [0, 0, 1], mass: 0.5)] + more,
      couplings: [.dogs(MachineDogs(0, on: 1, slide: 2, count: 5, play: 20 * Self.turn, radius: 0.025, from: 0.002, undercut: undercut * Self.turn, number: 1)),
        .stop(2, limit: 0.006, above: true, stiffness: 1e7, damping: 300)] + extra, controls: controls)
    model.gravity = [0, 0, 200]
    let s = try MachineSolver(model)
    // Half a pitch off: face to face.
    s.setPosition(0, 36 * Self.turn)
    s.setPosition(2, 0.002)
    s.setSpeed(0, speed)
    return s
  }

  func testDogsCatchBelowASpeedAndRattleAbove() throws {
    func passes(_ speed: Double) throws -> Double {
      let s = try dogs(speed: speed)
      while s.read().gear == 0, s.time < 2 { s.advance(1e-4) }
      XCTAssertEqual(s.unsettled, 0, "\(speed)")
      return s.time * speed / (72 * Self.turn)
    }
    // Half a millimetre at 200 m/s² takes 2.2 ms, in which the play of 20° passes at 156 rad/s.
    for slow in [5.0, 20, 60] { XCTAssertLessThan(try passes(slow), 1, "\(slow)") }
    for fast in [250.0, 500] { XCTAssertGreaterThan(try passes(fast), 5, "\(fast)") }
    // Once in they knock about in their play, and in the end are one.
    let s = try dogs(speed: 20)
    s.advance(0.5)
    XCTAssertEqual(0.5 * s.read().speeds[0] + 5 * s.read().speeds[1], 0.5 * 20, accuracy: 0.05)
    s.advance(6)
    XCTAssertEqual(s.read().speeds[0], s.read().speeds[1], accuracy: 0.25)
  }

  func testDogsHaveTheirFreePlay() throws {
    let ends = try [1.0, -1].map { way in
      let s = try dogs(speed: 0, extra: [.brake(1, torque: 500, control: nil, grounded: false), .motor(0, torque: 5 * way, speed: 1e6 * way, control: nil)])
      s.setPosition(0, 0)
      s.advance(3)
      return s.read().positions[0]
    }
    // The flanks give by 5 N·m on 6e4 N·m a radian.
    XCTAssertEqual((ends[0] - ends[1]) / Self.turn, 20 + 2 * 5 / 6e4 / Self.turn, accuracy: 0.002)
  }

  func testUndercutHoldsAGearInUnderLoad() throws {
    for (undercut, stays) in [(3.0, true), (0, false)] {
      // 100 N·m on them hold with 320 N of friction, and 210 N more where they lean.
      // Both slides weigh 100 N the way in.
      let s = try dogs(
        speed: 0, undercut: undercut, more: [MachineBody("push", slides: true, axis: [0, 0, 1], mass: 0.5)],
        extra: [
          .brake(1, torque: 500, control: nil, grounded: false), .motor(0, torque: 100, speed: 1e6, control: nil),
          .shaft(2, 3, stiffness: 1e5, damping: 20), .motor(3, torque: -620, speed: -1e6, control: 0),
        ], controls: [MachineControl("push", 0)])
      s.setPosition(0, 0)
      s.advance(0.3)
      XCTAssertEqual(s.read().gear, 1)
      s.setControl(0, 1)
      s.advance(0.1)
      XCTAssertEqual(s.read().gear == 1, stays, "\(undercut)")
    }
  }

  func testWhatCannotWorkIsRefusedByName() {
    func refused(_ bodies: [MachineBody], _ c: MachineCoupling, _ part: String, file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertThrowsError(try MachineSolver(MachineModel(bodies: bodies, couplings: [c], controls: [MachineControl("a", 0)])), file: file, line: line) {
        XCTAssertTrue($0.localizedDescription.contains(part), $0.localizedDescription, file: file, line: line)
      }
    }
    let gear = MachineBody.rotor("gear", inertia: 1), shaft = MachineBody.rotor("shaft", inertia: 1), fork = MachineBody("fork", slides: true, mass: 1)
    refused([gear, shaft, fork], .dogs(MachineDogs(0, on: 1, slide: 2, count: 6, play: 1, radius: 0.02, from: 0.002)), "no room")
    refused([gear, shaft, fork], .dogs(MachineDogs(0, on: 1, slide: 1, count: 6, play: 0.2, radius: 0.02, from: 0.002)), "shaft turns")
    refused([shaft, fork], .groove(0, slide: 1, path: GroovePath([.init(1, 0), .init(0, 0)]), play: 0, stiffness: 1e6, damping: 0.1), "groove shaft fork")
    refused([shaft], .notches(0, at: [0], torque: 1), "notches shaft")
    refused([shaft, gear], .ratchet(0, drum: 1, step: 1, ratio: 3, lead: 0.6, start: 0), "ratchet shaft gear")
    refused([shaft], .road(MachineRoad(0, mass: 0, reach: 1)), "road shaft")
    refused([shaft, gear], .pulledClutch(0, 1, torque: 1, drag: 2, control: 0), "clutch shaft gear")
  }

  // MARK: The whole box

  struct Box {
    var model: MachineModel
    let motor, input, output, bike, drum, lever: Int
    let forks: [Int]
  }
  enum C { static let speed = 0, clutch = 1, up = 2, down = 3, rider = 4, gear = 5, hill = 6, brake = 7 }
  static let pairs: [(driving: Double, driven: Double)] = [(14, 33), (18, 28), (21, 25), (24, 22), (27, 21)], primary = 77.0 / 30
  static let notches = [-30.0, 0, 30, 90, 150, 210], gears = [1, 0, 2, 3, 4, 5]

  static func mesh(_ a: Int, _ b: Int, _ z1: Double, _ z2: Double) -> MachineCoupling {
    let al = 20 * Double.pi / 180, m = 0.0025, r1 = z1 * m / 2, r2 = z2 * m / 2, b1 = r1 * cos(al), b2 = r2 * cos(al), span = (r1 + r2) * sin(al)
    let e1 = (pow(r1 + m, 2) - b1 * b1).squareRoot(), e2 = (pow(r2 + m, 2) - b2 * b2).squareRoot(), p = Double.pi * m * cos(al)
    return .gears(GearMesh(
      a, b, radii: [b1, b2], backlash: 8e-5, stiffness: 2.8e8, friction: 0.07, pitch: p, contactRatio: (e1 + e2 - span) / p, approach: span - e2, span: span))
  }
  static func box() -> Box {
    var m = MachineModel(bodies: [], couplings: [], controls: ["speed", "clutch", "up", "down", "rider", "gear", "hill", "brake"].map { MachineControl($0, 0) }, gravity: .zero)
    func add(_ b: MachineBody) -> Int {
      m.bodies.append(b)
      return m.bodies.count - 1
    }
    let motor = add(.rotor("motor", inertia: 0.03)), hub = add(.rotor("primary", inertia: 3e-3)), basket = add(.rotor("basket", inertia: 3e-3))
    let input = add(.rotor("input", inertia: 1.5e-3)), output = add(.rotor("output", inertia: 2e-3)), bike = add(.rotor("bike", inertia: 0.02))
    m.couplings = [
      .governor(motor, torque: 60, gain: 1, control: C.speed), mesh(motor, hub, 30, 77), .shaft(hub, basket, stiffness: 3000, damping: 2),
      .pulledClutch(basket, input, torque: 120, drag: 0.4, control: C.clutch), .shaft(output, bike, stiffness: 2000, damping: 3),
      .road(MachineRoad(bike, mass: 249, reach: 0.3276 / 2.75, drag: 0.6, rolling: 0.015, hill: C.hill, brake: C.brake)),
    ]
    var free = [Int]()
    for (i, p) in pairs.enumerated() {
      let f = add(.rotor("gear \(i + 1)", inertia: i < 3 ? 5e-4 : 3e-4))
      free.append(f)
      m.couplings += [i < 3 ? mesh(input, f, p.driving, p.driven) : mesh(f, output, p.driving, p.driven), .friction(f, dry: 0, drag: 1e-4)]
    }
    let forks = ["A", "B", "C"].map { add(MachineBody("fork " + $0, slides: true, axis: [0, 0, 1], mass: 0.7)) }
    let drum = add(.rotor("drum", inertia: 3e-4)), lever = add(.rotor("lever", inertia: 1.5e-3))
    func dog(_ gear: Int, _ shaft: Int, _ slide: Int, _ way: Double) -> MachineCoupling {
      .dogs(MachineDogs(free[gear - 1], on: shaft, slide: slide, count: 5, play: 20 * turn, radius: 0.025, from: 0.002 * way, undercut: 3 * turn, number: gear))
    }
    m.couplings += [dog(1, output, forks[0], -1), dog(3, output, forks[0], 1), dog(2, output, forks[1], 1), dog(4, input, forks[2], -1), dog(5, input, forks[2], 1)]
    let paths: [[(Double, Double)]] = [
      [(-30, -6), (-26, -6), (-6, 0), (66, 0), (86, 6), (94, 6), (114, 0)], [(6, 0), (26, 6), (34, 6), (54, 0)],
      [(126, 0), (146, -6), (154, -6), (174, 0), (186, 0), (206, 6), (210, 6)],
    ]
    for (i, p) in paths.enumerated() {
      m.couplings += [
        .groove(drum, slide: forks[i], path: GroovePath(p.map { .init($0.0 * turn, $0.1 * 1e-3) }), play: 2e-4, stiffness: 1e7, damping: 0.2),
        .friction(forks[i], dry: 4, drag: 5),
      ]
    }
    m.couplings += [
      .notches(drum, at: notches.map { $0 * turn }, torque: 1.2), .friction(drum, dry: 0.15, drag: 0.002),
      .ratchet(lever, drum: drum, step: 60 * turn, ratio: 3, lead: 4 * turn, start: -30 * turn), .spring(lever, rate: 14, preload: 0, damping: 0.12),
      .motor(lever, torque: 14, speed: 12, control: C.up), .motor(lever, torque: -14, speed: -12, control: C.down),
      .stop(lever, limit: 22 * turn, above: true, stiffness: 5000, damping: 3), .stop(lever, limit: -22 * turn, above: false, stiffness: 5000, damping: 3),
      .friction(input, dry: 0.05, drag: 2e-4), .friction(output, dry: 0.05, drag: 2e-4), .friction(motor, dry: 0.1, drag: 1e-4),
      .rider(MachineRider(
        engine: motor, output: bike, drum: drum, lever: lever,
        places: zip(notches, gears).map { .init($0 * turn, gear: $1, ratio: $1 == 0 ? 0 : primary * pairs[$1 - 1].driven / pairs[$1 - 1].driving) },
        on: C.rider, gear: C.gear, clutch: C.clutch, up: C.up, down: C.down, throttle: nil, low: 500 * rpm, high: 1200 * rpm)),
    ]
    return Box(model: m, motor: motor, input: input, output: output, bike: bike, drum: drum, lever: lever, forks: forks)
  }
  private func press(_ s: MachineSolver, _ way: Int) {
    s.setControl(way, 1)
    s.advance(0.12)
    s.setControl(way, 0)
    s.advance(0.15)
  }

  func testEveryGearByHandHasTheRatioOfItsTeeth() throws {
    let box = Self.box(), s = try MachineSolver(box.model)
    s.setControl(C.speed, 1500 * Self.rpm)
    s.advance(0.5)
    s.setControl(C.clutch, 1)
    s.advance(0.1)
    XCTAssertEqual(s.read().gear, 0)
    for gear in [1, 2, 3, 4, 5, 4, 3, 2, 1] {
      s.setControl(C.clutch, 1)
      s.advance(0.08)
      press(s, gear > (s.read().gear ?? 0) && s.read().gear != 0 ? C.up : C.down)
      XCTAssertEqual(s.read().gear, gear)
      for i in 1...20 {
        s.setControl(C.clutch, 1 - Double(i) / 20)
        s.advance(0.1)
      }
      let a = s.read()
      s.advance(1)
      let b = s.read(), p = Self.pairs[gear - 1]
      // Never further apart than the play of the dogs and a little for the teeth and the shafts' twist.
      let driven = (b.positions[box.motor] - a.positions[box.motor]) / (Self.primary * p.driven / p.driving)
      XCTAssertGreaterThan(driven, 20)
      XCTAssertEqual(b.positions[box.bike] - a.positions[box.bike], driven, accuracy: 21.5 * Self.turn, "\(gear)")
    }
    XCTAssertEqual(s.unsettled, 0)
  }

  func testTheDrumRestsInItsNotchesWithOneGearAtMost() throws {
    let box = Self.box()
    func forks(at angle: Double) -> [Double] {
      box.model.couplings.compactMap { if case .groove(_, _, let path, _, _, _) = $0 { path.value(angle * Self.turn).place } else { nil } }
    }
    let ways = [(0, -1.0, 1), (0, 1, 3), (1, 1, 2), (2, -1, 4), (2, 1, 5)]
    for i in 0...480 {
      let angle = -30 + Double(i) / 2, at = forks(at: angle)
      // With the grooves' free play, and as far as their faces.
      let meeting = ways.filter { at[$0.0] * $0.1 > 0.0018 }
      XCTAssertLessThanOrEqual(meeting.count, 1, "\(angle)")
      if let i = Self.notches.firstIndex(of: angle) { XCTAssertEqual(meeting.first?.2 ?? 0, Self.gears[i]) }
    }
    // On the tip between two it would stay, as anything on a tip.
    for angle in stride(from: -28.0, to: 210, by: 11) where ![-15.0, 15, 60, 120, 180].contains(where: { abs($0 - angle) < 3 }) {
      let s = try MachineSolver(box.model)
      s.setPosition(box.drum, angle * Self.turn)
      for (f, place) in zip(box.forks, forks(at: angle)) { s.setPosition(f, place) }
      // Turning slowly, so that no dog stays on a face.
      s.setControl(C.speed, 200 * Self.rpm)
      s.setControl(C.clutch, 0.8)
      s.advance(0.6)
      let r = s.read(), rest = r.positions[box.drum] / Self.turn
      let near = Self.notches.enumerated().min { abs($0.1 - rest) < abs($1.1 - rest) }!
      XCTAssertEqual(rest, near.1, accuracy: 3, "\(angle)")
      XCTAssertEqual(r.gear, Self.gears[near.0], "\(angle)")
    }
  }

  func testRiderTakesEveryGearAtAnySpeed() throws {
    for speed in [1500.0, 3000, 6000] {
      let box = Self.box(), s = try MachineSolver(box.model)
      s.setControl(C.speed, speed * Self.rpm)
      s.setControl(C.rider, 1)
      s.advance(0.5)
      for gear in [1, 2, 3, 4, 5, 2, 0] {
        s.setControl(C.gear, Double(gear))
        s.advance(1.2)
        XCTAssertEqual(s.read().gear, gear, "\(speed)")
        s.advance(1.8)
        XCTAssertEqual(try XCTUnwrap(s.read().ridden[C.clutch]), 0, accuracy: 1e-6, "\(speed) in \(gear)")
      }
      XCTAssertEqual(s.unsettled, 0, "\(speed)")
      // Whoever takes over has the controls again.
      s.setControl(C.rider, 0)
      s.advance(0.01)
      XCTAssertTrue(s.read().ridden.isEmpty)
    }
  }

  func testPullingAwayKeepsTheBooks() throws {
    let box = Self.box()
    let s = try MachineSolver(box.model)
    s.setControl(C.speed, 3000 * Self.rpm)
    s.setControl(C.clutch, 1)
    s.advance(0.6)
    press(s, C.down)
    let clutch = box.model.couplings.firstIndex { if case .pulledClutch = $0 { true } else { false } }!
    let start = s.motionEnergy, h = 2e-5
    var given = 0.0, heat = 0.0, road = 0.0, last = s.read()
    for i in 0..<100_000 {
      s.setControl(C.clutch, max(0, 1 - Double(i) / 25_000))
      s.advance(h)
      let r = s.read()
      func mean(_ b: Int) -> Double { (r.speeds[b] + last.speeds[b]) / 2 }
      given += r.forces[0] * mean(box.motor) * h
      heat += abs(r.forces[clutch] * (mean(2) - mean(box.input))) * h
      let v = abs(mean(box.bike)) * 0.3276 / 2.75
      road += (249 * 9.81 * 0.015 + 0.6 * 0.6 * v * v) * v * h
      for c in box.model.couplings {
        if case .friction(let b, let dry, let drag) = c { road += (dry + drag * abs(mean(b))) * abs(mean(b)) * h }
      }
      last = r
    }
    let gained = s.motionEnergy - start
    XCTAssertGreaterThan(gained, 2000)
    XCTAssertGreaterThan(heat, 1000)
    // The teeth's own friction takes the rest: no more than 2% for each of the two pairs.
    let missing = given - gained - heat - road
    XCTAssertGreaterThan(missing, 0)
    XCTAssertLessThan(missing, given * 0.03)
  }

  func testAShiftRepeatsAndChangesLittleWithHalfTheStep() throws {
    func ride(_ step: Double) throws -> (MachineSolver, Box) {
      var box = Self.box()
      box.model.longestStep = step
      let s = try MachineSolver(box.model)
      s.setControl(C.speed, 2500 * Self.rpm)
      s.setControl(C.rider, 1)
      for gear in [1, 2, 3] {
        s.setControl(C.gear, Double(gear))
        s.advance(2.5)
      }
      return (s, box)
    }
    let (a, box) = try ride(5e-5), (b, _) = try ride(5e-5), (c, _) = try ride(2.5e-5)
    XCTAssertEqual(a.snapshot, b.snapshot)
    XCTAssertEqual(try XCTUnwrap(a.read().road), try XCTUnwrap(c.read().road), accuracy: 0.01 * abs(try XCTUnwrap(a.read().road)))
    XCTAssertEqual(a.read().positions[box.bike], c.read().positions[box.bike], accuracy: abs(a.read().positions[box.bike]) * 0.01)
  }

  func testARunKeepsAShiftWhenItSeeks() throws {
    let model = Self.box().model
    let run = try MachineRun(model) { tick, out in
      for i in 0..<8 { out[i] = 0 }
      out[C.speed] = 2000 * Self.rpm
      out[C.rider] = 1
      out[C.gear] = tick < 60 ? 0 : tick < 240 ? 1 : 2
    }
    let end = run.reading(at: 420).reading
    XCTAssertEqual(end.gear, 2)
    let middle = run.reading(at: 90).reading
    XCTAssertEqual(run.reading(at: 420).reading.positions, end.positions)
    XCTAssertEqual(run.reading(at: 90).reading.ridden, middle.ridden)
    let again = try MachineRun(model) { tick, out in
      for i in 0..<8 { out[i] = 0 }
      out[C.speed] = 2000 * Self.rpm
      out[C.rider] = 1
      out[C.gear] = tick < 60 ? 0 : tick < 240 ? 1 : 2
    }
    XCTAssertEqual(again.reading(at: 420).reading.positions, end.positions)
  }
}
