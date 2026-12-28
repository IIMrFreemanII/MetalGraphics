import MetalGraphicsPhysics
import XCTest
import simd

final class RigidWorldTests: XCTestCase {
  let floorBody = RigidBody(shape: .plane, settings: .init(mass: 0))
  func testFreeFallAndCheckpoint() throws {
    let world = try RigidWorld([RigidBody(shape: .sphere(0.1), position: [0, 10, 0])])
    let f = try world.evaluate(at: 60)
    XCTAssertEqual(f.bodies[0].position.y, 10 - 9.81 * 0.125, accuracy: 0.021)
    let checkpoint = world.checkpoint()
    let p = try world.evaluate(at: 120).bodies[0]
    var v: Float = 0
    var y: Float = 10
    for _ in 0..<120 {
      v -= 9.81 / 120
      y += v / 120
    }
    XCTAssertEqual(p.position.y, y, accuracy: 0.0001)
    try world.restore(checkpoint)
    XCTAssertEqual(try world.evaluate(at: 120).bodies[0].position, p.position)
    let submissions = world.submissions
    _ = try world.poseBuffer(at: 90)
    XCTAssertEqual(world.submissions, submissions)
  }
  /// One that runs longer goes the same way, and on.
  func testItRunsAsLongAsItIsAsked() throws {
    var ball = RigidBody(shape: .sphere(0.1), position: [0, 0.5, 0])
    ball.settings.velocity = [0.5, 0, 0]
    ball.settings.impulses = [.init(tick: 100, impulse: [0, 1, 0]), .init(tick: 1500, impulse: [0, 3, 0])]
    let short = try RigidWorld([ball, floorBody]), long = try RigidWorld([ball, floorBody], duration: 3000)
    for tick in [60, 130, 720] { XCTAssertEqual(try long.evaluate(at: tick).bodies[0].position, try short.evaluate(at: tick).bodies[0].position) }
    XCTAssertEqual(try long.evaluate(at: 1500).bodies[0].position.y, 0.1, accuracy: 0.003)
    XCTAssertGreaterThan(try long.evaluate(at: 1530).bodies[0].position.y, 0.4)
    XCTAssertEqual(try long.evaluate(at: 3000).tick, 3000)
    XCTAssertThrowsError(try short.evaluate(at: 721))
    XCTAssertThrowsError(try RigidWorld([ball], duration: RigidWorld.longest + 1))
    XCTAssertEqual(RigidWorld.ticks(for: 10), RigidWorld.longest)
    XCTAssertEqual(RigidWorld.ticks(for: 1000), 4193)
    XCTAssertNoThrow(try RigidWorld((0..<1000).map { RigidBody(shape: .sphere(0.1), position: [Float($0), 1, 0]) }, duration: RigidWorld.ticks(for: 1000)))
  }
  /// What is worked out beside the world, tick by tick, turns and moves bodies as it says, and is there again after going back.
  func testItIsPushedInStep() throws {
    var box = RigidBody(shape: .box(half: [0.1, 0.2, 0.3]), position: [0, 5, 0], rotation: simd_quatf(angle: 0.7, axis: normalize([1, 2, 3])), settings: .init(mass: 3))
    // One that comes later stays where it is.
    box.settings.impulses = [.init(tick: 50, impulse: [0, 0, 6])]
    let world = try RigidWorld([box, floorBody], gravity: .zero, duration: 200)
    let weight = try XCTUnwrap(world.weight(of: 0))
    XCTAssertEqual(weight.mass, 3, accuracy: 1e-5)
    XCTAssertEqual(weight.inertia.x, 3 * (0.04 + 0.09) / 3, accuracy: 1e-5)
    XCTAssertNil(world.weight(of: 1))
    var point: RigidCheckpoint?
    for tick in 0..<40 {
      if tick == 20 { point = world.checkpoint() }
      _ = try world.poseBuffer(at: tick)
      try world.push(at: tick, [(0, [0.01, 0, 0], [0, 0.02, 0.01]), (1, [1, 0, 0], .zero)])
    }
    XCTAssertEqual(world.pushed, 39)
    XCTAssertThrowsError(try world.push(at: 39, []), "every tick once")
    let end = try world.evaluate(at: 60).bodies[0], early = try world.evaluate(at: 1).bodies[0]
    XCTAssertLessThan(distance(early.velocity, [0.01, 0, 0]), 1e-5)
    XCTAssertLessThan(distance(early.angular, [0, 0.02, 0.01]), 1e-5)
    XCTAssertLessThan(distance(end.velocity, [0.4, 0, 2]), 1e-3)
    try world.restore(XCTUnwrap(point))
    XCTAssertEqual(try world.evaluate(at: 60).bodies[0].position, end.position)
    XCTAssertEqual(try world.evaluate(at: 60).bodies[0].angular, end.angular)
  }
  func testStackAndSlide() throws {
    let box = RigidShape.box(half: [0.25, 0.25, 0.25])
    let stack = (0..<5).map { RigidBody(shape: box, position: [0, Float($0) * 0.5 + 0.26, 0]) }
    var smooth = RigidSettings()
    smooth.velocity = [3, 0, 0]
    smooth.friction = 0
    var rough = smooth
    rough.friction = 1
    let world = try RigidWorld(
      [floorBody] + stack + [
        RigidBody(shape: box, position: [0, 0.25, 3], settings: smooth),
        RigidBody(shape: box, position: [0, 0.25, 5], settings: rough),
      ])
    _ = try world.evaluate(at: 70)
    let check = world.checkpoint()
    try world.prepare()
    let f = try world.evaluate(at: 720)
    print(
      "stack", f.bodies[5].position, "depth", f.penetration, "wait", world.waitMilliseconds, "ms",
      world.dispatches, "dispatches")
    XCTAssertEqual(f.bodies[5].position.y, 2.25, accuracy: 0.015)
    XCTAssertLessThan(f.penetration, 0.005)
    XCTAssertEqual(f.bodies[6].position.x, 18, accuracy: 0.005)
    var slide: Float = 0
    var v: Float = 3
    for _ in 0..<720 {
      v = max(0, v - sqrt(0.6) * 9.81 / 120)
      slide += v / 120
    }
    XCTAssertEqual(f.bodies[7].position.x, slide, accuracy: 0.04)
    let lastMoving =
      try (1...720).last { tick in
        try world.evaluate(at: tick).bodies[1...5].contains { length($0.velocity) > 0.01 }
      } ?? 0
    print("settled at", lastMoving + 1, "ticks, slide error", abs(f.bodies[7].position.x - slide))
    XCTAssertLessThan(lastMoving, 240)
    try world.restore(check)
    XCTAssertEqual(try world.evaluate(at: 720).bodies.map(\.position), f.bodies.map(\.position))
  }
  func testSweepsAndGrowth() throws {
    let wall = RigidBody(shape: .box(half: [0.01, 1, 1]), settings: .init(mass: 0))
    var ball = RigidBody(shape: .sphere(0.1), position: [-1, 0, 0])
    ball.settings.velocity = [400, 0, 0]
    let world = try RigidWorld([ball, wall], gravity: .zero)
    XCTAssertLessThan(try world.evaluate(at: 2).bodies[0].position.x, -0.09)
    let layers = (0..<9).map { _ in RigidBody(shape: .plane, settings: .init(mass: 0)) }
    let crowded = try RigidWorld(
      [RigidBody(shape: .capsule(radius: 0.1, halfLength: 0.4), position: [0, 0.5, 0])] + layers,
      initialCapacity: 1)
    XCTAssertEqual(try crowded.evaluate(at: 12).pairs, 9)
    XCTAssertEqual(crowded.retries, 1)
  }
  func testPendulumAndLoadedHinge() throws {
    let anchor = RigidBody(shape: .sphere(0.1), settings: .init(mass: 0))
    var body = RigidBody(shape: .sphere(0.1), position: [1, 0, 0])
    var link = RigidJoint(target: anchor.id, kind: .distance)
    body.settings.joints = [link]
    let world = try RigidWorld([body, anchor])
    let f = try world.evaluate(at: 120)
    XCTAssertLessThan(f.jointError, 0.01)
    XCTAssertLessThan(f.bodies[0].position.x, 0)
    // Independent scalar pendulum reference, measured from the downward vertical.
    var theta = Double.pi / 2
    var omega = 0.0
    for _ in 0..<120 {
      omega -= 9.81 * sin(theta) / 120
      theta += omega / 120
    }
    XCTAssertLessThan(
      distance(f.bodies[0].position, [Float(sin(theta)), Float(-cos(theta)), 0]), 0.04)
    let zero = try RigidWorld([body, anchor])
    let origin = zero.checkpoint()
    _ = try zero.evaluate(at: 120)
    try zero.restore(origin)
    XCTAssertEqual(try zero.evaluate(at: 120).bodies[0].position, f.bodies[0].position)
    link.kind = .hinge
    link.anchor = [-1, 0, 0]
    link.lower = -0.3
    link.upper = 0.3
    body.settings.joints = [link]
    let loaded = try RigidWorld([body, anchor])
    let p = try loaded.evaluate(at: 480)
    XCTAssertEqual(p.bodies[0].position.y, -sin(Float(0.3)), accuracy: 0.02)
    XCTAssertLessThan(p.jointError, 0.01)
  }
  func testMotorsFilteringAndOffCenterImpulse() throws {
    let anchor = RigidBody(shape: .sphere(0.1), settings: .init(mass: 0))
    for kind in [RigidJointKind.hinge, .slider] {
      var moving = RigidBody(shape: .box(half: [0.2, 0.2, 0.2]))
      moving.settings.joints = [RigidJoint(target: anchor.id, kind: kind, speed: 1, effort: 100)]
      let world = try RigidWorld([moving, anchor], gravity: .zero)
      let state = try world.evaluate(at: 60)
      XCTAssertEqual(state.pairs, 0)
      let p = state.bodies[0]
      XCTAssertEqual(kind == .hinge ? p.rotation.angle : p.position.z, 0.5, accuracy: 0.005)
    }
    var free = RigidBody(shape: .sphere(0.2))
    free.settings.mask = 0
    free.settings.impulses = [RigidImpulse(tick: 5, impulse: [0, 1, 0], lever: [0.1, 0, 0])]
    let world = try RigidWorld([anchor, free], gravity: .zero)
    XCTAssertEqual(try world.evaluate(at: 5).bodies[1].velocity, .zero)
    let f = try world.evaluate(at: 6)
    XCTAssertEqual(f.pairs, 0)
    XCTAssertEqual(f.bodies[1].angular.z, 6.25, accuracy: 0.001)
  }

