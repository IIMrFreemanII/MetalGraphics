import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

@MainActor
final class ImmediateTextFieldTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var name = ""
    var other = "x"
    var changes = 0
  }

  private func harness(_ model: Model) -> ImmediateHarness {
    ImmediateHarness(size: float2(320, 160)) { ui in
      ui.vstack(.padding(16).spacing(8).frame(width: 320, alignment: .topLeading)) {
        if ui.textField("Name", text: &model.name, prompt: "Your name") { model.changes += 1 }
        ui.textField("Other", text: &model.other)
        _ = ui.button("Done")
      }
    }
  }

  private func press(_ h: ImmediateHarness, _ key: KeyEquivalent, characters: String = "", modifiers: NSEvent.ModifierFlags = []) {
    h.input.keyPresses = [KeyPress(key: key, characters: characters, modifiers: modifiers, phase: .down)]
    h.step()
    h.input.keyPresses = []
  }

  private func type(_ h: ImmediateHarness, _ text: String) {
    for character in text { self.press(h, KeyEquivalent(character), characters: String(character)) }
  }

  func testClickFocusesAndTypingEdits() {
    let model = Model()
    let h = harness(model)
    XCTAssertEqual(h.context.automationNodes().first { $0.label == "Name" }?.role, .textField)
    h.tap("Name")
    type(h, "Ada")
    XCTAssertEqual(model.name, "Ada")
    XCTAssertEqual(model.changes, 3)
    press(h, .delete)
    XCTAssertEqual(model.name, "Ad")
    // Arrows move the caret; typing goes in at it.
    press(h, .leftArrow)
    type(h, "X")
    XCTAssertEqual(model.name, "AXd")
    h.step()
    XCTAssertEqual(h.context.automationNodes().first { $0.label == "Name" }?.text, "AXd")
  }

  /// A typed space moves the caret, and so draws a frame, before the next character: a laid-out
  /// width leaves trailing spaces out, so the caret once stayed put until the next letter.
  func testTypedSpaceMovesTheCaretAtOnce() {
    let model = Model()
    let h = harness(model)
    h.tap("Name")
    type(h, "Ada")
    h.step()
    let before = h.content.textInputSnapshot().caretRect.minX
    let renders = h.renders
    type(h, " ")
    XCTAssertEqual(model.name, "Ada ")
    let afterSpace = h.content.textInputSnapshot().caretRect.minX
    XCTAssertGreaterThan(afterSpace - before, 3, "the caret moved a space's width")
    XCTAssertGreaterThan(h.renders, renders, "and the field drew it")
    type(h, " ")
    XCTAssertGreaterThan(h.content.textInputSnapshot().caretRect.minX - afterSpace, 3, "a second space moves it again")
  }

  /// The field is one line tall whatever its caret does: the caret and the selection take the
  /// line's height and ask for none, so a blink, a focus or an empty field never moves what is
  /// under it.
  func testCaretBlinkKeepsTheFieldsHeight() throws {
    let model = Model()
    let h = harness(model)
    h.step()
    let unfocused = try XCTUnwrap(h.rect("Name")).w
    h.tap("Name")
    var heights: [Float] = []
    // Empty, then with text, then with it selected: the caret on and off in each.
    for step in 0 ..< 3 {
      if step == 1 { type(h, "Ada") }
      if step == 2 { press(h, KeyEquivalent("a"), characters: "a", modifiers: .command) }
      for _ in 0 ..< 4 {
        h.step(0.25)
        heights.append(try XCTUnwrap(h.rect("Name")).w)
      }
    }
    for height in heights { XCTAssertEqual(height, unfocused, accuracy: 0.01, "the field kept its height: \(heights)") }
    let ada = try XCTUnwrap(h.rect("Other"))
    XCTAssertEqual(ada.w, unfocused, accuracy: 0.01, "as tall as a field with text and no focus")
  }

  func testSelectAllReplacesAndShiftArrowsSelect() {
    let model = Model()
    model.name = "hello"
    let h = harness(model)
    h.tap("Name")
    press(h, KeyEquivalent("a"), characters: "a", modifiers: .command)
    type(h, "bye")
    XCTAssertEqual(model.name, "bye")
    press(h, .leftArrow, modifiers: .shift)
    press(h, .leftArrow, modifiers: .shift)
    type(h, "!")
    XCTAssertEqual(model.name, "b!")
  }

  func testTabMovesFocusToTheNextFieldAndSelectsIt() {
    let model = Model()
    let h = harness(model)
    h.tap("Name")
    press(h, .tab, characters: "\t")
    h.step()
    type(h, "y")
    XCTAssertEqual(model.other, "y", "Tab selected all of the next field, so typing replaced it")
    XCTAssertEqual(model.name, "")
  }

  func testInputMethodCompositionThenCommit() {
    let model = Model()
    let h = harness(model)
    h.tap("Name")
    h.input.textInputs = [.setMarked("に", selected: NSRange(location: 1, length: 0), replacement: nil)]
    h.step()
    XCTAssertEqual(model.name, "に")
    XCTAssertEqual(h.content.textInputSnapshot().marked, NSRange(location: 0, length: 1))
    XCTAssertTrue(h.content.textInputSnapshot().isActive)
    h.input.textInputs = [.insert("日", replacement: nil)]
    h.step()
    h.input.textInputs = []
    XCTAssertEqual(model.name, "日")
    XCTAssertNil(h.content.textInputSnapshot().marked)
  }

  func testUnfocusedFieldPublishesNoInputClientAndCaretBlinksByWake() {
    let model = Model()
    let h = harness(model)
    XCTAssertFalse(h.content.textInputSnapshot().isActive)
    h.tap("Name")
    h.step(frames: 2)
    XCTAssertTrue(h.content.textInputSnapshot().isActive)
    XCTAssertNotNil(h.content.nextWakeTime, "an idle focused field wakes for its caret's blink")
    // A click on nothing interactive clears focus.
    h.click(at: float2(300, 150))
    h.step()
    XCTAssertFalse(h.content.textInputSnapshot().isActive)
  }
}
