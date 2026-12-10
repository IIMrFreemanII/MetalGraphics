import MetalGraphicsAgent
@testable import Storybook
import XCTest

/// The Storybook's sweep templates and the items they run over.
@MainActor
final class StorybookSweepTests: XCTestCase {
  func testTheTemplatesExist() {
    let templates = StorybookAgentHost().sweepTemplates
    XCTAssertEqual(templates.map(\.id), ["stories-vs-boards", "goldens", "immediate-parity"])
    XCTAssertEqual(templates.map(\.batch), [5, 10, 5])
    XCTAssertEqual(templates.first?.title, "Every story against its board")
    XCTAssertTrue(templates.allSatisfy { !$0.prompt.isEmpty })
  }

  func testStoriesAndGoldensSweepEveryStory() {
    let host = StorybookAgentHost()
    let stories = StoryRegistry.catalog().components.flatMap { c in c.stories.map { AgentReference.story(c.name, $0.name) } }
    XCTAssertFalse(stories.isEmpty)
    XCTAssertEqual(host.sweepItems(template: "goldens"), stories)
    XCTAssertEqual(host.sweepItems(template: "stories-vs-boards"), stories)
  }

  func testImmediateParitySweepsEveryComponent() {
    let items = StorybookAgentHost().sweepItems(template: "immediate-parity")
    XCTAssertFalse(items.isEmpty)
    XCTAssertTrue(items.allSatisfy { $0.kind == .component })
    XCTAssertEqual(items.count, StoryRegistry.catalog().components.count)
    XCTAssertEqual(StorybookAgentHost().sweepItems(template: "nope"), [])
  }
}
