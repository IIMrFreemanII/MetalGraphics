import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

@MainActor
final class ImmediateTextEditorTests: XCTestCase {
  private func harness(_ editor: ImmediateTextEditor, size: float2 = float2(480, 320)) -> ImmediateHarness {
    ImmediateHarness(size: size) { ui in
      ui.textEditor("Source", editor: editor, .fill())
    }
  }

  private func type(_ h: ImmediateHarness, _ text: String) {
    for character in text { h.press(KeyEquivalent(character), characters: String(character)) }
  }

  func testTypingReturnArrowsAndUndo() {
    let editor = ImmediateTextEditor(text: "")
    let h = harness(editor)
    h.tap("Source")
    type(h, "let a")
    h.press(.return, characters: "\r")
    type(h, "b")
    XCTAssertEqual(editor.document.string, "let a\nb")
    h.press(.upArrow)
    h.press(.end)
    type(h, "!")
    XCTAssertEqual(editor.document.string, "let a!\nb")
    h.press(KeyEquivalent("z"), characters: "z", modifiers: .command)
    XCTAssertNotEqual(editor.document.string, "let a!\nb", "undo took the last edit back")
    h.press(KeyEquivalent("a"), characters: "a", modifiers: .command)
    type(h, "x")
    XCTAssertEqual(editor.document.string, "x")
  }

  func testOnlyTheLinesInViewAreRecorded() {
    let text = (0..<100_000).map { "line \($0)" }.joined(separator: "\n")
    let editor = ImmediateTextEditor(text: text)
    let h = harness(editor)
    h.step()
    XCTAssertLessThan(h.context.stats.nodes, 300, "100 000 lines record a screenful")
    XCTAssertNotNil(h.context.node(labelled: "line 3"))
    XCTAssertNil(h.context.node(labelled: "line 500"))
    // Scrolling far down shows far lines.
    h.context.setScrollOffset("Source", float2(0, 1_000 * 18))
    h.step()
    h.step()
    XCTAssertNil(h.context.node(labelled: "line 3"))
    XCTAssertTrue(h.context.automationNodes().contains { $0.label.hasPrefix("line 1") && $0.label.count >= 9 })
  }

  func testAClickPlacesTheCaret() {
    let editor = ImmediateTextEditor(text: "abcdef\nghijkl")
    let h = harness(editor)
    let line = h.context.node(labelled: "ghijkl")!
    // At the line's text start plus three characters.
    let advance = h.context.monospaceAdvance(.mono)
    h.click(at: float2(line.rect.x + advance * 3 + 1, line.center.y))
    XCTAssertEqual(editor.state.selection.primary.head, 10, "line 2, column 3 (\(line.rect), advance \(advance))")
    type(h, "_")
    XCTAssertEqual(editor.document.string, "abcdef\nghi_jkl")
  }

  func testAStylerColoursSpans() {
    let editor = ImmediateTextEditor(text: "let value = 42 // answer", styler: SwiftStyler())
    let h = harness(editor)
    h.step()
    // The line is split into styled runs: the keyword is a text node of its own.
    XCTAssertNotNil(h.context.node(labelled: "let"))
    XCTAssertNotNil(h.context.node(labelled: "// answer"))
  }

  func testAutomationSeesTheEditorAndItsText() {
    let editor = ImmediateTextEditor(text: "hello")
    let h = harness(editor)
    let node = h.context.automationNodes().first { $0.label == "Source" }!
    XCTAssertEqual(node.role, .textField)
    XCTAssertEqual(node.text, "hello")
  }

  func testSteadyFramesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds")
    #endif
    let text = (0..<2_000).map { "let value\($0) = \($0) // comment" }.joined(separator: "\n")
    let editor = ImmediateTextEditor(text: text, styler: SwiftStyler())
    let h = ImmediateHarness(size: float2(640, 480), mode: .continuous) { ui in ui.textEditor("Source", editor: editor, .fill()) }
    h.step(frames: 10)
    guard let count = AllocationCounter.measure({
      for _ in 0..<10 { h.content.update(size: h.size, input: h.input, graphics: h.graphics) }
    }) else { throw XCTSkip("allocation counting unavailable") }
    XCTAssertEqual(count, 0, "a steady editor frame allocates nothing")
  }
}
