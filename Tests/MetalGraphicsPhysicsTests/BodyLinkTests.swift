import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Solid bodies on the GPU that are held together, joined or pushed from outside (docs/Physics.md ▸ Many bodies).
final class BodyLinkTests: XCTestCase {
  private let cube: RigidShape = .box(half: [0.1, 0.1, 0.1])

  // MARK: held together

  /// Eight boxes held together do what one box of their size does.
  func testHeldMovesAsOne() throws {
    let spins: (inout RigidSettings) -> Void = { $0.velocity = [1, 0, 0.3]; $0.angular = [2, 1, 3] }
    var many = Scenes.eight([0, 1.5, 0])
    for i in many.indices { spins(&many[i].settings) }
    let whole = try world([Scenes.body(.box(half: [0.2, 0.2, 0.2]), [0, 1.5, 0], 4, spins)]), parts = try world(Scenes.held(many, 1))
    XCTAssertEqual(parts.count, 9)
    XCTAssertEqual(parts.bonds.count, 1)
    let a = try whole.body(0, at: 120), f = try parts.evaluate(at: 120)
    for (k, b) in f.bodies.prefix(8).enumerated() {
      XCTAssertLessThan(distance(b.position, a.position + a.rotation.act(many[k].position - [0, 1.5, 0])), 2e-3)
      XCTAssertTrue(b.isHeld)
    }
  }
  /// They come to lie as one box does, and slide as one.
  func testHeldLiesAndSlides() throws {
    let slope: V = [9.81 * sin(0.6), -9.81 * cos(0.6), 0], one = Scenes.body(.box(half: [0.2, 0.2, 0.2]), [0, 0.2, 0], 4)
    let whole = try world([Scenes.floor, one], gravity: slope).body(1, at: 240), parts = try world([Scenes.floor] + Scenes.held(Scenes.eight([0, 0.2, 0]), 5), gravity: slope).evaluate(at: 240)
    for k in 0..<4 {
      let pair = parts.bodies[1 + 2 * k].position + parts.bodies[2 + 2 * k].position
      XCTAssertEqual(pair.x / 2, whole.position.x, accuracy: 0.01 * whole.position.x)
    }
    XCTAssertGreaterThan(whole.position.x, 1)
  }
  func testBreaksWhenItFallsFarEnough() throws {
    let lying = try world([Scenes.floor] + Scenes.held(Scenes.eight([0, 0.2, 0]), 0.5))
    let still = try lying.evaluate(at: 720)
    XCTAssertTrue(still.bodies[1...8].allSatisfy(\.isHeld))
    XCTAssertNil(lying.broken(lying.bonds[0]))
    XCTAssertEqual(still.bodies[1].position.y, 0.1, accuracy: 0.002)
    XCTAssertEqual(still.bodies[8].position.y, 0.3, accuracy: 0.002)

    let falling = try world([Scenes.floor] + Scenes.held(Scenes.eight([0, 1.2, 0]), 2))
    try falling.prepare()
    let tick = try XCTUnwrap(falling.broken(falling.bonds[0]))
    XCTAssertEqual(tick, 54, accuracy: 2)   // 1 m: 0.45 s
    XCTAssertTrue(try falling.evaluate(at: tick - 1).bodies[1...8].allSatisfy(\.isHeld))
    XCTAssertFalse(try falling.evaluate(at: tick).bodies[1...8].contains(where: \.isHeld))
    // The same again, however one gets there.
    let end = try falling.bits(at: 720), again = try world([Scenes.floor] + Scenes.held(Scenes.eight([0, 1.2, 0]), 2))
    for tick in 0...720 { _ = try again.poseBuffer(at: tick) }
    XCTAssertEqual(try again.bits(at: 720), end)
    XCTAssertEqual(try falling.bits(at: 30), try again.bits(at: 30))
    XCTAssertEqual(try falling.bits(at: 720), end)
    // Falls from 0.1 m less far, and holds.
    XCTAssertTrue(try world([Scenes.floor] + Scenes.held(Scenes.eight([0, 0.3, 0]), 2)).evaluate(at: 720).bodies[1...8].allSatisfy(\.isHeld))
  }
  func testABallBreaksOnlyWhatItHits() throws {
    let ball = Scenes.body(.sphere(0.1), [-1.5, 0.3, 0], 3) { $0.velocity = [8, 0, 0] }
    let world = try world([Scenes.floor, ball] + Scenes.held(Scenes.eight([0, 0.2, 0]), 0.5) + Scenes.held(Scenes.eight([0, 0.2, 5]), 0.5))
    let end = try world.evaluate(at: 240)
    XCTAssertNotNil(world.broken(world.bonds[0]))
    XCTAssertNil(world.broken(world.bonds[1]))
    XCTAssertFalse(end.bodies[2..<10].contains(where: \.isHeld))
    XCTAssertTrue(end.bodies[10..<18].allSatisfy(\.isHeld))
  }

