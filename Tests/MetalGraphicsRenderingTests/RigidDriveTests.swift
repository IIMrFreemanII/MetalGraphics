import MetalGraphicsPhysics
import XCTest
import simd

final class RigidDriveTests: XCTestCase {
  private let payload = RigidBody(shape: .sphere(0.04), position: [0, 1, 0])

  func testTransferFeedForwardReleaseAndReplay() throws {
    let path = (0...240).map { SIMD3<Float>(Float($0) / 120, 1, 0) }
    let pickup = RigidDrive(body: 0, targets: path, first: 1, last: 90)
    let hand = RigidDrive(body: 0, targets: path, first: 91, last: 180, requires: 0)
    let world = try RigidWorld([payload], duration: 240, drives: [pickup, hand])
    XCTAssertFalse(try world.drive(0, at: 0).engaged)
    XCTAssertFalse(try world.drive(1, at: 80).engaged)
    let start = world.checkpoint()
    try world.prepare()
    let submissions = world.submissions
    XCTAssertTrue(try world.drive(0, at: 90).engaged)
    XCTAssertFalse(try world.drive(0, at: 91).engaged)
    XCTAssertTrue(try world.drive(1, at: 91).engaged)
    let p = try world.evaluate(at: 170).bodies[0]
    let row = try world.drive(1, at: 170)
    XCTAssertEqual(p.position.x, path[170].x, accuracy: 0.0001)
    XCTAssertEqual(p.position.y, 1 - 9.81 / 4500, accuracy: 0.0001)
    XCTAssertEqual(row.impulse.y * 120, 9.81, accuracy: 0.005)
    XCTAssertFalse(row.broken)
    XCTAssertFalse(try world.drive(1, at: 181).engaged)
    XCTAssertLessThan(try world.evaluate(at: 240).bodies[0].position.y, 0)
    XCTAssertEqual(world.submissions, submissions)
    try world.restore(start)
    XCTAssertEqual(try world.drive(1, at: 170), row)
    XCTAssertEqual(try world.evaluate(at: 170).bodies[0].position, p.position)
  }

  func testBrokenAndMissedCapturesCannotTransfer() throws {
    let still = Array(repeating: payload.position, count: 81)
    var pull = RigidDrive(
      body: 0, targets: still, first: 1, last: 50, maxForce: 1, capture: 0.01, release: 0.08)
    pull.targets[10].y += 0.5
    let next = RigidDrive(body: 0, targets: still, first: 11, last: 80, requires: 0)
    let world = try RigidWorld([payload], gravity: .zero, duration: 80, drives: [pull, next])
    XCTAssertTrue(try world.drive(0, at: 9).engaged)
    XCTAssertTrue(try world.drive(0, at: 10).broken)
    XCTAssertTrue(try world.drive(0, at: 30).broken)
    XCTAssertFalse(try world.drive(1, at: 30).engaged)
    pull.targets = Array(repeating: .zero, count: 81)
    let miss = try RigidWorld([payload], gravity: .zero, duration: 80, drives: [pull, next])
    XCTAssertFalse(try miss.drive(0, at: 80).broken)
    XCTAssertFalse(try miss.drive(1, at: 80).engaged)
  }

  func testLimitedForceAndFloorContact() throws {
    let floor = RigidBody(shape: .plane, settings: .init(mass: 0))
    let weak = RigidDrive(
      body: 0, targets: Array(repeating: payload.position, count: 241),
      first: 1, last: 240, maxForce: 4)
    let world = try RigidWorld([payload, floor], duration: 240, drives: [weak])
    XCTAssertEqual(try world.drive(0, at: 20).impulse.y, 4 / 120, accuracy: 0.00001)
    XCTAssertTrue(try world.drive(0, at: 150).broken)
    XCTAssertEqual(try world.evaluate(at: 240).bodies[0].position.y, 0.04, accuracy: 0.003)
    var through = weak
    through.targets = (0...240).map { SIMD3<Float>(0, 1 - Float($0) / 120, 0) }
    through.maxForce = 100
    through.release = 2
    let blocked = try RigidWorld([payload, floor], duration: 240, drives: [through])
    XCTAssertEqual(try blocked.evaluate(at: 210).bodies[0].position.y, 0.04, accuracy: 0.003)
    XCTAssertEqual(try blocked.drive(0, at: 210).impulse.y, -100 / 120, accuracy: 0.0001)
  }

  func testTetherConservesMomentumAndCanGoSlack() throws {
    let bob = RigidBody(shape: .sphere(0.02), position: [0.45, 1, 0], settings: .init(mass: 0.4))
    var tether = RigidDrive(
      body: 1, targets: Array(repeating: .zero, count: 25), first: 1, last: 24,
      stiffness: 250, damping: 4, maxForce: 30, restLength: 0.4, partner: 0)
    let world = try RigidWorld([payload, bob], gravity: .zero, duration: 24, drives: [tether])
    XCTAssertLessThan(try world.drive(0, at: 1).impulse.x, 0)
    for tick in 1...24 {
      let poses = try world.evaluate(at: tick).bodies
      XCTAssertLessThan(length(poses[0].velocity + 0.4 * poses[1].velocity), 0.0001)
    }
    tether.restLength = 0.6
    let slack = try RigidWorld([payload, bob], gravity: .zero, duration: 24, drives: [tether])
    XCTAssertEqual(try slack.drive(0, at: 6).impulse, .zero)
    XCTAssertEqual(try slack.evaluate(at: 24).bodies[1].position, bob.position)
  }

  func testOverlappingDrivesAndInvalidInputs() throws {
    let hold = RigidDrive(
      body: 0, targets: Array(repeating: payload.position, count: 81), first: 1, last: 80)
    let world = try RigidWorld([payload], duration: 80, drives: [hold, hold])
    let a = try world.drive(0, at: 80)
    let b = try world.drive(1, at: 80)
    XCTAssertEqual(a.impulse.y, b.impulse.y, accuracy: 0.0001)
    XCTAssertEqual((a.impulse.y + b.impulse.y) * 120, 9.81, accuracy: 0.005)
    XCTAssertThrowsError(try world.drive(2, at: 0))
    XCTAssertThrowsError(try world.drive(0, at: 81))
    func invalid(_ change: (inout RigidDrive) -> Void) {
      var row = hold
      change(&row)
      XCTAssertThrowsError(try RigidWorld([payload], duration: 80, drives: [row]))
    }
    invalid { $0.targets[12].z = .nan }
    invalid { $0.targets.removeLast() }
    invalid { $0.first = 0 }
    invalid { $0.last = 81 }
    invalid { $0.requires = 0 }
    invalid { $0.partner = 0 }
    invalid { $0.partner = 1 }
    invalid { $0.release = 0.05 }
    invalid { $0.damping = .infinity }
    invalid { $0.maxForce = -1 }
  }
}
