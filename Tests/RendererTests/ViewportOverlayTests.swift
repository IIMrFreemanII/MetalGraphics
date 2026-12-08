import Foundation
import Metal
import simd
import MetalGraphicsLib
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import Renderer
import XCTest

/// The viewport's glass overlays: shading, view gizmo, stats and toggles.
@MainActor final class ViewportOverlayTests: XCTestCase {
  private var app: HeadlessApp!
  private var window: HeadlessWindow!
  private let id = "overlay-viewport"

  override func setUpWithError() throws {
    let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(gpu.supportsFamily(.metal4) && gpu.supportsRaytracingFromRender, "Needs the Metal 4 scene renderer")
    SceneDocument.shared.replace(with: .starter)
    RendererTools.shared.setTool(.select)
    let id = self.id
    let scene = RetainedScene("Viewport", id: "overlay-test", defaultSize: CGSize(width: 900, height: 620)) { _ in
      ViewportPanel(automationID: id)
    }
    app = HeadlessApp(scenes: [scene], screenSize: SIMD2(1200, 800))
    app.launch()
    window = try XCTUnwrap(app.window("overlay-test"))
    XCTAssertNotNil(app.settle())
  }

  override func tearDown() {
    app?.close()
    RendererTools.shared.setTool(.move)
  }

  private var view: RenderViewport { window.first(RenderViewport.self)! }
  private var camera: OrbitCamera { RendererCameras.shared.camera(id: id)! }

  /// A coarse fingerprint of the rendered viewport's middle, away from the overlays.
  private func samples(columns: Int = 16, rows: Int = 12) -> [SIMD4<UInt8>] {
    let origin = view.hitPosition, size = view.getSize()
    var result: [SIMD4<UInt8>] = []
    for row in 0..<rows {
      for column in 0..<columns {
        let point = origin + size * SIMD2(0.2 + 0.5 * (Float(column) + 0.5) / Float(columns),
                                          0.15 + 0.7 * (Float(row) + 0.5) / Float(rows))
        result.append(window.pixel(at: point))
      }
    }
    return result
  }

  private func differs(_ a: [SIMD4<UInt8>], _ b: [SIMD4<UInt8>]) -> Int {
    zip(a, b).filter { $0.0 != $0.1 }.count
  }

  private func perform(_ command: String, _ arguments: AutomationValue) async throws {
    _ = try await RendererCameras.shared.perform(command, arguments: arguments)
    XCTAssertNotNil(app.settle())
  }

  func testEachShadingModeChangesThePixels() async throws {
    let lit = samples()
    var seen: [[SIMD4<UInt8>]] = [lit]
    for mode in ["unlit", "normals", "wireframe", "clay"] {
      try await perform("setShading", ["shading": .string(mode)])
      let pixels = samples()
      XCTAssertGreaterThan(differs(pixels, lit), 10, mode)
      seen.append(pixels)
    }
    try await perform("setShading", ["shading": "lit"])
    XCTAssertEqual(differs(samples(), lit), 0, "back to lit")
  }

