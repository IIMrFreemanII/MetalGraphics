@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The CompletionList, StatusBar, ChatMessage, ThinkingBlock, ApprovalCard, ChoiceCard, InlinePrompt and MentionPopup
/// stories: each selects and draws in light and dark, each play function passes, a golden of every
/// component's first story in both appearances, and a tap that logs its action.
final class ChatBasicsStoryTests: StorybookTestCase {
  private static let components = ["CompletionList", "StatusBar", "ChatMessage", "ThinkingBlock", "ApprovalCard", "ChoiceCard", "InlinePrompt", "MentionPopup"]

  private func stories(of component: String) -> [StoryID] {
    Catalog.shared.allStories.filter { $0.component == component }
  }

  private func show(_ id: StoryID, appearance: Int) throws {
    try StorybookAutomation.select(id.rawValue)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
  }

  func testTheCatalogHasTheComponentsWithTheRetainedStoryNamesInOrder() {
    let expected: [String: [String]] = [
      "CompletionList": ["Candidates"],
      "StatusBar": ["Default", "Problem"],
      "ChatMessage": ["Assistant", "User", "System", "Rewound", "Streaming", "Actions"],
      "ThinkingBlock": ["Open", "Streaming", "Closed", "Empty"],
      "ApprovalCard": ["Pending", "Allowed", "Allowed for the turn", "Denied"],
      "ChoiceCard": ["Single choice", "Several, with descriptions", "Other answer", "Answered", "Cancelled"],
      "InlinePrompt": ["Idle", "Running", "Diff Proposal", "Values Proposal"],
      "MentionPopup": ["Groups", "Second row", "Filtered", "No matches"],
    ]
    for name in Self.components {
      XCTAssertEqual(self.stories(of: name).map(\.story), expected[name], name)
    }
  }

  func testEveryStoryDrawsInLightAndDark() throws {
    var drawn = 0
    for component in Self.components {
      for id in self.stories(of: component) {
        for appearance in [1, 2] {
          try self.show(id, appearance: appearance)
          let image = self.window.snapshot(of: self.canvasRect)
          XCTAssertGreaterThan(image.width, 0, "\(id)")
          drawn += 1
        }
      }
    }
    XCTAssertGreaterThanOrEqual(drawn, 2 * 23)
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
    XCTAssertEqual(
      played, 8, "ChatMessage/Actions, ThinkingBlock/Closed, ApprovalCard/Pending, ChoiceCard/Single choice, InlinePrompt/Running, Diff Proposal, Values Proposal, MentionPopup/Second row")
  }

  // MARK: Interactions

  func testClickingACompletionRowLogsThePick() async throws {
    try StorybookAutomation.select("CompletionList/Candidates")
    self.settle()
    try await self.tap("precondition(_:)")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "picked")
  }

  func testTheStatusBarShowsItsArgs() async throws {
    try StorybookAutomation.select("StatusBar/Problem")
    self.settle()
    await self.expectShows("The file changed on disk.")
    await self.expectShows("Greeter.swift")
  }

  func testChatMessageShowsItsRolesAndTheRewoundTurn() async throws {
    try StorybookAutomation.select("ChatMessage/User")
    self.settle()
    await self.expectShows("sent mid-turn")
    await self.expectShows("Make the cube red and move it left.")
    try StorybookAutomation.select("ChatMessage/System")
    self.settle()
    await self.expectShows("Conversation compacted")
    try StorybookAutomation.select("ChatMessage/Rewound")
    self.settle()
    await self.expectShows("Done. The cube is red now.")
  }

  func testTheThinkingBlockOpensOnATap() async throws {
    try StorybookAutomation.select("ThinkingBlock/Closed")
    self.settle()
    try await self.tap("Thought for 4 s \u{00B7} ~250 tokens")
    XCTAssertEqual(Store.read { $0.args[bool: ThinkingBlockStory.expanded] }, true)
    await self.expectShows("The cube is at the origin. Moving it left means a negative x, so I will set x to -2 and leave y and z.")
  }

  func testAnApprovalButtonLogsTheDecision() async throws {
    try StorybookAutomation.select("ApprovalCard/Pending")
    self.settle()
    try await self.tap("Allow for This Turn")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "decision")
    try StorybookAutomation.select("ApprovalCard/Denied")
    self.settle()
    await self.expectShows("Denied")
  }

  func testAnInlinePromptShowsEachStateAndLogsItsButtons() async throws {
    try StorybookAutomation.select("InlinePrompt/Idle")
    self.settle()
    await self.expectShows("Send")
    try StorybookAutomation.select("InlinePrompt/Running")
    self.settle()
    await self.expectShows("Reading Scene.metal")
    try await self.tap("Stop")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "stop")
    try StorybookAutomation.select("InlinePrompt/Diff Proposal")
    self.settle()
    await self.expectShows("Open in Chat")
    try await self.tap("Open in Chat")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "open in chat")
    try StorybookAutomation.select("InlinePrompt/Values Proposal")
    self.settle()
    await self.expectShows("position.x")
    try await self.tap("Accept")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "accept")
  }

  func testAMentionRowLogsTheChoice() async throws {
    try StorybookAutomation.select("MentionPopup/Groups")
    self.settle()
    try await self.tap("Fill Light")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "chose")
    try StorybookAutomation.select("MentionPopup/Filtered")
    self.settle()
    await self.expectShows("Key Light")
  }

  // MARK: Goldens

  private func golden(_ component: String) throws {
    let first = try XCTUnwrap(self.stories(of: component).first, component)
    for (appearance, name) in [(1, "light"), (2, "dark")] {
      try self.show(first, appearance: appearance)
      assertSnapshot(self.window.snapshot(of: self.canvasRect), named: "\(component)-\(name)", testCase: self)
    }
  }

  func testGoldenCompletionList() throws { try self.golden("CompletionList") }
  func testGoldenStatusBar() throws { try self.golden("StatusBar") }
  func testGoldenChatMessage() throws { try self.golden("ChatMessage") }
  func testGoldenThinkingBlock() throws { try self.golden("ThinkingBlock") }
  func testGoldenApprovalCard() throws { try self.golden("ApprovalCard") }
  func testGoldenChoiceCard() throws { try self.golden("ChoiceCard") }
  func testGoldenInlinePrompt() throws { try self.golden("InlinePrompt") }
  func testGoldenMentionPopup() throws { try self.golden("MentionPopup") }
}
