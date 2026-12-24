import Metal
import MetalGraphicsRendering
import XCTest
import simd

final class ViewportOverlaysGPUTests: XCTestCase {
  private let size = SIMD2(256, 192)

  private func render(
    _ scene: RenderScene, camera: OrbitCamera, options: SceneDrawOptions
  ) throws -> [UInt8] {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let frame = try gpu.render(scene: scene, camera: camera, selected: nil, options: options, pixelSize: size)
    let event = try XCTUnwrap(frame.readyEvent)
    XCTAssertTrue(event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
    let row = size.x * 4
    let bytes = try XCTUnwrap(device.makeBuffer(length: row * size.y, options: .storageModeShared))
    let command = try XCTUnwrap(queue.makeCommandBuffer())
    let copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: bytes,
              destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingmemoryBoundCompat, count: bytes.length))
  }

  private func sphereScene() -> RenderScene {
    var scene = RenderScene(objects: [SceneObject(shape: .sphere, name: "S", transform: .init(scale: .init(repeating: 4)),
                                                  color: [0.8, 0.2, 0.2])],
                            lights: [SceneLight(kind: .directional, name: "Sun", direction: [0.3, 1, 0.6])])
    scene.shadowsEnabled = false
    return scene
  }

  private func center(_ pixels: [UInt8]) -> [Int] {
    let i = ((size.y / 2) * size.x + size.x / 2) * 4
    return (0..<3).map { Int(pixels[i + $0]) }
  }

  func testSurfaceInspectionUsesDistinctPrograms() throws {
    let camera = OrbitCamera(target: .zero, distance: 6, yaw: 0, pitch: 0)
    var results = Set<Data>()
    for shading in [SceneShading.zebra, .meanCurvature, .gaussian, .continuity] {
      let image = try render(sphereScene(), camera: camera, options: SceneDrawOptions(shading: shading, grid: false))
      XCTAssertNotEqual(center(image), Array(image.prefix(3)).map(Int.init))
      XCTAssertTrue(results.insert(Data(image)).inserted)
    }
  }

  func testShadingModesDifferOnSphere() throws {
    let camera = OrbitCamera(target: .zero, distance: 6, yaw: 0, pitch: 0)
    var results: [SceneShading: [UInt8]] = [:]
    for mode in SceneShading.allCases {
      results[mode] = try render(sphereScene(), camera: camera, options: SceneDrawOptions(shading: mode))
    }
    let lit = center(results[.lit]!)
    for mode in SceneShading.allCases where mode != .lit {
      XCTAssertNotEqual(center(results[mode]!), lit, "\(mode)")
    }
    // N = +Z at the camera-facing point.
    let normals = center(results[.normals]!)
    for (got, want) in zip(normals, [128, 128, 255]) { XCTAssertEqual(got, want, accuracy: 4) }
    // sRGB (0.8, 0.2, 0.2) written to an unorm target round-trips through linear.
    let unlit = center(results[.unlit]!)
    for (got, want) in zip(unlit, [204, 51, 51]) { XCTAssertEqual(got, want, accuracy: 4) }
    // The interior of the sphere stays at the clear colour in wireframe.
    let wire = results[.wireframe]!
    var clear = 0, total = 0
    for y in (size.y / 2 - 20)..<(size.y / 2 + 20) {
      for x in (size.x / 2 - 20)..<(size.x / 2 + 20) {
        let i = (y * size.x + x) * 4
        total += 1
        if abs(Int(wire[i]) - 29) < 4, abs(Int(wire[i + 1]) - 36) < 4, abs(Int(wire[i + 2]) - 46) < 4 { clear += 1 }
      }
    }
    XCTAssertGreaterThan(Double(clear) / Double(total), 0.4)
  }

  func testGrazingWireframeFloorDoesNotBecomeASolidBand() throws {
    var ground = SceneObject(shape: .mesh)
    ground.mesh = try SceneMesh(
      positions: [[-200, 0, 200], [200, 0, 200], [-200, 0, -200], [200, 0, -200]],
      indices: [0, 1, 2, 2, 1, 3])
    let camera = OrbitCamera(target: [0, 0.63, 0], distance: 5.15, yaw: -0.16, pitch: 0.38)
    let image = try render(RenderScene(objects: [ground]), camera: camera,
                           options: SceneDrawOptions(shading: .wireframe, grid: false))
    // Just below the horizon depth varies quickly even on a perfectly flat plane.
    let bright = (32..<224).count { x in image[(14 * size.x + x) * 4 + 2] > 120 }
    XCTAssertLessThan(bright, 8)
  }

  /// The graphics card draws a square as two triangles. The line between them is no side of the square.
  func testWireframeDrawsTheSidesOfFacesOnly() throws {
    let square = PolygonSurface(points: [[-1, 0, 1], [1, 0, 1], [1, 0, -1], [-1, 0, -1]], primitives: [[0, 1, 2, 3]])
    let whole = try Geometry(surface: square).mesh()
    let cut = try SceneMesh(positions: whole.positions, indices: whole.indices)
    let camera = OrbitCamera(target: .zero, distance: 3.4, yaw: 0, pitch: .pi / 2)
    for mode in [StudioMode.classic, .realtime] {
      var options = SceneDrawOptions(shading: .wireframe, grid: false)
      options.studio.mode = mode
      /// How many lines the row crosses.
      func lines(_ object: SceneObject, row: Int) throws -> Int {
        let image = try render(RenderScene(objects: [object]), camera: camera, options: options)
        let bright = (0..<size.x).map { image[(row * size.x + $0) * 4 + 2] > 100 }
        return zip(bright, bright.dropFirst()).filter { !$0 && $1 }.count
      }
      func object(_ mesh: SceneMesh) -> SceneObject {
        var object = SceneObject(shape: .mesh)
        object.mesh = mesh
        return object
      }
      let row = size.y * 2 / 5
      XCTAssertEqual(try lines(object(whole), row: row), 2, "\(mode)")
      XCTAssertEqual(try lines(object(cut), row: row), 3, "\(mode)")
      XCTAssertEqual(try lines(SceneObject(shape: .cube, transform: .init(scale: [2, 0.1, 2])), row: row), 2, "\(mode)")
    }
  }

  func testGridSwitchChangesGround() throws {
    let scene = RenderScene(objects: [SceneObject(shape: .plane, name: "G", transform: .init(scale: [12, 1, 12]),
                                                  color: [0.5, 0.5, 0.5])],
                            lights: [SceneLight(kind: .directional, name: "Sun", direction: [0.3, 1, 0.6])])
    let camera = OrbitCamera(target: .zero, distance: 6, yaw: 0, pitch: 1.2)
    let on = try render(scene, camera: camera, options: SceneDrawOptions(grid: true))
    let off = try render(scene, camera: camera, options: SceneDrawOptions(grid: false))
    let differing = zip(on, off).filter { $0 != $1 }.count
    XCTAssertGreaterThan(differing, 100)
  }
}

