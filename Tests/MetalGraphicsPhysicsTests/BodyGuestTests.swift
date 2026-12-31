import XCTest
import simd

@testable import MetalGraphicsPhysics

private typealias D = SIMD3<Double>

/// A body that is worked out by itself, in double precision and small steps of its own: what a car is to the world around it.
private final class Lump: GuestSolver {
  let mass: Double, inertia: D
  /// What pushes it from elsewhere, by how it goes: N, and N·m about its centre of mass.
  let push: (BodyMotion) -> (force: D, moment: D)
  private(set) var ways: [BodyMotion], blows = [BodyBlow]()
  init(_ mass: Double, _ inertia: D, _ start: BodyMotion, push: @escaping (BodyMotion) -> (force: D, moment: D) = { _ in (.zero, .zero) }) {
    (self.mass, self.inertia, self.push, ways) = (mass, inertia, push, [start])
  }
  func begin(_ start: BodyMotion) { (ways, blows) = ([start], []) }
  func motion(at tick: Int) throws -> BodyMotion { ways[tick] }
  func go(from tick: Int, with blow: BodyBlow) throws {
    guard tick == ways.count - 1 else {
      XCTAssertEqual(blows[tick], blow, "The same tick does the same to it.")
      return
    }
    blows.append(blow)
    ways.append(after(ways[tick], blow))
  }
  func forget(after tick: Int) throws {
    ways.removeLast(max(0, ways.count - 1 - tick))
    blows.removeLast(max(0, blows.count - tick))
  }
  func after(_ from: BodyMotion, _ blow: BodyBlow) -> BodyMotion {
    let parts = 34, h = 1 / 120.0 / Double(parts), rate = 120.0
    func turned(_ q: simd_quatd, _ by: D) -> simd_quatd { simd_quatd(vector: q.vector + 0.5 * (simd_quatd(ix: by.x, iy: by.y, iz: by.z, r: 0) * q).vector).normalized }
    func spin(_ q: simd_quatd, _ held: D) -> D { q.act(q.inverse.act(held) / inertia) }
    var now = from
    for _ in 0..<parts {
      let (force, moment) = push(now), faster = h * (force + rate * blow.impulse) / mass
      now.place += h * (now.speed + 0.5 * faster) + blow.shift / Double(parts)
      now.speed += faster
      var held = now.turn.act(inertia * now.turn.inverse.act(now.spin)) + 0.5 * h * (moment + rate * blow.twist)
      let middle = turned(now.turn, 0.5 * h * spin(now.turn, held))
      now.turn = turned(now.turn, h * spin(middle, held) + blow.turn / Double(parts))
      held += 0.5 * h * (moment + rate * blow.twist)
      now.spin = spin(now.turn, held)
    }
    return now
  }
}

/// Cars and others that have a solver of their own (docs/Physics.md ▸ What has a solver of its own).
final class BodyGuestTests: XCTestCase {
  /// Half of a box as large as a car's frame, and how hard that is to turn.
  private let half = V(0.9, 0.5, 2)
  private func inertia(_ mass: Double) -> D {
    let s = D(half) * D(half)
    return mass / 3 * D(s.y + s.z, s.x + s.z, s.x + s.y)
  }
  private func hull(_ at: V, _ turn: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) -> RigidBody { Scenes.body(.box(half: half), at, 1, turned: turn) { $0.friction = 0.6 } }
  private func lump(_ mass: Double, _ start: BodyMotion, push: @escaping (BodyMotion) -> (force: D, moment: D) = { _ in (.zero, .zero) }) -> Lump { Lump(mass, inertia(mass), start, push: push) }
  /// The world with the last of these bodies as a guest, that does not touch the first of them, the floor.
  private func world(_ bodies: [RigidBody], _ lump: Lump, ties: [BodyTie] = [], duration: Int = 720) throws -> BodyWorld {
    let start = lump.ways[0], last = bodies.count - 1
    return try world(bodies, ties: ties, duration: duration, guests: [BodyGuest([last], passes: [0], mass: lump.mass, inertia: lump.inertia, center: start.place, turn: start.turn, solver: lump)])
  }

