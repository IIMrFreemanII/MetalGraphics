import Metal
import MetalGraphicsMeshlets
import XCTest
import simd

@_spi(MeshletTesting) @testable import MetalGraphicsRendering

/// A change sorts only the mesh that changed, and the scene comes out as if all had been sorted.
final class GeometryStoreTests: XCTestCase {
  private func grid(_ n: Int, _ height: Float) throws -> SceneObject {
    var points = [SIMD3<Float>](), corners = [UInt32]()
    for y in 0...n { for x in 0...n { points.append([Float(x) / Float(n) - 0.5, height * sin(Float(x * y)), Float(y) / Float(n) - 0.5]) } }
    let w = UInt32(n + 1)
    for y in 0..<UInt32(n) { for x in 0..<UInt32(n) { let a = y * w + x; corners += [a, a + w, a + 1, a + 1, a + w, a + w + 1] } }
    var object = SceneObject(shape: .mesh)
    object.mesh = try SceneMesh(positions: points, indices: corners)
    return object
  }

  private func assertSame(_ a: StudioGeometry, _ b: StudioGeometry, line: UInt = #line) {
    XCTAssertEqual(a.vertices, b.vertices, line: line)
    XCTAssertEqual(a.indices, b.indices, line: line)
    XCTAssertEqual(a.remap, b.remap, line: line)
    XCTAssertEqual(a.local, b.local, line: line)
    XCTAssertEqual(a.jobs, b.jobs, line: line)
    XCTAssertEqual(a.batches.map(\.range), b.batches.map(\.range), line: line)
    XCTAssertEqual(a.batches.map(\.bounds), b.batches.map(\.bounds), line: line)
    XCTAssertEqual(a.spans, b.spans, line: line)
  }

  func testOnlyWhatChangedIsSortedAgain() throws {
    let store = GeometryStore()
    var objects = [SceneObject(shape: .cube), try grid(12, 0.1), try grid(20, 0.2), try grid(9, 0)]
    assertSame(try StudioGeometry(objects, store: store), try StudioGeometry(objects))
    XCTAssertEqual(store.parts.made, 4)
    assertSame(try StudioGeometry(objects, store: store), try StudioGeometry(objects))
    XCTAssertEqual(store.parts.made, 4, "nothing changed")
    objects[1].mesh = try grid(15, 0.3).mesh
    assertSame(try StudioGeometry(objects, store: store), try StudioGeometry(objects))
    XCTAssertEqual(store.parts.made, 5)
    // Another order and another number of objects only put the parts elsewhere.
    objects.swapAt(0, 2)
    objects.append(objects[3])
    objects[4].id = UUID()
    assertSame(try StudioGeometry(objects, store: store), try StudioGeometry(objects))
    XCTAssertEqual(store.parts.made, 5)
  }

  func testWhatIsGoneIsForgotten() throws {
    let store = GeometryStore()
    let a = try grid(6, 0.1), b = try grid(7, 0.1)
    _ = try StudioGeometry([a, b], store: store)
    _ = try StudioGeometry([b], store: store)
    XCTAssertNil(store.parts.find(.init(a.mesh!.id.uuidString, .production)))
    XCTAssertNotNil(store.parts.find(.init(b.mesh!.id.uuidString, .production)))
  }

  func testTheBetterSortingOfTheOthersStays() throws {
    let store = GeometryStore()
    var objects = [try grid(10, 0.1), try grid(14, 0.2)]
    XCTAssertEqual(try StudioGeometry(objects, store: store, refined: true).builder, .morton)
    _ = try StudioGeometry(objects, builder: .shape, store: store)
    XCTAssertEqual(try StudioGeometry(objects, store: store, refined: true).builder, .shape)
    let made = store.parts.made
    objects[0].mesh = try grid(11, 0.1).mesh
    XCTAssertEqual(try StudioGeometry(objects, store: store, refined: true).builder, .morton, "one is still to be sorted better")
    XCTAssertEqual(store.parts.made, made + 1)
    assertSame(try StudioGeometry(objects, builder: .shape, store: store), try StudioGeometry(objects, builder: .shape))
    XCTAssertEqual(store.parts.made, made + 2)
  }

