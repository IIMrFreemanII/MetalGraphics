import Metal
import MetalGraphicsRendering
import XCTest

/// A picture that somebody else has drawn, shown in place of the renderer's own.
final class ScenePictureTests: XCTestCase {
  private let size = SIMD2(256, 192)
  private var device: (any MTLDevice)!
  private var gpu: SceneGPU!
  private var queue: (any MTLCommandQueue)!
  /// One for a test: each has objects of its own.
  private let scene = RenderScene.starter
  /// Red, green, blue and grey, a quarter each, as red, green, blue and opacity.
  private let quarters: [SIMD4<UInt8>] = [[220, 30, 40, 255], [20, 200, 60, 255], [10, 50, 230, 255], [128, 128, 128, 255]]

  override func setUpWithError() throws {
    device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    gpu = try SceneGPU(device: device)
    queue = try XCTUnwrap(device.makeCommandQueue())
  }

  private func picture(width: Int = 8, height: Int = 6) throws -> ScenePicture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
    let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    let pixels = (0..<height).flatMap { y in (0..<width).map { x in quarters[(y < height / 2 ? 0 : 2) + (x < width / 2 ? 0 : 1)] } }
    pixels.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
    return ScenePicture(texture)
  }

  private func pixels(_ picture: ScenePicture?, selected: UUID? = nil, mode: StudioMode = .classic, shading: SceneShading = .lit) throws -> [SIMD4<UInt8>] {
    var options = SceneDrawOptions(shading: shading)
    options.studio.mode = mode
    options.picture = picture
    options.selection = SceneSelectionStyle(primary: [1, 0, 1, 1], width: 2)
    let frame = try gpu.render(scene: scene, camera: OrbitCamera(), selected: selected, options: options, pixelSize: size)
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
    XCTAssertNil(command.error)
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: SIMD4<UInt8>.self), count: size.x * size.y))
  }

  private var corners: [Int] { [0, size.x - 1, size.x * (size.y - 1), size.x * size.y - 1] }

  func testAPictureIsStretchedOverTheFrame() throws {
    let shown = try pixels(picture())
    XCTAssertEqual(corners.map { shown[$0] }, quarters)
    XCTAssertEqual(gpu.backend, "picture")
    XCTAssertEqual(shown[size.y / 4 * size.x + size.x / 4], quarters[0])
  }

  func testTheOutlineLiesOverThePicture() throws {
    let cube = scene.objects[0].id
    let plain = try pixels(picture())
    // Also where nothing else would make the tree that rays meet.
    let outlined = try pixels(picture(), selected: cube)
    let line = outlined.filter { $0 == [255, 0, 255, 255] }.count
    XCTAssertGreaterThan(line, 150, "a line around the cube")
    XCTAssertLessThan(zip(plain, outlined).filter { $0 != $1 }.count, line * 2, "and nothing else changes")
    XCTAssertEqual(corners.map { outlined[$0] }, quarters)
  }

  func testWithoutAPictureTheRendererDrawsItsOwn() throws {
    for mode in [StudioMode.classic, .realtime] {
      let own = try pixels(nil, mode: mode)
      XCTAssertEqual(try pixels(picture(), mode: mode).first, quarters[0])
      XCTAssertEqual(try pixels(nil, mode: mode), own)
      XCTAssertNotEqual(gpu.backend, "picture")
    }
    // Nor is it for the shadings that show how the shapes are.
    XCTAssertEqual(try pixels(picture(), shading: .solid), try pixels(nil, shading: .solid))
  }
}
