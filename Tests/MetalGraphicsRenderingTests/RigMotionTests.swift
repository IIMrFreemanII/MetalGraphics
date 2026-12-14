import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

final class RigMotionTests: XCTestCase {
  private func rig(_ extra: [AssemblyNode] = []) throws -> AssemblyDefinition {
    let arm = try SurfaceModel.sweep(
      [
        GuideSection([0, 0, 0], [0.1, 0.1]), GuideSection([0, 1, 0], [0.11, 0.1]),
        GuideSection([0, 2, 0], [0.08, 0.08]),
      ], sides: 12, steps: 5
    ).geometry()
    let recipe = Assembly("IK") {
      RigControl("mix", 1, in: 0...1)
      RigControl("wind", 3, in: -10...10)
      Joint("root", axis: [0, 0, -1], limits: -70...70)
      Joint("elbow", parent: "root", at: [0, 1, 0], axis: [0, 0, -1], limits: 0...110)
      Socket("tip", on: "elbow", at: [0, 1, 0])
      Prototype("loft", arm)
      Part("arm", .mesh("loft"), on: "root")
      RigOperator.skin(part: "arm", joints: ["root", "elbow", "tip"], radius: 0.25)
      RigOperator.reach(from: "root", to: "tip", target: [1, 1, 0], blend: "mix")
      extra
    }
    return try AssemblyDefinition(source: "", recipe: recipe)
  }
  func testLimitsAndInvalidChains() throws {
    XCTAssertThrowsError(
      try rig([.operation(.reach(from: "elbow", to: "root", target: .zero, blend: "mix"))]))
    XCTAssertThrowsError(
      try rig([.operation(.skin(part: "arm", joints: ["root", "tip"], radius: 0.2))]))
    let d = try rig()
    for blend: Float in [0, 0.5, 1] {
      let pose = try AssemblyPose(
        AssemblyInstance(d, overrides: ["mix": blend]), root: SceneObject(shape: .cube))
      pose.evaluate(.init(), tick: 0)
      let angle = try XCTUnwrap(pose.diagnostics?.angles[1])
      XCTAssertEqual(angle, 90 * blend, accuracy: 0.05)
      if blend == 1 { XCTAssertLessThan(try XCTUnwrap(pose.diagnostics?.reachError), 0.001) }
    }
  }
  func testGPUVertexParityAndReuse() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let gpu = try SceneGPU(device: device)
    let d = try rig([
      .operation(
        .drape(
          id: "sheet", on: "root", offset: [0, 1, -0.2], width: 1, length: 0.8, columns: 5, rows: 6,
          wind: "wind", color: .one))
    ])
    let first = try AssemblyInstance(
      d, brush: SkinBrush(part: "arm", joint: "elbow", radius: 0.5, weight: 0.5))
    let second = try AssemblyInstance(
      d, paint: ["arm": first.stamp(vertex: 0)],
      brush: SkinBrush(part: "arm", joint: "tip", radius: 0.5, weight: 0.2))
    let painted = try AssemblyInstance(d, paint: ["arm": second.stamp(vertex: 0)])
    XCTAssertEqual(try painted.weights(on: "arm", vertex: 0).count, 3)
    let pose = try AssemblyPose(painted, root: SceneObject(shape: .cube))
    var scene = RenderScene()
    var options = SceneDrawOptions(grid: false)
    for (step, tick) in [0, 12, 12, 24, 36, 48].enumerated() {
      pose.evaluate(.init(), tick: tick)
      scene.objects = pose.objects
      options.studio.mode = step < 2 ? .realtime : .pathTraced
      options.shading = step == 4 ? .solid : .lit
      let frame = try gpu.render(
        scene: scene, camera: OrbitCamera(yaw: Float(step) * 0.02), selected: nil, options: options,
        pixelSize: [128, 128])
      let event = try XCTUnwrap(frame.readyEvent)
      XCTAssertTrue(event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
      XCTAssertEqual(gpu.skinDispatches, step == 2 ? 0 : 2)
      var j = 0
      for var part in pose.objects {
        try part.freezeDeformation()
        for p in try XCTUnwrap(part.mesh).positions {
          let q = try XCTUnwrap(gpu.posedVertexForTest(j))
          XCTAssertLessThan(distance(p, SIMD3(q.x, q.y, q.z)), 0.00001)
          j += 1
        }
      }
      XCTAssertEqual(j, gpu.deformedVertices)
    }
    XCTAssertFalse(
      try gpu.selectThrough(
        scene: scene, camera: OrbitCamera(), viewportSize: [400, 400], from: .zero, to: [400, 400]
      ).isEmpty)
  }
}
extension RigMotionTests {
  func testPreparedClothReplay() throws {
    let d = try rig([
      .operation(
        .drape(
          id: "cloth", on: "root", offset: [0, 1, -0.35], width: 0.65, length: 0.55, columns: 10,
          rows: 14, wind: "wind", color: .one)),
      .operation(
        .drape(
          id: "groom", on: "root", offset: [0, 1, -0.32], width: 0.4, length: 0.61, columns: 10,
          rows: 10, wind: "wind", color: .one, groom: true)),
    ])
    let obj = SceneObject(shape: .cube)
    let cpu = try AssemblyPose(AssemblyInstance(d), root: obj)
    let gpu = try AssemblyPose(AssemblyInstance(d), root: obj)
    XCTAssertTrue(try gpu.prepareMetal())
    for tick in [0, 1, 20, 120, 720, 20] {
      cpu.evaluate(.init(), tick: tick)
      gpu.evaluate(.init(), tick: tick)
      for (var a, var b) in zip(cpu.objects, gpu.objects) {
        try a.freezeDeformation()
        try b.freezeDeformation()
        let p = try XCTUnwrap(a.mesh).positions
        let q = try XCTUnwrap(b.mesh).positions
        let delta = zip(p, q).map { distance($0, $1) }.max()!
        print("Cloth parity", tick, a.name, delta)
        XCTAssertLessThan(delta, 0.003)
      }
    }
  }
}
