import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import Storybook
import XCTest

/// The Animation group: every story builds and idles at rest, Replay and `storybook.replay`
/// move the counter, and the scenes do what their names say.
final class AnimationStoryTests: StorybookTestCase {
  private var story: IDElement? {
    self.window.all(IDElement.self).first { $0.mounted && $0.id == AnyHashable(StoryFrame.storyID) }
  }

  /// The texts the story shows.
  private var storyTexts: [String] {
    guard let story = self.story else { return [] }
    return ElementInspector.snapshot(of: story).compactMap(\.text)
  }

  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookAutomation.commands[name], name)
    return try await command(arguments)
  }

  private var actionNames: [String] { self.model.actions.map(\.name) }

  func testEveryAnimationStoryBuildsAndIdlesAtRest() throws {
    let components = StoryRegistry.catalog().components.filter { $0.group == .animation }
    XCTAssertEqual(components.map(\.name), ["Curves", "Transitions", "StateChanges", "Keyframes", "AnimationStress"])
    for component in components {
      for story in component.stories {
        self.show(component.id(of: story))
        XCTAssertNotNil(self.story, "\(component.name)/\(story.name) builds")
        XCTAssertTrue(self.window.isIdle, "\(component.name)/\(story.name) idles at rest")
      }
    }
  }

  func testReplayButtonCountsAndLogs() throws {
    self.show(StoryID(component: "Curves", story: "Spring"))
    XCTAssertEqual(self.model.replays, 0)
    try self.window.tap("Replay")
    XCTAssertNotNil(self.app.settle())
    XCTAssertEqual(self.model.replays, 1)
    XCTAssertEqual(self.actionNames.first, "replayed")
    XCTAssertTrue(self.window.isIdle, "a play ends and the window idles")
  }

  func testReplayCommand() async throws {
    _ = try await run("storybook.select", ["story": "Curves/Spring"])
    var r = try await run("storybook.replay")
    XCTAssertEqual(r["replays"], 1)
    r = try await run("storybook.replay")
    XCTAssertEqual(r["replays"], 2)
    r = try await run("storybook.inspect")
    XCTAssertEqual(r["replays"], 2)
    XCTAssertNotNil(self.app.settle())

    _ = try await run("storybook.select", ["story": "Button/Styles"])
    do { _ = try await run("storybook.replay"); XCTFail("a Foundations story is not replayable") } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "not_replayable")
    }
  }

  func testTransitionsPlay() throws {
    self.show(StoryID(component: "Transitions", story: "Opacity"))
    XCTAssertTrue(self.storyTexts.contains("Card"))
    try self.window.tap("Hide")
    XCTAssertEqual(self.actionNames.first, "hidden")
    XCTAssertNotNil(self.app.settle())
    XCTAssertFalse(self.storyTexts.contains("Card"), "the card is gone once settled")
    XCTAssertTrue(self.storyTexts.contains("Show"))
    try self.window.tap("Show")
    XCTAssertEqual(self.actionNames.first, "shown")
    XCTAssertNotNil(self.app.settle())
    XCTAssertTrue(self.storyTexts.contains("Card"), "and back")
  }

  func testTransitionsReplayHidesThenShows() async throws {
    self.show(StoryID(component: "Transitions", story: "Scale"))
    _ = try await run("storybook.replay")
    self.app.advance(0.1)
    XCTAssertFalse(self.window.find(text: "Hide").isEmpty && self.window.find(text: "Show").isEmpty, "keeps its button")
    XCTAssertNotNil(self.app.settle())
    XCTAssertTrue(self.storyTexts.contains("Card"), "hidden, then shown again")
  }

  func testStateChangesList() throws {
    self.show(StoryID(component: "StateChanges", story: "List"))
    XCTAssertTrue(self.storyTexts.contains("Row 1"))
    XCTAssertFalse(self.storyTexts.contains("Row 4"))
    try self.window.tap("Append row")
    XCTAssertNotNil(self.app.settle())
    XCTAssertTrue(self.storyTexts.contains("Row 4"))
    XCTAssertEqual(self.actionNames.first, "appended")
    try self.window.tap("Remove first")
    XCTAssertNotNil(self.app.settle())
    XCTAssertFalse(self.storyTexts.contains("Row 1"))
    XCTAssertTrue(self.storyTexts.contains("Row 2"))
    XCTAssertEqual(self.actionNames.first, "removed")
  }

  func testStateChangesScopeAndWithAnimation() throws {
    self.show(StoryID(component: "StateChanges", story: "Scope"))
    try self.window.element(text: "Hover me").hover()
    XCTAssertEqual(self.actionNames.first, "hover")
    XCTAssertNotNil(self.app.settle())
    self.show(StoryID(component: "StateChanges", story: "withAnimation"))
    try self.window.tap("Grow")
    XCTAssertEqual(self.actionNames.first, "grew")
    try self.window.tap("Dim")
    XCTAssertEqual(self.actionNames.first, "dimmed")
    XCTAssertNotNil(self.app.settle())
    self.show(StoryID(component: "StateChanges", story: "Restyle"))
    // The story's own button, not the sidebar row of the same name.
    let button = try XCTUnwrap(self.window.find(text: "Restyle").first { $0.element.isInside(self.story!) })
    try button.tap()
    XCTAssertEqual(self.actionNames.first, "restyled")
    XCTAssertNotNil(self.app.settle())
  }

  func testStoryPlaysPass() throws {
    for id in [StoryID(component: "Curves", story: "Ease in out"), StoryID(component: "Transitions", story: "Opacity"),
               StoryID(component: "StateChanges", story: "Scope"), StoryID(component: "StateChanges", story: "withAnimation"),
               StoryID(component: "Keyframes", story: "Shake")] {
      self.show(id)
      let (_, story) = try XCTUnwrap(StoryRegistry.catalog().find(id))
      StoryPlayer.shared.run(story.play, self.window.context)
      self.app.advance(Double(story.play.count + 2) * StoryPlayer.stepDelay)
      XCTAssertNotNil(self.app.settle())
      XCTAssertEqual(self.model.playResults, Array(repeating: "pass", count: story.play.count), "\(id)")
    }
  }

  func testKeyframesPlayAndIdle() async throws {
    for effect in ["Shake", "Pop", "Pulse", "Icons"] {
      self.show(StoryID(component: "Keyframes", story: effect))
      _ = try await run("storybook.replay")
      XCTAssertNotNil(self.app.settle(), effect)
    }
  }

  func testCurvesRunningKeepsDrawingAndStoppedIdles() async throws {
    self.show(StoryID(component: "Curves", story: "Spring"))
    XCTAssertTrue(self.window.isIdle)
    _ = try await run("storybook.setArg", ["name": "running", "value": true])
    XCTAssertNil(self.app.settle(maxFrames: 30), "still drawing")
    self.app.step(frames: 120)
    XCTAssertFalse(self.window.isIdle, "running keeps the window drawing")
    _ = try await run("storybook.setArg", ["name": "running", "value": false])
    XCTAssertNotNil(self.app.settle(), "off, the window idles")
  }

  /// The stress story runs as it shows, for `frames` frames, then holds still with its
  /// statistics; Replay runs it again, and off it stands still.
  func testStressRunsAsItShowsThenRestsAndReplays() async throws {
    self.model.select(StoryID(component: "AnimationStress", story: "100"), in: StoryRegistry.catalog())
    self.app.step(frames: 40)
    XCTAssertFalse(self.window.isIdle, "the stress story moves its dots without a click")
    let fps = { self.window.shownTexts.contains { $0.hasPrefix("FPS ") && $0 != "FPS —" } }
    XCTAssertTrue(fps(), "\(self.window.shownTexts.filter { $0.contains("FPS") })")
    XCTAssertNotNil(self.app.settle(), "after its frames, the window idles")
    XCTAssertTrue(fps(), "at rest, the last statistics stay")
    _ = try await run("storybook.replay")
    self.app.step(frames: 5)
    XCTAssertFalse(self.window.isIdle, "Replay runs it again")
    _ = try await run("storybook.setArg", ["name": "running", "value": false])
    XCTAssertNotNil(self.app.settle(), "off, the window idles")
  }
}
