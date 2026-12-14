import CoreImage
import Metal
import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

final class CrowdRenderingTests: XCTestCase {
  private func root(_ count: Int) throws -> (SceneObject, CrowdTrack) {
    var root = SceneObject(shape: .cube, name: "Parade")
    var c = CrowdSettings()
    c.foreground = false
    c.count = count
    c.radius = 0
    var edit = WalkerEdit()
    edit.x = 0
    edit.z = -1.5
    edit.quality = .reduced
    c.edits[count - 1] = edit
    root.rig = MotionRig(.crowd)
    root.rig?.crowd = c
    return (root, try CrowdTrack(c))
  }
  func testIdentityPickingAndSharedBinding() throws {
    let (root, batch) = try root(32)
    let scene = try batch.objects(root, at: 375)
    let back = try batch.objects(root, at: 12)
    XCTAssertEqual(scene.count, 2)
    XCTAssertEqual(scene.map(\.id), back.map(\.id))
    XCTAssertEqual(scene.map { $0.mesh?.id }, back.map { $0.mesh?.id })
    let repeated = try XCTUnwrap(scene.last?.deformation)
    XCTAssertEqual(repeated.walkers, 24)
    XCTAssertEqual(repeated.weights.count, scene.last?.mesh?.positions.count)
    let report = try batch.inspect(31, at: 375)
    XCTAssertEqual(report.actor.index, 31)
    XCTAssertEqual(report.actor.quality, .reduced)
    let target = report.actor.root + [0, 0.22, 0]
    let camera = OrbitCamera(target: target, distance: 1.7, yaw: 0, pitch: 0)
    let active = RenderScene(objects: scene)
    XCTAssertEqual(
      camera.pick(at: [128, 128], viewportSize: [256, 256], scene: active), scene[0].id)
    let gpu = try SceneGPU(device: XCTUnwrap(MTLCreateSystemDefaultDevice()))
    let hits = try gpu.selectThrough(
      scene: active, camera: camera, viewportSize: [256, 256], from: [125, 125], to: [131, 131])
    XCTAssertTrue(hits.contains(scene[0].id))
    let data = try StudioGeometry(scene, trackIDs: true)
    XCTAssertEqual(data.sourceTriangles.count, report.triangles)
    XCTAssertEqual(data.bindings.count, scene.reduce(0) { $0 + ($1.mesh?.positions.count ?? 0) })
    XCTAssertEqual(data.vertices.count, report.vertices)
    XCTAssertEqual(data.walkerRanges.count, 2)
    var framed = camera
    framed.frame(root)
    XCTAssertGreaterThan(framed.distance, 5)
    var duplicated = root
    duplicated.transform.position = [3, 0, 0]
    let moved = try batch.objects(duplicated, at: 375)
    XCTAssertEqual(moved[0].transform.position.x, 3)
    XCTAssertEqual(moved[0].mesh?.id, scene[0].mesh?.id)
  }
  func testAnimatedVsFrozenAndCache() throws {
    let (root, batch) = try root(32)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let gpu = try SceneGPU(device: device)
    let ctx = CIContext(mtlDevice: device)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let camera = OrbitCamera(target: [0, 1, -2], distance: 11, yaw: 0.12, pitch: 0.32)
    func render(_ objects: [SceneObject], _ culling: Bool = true) throws -> [UInt32] {
      var draw = SceneDrawOptions(grid: false)
      draw.studio.mode = .realtime
      draw.studio.culling = culling
      let frame = try gpu.render(
        scene: RenderScene(objects: objects), camera: camera, selected: nil, options: draw,
        pixelSize: [384, 256])
      let event = try XCTUnwrap(frame.readyEvent)
      XCTAssertTrue(event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 10000))
      let image = try XCTUnwrap(CIImage(mtlTexture: frame.texture, options: [.colorSpace: space]))
      var p = [UInt32](repeating: 0, count: 384 * 256)
      ctx.render(
        image, toBitmap: &p, rowBytes: 384 * 4, bounds: image.extent, format: .RGBA8,
        colorSpace: space)
      return p
    }
    let start = try render(batch.objects(root, at: 0))
    let scene = try batch.objects(root, at: 360)
    let live = try render(scene)
    XCTAssertEqual(gpu.skinDispatches, 4)
    XCTAssertTrue(live != start)
    let uncull = try render(scene, false)
    XCTAssertEqual(gpu.skinDispatches, 0)
    XCTAssertEqual(zip(live, uncull).filter { $0 != $1 }.count, 0)
    var baked = scene
    for i in baked.indices { try baked[i].freezeDeformation() }
    let frozen = try render(baked)
    let diff = zip(live, frozen).filter { $0 != $1 }.count
    XCTAssertLessThan(diff, 384 * 256 / 100)
    let rewind = try render(batch.objects(root, at: 0))
    XCTAssertTrue(rewind == start)
  }
}
