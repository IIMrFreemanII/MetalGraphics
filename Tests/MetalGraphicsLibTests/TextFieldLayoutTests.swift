@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

@MainActor
final class TextFieldLayoutTests: XCTestCase {
  func testAFieldWithNoLabelStartsAtItsEdge() throws {
    let h = UIHarness(size: float2(300, 80)) {
      HStack(spacing: 0) {
        TextField("", text: "", prompt: "Search files").frame(maxWidth: .infinity)
      }
      .padding(.leading, 12)
    }
    h.settle()
    let box = try XCTUnwrap(h.first(FieldBox.self))
    XCTAssertEqual(box.position.x, 12, "no label, so no gap for one")
    XCTAssertEqual(box.size.x, 288, "and the box takes the width")
  }

  func testThreeNarrowFieldsFitAPanel() throws {
    let h = UIHarness(size: float2(160, 80)) {
      HStack(spacing: 8) { TextField("", text: "0"); TextField("", text: "0"); TextField("", text: "0") }
    }
    h.settle()
    let boxes = h.all(FieldBox.self)
    XCTAssertEqual(boxes.map { $0.size.x }, [48, 48, 48])
  }

  func testAStepperWithNoLabelIsItsKeys() throws {
    var value = 1.0
    let stepper = Stepper("", value: Binding(get: { value }, set: { value = $0 }), in: 0 ... 3)
    let h = UIHarness(size: float2(300, 80)) { HStack(spacing: 0) { stepper; Text("1") } }
    h.settle()
    XCTAssertTrue(h.all(Text.self).allSatisfy { !$0.text.isEmpty }, "no empty label")
    XCTAssertLessThan(stepper.getSize().x, 60, "and no room for one")
  }

  func testNumericUpdatesKeepLayoutLocalAndMatchAFullLayout() throws {
    let field = TextField("", text: "0")
    let h = UIHarness(size: float2(300, 80)) { field.tracking(2).frame(width: 180) }
    h.settle()
    let before = h.targetPixels()
    let passes = h.context.layoutPasses
    for value in ["1.23", "-12.456", "98765.4"] {
      field.setText(value, h.context)
      h.step()
      XCTAssertEqual(h.context.layoutPasses, passes, "A same-height edit must not relayout ancestors")
    }
    let updated = h.targetPixels()
    XCTAssertNotEqual(updated, before)
    let box = try XCTUnwrap(h.first(FieldBox.self))
    let caret = box.caretRect(field.caret)
    h.context.invalidate(.layout)
    h.step()
    XCTAssertEqual(h.targetPixels(), updated, "Local shaping must preserve inherited text scope")
    XCTAssertEqual(box.caretRect(field.caret), caret)
    XCTAssertNotNil(h.settle())
  }

  func testChangedLineHeightFallsBackToFullLayout() throws {
    let field = TextField("", text: "one")
    let h = UIHarness(size: float2(300, 120)) { field.frame(width: 180) }
    h.settle()
    let box = try XCTUnwrap(h.first(FieldBox.self))
    let height = box.size.y
    let passes = h.context.layoutPasses
    field.setText("one\ntwo", h.context)
    XCTAssertTrue(h.context.pending.contains(.layout))
    h.step()
    XCTAssertGreaterThan(h.context.layoutPasses, passes)
    XCTAssertGreaterThan(box.size.y, height)
    field.setText("one", h.context)
    h.step()
    XCTAssertEqual(box.size.y, height)
  }

  func testPromptAndSecureContentStayFreshWithLocalLayout() throws {
    let field = SecureField("", text: "", prompt: "Password")
    let h = UIHarness(size: float2(300, 80)) { field.frame(width: 180) }
    h.settle()
    let passes = h.context.layoutPasses
    field.setPrompt("Enter password", h.context)
    h.step()
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "Enter password" })
    field.setText("secret", h.context)
    h.settle()
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "••••••" })
    XCTAssertFalse(h.all(Text.self).contains { $0.text == "secret" })
    XCTAssertEqual(h.context.layoutPasses, passes)
    let secure = h.targetPixels()
    h.context.invalidate(.layout)
    h.step()
    XCTAssertEqual(h.targetPixels(), secure)
    field.setText("", h.context)
    h.settle()
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "Enter password" })
    let box = try XCTUnwrap(h.first(FieldBox.self))
    XCTAssertEqual(Float(box.caretRect(0).minX), box.position.x + FieldBox.inset.x, accuracy: 0.01)
  }

  func testPendingStyleAndResizeArePreserved() throws {
    let field = TextField("", text: "123")
    let style = TextStyleElement(overrides: TextEnvironment().tracking(1)) { field }
    let frame = Frame(float2(180, 50)) { style }
    let h = UIHarness(size: float2(300, 120)) { frame }
    h.settle()
    let passes = h.context.layoutPasses
    style.overrides = TextEnvironment().tracking(4)
    h.context.invalidate(.layout)
    field.setText("45678", h.context)
    XCTAssertTrue(h.context.pending.contains(.layout))
    h.step()
    XCTAssertGreaterThan(h.context.layoutPasses, passes)
    let afterStyle = h.targetPixels()
    h.context.invalidate(.layout)
    h.step()
    XCTAssertEqual(h.targetPixels(), afterStyle)
    let box = try XCTUnwrap(h.first(FieldBox.self))
    let oldWidth = box.size.x
    frame.width = 240
    h.context.invalidate(.layout)
    field.setText("987", h.context)
    h.step()
    XCTAssertGreaterThan(box.size.x, oldWidth)
  }

  func testCaretMovementAndSelectionScrollWithoutRootLayout() throws {
    let field = TextField("", text: "012345678901234567890123456789")
    let h = UIHarness(size: float2(240, 80)) { field.frame(width: 100) }
    h.click(on: try XCTUnwrap(h.first(FocusableElement.self)))
    h.settle()
    let box = try XCTUnwrap(h.first(FieldBox.self))
    let passes = h.context.layoutPasses
    h.press(.leftArrow, modifiers: .command)
    XCTAssertEqual(field.caret, 0)
    let beginning = box.caretRect(0)
    XCTAssertEqual(Float(beginning.minX), box.position.x + FieldBox.inset.x, accuracy: 0.01)
    h.press(.rightArrow, modifiers: [.command, .shift])
    XCTAssertEqual(field.selection, 0..<field.text.count)
    let end = box.caretRect(field.caret)
    XCTAssertLessThanOrEqual(Float(end.maxX), box.position.x + box.size.x)
    XCTAssertGreaterThan(Float(end.minX), box.position.x)
    XCTAssertEqual(h.context.layoutPasses, passes)
    let local = h.targetPixels()
    h.context.invalidate(.layout)
    h.step()
    XCTAssertEqual(h.targetPixels(), local)
    XCTAssertEqual(box.caretRect(field.caret), end)
  }

  func testTypingTheSelectedLetterAgainEndsTheSelection() {
    var text = "1"
    let field = TextField("Size", text: text)
    let h = UIHarness(size: SIMD2(300, 60)) { field }
    field.onTextChange = { [unowned field] in
      text = $0
      field.setText($0, h.context)
    }
    field.setFocused(true, h.context)
    h.settle()
    XCTAssertEqual(field.selection, 0..<1)
    h.type("1.6")
    XCTAssertEqual(text, "1.6")
  }
}
