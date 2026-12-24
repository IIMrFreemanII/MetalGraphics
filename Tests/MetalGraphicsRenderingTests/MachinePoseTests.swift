import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

final class MachinePoseTests: XCTestCase {
  func testLegacyRigAndPreparedParts() throws {
    for kind in [RigKind.robot, .mechanism] {
      let rig = try JSONDecoder().decode(
        MotionRig.self, from: JSONEncoder().encode(MotionRig(kind)))
      XCTAssertNil(rig.machine)
      let track = MachineTrack(try XCTUnwrap(rig.machineInput))
      try track.prepareMetal()
      var root = SceneObject(shape: .cube, name: "Root")
      root.transform.rotation = [0, 90, 0]
      root.transform.position = [2, 1, -2]
      func sample(_ frame: MachineFrame?) -> [SceneObject] {
        var pose = RigPose(root: root)
        pose.evaluate(rig, tick: 195, arm: ArmState(), target: .zero, machine: frame)
        return pose.parts
      }
      let reference = sample(nil)
      let prepared = sample(track.sample(195))
      XCTAssertEqual(reference.map(\.id), prepared.map(\.id))
      for (a, b) in zip(reference, prepared) {
        XCTAssertNotNil(b.mesh)
        XCTAssertEqual(a.mesh?.id, b.mesh?.id)
        for i in 0..<4 {
          XCTAssertLessThan(distance(a.transform.matrix[i], b.transform.matrix[i]), 0.0001)
        }
      }
    }
  }
  /// Scenes of older versions name a Vehicle: they open, and it draws nothing by itself.
  func testAnOldVehicleIsStillRead() throws {
    var rig = MotionRig(.vehicle)
    rig.machine = MachineSettings()
    rig.machine?.steer = 0.4
    let again = try JSONDecoder().decode(MotionRig.self, from: JSONEncoder().encode(rig))
    XCTAssertEqual(again.machine?.steer, 0.4)
    XCTAssertNoThrow(try again.validate())
    XCTAssertNil(again.machineInput)
    var pose = RigPose(root: SceneObject(shape: .cube, name: "Root"))
    pose.evaluate(again, tick: 60, arm: ArmState(), target: .zero)
    XCTAssertTrue(pose.parts.isEmpty)
  }
  func testRotatedAxlesAndSlider() throws {
    var root = SceneObject(shape: .cube, name: "Drive")
    root.transform.rotation = [0, 90, 0]
    let rig = MotionRig(.mechanism)
    var pose = RigPose(root: root)
    pose.evaluate(rig, tick: 0, arm: ArmState(), target: .zero)
    let axle = try XCTUnwrap(pose.parts.first { $0.name.hasSuffix("Axle1") })
    let slider = try XCTUnwrap(pose.parts.first { $0.name.hasSuffix("Piston") })
    let delta = slider.transform.position - axle.transform.position
    XCTAssertEqual(delta.z, -1.155, accuracy: 0.0001)
    XCTAssertEqual(delta.x, 0.20, accuracy: 0.0001)
    XCTAssertGreaterThan(axle.transform.matrix[2].x, 0.20)
    XCTAssertEqual(delta.y, 0, accuracy: 0.0001)
  }
}
