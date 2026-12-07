import Metal
import simd
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

@MainActor final class RendererWindowTests: XCTestCase {
  func testPanelsSelectRenameScrubAndUndo() throws {
    let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(gpu.supportsFamily(.metal4) && gpu.supportsRaytracingFromRender, "Needs the Metal 4 scene renderer")
    let document = SceneDocument.shared
    document.replace(with: .starter)
    let app = HeadlessApp(scenes: [RendererApp.scene], screenSize: SIMD2(1600, 1000))
    defer { app.close() }
    RendererDock.space.reset()
    app.launch()
    let window = try XCTUnwrap(app.window(RendererApp.scene.id))
    XCTAssertNotNil(app.settle())
    let view = try XCTUnwrap(window.first(RenderViewport.self))
    XCTAssertGreaterThan(view.getSize().x, 400)
    XCTAssertGreaterThan(view.getSize().y, 400)
    // Project the sphere's center with the same public camera a client would use.
    let state = document.snapshot
    let sphere = try XCTUnwrap(state.scene.objects.first { $0.shape == .sphere })
    let size = view.getSize()
    let clip = OrbitCamera().viewProjection(aspect: size.x / size.y) * SIMD4(sphere.transform.position, 1)
    let local = (SIMD2(clip.x, -clip.y) / clip.w + 1) * size * 0.5
    window.click(at: view.hitPosition + local)
    XCTAssertEqual(document.snapshot.selection, sphere.id)
    let cube = try XCTUnwrap(window.find(ListRow.self, where: { $0.label == "Cube" }).first)
    try cube.tap()
    XCTAssertEqual(document.snapshot.selectedObject?.name, "Cube")
    let row = try XCTUnwrap(window.find(ListRow.self, where: { $0.label == "Sphere" }).first)
    try row.tap()
    XCTAssertEqual(document.snapshot.selectedObject?.name, "Sphere")
    // The Inspector is another panel of the rail: show it and rename there.
    RendererDock.show(kind: "inspector", title: "Inspector")
    XCTAssertNotNil(app.settle())
    let name = try XCTUnwrap(window.find(TextField.self, where: { $0.text == "Sphere" }).first { $0.isShown })
    try name.tap()
    window.press("a", modifiers: .command)
    window.type("Silver")
    window.press(.return)
    XCTAssertEqual(document.snapshot.selectedObject?.name, "Silver")
    let start = document.snapshot
    let x = try XCTUnwrap(window.find(text: "X").first { $0.isShown })
    let from = try XCTUnwrap(x.frame?.center)
    window.drag(from: from, to: from + SIMD2(25, 0), steps: 5)
    XCTAssertNotEqual(document.snapshot.selectedObject?.transform.position, start.selectedObject?.transform.position)
    document.undo()
    XCTAssertEqual(document.snapshot, start)
    // Lights have their own rail panel: select the Sun and scrub its direction.
    RendererDock.show(kind: "lights", title: "Lights")
    XCTAssertNotNil(app.settle())
    try XCTUnwrap(window.find(text: "Sun").first { $0.isShown }).tap()
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(document.snapshot.selectedObject?.name, "Silver", "Selecting a light keeps the object selection")
    let panel = try XCTUnwrap(window.find(text: "Ray-traced shadows").first?.frame?.center)
    for _ in 0..<20 where window.find(text: "Direction toward light").first?.isShown != true {
      window.scroll(by: SIMD2(0, -120), at: panel)
    }
    let label = try XCTUnwrap(window.find(text: "Direction toward light").first?.frame)
    let lightX = try XCTUnwrap(window.find(text: "X").first { ($0.frame?.center.y ?? 0) > label.center.y && $0.isShown })
    let lightStart = try XCTUnwrap(lightX.frame?.center)
    window.drag(from: lightStart, to: lightStart + SIMD2(40, 0), steps: 5)
    XCTAssertNotEqual(document.snapshot.scene.lightDirection, start.scene.lightDirection)
    document.undo()
    XCTAssertEqual(document.snapshot.scene.lightDirection, start.scene.lightDirection)
    XCTAssertNotNil(app.settle())
  }
}
