import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// The visual row map, and the immediate editor's soft wrap, folding and the layout outline.
@MainActor
final class ImmediateEditorWrapTests: XCTestCase {
  // MARK: VisualLineMap

  func testMapSetAndLookups() {
    var map = VisualLineMap(lineCount: 5)
    XCTAssertEqual(map.totalRows, 5)
    map.setRows(3, forLine: 1)
    XCTAssertEqual(map.totalRows, 7)
    XCTAssertEqual(map.row(ofLine: 0), 0)
    XCTAssertEqual(map.row(ofLine: 2), 4)
    XCTAssertEqual(map.row(ofLine: 5), 7, "past the last line: the total")
    XCTAssertTrue(map.line(atRow: 3) == (1, 2))
    XCTAssertTrue(map.line(atRow: 4) == (2, 0))
    // A folded line takes no row and is skipped.
    map.setRows(0, forLine: 2)
    XCTAssertEqual(map.totalRows, 6)
    XCTAssertTrue(map.line(atRow: 4) == (3, 0))
    XCTAssertEqual(map.row(ofLine: 2), map.row(ofLine: 3))
    // Rows past the ends clamp.
    XCTAssertTrue(map.line(atRow: -3) == (0, 0))
    XCTAssertTrue(map.line(atRow: 99) == (4, 0))
  }

  func testMapRoundTripsEveryRow() {
    var map = VisualLineMap(lineCount: 37)
    for line in 0..<37 { map.setRows((line * 7) % 5, forLine: line) }  // 0...4, some folded
    map.setRows(2, forLine: 0)
    map.setRows(2, forLine: 36)
    var seen = 0
    for row in 0..<map.totalRows {
      let (line, inLine) = map.line(atRow: row)
      XCTAssertLessThan(inLine, map.rows(ofLine: line), "row \(row) lies inside its line")
      XCTAssertEqual(map.row(ofLine: line) + inLine, row)
      seen += 1
    }
    XCTAssertEqual(seen, map.totalRows)
  }

  func testMapReplaceLines() {
    var map = VisualLineMap(lineCount: 6)
    map.setRows(4, forLine: 2)
    map.setRows(2, forLine: 5)
    // An edit joined lines 1...3 into one: three lines become one, of one row.
    map.replaceLines(1..<4, withCount: 1)
    XCTAssertEqual(map.lineCount, 4)
    XCTAssertEqual(map.totalRows, 1 + 1 + 1 + 2)
    XCTAssertTrue(map.line(atRow: 4) == (3, 1))
    // An edit that split a line into three.
    map.replaceLines(0..<1, withCount: 3)
    XCTAssertEqual(map.lineCount, 6)
    XCTAssertEqual(map.totalRows, 3 + 1 + 1 + 2)
    // Same count: the lines go back to one row.
    map.setRows(5, forLine: 3)
    map.replaceLines(3..<4, withCount: 1)
    XCTAssertEqual(map.rows(ofLine: 3), 1)
    var empty = VisualLineMap(lineCount: 0)
    XCTAssertEqual(empty.totalRows, 0)
    XCTAssertTrue(empty.line(atRow: 0) == (0, 0))
    empty.replaceLines(0..<0, withCount: 2)
    XCTAssertEqual(empty.totalRows, 2)
  }

  // MARK: Wrap

  private static let long = String(repeating: "abcdefghij", count: 10)  // 100 columns

  private func harness(_ editor: ImmediateTextEditor, width: Float = 300, height: Float = 300) -> ImmediateHarness {
    ImmediateHarness(size: float2(width, height)) { ui in
      ui.textEditor("Source", editor: editor, .fill())
    }
  }

  private func rows(_ columns: Int) -> Int { (100 + columns - 1) / columns }

  func testWrapAtTwoWidths() {
    let editor = ImmediateTextEditor(text: Self.long + "\nshort")
    editor.softWrap = true
    let wide = harness(editor, width: 420)
    wide.step(frames: 3)
    let wideColumns = Int(editor.wrapColumns)
    XCTAssertGreaterThan(wideColumns, 20)
    XCTAssertLessThan(wideColumns, 100)
    XCTAssertEqual(editor.rowMap.rows(ofLine: 0), rows(wideColumns))
    XCTAssertEqual(editor.rowMap.rows(ofLine: 1), 1)
    XCTAssertEqual(editor.rowMap.totalRows, rows(wideColumns) + 1)
    // The first row is the first `wideColumns` characters, on one text node.
    XCTAssertNotNil(wide.context.node(labelled: String(Self.long.prefix(wideColumns))))

    // The same editor in a narrower window: every line is measured again.
    let narrow = harness(editor, width: 260)
    narrow.step(frames: 3)
    let narrowColumns = Int(editor.wrapColumns)
    XCTAssertLessThan(narrowColumns, wideColumns)
    XCTAssertEqual(editor.rowMap.rows(ofLine: 0), rows(narrowColumns))
    XCTAssertGreaterThan(rows(narrowColumns), rows(wideColumns))
    XCTAssertNotNil(narrow.context.node(labelled: String(Self.long.prefix(narrowColumns))))
    XCTAssertNotNil(narrow.context.node(labelled: "short"))

    // Wrapping off: one row each again.
    editor.softWrap = false
    narrow.step(frames: 3)
    XCTAssertEqual(editor.rowMap.totalRows, 2)
  }

