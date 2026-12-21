import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MetalGraphicsCore

/// Edit ▸ Delete (`delete:`) on a retained view: what an app's own Edit menu sends reaches the
/// focused element, as Cut, Copy and Paste do.
@MainActor
final class EditMenuDeleteTests: XCTestCase {
  private func events(_ view: MetalWindowView) -> [InputEvent] {
    var events: [InputEvent] = []
    view.handle.takeEvents(into: &events)
    return events
  }

  /// Nothing typing: the focused element (a node graph's selection) gets a whole Delete key.
  func testDeleteSendsTheDeleteKey() {
    let view = MetalWindowView(handle: WindowHandle(name: "delete"))
    _ = self.events(view)
    XCTAssertTrue(view.responds(to: Selector(("delete:"))), "the menu item finds the view in the responder chain")
    view.delete(nil)
    let keys = self.events(view).compactMap { event -> (Bool, UInt16, NSEvent.ModifierFlags)? in
      switch event {
      case .keyDown(let key): (true, key.keyCode, key.modifiers)
      case .keyUp(let key): (false, key.keyCode, key.modifiers)
      default: nil
      }
    }
    XCTAssertEqual(keys.map(\.0), [true, false], "a press and its release")
    XCTAssertEqual(keys.map(\.1), [UInt16(kVK_Delete), UInt16(kVK_Delete)])
    XCTAssertTrue(keys.allSatisfy { $0.2.intersection([.command, .shift, .option, .control]).isEmpty }, "with no modifiers")
  }

  /// Focused text deletes its selection, as AppKit's text does, and with none selected nothing.
  func testDeleteInTextDeletesTheSelectionOnly() {
    let view = MetalWindowView(handle: WindowHandle(name: "delete-text"))
    var snapshot = TextInputSnapshot()
    snapshot.isActive = true
    snapshot.text = "hello"
    snapshot.length = 5
    snapshot.selection = NSRange(location: 5, length: 0)
    view.textInputChanged(snapshot)
    _ = self.events(view)
    view.delete(nil)
    XCTAssertTrue(self.events(view).isEmpty, "a caret alone: Delete does nothing")

    snapshot.selection = NSRange(location: 1, length: 3)
    view.textInputChanged(snapshot)
    view.delete(nil)
    let actions = self.events(view).flatMap { event -> [TextInputAction] in
      if case .textInput(let actions, _, _) = event { return actions }
      return []
    }
    XCTAssertEqual(actions, [.command("deleteBackward:")], "the selection goes as the input method's delete")
  }
}
