import XCTest
import simd

@testable import MetalGraphicsMachines

/// A vehicle that somebody else takes from tick to tick, and what others do to it on the way.
final class MachineLedTests: XCTestCase {
  /// It steers one way, then the other, and brakes.
  private static let hands: MachineRun.Controls = { tick, out in (out[0], out[1], out[2]) = (tick < 60 ? 0.3 : -0.5, tick < 150 ? 0 : 0.6, 0) }
  /// Far above the ground, without weight and wind, on stiff springs.
  private func afloat(_ change: (inout MachineModel) -> Void = { _ in }) throws -> MachineRun {
    var m = ChassisSolverTests.car()
    for i in 0..<4 { (m.chassis!.corners[i].spring.rate, m.chassis!.corners[i].spring.bump, m.chassis!.corners[i].spring.rebound) = (4e5, 1e4, 1e4) }
    (m.gravity, m.chassis!.level, m.chassis!.drag) = (.zero, -50, 0)
    change(&m)
    return try MachineRun(m, led: true)
  }

  func testItGoesAsByItselfWhereNobodyTouchesIt() throws {
    let m = ChassisSolverTests.car(speed: 14), alone = try MachineRun(m, controls: Self.hands), led = try MachineRun(m, controls: Self.hands, led: true)
    XCTAssertEqual(led.reading(at: 100).tick, 0, "Only who leads it takes it farther.")
    XCTAssertNil(led.motion(at: 1))
    for tick in 0..<240 { led.go(from: tick, with: .none) }
    XCTAssertEqual(led.known, 240)
    _ = alone.reading(at: 240)
    for (tick, part) in [(0, 0.0), (7, 0), (40, 0.4), (120, 0), (199, 0.7), (240, 0)] { XCTAssertEqual(led.reading(at: tick, part: part).reading, alone.reading(at: tick, part: part).reading, "\(tick)") }
    XCTAssertEqual(led.motion(at: 200), alone.motion(at: 200))
    XCTAssertEqual(led.marks(at: 240)?.count, alone.marks(at: 240)?.count)
    // Told of a tick that it knows it does nothing.
    led.go(from: 5, with: MachineBlow(impulse: [1000, 0, 0]))
    XCTAssertEqual(led.reading(at: 240).reading, alone.reading(at: 240).reading)
    alone.go(from: 240, with: MachineBlow(impulse: [1000, 0, 0]))
    XCTAssertEqual(alone.known, 240, "One that goes on by itself is not led.")
  }

  func testWhatPushesItMovesAllOfIt() throws {
    let run = try afloat(), all = try XCTUnwrap(run.whole), start = try XCTUnwrap(run.motion(at: 0))
    XCTAssertEqual(all.mass, 492 + 4 * (12 + 20 + 3 + 2) + 3, accuracy: 1e-9)
    XCTAssertEqual(simd_distance(start.place, all.center), 0, accuracy: 1e-12)
    XCTAssertEqual(start.speed, .zero)
    // Sideways, half way through a turn about its height, and a little out of what it lies in.
    let blow = MachineBlow(impulse: [300, 0, -900], twist: [0, 600, 0], shift: [0, 0.004, 0], turn: [0.002, 0, 0]), other = try afloat()
    run.go(from: 0, with: blow)
    other.go(from: 0, with: MachineBlow(impulse: blow.impulse, twist: blow.twist))
    let next = try XCTUnwrap(run.motion(at: 1)), pushed = try XCTUnwrap(other.motion(at: 1))
    XCTAssertEqual(simd_distance(next.place - pushed.place, blow.shift), 0, accuracy: 2e-5)
    XCTAssertEqual(simd_distance(2 * (next.turn * pushed.turn.inverse).imag, blow.turn), 0, accuracy: 2e-5)
    for tick in 1..<60 { run.go(from: tick, with: .none) }
    let end = try XCTUnwrap(run.motion(at: 60)), v = blow.impulse / all.mass, w = blow.twist.y / all.inertia[1][1]
    print("MEASURED \(name): it goes at \(end.speed) for \(v), turns at \(end.spin) for \(w)")
    XCTAssertEqual(simd_distance(end.speed, v), 0, accuracy: 0.01 * simd_length(v))
    XCTAssertEqual(end.spin.y, w, accuracy: 0.02 * w)
    XCTAssertEqual(end.place.z - start.place.z, v.z * 59.5 / 120, accuracy: 0.01)
    XCTAssertEqual(run.reading(at: 60).reading.vehicle!.speed.y, 0, accuracy: 0.02, "What is pushed out of something does not fly off.")
  }

