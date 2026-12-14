import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

final class ContinuousContactTests: XCTestCase {
  func testCrossingCapsulesAndThinProps() throws {
    let a = SweptSpan(
      a: [-3, -1, 0], b: [-3, 1, 0], endA: [3, -1, 0], endB: [3, 1, 0], r: 0.05, s: 0.05)
    let b = SweptSpan(
      a: [1, 0, -1], b: [1, 0, 1], endA: [-1, 0, -1], endB: [-1, 0, 1], r: 0.05, s: 0.05)
    let hit = try XCTUnwrap(a.sweep(b))
    XCTAssertEqual(hit.time, 3.9 / 8, accuracy: 0.0001)
    XCTAssertEqual(hit.u, 0.5, accuracy: 0.0001)
    XCTAssertEqual(hit.v, 0.5, accuracy: 0.0001)
    XCTAssertEqual(hit.normal.x, -1, accuracy: 0.0001)
    XCTAssertEqual(hit.depth, 4.1, accuracy: 0.0001)
    let wall = try XCTUnwrap(a.sweepBox([0.001, 0.14, 0.25]))
    XCTAssertEqual(wall.time, 2.949 / 6, accuracy: 0.0001)
    XCTAssertEqual(wall.depth, 3.051, accuracy: 0.0001)
    let downward = SweptSpan(
      a: [0, 7, 0], b: [0, 7, 0], endA: [0, -7, 0], endB: [0, -7, 0], r: 0.07, s: 0.07)
    XCTAssertEqual(try XCTUnwrap(downward.sweepBox([1, 0, 1])).time, 0.495, accuracy: 0.0001)
    let missed = SweptSpan(
      a: [-3, 0.4, 0], b: [-3, 0.4, 0], endA: [3, 0.4, 0], endB: [3, 0.4, 0], r: 0.02, s: 0.02)
    XCTAssertNil(missed.sweepBox([0.001, 0.25, 0.25]))
    XCTAssertNil(sweptParticle([1, 0, 0], [2, 0, 0], 0.1))
  }
  func testClothParticlesCannotSwapSides() throws {
    let p = ClothPattern("fold", 0, 0, [0, 2, 0], 1, 1, 4, 4, 0, false)
    let cloth = SheetSolver(p)
    cloth.previous[4] = [0, 1, 0.5]
    cloth.previous[15] = [0, 1, 1.5]
    cloth.x[4] = cloth.previous[15]
    cloth.x[15] = cloth.previous[4]
    XCTAssertEqual(cloth.separate(continuous: true), 1)
    XCTAssertEqual(cloth.x[15].z - cloth.x[4].z, p.thickness, accuracy: 0.0001)
  }
  private func arm(_ x: Float, _ thickness: Float = 0.012) throws -> SceneObject {
    let d = try AssemblyDefinition(
      source: "",
      recipe: Assembly("arm") {
        Joint("origin", at: [0, 0.65, 0])
        Joint("hand", parent: "origin", at: [0, 0.6, 0])
        Socket("palm", on: "hand", at: [0, 0.2, 0])
        RigOperator.anatomy(
          joint: "hand", bone: 0.025, muscle: 0.05, fascia: 0.005, fat: thickness, skin: 0.004)
        Part("glove", .sphere, on: "hand")
      })
    var root = SceneObject(shape: .cube)
    root.assembly = try AssemblyInstance(d)
    root.transform.position.x = x
    return root
  }
  func testCompliantAndBreakableSocketHold() throws {
    var left = try arm(-0.16)
    let right = try arm(0.16)
    func world(_ compliance: Float, _ threshold: Float = 0) throws -> AssemblyWorld {
      left.grasps = [
        Grasp(
          source: "palm", target: right.id, frame: "palm", offset: [0.025, 0, 0],
          targetOffset: [-0.025, 0, 0], start: 3, release: 18, compliance: compliance,
          breakDistance: threshold)
      ]
      return try AssemblyWorld([left, right])
    }
    let held = try world(0)
    held.evaluate(at: 2)
    XCTAssertEqual(held.pose(left.id)?.diagnostics?.activeGrasps, 0)
    held.evaluate(at: 6)
    let diagnostics = try XCTUnwrap(held.pose(right.id)?.diagnostics)
    XCTAssertEqual(diagnostics.activeGrasps, 1)
    XCTAssertLessThan(diagnostics.graspError, 0.001)
    let before = held.pose(right.id)?.objects
    held.evaluate(at: 18)
    XCTAssertEqual(held.pose(left.id)?.diagnostics?.activeGrasps, 0)
    held.evaluate(at: 6)
    XCTAssertEqual(before, held.pose(right.id)?.objects)
    let soft = try world(0.01)
    soft.evaluate(at: 6)
    XCTAssertGreaterThan(try XCTUnwrap(soft.pose(left.id)?.diagnostics).graspError, 0.01)
    let broken = try world(0, 0.015)
    broken.evaluate(at: 6)
    XCTAssertEqual(broken.pose(right.id)?.diagnostics?.brokenGrasps, 1)
    XCTAssertEqual(broken.pose(right.id)?.diagnostics?.activeGrasps, 0)
  }
  func testLayerGeometryMetalAndBakeAgree() throws {
    XCTAssertThrowsError(try arm(0, -0.01))
    var root = try arm(0)
    let gpu = try SceneGPU(device: XCTUnwrap(MTLCreateSystemDefaultDevice()))
    root.anatomyLayer = .cutaway
    let pose = try AssemblyPose(XCTUnwrap(root.assembly), root: root)
    pose.evaluate(root.transform, tick: 16)
    XCTAssertEqual(pose.displayedObjects.count, 6)
    let scene = RenderScene(objects: pose.displayedObjects)
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .realtime
    let frame = try gpu.render(
      scene: scene, camera: OrbitCamera(), selected: nil, options: options, pixelSize: [128, 128])
    XCTAssertTrue(
      try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
    var index = 0
    for var layer in scene.objects {
      try layer.freezeDeformation()
      for point in try XCTUnwrap(layer.mesh).positions {
        let p = try XCTUnwrap(gpu.posedVertexForTest(index))
        XCTAssertLessThan(distance(point, V3(p.x, p.y, p.z)), 0.00001)
        index += 1
      }
    }
    XCTAssertEqual(index, gpu.deformedVertices)
  }
}
