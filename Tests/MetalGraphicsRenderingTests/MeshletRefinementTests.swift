import Metal
import XCTest

@_spi(MeshletTesting) @testable import MetalGraphicsRendering

final class MeshletRefinementTests: XCTestCase {
  private let camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0)
  private let size = SIMD2(96, 96)

  private func device() throws -> any MTLDevice {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    return device
  }

  // Two nearby, disconnected triangles. Morton packs one group, shape splits it.
  private func fixture(_ offset: Float = 0, copies: PointCloud? = nil) throws -> RenderScene {
    var item = SceneObject(shape: .mesh)
    let points: [SIMD3<Float>] = [
      [-0.8, -0.5, 0], [-0.1, -0.5, 0], [-0.4, 0.5, 0],
      [0.1, -0.5, 0], [0.8, -0.5, 0], [0.4, 0.5, 0],
    ]
    item.mesh = try SceneMesh(
      positions: points.map { $0 + SIMD3(offset, 0, 0) },
      indices: [0, 1, 2, 3, 4, 5], copies: copies)
    return RenderScene(objects: [item], lights: [])
  }

  func testSwapWithoutBlockingPickingOrRebuildingOnTransform() throws {
    let gpu = try SceneGPU(device: device())
    let ready = DispatchSemaphore(value: 0)
    gpu.onGeometryReady = { ready.signal() }
    var scene = try fixture()
    func visibility() throws -> (groups: Int, triangles: Int) {
      try gpu.profileVisibility(scene: scene, camera: camera, culling: true, size: size)
    }
    func pick() throws -> [UUID] {
      try gpu.selectThrough(
        scene: scene, camera: camera, viewportSize: SIMD2<Float>(size),
        from: [0, 0], to: SIMD2<Float>(size))
    }
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    XCTAssertEqual(try visibility().groups, 1)
    XCTAssertEqual(gpu.meshletBuilderName, "morton")
    XCTAssertTrue(gpu.isRefiningMeshlets)
    XCTAssertFalse(gpu.isPreparingGeometry)
    XCTAssertEqual(try pick(), [scene.objects[0].id])
    scene.objects[0].material.roughness = 0.2
    scene.objects[0].transform.position.x = 0.05
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    XCTAssertEqual(ready.wait(timeout: .now() + 10), .success)
    let refined = try visibility()
    XCTAssertEqual(refined.groups, 2)
    XCTAssertEqual(refined.triangles, 2)
    XCTAssertEqual(gpu.meshletBuilderName, "shape")
    XCTAssertFalse(gpu.isRefiningMeshlets)
    XCTAssertEqual(try pick(), [scene.objects[0].id])
    scene.objects[0].transform.position.x = 50
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    XCTAssertEqual(try visibility().triangles, 0)
    XCTAssertEqual(gpu.meshletBuilderName, "shape")
    XCTAssertFalse(gpu.isRefiningMeshlets)
  }

  func testSupersededAndAlreadyFinishedResultsAreDiscarded() throws {
    let gpu = try SceneGPU(device: device())
    var scene = try fixture()
    let cancelled = DispatchSemaphore(value: 0)
    let ready = DispatchSemaphore(value: 0)
    func draw() throws -> Int {
      try gpu.profileVisibility(scene: scene, camera: camera, culling: true, size: size).triangles
    }
    gpu.onGeometryReady = { cancelled.signal() }
    XCTAssertEqual(try draw(), 2)
    scene.objects[0].mesh = try fixture(40).objects[0].mesh
    gpu.onGeometryReady = { ready.signal() }
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    XCTAssertEqual(try draw(), 0)
    XCTAssertEqual(ready.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(cancelled.wait(timeout: .now()), .timedOut)
    // Replace the topology after completion, before the pending result can be consumed.
    scene.objects[0].mesh = try fixture().objects[0].mesh
    XCTAssertEqual(try draw(), 2)
    XCTAssertEqual(gpu.meshletBuilderName, "morton")
    XCTAssertEqual(ready.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(try draw(), 2)
    XCTAssertEqual(gpu.meshletBuilderName, "shape")
    XCTAssertEqual(gpu.meshletCount, 2)
  }

  func testRefinementPreservesPathTraceHistoryAndCopies() throws {
    let gpu = try SceneGPU(device: device())
    let ready = DispatchSemaphore(value: 0)
    gpu.onGeometryReady = { ready.signal() }
    let scene = try fixture(copies: .grid(columns: 3, rows: 1, spacing: 2))
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .pathTraced
    options.studio.samples = 4
    func sample() throws {
      let f = try gpu.render(
        scene: scene, camera: camera, selected: nil, options: options, pixelSize: size)
      let event = try XCTUnwrap(f.readyEvent)
      XCTAssertTrue(event.wait(untilSignaledValue: f.readyValue, timeoutMS: 10000))
    }
    try sample()
    XCTAssertEqual(gpu.sampleCount, 1)
    XCTAssertEqual(ready.wait(timeout: .now() + 10), .success)
    try sample()
    XCTAssertEqual(gpu.meshletBuilderName, "shape")
    XCTAssertEqual(gpu.sampleCount, 2)
    let all = try gpu.profileVisibility(scene: scene, camera: camera, culling: false, size: size)
    XCTAssertEqual(all.groups, 6)
    XCTAssertEqual(all.triangles, 6)
  }

  func testExplicitBuildersStayFixedAndCancellationIsCooperative() throws {
    let scene = try fixture()
    let device = try device()
    for builder in [MeshletBuilder.morton, .shape] {
      let gpu = try SceneGPU(device: device, meshletBuilder: builder)
      gpu.onGeometryReady = { XCTFail("An explicit builder must not schedule refinement") }
      _ = try gpu.profileVisibility(scene: scene, camera: camera, culling: false, size: size)
      XCTAssertEqual(gpu.meshletBuilderName, builder.rawValue)
      XCTAssertFalse(gpu.isRefiningMeshlets)
    }
    XCTAssertThrowsError(try StudioGeometry(scene.objects, builder: .shape, cancelled: { true })) {
      XCTAssertTrue($0 is CancellationError)
    }
  }
}