  func testItIsToldAnewAfterAChange() throws {
    let m = ChassisSolverTests.car(speed: 14), run = try MachineRun(m, controls: Self.hands, led: true)
    var seen = 0
    for tick in 0..<120 { run.go(from: tick, with: tick == 50 ? MachineBlow(impulse: [-2000, 0, 0]) : .none) }
    let end = run.reading(at: 120).reading, middle = run.reading(at: 70).reading
    XCTAssertLessThan(end.vehicle!.speed.x, 12)
    XCTAssertNil(run.changed(since: &seen))
    // Others went another way from tick 70 on.
    run.forget(after: 70)
    XCTAssertEqual(run.known, 70)
    XCTAssertEqual(run.changed(since: &seen), 70)
    XCTAssertEqual(run.reading(at: 120).reading, middle, "The last that it knows.")
    for tick in 70..<120 { run.go(from: tick, with: .none) }
    XCTAssertEqual(run.reading(at: 120).reading, end)
    run.forget(after: 120)
    XCTAssertEqual(run.known, 120)
    // Steered another way it needs to be led again too.
    run.steer({ tick, out in (out[0], out[1], out[2]) = (tick < 60 ? 0.3 : 0.5, tick < 150 ? 0 : 0.6, 0) })
    XCTAssertEqual(run.known, 60)
    XCTAssertEqual(run.changed(since: &seen), 60)
    for tick in 60..<120 { run.go(from: tick, with: .none) }
    XCTAssertNotEqual(run.reading(at: 120).reading, end)
    run.steer(Self.hands)
    for tick in 60..<120 { run.go(from: tick, with: .none) }
    XCTAssertEqual(run.reading(at: 120).reading, end)
    run.steer({ _, out in (out[0], out[1], out[2]) = (0, 0, 0) })
    XCTAssertEqual(run.known, -1)
    XCTAssertEqual(run.motion(at: 0)?.speed.x ?? 0, 14, accuracy: 0.01)
  }

  func testWhatHitsItIsHeard() throws {
    let run = try MachineRun(ChassisSolverTests.car(speed: 14), controls: Self.hands, led: true)
    run.listen(for: [.bump])
    for tick in 0..<20 { run.go(from: tick, with: tick == 10 ? MachineBlow(impulse: [-1200, 0, 0]) : .none) }
    func bump(_ tick: Int) throws -> Double {
      let told = try XCTUnwrap(run.told(from: tick))
      return zip(told.values, zip(told.times, [0] + told.times)).reduce(0) { $0 + $1.0 * ($1.1.0 - $1.1.1) }
    }
    XCTAssertEqual(try bump(9), 0)
    XCTAssertEqual(try bump(10), 1200, accuracy: 1e-6)
    XCTAssertEqual(try bump(11), 0)
    XCTAssertNil(run.told(from: 20))
  }

  /// In slow motion others see it go slowly, and what they push it with counts for that.
  func testInSlowMotion() throws {
    let run = try afloat {
      $0.controls.append(MachineControl("time", 0.1))
      $0.timeScale = 3
      $0.chassis!.speed = [10, 0, 0]
    }
    XCTAssertEqual(try XCTUnwrap(run.motion(at: 0)).speed.x, 1, accuracy: 1e-9)
    run.go(from: 0, with: MachineBlow(impulse: [0, 0, 64.3], shift: [0, 0.001, 0]))
    let next = try XCTUnwrap(run.motion(at: 1))
    XCTAssertEqual(next.place.x - run.whole!.center.x, 1.0 / 120, accuracy: 1e-5)
    XCTAssertEqual(next.place.y - run.whole!.center.y, 0.001, accuracy: 1e-4)
    for tick in 1..<240 { run.go(from: tick, with: .none) }
    let v = 64.3 / run.whole!.mass
    XCTAssertEqual(try XCTUnwrap(run.motion(at: 240)).speed.z, v, accuracy: 0.02 * v)
  }
}
