import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Solid bodies are drawn straight from the memory in which they are worked out.
final class RigidPoseTests: ScenePixelsTestCase {
  func testObjectsAreDrawnWhereTheirBodiesAre() throws {
    let gpu = try gpu()
    let ground = RigidSettings(mass: 0), loose = RigidSettings(mass: 1)
    var floor = SceneObject(shape: .plane, transform: .init(position: [0, -0.9, 0], scale: [6, 1, 6]))
    floor.physics = ground
    // Something that has physics but is no body itself, as what moves by itself: it stays where its transform says.
    var own = SceneObject(shape: .sphere, transform: .init(position: [-1.2, 0.2, 0], scale: .init(repeating: 0.5)), color: [0.2, 0.4, 0.8])
    own.physics = ground
    var box = SceneObject(shape: .cube, transform: .init(position: [0.3, 0.4, 0], rotation: [10, 20, 30], scale: [0.8, 0.4, 0.6]), color: [0.8, 0.4, 0.2])
    box.physics = loose
    // One whose body lies turned in it, and beside its middle.
    var brick = SceneObject(shape: .cube, transform: .init(position: [-0.4, 0.3, 0.8], rotation: [-30, 0, 15], scale: [0.4, 0.5, 0.6]), color: [0.3, 0.7, 0.3])
    brick.physics = loose
    let axes = simd_quatf(angle: 1.1, axis: normalize([1, 2, 3])), center = SIMD3<Float>(0.05, -0.1, 0.08)
    let scene = RenderScene(objects: [floor, own, box, brick])
    let bodies = [RigidBody(shape: .plane, position: floor.transform.position, rotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), settings: ground),
                  RigidBody(shape: .box(half: box.transform.scale / 2), position: box.transform.position, rotation: box.transform.turn, settings: loose),
                  RigidBody(shape: .box(half: [0.2, 0.25, 0.3]), position: brick.transform.position + brick.transform.turn.act(center), rotation: brick.transform.turn * axes, settings: loose),
                  RigidBody(shape: .sphere(0.3), position: [2, 1, -1], rotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), settings: loose)]
    let world = try BodyWorld(bodies, duration: 60), frame = try world.evaluate(at: 40)
    var bound = scene, placed = scene
    let ids = [floor.id, box.id, brick.id]
    let still = [simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), axes]
    try bound.bindRigidPose(world.poseBuffer(at: 40), ids: ids, centers: [.zero, .zero, center], axes: still, internalBodyCount: 1)
    for (i, k) in [(2, 1), (3, 2)] {
      let turn = frame.bodies[k].rotation * still[k].inverse
      placed.objects[i].transform.position = frame.bodies[k].position - turn.act([SIMD3<Float>.zero, .zero, center][k])
      placed.objects[i].transform.rotation = euler(turn)
    }
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let a = try pixels(gpu, bound, mode), b = try pixels(gpu, placed, mode)
      XCTAssertLessThan(different(a, b), 12, "\(mode)")
      XCTAssertGreaterThan(different(a, try pixels(gpu, scene, mode)), 400, "\(mode)")
    }
    // Only bodies can be bound, in the order of the scene, and as many as there are.
    let slice = try world.poseBuffer(at: 40), none = [SIMD3<Float>](repeating: .zero, count: 3)
    XCTAssertThrowsError(try bound.bindRigidPose(slice, ids: [box.id, floor.id, brick.id], centers: none, internalBodyCount: 1))
    XCTAssertThrowsError(try bound.bindRigidPose(slice, ids: ids, centers: none))
    XCTAssertThrowsError(try bound.bindRigidPose(slice, ids: ids, centers: none, axes: [axes], internalBodyCount: 1))
    XCTAssertThrowsError(try bound.bindRigidPose(slice, ids: [floor.id, UUID(), brick.id], centers: none, internalBodyCount: 1))
  }
}
