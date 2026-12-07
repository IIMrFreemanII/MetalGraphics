import Foundation
import ImageIO
import Metal
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import Renderer
import XCTest

final class AgentScenePreviewTests: XCTestCase {
  func testCapturedCameraAndInvalidCameraFallback() {
    let camera = AgentScenePreview.camera(from: ["target": [1, 2, 3], "distance": 9, "yaw": 0.2, "pitch": 0.3])
    XCTAssertEqual(camera.target, [1, 2, 3])
    XCTAssertEqual(camera.distance, 9)
    XCTAssertEqual(camera.yaw, 0.2)
    XCTAssertEqual(AgentScenePreview.camera(from: .null), OrbitCamera())
    XCTAssertEqual(AgentScenePreview.camera(from: ["distance": .number(.infinity)]), OrbitCamera())
  }

  func testPreviewIsARealPNGAndChangesWithTheScene() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let before = try await AgentScenePreview.render(.starter, .null)
    var scene = RenderScene.starter
    scene.objects.removeAll()
    let after = try await AgentScenePreview.render(scene, .null)
    XCTAssertNotEqual(before, after)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(before as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, AgentScenePreview.size.x)
    XCTAssertEqual(image.height, AgentScenePreview.size.y)
  }
}
