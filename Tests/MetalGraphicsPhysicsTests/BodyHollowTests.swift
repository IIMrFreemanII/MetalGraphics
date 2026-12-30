#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Loose things with holes and hollows: each is met by how far places are from its surface.
final class BodyHollowTests: XCTestCase {
  private func deepest(_ world: BodyWorld, _ ticks: some Sequence<Int>) throws -> Float { try ticks.reduce(0) { max($0, try world.evaluate(at: $1).penetration) } }
  /// Where the thing is, and how it is turned: a body lies in the axes in which it turns evenly.
  private func thing(_ world: BodyWorld, _ i: Int, _ body: RigidBody, at tick: Int) throws -> (position: V, rotation: simd_quatf) {
    let pose = try world.body(i, at: tick)
    guard case .exact(let shape) = body.shape else { return (pose.position, pose.rotation) }
    return shape.thing(pose.position, pose.rotation)
  }

  /// A box that is met as it is does what a box does: on a plane, on triangles, on another box, and on one of its own kind.
  func testABoxAsItIs() throws {
    let half = V(0.1, 0.05, 0.08), form = Form.box(half)
    func slide(_ crate: RigidBody, _ floor: RigidBody) throws -> [(position: V, rotation: simd_quatf)] {
      var crate = crate
      crate.settings.velocity = [2.5, 0, 0.3]
      let world = try world([crate, floor, Scenes.body(.plane, [0, floor.settings.mass > 0 ? -0.2 : 0, 0], 0)], duration: 240)
      return try stride(from: 20, through: 240, by: 20).map { try thing(world, 0, crate, at: $0) }
    }
    let start = V(-0.7, half.y + 0.0005, 0.013), wide = V(4, 0.2, 4)
    let plain = try slide(Scenes.body(.box(half: half), start, 2), Scenes.floor)
    for (name, floor) in [("a plane", Scenes.floor), ("triangles", try Form.sheet(8, 40).body()), ("a box", Scenes.body(.box(half: wide), [0, -wide.y, 0], 0)), ("one of its kind", try Form.box([1.2, 0.1, 0.5]).body([0, -0.1, 0], 1e6))] {
      let own = try slide(try form.body(start, 2), floor)
      for (k, (a, b)) in zip(plain, own).enumerated() {
        XCTAssertLessThan(distance(a.position, b.position), 0.012, "on \(name), \(k): \(a.position) \(b.position)")
        XCTAssertEqual(b.position.y, half.y, accuracy: 0.001, "on \(name), \(k)")
        XCTAssertGreaterThan(abs(b.rotation.act([0, 1, 0]).y), 0.9998, "on \(name), \(k)")
      }
    }
  }
  func testAStack() throws {
    let half = V(repeating: 0.1), form = Form.box(half)
    let world = try world([Scenes.floor] + (0..<6).map { try form.body([0.004 * Float($0 % 3), 0.1 + 0.2 * Float($0), 0], 4, turned: simd_quatf(angle: 0.1 * Float($0), axis: [0, 1, 0])) }, duration: 720)
    for i in 1...6 {
      let end = try world.body(i, at: 720)
      XCTAssertLessThan(length(end.velocity), 0.002, "\(i)")
      XCTAssertEqual(end.position.y, 0.1 + 0.2 * Float(i - 1), accuracy: 0.003, "\(i)")
      XCTAssertLessThan(length(SIMD2(end.position.x, end.position.z)), 0.02, "\(i)")
    }
  }

