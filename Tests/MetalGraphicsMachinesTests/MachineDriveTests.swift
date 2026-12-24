import XCTest
import simd

@testable import MetalGraphicsMachines

/// The way a driver sees, and what they do with it: on a vehicle that is only a point with wheels, so that each rule shows by itself.
final class MachineDriveTests: XCTestCase {
  private typealias V = SIMD3<Double>
  private static let up = V(0, 1, 0)

  func testALineGoesThroughItsPoints() {
    let points: [V] = [[0, 0, 0], [0, 0, 20], [10, 0, 30], [30, 0, 25]]
    for closed in [false, true] {
      let line = MachinePath(points, closed: closed).line(0.2)
      for p in points { XCTAssertLessThan(line.map { simd_distance($0, p) }.min()!, 1e-9) }
      let around = closed ? line + [line[0], line[1]] : line
      // No jump in its way, nor in how it bends.
      var last: (way: V, bend: V)?
      for (a, b) in zip(around, around.dropFirst()) {
        XCTAssertLessThan(simd_distance(a, b), 0.35)
        let way = simd_normalize(b - a)
        if let l = last {
          let bend = (way - l.way) / simd_distance(a, b)
          XCTAssertLessThan(simd_length(way - l.way), 0.06)
          if l.bend != .zero { XCTAssertLessThan(simd_length(bend - l.bend), 0.05) }
          last = (way, bend)
        } else { last = (way, .zero) }
      }
    }
    // Two points are a straight line, and points that repeat count once.
    let straight = MachinePath([[0, 0, 0], [0, 0, 0], [3, 0, 4]]).line(0.5)
    XCTAssertEqual(straight.count, 11)
    XCTAssertLessThan(simd_distance(straight[5], [1.5, 0, 2]), 1e-12)
  }

  private func circle(_ radius: Double, _ count: Int = 24) -> MachinePath {
    // To the left, seen from above: from +z towards +x.
    MachinePath((0..<count).map { i in
      let a = Double(i) * 2 * .pi / Double(count)
      return V(radius * (1 - cos(a)), 0, radius * sin(a))
    }, closed: true)
  }

  func testACourseKnowsItsBendsAndHowFastTheyGo() throws {
    let c = try DriveCourse(circle(20), up: Self.up, side: 6, stop: 5)
    XCTAssertEqual(c.length, 2 * .pi * 20, accuracy: 0.05)
    for s in stride(from: 0.0, to: c.length, by: 7) {
      XCTAssertEqual(c.bend(s), 1 / 20, accuracy: 5e-4)
      XCTAssertEqual(c.fast(s), (6 * 20 as Double).squareRoot(), accuracy: 0.06)
    }
    // A metre inside the circle is a metre to its left.
    let near = c.follow(c.nearest([1, 0, 0]), [1, 0, 0], up: Self.up)
    XCTAssertEqual(near.aside, 1, accuracy: 0.01)
    XCTAssertEqual(near.s, 0, accuracy: 0.15)
    // Along it the place goes on and begins again.
    let past = c.follow(c.length - 0.1, V(20 * (1 - cos(0.02)), 0, 20 * sin(0.02)), up: Self.up)
    XCTAssertEqual(past.s, 0.4, accuracy: 0.02)
  }

