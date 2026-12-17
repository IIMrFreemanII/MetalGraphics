import Metal
import MetalGraphicsRendering
import XCTest
import simd

final class SceneLightingGPUTests: XCTestCase {
  private let size = SIMD2(128, 96)

  private func render(_ scene: RenderScene, camera: OrbitCamera = OrbitCamera(), hovered: UUID? = nil,
                      gpu: SceneGPU, device: any MTLDevice) throws -> [UInt8] {
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let frame = try gpu.render(scene: scene, camera: camera, selected: nil, hovered: hovered, pixelSize: size)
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
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
  }

  private func channel(_ pixels: [UInt8], _ x: Int, _ y: Int, _ c: Int) -> Int { Int(pixels[(y * size.x + x) * 4 + c]) }

  func testPointSpotHoverAndEmission() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    // Look straight down at a ground plane so the lit spot is at the image centre.
    let camera = OrbitCamera(target: .zero, distance: 6, yaw: 0, pitch: 1.5)
    let ground = SceneObject(shape: .plane, transform: .init(scale: [12, 1, 12]), color: [0.6, 0.6, 0.6])
    let dark = RenderScene(objects: [ground], lights: [], shadowsEnabled: false)
    let darkPixels = try render(dark, camera: camera, gpu: gpu, device: device)
    let centre = (size.x / 2, size.y / 2)
    let base = channel(darkPixels, centre.0, centre.1, 0)

    var point = dark
    point.lights = [SceneLight(kind: .point, position: [0, 2, 0], color: [1, 1, 1], intensity: 6, range: 20)]
    let pointPixels = try render(point, camera: camera, gpu: gpu, device: device)
    XCTAssertGreaterThan(channel(pointPixels, centre.0, centre.1, 0), base + 20)

    var spot = dark
    spot.lights = [SceneLight(kind: .spot, direction: [0, -1, 0], position: [0, 3, 0], color: [1, 1, 1],
                              intensity: 8, range: 20, spotAngle: 30)]
    let spotPixels = try render(spot, camera: camera, gpu: gpu, device: device)
    XCTAssertGreaterThan(channel(spotPixels, centre.0, centre.1, 0), base + 20)
    // Outside the cone the ground stays at its ambient level.
    XCTAssertEqual(channel(spotPixels, 4, 4, 0), channel(darkPixels, 4, 4, 0), accuracy: 3)

    // A spot shining away from the ground adds nothing.
    spot.lights[0].direction = [0, 1, 0]
    let away = try render(spot, camera: camera, gpu: gpu, device: device)
    XCTAssertEqual(channel(away, centre.0, centre.1, 0), base, accuracy: 3)

    // A box between the point light and the ground casts a shadow, unless the light does not cast.
    var shadowed = point
    shadowed.shadowsEnabled = true
    shadowed.objects.append(SceneObject(shape: .cube, transform: .init(position: [0, 1, 0], scale: [0.5, 0.1, 0.5])))
    let blocked = try render(shadowed, camera: camera, gpu: gpu, device: device)
    shadowed.lights[0].castsShadows = false
    let open = try render(shadowed, camera: camera, gpu: gpu, device: device)
    // Sample the ground beside the box, inside its shadow.
    let aspect = Float(size.x) / Float(size.y)
    let matrix: simd_float4x4 = camera.viewProjection(aspect: aspect)
    let probe = SIMD4<Float>(0.4, 0, 0, 1)
    let clip: SIMD4<Float> = simd_mul(matrix, probe)
    let ndc = SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
    let fx: Float = (ndc.x * 0.5 + 0.5) * Float(size.x)
    let fy: Float = (1 - (ndc.y * 0.5 + 0.5)) * Float(size.y)
    let px = Int(fx)
    let py = Int(fy)
    XCTAssertGreaterThan(channel(open, px, py, 0), channel(blocked, px, py, 0) + 10)

    // Hover leaves the surface as lit (the outline pass draws its line: SelectionOutlineGPUTests);
    // emission glows.
    let hoveredPixels = try render(dark, camera: camera, hovered: ground.id, gpu: gpu, device: device)
    XCTAssertEqual(channel(hoveredPixels, centre.0, centre.1, 2), channel(darkPixels, centre.0, centre.1, 2))
    var glow = dark
    glow.objects[0].material.emission = [1, 0, 0]
    glow.objects[0].material.emissionStrength = 3
    let glowPixels = try render(glow, camera: camera, gpu: gpu, device: device)
    XCTAssertGreaterThan(channel(glowPixels, centre.0, centre.1, 0), base + 40)
  }
}
