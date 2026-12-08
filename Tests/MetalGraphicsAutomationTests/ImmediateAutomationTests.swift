import AppKit
@testable import ImmediateUI
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import MetalGraphicsAutomation
import XCTest

private final class Counter: @unchecked Sendable {
  var clicks = 0
  func scene() -> AppScene {
    AppScene("Immediate", id: "immediate", defaultSize: CGSize(width: 320, height: 240), mode: .onDemand) { [self] ui in
      ui.vstack(.padding(16).spacing(8)) {
        if ui.button("Count") { self.clicks += 1 }
        ui.text("Clicks: \(self.clicks)")
      }
    }
  }
}

/// MCP on an immediate-mode window: inspect, act by label, assert, capture and `changes` read its
/// item list instead of an element tree.
@MainActor final class ImmediateAutomationTests: XCTestCase {
  func testInspectActAndAssertByLabel() async throws {
    let counter = Counter()
    let app = HeadlessApp(scenes: [counter.scene()])
    defer { app.close() }
    app.launch()
    let backend = HeadlessAutomation(app: app)

    let inspected = try await backend.execute(["op": "inspect", "label": "Count"])
    let elements = inspected["elements"].array ?? []
    XCTAssertEqual(elements.count, 1)
    XCTAssertEqual(elements.first?["type"], "Button")
    XCTAssertEqual(elements.first?["actions"], ["click", "drag"])

    _ = try await backend.execute(["op": "act", "action": "click", "label": "Count"])
    XCTAssertEqual(counter.clicks, 1)
    app.step(frames: 2, 1.0 / 60)
    let asserted = try await backend.execute(["op": "assert", "label": "Clicks: 1", "expected": ["type": "Text", "visible": true]])
    XCTAssertEqual(asserted["passed"], true)

    let capture = try await backend.execute(["op": "capture", "label": "Count"])
    XCTAssertNotNil(capture["png"].string ?? capture["image"].string ?? capture["data"].string, "a crop of the button")
  }

  func testUnknownLabelIsNotFound() async throws {
    let app = HeadlessApp(scenes: [Counter().scene()])
    defer { app.close() }
    app.launch()
    let backend = HeadlessAutomation(app: app)
    do {
      _ = try await backend.execute(["op": "act", "action": "click", "label": "Nope"])
      XCTFail("expected element_not_found")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "element_not_found")
    }
  }
}