  // MARK: pushed

  func testKicks() throws {
    // Off its middle it turns as well.
    let free = try world([Scenes.body(.sphere(0.2), .zero) { $0.impulses = [RigidImpulse(tick: 5, impulse: [0, 1, 0], lever: [0.1, 0, 0])] }], gravity: .zero)
    XCTAssertEqual(try free.body(0, at: 5).velocity, .zero)
    XCTAssertEqual(try free.body(0, at: 6).velocity.y, 1, accuracy: 1e-5)
    XCTAssertEqual(try free.body(0, at: 6).angular.z, 6.25, accuracy: 0.001)

    // A kick goes to all of what is held together, and breaks it when it is hard enough.
    var bodies = Scenes.held(Scenes.eight([0, 0.2, 0]), 1)
    bodies[0].settings.impulses = [RigidImpulse(tick: 10, impulse: [0, 2, 0])]   // 0.5 m/s of 4 kg
    let soft = try world([Scenes.floor] + bodies).evaluate(at: 11).bodies
    XCTAssertTrue(soft[1...8].allSatisfy(\.isHeld))
    XCTAssertEqual(soft[1...8].map(\.velocity.y).reduce(0, +) / 8, 0.45, accuracy: 0.05)   // The far edge pushes itself off the ground.
    bodies[0].settings.impulses = [RigidImpulse(tick: 10, impulse: [0, 6, 0])]
    XCTAssertFalse(try world([Scenes.floor] + bodies).evaluate(at: 30).bodies[1...8].contains(where: \.isHeld))
  }
  /// Something that acts on what it finds.
  func testControl() throws {
    let world = try world([Scenes.floor] + Scenes.held(Scenes.eight([0, 0.2, 0]), 1)), first = world.version
    _ = try world.poseBuffer(at: 300)
    func kick(_ tick: Int, _ impulse: V) throws {
      try world.control(at: tick, reading: Array(1...8)) { poses in
        XCTAssertEqual(poses.count, 8)
        return poses.indices.map { ($0 + 1, RigidImpulse(tick: tick, impulse: impulse)) }
      }
    }
    try kick(20, [0, 0.4, 0])   // each of half a kilogram
    XCTAssertNotEqual(world.version, first)
    XCTAssertEqual(world.through, 20)
    XCTAssertEqual(try world.evaluate(at: 21).bodies[3].velocity.y, 0.8, accuracy: 0.1)
    XCTAssertNil(world.broken(world.bonds[0]))
    try kick(120, [0, 1, 0])
    XCTAssertGreaterThan(try world.evaluate(at: 121).bodies[3].velocity.y, 1.5)
    XCTAssertEqual(world.broken(world.bonds[0]), 121)
    XCTAssertTrue(try world.body(3, at: 120).isHeld)
    try kick(600, [0, 1, 0])
    XCTAssertGreaterThan(try world.evaluate(at: 601).bodies[3].velocity.y, 1.5)
    // What came before stays as it was, and it is all the same a second time.
    let end = try world.bits(at: 720)
    XCTAssertEqual(try world.evaluate(at: 21).bodies[3].velocity.y, 0.8, accuracy: 0.1)
    XCTAssertEqual(try world.bits(at: 720), end)
    // Earlier than something that is kicked later: both stay.
    try kick(500, [0, 0.5, 0])
    XCTAssertGreaterThan(try world.evaluate(at: 601).bodies[3].velocity.y, 1.5)
    XCTAssertThrowsError(try world.control(at: 601, reading: [0]) { _ in [(0, RigidImpulse(tick: 601, impulse: [0, 1, 0]))] }, "The floor has no mass.")
    XCTAssertThrowsError(try world.control(at: 601, reading: [1]) { _ in [(1, RigidImpulse(tick: 600, impulse: [0, 1, 0]))] }, "It is over.")
  }
  /// Pushed from outside tick by tick, as water does.
  func testItIsPushedInStep() throws {
    let bodies = [Scenes.body(cube, .zero), Scenes.body(cube, [3, 0, 0], 1000)]
    func run(_ look: (BodyWorld, Int) throws -> Void) throws -> BodyWorld {
      let world = try self.world(bodies, gravity: V.zero, duration: 100)
      XCTAssertEqual(world.pushed, -1)
      for tick in 0..<60 {
        try look(world, tick)
        try world.push(at: tick, [(0, [0.01, 0, Float(tick) * 0.001], [0, 0.02, 0.01]), (1, [0, 0.005, 0], V.zero)])
        XCTAssertEqual(world.pushed, tick)
      }
      return world
    }
    let first = try run { world, tick in _ = try world.poseBuffer(at: tick) }, end = try first.evaluate(at: 60).bodies
    XCTAssertLessThan(distance(end[0].velocity, [0.6, 0, 1.77]), 1e-3)
    XCTAssertLessThan(distance(end[1].velocity, [0, 0.3, 0]), 1e-4)
    XCTAssertLessThan(distance(try first.body(0, at: 1).velocity, [0.01, 0, 0]), 1e-6)
    // Looked at only now and then.
    let other = try run { world, tick in if tick % 7 == 0 { _ = try world.poseBuffer(at: tick) } }
    XCTAssertEqual(try other.bits(at: 60), try first.bits(at: 60))
    XCTAssertThrowsError(try first.push(at: 59, []))
    // What is held together goes on together.
    let held = try world(Scenes.held(Scenes.eight(.zero), 10), gravity: .zero)
    try held.push(at: 0, (0..<8).map { ($0, V(0.5, 0, 0), V.zero) })
    XCTAssertEqual(try held.body(4, at: 1).velocity.x, 0.5, accuracy: 1e-4)
    XCTAssertEqual(try held.body(8, at: 1).velocity.x, 0.5, accuracy: 1e-4)
  }