  /// A ring that hangs in another one hangs twice their inner radius below it.
  func testLinkedRings() throws {
    let wide: Float = 0.1, thick: Float = 0.015, ring = Form.ring(wide, thick)
    // The first turned so that its hole looks along z, the second so that it looks along x.
    let first = simd_quatf(angle: .pi / 2, axis: [1, 0, 0]), second = simd_quatf(angle: .pi / 2, axis: [0, 0, 1]), far = -2 * (wide - thick)
    for mass in [Float(0.5), 5] {
      let world = try world([try ring.body(turned: first), try ring.body([0, far + 0.004, 0], mass, turned: second), try ring.body([0, 2 * far + 0.008, 0], mass, turned: first)], duration: 960)
      for i in 1...2 {
        let end = try world.body(i, at: 960)
        XCTAssertEqual(end.position.y, far * Float(i), accuracy: 0.0015, "\(mass) kg, \(i)")
        XCTAssertLessThan(length(SIMD2(end.position.x, end.position.z)), 0.004, "\(mass) kg, \(i)")
      }
      XCTAssertLessThan(try deepest(world, stride(from: 1, through: 960, by: 7)), 0.0015)
    }
  }
  /// One that is thrown over a peg lies around it.
  func testARingOnAPeg() throws {
    let peg = Scenes.body(.capsule(radius: 0.03, halfLength: 0.12), [0, 0.12, 0], 0), ring = try Form.ring(0.1, 0.02).body([0.02, 0.4, 0.01], 0.5, turned: simd_quatf(angle: 0.25, axis: [0, 0, 1]))
    let world = try world([Scenes.floor, peg, ring], duration: 720), end = try world.body(2, at: 720)
    XCTAssertEqual(end.position.y, 0.02, accuracy: 0.001)
    XCTAssertLessThan(length(SIMD2(end.position.x, end.position.z)), 0.1 - 0.02 - 0.03 + 0.001)
    XCTAssertLessThan(length(end.velocity), 0.01)
    XCTAssertLessThan(try deepest(world, stride(from: 1, through: 720, by: 7)), 0.002)
  }

  /// A cup that slides over a table takes along what is in it.
  func testACupWithBalls() throws {
    let cup = try Form.cup(0.05, 0.05, 0.1, 0.006).body([0, 0, 0], 0.3) { $0.velocity = [1.2, 0, 0] }
    let balls = [V(0, 0.03, 0), V(0.012, 0.071, 0.004), V(-0.01, 0.115, -0.003)].map { at in Scenes.body(.sphere(0.02), at, 0.03) { $0.velocity = [1.2, 0, 0] } }
    let world = try world([Scenes.floor, cup] + balls, duration: 480)
    XCTAssertLessThan(try deepest(world, stride(from: 1, through: 480, by: 7)), 0.002)
    guard case .exact(let shape) = cup.shape else { return XCTFail() }
    let pose = try world.body(1, at: 480), place = shape.thing(pose.position, pose.rotation)
    XCTAssertGreaterThan(place.position.x, 0.08)
    XCTAssertGreaterThan(place.rotation.act([0, 1, 0]).y, 0.9999)
    for i in 2...4 {
      let at = place.rotation.inverse.act(try world.body(i, at: 480).position - place.position)
      XCTAssertLessThan(length(SIMD2(at.x, at.z)), 0.05 - 0.006 - 0.02 + 0.001, "\(i)")
      XCTAssertGreaterThan(at.y, 0.025, "\(i)")
      XCTAssertLessThan(at.y, 0.1, "\(i)")
    }
  }
  /// Cups that get wider toward the top sit in each other, as far down as their walls let them.
  func testCupsInCups() throws {
    let (foot, rim, high, wall): (Float, Float, Float, Float) = (0.03, 0.045, 0.11, 0.004), form = Form.cup(foot, rim, high, wall)
    let world = try world([Scenes.floor] + (0..<4).map { try form.body([0, 0.05 * Float($0), 0], 0.1) }, duration: 720)
    XCTAssertLessThan(try deepest(world, stride(from: 1, through: 720, by: 7)), 0.002)
    // One sits on the walls of the one below: where the outside of the upper is as wide as the inside of the lower.
    let apart = wall * high / (rim - foot)
    for i in 1...4 {
      let end = try world.body(i, at: 720), y = try world.body(1, at: 720).position.y + apart * Float(i - 1)
      XCTAssertEqual(end.position.y, y, accuracy: 0.004 * Float(i), "\(i)")
      XCTAssertLessThan(length(end.velocity), 0.01, "\(i)")
    }
  }
  /// A bowl that is put over a ball holds it, and one that lies on its round side rocks and comes to rest.
  func testABowlEitherWay() throws {
    let bowl = Form.bowl(0.1, 0.008), over = simd_quatf(angle: .pi, axis: [1, 0, 0])
    let held = try bowl.body([0, 0.16, 0], 0.4, turned: over)
    let world = try world([Scenes.floor, held, Scenes.body(.sphere(0.04), [0.02, 0.04, 0], 0.2) { $0.velocity = [0.8, 0, 0.5] },
                           try bowl.body([1, 0.026, 0], 0.4, turned: simd_quatf(angle: 0.6, axis: [0, 0, 1]))], duration: 2400)
    XCTAssertLessThan(try deepest(world, stride(from: 1, through: 2400, by: 31)), 0.002)
    guard case .exact(let shape) = held.shape else { return XCTFail() }
    let pose = try world.body(1, at: 2400), place = shape.thing(pose.position, pose.rotation), ball = try world.body(2, at: 2400)
    XCTAssertEqual(place.position.y, 0.1, accuracy: 0.002)
    XCTAssertLessThan(length(SIMD2(ball.position.x - place.position.x, ball.position.z - place.position.z)), 0.06)
    // Its inside begins 8 mm above the ground where it stands upright.
    let other = try world.body(3, at: 2400), stands = shape.thing(other.position, other.rotation)
    XCTAssertGreaterThan(stands.rotation.act([0, 1, 0]).y, 0.99)
    XCTAssertEqual(stands.position.y + stands.rotation.act([0, 0.1, 0]).y, 0.108, accuracy: 0.002)
  }

