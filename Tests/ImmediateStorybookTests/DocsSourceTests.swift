@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Source panel and the Docs page: what they show for a story, how they follow the args, and
/// that a Docs specimen is its own copy of the story.
final class DocsSourceTests: StorybookTestCase {
  private func show(_ story: String, _ edit: (inout StorybookState) -> Void = { _ in }) throws {
    try StorybookAutomation.select(story)
    Store.edit { edit(&$0) }
    self.settle()
  }

  private var sourceText: String { Store.read { $0.source.text } }

  // MARK: Source

  func testSourceTabShowsTheSnippetAndFollowsTheArgs() async throws {
    try self.show("Button/Bordered")
    try await self.tap("Source")
    XCTAssertEqual(self.sourceText, "if ui.button(\"Save\") { save() }")
    await self.expectShows("\"Save\"", "the editor draws the snippet")
    _ = try await self.call("storybook.setArg", ["name": "title", "value": "Go"])
    XCTAssertEqual(self.sourceText, "if ui.button(\"Go\") { save() }")
    await self.expectShows("\"Go\"")
    try await self.tap("Controls")
    let hidden = await self.shows("\"Go\"")
    XCTAssertFalse(hidden, "Controls shows no source")
  }

  func testSourceIsReadOnly() async throws {
    try self.show("Button/Bordered")
    try await self.tap("Source")
    let before = self.sourceText
    let editor = Store.read { $0.source.editor }
    XCTAssertFalse(editor.isEditable)
    XCTAssertFalse(editor.showsLineNumbers)
    self.window.click(at: float2(600, 900))
    self.window.type("zzz")
    self.settle()
    XCTAssertEqual(self.sourceText, before)
  }

  func testSourceGolden() throws {
    try self.show("Button/Bordered")
    StoryDock.show("source")
    Store.wake()
    self.settle()
    let image = self.window.snapshot(of: self.panelsRect)
    assertSnapshot(image, named: "ButtonBorderedSource", testCase: self)
  }

  // MARK: Docs

  func testDocsForToggle() async throws {
    try self.show("Toggle/On")
    let r = try await self.call("storybook.setMode", ["mode": "docs"])
    XCTAssertEqual(r["mode"], "docs")
    for label in ["Toggle", "A switch with a label; a click anywhere on the row flips it.", "Props", "Stories",
                  "Sources/ImmediateUI/Widgets/Controls.swift", "On", "Off", "Disabled", "label", "isOn", "disabled",
                  "Its label.", "On or off: a binding.", "String", "Bool", "Show line numbers"] {
      await self.expectShows(label)
    }
    // Four stories, each drawn light and dark, plus none from the canvas.
    let toggles = await self.items("Show line numbers").filter { $0["type"].string == "Toggle" }
    XCTAssertEqual(toggles.count, 8, "two specimens per story")
    let cache = Store.read { $0.docs }
    XCTAssertEqual(cache.snippets.map(\.text), [
      "ui.toggle(\"Show line numbers\", isOn: &isOn)", "ui.toggle(\"Show line numbers\", isOn: &isOn)",
      "ui.toggle(\"Show line numbers\", isOn: &isOn)", "ui.toggle(\"Show line numbers\", isOn: &isOn)",
    ])
    let docsSnippets = await self.items("\"Show line numbers\"")
    XCTAssertEqual(docsSnippets.count, 5, "four snippets and the label arg's default in the props table")
  }

  func testASpecimenIsItsOwnCopy() async throws {
    try self.show("Toggle/On")
    _ = try await self.call("storybook.setMode", ["mode": "docs"])
    let before = try await self.call("storybook.inspect")
    let toggles = await self.items("Show line numbers").filter { $0["type"].string == "Toggle" }
    let first = try XCTUnwrap(toggles.first)
    let b = first["bounds"]
    self.window.click(at: float2(Float(try XCTUnwrap(b["x"].number) + XCTUnwrap(b["width"].number) / 2),
                                 Float(try XCTUnwrap(b["y"].number) + XCTUnwrap(b["height"].number) / 2)))
    self.settle()
    self.settle()
    let cache = Store.read { $0.docs }
    XCTAssertFalse(cache.args[0][bool: 1], "the first story's specimen turned off")
    let after = try await self.call("storybook.inspect")
    XCTAssertEqual(after["args"], before["args"], "the selected story's args are as they were")
    XCTAssertEqual(after["actions"], 0, "nothing logged")
    XCTAssertEqual(Store.read { $0.actions.count }, 0)
  }

  /// Docs records only the stories near the scroll view: a long page's last story is not built
  /// until it scrolls near.
  func testDocsRecordsOnlyTheStoriesInView() async throws {
    try self.show("AnimatedIcon/Every glyph")
    _ = try await self.call("storybook.setMode", ["mode": "docs"])
    self.settle()
    let headlines = { (name: String) async -> Bool in
      await self.items(name).contains { $0["type"].string == "Text" && $0["bounds"]["x"].number.map { $0 < 400 } == true }
    }
    let first = await headlines("Every glyph")
    var last = await headlines("Problems")
    XCTAssertTrue(first, "the first story is in view")
    XCTAssertFalse(last, "the last story is not built yet")
    let point = float2(self.window.size.x / 2, self.window.size.y / 2)
    // A page at a time, as a trackpad would move it.
    for _ in 0 ..< 40 where !last {
      self.window.scroll(by: float2(0, -300), at: point)
      self.settle()
      last = await headlines("Problems")
    }
    XCTAssertTrue(last, "the last story is built once near")
  }

  func testDocsModeSurvivesARelaunch() async throws {
    _ = try await self.call("storybook.setMode", ["mode": "docs"])
    relaunch()
    let r = try await self.call("storybook.inspect")
    XCTAssertEqual(r["mode"], "docs")
    await self.expectShows("Props")
  }

  func testDocsGolden() throws {
    try self.show("Toggle/On")
    Store.edit { $0.setMode(1) }
    self.settle()
    assertSnapshot(self.window.snapshot(of: HeadlessRect(origin: float2(0, 0), size: self.window.size)), named: "ToggleDocs", testCase: self)
  }
}