  // MARK: joined

  /// A pendulum swings as the formula says, and as high after five swings as at first.
  func testAPendulum() throws {
    let anchor = Scenes.body(.sphere(0.01), .zero, 0)
    for (kind, linked) in [(RigidJointKind.distance, true), (.ball, true), (.hinge, true), (.distance, false), (.ball, false), (.hinge, false)] {
      let bob = Scenes.body(.sphere(0.05), [1, 0, 0]) {
        $0.joints = [kind == .distance ? RigidJoint(target: anchor.id, kind: kind) : RigidJoint(target: anchor.id, kind: kind, anchor: [-1, 0, 0])]
      }
      let world = try world([anchor, bob], duration: 2000, linked: linked)
      // On a rod it turns with it, which makes the swing a little longer.
      let more: Double = kind == .distance ? 0 : 0.4 * 0.05 * 0.05
      var angle = Double.pi / 2, speed = 0.0, peaks = [Float](), last = try world.body(1, at: 0).position.y, rising = false
      for tick in 1...1500 {
        for _ in 0..<100 {
          speed -= 9.81 / (1 + more) * sin(angle) / 12000
          angle += speed / 12000
        }
        let p = try world.body(1, at: tick).position
        if tick == 240 { XCTAssertLessThan(distance(p, [Float(sin(angle)), Float(-cos(angle)), 0]), 0.03, "\(kind)") }
        XCTAssertEqual(length(p), 1, accuracy: 0.002, "\(kind) at \(tick)")
        if p.y < last, rising { peaks.append(last) }
        (rising, last) = (p.y > last, p.y)
      }
      // Two peaks a swing: one on each side.
      guard peaks.count > 9 else { return XCTFail("\(kind): \(peaks)") }
      XCTAssertGreaterThan(1 + peaks[9], 0.98, "\(kind): \(peaks)")
      XCTAssertLessThan(1 + peaks.max()!, 1.005, "\(kind): \(peaks)")
    }
  }
  func testLimitsAndMotors() throws {
    for linked in [true, false] {
      let anchor = Scenes.body(.sphere(0.1), .zero, 0)
      func joined(_ joint: RigidJoint, _ at: V = .zero, gravity: V = .zero) throws -> BodyWorld { try world([anchor, Scenes.body(.box(half: [0.2, 0.2, 0.2]), at) { $0.joints = [joint] }], gravity: gravity, linked: linked) }
      let turns = try joined(RigidJoint(target: anchor.id, kind: .hinge, speed: 1, effort: 100)).body(1, at: 60)
      XCTAssertEqual(turns.rotation.angle, 0.5, accuracy: 0.005)
      let slides = try joined(RigidJoint(target: anchor.id, kind: .slider, speed: 1, effort: 100)).body(1, at: 60)
      XCTAssertEqual(slides.position.z, 0.5, accuracy: 0.005)
      // A hinge goes as far down as it may, and stays there. So does a drawer.
      let down = try joined(RigidJoint(target: anchor.id, kind: .hinge, anchor: [-1, 0, 0], lower: -0.3, upper: 0.3), [1, 0, 0], gravity: [0, -9.81, 0]).evaluate(at: 480)
      XCTAssertEqual(down.bodies[1].position.y, -sin(Float(0.3)), accuracy: 0.01)
      XCTAssertLessThan(down.jointError, 0.01)
      let drawer = try joined(RigidJoint(target: anchor.id, kind: .slider, axis: [0, 1, 0], lower: -0.4, upper: 0.2), gravity: [0, -9.81, 0]).evaluate(at: 480)
      XCTAssertEqual(drawer.bodies[1].position.y, -0.4, accuracy: 0.005)
      XCTAssertLessThan(distance(drawer.bodies[1].position * [1, 0, 1], .zero), 0.002)
      // A motor that is too weak holds nothing: 1 kg at 1 m takes 9.81 N·m.
      for (effort, holds) in [(Float(5), false), (15, true)] {
        let world = try joined(RigidJoint(target: anchor.id, kind: .hinge, anchor: [-1, 0, 0], lower: -3, upper: 3, speed: 0, effort: effort), [1, 0, 0], gravity: [0, -9.81, 0])
        let y = try world.body(1, at: 120).position.y
        if holds { XCTAssertEqual(y, 0, accuracy: 0.02) } else { XCTAssertLessThan(y, -0.5) }
      }
    }
  }
  /// What is fixed to something else stays as it is.
  func testFixed() throws {
    for linked in [true, false] {
      let post = Scenes.body(cube, .zero, 0), arm = Scenes.body(.box(half: [0.5, 0.05, 0.05]), [0.6, 0, 0], 5, turned: simd_quatf(angle: 0.3, axis: [1, 0, 0])) {
        $0.joints = [RigidJoint(target: post.id, kind: .fixed, anchor: [-0.5, 0, 0], otherAnchor: [0.1, 0, 0])]
      }
      let end = try world([post, arm], linked: linked).evaluate(at: 600)
      XCTAssertLessThan(distance(end.bodies[1].position, [0.6, 0, 0]), 0.005)
      XCTAssertLessThan((end.bodies[1].rotation * arm.rotation.inverse).angle, 0.01)
      XCTAssertLessThan(length(end.bodies[1].velocity), 0.01)
    }
  }
  /// Two that are joined touch only when they are told to.
  func testJoinedDoNotTouch() throws {
    for linked in [true, false] {
      for collide in [false, true] {
        let one = Scenes.body(cube, .zero, 0), other = Scenes.body(cube, [0.15, 0, 0]) { $0.joints = [RigidJoint(target: one.id, kind: .ball, anchor: [-0.05, 0, 0], otherAnchor: [0.1, 0, 0], collide: collide)] }
        let pairs = try world([one, other], gravity: .zero, linked: linked).evaluate(at: 1).pairs
        XCTAssertEqual(pairs, collide ? 1 : 0)
      }
    }
  }
}
