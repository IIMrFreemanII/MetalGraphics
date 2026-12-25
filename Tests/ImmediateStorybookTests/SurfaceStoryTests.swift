@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Lists, Forms and Surfaces groups' stories: each selects and draws in light and dark, each
/// play function passes, and a golden of every component's first story in both appearances.
final class SurfaceStoryTests: StorybookTestCase {
  private static let components = [
    "ListRow", "KindBadge", "InsertionLine", "Table", "Form",
    "Help", "Popover", "Menu", "MenuPanel", "ContextMenu", "Sheet", "Alert", "ConfirmationDialog", "Tooltip", "Scrim",
  ]

  private func stories(of component: String) -> [StoryID] {
    Catalog.shared.allStories.filter { $0.component == component }
  }

  private func show(_ id: StoryID, appearance: Int) throws {
    try StorybookAutomation.select(id.rawValue)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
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
    XCTAssertGreaterThanOrEqual(drawn, 2 * Self.components.count)
  }

  func testStoryNamesAreTheRetainedOnes() {
    let expected: [String: [String]] = [
      "ListRow": ["File", "Selected", "Problem", "Completion", "Outline"],
      "KindBadge": ["Struct", "Every kind"],
      "InsertionLine": ["Between rows"],
      "Table": ["People", "Marked"],
      "Form": ["Settings"],
      "Help": ["On a button"],
      "Popover": ["Card"],
      "Menu": ["Sort"],
      "MenuPanel": ["Edit"],
      "ContextMenu": ["On a row"],
      "Sheet": ["Go to line"],
      "Alert": ["Two actions", "Three actions"],
      "ConfirmationDialog": ["Discard"],
      "Tooltip": ["One line", "Hover card"],
      "Scrim": ["Over content"],
    ]
    for (component, names) in expected {
      XCTAssertEqual(self.stories(of: component).map(\.story), names, component)
    }
  }

  func testEveryPlayFunctionPasses() async throws {
    let catalog = Catalog.shared
    for component in Self.components {
      for id in self.stories(of: component) {
        let (_, story) = try XCTUnwrap(catalog.find(id))
        guard catalog.stories[story].play.count > 0 else { continue }
        _ = try await self.call("storybook.select", ["story": .string(id.rawValue)])
        let result = try await self.call("storybook.play")
        XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
      }
    }
  }

  func testListRowTapsAndTheTableSelectsAndSorts() async throws {
    try StorybookAutomation.select("ListRow/File")
    self.settle()
    try await self.tap("Greeter.swift")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "tapped Greeter.swift")

    try StorybookAutomation.select("Table/People")
    self.settle()
    try await self.tap("Row 1")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "selected")
    try await self.tap("Name")
    await self.expectShows("Ada")
  }

  func testMenuOpensAndChoosesAnItem() async throws {
    try StorybookAutomation.select("Menu/Sort")
    self.settle()
    try await self.tap("Sort")
    await self.expectShows("Reverse Order")
    try await self.tap("Date")
    XCTAssertEqual(Store.read { $0.args[option: MenuStory.selection] }, 1)
  }

  func testSurfaceCardsHaveRealButtons() async throws {
    try StorybookAutomation.select("Alert/Two actions")
    self.settle()
    try await self.tap("Delete")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "delete")
    try StorybookAutomation.select("Sheet/Go to line")
    self.settle()
    try await self.tap("Go")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "go")
    try StorybookAutomation.select("ConfirmationDialog/Discard")
    self.settle()
    try await self.tap("Discard Draft")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "discard")
  }

  // MARK: Goldens

  private func golden(_ component: String) throws {
    let first = try XCTUnwrap(self.stories(of: component).first, component)
    for (appearance, name) in [(1, "light"), (2, "dark")] {
      try self.show(first, appearance: appearance)
      assertSnapshot(self.window.snapshot(of: self.canvasRect), named: "\(component)-\(name)", testCase: self)
    }
  }

  func testGoldenListRow() throws { try self.golden("ListRow") }
  func testGoldenKindBadge() throws { try self.golden("KindBadge") }
  func testGoldenInsertionLine() throws { try self.golden("InsertionLine") }
  func testGoldenTable() throws { try self.golden("Table") }
  func testGoldenForm() throws { try self.golden("Form") }
  func testGoldenHelp() throws { try self.golden("Help") }
  func testGoldenPopover() throws { try self.golden("Popover") }
  func testGoldenMenu() throws { try self.golden("Menu") }
  func testGoldenMenuPanel() throws { try self.golden("MenuPanel") }
  func testGoldenContextMenu() throws { try self.golden("ContextMenu") }
  func testGoldenSheet() throws { try self.golden("Sheet") }
  func testGoldenAlert() throws { try self.golden("Alert") }
  func testGoldenConfirmationDialog() throws { try self.golden("ConfirmationDialog") }
  func testGoldenTooltip() throws { try self.golden("Tooltip") }
  func testGoldenScrim() throws { try self.golden("Scrim") }
}