private extension UnsafeMutableRawPointer {
  var assumingmemoryBoundCompat: UnsafePointer<UInt8> { UnsafePointer(assumingMemoryBound(to: UInt8.self)) }
}

final class OrbitCameraProjectionTests: XCTestCase {
  func testAnglesLookingFromAxis() {
    let expected: [CameraAxis: SIMD3<Float>] = [
      .positiveX: [1, 0, 0], .negativeX: [-1, 0, 0], .positiveY: [0, 1, 0],
      .negativeY: [0, -1, 0], .positiveZ: [0, 0, 1], .negativeZ: [0, 0, -1],
    ]
    XCTAssertEqual(CameraAxis.allCases.count, 6)
    for axis in CameraAxis.allCases {
      let a = OrbitCamera.angles(lookingFrom: axis)
      var camera = OrbitCamera(target: .zero, distance: 5)
      camera.setAngles(yaw: a.yaw, pitch: a.pitch)
      let position = camera.position / 5
      XCTAssertEqual(simd_distance(position, expected[axis]!), 0, accuracy: 1e-5, "\(axis)")
    }
  }

  func testSetAnglesWrapsAndClamps() {
    var camera = OrbitCamera()
    camera.setAngles(yaw: 3 * .pi, pitch: 5)
    XCTAssertEqual(camera.pitch, .pi / 2)
    XCTAssertLessThan(abs(camera.yaw), 2 * .pi)
  }