  /// When nothing touches it, it goes on to the bit as if there were no world.
  func testItIsLeftAlone() throws {
    for (k, (speed, spin)) in [(D(0, 0, 0), D(0, 0, 0)), (D(30, 0, 0), D(0, 0, 0)), (D(3, -1, 60), D(0.1, 2, -0.3)), (D(0, 0.2, 13), D(1, -4, 3)), (D(-90, 0, 20), D(8, 1, 2)), (D(0, 0, 1), D(1e-3, 0, 1e-3))].enumerated() {
      let start = BodyMotion([0, 60, 0], simd_quatd(angle: Double(k) * 0.4, axis: normalize(D(1, 2, Double(k)))), speed: speed, spin: spin)
      let one = lump(1500, start) { _ in (D(100, -300, 50), D(20, 40, 10)) }, alone = lump(1500, start) { _ in (D(100, -300, 50), D(20, 40, 10)) }
      let guest = BodyGuest([1], mass: 1500, inertia: one.inertia, center: start.place, turn: start.turn, solver: one)
      let world = try world([Scenes.floor, hull(V(start.place), simd_quatf(vector: SIMD4(start.turn.vector))), Scenes.body(.box(half: [0.1, 0.1, 0.1]), [0, 0.1, 0])], guests: [guest])
      for tick in 1...240 {
        _ = try world.evaluate(at: tick)
        XCTAssertEqual(one.blows[tick - 1], .none, "\(k), \(tick)")
        try alone.go(from: tick - 1, with: .none)
      }
      XCTAssertEqual(one.ways, alone.ways)
    }
  }
  /// What holds it up, as springs on four wheels do, and pushes it along.
  private func springs(_ mass: Double, _ height: Double, along: D = .zero) -> (BodyMotion) -> (force: D, moment: D) {
    let stiff = 150 * mass, slows = 10 * mass
    return { now in
      let up = now.turn.act(D(0, 1, 0)), lift = -stiff * (now.place.y - height) - slows * now.speed.y
      return (along + D(0, lift, 0), 1.5 * stiff * cross(up, D(0, 1, 0)) - 1.5 * slows * D(now.spin.x, 0, now.spin.z))
    }
  }
  /// It pushes a crate as a body of its size and weight does that slides over ice, and loses as much speed as that takes.
  func testItPushesAsABodyDoes() throws {
    let crate = Scenes.body(.box(half: [0.4, 0.4, 0.4]), [0.1, 0.4, 3], 200), one = lump(1500, BodyMotion([0, 0.5, 0], speed: [0, 0, 5]), push: springs(1500, 0.5))
    let mine = try world([Scenes.floor, crate, hull([0, 0.5, 0])], one)
    let other = try world([Scenes.floor, crate, Scenes.body(.box(half: half), [0, half.y, 0], 1500) { $0.friction = 0; $0.velocity = [0, 0, 5] }])
    for tick in [30, 60, 120, 240] {
      let a = try mine.body(1, at: tick), b = try other.body(1, at: tick), c = one.ways[tick], d = try other.body(2, at: tick)
      // It has springs, and nothing that a real floor would do to it: the crate nods it a little.
      XCTAssertEqual(a.position, b.position, accuracy: 0.05)
      XCTAssertEqual(a.velocity.z, b.velocity.z, accuracy: 0.02, "\(tick)")
      XCTAssertEqual(Float(c.place.z), d.position.z, accuracy: 0.03, "\(tick)")
      XCTAssertEqual(Float(c.speed.z), d.velocity.z, accuracy: 0.02, "\(tick)")
    }
    // What one loses the other gets, and the floor takes 0.6 of what the crate weighs.
    func all(_ tick: Int) throws -> Double { 1500 * one.ways[tick].speed.z + 200 * Double(try mine.body(1, at: tick).velocity.z) }
    let rubs = 0.6 * 200 * 9.81 * 30 / 120, lost = try all(30) - all(60)
    print("MEASURED \(name): both lost \(lost) N·s, and the floor took \(rubs)")
    XCTAssertEqual(lost, rubs, accuracy: 0.025 * rubs)
  }
  /// A wall that holds stops it. It leans on it from then on, and does not creep into it.
  func testAWallThatHoldsStopsIt() throws {
    let wall = Scenes.body(.box(half: [3, 1, 0.2]), [0, 1, 6], 0), one = lump(1500, BodyMotion([0, 0.7, 0], speed: [0, 0, 14]), push: springs(1500, 0.7, along: [0, 0, 7000]))
    let world = try world([Scenes.floor, wall, hull([0, 0.7, 0])], one)
    _ = try world.evaluate(at: 720)
    let depths = one.ways.map { 1000 * ($0.place.z + 2 - 5.8) }, last = depths.suffix(120), hit = try XCTUnwrap(depths.firstIndex { $0 > -5 })
    print("MEASURED \(name): at most \(depths.max()!) mm deep, \(last.max()! - last.min()!) mm of way in the last second, \(depths[hit..<(hit + 12)]), \(depths.last!)")
    XCTAssertLessThan(depths.max()!, 0.6)
    XCTAssertLessThan(last.max()! - last.min()!, 0.01)
    XCTAssertTrue(one.ways[(hit + 1)...].allSatisfy { abs($0.speed.z) < 0.1 }, "It does not come back either.")
  }
  /// It goes through a wall of bricks as a body of its size and weight does.
  func testThroughAWallOfBricks() throws {
    var bricks = Scenes.wall(25, 20)
    let ties = Scenes.ties(bricks, 3e5), last = bricks.count
    bricks[0].settings.group = 2
    let one = lump(1500, BodyMotion([0, 0.51, -3], speed: [0, 0, 14]), push: springs(1500, 0.51))
    let mine = try world(bricks + [hull([0, 0.51, -3])], ties: ties, guests: [BodyGuest([last], passes: [0], mass: 1500, inertia: one.inertia, center: one.ways[0].place, solver: one)])
    // What pulls this one down a floor holds that only it knows of.
    let floor = Scenes.body(.plane, .zero, 0) { $0.group = 4 }, sled = Scenes.body(.box(half: half), [0, 0.51, -3], 1500) { ($0.friction, $0.velocity, $0.group, $0.mask) = (0, [0, 0, 14], 8, 5) }
    let other = try world(bricks.map { b in
      var b = b
      if b.settings.mass > 0 { b.settings.mask = 0xb }
      return b
    } + [sled, floor], ties: ties)
    var stand = [Int](), gone = [Int](), slower = [Double]()
    for world in [mine, other] {
      let end = try world.evaluate(at: 120), ways = (1..<last).map { distance(end.bodies[$0].position, bricks[$0].position) }
      stand.append(ways.count { $0 < 0.002 })
      gone.append(ways.count { $0 > 0.05 })
      slower.append(14 - Double(world === mine ? Float(one.ways[60].speed.z) : try world.body(last, at: 60).velocity.z))
    }
    print("MEASURED \(name): \(stand) bricks of 500 stand, \(gone) are gone, and it is \(slower) m/s slower; \(mine.tickMilliseconds) ms a tick")
    // All that it takes along at first is 1.8 m × 1 m of the wall, some 430 kg.
    XCTAssertEqual(slower[0], 14 * 430 / 1930, accuracy: 1.2)
    XCTAssertEqual(slower[0], slower[1], accuracy: 0.6)
    for k in 0..<2 {
      XCTAssertGreaterThan(stand[k], 120)
      XCTAssertGreaterThan(gone[k], 110)
    }
  }
  /// What lies on it presses it down by what it weighs.
  func testItCarries() throws {
    let one = lump(1500, BodyMotion([0, 0.7, 0]), push: springs(1500, 0.7))
    let world = try world([Scenes.floor, Scenes.body(.box(half: [0.3, 0.2, 0.3]), [0, 1.42, 0.5], 150), hull([0, 0.7, 0])], one)
    let early = try world.body(1, at: 360), crate = try world.body(1, at: 720), now = one.ways[720]
    print("MEASURED \(name): \(1000 * (0.7 - now.place.y)) mm down, the crate at \(crate.position), moving by \(length(crate.velocity)) m/s, by \(1000 * distance(early.position, crate.position)) mm in three seconds")
    XCTAssertEqual(0.7 - now.place.y, 150 * 9.81 / (150 * 1500), accuracy: 1e-4)
    XCTAssertLessThan(length(crate.velocity), 0.002)
    // It leans to the side where that lies, for it sits half a metre off its middle.
    XCTAssertEqual(2 * now.turn.imag.x, 150 * 9.81 * 0.5 / (1.5 * 150 * 1500), accuracy: 2e-4)
  }
  /// Two that have a solver each run into each other, and one runs into what hangs on a joint.
  func testTwoOfThemAndWhatHangs() throws {
    let a = lump(1500, BodyMotion([0, 0.7, -4], speed: [0, 0, 8]), push: springs(1500, 0.7)), b = lump(1000, BodyMotion([0.4, 0.7, 4], speed: [0, 0, -5]), push: springs(1000, 0.7))
    func guest(_ k: Int, _ l: Lump) -> BodyGuest { BodyGuest([k], passes: [0], mass: l.mass, inertia: l.inertia, center: l.ways[0].place, solver: l) }
    let both = try world([Scenes.floor, hull([0, 0.7, -4]), hull([0.4, 0.7, 4])], guests: [guest(1, a), guest(2, b)])
    _ = try both.evaluate(at: 240)
    let before = 1500 * 8 - 1000 * 5.0, after = 1500 * a.ways[240].speed.z + 1000 * b.ways[240].speed.z
    print("MEASURED \(name): \(a.ways[240].speed) and \(b.ways[240].speed), \(before) N·s before and \(after) after")
    XCTAssertEqual(after, before, accuracy: 2)
    XCTAssertGreaterThan(b.ways[240].place.z - a.ways[240].place.z, 3.8, "They do not go through each other.")

    // A ball of 300 kg that hangs on a rod of 3 m.
    let post = Scenes.body(.box(half: [0.1, 0.1, 0.1]), [0, 3.7, 4], 0)
    let ball = Scenes.body(.sphere(0.3), [0, 0.7, 4], 300) { $0.joints = [RigidJoint(target: post.id, kind: .ball, anchor: [0, 3, 0])] }
    let one = lump(1500, BodyMotion([0, 0.7, 0], speed: [0, 0, 6]), push: springs(1500, 0.7))
    let world = try world([Scenes.floor, post, ball, hull([0, 0.7, 0])], guests: [BodyGuest([3], passes: [0], mass: 1500, inertia: one.inertia, center: [0, 0.7, 0], solver: one)])
    let hit = try XCTUnwrap(try (1...120).first { try world.body(2, at: $0).velocity.z > 1 }), now = try world.body(2, at: hit + 1)
    print("MEASURED \(name): the ball goes at \(now.velocity), it at \(one.ways[hit + 1].speed)")
    XCTAssertEqual(1500 * (6 - one.ways[hit + 1].speed.z), 300 * Double(now.velocity.z), accuracy: 60)
    XCTAssertEqual(Float(one.ways[hit + 1].speed.z), now.velocity.z, accuracy: 0.1)
  }
  /// The same comes out by playing, by jumping, after going back and in another run, and what changes on the way it goes through too.
  func testTheSameHoweverOneGetsThere() throws {
    let wall = Scenes.wall(8, 10), ties = Scenes.ties(wall, 3e5), last = wall.count
    func make() throws -> (BodyWorld, Lump) {
      let one = lump(1500, BodyMotion([0.3, 0.6, -3], simd_quatd(angle: 0.1, axis: [0, 1, 0]), speed: [0, 0, 12]), push: springs(1500, 0.6))
      return (try world(wall + [hull([0.3, 0.6, -3], simd_quatf(angle: 0.1, axis: [0, 1, 0]))], ties: ties, guests: [BodyGuest([last], passes: [0], mass: 1500, inertia: one.inertia, center: one.ways[0].place, turn: one.ways[0].turn, solver: one)]), one)
    }
    let (played, a) = try make(), (jumped, b) = try make()
    let bits = try (1...240).map { try played.bits(at: $0) }
    XCTAssertEqual(try jumped.bits(at: 240), bits[239])
    XCTAssertEqual(a.ways, b.ways)
    for tick in [33, 200, 7, 140] { XCTAssertEqual(try jumped.bits(at: tick), bits[tick - 1], "\(tick)") }
    // While it is drawn it goes on as far as there is time.
    let (live, c) = try make()
    var tick = 0
    while tick < 240 { tick = try live.advance(to: 240, within: 0.002) }
    XCTAssertEqual(try live.bits(at: 240), bits[239])
    XCTAssertEqual(a.ways, c.ways)
    // A push from outside, from tick 100 on.
    try played.control(at: 100, reading: []) { _ in [(body: 5, event: RigidImpulse(tick: 100, impulse: [0, 0, -40]))] }
    XCTAssertEqual(a.ways.count, 101)
    XCTAssertEqual(Array(b.ways.prefix(101)), a.ways)
    XCTAssertNotEqual(try played.bits(at: 240), bits[239])
    XCTAssertEqual(try played.bits(at: 100), bits[99])
  }
  /// What is steered another way before it has got anywhere begins as it does then, also when its first tick has to be given again because a wall gave way in that.
  func testItMayBeginAnotherWay() throws {
    let wall = Scenes.wall(8, 10), ties = Scenes.ties(wall, 3e5), fast = BodyMotion([0, 0.6, -2.1], speed: [0, 0, 25]), slow = BodyMotion([0, 0.6, -2.1], speed: [0, 0, 12])
    func made(_ start: BodyMotion) throws -> (BodyWorld, Lump) {
      let one = lump(1500, start, push: springs(1500, 0.6))
      return (try world(wall + [hull(V(start.place))], one, ties: ties), one)
    }
    let (first, one) = try made(fast), (other, _) = try made(slow)
    try first.goAhead(to: 1)
    one.begin(slow)
    try first.changed(after: 0)
    XCTAssertGreaterThan(first.retries, 0, "Its first tick had to be given again.")
    for tick in [1, 2, 60] { XCTAssertEqual(try first.bits(at: tick), try other.bits(at: tick), "\(tick)") }
  }
  func testWhatIsNoGuest() throws {
    let one = lump(1500, BodyMotion([0, 0.7, 0]))
    func made(_ bodies: [RigidBody], _ parts: [Int], passes: Set<Int> = [0], mass: Double = 1500) throws -> BodyWorld {
      try world(bodies, guests: [BodyGuest(parts, passes: passes, mass: mass, inertia: one.inertia, center: [0, 0.7, 0], solver: one)])
    }
    let own = hull([0, 0.7, 0])
    XCTAssertNoThrow(try made([Scenes.floor, own], [1]))
    for (parts, passes, mass) in [([Int](), Set([0]), 1500.0), ([0], [], 1500), ([2], [], 1500), ([1, 1], [], 1500), ([1], [1], 1500), ([1], [5], 1500), ([1], [], 0), ([1], [], .nan)] {
      XCTAssertThrowsError(try made([Scenes.floor, own], parts, passes: passes, mass: mass), "\(parts) \(passes) \(mass)")
    }
    XCTAssertThrowsError(try made([Scenes.floor, Scenes.body(.sphere(1), [0, 0.7, 0]) { $0.joints = [RigidJoint(target: Scenes.floor.id, kind: .ball)] }], [1]))
    XCTAssertThrowsError(try world([Scenes.floor, own], guests: [BodyGuest([1], mass: 1, inertia: [1, 1, 1], center: .zero, solver: one), BodyGuest([1], mass: 1, inertia: [1, 1, 1], center: .zero, solver: one)]))
  }
}
