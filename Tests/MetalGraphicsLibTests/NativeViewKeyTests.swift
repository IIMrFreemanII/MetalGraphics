import AppKit
import SwiftUI
import XCTest
@testable import MetalGraphicsCore

/// Keys in a native view's own field: what it leaves unhandled goes on to the window, as it would
/// outside a MetalGraphics window. Its own file: SwiftUI's names would clash with the library's.
@MainActor
final class NativeViewKeyTests: XCTestCase {
  final class Fired { var cancel = false }

  private struct Pane: View {
    let fired: Fired
    @State var text = ""
    var body: some View {
      VStack {
        TextField("Name", text: $text)
        Button("Cancel") { fired.cancel = true }.keyboardShortcut(.cancelAction)
      }
      .frame(width: 200, height: 100)
    }
  }

  /// Escape in a SwiftUI field inside a native view: the field editor's `cancelOperation:` comes up
  /// through the `MetalWindowView`, which passes it on (not to the tree), and the window fires the
  /// pane's `.cancelAction` button.
  func testEscapeInANativeFieldReachesTheWindowsCancelButton() async throws {
    let fired = Fired()
    let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 400, height: 300), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = MetalWindowView(handle: WindowHandle(name: "keys"))
    view.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    window.contentView = view
    let pane = NSHostingView(rootView: Pane(fired: fired))
    pane.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
    let host = NativeViewHost(pane)
    _ = host.request(NativeViewPlacement(frame: pane.frame, clip: pane.frame, opacity: 1))
    host.apply(in: view)
    window.orderFrontRegardless()
    window.makeKey()
    try await Task.sleep(nanoseconds: 300_000_000)
    func field(_ v: NSView) -> NSView? {
      if v is NSTextField { return v }
      return v.subviews.lazy.compactMap(field).first
    }
    let text = try XCTUnwrap(field(pane))
    XCTAssertTrue(window.makeFirstResponder(text))
    var events: [InputEvent] = []
    view.handle.takeEvents(into: &events)
    events.removeAll()

    let escape = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    window.sendEvent(escape)
    try await Task.sleep(nanoseconds: 200_000_000)
    XCTAssertTrue(fired.cancel, "the window's Escape key equivalent fires the pane's cancel button")
    view.handle.takeEvents(into: &events)
    XCTAssertFalse(events.contains { if case .keyDown = $0 { true } else { false } }, "the tree gets none of it")
  }
}