  func testPitchLimitsStayFinite() {
    for pitch: Float in [.pi / 2, -.pi / 2] {
      for projection in [CameraProjection.perspective, .orthographic] {
        let camera = OrbitCamera(target: .zero, distance: 4, yaw: 0.7, pitch: pitch, projection: projection)
        let m = camera.viewProjection(aspect: 1.5)
        for column in [m.columns.0, m.columns.1, m.columns.2, m.columns.3] {
          XCTAssertTrue(column.x.isFinite && column.y.isFinite && column.z.isFinite && column.w.isFinite)
        }
        let top = m * SIMD4<Float>(1, 0, 0, 1)
        XCTAssertGreaterThan(simd_length(SIMD2(top.x, top.y) / top.w), 0.01)
      }
    }
    var camera = OrbitCamera()
    camera.orbit(delta: [0, 10000])
    XCTAssertEqual(camera.pitch, .pi / 2)
  }

  func testOrthographicFramingAndToggle() {
    var camera = OrbitCamera(target: [1, 2, 3], distance: 6, yaw: 0.5, pitch: 0.3)
    let perspective = camera.viewProjection(aspect: 2)
    camera.toggleProjection()
    XCTAssertEqual(camera.projection, .orthographic)
    let ortho = camera.viewProjection(aspect: 2)
    for m in [perspective, ortho] {
      let c = m * SIMD4<Float>(1, 2, 3, 1)
      XCTAssertEqual(c.x / c.w, 0, accuracy: 1e-4)
      XCTAssertEqual(c.y / c.w, 0, accuracy: 1e-4)
      XCTAssertGreaterThan(c.z / c.w, 0)
      XCTAssertLessThan(c.z / c.w, 1)
    }
    // A unit offset at the target spans the same height either way.
    var offset = camera
    offset.toggleProjection()
    func height(_ camera: OrbitCamera) -> Float {
      let m = camera.viewProjection(aspect: 2)
      let a = m * SIMD4<Float>(1, 2, 3, 1), b = m * SIMD4<Float>(1, 3, 3, 1)
      return simd_length(SIMD2(b.x / b.w - a.x / a.w, b.y / b.w - a.y / a.w))
    }
    let p = height(offset), o = height(camera)
    XCTAssertEqual(o, p, accuracy: p * 0.25)
    camera.toggleProjection()
    XCTAssertEqual(camera.projection, .perspective)
  }

  func testOrthographicPick() {
    let camera = OrbitCamera(target: .zero, distance: 6, yaw: 0, pitch: 0, projection: .orthographic)
    let cube = SceneObject(shape: .cube)
    let scene = RenderScene(objects: [cube])
    let size = SIMD2<Float>(640, 320)
    XCTAssertEqual(camera.pick(at: size / 2, viewportSize: size, scene: scene), cube.id)
    // Half-height is 6 * tan(pi/8) = 2.49 world units across 160 points: the cube spans about +-32 points.
    XCTAssertEqual(camera.pick(at: [size.x / 2 + 20, size.y / 2], viewportSize: size, scene: scene), cube.id)
    XCTAssertNil(camera.pick(at: [size.x / 2 + 60, size.y / 2], viewportSize: size, scene: scene))
    XCTAssertNil(camera.pick(at: [size.x / 2, size.y / 2 - 60], viewportSize: size, scene: scene))
  }
}
