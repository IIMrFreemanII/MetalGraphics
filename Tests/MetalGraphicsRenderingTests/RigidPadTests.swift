import MetalGraphicsPhysics
import XCTest
import simd

final class RigidPadTests: XCTestCase {
  typealias V = SIMD3<Float>
  private let box = RigidShape.box(half: V(repeating: 0.09))
  private let center = V(0, 1, 0)
  private let duration = 300

  private func proxy(mass: Float = 0) -> RigidBody {
    var settings = RigidSettings(mass: mass)
    settings.mask = 0
    return RigidBody(shape: .sphere(0.025), position: center, settings: settings)
  }

  private func jaws(force: Float = 38, friction: Float = 1.1) -> RigidDrive {
    let pads = (0..<8).map { i in
      let p = V(
        i & 1 == 0 ? -0.030 : 0.030, i & 2 == 0 ? -0.029 : 0.029,
        i & 4 == 0 ? -0.097 : 0.097)
      return RigidPad(centers: [p], radius: 0.01)
    }
    return RigidDrive(
      body: 0, targets: Array(repeating: .zero, count: duration + 1),
      first: 1, last: 240, maxForce: force, partner: 1, pads: pads, friction: friction)
  }

  func testMovingJawsCarryHeavyLoadReleaseAndReplay() throws {
    let load = RigidBody(shape: box, position: center, settings: .init(mass: 2.2))
    let path = (0...duration).map { t in
      center + V(0.40, 0.18, 0) * (1 - cos(Float(min(t, 180)) * .pi / 180))
    }
    let motor = RigidDrive(
      body: 1, targets: path, first: 1, last: duration, stiffness: 14000, damping: 155,
      maxForce: 450)
    let world = try RigidWorld(
      [load, proxy(mass: 0.45)], duration: duration, drives: [motor, jaws()])
    let first = try world.drive(1, at: 30)
    XCTAssertEqual(first.contactMask, 255)
    let point = world.checkpoint()
    try world.prepare()
    let end = try world.drive(1, at: 240)
    XCTAssertTrue(end.engaged)
    XCTAssertEqual(end.contactMask, 255)
    XCTAssertLessThanOrEqual(end.normalForce, 38.001)
    XCTAssertGreaterThan(end.frictionForce, 21)
    XCTAssertLessThanOrEqual(end.frictionForce, 1.1 * end.normalForce + 0.001)
    XCTAssertLessThan(end.slip, 0.005)
    XCTAssertEqual(end.impulse.y * 120, 2.2 * 9.81, accuracy: 0.05)
    let p = try world.body(0, at: 240)
    XCTAssertLessThan(distance(p.position, path[240]), 0.01)
    XCTAssertFalse(try world.drive(1, at: 241).engaged)
    XCTAssertEqual(try world.drive(1, at: 241).normalForce, 0)
    XCTAssertLessThan(try world.body(0, at: 300).position.y, center.y)
    let submissions = world.submissions
    XCTAssertEqual(try world.drive(1, at: 30), first)
    XCTAssertEqual(world.submissions, submissions)
    try world.restore(point)
    XCTAssertEqual(try world.drive(1, at: 240), end)
    XCTAssertEqual(try world.body(0, at: 240).position, p.position)
  }

  func testWeakAndFrictionlessJawsSlipAndCannotTransfer() throws {
    let load = RigidBody(shape: box, position: center)
    for row in [jaws(force: 3), jaws(friction: 0)] {
      var next = jaws()
      next.first = 90
      next.requires = 0
      next.capture = 100
      next.release = 100
      let world = try RigidWorld([load, proxy()], duration: duration, drives: [row, next])
      let slip = try world.drive(0, at: 10)
      XCTAssertTrue(slip.engaged)
      XCTAssertGreaterThan(slip.slip, 0.1)
      XCTAssertLessThanOrEqual(slip.normalForce, row.maxForce + 0.001)
      XCTAssertLessThanOrEqual(slip.frictionForce, row.friction * slip.normalForce + 0.001)
      XCTAssertTrue(try world.drive(0, at: 90).broken)
      XCTAssertFalse(try world.drive(1, at: 90).engaged)
      XCTAssertLessThan(try world.body(0, at: 90).position.y, 0)
    }
  }

  func testSeparatedPadsNeverPullAndOffsetImpulseSpinsPayload() throws {
    let load = RigidBody(shape: box, position: center)
    var drive = jaws(friction: 0)
    drive.pads = [RigidPad(centers: [[0.05, -0.101, 0]], radius: 0.01)]
    let miss = try RigidWorld([load, proxy()], gravity: .zero, duration: duration, drives: [drive])
    XCTAssertFalse(try miss.drive(0, at: 80).engaged)
    XCTAssertEqual(try miss.body(0, at: 80).position, center)
    drive.pads[0].centers = [[0.05, -0.097, 0]]
    let world = try RigidWorld(
      [load, proxy(mass: 0.45)], gravity: .zero, duration: duration, drives: [drive])
    let poses = try world.evaluate(at: 1).bodies
    XCTAssertGreaterThan(poses[0].angular.z, 0.1)
    XCTAssertGreaterThan(poses[0].velocity.y, 0)
    XCTAssertLessThan(length(poses[0].velocity + 0.45 * poses[1].velocity), 1e-6)
  }