  func testItBrakesForWhatComes() throws {
    // 60 m straight, a bend of 10 m to the left, and to an end.
    var points: [V] = [[0, 0, 0], [0, 0, 20], [0, 0, 40], [0, 0, 60]]
    points += (1...6).map { i in
      let a = Double(i) * .pi / 12
      return V(10 * (1 - cos(a)), 0, 60 + 10 * sin(a))
    }
    points += [[30, 0, 70], [50, 0, 70]]
    let c = try DriveCourse(MachinePath(points), up: Self.up, side: 6, stop: 5)
    let slow = stride(from: 55.0, to: 80, by: 0.5).map(c.fast).min()!
    XCTAssertEqual(slow, (6 * 10 as Double).squareRoot(), accuracy: 0.8)
    XCTAssertEqual(c.fast(c.length), 0, accuracy: 1e-9)
    XCTAssertEqual(c.fast(c.length - 10), (2 * 5 * 10 as Double).squareRoot(), accuracy: 0.3)
    // Nowhere does it have to brake harder than it may.
    for s in stride(from: 0.0, to: c.length - 0.5, by: 0.25) {
      XCTAssertLessThan((pow(c.fast(s), 2) - pow(c.fast(s + 0.25), 2)) / 0.5, 5.4, "at \(s) m")
    }
    XCTAssertThrowsError(try DriveCourse(MachinePath([[0, 0, 0]]), up: Self.up, side: 6, stop: 5))
    XCTAssertThrowsError(try DriveCourse(MachinePath([[0, 0, 0], [0, 0, 0.1]]), up: Self.up, side: 6, stop: 5))
  }

  /// A vehicle of 600 kg whose wheels roll where they point, an engine that turns by itself or with them, and a stick that takes its time.
  private struct Toy {
    static let driver = MachineDriver(
      on: 0, speed: 1, unit: 1, throttle: 2, brake: 3, clutch: 4, gear: 5, steering: 6, starter: 7, engine: 0,
      gears: [.init(1, ratio: 45), .init(2, ratio: 25), .init(3, ratio: 17), .init(4, ratio: 12)], low: 110, high: 240, easy: 310, hard: 660)
    var mind = [Double](repeating: 0, count: Drive.size), given = [1, 15.0, 0, 0, 0, 0, 0, 0]
    var place = V.zero, heading = 0.0, speed = 0.0, engine = 0.0, gear = 0, moving = 0.0, turning = 0.0, shifts = 0
    var hill = 0.0
    /// How much the vehicle turns by itself for each metre.
    var pulls = 0.0

    mutating func step(_ course: DriveCourse?, waiting: Bool = false, _ h: Double = 0.001) {
      let d = Self.driver, way = V(sin(heading), 0, cos(heading)), knows = Drive.Knows(base: 2.3, steers: -0.55, stops: 11)
      mind.withUnsafeMutableBufferPointer { m in
        given.withUnsafeBufferPointer { g in
          Drive.go(d, .init(engine: engine, gear: gear, speed: speed, place: place, way: way, turning: turning), knows, course, up: up, waiting: waiting, mind: m.baseAddress!, given: g.baseAddress!, h)
        }
      }
      let wants = Int(mind[Drive.gear]), clutch = 1 - mind[Drive.clutch]
      if wants != gear {
        moving += h
        // Only with the clutch pulled does the stick move.
        if mind[Drive.clutch] > 0.9, moving > 0.12 { (gear, moving, shifts) = (wants, 0, shifts + 1) }
      }
      let ratio = d.gears.first { $0.number == gear }?.ratio ?? 0
      var torque = 120 * mind[Drive.throttle] - 0.03 * engine
      if engine < 80 { torque += mind[Drive.starter] > 0 ? 40 : 6 }
      let slip = engine - speed * ratio, carried = ratio == 0 ? 0 : max(-200 * clutch, min(200 * clutch, slip * 20))
      engine = max(0, engine + (torque - carried) / 0.12 * h)
      let brake = 600 * 11 * mind[Drive.brake]
      var force = carried * ratio - 0.4 * speed * speed - 60 - 600 * 9.81 * hill
      if speed > 0 || force > brake { force -= brake } else { force = 0 }
      speed = max(0, speed + force / 600 * h)
      turning = speed * (tan(mind[Drive.steering] * -0.55) / 2.3 + pulls)
      heading += turning * h
      place += V(sin(heading), 0, cos(heading)) * (speed * h)
    }
  }

