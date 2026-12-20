import Foundation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import ReactiveUI
import simd
import XCTest
import MetalGraphicsTesting

/// Runs the `ui-authoring` skill's examples (SkillExamples.swift) and keeps what the skill and
/// its docs say in step with the code: the quoted examples, the F codes the macro emits, the
/// paths they name, and the skill's length.
@MainActor
final class SkillExamplesTests: XCTestCase {

  // MARK: - The examples run

  func testComponentUpdatesOnlyWhatAStateFeeds() {
    let counter = Counter()
    let h = UIHarness(size: float2(320, 200)) { counter }
    tap("Add", h)
    XCTAssertEqual(counter.count, 1)
    XCTAssertTrue(texts(h).contains("Count: 1"))
    XCTAssertTrue(texts(h).contains("Tap Add"))
    counter.showsHint = false
    h.step()
    XCTAssertFalse(texts(h).contains("Tap Add"), "the if arm swapped out")
  }

  func testListMutationMethodsTouchOneRow() {
    let list = TodoList()
    let h = UIHarness(size: float2(320, 240)) { list }
    tap("Add", h)
    tap("Add", h)
    XCTAssertEqual(h.all(TodoRow.self).map(\.todo.title), ["Todo 1", "Todo 2"])
    let first = h.all(TodoRow.self)[0]
    first.done = true
    tap("Add", h)
    XCTAssertTrue(h.all(TodoRow.self)[0] === first, "an append keeps the rows already there, and their state")
    XCTAssertTrue(first.done)
    list.remove(list.todos[1])
    h.step()
    XCTAssertEqual(h.all(TodoRow.self).map(\.todo.title), ["Todo 1", "Todo 3"])
    XCTAssertTrue(texts(h).contains("2 to do"))
  }

  /// The recipe for a list over a model's array, and the trap the docs name: a changed item
  /// whose id did not change keeps its row.
  func testModelListMirrorsTheModelAndKeepsRowsByID() {
    let model = MemosModel()
    model.memos = [Memo(id: 1, title: "One")]
    let h = UIHarness(size: float2(320, 200)) { MemoList(model: model) }
    XCTAssertEqual(texts(h), ["One"])
    model.memos.append(Memo(id: 2, title: "Two"))
    h.step()
    XCTAssertEqual(texts(h), ["One", "Two"])
    model.memos[0].title = "Uno"
    h.step()
    XCTAssertEqual(texts(h), ["One", "Two"], "same id: the row built for it is kept")
    model.memos[0] = Memo(id: 3, title: "Uno")
    h.step()
    XCTAssertEqual(texts(h), ["Uno", "Two"], "a new id builds a new row")
  }

  func testSheetContentIsAComponentThatWritesBack() {
    let button = RenameButton()
    let h = UIHarness(size: float2(400, 300)) { button }
    tap("Rename…", h)
    XCTAssertNotNil(h.settle())
    guard let sheet = h.overlayAll(RenameSheet.self).first else { return XCTFail("no sheet") }
    XCTAssertEqual(sheet.draft, "Notes")
    sheet.draft = "Ideas"
    tap("Save", h, inOverlays: true)
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(button.name, "Ideas")
    XCTAssertFalse(button.renaming, "dismissing reports false to the binding")
    XCTAssertTrue(h.overlayAll(RenameSheet.self).isEmpty)
  }

  func testMenuItemsAreAHandlerMadeEachTimeItOpens() throws {
    let sorter = SortMenu()
    let h = UIHarness(size: float2(400, 300)) { sorter }
    XCTAssertNotNil(h.settle())
    let menu = try XCTUnwrap(h.first(Menu.self))
    XCTAssertNotNil(menu.items, "armed on mount")
    menu.open()
    XCTAssertNotNil(h.settle())
    let items = h.overlayAll(MenuItem.self)
    XCTAssertEqual(items.map(\.isChecked), [true, false, false], "made from the state when it opens")
    items[1].action?()
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(sorter.sort, "Date")
    XCTAssertTrue(h.all(Text.self).contains { $0.mounted && $0.text == "Sort: Date" }, "the title follows the state")

    // The context menu: its items are armed like the menu's, and reach the same state.
    sorter.reversed = true
    let context = try XCTUnwrap(h.first(ContextMenuElement.self))
    context.open()
    XCTAssertNotNil(h.settle())
    let reset = try XCTUnwrap(h.overlayAll(MenuItem.self).last)
    reset.action?()
    XCTAssertEqual(sorter.sort, "Name")
    XCTAssertFalse(sorter.reversed)

    // Unmounted, the handlers go, so the menus hold no closure over the component.
    sorter.unmount(h.context)
    XCTAssertNil(menu.items)
    XCTAssertNil(context.items)
  }

