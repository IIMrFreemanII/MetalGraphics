import Metal
import XCTest
import os
import simd

@_spi(MeshletTesting) @testable import MetalGraphicsRendering

final class StudioGPUTests: XCTestCase {
  func testDeferredBuildRejectsStaleGeometryAndReusesTransforms() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    var object = SceneObject(shape: .mesh)
    func mesh(_ x: Float) throws -> SceneMesh {
      try SceneMesh(
        positions: [[x - 1, -1, 0], [x + 1, -1, 0], [x, 1, 0]],
        normals: Array(repeating: [0, 0, 1], count: 3),
        indices: (0..<900000).map { UInt32($0 % 3) })
    }
    object.mesh = try mesh(0)
    var scene = RenderScene(objects: [object], lights: [])
    let stale = DispatchSemaphore(value: 0)
    gpu.onGeometryReady = { stale.signal() }
    XCTAssertFalse(gpu.prepareGeometry(scene: scene))
    scene.objects[0].mesh = try mesh(30)
    let latest = DispatchSemaphore(value: 0)
    gpu.onGeometryReady = { latest.signal() }
    XCTAssertFalse(gpu.prepareGeometry(scene: scene))
    XCTAssertEqual(latest.wait(timeout: .now() + 20), .success)
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    let camera = OrbitCamera(target: .zero, yaw: 0, pitch: 0)
    let outside = try gpu.profileVisibility(
      scene: scene, camera: camera, culling: true, size: [64, 64])
    XCTAssertEqual(outside.triangles, 0)
    XCTAssertFalse(gpu.isPreparingGeometry)
    scene.objects[0].transform.position.x = -30
    scene.objects[0].material.roughness = 0.25
    XCTAssertTrue(gpu.prepareGeometry(scene: scene))
    let visible = try gpu.profileVisibility(
      scene: scene, camera: camera, culling: true, size: [64, 64])
    XCTAssertEqual(visible.triangles, 300000)
  }

  func testMeshletPermutationAndBounds() throws {
    var positions: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    // Thin sheets, an attribute seam, a non-manifold edge and degenerate triangles.
    for row in 0...16 {
      for col in 0...16 {
        positions.append([Float(col), Float(row), 0])
        if row * col == 0 { continue }
        let k = UInt32(row * 17 + col)
        indices += [k - 18, k - 17, k, k, k - 1, k - 18]
      }
    }
    positions += [[0, 0, 0], [1, 0, 0], [10000, 1, 0.0001]]
    indices += [289, 290, 291, 0, 1, 291, 0, 1, 2, 2, 2, 1]
    for _ in 0..<140 { indices += [0, 1, 18] }
    var mesh = SceneObject(shape: .mesh)
    mesh.mesh = try SceneMesh(positions: positions, indices: indices)
    var copy = mesh
    copy.id = UUID()
    copy.transform.scale.x = -1
    let objects = [SceneObject(shape: .cube), mesh, copy]
    let original = try StudioGeometry(objects, builder: .source)
    for builder in MeshletBuilder.allCases {
      let data = try StudioGeometry(objects, builder: builder, trackIDs: true)
      let again = try StudioGeometry(objects, builder: builder)
      XCTAssertEqual(data.indices, original.indices)
      XCTAssertEqual(data.remap, again.remap)
      XCTAssertEqual(data.local, again.local)
      XCTAssertEqual(data.jobs, again.jobs)
      XCTAssertEqual(data.batches.map(\.range), again.batches.map(\.range))
      XCTAssertEqual(data.batches.map(\.bounds), again.batches.map(\.bounds))
      XCTAssertEqual(data.sourceTriangles.sorted(), Array(0..<UInt32(data.indices.count / 3)))
      XCTAssertEqual(
        data.jobs.filter { $0.x == 1 }.map(\.y), data.jobs.filter { $0.x == 2 }.map(\.y))
      for batch in data.batches {
        let r = batch.range
        XCTAssertTrue((1...64).contains(r.y))
        XCTAssertTrue((1...126).contains(r.w))
        let center = SIMD3(batch.bounds.x, batch.bounds.y, batch.bounds.z)
        for i in Int(r.z)..<Int(r.z + 3 * r.w) {
          let index = Int(data.local[i] & 63)  // above: whether the side is one of its face
          XCTAssertLessThan(index, Int(r.y))
          let global = data.remap[Int(r.x) + index]
          XCTAssertEqual(global, data.indices[Int(data.sourceTriangles[i / 3]) * 3 + i % 3])
          let p = data.vertices[Int(global)].p
          XCTAssertLessThanOrEqual(
            simd_distance(SIMD3(p.x, p.y, p.z), center), batch.bounds.w.nextUp)
        }
      }
    }
  }

  func testClusteredRasterAndCulling() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    // Overlapping depth layers and a mirrored instance crossing the edge of the viewport.
    var positions: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    for j in 0..<128 {
      let x = Float((j * 73) % 128) / 10 - 6
      let i = UInt32(positions.count)
      positions += [[x, -1, 0], [x + 0.09, -1, 0], [x, 1, 0]]
      indices += [i, i + 1, i + 2]
    }
    var mesh = SceneObject(shape: .mesh)
    mesh.mesh = try SceneMesh(positions: positions, indices: indices)
    var mirrored = mesh
    mirrored.id = UUID()
    mirrored.transform = .init(position: [0.4, 0, -1], scale: [-1, 0.75, 1])
    let scene = RenderScene(objects: [mesh, mirrored], lights: [])
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let size = SIMD2(320, 240)
    var reference = [[UInt8]]()
    for builder in MeshletBuilder.allCases {
      let gpu = try SceneGPU(device: device, meshletBuilder: builder)
      var draw = SceneDrawOptions(shading: .solid, grid: false)
      var camera = OrbitCamera(target: .zero, distance: 2, yaw: 0, pitch: 0)
      func pixels() throws -> [UInt8] {
        let frame = try gpu.render(
          scene: scene, camera: camera, selected: nil, options: draw, pixelSize: size)
        let event = try XCTUnwrap(frame.readyEvent)
        XCTAssertTrue(event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
        let row = size.x * 4
        let bytes = try XCTUnwrap(
          device.makeBuffer(length: row * size.y, options: .storageModeShared))
        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        let copy = try XCTUnwrap(cmd.makeBlitCommandEncoder())
        copy.copy(
          from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
          sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: bytes,
          destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
        copy.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        XCTAssertNil(cmd.error)
        return Array(
          UnsafeBufferPointer(
            start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
      }
      let all = try gpu.profileVisibility(scene: scene, camera: camera, culling: false, size: size)
      XCTAssertEqual(all.triangles, indices.count / 3 * 2)
      let culled = try gpu.profileVisibility(
        scene: scene, camera: camera, culling: true, size: size)
      XCTAssertGreaterThan(culled.triangles, 0)
      if builder == .connected { XCTAssertLessThan(culled.triangles, all.triangles) }
      let metrics = gpu.meshletMetrics()
      if builder == .connected { XCTAssertEqual(metrics["islandsPerGroup"], 1) }
      for (i, yaw) in [Float(0), 0.8].enumerated() {
        camera.setAngles(yaw: yaw, pitch: 0)
        draw.studio.mode = .classic
        let indexed = try pixels()
        draw.studio.mode = .realtime
        draw.studio.culling = true
        XCTAssertEqual(try pixels(), indexed)
        draw.studio.culling = false
        XCTAssertEqual(try pixels(), indexed)
        if builder == .source {
          reference.append(indexed)
        } else {
          XCTAssertEqual(indexed, reference[i])
        }
      }
      draw.shading = .meshlets
      let debug = try pixels()
      draw.studio.culling = true
      XCTAssertEqual(try pixels(), debug)
      XCTAssertEqual(gpu.meshletMetrics()["buildMs"], metrics["buildMs"])
      draw.shading = .lit
      draw.studio.mode = .pathTraced
      let path = try pixels()
      if builder == .source { reference.append(path) } else { XCTAssertEqual(path, reference[2]) }
    }
  }

  func testSelectionAcrossReorderedIslands() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    // The only triangle at the origin is last in the source and first in spatial order.
    // A source offset used in place of the meshlet offset misses it after culling.
    var positions: [SIMD3<Float>] = []
    for i in 0..<100 {
      let x: Float = i == 99 ? 0 : (i.isMultiple(of: 2) ? 20 : 40)
      positions += [[x - 1, -1, 0], [x + 1, -1, 0], [x, 1, 0]]
    }
    var islands = SceneObject(shape: .mesh)
    islands.mesh = try SceneMesh(positions: positions, indices: Array(0..<UInt32(positions.count)))
    let rear = SceneObject(shape: .cube, transform: .init(position: [0, 0, -2]))
    let scene = RenderScene(objects: [rear, islands], lights: [])
    for builder in MeshletBuilder.allCases {
      let gpu = try SceneGPU(device: device, meshletBuilder: builder)
      for projection in [CameraProjection.perspective, .orthographic] {
        let camera = OrbitCamera(target: .zero, yaw: 0, pitch: 0, projection: projection)
        for end: SIMD2<Float> in [[200, 200], [215, 215]] {
          let hits = try gpu.selectThrough(
            scene: scene, camera: camera, viewportSize: [400, 400],
            from: [200, 200], to: end)
          XCTAssertEqual(hits, [islands.id, rear.id], "\(builder)")
        }
      }
    }
  }

  func testSelectionIncludesHiddenGeometry() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let outer = SceneObject(shape: .sphere, transform: .init(scale: .init(repeating: 3)))
    let inner = SceneObject(shape: .cube)
    let behind = SceneObject(shape: .cube, transform: .init(position: [0, 0, 1200]))
    let scene = RenderScene(objects: [inner, behind, outer], lights: [])
    for projection in [CameraProjection.perspective, .orthographic] {
      let camera = OrbitCamera(target: .zero, yaw: 0, pitch: 0, projection: projection)
      func hits(_ a: SIMD2<Float>, _ b: SIMD2<Float>) throws -> [UUID] {
        try gpu.selectThrough(
          scene: scene, camera: camera, viewportSize: [400, 400], from: a, to: b)
      }
      XCTAssertEqual(try hits([200, 200], [200, 200]), [outer.id, inner.id])
      XCTAssertEqual(try hits([202, 201], [198, 199]), [outer.id, inner.id])
      XCTAssertEqual(try hits([-30, -30], [430, 430]), [outer.id, inner.id])
      XCTAssertEqual(try hits([110, 110], [120, 120]), [])
      XCTAssertEqual(try hits([270, 195], [275, 205]), [outer.id])
    }
  }

  func testStudioPipelines() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let size = SIMD2(256, 192)
    var options = SceneDrawOptions(grid: false)
    func pixels(_ scene: RenderScene) throws -> [UInt8] {
      let frame = try gpu.render(
        scene: scene, camera: OrbitCamera(), selected: nil, options: options, pixelSize: size)
      let event = try XCTUnwrap(frame.readyEvent)
      guard event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000) else {
        throw NSError(
          domain: "GPU test", code: 1,
          userInfo: [NSLocalizedDescriptionKey: "Frame did not complete"])
      }
      let row = size.x * 4
      let bytes = try XCTUnwrap(
        device.makeBuffer(length: row * size.y, options: .storageModeShared))
      let command = try XCTUnwrap(queue.makeCommandBuffer())
      let copy = try XCTUnwrap(command.makeBlitCommandEncoder())
      copy.copy(
        from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
        sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: bytes,
        destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
      copy.endEncoding()
      command.commit()
      command.waitUntilCompleted()
      XCTAssertNil(command.error)
      return Array(
        UnsafeBufferPointer(
          start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
    }
    var scene = RenderScene.starter
    scene.objects[1].material.metallic = 1
    scene.objects[1].material.roughness = 0.05
    options.studio.mode = .realtime
    // Nested geometry contributes only to the radiograph. Check both raster backends
    // and the transition from a geometry-only frame to a ray-traced lit frame.
    let outer = SceneObject(shape: .sphere, transform: .init(scale: .init(repeating: 3)))
    let inner = SceneObject(shape: .cube)
    let shell = RenderScene(objects: [outer], lights: [])
    let nested = RenderScene(objects: [outer, inner], lights: [])
    for mode in [StudioMode.classic, .realtime] {
      options.studio.mode = mode
      options.shading = .solid
      let solid = try pixels(shell)
      XCTAssertEqual(try pixels(nested), solid)
      XCTAssertEqual(gpu.backend, mode == .classic ? "indexed" : "mesh")
      var painted = nested
      painted.objects[0].material.emissionStrength = 100
      painted.objects[0].material.emission = [1, 0, 0]
      painted.lights = scene.lights
      XCTAssertEqual(try pixels(painted), solid)
      options.shading = .wireframe
      let wire = try pixels(shell)
      XCTAssertEqual(try pixels(nested), wire)
      XCTAssertNotEqual(wire, solid)
      options.shading = .xray
      let radiograph = try pixels(shell)
      XCTAssertNotEqual(try pixels(nested), radiograph)
      XCTAssertNotEqual(radiograph, wire)
      XCTAssertEqual(gpu.backend, mode == .classic ? "indexed" : "mesh")
      XCTAssertEqual(gpu.sampleCount, 0)
      XCTAssertNil(gpu.linearBuffer)
      options.shading = .meshlets
      let groups = try pixels(shell)
      XCTAssertEqual(gpu.backend, "mesh")
      XCTAssertGreaterThan(gpu.meshletCount, 1)
      XCTAssertNotEqual(groups, solid)
      XCTAssertNotEqual(groups, wire)
      options.studio.culling = false
      XCTAssertEqual(try pixels(shell), groups)
      options.studio.culling = true
      options.shading = .lit
      _ = try pixels(nested)
    }
    let first = try pixels(scene)
    XCTAssertEqual(gpu.backend, "mesh", gpu.fallbackReason ?? "")
    XCTAssertGreaterThan(Set(first).count, 20)
    options.studio.culling = false
    XCTAssertEqual(try pixels(scene), first)
    scene.shadowsEnabled = false
    XCTAssertNotEqual(try pixels(scene), first)
    scene.shadowsEnabled = true
    options.studio.reflections = false
    XCTAssertNotEqual(try pixels(scene), first)
    options.studio.mode = .pathTraced
    let one = try pixels(scene)
    XCTAssertEqual(gpu.backend, "pathTraced")
    XCTAssertNotEqual(try pixels(scene), one)
    XCTAssertEqual(gpu.sampleCount, 2)
    let buffer = try XCTUnwrap(gpu.linearBuffer)
    let data = UnsafeBufferPointer(
      start: buffer.contents().assumingMemoryBound(to: Float.self), count: buffer.length / 4)
    XCTAssertTrue(data.allSatisfy { $0.isFinite })
    scene.objects[1].transform.position.x += 1
    XCTAssertNotEqual(try pixels(scene), one)
    XCTAssertEqual(gpu.sampleCount, 1)
    scene.objects[1].transform.position.x -= 1
    XCTAssertEqual(try pixels(scene), one)
  }

  /// A sample that takes long is worked out in pieces, which nobody can see.
  func testAPictureInPiecesIsTheSame() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .pathTraced
    // Neither a multiple of 8 nor of the number of pieces.
    let size = SIMD2(150, 101)
    let pictures = try [1, 2, 5, 64].map { pieces in
      let gpu = try SceneGPU(device: device)
      gpu.inPieces = pieces
      for _ in 0..<2 {
        let f = try gpu.render(scene: .starter, camera: OrbitCamera(), selected: nil, options: options, pixelSize: size)
        XCTAssertTrue(f.readyEvent!.wait(untilSignaledValue: f.readyValue, timeoutMS: 10_000))
      }
      let mean = try XCTUnwrap(gpu.linearBuffer)
      return Array(UnsafeRawBufferPointer(start: mean.contents(), count: mean.length))
    }
    XCTAssertGreaterThan(Set(pictures[0]).count, 100)
    for picture in pictures.dropFirst() { XCTAssertEqual(picture, pictures[0]) }
  }

  /// Who draws with a renderer that the GPU has stopped has to know, or the picture stays as it is for good.
  func testAStoppedRendererSaysSo() throws {
    let gpu = try SceneGPU(device: try XCTUnwrap(MTLCreateSystemDefaultDevice()))
    func draw() throws { _ = try gpu.render(scene: .starter, camera: OrbitCamera(), selected: nil, pixelSize: SIMD2(64, 48)) }
    for _ in 0..<5 { try draw() }
    XCTAssertNoThrow(try gpu.finish())
    XCTAssertNil(gpu.stopReason)
    let told = OSAllocatedUnfairLock(initialState: 0)
    gpu.onStop = { told.withLock { $0 += 1 } }
    gpu.stop()
    gpu.stop()
    XCTAssertEqual(told.withLock { $0 }, 1)
    XCTAssertNotNil(gpu.stopReason)
    XCTAssertThrowsError(try gpu.finish())
    XCTAssertThrowsError(try draw())
  }

  /// While a shutter is open, each sample has the objects somewhere else and the picture is their mean.
  func testSamplesOfMovingObjectsBlend() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device), size = SIMD2(96, 64)
    var lamp = SceneObject(shape: .cube)
    lamp.material = SceneMaterial(baseColor: .zero)
    lamp.material.emission = [1, 1, 1]
    lamp.material.emissionStrength = 1
    var scene = RenderScene(objects: [lamp], lights: [])
    scene.world = StudioWorld()
    scene.world?.strength = 0
    var camera = OrbitCamera(target: .zero, yaw: 0, pitch: 0)
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .pathTraced
    /// The light at the left and at the right of the picture.
    func shot(_ x: Float) throws -> (Float, Float) {
      scene.objects[0].transform.position.x = x
      let f = try gpu.render(scene: scene, camera: camera, selected: nil, options: options, pixelSize: size)
      XCTAssertTrue(f.readyEvent!.wait(untilSignaledValue: f.readyValue, timeoutMS: 10_000))
      let mean = try XCTUnwrap(gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self)
      func side(_ columns: Range<Int>) -> Float { (0..<size.y).flatMap { y in columns.map { mean[y * size.x + $0].x } }.max()! }
      return (side(0..<40), side(56..<96))
    }
    let left = try shot(-1.5)
    XCTAssertEqual(left.0, 1, accuracy: 0.02)
    XCTAssertEqual(left.1, 0, accuracy: 0.02)
    options.blends = true
    let both = try shot(1.5)
    XCTAssertEqual(gpu.sampleCount, 2)
    XCTAssertEqual(both.0, 0.5, accuracy: 0.02)
    XCTAssertEqual(both.1, 0.5, accuracy: 0.02)
    // The camera may go along: the light is then where it was in the picture.
    camera = OrbitCamera(target: [1.5, 0, 0], yaw: 0, pitch: 0)
    XCTAssertEqual(try shot(0).0, 2 / 3, accuracy: 0.02)
    XCTAssertEqual(gpu.sampleCount, 3)
    camera = OrbitCamera(target: .zero, yaw: 0, pitch: 0)
    // Another object begins the picture again.
    scene.objects.append(SceneObject(shape: .sphere))
    _ = try shot(1.5)
    XCTAssertEqual(gpu.sampleCount, 1)
    options.blends = false
    let right = try shot(1.4)
    XCTAssertEqual(gpu.sampleCount, 1)
    XCTAssertEqual(right.1, 1, accuracy: 0.02)
  }
  /// So does what bends: pieces that fly apart, and cloth.
  func testSamplesOfWhatBendsBlend() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device), size = SIMD2(96, 64)
    // A cube whose faces have corners of their own, so that each is flat.
    let faces = [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5]
    let corners = faces.map { V3($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5) }, mesh = try SceneMesh(positions: corners, indices: corners.indices.map { UInt32($0) })
    var lamp = SceneObject(shape: .mesh)
    lamp.mesh = mesh
    lamp.material = SceneMaterial(baseColor: .zero)
    lamp.material.emission = [1, 1, 1]
    lamp.material.emissionStrength = 1
    var scene = RenderScene(objects: [lamp], lights: []), options = SceneDrawOptions(grid: false)
    scene.world = StudioWorld()
    scene.world?.strength = 0
    options.studio.mode = .pathTraced
    /// The light at the left and at the right of the picture, with the object bent to `x`.
    func shot(_ x: Float) throws -> (Float, Float) {
      let way = SkinMatrix(simd_float4x4([1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [x, 0, 0, 1]))
      scene.objects[0].deformation = VertexMotion(weights: corners.map { _ in SkinWeight(0, 0, 0) }, matrices: [way])
      let f = try gpu.render(scene: scene, camera: OrbitCamera(target: .zero, yaw: 0, pitch: 0), selected: nil, options: options, pixelSize: size)
      XCTAssertTrue(f.readyEvent!.wait(untilSignaledValue: f.readyValue, timeoutMS: 10_000))
      let mean = try XCTUnwrap(gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self)
      func side(_ columns: Range<Int>) -> Float { (0..<size.y).flatMap { y in columns.map { mean[y * size.x + $0].x } }.max()! }
      return (side(0..<40), side(56..<96))
    }
    XCTAssertEqual(try shot(-1.5).0, 1, accuracy: 0.02)
    options.blends = true
    let both = try shot(1.5)
    XCTAssertEqual(gpu.sampleCount, 2)
    XCTAssertEqual(both.0, 0.5, accuracy: 0.02)
    XCTAssertEqual(both.1, 0.5, accuracy: 0.02)
    // Without that, what bends begins the picture again.
    options.blends = false
    let right = try shot(1.4)
    XCTAssertEqual(gpu.sampleCount, 1)
    XCTAssertEqual(right.0, 0, accuracy: 0.02)
    XCTAssertEqual(right.1, 1, accuracy: 0.02)
  }

  /// Relief that is cut for the camera depends on where its object stands and on where it is seen from. When either
  /// moves between the samples of a picture, it keeps the cut of the first.
  func testReliefStaysCutWhileSamplesBlend() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    gpu.reliefPolicy = .still
    var cast = SceneObject(shape: .cube)
    cast.material = try SceneMaterial(SurfacePreset.sandCast.finish())
    cast.transform.scale = [0.1, 0.1, 0.1]
    var scene = RenderScene(objects: [cast], lights: [])
    XCTAssertNotNil(cast.material.relief)
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .pathTraced
    func shot(_ x: Float, from: Float = 0) throws {
      scene.objects[0].transform.position.x = x
      let f = try gpu.render(scene: scene, camera: OrbitCamera(target: [from, 0, 0], distance: 0.4), selected: nil, options: options, pixelSize: SIMD2(96, 64))
      XCTAssertTrue(f.readyEvent!.wait(untilSignaledValue: f.readyValue, timeoutMS: 10_000))
    }
    try shot(0)
    let built = gpu.geometryBuilds
    options.blends = true
    for i in 1...4 { try shot(Float(i) * 0.01) }
    XCTAssertEqual(gpu.sampleCount, 5)
    XCTAssertEqual(gpu.geometryBuilds, built)
    // A camera that goes along with it changes nothing about that.
    for i in 1...4 { try shot(Float(4 + i) * 0.01, from: Float(i) * 0.01) }
    XCTAssertEqual(gpu.sampleCount, 9)
    XCTAssertEqual(gpu.geometryBuilds, built)
    // The next picture is cut for where it stands.
    options.blends = false
    try shot(0.05)
    XCTAssertEqual(gpu.sampleCount, 1)
    XCTAssertEqual(gpu.geometryBuilds, built + 1)
  }

  func testPlacesMixTheShortWayRound() {
    let a = SceneTransform(position: [0, 1, 0], rotation: [0, 0, 170], scale: .one), b = SceneTransform(position: [2, 1, 0], rotation: [0, 0, -170], scale: [3, 1, 1])
    let half = a.mixed(with: b, 0.5)
    XCTAssertEqual(half.position, [1, 1, 0])
    XCTAssertEqual(half.scale, [2, 1, 1])
    XCTAssertEqual(abs(half.rotation.z), 180, accuracy: 0.01)
    XCTAssertEqual(a.mixed(with: b, 0), a)
    XCTAssertEqual(a.mixed(with: a, 0.3), a)
  }
}
