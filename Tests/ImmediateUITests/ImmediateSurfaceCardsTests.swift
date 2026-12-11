import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

/// The in-place cards (popover, sheet, alert, confirmation dialog, tooltip, menu panel), menu item
/// roles, the full find bar and the editor's bracket and search highlights: goldens in light and
/// dark, behaviour, and the release allocation budget.
@MainActor
final class ImmediateSurfaceCardsTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var query = "foo"
    var replacement = "bar"
    var caseSensitive = false
    var wholeWord = false
    var regex = false
    var action: ImmediateContext.FindBarAction?
    var fired: [String] = []
    var name = "Untitled"
  }

  // MARK: Screens

  static func cards(_ model: Model) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      let theme = ui.theme
      ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
        ui.hstack(.padding(theme.spacing.lg).spacing(theme.spacing.lg).alignment(.topLeading)) {
          ui.vstack(.spacing(theme.spacing.lg).alignment(.topLeading)) {
            ui.popoverCard {
              ui.text("Pinned to the top", role: .callout)
              ui.text("Two lines of detail", color: .secondaryLabel)
            }
            ui.sheetCard(title: "Rename", width: 300, content: {
              _ = ui.textField("Name", text: &model.name, prompt: "Name")
            }, actions: {
              _ = ui.button("Cancel")
              _ = ui.button("Rename")
            })
            ui.tooltipCard("Build and run (⌘R)")
            ui.tooltipCard("func draw(_ rect: CGRect, in context: Context) -> Bool\nDraws the content into the rect, and says whether anything changed.", multiline: true)
          }
          ui.vstack(.spacing(theme.spacing.lg).alignment(.topLeading)) {
            ui.alertCard("Delete the file?", message: "It will be moved to the Trash.", actionCount: 2) {
              _ = ui.button("Cancel")
              _ = ui.button("Delete")
            }
            ui.alertCard("Save changes?", message: "Your edits are not saved.", actionCount: 3) {
              _ = ui.button("Save")
              _ = ui.button("Don't Save")
              _ = ui.button("Cancel")
            }
            ui.confirmationDialogCard("Delete 3 items?", message: "This cannot be undone.") {
              _ = ui.button("Delete")
              _ = ui.button("Keep")
            }
          }
        }
      }
    }
  }

  static let menu: @Sendable (ImmediateContext) -> Void = { ui in
    ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
      ui.menuPanel(.offset(x: 16, y: 16)) {
        _ = ui.menuItem("Cut", shortcut: "⌘X")
        _ = ui.menuItem("Show Ruler", checked: true)
        _ = ui.menuItem("Paste", shortcut: "⌘V", .disabled())
        ui.menuDivider()
        _ = ui.menuItem("Delete", role: .destructive)
        _ = ui.menuItem("Delete Forever", shortcut: "⌘⌫", role: .destructive, .disabled())
      }
    }
  }

  static func findBars(_ model: Model) -> @Sendable (ImmediateContext) -> Void {
    { ui in
      ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
        ui.vstack(.spacing(16).alignment(.topLeading).fill(.horizontal)) {
          var on = true, off1 = false, off2 = false, off3 = false
          ui.id("a") {
            _ = ui.findBar(query: &model.query, replacement: &model.replacement, matchCount: 8, current: 1,
                           caseSensitive: &on, wholeWord: &off1, regex: &off2, showReplace: true)
          }
          ui.id("b") {
            _ = ui.findBar(query: &model.query, replacement: &model.replacement, matchCount: 3, current: 0,
                           caseSensitive: &off1, wholeWord: &on, regex: &off2, showReplace: false)
          }
          var none = "zzz"
          ui.id("c") {
            _ = ui.findBar(query: &none, replacement: &model.replacement, matchCount: 0, current: 0,
                           caseSensitive: &off1, wholeWord: &off2, regex: &off3, showReplace: false)
          }
        }
      }
    }
  }

  static let sample = "func make(_ n: Int) -> [Int] {\n  var out = [Int]()\n  for i in 0..<n { out.append(i * 2) }\n  return out\n}\n"

  static func editorScreen(_ editor: ImmediateTextEditor) -> @Sendable (ImmediateContext) -> Void {
    nonisolated(unsafe) let editor = editor
    return { ui in
      ui.zstack(.fill().background(.windowBackground).padding(12)) {
        _ = ui.textEditor("Code", editor: editor, .fill())
      }
    }
  }

  static func makeEditor() -> ImmediateTextEditor {
    let editor = ImmediateTextEditor(text: sample)
    editor.searchQuery = "out"
    // After the "{" of the for body.
    let offset = editor.document.offset(line: 2, column: 18)
    editor.state.setSelection(EditorSelection([.caret(offset)]))
    return editor
  }

  // MARK: Goldens

  func testGoldens() {
    for theme in [Theme.light, Theme.dark] {
      let tag = theme.appearance == .dark ? "dark" : "light"
      var h = ImmediateHarness(size: float2(660, 560), theme: theme, Self.cards(Model()))
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "cards-\(tag)", testCase: self)
      h = ImmediateHarness(size: float2(260, 200), theme: theme, Self.menu)
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "menu-\(tag)", testCase: self)
      h = ImmediateHarness(size: float2(700, 240), theme: theme, Self.findBars(Model()))
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "findbar-\(tag)", testCase: self)
      let editor = Self.makeEditor()
      h = ImmediateHarness(size: float2(420, 160), theme: theme, Self.editorScreen(editor))
      h.step(frames: 3)
      assertSnapshot(h.snapshot(), named: "editor-\(tag)", testCase: self)
    }
  }

  // MARK: Behaviour

  func testDisabledMenuItemNeverFires() {
    let m = Model()
    let h = ImmediateHarness(size: float2(260, 200)) { ui in
      ui.menuPanel {
        if ui.menuItem("Enabled") { m.fired.append("Enabled") }
        if ui.menuItem("Disabled", .disabled()) { m.fired.append("Disabled") }
        if ui.menuItem("Danger", role: .destructive) { m.fired.append("Danger") }
      }
    }
    h.tap("Disabled")
    h.tap("Enabled")
    h.tap("Danger")
    XCTAssertEqual(m.fired, ["Enabled", "Danger"])
  }

  func testFindBarActions() {
    let m = Model()
    let h = ImmediateHarness(size: float2(700, 120)) { ui in
      if let action = ui.findBar(
        query: &m.query, replacement: &m.replacement, matchCount: 4, current: 1,
        caseSensitive: &m.caseSensitive, wholeWord: &m.wholeWord, regex: &m.regex, showReplace: true
      ) { m.action = action }
    }
    XCTAssertNotNil(h.context.node(labelled: "2 of 4"))
    h.tap("Find")
    h.press(.return, characters: "\r")
    XCTAssertEqual(m.action, .next)
    h.tap("All")
    XCTAssertEqual(m.action, .replaceAll)
    h.tap("Replace")
    XCTAssertEqual(m.action, .replace)
    h.tap("Previous")
    XCTAssertEqual(m.action, .previous)
    h.tap("Aa")
    XCTAssertTrue(m.caseSensitive)
    h.tap("Done")
    XCTAssertEqual(m.action, .done)
  }

  func testFindBarNoResultsAndNoReplaceRow() {
    let h = ImmediateHarness(size: float2(700, 120)) { ui in
      var q = "zz", r = "", a = false, b = false, c = false
      _ = ui.findBar(query: &q, replacement: &r, matchCount: 0, current: 0, caseSensitive: &a, wholeWord: &b, regex: &c, showReplace: false)
    }
    XCTAssertNotNil(h.context.node(labelled: "No results"))
    XCTAssertNil(h.context.node(labelled: "All"))
  }

  func testEditorSearchMatches() {
    let editor = Self.makeEditor()
    editor.refreshSearch()
    XCTAssertEqual(editor.searchMatchCount, 3)
    editor.searchCaseSensitive = true
    editor.searchQuery = "OUT"
    editor.refreshSearch()
    XCTAssertEqual(editor.searchMatchCount, 0)
    editor.searchCaseSensitive = false
    editor.refreshSearch()
    XCTAssertEqual(editor.searchMatchCount, 3)
  }

  func testAlertOverlayStillWorks() {
    let m = Model()
    let h = ImmediateHarness(size: float2(360, 280)) { ui in
      ui.alert("Sure?", message: "Really.", isPresented: true, onDismiss: {}) {
        if ui.button("OK") { m.fired.append("OK") }
      }
    }
    h.tap("OK")
    XCTAssertEqual(m.fired, ["OK"])
  }

  /// Whitespace-only gaps between styled spans keep their width: one more space puts the next
  /// span one advance to the right.
  func testStyledGapsKeepTheirColumns() {
    func x(of text: String) -> (Float, Float) {
      let editor = ImmediateTextEditor(text: text, styler: SwiftStyler())
      nonisolated(unsafe) let box = editor
      let h = ImmediateHarness(size: float2(420, 80)) { ui in
        _ = ui.textEditor("Code", editor: box, .fill())
      }
      h.step(frames: 2)
      let advance = h.context.monospaceAdvance(.mono)
      return (h.rect("42")?.x ?? -1, advance)
    }
    let (tight, advance) = x(of: "let v =42")
    let (spaced, _) = x(of: "let v = 42")
    let (wide, _) = x(of: "let v =   42")
    XCTAssertGreaterThan(tight, 0)
    XCTAssertEqual(spaced - tight, advance, accuracy: 0.01)
    XCTAssertEqual(wide - tight, 3 * advance, accuracy: 0.01)
  }

  // MARK: Budget

  /// Release only: every card, a menu panel with roles, the find bar and an editor with search
  /// highlights allocate nothing in a steady frame.
  func testSteadyFramesAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let model = Model()
    let editor = Self.makeEditor()
    nonisolated(unsafe) let box = editor
    let cards = Self.cards(model)
    let menu = Self.menu
    let h = ImmediateHarness(size: float2(900, 1000), mode: .continuous) { ui in
      ui.vstack(.alignment(.topLeading)) {
        cards(ui)
        menu(ui)
        _ = ui.findBar(
          query: &model.query, replacement: &model.replacement, matchCount: 8, current: 1,
          caseSensitive: &model.caseSensitive, wholeWord: &model.wholeWord, regex: &model.regex, showReplace: true)
        _ = ui.textEditor("Code", editor: box, .frame(height: 140))
      }
    }
    h.step(frames: 10)
    let growths = ColumnStats.growths
    let graphics = h.graphics
    let input = h.input
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.content.update(size: h.size, input: input, graphics: graphics) }
    }) else { throw XCTSkip("the malloc zone can't be wrapped here") }
    let sanity = AllocationCounter.measure { _ = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
    XCTAssertEqual(count, 0, "a steady frame with the cards, find bar and search highlights allocates nothing")
    XCTAssertEqual(ColumnStats.growths, growths)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
