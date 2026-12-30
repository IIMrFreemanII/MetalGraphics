#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects
import MetalGraphicsSimulation

/// Water along the timeline: the same at the same tick, however one gets there.
final class WaterTrackTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }

  private let box = try! WaterBox(size: [0.6, 0.6, 0.6], cell: 0.03, closed: .all)
  private let fill = WaterFill(shape: .box(half: [0.3, 0.2, 0.3]))
  /// A jet that is on for a while, and a ball that goes through the water.
  private func input(jet: Float = 1.5) -> WaterTrack.Input {
    { tick in
      let t = Float(tick - 1) / 120, on = tick > 20
      return WaterInput(jets: on ? [WaterJet(position: [0.05, 0.55, 0], velocity: [0, -jet, 0], radius: 0.03)] : [],
                        obstacles: [AirObstacle(shape: .sphere(radius: 0.06), position: [0.15 * sin(3 * t), 0.15, 0.1], velocity: [0.45 * cos(3 * t), 0, 0])])
    }
  }
  private func track(floats: [UInt8] = [], limit: Int = 1_500_000_000) throws -> WaterTrack { try WaterTrack(box, fills: [fill], floats: floats, on: device, limit: limit) }
  private func places(_ track: WaterTrack) throws -> [SIMD3<Float>] { try XCTUnwrap(track.shown).picture.read().map(\.position) }

  func testATickIsTheSameHoweverOneGetsThere() throws {
    let played = try track(), input = input()
    var seen = [Int: [SIMD3<Float>]]()
    for tick in stride(from: 0, through: 260, by: 2) {
      XCTAssertTrue(try played.go(to: tick, input: input))
      if tick % 52 == 0 { seen[tick] = try places(played) }
    }
    XCTAssertEqual(played.steps, 260)
    XCTAssertGreaterThan(seen[260]!.count, seen[0]!.count)
    // At once, and then back: from the moment that was kept at 120, or from the start.
    let jumped = try track()
    XCTAssertTrue(try jumped.go(to: 260, input: input))
    XCTAssertEqual(try places(jumped), seen[260])
    for tick in [208, 52, 156, 0, 104] {
      try jumped.go(to: tick, input: input)
      XCTAssertEqual(try places(jumped), seen[tick], "\(tick)")
    }
    XCTAssertEqual(jumped.steps, 260 + 88 + 52 + 36 + 104)
    // What is kept takes no step.
    try jumped.go(to: 208, input: input)
    XCTAssertEqual(try places(jumped), seen[208])
    XCTAssertEqual(jumped.steps, 540)
  }

  func testAChangeCountsFromWhereItIs() throws {
    let track = try track()
    try track.go(to: 150, input: input())
    let steps = track.steps, before = try places(track)
    track.change()
    let usual = input(), later: WaterTrack.Input = { tick in
      var next = try usual(tick)
      if tick > 140 { next.jets = [] }
      return next
    }
    try track.go(to: 150, input: later)
    XCTAssertEqual(track.steps - steps, 30, "from the moment at 120")
    XCTAssertLessThan(try places(track).count, before.count)
    // Undone, it is there again.
    track.change()
    try track.go(to: 150, input: input())
    XCTAssertEqual(track.steps - steps, 30)
    XCTAssertEqual(try places(track), before)
  }

  func testItStopsOnItsWayAndGoesOn() throws {
    let track = try track(), input = input()
    var left = 10
    XCTAssertFalse(try track.go(to: 60, input: input) { left -= 1; return left > 0 })
    XCTAssertEqual(track.at, 10)
    XCTAssertEqual(track.shown?.tick, 10)
    XCTAssertTrue(try track.prepare(60, input: input))
    XCTAssertEqual(track.shown?.tick, 10, "what is shown stays")
    XCTAssertTrue(try track.go(to: 60, input: input))
    XCTAssertEqual(track.steps, 60)
  }

  /// Little memory costs steps, but changes nothing.
  func testItKeepsWithinItsMemory() throws {
    let input = input(), free = try track(), small = try track(limit: 3_000_000)
    for tick in [100, 400, 250, 390] {
      try free.go(to: tick, input: input)
      for t in stride(from: max(0, tick - 20), through: tick, by: 4) { try small.go(to: t, input: input) }
      XCTAssertEqual(try places(small), try places(free))
      XCTAssertLessThan(small.bytes, 3_400_000)
    }
    XCTAssertLessThan(small.kept(to: 400), 12)
  }

  // MARK: What floats

  /// Balls that nothing moves but gravity and water, each on an upright rod: nothing here keeps them from going into one another.
  private final class Balls {
    var poses: [[AirObstacle]], told = 0
    let mass: Float = 0.45, inertia: Float = 0.0006
    init() { poses = [(0..<2).map { AirObstacle(shape: .sphere(radius: 0.06), position: [0.3 * Float($0) - 0.15, 0.35, -0.1]) }] }
    var floats: WaterFloats {
      WaterFloats(name: [1], told: { self.told }, bodies: { tick in
        self.poses[tick].map { WaterBody($0, mass: self.mass, inertia: SIMD3(repeating: self.inertia)) }
      }, push: { tick, pushes in
        XCTAssertEqual(tick, self.told, "every tick once, one after the other")
        self.told += 1
        self.poses.append(zip(self.poses[tick], pushes).map { ball, push in
          var next = ball
          next.velocity.y += push.velocity.y - 9.81 / 120
          next.spin += push.spin
          next.position += next.velocity / 120
          return next
        })
      })
    }
  }

  func testWhatFloatsGoesAlong() throws {
    let balls = Balls(), first = try track(floats: [1]), input = input()
    for tick in stride(from: 0, through: 300, by: 3) { try first.go(to: tick, floats: balls.floats, input: input) }
    XCTAssertEqual(balls.told, 300)
    let end = balls.poses[300], water = try places(first)
    let mean = (0..<2).map { k in balls.poses[180...300].reduce(0) { $0 + $1[k].position.y } / 121 }
    print("MEASURED \(name): balls at \(mean) m in the mean, and \(end.map(\.position.y)) m at last")
    // Half as heavy as water, which was 20 cm deep and is some 23 cm deep by then.
    for k in 0..<2 { XCTAssertEqual(mean[k], 0.23, accuracy: 0.02) }
    // Going back moves nobody.
    try first.go(to: 130, floats: balls.floats, input: input)
    try first.go(to: 300, floats: balls.floats, input: input)
    XCTAssertEqual(try places(first), water)
    // New ones of the same name learn what was done to them, without a step.
    let steps = first.steps, again = Balls()
    try first.go(to: 300, floats: again.floats, input: input)
    XCTAssertEqual(first.steps, steps)
    XCTAssertEqual(again.poses[300], end)
    // Another water at once.
    let other = Balls(), second = try track(floats: [1])
    try second.go(to: 300, floats: other.floats, input: input)
    XCTAssertEqual(other.poses[300], end)
    XCTAssertEqual(try places(second), water)
  }

  /// Two waters that carry the same balls go tick by tick, and are what each would be that is shown at every tick.
  func testHoldsWithoutAPicture() throws {
    let input = input(), shown = try track(floats: [1]), balls = Balls(), held = try track(floats: [1]), others = Balls()
    try shown.go(to: 60, floats: balls.floats, input: input)
    for tick in 1...60 { XCTAssertTrue(try held.hold(tick, floats: others.floats, input: input)) }
    XCTAssertEqual(held.at, 60)
    XCTAssertEqual(held.kept(to: 60), 0)
    XCTAssertNil(held.shown)
    try held.go(to: 60, floats: others.floats, input: input)
    XCTAssertEqual(held.steps, 60)
    XCTAssertEqual(try places(held), try places(shown))
    XCTAssertEqual(others.poses[60], balls.poses[60])
  }

  func testRoomForPictures() throws {
    let input = input(), wide = try track()
    try wide.go(to: 1, input: input)
    let one = try XCTUnwrap(wide.shown).picture.bytes, track = try track(limit: one * 8)
    var full: Int?
    for tick in 1...20 {
      _ = try track.prepare(tick, input: input)
      if !track.hasRoom(from: 1) { full = tick; break }
    }
    // Three quarters of eight. The jet makes later pictures a little larger.
    XCTAssertTrue([5, 6].contains(try XCTUnwrap(full)), "\(full!)")
    XCTAssertTrue(track.isKept(1))
    XCTAssertTrue(track.hasRoom(from: 4), "the first ones may go")
  }

  /// macOS stops the GPU now and then. That costs time, and changes nothing.
  func testAStopOfTheGPUChangesNothing() throws {
    let input = input(), calm = try track(floats: [1]), balls = Balls()
    try calm.go(to: 200, floats: balls.floats, input: input)
    let water = try places(calm)
    for pieces in [30, 90, 180] {
      let others = Balls(), track = try track(floats: [1])
      GPUWork.stops.withLock { $0 = [pieces] }
      defer { GPUWork.stops.withLock { $0 = [] } }
      for tick in stride(from: 10, through: 200, by: 10) { XCTAssertTrue(try track.go(to: tick, floats: others.floats, input: input)) }
      XCTAssertEqual(GPUWork.stops.withLock { $0 }, [], "it came")
      XCTAssertEqual(try places(track), water, "\(pieces)")
      XCTAssertEqual(others.poses[200], balls.poses[200])
    }
  }
}
