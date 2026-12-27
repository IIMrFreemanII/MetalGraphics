#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// Spray, foam and bubbles: where they come from, where they are, and that the water does not notice them.
final class WaterSprayTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }
  private func note(_ line: String) { print("MEASURED \(name): \(line)") }
  /// Water that stands at one end of a tank and is let go.
  private func dam(_ spray: WaterSpray?, cell: Float = 0.03) throws -> WaterSolver {
    let water = try WaterSolver(WaterBox(size: [2, 1.5, 0.6], cell: cell, closed: .all), spray: spray, on: device)
    try water.fill([WaterFill(shape: .box(half: [0.3, 0.5, 0.3]), position: [-0.7, 0.5, 0])])
    return water
  }

  func testStillWaterHasNone() throws {
    let water = try WaterSolver(WaterBox(size: [0.6, 0.6, 0.6], cell: 0.03, closed: .all), spray: WaterSpray(), on: device)
    try water.fill([WaterFill(shape: .box(half: [0.3, 0.3, 0.3]))])
    for _ in 0..<120 { try water.step() }
    let s = try water.state(), heard = water.takeHeard()
    XCTAssertEqual([s.spray, s.foam, s.bubbles], [0, 0, 0])
    XCTAssertEqual(heard.count, 120)
    XCTAssertEqual(heard.map(\.step), Array(1...120))
    // Water that was just put there shakes a little until it lies.
    XCTAssertLessThan(heard.reduce(0) { $0 + $1.heard.air }, 1e-4)
    XCTAssertEqual(heard.suffix(60).map(\.heard.air).max(), 0)
  }

  /// A wave that breaks against a wall has all three, each where it belongs. The water itself goes as without them, bit for bit.
  func testAWaveThatBreaks() throws {
    let water = try dam(WaterSpray()), plain = try dam(nil)
    var most = [0, 0, 0], air: Float = 0, drops: Float = 0
    for step in 1...300 {
      try water.step()
      try plain.step()
      guard step % 20 == 0 else { continue }
      let s = try water.state()
      most = zip(most, [s.spray, s.foam, s.bubbles]).map(max)
      let heard = water.takeHeard().map(\.heard)
      air += heard.reduce(0) { $0 + $1.air }
      drops += heard.reduce(0) { $0 + $1.drops }
      let balls = try water.picture().balls()
      XCTAssertEqual([balls.spray.count, balls.foam.count, balls.bubbles.count], [s.spray, s.foam, s.bubbles])
      let low = water.box.origin, high = low + water.box.size
      for b in balls.spray + balls.foam + balls.bubbles {
        let p = SIMD3(b.x, b.y, b.z)
        XCTAssert(all(p .>= low) && all(p .<= high), "\(p)")
        XCTAssert((0.0007...0.0023).contains(abs(b.w)), "\(b.w)")
      }
      XCTAssertGreaterThanOrEqual(balls.spray.map(\.w).min() ?? 0, 0)
      XCTAssertLessThanOrEqual(balls.bubbles.map(\.w).max() ?? 0, 0)
    }
    note("at most \(most) of spray, foam and bubbles; \(air) l of air, \(drops) drops that hit")
    XCTAssertGreaterThan(most.min()!, 100)
    XCTAssertGreaterThan(air, 0.1)
    XCTAssertGreaterThan(drops, 100)
    XCTAssertEqual(try water.read(), try plain.read())
    XCTAssertEqual(try plain.state().foam, 0)
  }

  /// Water that falls into a tank takes air with it. When it stops, the bubbles come up and the foam goes.
  func testAJetIntoATank() throws {
    let water = try WaterSolver(WaterBox(size: [0.8, 0.9, 0.8], cell: 0.02, closed: .all), spray: WaterSpray(lasts: 1), on: device)
    try water.fill([WaterFill(shape: .box(half: [0.4, 0.3, 0.4]))])
    let jet = WaterJet(position: [0, 0.85, 0], velocity: [0, -2.5, 0], radius: 0.03)
    for _ in 0..<180 { try water.step(WaterSolver.tick, WaterInput(jets: [jet])) }
    let s = try water.state(), heard = water.takeHeard().map(\.heard).suffix(60), balls = try water.picture().balls()
    let caught = heard.reduce(0) { $0 + $1.air } * 2, speed = heard.map(\.speed).reduce(0, +) / 60
    note("\(s.spray), \(s.foam), \(s.bubbles) of spray, foam and bubbles, \(caught) l of air a second for \(jet.flow * 1000) l/s of water, \(speed) m/s, \(s.milliseconds) ms")
    XCTAssertGreaterThan(s.foam + s.bubbles, 200)
    XCTAssert((0.02...1).contains(caught / (jet.flow * 1000)), "\(caught)")
    XCTAssert((0.3...3).contains(speed))
    // They are where it falls in, and the bubbles under the water, which is some 35 cm deep by now.
    let near = (balls.foam + balls.bubbles).filter { simd_length(SIMD2($0.x, $0.z)) < 0.25 }.count
    XCTAssertGreaterThan(Float(near), 0.35 * Float(s.foam + s.bubbles))
    let level = 0.3 + jet.flow * 1.5 / 0.64
    XCTAssertLessThan(balls.bubbles.map(\.y).max() ?? 0, level + 0.03)
    XCTAssertLessThan(balls.foam.map { abs($0.y - level) }.reduce(0, +) / Float(max(1, balls.foam.count)), 0.05)
    // Bubbles need some seconds to come up, and foam goes within one and a half.
    for _ in 0..<600 { try water.step() }
    let after = try water.state(), rest = water.takeHeard().suffix(120).reduce(0) { $0 + $1.heard.air }
    note("\(after.spray), \(after.foam), \(after.bubbles) of them five seconds later, and \(rest) l of air in the last second")
    XCTAssertLessThan(after.foam + after.bubbles + after.spray, (s.foam + s.bubbles) / 10)
    XCTAssertLessThan(rest, 0.02 * caught)
  }

  func testMoreAndLessOfThem() throws {
    func most(_ spray: WaterSpray) throws -> [Int] {
      let water = try dam(spray)
      for _ in 0..<150 { try water.step() }
      let s = try water.state()
      return [s.spray, s.foam + s.bubbles, s.spray + s.foam + s.bubbles]
    }
    let usual = try most(WaterSpray(most: 1 << 17)), twice = try most(WaterSpray(foam: 2, most: 1 << 17)), no = try most(WaterSpray(spray: 0, foam: 0)), few = try most(WaterSpray(spray: 4, foam: 4, most: 1024))
    note("usual \(usual), with twice the foam \(twice), few \(few)")
    XCTAssertEqual(Float(twice[1]) / Float(usual[1]), 2, accuracy: 0.5)
    XCTAssertEqual(no[2], 0)
    XCTAssertLessThanOrEqual(few[2], 1024)
    XCTAssertGreaterThan(few[2], 300)
  }

  /// At the same tick there are the same, and as much is heard, however one gets there.
  func testTheSameHoweverOneGetsThere() throws {
    let box = try WaterBox(size: [1.2, 0.9, 0.5], cell: 0.03, closed: .all), fill = WaterFill(shape: .box(half: [0.2, 0.35, 0.25]), position: [-0.4, 0.35, 0])
    func track() throws -> WaterTrack { try WaterTrack(box, fills: [fill], spray: WaterSpray(), on: device) }
    let input: WaterTrack.Input = { _ in WaterInput(wind: [1, 0, 0]) }, played = try track(), jumped = try track()
    for tick in 0...260 { try played.go(to: tick, input: input) }
    try jumped.go(to: 260, input: input)
    func balls(_ track: WaterTrack) throws -> [SIMD4<Float>] {
      let b = try XCTUnwrap(track.shown).picture.balls()
      return b.spray + b.foam + b.bubbles
    }
    let end = try balls(played), heard = played.heard(from: 1)
    XCTAssertGreaterThan(end.count, 100)
    XCTAssertEqual(try balls(jumped), end)
    XCTAssertEqual(heard.count, 260)
    XCTAssertEqual(jumped.heard(from: 1), heard)
    XCTAssertEqual(jumped.heard(from: 200), Array(heard[199...]))
    try jumped.go(to: 130, input: input)
    jumped.clear()
    try jumped.go(to: 260, input: input)
    XCTAssertEqual(try balls(jumped), end)
    // Back over a moment that is kept.
    let kept = try track()
    try kept.go(to: 250, input: input)
    kept.change()
    try kept.go(to: 0, input: input)
    try kept.go(to: 260, input: input)
    XCTAssertEqual(try balls(kept), end)
  }
}
