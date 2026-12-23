import AppKit
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import MetalGraphicsAutomation
import XCTest

/// A wrapper that takes presses of its own around an icon button (a `.contextMenu`'s right click,
/// an `.onHover`) is named by the button's label: the audit finds nothing unlabeled, and a click
/// by the label goes to the button (the innermost match).
@MainActor
final class WrapperLabelTests: XCTestCase {
  private func scene() -> RetainedScene {
    RetainedScene("Wrappers", id: "wrappers", defaultSize: CGSize(width: 240, height: 120)) { _ in
      HStack(spacing: 12) {
        Button(action: {}) { Image(icon: .xmark).frame(width: 30, height: 30) }
          .buttonStyle(.plain)
          .accessibilityLabel("Close")
          .contextMenu { MenuItem("Close All") {} }
        Button(action: {}) { Image(icon: .plus).frame(width: 30, height: 30) }
          .buttonStyle(.plain)
          .help("Add a tab")
          .onHover { _, _ in }
      }
    }
  }

  func testAWrapperAroundAnIconButtonTakesItsLabel() async throws {
    let app = HeadlessApp(scenes: [self.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    let audit = try await backend.execute(["op": "audit", "kinds": ["unlabeled"]])
    XCTAssertEqual(audit["total"], 0, "\(audit)")
    // The wrapper and the button in it share the label; a click by it goes to the innermost.
    for label in ["Close", "Add a tab"] {
      let found = try await backend.execute(["op": "inspect", "label": .string(label)])
      XCTAssertTrue(found["elements"].array?.contains { $0["type"].string == "HittableView" } == true, "\(label): \(found)")
      // Resolves to one element: an ambiguous label would throw.
      _ = try await backend.execute(["op": "act", "action": "click", "label": .string(label)])
    }
  }

  /// A menu with a label of its own shows what is chosen in it: that text is not another name for it,
  /// or it would stand in the way of whatever else is called so.
  func testALabelledMenuDoesNotGoByTheTextOnItsFace() async throws {
    final class Count: @unchecked Sendable { var value = 0 }
    let opened = Count()
    let scene = RetainedScene("Rigs", id: "rigs", defaultSize: CGSize(width: 300, height: 200)) { _ in
      VStack {
        Button(action: {}) { Image(icon: .figure); Text("Crowd") }.accessibilityLabel("Rig").contextMenu { MenuItem("Fox") {} }
        Button("Crowd") { opened.value += 1 }
      }
    }
    let app = HeadlessApp(scenes: [scene], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Crowd"])
    XCTAssertEqual(opened.value, 1)
    let menu = try await backend.execute(["op": "inspect", "label": "Rig"])
    XCTAssertTrue(menu["elements"].array?.contains { $0["type"].string == "Button" } == true, "\(menu)")
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Rig"])
    // What it shows can still be read, as text.
    let shown = try await backend.execute(["op": "inspect", "label": "Crowd"])
    XCTAssertEqual(shown["elements"].array?.filter { $0["type"].string == "Text" }.count, 2, "\(shown)")
  }
}
