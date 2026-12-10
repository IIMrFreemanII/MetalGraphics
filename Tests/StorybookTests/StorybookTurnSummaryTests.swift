import MetalGraphicsAgent
@testable import Storybook
import XCTest

/// The Storybook's rules for the checks a turn's summary expects.
@MainActor
final class StorybookTurnSummaryTests: XCTestCase {
  private func tools(_ files: [String]) -> [String] {
    StorybookAgentHost.rules(changedFiles: files).map(\.tool)
  }

  func testSwiftSourcesWantABuildAndTheAffectedTests() {
    let expected = StorybookAgentHost.rules(changedFiles: ["Sources/Storybook/StorybookModel.swift"])
    XCTAssertEqual(expected.map(\.tool), ["build", "run_tests"])
    XCTAssertEqual(expected[1].arguments, ["affected": true])
    XCTAssertEqual(tools(["Tests/StorybookTests/StorybookChatTests.swift"]), ["build", "run_tests"])
  }

  func testTheLibraryAndTheStoriesWantGoldens() {
    XCTAssertEqual(tools(["Sources/MetalGraphicsLib/Controls/Button.swift"]), ["build", "run_tests", "golden_compare"])
    XCTAssertEqual(tools(["Sources/Storybook/Stories/ButtonStories.swift"]), ["build", "run_tests", "golden_compare"])
  }

  func testTheImmediateUIWantsParity() {
    XCTAssertEqual(tools(["Sources/ImmediateUI/Button.swift"]), ["build", "run_tests", "parity_compare"])
    XCTAssertEqual(tools(["Sources/ImmediateStorybook/Stories.swift"]), ["build", "run_tests", "parity_compare"])
    let both = StorybookAgentHost.rules(changedFiles: ["Sources/MetalGraphicsLib/A.swift", "Sources/ImmediateUI/B.swift"])
    XCTAssertEqual(both.map(\.tool), ["build", "run_tests", "golden_compare", "parity_compare"])
    XCTAssertEqual(both[2].arguments, [:])
    XCTAssertEqual(both[3].arguments, [:])
  }

  func testOtherFilesWantNothing() {
    XCTAssertEqual(tools([]), [])
    XCTAssertEqual(tools(["docs/Storybook.md", "Package.swift", "Sources/Storybook/Resources/data.json"]), [])
  }
}