  func testMenuItemsFromAListTakeAMethodOrAnArray() throws {
    let recent = RecentMenu(files: ["a.txt", "b.txt"])
    let h = UIHarness(size: float2(400, 300)) { recent }
    XCTAssertNotNil(h.settle())
    // `items: self.recentItems`, a method: armed like a closure.
    let menu = try XCTUnwrap(h.first(Menu.self))
    menu.open()
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(h.overlayAll(MenuItem.self).count, 2, "one item per file")
    h.overlayAll(MenuItem.self).last?.action?()
    XCTAssertNotNil(h.settle())
    XCTAssertTrue(h.all(Text.self).contains { $0.mounted && $0.text == "b.txt" })

    // `.contextMenu { self.recentItems() }`: a builder closure that hands back an array.
    let context = try XCTUnwrap(h.first(ContextMenuElement.self))
    XCTAssertEqual(context.items?().count, 2)
    recent.unmount(h.context)
    XCTAssertNil(menu.items)
    XCTAssertNil(context.items)
  }

  func testElementSizesItselfAndRedrawsOnlyOnAChange() {
    let meter = Meter(0.25)
    let h = UIHarness(size: float2(200, 100)) { meter.frame(width: 150) }
    XCTAssertEqual(meter.getSize(), float2(150, 6), "the width offered, its own height")
    XCTAssertNotNil(h.settle())
    let renders = h.renders
    meter.setValue(0.25, h.context)
    h.step()
    XCTAssertEqual(h.renders, renders, "an unchanged value draws nothing")
    meter.setValue(0.75, h.context)
    h.step()
    XCTAssertEqual(h.renders, renders + 1)
    XCTAssertEqual(meter.value, 0.75)
  }

  func testHandBuiltFieldIsGivenItsValueBack() {
    let store = NameStore()
    let h = UIHarness(size: float2(320, 200)) { makeNameForm(store: store) }
    guard let field = h.first(TextField.self), let focusable = h.first(FocusableElement.self) else {
      return XCTFail("no field")
    }
    h.click(on: focusable)
    h.type("Ada")
    XCTAssertEqual(store.name, "Ada")
    XCTAssertEqual(field.text, "Ada", "the binding gave the field its value back")
    tap("Save", h)
    XCTAssertEqual(store.saved, ["Ada"])
  }

  // MARK: - The docs quote the examples

  /// Every fenced block after `<!-- skill-example: name -->` in the skill and the docs is the
  /// region of that name in SkillExamples.swift, line for line (indentation aside).
  func testQuotedExamplesMatchTheCompiledOnes() throws {
    let regions = try Self.regions()
    XCTAssertEqual(Set(regions.keys), ["component", "list", "model-list", "sheet", "menu", "menu-list", "element", "hand-built"])
    var quoted: Set<String> = []
    for file in try Self.quotingFiles() {
      let text = try String(contentsOf: file, encoding: .utf8)
      for (name, block) in Self.quotes(in: text) {
        quoted.insert(name)
        guard let region = regions[name] else {
          XCTFail("\(file.lastPathComponent) quotes '\(name)', which SkillExamples.swift does not have")
          continue
        }
        XCTAssertEqual(Self.normalized(block), Self.normalized(region), "\(file.lastPathComponent): '\(name)' differs from SkillExamples.swift")
      }
    }
    XCTAssertEqual(quoted, Set(regions.keys), "every example is quoted somewhere")
  }