  func testShadingMenuAndOptionKeys() throws {
    XCTAssertTrue(window.shows("Lit"))
    let lit = samples()
    try window.tap("Lit")
    XCTAssertNotNil(app.settle())
    for item in ["Unlit", "Normals", "Wireframe", "Clay"] { XCTAssertTrue(window.shows(item), item) }
    try window.tap("Normals")
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.shows("Normals"))
    XCTAssertGreaterThan(differs(samples(), lit), 10)
    // ⌥1 returns to Lit, with the viewport focused.
    window.click(at: view.hitPosition + view.getSize() * 0.5)
    window.press("1", modifiers: .option)
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.shows("Lit"))
    window.press("5", modifiers: .option)
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.shows("Clay"))
  }

  func testGizmoYSnapsToTopViewAndTheCentreTogglesOrtho() throws {
    let gizmo = try XCTUnwrap(window.all(ViewGizmo.self).first)
    XCTAssertEqual(gizmo.getSize(), SIMD2(72, 92))
    XCTAssertEqual(camera.projection, .perspective)
    // The centre disc switches to orthographic and back.
    window.click(at: gizmo.position + ViewGizmo.centerPoint)
    XCTAssertEqual(camera.projection, .orthographic)
    window.click(at: gizmo.position + ViewGizmo.centerPoint)
    XCTAssertEqual(camera.projection, .perspective)
    // The +Y end turns the camera to look down, over 0.3 s.
    window.click(at: gizmo.position + gizmo.localPoint(of: .positiveY))
    app.advance(0.1)
    XCTAssertLessThan(camera.pitch, .pi / 2 - 0.05, "still turning")
    app.advance(0.5)
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(camera.pitch, .pi / 2, accuracy: 1e-3)
    XCTAssertEqual(gizmo.camera.projection, .perspective)
    window.click(at: gizmo.position + ViewGizmo.centerPoint)
    XCTAssertEqual(camera.projection, .orthographic)
    XCTAssertEqual(gizmo.camera.projection, .orthographic)
    XCTAssertNotNil(app.settle())
    XCTAssertTrue(window.isIdle, "no clock once the turn is over")
  }

  func testGizmoNegativeEndTurnsByTheShorterYawPath() throws {
    let gizmo = try XCTUnwrap(window.all(ViewGizmo.self).first)
    window.click(at: gizmo.position + gizmo.localPoint(of: .negativeZ))
    app.advance(0.6)
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(abs(camera.yaw), .pi, accuracy: 1e-3)
    XCTAssertEqual(camera.pitch, 0, accuracy: 1e-3)
  }

  func testGridToggleChangesThePixels() throws {
    let before = samples(columns: 32, rows: 24)
    try window.tap("Grid")
    XCTAssertNotNil(app.settle())
    XCTAssertGreaterThan(differs(samples(columns: 32, rows: 24), before), 5)
    XCTAssertEqual(RendererCameras.shared.options(id: id)?.grid, false)
    try window.tap("Grid")
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(differs(samples(columns: 32, rows: 24), before), 0)
  }

  func testShadowsChipIsAnUndoableSceneEdit() throws {
    let document = SceneDocument.shared
    let on = document.snapshot.scene.shadowsEnabled
    try window.tap("Shadows")
    XCTAssertEqual(document.snapshot.scene.shadowsEnabled, !on)
    document.undo()
    XCTAssertEqual(document.snapshot.scene.shadowsEnabled, on)
  }

  func testGPUStatsAppearWithTheCounts() throws {
    let scene = SceneDocument.shared.snapshot.scene
    let expected = "\(scene.objects.count) objects · \(scene.lights.count) light"
    for _ in 0..<30 where !window.all(Text.self).contains(where: { $0.text.hasPrefix("GPU ") && $0.text.contains(" ms") }) {
      app.step(frames: 2)
    }
    let stats = window.all(Text.self).first { $0.text.hasPrefix("GPU ") }
    XCTAssertTrue(stats?.text.contains(" ms") == true, stats?.text ?? "no stats")
    XCTAssertTrue(stats?.text.contains(expected) == true, stats?.text ?? "no stats")
  }

  func testOverlaysFadeWhileTheCameraMoves() throws {
    let start = view.hitPosition + view.getSize() * SIMD2(0.5, 0.5)
    window.mouseDown(at: start)
    window.mouseDrag(to: start + SIMD2(40, 5))
    app.advance(0.3)
    XCTAssertTrue(view.isNavigating)
    let fading = window.all(EffectElement.self).filter { abs($0.opacity - 0.3) < 0.05 }
    XCTAssertGreaterThanOrEqual(fading.count, 4)
    window.mouseUp(at: start + SIMD2(40, 5))
    app.advance(0.3)
    XCTAssertFalse(view.isNavigating)
    XCTAssertTrue(window.all(EffectElement.self).filter { abs($0.opacity - 0.3) < 0.05 }.isEmpty)
  }

  func testOverlaysLetClicksThroughOutsideTheirFrames() throws {
    let document = SceneDocument.shared
    document.select(nil)
    let sphere = try XCTUnwrap(document.snapshot.scene.objects.first { $0.shape == .sphere })
    let size = view.getSize()
    let clip = camera.viewProjection(aspect: size.x / size.y) * SIMD4(sphere.transform.position, 1)
    let local = (SIMD2(clip.x, -clip.y) / clip.w + 1) * size * 0.5
    window.click(at: view.hitPosition + local)
    XCTAssertEqual(document.snapshot.selection, sphere.id)
  }

  func testOptionsArePersistedInThePanelStorage() throws {
    nonisolated(unsafe) let storage = UISceneStorage()
    let scene = RetainedScene("Persist", id: "persist-test", defaultSize: CGSize(width: 600, height: 400)) { _ in
      ViewportPanel(automationID: "persist-viewport", storage: storage)
    }
    let other = HeadlessApp(scenes: [scene])
    defer { other.close() }
    other.launch()
    _ = other.settle()
    _ = try XCTUnwrap(RendererCameras.shared.options(id: "persist-viewport"))
    let panel = try XCTUnwrap(other.window("persist-test")?.first(ViewportPanel.self))
    var options = panel.options
    options.shading = .clay
    options.grid = false
    panel.setOptions(options)
    XCTAssertTrue(storage.encoded.contains(options.rawValue), storage.encoded)
    XCTAssertEqual(RendererCameras.shared.options(id: "persist-viewport"), options)
  }
}
