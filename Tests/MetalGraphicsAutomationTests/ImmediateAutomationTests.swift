import AppKit
@testable import ImmediateUI
import ImmediateBridge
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

private final class RegionFixture: @unchecked Sendable {
  var clicks = 0
  var frames = 0
  func scene() -> RetainedScene {
    RetainedScene("Region", id: "region", defaultSize: CGSize(width: 360, height: 240)) { [self] _ in
      VStack(alignment: .leading, spacing: 8) {
        Text("Retained above")
        ImmediateRegion { ui in
          self.frames += 1
          ui.hstack(.padding(8).spacing(8)) {
            if ui.button("Count") { self.clicks += 1 }
            ui.text("Clicks: \(self.clicks)")
          }
        }
        .frame(height: 60)
        Text("Retained below")
      }
      .padding(12)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }
}

/// A translucent immediate window with a button in its title bar's row.
private final class TitleBarFixture: @unchecked Sendable {
  var shares = 0
  func scene() -> AppScene {
    AppScene("Bar", id: "bar", defaultSize: CGSize(width: 320, height: 240), chrome: .translucent, mode: .onDemand) { [self] ui in
      ui.vstack(.fill()) {
        ui.hstack(.padding(4).fill(.horizontal)) {
          ui.spacer()
          if ui.button("Share") { self.shares += 1 }
        }
        ui.text("Body")
        ui.spacer()
      }
    }
  }
}

/// Immediate rows that each hold a "Delete".
private final class ImmediateRows: @unchecked Sendable {
  var deleted: [String] = []
  func scene() -> AppScene {
    AppScene("Rows", id: "rows", defaultSize: CGSize(width: 320, height: 240), mode: .onDemand) { [self] ui in
      ui.vstack(.padding(16).spacing(8)) {
        for (index, name) in ["Milk", "Eggs"].enumerated() {
          ui.id(index: index) {
            ui.listRow("\(name)") {
              if ui.button("Delete") { self.deleted.append(name) }
            }
          }
        }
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

  func testWithinPicksTheButtonInTheRowSoNamed() async throws {
    let rows = ImmediateRows()
    let app = HeadlessApp(scenes: [rows.scene()])
    defer { app.close() }
    app.launch()
    let backend = HeadlessAutomation(app: app)
    let all = try await backend.execute(["op": "inspect", "label": "Delete"])
    XCTAssertEqual(all["total"], 2)
    let eggs = try await backend.execute(["op": "inspect", "label": "Delete", "within": "Eggs"])
    XCTAssertEqual(eggs["total"], 1)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Delete", "within": "Eggs"])
    XCTAssertEqual(rows.deleted, ["Eggs"])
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

  func testARegionInARetainedWindowIsDrivenByLabelAndIdles() async throws {
    let fixture = RegionFixture()
    let app = HeadlessApp(scenes: [fixture.scene()])
    defer { app.close() }
    app.launch()
    app.step(frames: 3, 1.0 / 60)
    let backend = HeadlessAutomation(app: app)
    let found = try await backend.execute(["op": "inspect", "label": "Count"])
    XCTAssertEqual(found["elements"].array?.first?["type"], "Button")
    // The region's items sit inside the window, below the retained text.
    let bounds = found["elements"].array?.first?["bounds"]
    XCTAssertGreaterThan(bounds?["y"].number ?? 0, 20)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Count"])
    app.step(frames: 2, 1.0 / 60)
    XCTAssertEqual(fixture.clicks, 1)
    let asserted = try await backend.execute(["op": "assert", "label": "Clicks: 1", "expected": ["visible": true]])
    XCTAssertEqual(asserted["passed"], true)
    // Left alone, the region runs no frames.
    app.step(frames: 5, 1.0 / 60)
    let frames = fixture.frames
    app.step(frames: 30, 1.0 / 60)
    XCTAssertEqual(fixture.frames, frames, "an idle region runs no frames")
    XCTAssertTrue(app.isIdle)
  }

  /// A translucent immediate window drags from its title bar's empty parts, not from a control
  /// in the bar nor from below it.
  func testATranslucentWindowDragsFromItsTitleBarsEmptyParts() async throws {
    let fixture = TitleBarFixture()
    let app = HeadlessApp(scenes: [fixture.scene()])
    defer { app.close() }
    app.launch()
    app.step(frames: 3, 1.0 / 60)
    let window = try XCTUnwrap(app.window("bar"))
    let found = try await HeadlessAutomation(app: app).execute(["op": "inspect", "label": "Share"])
    let bounds = try XCTUnwrap(found["elements"].array?.first?["bounds"])
    let share = float2(Float(bounds["x"].number ?? 0) + Float(bounds["width"].number ?? 0) / 2,
                       Float(bounds["y"].number ?? 0) + Float(bounds["height"].number ?? 0) / 2)
    XCTAssertLessThan(share.y, TitleBarInsets.standard.top, "the button sits in the title bar's row")

    XCTAssertTrue(window.isTitleBarDragRegion(float2(160, 12)), "the empty middle of the bar")
    XCTAssertFalse(window.isTitleBarDragRegion(share), "a control is not a drag region")
    XCTAssertFalse(window.isTitleBarDragRegion(float2(160, TitleBarInsets.standard.top + 20)), "below the bar")

    window.click(at: float2(160, 12))
    XCTAssertEqual(window.titleBarPresses, 1, "a press on the empty bar drags the window")
    window.click(at: share)
    XCTAssertEqual(window.titleBarPresses, 1)
    app.step(frames: 2, 1.0 / 60)
    XCTAssertEqual(fixture.shares, 1, "the button still takes its press")

    // Without a title bar over the content (full screen), nothing drags.
    window.setTitleBar(.zero)
    app.step(frames: 3, 1.0 / 60)
    XCTAssertFalse(window.isTitleBarDragRegion(float2(160, 12)))
  }
}
