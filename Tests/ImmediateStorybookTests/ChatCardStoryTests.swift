@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Chat group's chips and cards (`ReferenceChip`, `ToolCallCard`, `PlanChecklist`,
/// `ChatComposer`): each story selects and draws in light and dark, each play function passes,
/// a click reaches the story's action log, and a golden of every component's first story.
final class ChatCardStoryTests: StorybookTestCase {
  private static let components = ["ToolCallCard", "PlanChecklist", "ChatComposer", "ReferenceChip"]

  private func stories(of component: String) -> [StoryID] {
    Catalog.shared.allStories.filter { $0.component == component }
  }

  private func show(_ id: StoryID, appearance: Int) throws {
    try StorybookAutomation.select(id.rawValue)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
  }

  func testTheCatalogHasTheCardsWithTheRetainedStoryNames() {
    let expected: [String: [String]] = [
      "ToolCallCard": ["Succeeded", "Expanded", "Running", "Waiting", "Failed", "Denied", "Cancelled"],
      "PlanChecklist": ["Default", "Done", "Not started"],
      "ChatComposer": ["Empty", "Typing", "Running", "Drop target"],
      "ReferenceChip": ["Chips", "Renamed", "Deleted", "Removable"],
    ]
    for (component, names) in expected {
      XCTAssertEqual(self.stories(of: component).map(\.story), names, component)
    }
    // The group's order is the retained one.
    let order = Catalog.shared.componentNames.filter { Self.components.contains($0) }
    XCTAssertEqual(order, Self.components)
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
    XCTAssertEqual(drawn, 2 * 18)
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
    XCTAssertEqual(played, 2)
  }

  // MARK: Interactions

  func testReferenceChipTapsAndRemoves() async throws {
    try StorybookAutomation.select("ReferenceChip/Removable")
    self.settle()
    try await self.tap("Cube")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "tapped")
    try await self.tap("Remove Cube")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "removed")
    try StorybookAutomation.select("ReferenceChip/Deleted")
    self.settle()
    await self.expectShows("Deleted in this turn")
  }

  func testToolCallCardOpensAndCloses() async throws {
    try StorybookAutomation.select("ToolCallCard/Succeeded")
    self.settle()
    let closed = await self.shows("Arguments")
    XCTAssertFalse(closed)
    try await self.tap("update_objects")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "expanded changed")
    XCTAssertTrue(Store.read { $0.args[bool: ToolCallCardStory.expanded] })
    await self.expectShows("Arguments")
    await self.expectShows("1 object updated")
  }

  func testPlanChecklistCountsFromItsArg() async throws {
    try StorybookAutomation.select("PlanChecklist/Default")
    self.settle()
    await self.expectShows("1 of 4")
    _ = try await self.call("storybook.setArg", ["name": "done", "value": 4])
    await self.expectShows("4 of 4")
  }

  func testComposerSendsStopsAndGreysSend() async throws {
    try StorybookAutomation.select("ChatComposer/Typing")
    self.settle()
    try await self.tap("Send")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "send")
    try await self.tap("Claude Sonnet")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "model menu")
    try StorybookAutomation.select("ChatComposer/Running")
    self.settle()
    try await self.tap("Stop")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "stop")
    try StorybookAutomation.select("ChatComposer/Empty")
    self.settle()
    let before = Store.read { $0.actions.count }
    try await self.tap("Send")
    XCTAssertEqual(Store.read { $0.actions.count }, before, "a disabled Send reports nothing")
    let stop = await self.shows("Stop")
    XCTAssertFalse(stop, "Stop shows only while running")
  }

  // MARK: Goldens

  private func golden(_ component: String) throws {
    let first = try XCTUnwrap(self.stories(of: component).first, component)
    for (appearance, name) in [(1, "light"), (2, "dark")] {
      try self.show(first, appearance: appearance)
      assertSnapshot(self.window.snapshot(of: self.canvasRect), named: "\(component)-\(name)", testCase: self)
    }
  }

  func testGoldenToolCallCard() throws { try self.golden("ToolCallCard") }
  func testGoldenPlanChecklist() throws { try self.golden("PlanChecklist") }
  func testGoldenChatComposer() throws { try self.golden("ChatComposer") }
  func testGoldenReferenceChip() throws { try self.golden("ReferenceChip") }
}