  func testAnEditRemeasuresItsLine() {
    let editor = ImmediateTextEditor(text: "abc\nxyz")
    editor.softWrap = true
    let h = harness(editor)
    h.step(frames: 2)
    let columns = Int(editor.wrapColumns)
    XCTAssertEqual(editor.rowMap.totalRows, 2)
    h.tap("Source")
    editor.state.setSelection(EditorSelection([.caret(3)]))
    _ = editor.state.perform(.insertText(String(repeating: "m", count: columns * 2)), layout: nil)
    h.step(frames: 2)
    XCTAssertEqual(editor.rowMap.rows(ofLine: 0), 3, "3 + 2 × columns characters")
    XCTAssertEqual(editor.rowMap.rows(ofLine: 1), 1)
    // A newline splits it: the map follows the line count.
    editor.state.setSelection(EditorSelection([.caret(1)]))
    _ = editor.state.perform(.insertText("\n"), layout: nil)
    h.step(frames: 2)
    XCTAssertEqual(editor.document.lineCount, 3)
    XCTAssertEqual(editor.rowMap.lineCount, 3)
    XCTAssertEqual(editor.rowMap.rows(ofLine: 0), 1)
    XCTAssertEqual(editor.rowMap.rows(ofLine: 1), 3)
  }

  func testTheCaretMovesAcrossWrappedRows() {
    let editor = ImmediateTextEditor(text: Self.long + "\ntail")
    editor.softWrap = true
    let h = harness(editor)
    h.tap("Source")
    h.step(frames: 2)
    let c = Int(editor.wrapColumns)
    XCTAssertGreaterThan(rows(c), 2)
    editor.state.setSelection(EditorSelection([.caret(3)]))
    h.step()
    h.press(.downArrow)
    XCTAssertEqual(editor.state.selection.primary.head, c + 3, "down goes one visual row, keeping the column")
    h.press(.downArrow)
    XCTAssertEqual(editor.state.selection.primary.head, 2 * c + 3)
    h.press(.upArrow)
    XCTAssertEqual(editor.state.selection.primary.head, c + 3)
    // From the last row of the long line, down goes to the next line, column clamped.
    editor.state.setSelection(EditorSelection([.caret((rows(c) - 1) * c + 1)]))
    h.step()
    h.press(.downArrow)
    XCTAssertEqual(editor.document.line(containing: editor.state.selection.primary.head), 1)
    h.press(.upArrow)
    XCTAssertEqual(editor.state.selection.primary.head, (rows(c) - 1) * c + 1 > 100 ? 100 : (rows(c) - 1) * c + 1)
    // Drawn on its row: the caret rect's y is that row's.
    XCTAssertEqual(editor.placement(of: c + 3, affinity: .downstream).row, 1)
  }

  func testHomeAndEndGoToTheVisualRow() {
    let editor = ImmediateTextEditor(text: Self.long)
    editor.softWrap = true
    let h = harness(editor)
    h.tap("Source")
    h.step(frames: 2)
    let c = Int(editor.wrapColumns)
    editor.state.setSelection(EditorSelection([.caret(c + 2)]))
    h.step()
    h.press(.home)
    XCTAssertEqual(editor.state.selection.primary.head, c, "Home: the start of the visual row")
    editor.state.setSelection(EditorSelection([.caret(c + 2)]))
    h.step()
    h.press(.end)
    XCTAssertEqual(editor.state.selection.primary.head, 2 * c, "End: the end of the visual row")
    let place = editor.placement(of: 2 * c, affinity: editor.state.selection.primary.affinity)
    XCTAssertEqual(place.row, 1, "…drawn at the end of that row, not the start of the next")
    XCTAssertEqual(place.column, c)
    // On the last row, End is the line's end, Home the row's start.
    editor.state.setSelection(EditorSelection([.caret(100 - 1)]))
    h.step()
    h.press(.end)
    XCTAssertEqual(editor.state.selection.primary.head, 100)
    h.press(.home)
    XCTAssertEqual(editor.state.selection.primary.head, (rows(c) - 1) * c)
  }

