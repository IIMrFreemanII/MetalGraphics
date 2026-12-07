import Metal
import MetalGraphicsLib
import MetalGraphicsRendering
import simd
@testable import Renderer
import XCTest

@MainActor
final class TransformGizmoWindowTests: XCTestCase {
  func testDragEachToolAndUndoInOneStep() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let document = SceneDocument.shared
    document.replace(with: .starter)
    let app = HeadlessApp(scenes: [RendererApp.scene])
    defer { app.close() }
    RendererDock.space.reset()
    app.launch()
    let window = try XCTUnwrap(app.window(RendererApp.scene.id))
    XCTAssertNotNil(app.settle())
    let view = try XCTUnwrap(window.first(RenderViewport.self))

    for tool in [TransformTool.move, .rotate, .scale] {
      try XCTUnwrap(window.find(text: tool.rawValue.capitalized).first).tap()
      let before = document.snapshot
      let object = try XCTUnwrap(before.selectedObject)
      let gizmo = try XCTUnwrap(TransformGizmo(tool: tool, transform: object.transform,
                                               camera: OrbitCamera(), viewportSize: view.getSize()))
      let path = try XCTUnwrap(gizmo.paths.first { $0.axis == .x })
      // The selectable Y handle should actually be visible above the scene at that point.
      let green = try XCTUnwrap(gizmo.paths.first { $0.axis == .y })
      let handlePoint: SIMD2<Float>
      if tool == .rotate {
        handlePoint = try XCTUnwrap(green.points.first { point in
          gizmo.hitTest(point) == .y && gizmo.hitTest(point + [4, 0]) == .y
        })
      } else {
        handlePoint = (try XCTUnwrap(green.points.first) + XCTUnwrap(green.points.last)) / 2
      }
      let pixel = window.pixel(at: view.hitPosition + handlePoint)
      XCTAssertGreaterThan(Int(pixel.y) - max(Int(pixel.x), Int(pixel.z)), 30, "Visible Y handle in \(tool)")
      let start: SIMD2<Float>, end: SIMD2<Float>
      if tool == .rotate {
        let i = try XCTUnwrap(path.points.indices.first { gizmo.hitTest(path.points[$0]) == .x })
        start = path.points[i]
        end = path.points[(i + path.points.count / 5) % path.points.count]
      } else {
        start = try XCTUnwrap(path.points.last)
        end = start + 28 * simd_normalize(start - (try XCTUnwrap(path.points.first)))
      }
      XCTAssertEqual(gizmo.hitTest(start), .x)
      // A click on the handle alone must keep selection and leave the document clean.
      window.click(at: view.hitPosition + start)
      XCTAssertEqual(document.snapshot, before)
      XCTAssertFalse(document.isEdited)
      window.drag(from: view.hitPosition + start, to: view.hitPosition + end, steps: 6)
      let after = document.snapshot
      let transformed = try XCTUnwrap(after.selectedObject).transform
      XCTAssertEqual(after.selection, object.id)
      XCTAssertNotEqual(transformed, object.transform)
      switch tool {
      case .move:
        XCTAssertGreaterThan(transformed.position.x, object.transform.position.x)
        XCTAssertEqual(transformed.position.y, object.transform.position.y)
        XCTAssertEqual(transformed.position.z, object.transform.position.z)
      case .rotate:
        XCTAssertNotEqual(transformed.rotation, object.transform.rotation)
        XCTAssertEqual(transformed.position, object.transform.position)
        XCTAssertEqual(transformed.scale, object.transform.scale)
      case .scale:
        XCTAssertGreaterThan(transformed.scale.x, object.transform.scale.x)
        XCTAssertEqual(transformed.scale.y, object.transform.scale.y)
        XCTAssertEqual(transformed.scale.z, object.transform.scale.z)
      }
      document.undo()
      XCTAssertEqual(document.snapshot, before)
      XCTAssertFalse(document.isEdited)
      document.redo()
      XCTAssertEqual(document.snapshot, after)
      document.undo()
      XCTAssertNotNil(app.settle())
    }

    // Another panel can change selection while this viewport still owns the pointer.
    try XCTUnwrap(window.find(text: "Move").first).tap()
    let object = try XCTUnwrap(document.snapshot.selectedObject)
    let sphere = try XCTUnwrap(document.snapshot.scene.objects.first { $0.shape == .sphere })
    let gizmo = try XCTUnwrap(TransformGizmo(tool: .move, transform: object.transform,
                                             camera: OrbitCamera(), viewportSize: view.getSize()))
    let axis = try XCTUnwrap(gizmo.paths.first { $0.axis == .x })
    let tip = view.hitPosition + (try XCTUnwrap(axis.points.last))
    window.mouseDown(at: tip)
    document.select(sphere.id)
    window.mouseDrag(to: tip + [40, 0])
    window.mouseUp(at: tip + [40, 0])
    XCTAssertEqual(document.snapshot.selectedObject, sphere)
    XCTAssertFalse(document.isEdited)
  }
}
