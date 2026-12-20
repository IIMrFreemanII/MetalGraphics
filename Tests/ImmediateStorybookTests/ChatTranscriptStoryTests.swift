@testable import ImmediateStorybook
@testable import ImmediateUI
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The ChatTranscript stories: each draws in light and dark, the play function passes, and a
/// golden of the first story in each appearance.
final class ChatTranscriptStoryTests: StorybookTestCase {
  private var stories: [StoryID] { Catalog.shared.allStories.filter { $0.component == "ChatTranscript" } }

  private func show(_ id: StoryID, appearance: Int) throws {
    try StorybookAutomation.select(id.rawValue)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
  }

  func testTheStoriesHaveTheRetainedNames() {
    XCTAssertEqual(self.stories.map(\.story), ["Pinned", "Streaming", "Scrolled up"])
  }

  func testEveryStoryDrawsAndThePlayFunctionPasses() async throws {
    for id in self.stories {
      for appearance in [1, 2] {
        try self.show(id, appearance: appearance)
        XCTAssertGreaterThan(self.window.snapshot(of: self.canvasRect).width, 0, "\(id)")
      }
    }
    _ = try await self.call("storybook.select", ["story": "ChatTranscript/Scrolled up"])
    let result = try await self.call("storybook.play")
    XCTAssertEqual(result["passed"], true, "\(result["results"])")
  }

  func testGolden() throws {
    let first = try XCTUnwrap(self.stories.first)
    for (appearance, name) in [(1, "light"), (2, "dark")] {
      try self.show(first, appearance: appearance)
      assertSnapshot(self.window.snapshot(of: self.canvasRect), named: "ChatTranscript-\(name)", testCase: self)
    }
  }
}