  func testAClickOnAWrappedRowPlacesTheCaretThere() {
    let editor = ImmediateTextEditor(text: Self.long)
    editor.softWrap = true
    let h = harness(editor)
    h.step(frames: 2)
    let c = Int(editor.wrapColumns)
    let second = h.context.node(labelled: String(Self.long.dropFirst(c).prefix(c)))!
    let advance = h.context.monospaceAdvance(.mono)
    h.click(at: float2(second.rect.x + advance * 4 + 1, second.center.y))
    XCTAssertEqual(editor.state.selection.primary.head, c + 4)
  }

  // MARK: Folding

  private static let ten = (0..<10).map { "line \($0)" }.joined(separator: "\n")

  private func foldingEditor() -> ImmediateTextEditor {
    let editor = ImmediateTextEditor(text: Self.ten)
    editor.foldRanges = [1...4, 6...8]
    return editor
  }

  func testFoldAndUnfoldByTheGutter() {
    let editor = foldingEditor()
    let h = harness(editor)
    h.step(frames: 2)
    XCTAssertNotNil(h.context.node(labelled: "Fold 2"))
    XCTAssertNotNil(h.context.node(labelled: "Fold 7"))
    XCTAssertNil(h.context.node(labelled: "Fold 3"), "only fold starts have a chevron")
    XCTAssertEqual(editor.rowMap.totalRows, 10)
    XCTAssertNotNil(h.context.node(labelled: "line 3"))

    h.tap("Fold 2")
    h.step(frames: 2)
    XCTAssertEqual(editor.collapsed, [1])
    XCTAssertEqual(editor.rowMap.totalRows, 7, "lines 3…5 (1-based) take no row")
    XCTAssertNil(h.context.node(labelled: "line 3"))
    XCTAssertNotNil(h.context.node(labelled: "line 1"), "the first line stays")
    XCTAssertNotNil(h.context.node(labelled: "…"), "…with a marker")
    XCTAssertNotNil(h.context.node(labelled: "line 5"))

    h.tap("Fold 2")
    h.step(frames: 2)
    XCTAssertTrue(editor.collapsed.isEmpty)
    XCTAssertEqual(editor.rowMap.totalRows, 10)
    XCTAssertNotNil(h.context.node(labelled: "line 3"))
  }