  /// Rings, cups and bowls thrown at walls of 8 mm and at a sheet without any thickness, at 72 km/h: none gets through, and none stays stuck. Such ticks are done in parts, for a ring that comes
  /// down on its edge turns by more than a radian until the tick is over.
  func testNothingGoesThrough() throws {
    let forms = [Form.ring(0.1, 0.02), .cup(0.05, 0.05, 0.1, 0.006), .bowl(0.09, 0.01)], shapes = try forms.map { try ExactShape(loose: $0.positions, $0.indices) }
    let walls = [("a box", Scenes.body(.box(half: [4, 0.004, 4]), .zero, 0), Float(0.004)), ("triangles", try Form.box([4, 0.004, 4]).body(), 0.004), ("a sheet", try Form.sheet(8, 32).body(), 0)]
    for (name, wall, half) in walls {
      var seed: UInt64 = 11
      func next() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float((seed >> 33) & 0xffffff) / Float(0x1000000) }
      var bodies = [wall]
      for k in 0..<60 {
        let at = V(0.6 * (Float(k % 8) - 3.5), 0.35, 0.6 * (Float(k / 8) - 3.5)), axis = normalize(V(next() - 0.5, next() - 0.5, next() - 0.5) + 1e-4), turn = simd_quatf(angle: 3.1 * next(), axis: axis)
        let place = shapes[k % 3].body(at, turn), way = 20 * normalize(V(0.4 * (next() - 0.5), -1, 0.4 * (next() - 0.5)))
        bodies.append(Scenes.body(.exact(shapes[k % 3]), place.position, 0.5, turned: place.rotation) { $0.velocity = way })
      }
      let world = try world(bodies, duration: 120)
      for tick in [24, 120] {
        let end = try world.evaluate(at: tick)
        for (k, b) in end.bodies.enumerated().dropFirst() where max(abs(b.position.x), abs(b.position.z)) < 3.8 {
          XCTAssertGreaterThan(forms[(k - 1) % 3].points(bodies[k], b).map(\.y).min()!, half - 0.004, "\(k) at \(name), \(tick)")
        }
      }
      XCTAssertEqual((1...24).map { world.numbers(at: $0).looks }.max(), 4, name)
      XCTAssertEqual(world.numbers(at: 120).halt, 0)
    }
  }
  /// What moves by itself is where it has to be at the end of a tick that is done in parts, too, and pushes from outside push once.
  func testTicksInParts() throws {
    let ring = Form.ring(0.1, 0.02), lift = Scenes.body(.box(half: [1, 0.004, 1]), .zero, 0)
    let thrown = try ring.body([0.1, 0.5, 0], 0.5, turned: simd_quatf(angle: 0.9, axis: [1, 0, 0])) { $0.velocity = [0, -30, 0] }
    // Far away, and pushed while the other one comes down.
    let far = Scenes.body(.box(half: [0.1, 0.1, 0.1]), [5, 3, 0], 2) { $0.impulses = [RigidImpulse(tick: 2, impulse: [0, 6, 0])] }
    let ways: [(Int) -> BodyPlace] = [{ BodyPlace([0, 0.01 * Float($0), 0]) }], world = try world([thrown, far, lift], duration: 60, ways: ways)
    for tick in 1...60 {
      XCTAssertEqual(try world.body(2, at: tick).position, V(0, 0.01 * Float(tick), 0), "\(tick)")
      XCTAssertGreaterThan(ring.points(thrown, try world.body(0, at: tick)).map(\.y).min()!, 0.01 * Float(tick) - 0.004, "\(tick)")
      XCTAssertEqual(try world.body(1, at: tick).velocity.y, -9.81 * Float(tick) / 120 + (tick > 2 ? 3 : 0), accuracy: 0.001, "\(tick)")
    }
    XCTAssertTrue((1...5).contains { world.numbers(at: $0).looks == 4 })
  }
  /// The same bits however one gets to a tick.
  func testTheSameHoweverOneGetsThere() throws {
    let forms = [Form.ring(0.08, 0.02), .cup(0.05, 0.06, 0.12, 0.008), .bowl(0.09, 0.01)]
    var bodies = [Scenes.floor]
    for k in 0..<12 {
      let at = V(0.03 * Float(k % 4), 0.15 + 0.16 * Float(k), 0.02 * Float(k % 5)), turn = simd_quatf(angle: 0.4 * Float(k), axis: normalize([1, 2, Float(k % 3)]))
      bodies.append(try forms[k % 3].body(at, 0.5, turned: turn) { if k % 4 == 3 { $0.velocity = [0, -25, 0] } })
    }
    let straight = try world(bodies, duration: 360), end = try straight.bits(at: 360), other = try world(bodies, duration: 360)
    for tick in 0...130 { _ = try other.poseBuffer(at: tick) }
    XCTAssertEqual(try other.bits(at: 77), try straight.bits(at: 77))
    XCTAssertEqual(try other.bits(at: 360), end)
    XCTAssertEqual(try other.bits(at: 130), try straight.bits(at: 130))
  }

  /// Rings, cups and bowls thrown down stairs, over each other.
  func testDownTheStairs() throws {
    let stairs = Form.stairs(6, 0.3, 0.18, 2), forms = [Form.ring(0.08, 0.02), .cup(0.05, 0.06, 0.12, 0.008), .bowl(0.09, 0.01)]
    var bodies = [Scenes.body(.plane, [0, -0.18, 0], 0), try stairs.body()]
    for k in 0..<12 {
      bodies.append(try forms[k % 3].body([1.65 - 0.02 * Float(k % 3), 1.25 + 0.25 * Float(k / 4), -0.6 + 0.4 * Float(k % 4)], 0.5, turned: simd_quatf(angle: 0.4 * Float(k), axis: normalize([1, 2, Float(k % 3)]))) { $0.velocity = [-1.2, 0, 0] })
    }
    let world = try world(bodies, duration: 960)
    XCTAssertLessThan(try deepest(world, stride(from: 1, through: 960, by: 7)), 0.006)
    for i in 2..<bodies.count {
      let end = try world.body(i, at: 960)
      XCTAssertGreaterThan(end.position.y, -0.18 + 0.01, "\(i)")
      if abs(end.position.z) < 0.9, end.position.x > 0.05, end.position.x < 1.75 { XCTAssertGreaterThan(stairs.distance(end.position), 0.005, "\(i): \(end.position)") }
    }
  }
}
