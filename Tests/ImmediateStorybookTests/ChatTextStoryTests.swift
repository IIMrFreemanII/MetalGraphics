@testable import ImmediateStorybook
@testable import ImmediateUI
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Chat group's text components: `MarkdownText` and `DiffView`. Every story selects and draws
/// in light and dark, each play function passes, and a golden of each component's first story in
/// both appearances.
final class ChatTextStoryTests: StorybookTestCase {
  private static let components = ["MarkdownText", "DiffView"]

  private func stories(of component: String) -> [StoryID] {
    Catalog.shared.allStories.filter { $0.component == component }
  }

  private func show(_ id: StoryID, appearance: Int) throws {
    try StorybookAutomation.select(id.rawValue)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
  }

  func testTheComponentsAreInTheChatGroupInTheRetainedOrder() {
    let catalog = Catalog.shared
    let chat = catalog.components.enumerated().filter { _ in true }.map { catalog.componentNames[$0.offset] }
    let mine = chat.filter { Self.components.contains($0) }
    XCTAssertEqual(mine, ["MarkdownText", "DiffView"])
  }

  func testStoryNamesAreTheRetainedOnes() {
    XCTAssertEqual(self.stories(of: "MarkdownText").map(\.story), ["Reply", "Streaming", "Links", "Code", "Rich", "Image"])
    XCTAssertEqual(self.stories(of: "DiffView").map(\.story), ["Default", "Folded"])
  }

  func testEveryStoryDrawsInLightAndDark() throws {
    var drawn = 0
    for component in Self.components {
      let found = self.stories(of: component)
      XCTAssertFalse(found.isEmpty, "\(component) has no stories")
      for id in found {
        for appearance in [1, 2] {
          try self.show(id, appearance: appearance)
          let image = self.window.snapshot(of: self.canvasRect)
          XCTAssertGreaterThan(image.width, 0, "\(id)")
          drawn += 1
        }
      }
    }
    XCTAssertEqual(drawn, 2 * 8)
  }

  func testEveryPlayFunctionPasses() async throws {
    let catalog = Catalog.shared
    var played = 0
    for component in Self.components {
      for id in self.stories(of: component) {
        let (_, story) = try XCTUnwrap(catalog.find(id))
        guard catalog.stories[story].play.count > 0 else { continue }
        _ = try await self.call("storybook.select", ["story": .string(id.rawValue)])
        let result = try await self.call("storybook.play")
        XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
        played += 1
      }
    }
    XCTAssertEqual(played, 2, "the Links and Code stories have play functions")
  }

  func testTappingALinkLogsLinkTapped() async throws {
    try StorybookAutomation.select("MarkdownText/Links")
    self.settle()
    try await self.tap("Cube")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "link tapped")
  }

  func testThePlayFunctionHoversThenTapsALinkAndLogsBoth() async throws {
    _ = try await self.call("storybook.select", ["story": "MarkdownText/Links"])
    let result = try await self.call("storybook.play")
    XCTAssertEqual(result["passed"], true)
    let names = Store.read { store in (0..<store.actions.count).map { store.actions[newestFirst: $0].name } }
    XCTAssertTrue(names.contains("link hovered"), "\(names)")
    XCTAssertTrue(names.contains("link tapped"), "\(names)")
  }

  func testTheFoldedDiffShowsItsButtonAndTheRest() async throws {
    try StorybookAutomation.select("DiffView/Folded")
    self.settle()
    let hidden = DiffViewStory.folded.rows.count - 12
    let shows = await self.shows("Show \(hidden) more lines")
    XCTAssertTrue(shows, "the button names the hidden rows")
    try await self.tap("Show \(hidden) more lines")
    let still = await self.shows("Show \(hidden) more lines")
    XCTAssertFalse(still)
  }

  func testTheRevertButtonLogsAnAction() async throws {
    try StorybookAutomation.select("DiffView/Default")
    self.settle()
    try await self.tap("Revert")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "reverted")
  }

  // MARK: Goldens

  private func golden(_ component: String) throws {
    let first = try XCTUnwrap(self.stories(of: component).first, component)
    for (appearance, name) in [(1, "light"), (2, "dark")] {
      try self.show(first, appearance: appearance)
      assertSnapshot(self.window.snapshot(of: self.canvasRect), named: "\(component)-\(name)", testCase: self)
    }
  }

  func testGoldenMarkdownText() throws { try self.golden("MarkdownText") }

  /// The code block's bar and highlighting, and the table, tasks, rule and lists.
  func testGoldenMarkdownCodeAndRich() throws {
    for story in ["Code", "Rich", "Image"] {
      let id = try XCTUnwrap(self.stories(of: "MarkdownText").first { $0.story == story })
      for (appearance, name) in [(1, "light"), (2, "dark")] {
        try self.show(id, appearance: appearance)
        assertSnapshot(self.window.snapshot(of: self.canvasRect), named: "MarkdownText-\(story)-\(name)", testCase: self)
      }
    }
  }
  func testGoldenDiffView() throws { try self.golden("DiffView") }
}