  func testFoldAndUnfoldByKeys() {
    let editor = foldingEditor()
    let h = harness(editor)
    h.tap("Source")
    // The caret in line 3 (inside 1...4): ⌥⌘← folds that range.
    editor.state.setSelection(EditorSelection([.caret(editor.document.offset(line: 3, column: 2))]))
    h.step()
    h.press(.leftArrow, modifiers: [.command, .option])
    XCTAssertEqual(editor.collapsed, [1])
    XCTAssertEqual(editor.document.line(containing: editor.state.selection.primary.head), 1, "the caret went to the first line")
    h.step()
    XCTAssertNil(h.context.node(labelled: "line 3"))
    // Down from the fold start skips the hidden lines.
    h.press(.downArrow)
    XCTAssertEqual(editor.document.line(containing: editor.state.selection.primary.head), 5)
    h.press(.upArrow)
    XCTAssertEqual(editor.document.line(containing: editor.state.selection.primary.head), 1)
    h.press(.rightArrow, modifiers: [.command, .option])
    XCTAssertTrue(editor.collapsed.isEmpty)
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "line 3"))
  }

  func testAnEditInsideAFoldUnfoldsIt() {
    let editor = foldingEditor()
    let h = harness(editor)
    h.step()
    editor.fold(atLine: 1)
    h.step()
    XCTAssertEqual(editor.rowMap.totalRows, 7)
    editor.state.setSelection(EditorSelection([.caret(editor.document.offset(line: 2, column: 0))]))
    _ = editor.state.perform(.insertText("x"), layout: nil)
    h.step(frames: 2)
    XCTAssertTrue(editor.collapsed.isEmpty, "the edit unfolded its range")
    XCTAssertEqual(editor.rowMap.totalRows, 10)
    XCTAssertNotNil(h.context.node(labelled: "xline 2"))
  }

  func testAnEditAboveShiftsTheFolds() {
    let editor = foldingEditor()
    let h = harness(editor)
    h.step()
    editor.fold(atLine: 6)
    h.step()
    XCTAssertEqual(editor.rowMap.totalRows, 8)
    // Two lines inserted at the top.
    editor.state.setSelection(EditorSelection([.caret(0)]))
    _ = editor.state.perform(.insertText("a\nb\n"), layout: nil)
    h.step(frames: 2)
    XCTAssertEqual(editor.collapsed, [8], "the fold start moved down with its line")
    XCTAssertEqual(editor.foldRanges, [3...6, 8...10])
    XCTAssertEqual(editor.rowMap.lineCount, 12)
    XCTAssertEqual(editor.rowMap.totalRows, 10, "still two lines hidden")
    XCTAssertNotNil(h.context.node(labelled: "Fold 9"))
    // A line removed above shifts them back.
    editor.state.setSelection(EditorSelection([SelectionRange(anchor: 0, head: 4)]))
    _ = editor.state.perform(.delete(.character, forward: false), layout: nil)
    h.step(frames: 2)
    XCTAssertEqual(editor.collapsed, [6])
    XCTAssertEqual(editor.foldRanges, [1...4, 6...8])
    XCTAssertEqual(editor.rowMap.totalRows, 8)
  }

  func testWrapAndFoldShareTheMap() {
    let editor = ImmediateTextEditor(text: "head\n" + Self.long + "\n" + Self.long + "\ntail")
    editor.foldRanges = [0...2]
    editor.softWrap = true
    let h = harness(editor)
    h.step(frames: 3)
    let c = Int(editor.wrapColumns)
    XCTAssertEqual(editor.rowMap.totalRows, 1 + 2 * rows(c) + 1)
    editor.fold(atLine: 0)
    h.step(frames: 2)
    XCTAssertEqual(editor.rowMap.totalRows, 2, "head and tail")
    editor.unfold(atLine: 0)
    h.step(frames: 2)
    XCTAssertEqual(editor.rowMap.totalRows, 1 + 2 * rows(c) + 1, "the wrapped rows come back")
  }

  func testWrappedAndFoldedGolden() {
    let editor = ImmediateTextEditor(text: "func a() {\n  body one\n  body two\n}\n" + Self.long + "\nfunc b() {\n  inner\n}\n", styler: SwiftStyler())
    editor.foldRanges = [0...3, 5...7]
    editor.softWrap = true
    let h = harness(editor, width: 300, height: 220)
    h.tap("Source")
    editor.fold(atLine: 5)
    editor.state.setSelection(EditorSelection([.caret(editor.document.offset(line: 4, column: 3))]))
    h.step(frames: 40)
    assertSnapshot(h.snapshot(), named: "wrap-fold-light", testCase: self)
  }

  // MARK: Allocation

  func testSteadyFramesAllocateNothingWrappedAndFolded() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds")
    #endif
    let text = (0..<2_000).map { "let value\($0) = \($0) // " + String(repeating: "comment ", count: $0 % 9) }.joined(separator: "\n")
    let editor = ImmediateTextEditor(text: text, styler: SwiftStyler())
    editor.softWrap = true
    editor.foldRanges = [2...20, 40...60]
    let h = ImmediateHarness(size: float2(420, 480), mode: .continuous) { ui in ui.textEditor("Source", editor: editor, .fill()) }
    h.step(frames: 5)
    editor.fold(atLine: 2)
    h.step(frames: 40)
    XCTAssertTrue(editor.collapsed.contains(2))
    guard let count = AllocationCounter.measure({
      for _ in 0..<10 { h.content.update(size: h.size, input: h.input, graphics: h.graphics) }
    }) else { throw XCTSkip("allocation counting unavailable") }
    XCTAssertEqual(count, 0, "a steady wrapped editor frame with a fold allocates nothing")
  }

  // MARK: Outline

  func testTheLayoutOutline() {
    let h = ImmediateHarness(size: float2(240, 160)) { ui in
      ui.vstack(.padding(16).spacing(8).fill()) {
        ui.text("Outlined", role: .headline)
        ui.button("Tap")
        ui.divider()
        ui.hstack(.spacing(6)) {
          ui.rect(.accent, .frame(width: 24, height: 24))
          ui.text("beside")
        }
      }
    }
    h.step()
    let renders = h.renders
    let plain = h.pixel(at: float2(0.5, 80))
    h.context.debugOutline = true
    h.step()
    XCTAssertEqual(h.renders, renders + 1, "turning it on redraws")
    assertSnapshot(h.snapshot(), named: "outline-light", testCase: self)
    // Something is stroked on the root rect's edge.
    let outlined = h.pixel(at: float2(0.5, 80))
    XCTAssertNotEqual(plain, outlined)
    h.context.debugOutline = false
    h.step()
    XCTAssertEqual(h.pixel(at: float2(0.5, 80)), plain, "and off again")
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
    super.tearDown()
  }
}
