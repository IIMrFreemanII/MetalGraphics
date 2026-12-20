@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import ReactiveUI
import simd
import XCTest
import MetalGraphicsTesting

/// A body with selectable text: the macro knows the modifier.
@Component
final class SelectableNote : SingleChildElement {
  @UIElementBuilder var body: [UIElement] {
    VStack(alignment: .leading, spacing: 4) {
      Text("First line of the note")
      Text("Second line")
    }
    .textSelection(.enabled)
  }
}

/// `.textSelection(.enabled)`: drag, double and triple click, ⌘A, ⌘C, across texts and the
/// blocks of a `MarkdownText`, and through a link.
@MainActor
final class TextSelectionTests: XCTestCase {
  private var copied: [String] = []
  private var savedWrite: (@Sendable (String) -> Void)?

  override func setUp() {
    super.setUp()
    self.savedWrite = Pasteboard.write
    let box = SelectionCopies.shared
    box.texts = []
    Pasteboard.write = { box.texts.append($0) }
  }

  override func tearDown() {
    if let savedWrite { Pasteboard.write = savedWrite }
    super.tearDown()
  }

  /// The window point at UTF-16 offset `offset` of `text`, in the middle of its line.
  private func point(_ text: Text, _ offset: Int) -> float2 {
    let rects = text.selectionRects(offset..<(offset + 1))
    let rect = rects.first ?? float4(text.size.x, 0, 0, text.size.y)
    return text.position + float2(rect.x + 0.5, rect.y + rect.w * 0.5)
  }

  func testCharacterIndexAndSelectionRectsFollowTheGlyphs() {
    let text = Text("Hello wide world")
    _ = UIHarness(size: float2(400, 100)) { text }
    XCTAssertEqual(text.characterIndex(atLocal: float2(-5, text.size.y * 0.5)), 0)
    XCTAssertEqual(text.characterIndex(atLocal: float2(text.size.x + 20, text.size.y * 0.5)), 16)
    let hello = text.selectionRects(0..<5)
    XCTAssertEqual(hello.count, 1)
    XCTAssertEqual(hello[0].x, 0, accuracy: 0.5)
    // A monospaced face: five of sixteen characters.
    XCTAssertEqual(hello[0].z, text.size.x * 5 / 16, accuracy: 1)
    // The space between words has a place too.
    XCTAssertEqual(text.characterIndex(atLocal: float2(hello[0].z + 1, 5)), 5)
    XCTAssertEqual(text.characterIndex(atLocal: float2(hello[0].z * 6 / 5 + 1, 5)), 6)
  }

  func testDragSelectsAndCommandCCopies() throws {
    let text = Text("Select part of this sentence")
    let scope = TextSelectionScope { text }
    let h = UIHarness(size: float2(400, 100)) { scope }
    h.drag(from: point(text, 7), to: point(text, 11))
    XCTAssertEqual(scope.selectedText, "part")
    XCTAssertEqual(text.selectedRange, 7..<11)
    XCTAssertTrue(text.isSelectionActive)
    h.press("c", characters: "c", modifiers: .command)
    XCTAssertEqual(SelectionCopies.shared.texts, ["part"])
    // A click without a drag clears it.
    h.click(at: point(text, 2))
    XCTAssertEqual(scope.selectedText, "")
    XCTAssertNil(text.selectedRange)
    XCTAssertNotNil(h.settle())
    let renders = h.renders
    h.step(frames: 20)
    XCTAssertEqual(h.renders, renders, "idle")
  }

  func testDoubleClickSelectsAWordTripleClickTheTextAndCommandAEverything() {
    let first = Text("double click a word")
    let second = Text("then the rest")
    let scope = TextSelectionScope { VStack(alignment: .leading, spacing: 4) { first; second } }
    let h = UIHarness(size: float2(400, 100)) { scope }
    h.doubleClick(at: point(first, 8))
    XCTAssertEqual(scope.selectedText, "click")
    h.click(at: point(first, 1), count: 3)
    XCTAssertEqual(scope.selectedText, "double click a word")
    h.press("a", characters: "a", modifiers: .command)
    XCTAssertEqual(scope.selectedText, "double click a word\nthen the rest")
    XCTAssertEqual(second.selectedRange, 0..<13)
  }