  /// The skill's table of F codes is the macro's: no code missing, none retired.
  func testErrorTableListsExactlyTheCodesTheMacroEmits() throws {
    var emitted: Set<String> = []
    let plugin = Self.root.appendingPathComponent("Sources/ReactiveUIMacrosPlugin")
    for file in try FileManager.default.contentsOfDirectory(at: plugin, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      emitted.formUnion(Self.matches(#""(F\d+)""#, in: text))
    }
    let table = try String(contentsOf: Self.skill.appendingPathComponent("references/component.md"), encoding: .utf8)
    let listed = Set(Self.matches(#"(?m)^\| (F\d+) \|"#, in: table))
    XCTAssertFalse(emitted.isEmpty)
    XCTAssertEqual(listed, emitted, "references/component.md's table against the codes in Sources/ReactiveUIMacrosPlugin")
  }

  /// Every repository path the skill names exists, and every `CompileTimeState.md#fN` anchor too.
  func testPathsTheSkillNamesExist() throws {
    let anchors = try String(contentsOf: Self.root.appendingPathComponent("docs/CompileTimeState.md"), encoding: .utf8)
    for file in try Self.skillFiles() {
      let text = try String(contentsOf: file, encoding: .utf8)
      for path in Set(Self.matches(#"`(?:<MetalGraphics>/)?((?:Sources|Tests|docs|Tools|Examples|\.claude)/[A-Za-z0-9_./-]+?)`"#, in: text)) {
        XCTAssertTrue(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(path).path), "\(file.lastPathComponent) names \(path)")
      }
      for anchor in Set(Self.matches(#"CompileTimeState\.md#(f\d+)"#, in: text)) {
        XCTAssertTrue(anchors.contains("<a id=\"\(anchor)\"></a>"), "\(file.lastPathComponent) links to #\(anchor)")
      }
    }
  }

  func testSkillStaysShort() throws {
    let lines = try String(contentsOf: Self.skill.appendingPathComponent("SKILL.md"), encoding: .utf8)
      .split(separator: "\n", omittingEmptySubsequences: false).count
    XCTAssertLessThanOrEqual(lines, 160, "SKILL.md is the routing page; detail goes in references/")
  }

  // MARK: - Helpers

  private func texts(_ h: UIHarness) -> [String] {
    h.all(Text.self).map(\.text)
  }

  private func tap(_ title: String, _ h: UIHarness, inOverlays: Bool = false) {
    let buttons = inOverlays ? h.overlayAll(Button.self) : h.all(Button.self)
    guard let button = buttons.first(where: { $0.title?.text == title }) else { return XCTFail("no button \(title)") }
    var current: UIElement? = button
    while let element = current {
      if let hit = element as? HittableView { h.click(on: hit); return }
      current = (element as? SingleChildElement)?.child
    }
    XCTFail("no hittable in \(title)")
  }

  static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let skill = root.appendingPathComponent("ClaudePlugin/skills/ui-authoring")

  static func skillFiles() throws -> [URL] {
    let references = skill.appendingPathComponent("references")
    let files = try FileManager.default.contentsOfDirectory(at: references, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "md" }
    return [skill.appendingPathComponent("SKILL.md")] + files.sorted { $0.path < $1.path }
  }

  static func quotingFiles() throws -> [URL] {
    try skillFiles() + ["docs/CustomElements.md", "docs/CompileTimeState.md"].map { root.appendingPathComponent($0) }
  }

  /// The regions between `// skill-example: name` and `// end-skill-example`.
  static func regions() throws -> [String: String] {
    let source = try String(contentsOf: root.appendingPathComponent("Tests/MetalGraphicsLibTests/SkillExamples.swift"), encoding: .utf8)
    var regions: [String: String] = [:]
    var name: String?
    var lines: [Substring] = []
    for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.hasPrefix("// skill-example: ") {
        name = String(line.dropFirst("// skill-example: ".count))
        lines = []
      } else if line == "// end-skill-example", let current = name {
        regions[current] = lines.joined(separator: "\n")
        name = nil
      } else if name != nil {
        lines.append(line)
      }
    }
    return regions
  }

  /// `<!-- skill-example: name -->` followed by a fenced block.
  static func quotes(in text: String) -> [(String, String)] {
    var found: [(String, String)] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    var index = 0
    while index < lines.count {
      let line = lines[index].trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("<!-- skill-example: "), line.hasSuffix(" -->") {
        let name = String(line.dropFirst("<!-- skill-example: ".count).dropLast(" -->".count))
        var cursor = index + 1
        while cursor < lines.count, !lines[cursor].trimmingCharacters(in: .whitespaces).hasPrefix("```") { cursor += 1 }
        var body: [Substring] = []
        cursor += 1
        while cursor < lines.count, !lines[cursor].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
          body.append(lines[cursor])
          cursor += 1
        }
        found.append((name, body.joined(separator: "\n")))
        index = cursor
      }
      index += 1
    }
    return found
  }

  static func normalized(_ code: String) -> [String] {
    code.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  static func matches(_ pattern: String, in text: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      Range($0.range(at: 1), in: text).map { String(text[$0]) }
    }
  }
}
