import Metal
import MetalGraphicsRendering
import XCTest

final class SceneShaderLibraryTests: XCTestCase {
  private var sceneSource: String {
    get throws {
      let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      return try String(contentsOf: root.appendingPathComponent("Sources/MetalGraphicsRendering/Shaders/Scene.metal"), encoding: .utf8)
    }
  }

  override func tearDown() {
    SceneShaderLibrary.shared.reset()
    super.tearDown()
  }

  func testLoadRealSourceNotifiesAndRendersThenResets() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let library = SceneShaderLibrary.shared
    let before = library.generation
    let notified = LockedCounter()
    let observer = library.addObserver { notified.increment() }
    defer { library.removeObserver(observer) }

    try library.load(source: try sceneSource, device: device)
    XCTAssertEqual(library.generation, before + 1)
    XCTAssertEqual(notified.value, 1)

    // A renderer picks the override up on its next frame.
    let gpu = try SceneGPU(device: device)
    let frame = try gpu.render(scene: .starter, camera: OrbitCamera(), selected: nil, pixelSize: [64, 48])
    XCTAssertEqual(frame.texture.width, 64)

    library.reset()
    XCTAssertEqual(library.generation, before + 2)
    XCTAssertEqual(notified.value, 2)
    _ = try gpu.render(scene: .starter, camera: OrbitCamera(), selected: nil, pixelSize: [64, 48])
  }

  func testBrokenSourceThrowsAndChangesNothing() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let library = SceneShaderLibrary.shared
    let before = library.generation
    XCTAssertThrowsError(try library.load(source: "this is not metal", device: device)) { error in
      let failure = error as? SceneShaderError
      XCTAssertNotNil(failure)
      XCTAssertFalse(failure?.message.isEmpty ?? true)
    }
    XCTAssertEqual(library.generation, before)
    // Valid Metal without the required entry points is also rejected.
    let source = "#include <metal_stdlib>\nusing namespace metal;\nkernel void other(uint i [[thread_position_in_grid]]) {}\n"
    XCTAssertThrowsError(try library.load(source: source, device: device)) { error in
      XCTAssertTrue(error is SceneShaderError)
    }
    XCTAssertEqual(library.generation, before)
  }
}

private final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func increment() { lock.withLock { count += 1 } }
  var value: Int { lock.withLock { count } }
}
