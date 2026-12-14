import XCTest
import simd

@testable import MetalGraphicsRendering

final class ReceiverTrackTests: XCTestCase {
  let center = SIMD3<Float>(0.18, 1.13, 0)
  func testHandoffAndReactions() throws {
    let unloaded = try ReceiverTrack(handoff: center, impulse: 0)
    var forces = [SIMD3<Float>](repeating: .zero, count: 721)
    for t in 360...720 { forces[t].y = -22 }
    let loaded = try ReceiverTrack(handoff: center, impulse: 0, reactions: forces)
    let s = loaded.sample(480)
    let empty = unloaded.sample(480)
    XCTAssertGreaterThan(s.activation, empty.activation)
    XCTAssertGreaterThan(empty.root.y, s.root.y)
    XCTAssertGreaterThan(s.target.y, center.y + 0.06)
    XCTAssertGreaterThan(loaded.sample(0).root.x - loaded.sample(340).root.x, 0.75)
    for t in [340, 350, 359] {
      XCTAssertLessThan(distance(loaded.sample(t).target, center), 0.0002)
      XCTAssertEqual(loaded.sample(t), unloaded.sample(t))
    }
    // The reach must blend while the last foot lands. Switching abruptly
    // from a servo swing to the supported wrist creates a one-frame pop.
    for t in 1...720 {
      XCTAssertLessThan(distance(unloaded.sample(t).hand, unloaded.sample(t - 1).hand), 0.02)
    }
    try loaded.prepare()
    XCTAssertEqual(s, loaded.sample(480))
    var root = SceneObject(shape: .cube)
    root.transform.position = [0.3, 0, -0.24]
    let grip = try loaded.parts(root, at: 360)
    let carried = try loaded.parts(root, at: 480)
    XCTAssertEqual(grip.map(\.id), carried.map(\.id))
    XCTAssertEqual(grip.first?.mesh?.id, carried.first?.mesh?.id)
    let skin = try XCTUnwrap(carried.first)
    let matrix = try XCTUnwrap(skin.deformation?.matrices[3])
    let binding = try CrowdTrack.binding.get()
    let length = binding.rig.lengths(.leftArm)
    let p =
      binding.rig.anchor(.leftArm) + binding.rig.rest(.leftArm) * (length.x + length.y + 0.081)
    let hand = matrix.rotate(p) + SIMD3(matrix.t.x, matrix.t.y, matrix.t.z)
    let posed = skin.transform.matrix * SIMD4(hand, 1)
    XCTAssertLessThan(
      distance(SIMD3(posed.x, posed.y, posed.z), root.transform.position + s.hand), 0.0001)
  }
  func testPushAndReplay() throws {
    for (force, phase) in [(1, "balance"), (5, "recoveryStep"), (14, "fall")] {
      let receiver = try ReceiverTrack(handoff: center, impulse: Float(force))
      let end = receiver.sample(720)
      let contact = receiver.sample(510)
      XCTAssertEqual(contact.response, phase)
      XCTAssertEqual(end.response, force == 14 ? "fall" : "recovered")
      let again = try ReceiverTrack(handoff: center, impulse: Float(force))
      for t in 0...720 { XCTAssertEqual(receiver.sample(t), again.sample(t)) }
    }
  }
  func testInvalidForceHistory() throws {
    XCTAssertThrowsError(try ReceiverTrack(handoff: center, impulse: 0, reactions: [.zero]))
    var forces = [SIMD3<Float>](repeating: .zero, count: 721)
    forces[400].z = .infinity
    XCTAssertThrowsError(try ReceiverTrack(handoff: center, impulse: 0, reactions: forces))
  }

  func testCarryingHandRemainsContinuousThroughPushAndRecovery() throws {
    var load = [SIMD3<Float>](repeating: .zero, count: 721)
    for t in 360...720 { load[t].y = -22 }
    for force: Float in [1, 5, -5, 14] {
      let onset = force < 0 ? 486 : 500
      let receiver = try ReceiverTrack(
        handoff: center, impulse: force, impulseTick: onset, reactions: force < 0 ? load : [])
      let before = receiver.sample(onset - 1)
      let first = receiver.sample(onset)
      XCTAssertLessThan(distance(before.hand, first.hand), 0.001)
      XCTAssertEqual(
        first.response, force == 14 ? "fall" : abs(force) == 5 ? "recoveryStep" : "balance")
      if first.response == "fall" {
        XCTAssertLessThan(receiver.sample(720).hand.y, before.hand.y - 0.4)
        continue
      }

      var previous = before
      var peak: Float = 0
      var roll: Float = 0
      for t in onset...720 {
        let frame = receiver.sample(t)
        peak = max(peak, distance(frame.hand, previous.hand))
        let fingers = receiver.fingers(at: t, curl: [])
        // Measure the slope across the knuckles in the exact skin pose.
        let across = normalize(fingers[0].points[0] - fingers[3].points[0])
        roll = max(roll, abs(across.y))
        previous = frame
      }
      XCTAssertLessThan(peak, 0.007)
      XCTAssertLessThan(roll, sin(4 * Float.pi / 180))
      XCTAssertEqual(previous.response, "recovered")
      XCTAssertEqual(receiver.sample(onset), first)
    }
  }
}