  func testPalmSupportRoundAndConvexSurfacesAndFullMask() throws {
    let corners = (0..<8).map { i in
      V(i & 1 == 0 ? -0.09 : 0.09, i & 2 == 0 ? -0.09 : 0.09, i & 4 == 0 ? -0.09 : 0.09)
    }
    for shape in [box, .convex(corners), .sphere(0.09), .capsule(radius: 0.06, halfLength: 0.03)] {
      let load = RigidBody(shape: shape, position: center)
      var palm = jaws()
      let pad = RigidPad(centers: [[0, -0.099, 0]], radius: 0.01)
      palm.pads = Array(repeating: pad, count: 32)
      let world = try RigidWorld([load, proxy()], duration: duration, drives: [palm])
      let sample = try world.drive(0, at: 180)
      XCTAssertEqual(sample.contactMask, UInt32.max)
      XCTAssertEqual(sample.normalForce, 9.81, accuracy: 0.01)
      XCTAssertEqual(try world.body(0, at: 180).position.y, center.y, accuracy: 0.002)
    }
  }

  func testPalmCanConcentrateLoadOnFourOfTenPads() throws {
    let load = RigidBody(shape: box, position: center, settings: .init(mass: 2.2))
    var palm = jaws(force: 32)
    palm.pads = []
    for x: Float in [-0.052, 0.006] {
      for z: Float in [-0.029, 0.029] {
        palm.pads.append(RigidPad(centers: [[x, -0.10, z]], radius: 0.01))
      }
    }
    for i in 0..<6 {
      let p = V(-0.10, 0, Float(i) * 0.02 - 0.05)
      palm.pads.append(RigidPad(centers: [p], radius: 0.01))
    }
    let world = try RigidWorld([load, proxy()], duration: duration, drives: [palm])
    let first = try world.drive(0, at: 1)
    XCTAssertEqual(first.contactMask, 1023)
    XCTAssertGreaterThan(first.normalForce, 20)
    XCTAssertLessThanOrEqual(first.normalForce, 32.001)
    let pose = try world.body(0, at: 240)
    XCTAssertLessThan(distance(pose.position, center), 0.002)
    XCTAssertLessThan(length(pose.rotation.imag), 0.01)
    // As sites unload and re-touch, sustained vertical support must balance
    // gravity even though an individual tick can include a contact transient.
    var vertical: Float = 0
    for t in 181...240 {
      let sample = try world.drive(0, at: t)
      XCTAssertLessThanOrEqual(sample.normalForce, 32.001)
      vertical += sample.impulse.y
    }
    XCTAssertEqual(vertical * 2, 2.2 * 9.81, accuracy: 0.05)
  }

  func testPrerequisiteReadsPreviousTickAcrossParallelAndConflictingDrives() throws {
    let load = RigidBody(shape: box, position: center)
    var other = RigidBody(shape: box, position: center)
    other.position.x += 0.5
    var carrier = proxy()
    carrier.position = other.position
    let first = jaws()
    var parallel = first
    parallel.body = 2
    parallel.partner = 3
    parallel.requires = 0
    var shared = first
    shared.requires = 0
    let world = try RigidWorld(
      [load, proxy(), other, carrier], gravity: .zero, duration: duration,
      drives: [first, parallel, shared])
    XCTAssertTrue(try world.drive(0, at: 1).engaged)
    for i in [1, 2] {
      XCTAssertFalse(try world.drive(i, at: 1).engaged)
      XCTAssertEqual(try world.drive(i, at: 1).contactMask, 0)
      XCTAssertTrue(try world.drive(i, at: 2).engaged)
      XCTAssertEqual(try world.drive(i, at: 2).contactMask, 255)
    }
  }

  func testOpenPadsBreakContactAndCannotRecaptureOrHandoff() throws {
    let load = RigidBody(shape: box, position: center)
    var drive = jaws()
    for i in drive.pads.indices {
      let p = drive.pads[i].centers[0]
      drive.pads[i].centers = (0...duration).map { t in
        (60..<90).contains(t) ? p * V(1, 1, 1.5) : p
      }
    }
    var next = jaws()
    next.first = 100
    next.requires = 0
    let world = try RigidWorld(
      [load, proxy()], gravity: .zero, duration: duration, drives: [drive, next])
    XCTAssertTrue(try world.drive(0, at: 50).engaged)
    let released = try world.drive(0, at: 61)
    XCTAssertFalse(released.engaged)
    XCTAssertEqual(released.impulse, .zero)
    XCTAssertEqual(released.contactMask, 0)
    XCTAssertTrue(try world.drive(0, at: 64).broken)
    XCTAssertTrue(try world.drive(0, at: 100).broken)
    XCTAssertFalse(try world.drive(1, at: 100).engaged)
    XCTAssertLessThan(distance(try world.body(0, at: 100).position, center), 0.001)
  }

  func testPadPathsAndInputValidation() throws {
    let load = RigidBody(shape: box, position: center)
    var drive = jaws()
    for i in drive.pads.indices {
      let p = drive.pads[i].centers[0]
      drive.pads[i].centers = (0...duration).map { t in
        p + V(Float(min(t, 180)) * 0.001, 0, 0)
      }
    }
    drive.targets = (0...duration).map { t in V(Float(min(t, 180)) * 0.001, 0, 0) }
    let world = try RigidWorld([load, proxy()], duration: duration, drives: [drive])
    XCTAssertEqual(try world.body(0, at: 180).position.x, 0.18, accuracy: 0.003)
    func invalid(_ change: (inout RigidDrive) -> Void) {
      var row = drive
      change(&row)
      XCTAssertThrowsError(try RigidWorld([load, proxy()], duration: duration, drives: [row]))
    }
    invalid { $0.pads[0].centers = [] }
    invalid { $0.pads[0].centers[0].x = .nan }
    invalid { $0.pads[0].radius = 0 }
    invalid { $0.pads[0].centers.removeLast() }
    invalid { $0.pads = Array(repeating: $0.pads[0], count: 33) }
    invalid { $0.partner = nil }
    invalid { $0.restLength = 1 }
    invalid { $0.friction = -1 }
  }
}