  func testConvexAndCrowdedReplay() throws {
    let tetra = RigidShape.convex([
      [-0.3, -0.2, -0.2], [0.3, -0.2, -0.2], [0, -0.2, 0.3], [0, 0.3, 0],
    ])
    let hull = RigidBody(shape: tetra, position: [0, 1, 0])
    let state = try RigidWorld([hull, floorBody]).evaluate(at: 200)
    XCTAssertEqual(state.bodies[0].position.y, 0.2, accuracy: 0.002)
    var sphere = RigidBody(shape: .sphere(0.25), position: [0, 0.6, 0])
    sphere.settings.velocity = [0, -1, 0]
    let bodies = [sphere] + (0..<35).map { _ in RigidBody(shape: .plane, settings: .init(mass: 0)) }
    let world = try RigidWorld(bodies, initialCapacity: 1)
    _ = try world.evaluate(at: 4)
    let point = world.checkpoint()
    let p = try world.evaluate(at: 45)
    XCTAssertEqual(world.retries, 1)
    XCTAssertEqual(p.pairs, 35)
    let previous = try world.poseBuffer(at: 45)
    try world.restore(point)
    XCTAssertEqual(try world.evaluate(at: 45).bodies[0].position, p.bodies[0].position)
    XCTAssertFalse(try world.poseBuffer(at: 45).buffer === previous.buffer)
    XCTAssertThrowsError(try RigidWorld([hull]).restore(point))
  }

  func testControllerBatch() throws {
    let world = try RigidWorld(
      [
        RigidBody(shape: .sphere(0.1), position: [1, 0, 0]),
        RigidBody(shape: .sphere(0.1), position: [-1, 0, 0]),
      ], gravity: .zero)
    let start = world.checkpoint()
    try world.control(at: 12, reading: [1, 0]) { poses in
      XCTAssertEqual(poses.map { $0.position.x }, [-1, 1])
      return [
        (1, RigidImpulse(tick: 15, impulse: [0, 2, 0])),
        (0, RigidImpulse(tick: 12, impulse: [1, 0, 0])),
      ]
    }
    XCTAssertEqual(world.submissions, 1)
    XCTAssertThrowsError(try world.restore(start))
    let frame = try world.evaluate(at: 16)
    XCTAssertEqual(frame.bodies[0].velocity, [1, 0, 0])
    XCTAssertEqual(frame.bodies[1].velocity, [0, 2, 0])
    XCTAssertEqual(world.submissions, 2)
  }
}