  func testTheyPullAwayShiftAndHoldASpeed() {
    var toy = Toy()
    toy.given[1] = 25
    // Before the first tick they stand on the brake with the clutch pulled.
    for _ in 0..<500 { toy.step(nil, waiting: true) }
    XCTAssertEqual(toy.speed, 0)
    XCTAssertEqual(toy.mind[Drive.clutch], 1)
    var best = 0, last = [Double]()
    for i in 0..<30_000 {
      toy.step(nil)
      best = max(best, toy.gear)
      if i > 25_000 { last.append(toy.speed) }
    }
    XCTAssertEqual(best, 4)
    XCTAssertEqual(toy.shifts, 4, "It goes through each gear once.")
    XCTAssertEqual(last.min()!, 25, accuracy: 0.15)
    XCTAssertEqual(last.max()!, 25, accuracy: 0.15)
    // The wheel is not theirs without a path.
    toy.given[6] = 0.3
    toy.step(nil)
    XCTAssertEqual(toy.mind[Drive.steering], 0.3)
    // Slower, up a hill: they shift down and hold it.
    (toy.given[1], toy.given[6], toy.hill) = (8, 0, 0.08)
    for _ in 0..<15_000 { toy.step(nil) }
    XCTAssertLessThan(toy.gear, 4)
    XCTAssertEqual(toy.speed, 8, accuracy: 0.2)
    toy.given[1] = 0
    for _ in 0..<8_000 { toy.step(nil) }
    XCTAssertEqual(toy.speed, 0)
    XCTAssertEqual(toy.mind[Drive.clutch], 1, "They pull the clutch before the engine stalls.")
    XCTAssertGreaterThan(toy.engine, 50)
  }

  /// Slower than the engine turns in first, 2.4 m/s here: the clutch slips all the way.
  func testTheyCreep() {
    for speed in [0.8, 1.2, 2] {
      var toy = Toy(), most = 0.0, slowest = Double.infinity, sum = 0.0
      toy.given[1] = speed
      for i in 0..<20_000 {
        toy.step(nil)
        most = max(most, toy.speed)
        if i >= 10_000 { (sum, slowest) = (sum + toy.speed / 10_000, min(slowest, toy.engine)) }
      }
      XCTAssertLessThan(most, speed + 0.2)
      XCTAssertEqual(sum, speed, accuracy: 0.15)
      XCTAssertGreaterThan(slowest, 60)
      XCTAssertEqual(toy.gear, 1)
    }
  }

  /// Between creeping and the engine's usual speeds: what turns in the engine must not push the vehicle past the speed.
  func testTheyPullAwayNoFasterThanTheyMeanToGo() {
    for speed in [2.6, 2.8, 3.3, 4.2] {
      var toy = Toy(), most = 0.0
      toy.given[1] = speed
      for _ in 0..<15_000 {
        toy.step(nil)
        most = max(most, toy.speed)
      }
      XCTAssertLessThan(most, speed + 0.14)
      XCTAssertEqual(toy.speed, speed, accuracy: 0.05)
      XCTAssertEqual(toy.mind[Drive.clutch], 0, accuracy: 0.01, "It holds.")
    }
  }

  /// Without a path they go on as they began, though the vehicle pulls to one side, and as somebody else left it.
  func testTheyGoStraightOn() {
    var toy = Toy(), most = 0.0
    (toy.given[1], toy.pulls) = (15, 0.002)
    for _ in 0..<500 { toy.step(nil, waiting: true) }
    for _ in 0..<25_000 {
      toy.step(nil)
      most = max(most, abs(toy.place.x))
    }
    XCTAssertGreaterThan(toy.place.z, 300)
    XCTAssertLessThan(most, 0.1)
    XCTAssertEqual(toy.heading, 0, accuracy: 0.002)
    // A bend by hand, and straight on from there.
    toy.given[6] = -0.2
    for _ in 0..<1000 { toy.step(nil) }
    XCTAssertEqual(toy.mind[Drive.steering], -0.2)
    toy.given[6] = 0
    for _ in 0..<500 { toy.step(nil) }
    let from = toy.place, way = V(sin(toy.heading), 0, cos(toy.heading))
    XCTAssertGreaterThan(toy.heading, 0.3)
    for _ in 0..<10_000 { toy.step(nil) }
    let gone = toy.place - from
    XCTAssertGreaterThan(simd_dot(gone, way), 140)
    XCTAssertLessThan(simd_length(gone - way * simd_dot(gone, way)), 0.5)
  }

