import XCTest
import simd

@testable import MetalGraphicsRendering

final class FingerRigTests: XCTestCase {
  private let center = SIMD3<Float>(0.18, 1.13, 0)
  private let closing = [SIMD3<Float>](repeating: [0.95, 1.32, 0.76], count: 5)

  func testOpposedClosureAndLengths() throws {
    let track = try ReceiverTrack(handoff: center, impulse: 0)
    let open = track.fingers(at: 360, curl: [])
    let closed = track.fingers(at: 360, curl: closing)
    XCTAssertEqual(open.count, 5)
    XCTAssertEqual(closed.count, 5)
    for (digit, chain) in open.enumerated() {
      let single = try XCTUnwrap(track.finger(at: 360, digit: digit, curl: closing[digit]))
      XCTAssertEqual(single, closed[digit])
      XCTAssertEqual(chain.points.count, 4)
      XCTAssertGreaterThan(chain.radius, 0.005)
      XCTAssertEqual(chain.points[0], single.points[0])
      for j in 0..<3 {
        let before = distance(chain.points[j], chain.points[j + 1])
        let after = distance(single.points[j], single.points[j + 1])
        XCTAssertGreaterThan(before, 0.01)
        XCTAssertEqual(after, before, accuracy: 1e-6)
      }
      XCTAssertGreaterThan(single.points[3].y - chain.points[3].y, 0.02)
      if digit == 4 {
        XCTAssertGreaterThan(single.points[3].z - chain.points[3].z, 0.05)
      } else {
        XCTAssertGreaterThan(single.points[3].x - chain.points[3].x, 0.05)
      }
    }
    XCTAssertNil(track.finger(at: 360, digit: 5, curl: .zero))
    XCTAssertEqual(track.fingers(at: 360, curl: [[.nan, 0, 0]]), open)
  }

  func testEachHingeAffectsOnlyDownstreamPoints() throws {
    let track = try ReceiverTrack(handoff: center, impulse: 0)
    let open = track.fingers(at: 360, curl: [])
    for digit in open.indices {
      for joint in 0..<3 {
        var pose = [SIMD3<Float>](repeating: .zero, count: 5)
        pose[digit][joint] = 0.46
        let moved = track.fingers(at: 360, curl: pose)
        for j in open.indices where j != digit { XCTAssertEqual(moved[j], open[j]) }
        let a = open[digit].points
        let b = moved[digit].points
        XCTAssertEqual(a[...joint], b[...joint])
        XCTAssertGreaterThan(distance(a[joint + 1], b[joint + 1]), 0.005)
      }
    }
  }

  func testBothSkinnedHandsFollowCollisionChainsWithStableBinding() throws {
    let receiver = try ReceiverTrack(handoff: center, impulse: 1)
    let root = SceneObject(shape: .cube)
    let binding = try CrowdTrack.binding.get()
    let start = try XCTUnwrap(receiver.parts(root, at: 0, curl: []).first)
    let original = try XCTUnwrap(start.deformation)
    let mesh = try XCTUnwrap(start.mesh)
    XCTAssertEqual(original.matrices.count, 47)
    XCTAssertTrue(
      original.weights.allSatisfy {
        $0.joints.max() < 47 && $0.factors.min() >= 0 && abs($0.factors.sum() - 1) < 1e-5
      })
    // The generated cap centre survives subdivision, so compare an actual
    // deformed mesh vertex for every tip in addition to all joint centres.
    let tips = try binding.fingers.map { axis in
      try XCTUnwrap(mesh.positions.firstIndex(where: { distance($0, axis.tip) < 1e-6 }))
    }
    for t in [360, 510, 360] {
      let left = receiver.fingers(at: t, curl: closing)
      let right = receiver.fingers(at: t, curl: [], rightHand: true)
      var skin = try XCTUnwrap(receiver.parts(root, at: t, curl: closing, rightCurl: []).first)
      let motion = try XCTUnwrap(skin.deformation)
      XCTAssertEqual(skin.mesh?.id, mesh.id)
      XCTAssertEqual(motion.matrices.count, original.matrices.count)
      XCTAssertTrue(motion.weights == original.weights)
      try skin.freezeDeformation()
      let posed = try XCTUnwrap(skin.mesh)
      func world(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let q = skin.transform.matrix * SIMD4(p, 1)
        return [q.x, q.y, q.z]
      }
      for (digit, chain) in (left + right).enumerated() {
        let axis = binding.fingers[digit]
        let rest = [axis.base, axis.proximal, axis.distal, axis.tip]
        for j in 0..<3 {
          let m = motion.matrices[17 + digit * 3 + j]
          for k in j...(j + 1) {
            let p = m.rotate(rest[k]) + SIMD3(m.t.x, m.t.y, m.t.z)
            XCTAssertLessThan(distance(world(p), chain.points[k]), 1e-5)
          }
        }
        XCTAssertLessThan(distance(world(posed.positions[tips[digit]]), chain.points[3]), 1e-5)
      }
    }
    let plain = try XCTUnwrap(receiver.parts(root, at: 360).first)
    XCTAssertEqual(plain.deformation?.matrices.count, 17)
  }

  func testGeneratedBipedCanPoseRightHandWithoutMovingLeft() throws {
    let definition = GeneratorDefinition(source: "Geometry.biped()", geometry: .biped())
    let instance = GeneratorInstance(definition, overrides: ["Arms": 0.8, "Grip": 1])
    var object = SceneObject(shape: .mesh)
    object.generator = instance
    object.mesh = try definition.geometry.mesh(overrides: instance.overrides)
    let animator = try ModelAnimator(object)
    try animator.apply(&object, at: 0)
    let rest = try XCTUnwrap(object.deformation)
    XCTAssertEqual(rest.matrices.count, 13)
    try animator.apply(&object, at: 0, rightCurl: closing)
    let motion = try XCTUnwrap(object.deformation)
    XCTAssertEqual(motion.matrices.count, 43)
    XCTAssertEqual(Array(motion.matrices.prefix(13)), rest.matrices)
    XCTAssertTrue(motion.matrices[13..<28].allSatisfy { $0 == rest.matrices[3] })
    XCTAssertTrue(motion.matrices[28..<43].allSatisfy { $0 != rest.matrices[6] })
    try object.freezeDeformation()
    let skin = try XCTUnwrap(object.mesh)
    XCTAssertTrue(skin.positions.allSatisfy(\.isFiniteVector))
    XCTAssertTrue(skin.normals.allSatisfy(\.isFiniteVector))
  }
}
