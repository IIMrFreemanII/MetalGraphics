import AppKit
@testable import ImmediateUI
@testable import MetalGraphicsCore
import XCTest

/// `ui.nativeView` places its host's view as the retained `NativeView` does: where layout puts
/// it, cut to the clip around it, hidden on a frame that does not draw it.
@MainActor
final class ImmediateNativeViewTests: XCTestCase {
  private final class Shown: @unchecked Sendable { var native = true }
  private final class Field: @unchecked Sendable { var id: UInt64 = 0; var take = true }

  private static func host(_ label: String = "Native") -> NativeViewHost {
    NativeViewHost(label: label, idealSize: CGSize(width: 120, height: 80)) { NSView() }
  }

  func testItGoesWhereLayoutPutsIt() throws {
    let host = Self.host()
    let harness = ImmediateHarness { ui in
      ui.vstack(.spacing(0).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)) {
        ui.rect(.accent, .frame(width: 10, height: 20))
        ui.nativeView(host, .frame(width: 100, height: 50))
      }
    }
    _ = harness
    let placement = try XCTUnwrap(host.placement)
    XCTAssertEqual(placement.frame, CGRect(x: 0, y: 20, width: 100, height: 50))
    XCTAssertEqual(placement.clip, placement.frame)
    XCTAssertEqual(placement.opacity, 1)
  }

  func testWithNoSizeItTakesTheHostsIdealSize() throws {
    let host = Self.host()
    let harness = ImmediateHarness { ui in
      ui.vstack(.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)) { ui.nativeView(host) }
    }
    _ = harness
    let placement = try XCTUnwrap(host.placement)
    XCTAssertEqual(placement.frame.size, CGSize(width: 120, height: 80))
  }

  func testAScrollCutsItAndHidesItOnceScrolledOut() throws {
    let host = Self.host()
    let harness = ImmediateHarness(size: float2(200, 300)) { ui in
      ui.vstack(.spacing(0).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)) {
        ui.scroll("list", .frame(width: 200, height: 150)) {
          ui.vstack(.spacing(0)) {
            ui.rect(.accent, .frame(width: 200, height: 100))
            ui.nativeView(host, .frame(width: 200, height: 100))
            ui.rect(.accent, .frame(width: 200, height: 400))
          }
        }
      }
    }
    let first = try XCTUnwrap(host.placement)
    XCTAssertEqual(first.frame.minY, 100, accuracy: 0.5)
    XCTAssertEqual(first.clip.height, 50, accuracy: 0.5)

    harness.scroll(by: float2(0, -120), at: float2(100, 75))
    harness.step(frames: 30)
    let scrolled = try XCTUnwrap(host.placement)
    XCTAssertEqual(scrolled.frame.minY, -20, accuracy: 0.5)
    XCTAssertEqual(scrolled.clip.minY, 0, accuracy: 0.5)
    XCTAssertEqual(scrolled.clip.height, 80, accuracy: 0.5)

    harness.scroll(by: float2(0, -200), at: float2(100, 75))
    harness.step(frames: 30)
    XCTAssertNil(host.placement)
  }

  func testNotRecordedItIsHidden() throws {
    let host = Self.host()
    let shown = Shown()
    let harness = ImmediateHarness(mode: .continuous) { ui in
      if shown.native { ui.nativeView(host, .frame(width: 100, height: 50)) } else { ui.text("Gone") }
    }
    XCTAssertNotNil(host.placement)
    shown.native = false
    harness.step()
    XCTAssertNil(host.placement)
  }

  func testAutomationFindsItByTheHostsLabel() throws {
    let host = Self.host("Docs")
    let harness = ImmediateHarness { ui in ui.nativeView(host, .frame(width: 100, height: 50)) }
    XCTAssertNotNil(harness.context.node(labelled: "Docs"))
  }

  /// Another view in the window took the keyboard: no widget keeps focus.
  func testLosingFirstResponderDropsTheFocus() throws {
    let field = Field()
    let harness = ImmediateHarness(mode: .continuous) { ui in
      field.id = ui.widgetID("field")
      _ = ui.focusable(field.id, take: field.take)
      field.take = false
    }
    harness.step()
    XCTAssertEqual(harness.context.focusID, field.id)
    harness.input.apply(.resignFirstResponder)
    harness.step()
    XCTAssertEqual(harness.context.focusID, 0)
  }
}