  func testASelectionRunsAcrossTheBlocksOfAMarkdownText() throws {
    let markdown = MarkdownText("First paragraph here.\n\n- an item\n\n```swift\nlet x = 1\n```")
    let h = UIHarness(size: float2(460, 300)) { markdown.frame(width: 420).textSelection(.enabled) }
    let scope = try XCTUnwrap(h.first(TextSelectionScope.self))
    let paragraph = try XCTUnwrap(h.all(Text.self).first { $0.text == "First paragraph here." })
    let code = try XCTUnwrap(h.all(Text.self).first { $0.text == "let x = 1" })
    h.drag(from: point(paragraph, 6), to: point(code, 3))
    let selected = scope.selectedText
    XCTAssertTrue(selected.hasPrefix("paragraph here."), selected)
    XCTAssertTrue(selected.contains("an item"), selected)
    XCTAssertTrue(selected.hasSuffix("let"), selected)
    XCTAssertEqual(code.selectedRange, 0..<3)
  }

  func testADragFromALinkSelectsAndAClickOnItStillTaps() throws {
    var taps = 0
    let markdown = MarkdownText("Open [Cube](ref:cube) and the rest of the line")
    markdown.onLinkTap = { _ in taps += 1 }
    let h = UIHarness(size: float2(460, 120)) { markdown.frame(width: 420).textSelection(.enabled) }
    let scope = try XCTUnwrap(h.first(TextSelectionScope.self))
    let text = try XCTUnwrap(h.all(Text.self).first { $0.text.hasPrefix("Open") })
    h.click(at: point(text, 6))
    XCTAssertEqual(taps, 1, "a click on the link follows it")
    h.drag(from: point(text, 6), to: point(text, 20))
    XCTAssertEqual(taps, 1, "a drag from it selects instead")
    XCTAssertEqual(scope.selectedText, "ube and the re")
  }

  func testLosingTheKeysGreysTheSelection() throws {
    let text = Text("Some words")
    let field = TextField("Name", text: .constant(""))
    let scope = TextSelectionScope { text }
    let h = UIHarness(size: float2(400, 120)) { VStack { scope; field } }
    h.drag(from: point(text, 0), to: point(text, 4))
    XCTAssertTrue(text.isSelectionActive)
    h.click(on: try XCTUnwrap(h.all(FocusableElement.self).last, "the field"))
    XCTAssertEqual(text.selectedRange, 0..<4, "kept")
    XCTAssertFalse(text.isSelectionActive, "drawn inactive")
  }

  func testAComponentBodyMakesItsTextSelectable() {
    let h = UIHarness(size: float2(400, 120)) { SelectableNote() }
    XCTAssertNotNil(h.first(TextSelectionScope.self))
    h.press("a", characters: "a", modifiers: .command)
    XCTAssertEqual(h.first(TextSelectionScope.self)?.selectedText, "", "the keys go to it only once it has focus")
    let text = h.all(Text.self)[1]
    h.click(at: point(text, 0))
    h.press("a", characters: "a", modifiers: .command)
    XCTAssertEqual(h.first(TextSelectionScope.self)?.selectedText, "First line of the note\nSecond line")
  }

  func testGolden() {
    let text = Text("Select a few words of this line of text.")
    let scope = TextSelectionScope { text.frame(width: 260, alignment: .leading) }
    let h = UIHarness(size: float2(300, 80)) { scope }
    h.drag(from: point(text, 7), to: point(text, 20))
    XCTAssertNotNil(h.settle())
    assertSnapshot(h.snapshot(), named: "selection-light", testCase: self)
    h.context.setTheme(.dark)
    defer { h.context.setTheme(.light) }
    XCTAssertNotNil(h.settle())
    assertSnapshot(h.snapshot(), named: "selection-dark", testCase: self)
  }
}

/// What the tests' `Pasteboard.write` received.
final class SelectionCopies : @unchecked Sendable {
  static let shared = SelectionCopies()
  var texts: [String] = []
}