  func testTheyFollowAPathAndComeBackToIt() throws {
    let course = try DriveCourse(circle(25), up: Self.up, side: 6, stop: 4.5)
    var toy = Toy()
    toy.given[1] = 30
    // Three metres to the right of it.
    toy.place = [-3, 0, 0]
    var most = 0.0
    for i in 0..<40_000 {
      toy.step(course)
      if i > 12_000 { most = max(most, abs(toy.mind[Drive.aside])) }
    }
    XCTAssertLessThan(most, 0.15)
    XCTAssertEqual(toy.speed, (6 * 25 as Double).squareRoot(), accuracy: 0.6, "As fast as its bend allows.")
  }

  /// With the driven wheels 7% too fast in a bend that takes all the grip there is, they give a third of the throttle. Where the
  /// same bend at the same speed leaves half of the grip, they give more.
  func testTheyGiveLessThrottleInAWetBend() throws {
    let course = try DriveCourse(circle(25), up: Self.up, side: 6, stop: 4.5)
    var dry = Drive.Knows(base: 2.3, steers: -0.55, stops: 11), wet = dry
    (dry.side, wet.side, wet.wet) = (6, 6, (0.5, 0))
    func throttle(_ knows: Drive.Knows) -> Double {
      var mind = [Double](repeating: 0, count: Drive.size)
      let speed = (0.5 * 6 * 25 as Double).squareRoot(), given = [1, 30.0, 0, 0, 0, 2, 0, 0]
      let seen = Drive.Seen(engine: 25 * speed * 1.07, gear: 2, speed: speed, place: .zero, way: course.way(0), turning: speed / 25)
      mind[Drive.phase] = Drive.on
      (mind[Drive.gear], mind[Drive.foot], mind[Drive.pedal]) = (2, 1, 1)
      mind.withUnsafeMutableBufferPointer { m in
        given.withUnsafeBufferPointer { g in
          for _ in 0..<200 { Drive.go(Toy.driver, seen, knows, course, up: Self.up, waiting: false, mind: m.baseAddress!, given: g.baseAddress!, 0.001) }
        }
      }
      return mind[Drive.throttle]
    }
    XCTAssertEqual(throttle(wet), 0.33, accuracy: 0.05)
    XCTAssertEqual(throttle(dry), 0.83, accuracy: 0.05)
  }

  func testTheyStopAtTheEnd() throws {
    let course = try DriveCourse(MachinePath([[0, 0, 0], [0, 0, 30], [5, 0, 60], [5, 0, 80]]), up: Self.up, side: 6, stop: 4.5)
    var toy = Toy()
    for _ in 0..<20_000 { toy.step(course) }
    XCTAssertEqual(toy.speed, 0)
    XCTAssertEqual(toy.place.z, 80, accuracy: 0.7)
    XCTAssertEqual(toy.place.x, 5, accuracy: 0.1)
    XCTAssertEqual(toy.mind[Drive.wanted], 0)
  }

  func testWhatNobodyCanDriveSaysWhy() {
    var model = ChassisSolverTests().car()
    model.controls = (0..<8).map { MachineControl("c\($0)", 0) }
    model.driver = Toy.driver
    // Body 0 is a wheel.
    XCTAssertThrowsError(try MachineGroup(model))
    model.bodies.append(.rotor("engine", at: .zero, mass: 5, inertia: 0.1))
    model.driver!.engine = model.bodies.count - 1
    let good = model.driver
    XCTAssertNoThrow(try MachineGroup(model))
    model.driver!.gears = []
    XCTAssertThrowsError(try MachineGroup(model))
    model.driver = good
    model.driver!.speed = 20
    XCTAssertThrowsError(try MachineGroup(model))
    model.driver = good
    model.driver!.high = 50
    XCTAssertThrowsError(try MachineGroup(model))
    model.driver = good
    model.chassis = nil
    XCTAssertThrowsError(try MachineGroup(model))
  }
}
