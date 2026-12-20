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
}
