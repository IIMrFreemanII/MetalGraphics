import Metal
import XCTest
import simd

@_spi(MeshletTesting) @testable import MetalGraphicsRendering

final class PointCopyTests: XCTestCase {
  func testPolygonsAndCurve() throws {
    var surface = PolygonSurface(
      points: [[0, 0, 0], [2, 0, 0], [2, 2, 0], [1, 1, 0], [0, 2, 0], [1, -1, 0]],
      primitives: [[0, 1, 2, 3, 4], [1, 0, 5]])
    surface.editPoints { _, point in point.z += 1 }
    surface.editPrimitives { _, face in face.reverse() }
    XCTAssertEqual(try surface.halfEdges().filter { $0.twin != nil }.count, 2)
    let cloud = try PointCloud.polyline([[0, 0, 0], [1, 0, 0], [1, 0, 3]], samples: 5)
      .mapPoints { i, p in p + SIMD3(0, Float(i), 0) }
    XCTAssertEqual(cloud[2], [1, 2, 1])
    let mesh = try Geometry(surface: surface, copyTo: cloud).mesh()
    XCTAssertEqual(mesh.indices.count, 12)
    XCTAssertEqual(mesh.bounds.max, [3, 6, 4])
    surface.primitives.append([0, 1, 5])
    XCTAssertThrowsError(try surface.halfEdges())
    XCTAssertThrowsError(try PointCloud.grid(columns: .max, rows: 2, spacing: 1).validate())
  }

  private func prototype(_ copies: PointCloud?) throws -> SceneObject {
    var object = SceneObject(shape: .mesh)
    let triangle = PolygonSurface(
      points: [[-0.3, -0.3, 0], [0.3, -0.3, 0], [0, 0.3, 0]], primitives: [[0, 1, 2]])
    object.mesh = try Geometry(surface: triangle, copyTo: copies).mesh()
    return object
  }

  func testPointCopiesGPU() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let camera = OrbitCamera(target: .zero, distance: 4, yaw: 0, pitch: 0)
    let cloud = PointCloud.grid(columns: 3, rows: 1, spacing: 1)
    let object = try prototype(cloud)
    var separate = [SceneObject]()
    for i in 0..<3 {
      var o = try prototype(nil)
      o.transform.position = cloud[i]
      separate.append(o)
    }
    let scene = RenderScene(objects: [object])
    let size = SIMD2(160, 120)
    let queue = try XCTUnwrap(device.makeCommandQueue())
    func pixels(_ scene: RenderScene, _ mode: StudioMode) throws -> [UInt8] {
      var options = SceneDrawOptions(shading: mode == .pathTraced ? .lit : .solid, grid: false)
      options.studio.mode = mode
      let frame = try gpu.render(
        scene: scene, camera: camera, selected: nil, options: options, pixelSize: size)
      XCTAssertTrue(
        try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 10000)
      )
      let bytes = try XCTUnwrap(
        device.makeBuffer(length: size.x * size.y * 4, options: .storageModeShared))
      let cmd = try XCTUnwrap(queue.makeCommandBuffer())
      let copy = try XCTUnwrap(cmd.makeBlitCommandEncoder())
      copy.copy(
        from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
        sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: bytes,
        destinationOffset: 0,
        destinationBytesPerRow: size.x * 4, destinationBytesPerImage: bytes.length)
      copy.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
      XCTAssertNil(cmd.error)
      return Array(
        UnsafeBufferPointer(
          start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
    }
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let actual = try pixels(scene, mode)
      let expected = try pixels(RenderScene(objects: separate), mode)
      XCTAssertTrue(actual == expected, "Mismatch in \(mode)")
    }
    XCTAssertEqual(
      try gpu.selectThrough(
        scene: scene, camera: camera, viewportSize: [160, 120], from: [0, 0], to: [159, 119]),
      [object.id])
  }

  func testMillionCopyGrid() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let scene = RenderScene(objects: [try prototype(.grid(columns: 1000, rows: 1000, spacing: 1))])
    let camera = OrbitCamera(target: .zero, distance: 5, yaw: 0, pitch: 0.4)
    let result = try gpu.profileVisibility(
      scene: scene, camera: camera, culling: true, size: [64, 64])
    XCTAssertEqual(gpu.meshletCount, 1_000_000)
    XCTAssertGreaterThan(result.groups, 0)
    XCTAssertLessThan(result.groups, 1_000_000)
    XCTAssertEqual(gpu.meshletMetrics()["groups"], 1)
    print(
      "Grid jobs", gpu.meshletCount, "visible", result.groups, "bytes",
      gpu.meshletMetrics()["geometryBytes"] ?? 0)
  }
}