  /// Beside a mesh so big that it is sorted in the background, a change of a small one shows at once.
  func testAChangeBesideABigMeshDoesNotWait() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device), ready = DispatchSemaphore(value: 0), camera = OrbitCamera(target: .zero)
    gpu.onGeometryReady = { ready.signal() }
    var scene = RenderScene(objects: [try grid(400, 0.01), try grid(8, 0.1)])
    XCTAssertFalse(gpu.prepareGeometry(scene: scene))
    XCTAssertEqual(ready.wait(timeout: .now() + 20), .success)
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    _ = try gpu.profileVisibility(scene: scene, camera: camera, culling: true, size: [32, 32])
    XCTAssertEqual(gpu.store.parts.made, 2, "what was made in the background is drawn")
    scene.objects[1].mesh = try grid(9, 0.1).mesh
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    _ = try gpu.profileVisibility(scene: scene, camera: camera, culling: true, size: [32, 32])
    XCTAssertEqual(gpu.store.parts.made, 3)
  }

  /// Whatever cannot be drawn is not worked out again for every picture: that would keep its thread busy for good.
  func testWhatCannotBeMadeIsNotTriedAgain() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device), ready = DispatchSemaphore(value: 0), camera = OrbitCamera(target: .zero)
    var big = try grid(400, 0.01), scene = RenderScene(objects: [try grid(8, 0.1)])
    big.deformation = VertexMotion(weights: [], matrices: [])
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .realtime
    func draw() throws { _ = try gpu.render(scene: scene, camera: camera, selected: nil, options: options, pixelSize: [32, 32]) }
    scene.objects.append(big)
    for _ in 0..<3 { XCTAssertThrowsError(try draw()) }
    XCTAssertEqual(gpu.geometryFailures, 1)
    // Made aside it is the same: the picture says why, and nothing starts again.
    gpu.onGeometryReady = { ready.signal() }
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    scene.objects[1].mesh = try grid(401, 0.01).mesh
    XCTAssertFalse(gpu.prepareGeometry(scene: scene))
    XCTAssertEqual(ready.wait(timeout: .now() + 20), .success)
    for _ in 0..<3 {
      XCTAssertTrue(gpu.prepareGeometry(scene: scene))
      XCTAssertThrowsError(try draw())
      XCTAssertFalse(gpu.isPreparingGeometry)
    }
    XCTAssertEqual(gpu.geometryFailures, 2)
    scene.objects.removeLast()
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    try draw()
    XCTAssertEqual(gpu.geometryFailures, 2)
  }

  /// What is drawn after a change is what a renderer that never saw the scene before draws.
  func testThePictureAfterAChange() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    var objects = [try grid(12, 0.1), try grid(16, 0.05), SceneObject(shape: .sphere)]
    objects[1].transform.position.x = 1.1
    objects[2].transform.position.x = -1.1
    let camera = OrbitCamera(target: .zero, distance: 4, yaw: 0.4, pitch: 0.6)
    func pixels(_ gpu: SceneGPU, _ mode: StudioMode) throws -> [UInt8] {
      var options = SceneDrawOptions(grid: false)
      options.studio.mode = mode
      let frame = try gpu.render(scene: RenderScene(objects: objects), camera: camera, selected: nil, options: options, pixelSize: [160, 120])
      XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 10_000))
      let bytes = try XCTUnwrap(device.makeBuffer(length: 160 * 120 * 4, options: .storageModeShared))
      let commands = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer()), copy = try XCTUnwrap(commands.makeBlitCommandEncoder())
      copy.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: 160, height: 120, depth: 1),
                to: bytes, destinationOffset: 0, destinationBytesPerRow: 160 * 4, destinationBytesPerImage: 160 * 120 * 4)
      copy.endEncoding()
      commands.commit()
      commands.waitUntilCompleted()
      return Array(UnsafeRawBufferPointer(start: bytes.contents(), count: bytes.length))
    }
    for (mode, height) in [(StudioMode.realtime, Float(0.25)), (.pathTraced, 0.4)] {
      let gpu = try SceneGPU(device: device)
      let before = try pixels(gpu, mode)
      objects[0].mesh = try grid(17, height).mesh
      let after = try pixels(gpu, mode)
      XCTAssertNotEqual(before, after)
      XCTAssertEqual(after, try pixels(SceneGPU(device: device), mode), "\(mode)")
      XCTAssertEqual(gpu.store.parts.made, 4)
    }
  }
}
