@testable import ImmediateStorybook
@testable import ImmediateUI
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The Animation group: every story records, lays out and idles at rest; Replay and
/// `storybook.replay` move the counter and play; the Transitions, StateChanges and Curves scenes do
/// what they show; each component's first story has a golden in both looks.
final class AnimationStoryTests: StorybookTestCase {
  private static let components = ["Curves", "Transitions", "StateChanges", "Keyframes", "AnimationStress"]
  private static let storyCounts = [5, 6, 4, 4, 3]

  private var animationStories: [StoryID] {
    Catalog.shared.allStories.filter { Self.components.contains($0.component) }
  }

  private func canvasImage() -> CGImage { self.window.snapshot(of: self.canvasRect) }

  private func show(_ story: String, appearance: Int = 1) throws {
    try StorybookAutomation.select(story)
    Store.edit { $0.setAppearance(appearance) }
    self.settle()
  }

  /// Clicks the control with this label in the canvas (the topmost: a story's own name also labels
  /// its sidebar row) and runs two frames, so what it starts is still moving.
  private func clickAndStep(_ label: String) async throws {
    let found = await self.items(label)
    let top = try XCTUnwrap(found.min { ($0["bounds"]["y"].number ?? 0) < ($1["bounds"]["y"].number ?? 0) }, label)
    let b = top["bounds"]
    let point = float2(Float(b["x"].number ?? 0) + Float(b["width"].number ?? 0) / 2, Float(b["y"].number ?? 0) + Float(b["height"].number ?? 0) / 2)
    self.window.click(at: point)
    self.app.step(frames: 2)
  }

  /// The biggest distance any node of the window is drawn from where it was laid out by a slide
  /// or a transition's move.
  private func drawnOffset() throws -> Float {
    let content = try XCTUnwrap(self.window.renderer.content as? ImmediateContent)
    return self.window.perform {
      let n = content.context.nodes
      var most: Float = 0
      for i in 0 ..< n.count where n.effect[i] >= 0 {
        let o = n.effects[Int(n.effect[i])].offset
        most = max(most, abs(o.x), abs(o.y))
      }
      return most
    }
  }

  // MARK: The group

  func testTheGroupHasTheComponentsAndStories() {
    let catalog = Catalog.shared
    for (name, count) in zip(Self.components, Self.storyCounts) {
      let c = catalog.componentNames.firstIndex(of: name)
      XCTAssertNotNil(c, name)
      guard let c else { continue }
      XCTAssertEqual(catalog.components[c].group, .animation, name)
      XCTAssertEqual(Int(catalog.components[c].stories.count), count, name)
    }
    XCTAssertEqual(catalog.componentNames.filter { Self.components.contains($0) }, Self.components, "in order")
    XCTAssertEqual(StoryGroup.allCases[1], .animation, "right after Foundations")
  }

  func testEveryStoryRecordsLaysOutAndIdlesAtRest() throws {
    XCTAssertEqual(self.animationStories.count, Self.storyCounts.reduce(0, +))
    for id in self.animationStories {
      for appearance in [1, 2, 3] {
        try StorybookAutomation.select(id.rawValue)
        Store.edit { $0.setAppearance(appearance) }
        XCTAssertNotNil(self.app.settle(), "\(id) never went idle at rest")
        XCTAssertTrue(self.app.isIdle, "\(id) asks for frames at rest")
        XCTAssertGreaterThan(self.canvasImage().width, 0, "\(id)")
      }
    }
  }

  func testEveryPlayFunctionPasses() async throws {
    let catalog = Catalog.shared
    var played = 0
    for id in self.animationStories {
      let (_, story) = catalog.find(id)!
      guard catalog.stories[story].play.count > 0 else { continue }
      _ = try await self.call("storybook.select", ["story": .string(id.rawValue)])
      let result = try await self.call("storybook.play")
      XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
      played += 1
    }
    XCTAssertEqual(played, 5)
  }

  // MARK: Replay

  func testReplayCountsLogsAndPlaysThenIdles() async throws {
    try self.show("Curves/Spring")
    XCTAssertEqual(Store.read { $0.replays }, 0)
    try await self.clickAndStep("Replay")
    XCTAssertEqual(Store.read { $0.replays }, 1)
    XCTAssertEqual(Store.read { $0.actions.newestName }, "replayed")
    XCTAssertFalse(self.app.isIdle, "the play asks for frames")
    self.settle()
    try await self.tap("Replay")
    XCTAssertEqual(Store.read { $0.replays }, 2)
  }

  func testReplayCommandAndItsError() async throws {
    try self.show("Curves/Spring")
    var r = try await self.call("storybook.replay")
    XCTAssertEqual(r["replays"], 1)
    r = try await self.call("storybook.replay")
    XCTAssertEqual(r["replays"], 2)
    r = try await self.call("storybook.inspect")
    XCTAssertEqual(r["replays"], 2)
    try StorybookAutomation.select("Button/Styles")
    do { _ = try await self.call("storybook.replay"); XCTFail("a Foundations story replays") } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "not_replayable")
    }
    XCTAssertEqual(Store.read { $0.replays }, 2)
  }

  func testReplayPlaysTheCurveThenItRests() async throws {
    try self.show("Curves/Ease in out")
    _ = try await self.call("storybook.replay")
    // It plays: the frames come until it ends, then the window sleeps.
    XCTAssertNotNil(self.app.settle())
    XCTAssertTrue(self.app.isIdle)
  }

  func testRunningKeepsFramesComingAndOffIdles() async throws {
    try self.show("Curves/Spring")
    try StorybookAutomation.setArg("running", true)
    self.app.step(frames: 120)
    XCTAssertFalse(self.app.isIdle, "a looping curve asks for frames")
    try StorybookAutomation.setArg("running", false)
    self.settle()
    XCTAssertTrue(self.app.isIdle)
  }

  // MARK: Transitions

  func testTransitionsHideThenShow() async throws {
    try self.show("Transitions/Opacity")
    await self.expectShows("Card")
    try await self.tap("Hide")
    await self.expectShows("Show", "the button reads Show while the card is gone")
    let gone = await self.shows("Card")
    XCTAssertFalse(gone, "the card is gone once it settles")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "hidden")
    await self.expectShows("Below the card")
    try await self.tap("Show")
    await self.expectShows("Card")
    await self.expectShows("Hide")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "shown")
  }

  func testReplayHidesThenShowsTheCard() async throws {
    try self.show("Transitions/Move")
    Store.edit { $0.replay() }
    self.app.step(frames: 5)
    await self.expectShows("Show", "replay hides the card first")
    self.settle()
    await self.expectShows("Card", "then shows it again")
  }

  func testTheRowBelowTheCardSlidesWhenItGoes() async throws {
    try self.show("Transitions/Scale")
    XCTAssertEqual(try self.drawnOffset(), 0)
    try await self.clickAndStep("Hide")
    XCTAssertGreaterThan(try self.drawnOffset(), 0.5, "the row below is drawn away from where it is laid out")
    self.settle()
    XCTAssertEqual(try self.drawnOffset(), 0, "and settles")
  }

  // MARK: StateChanges

  func testListAppendAddsARow() async throws {
    try self.show("StateChanges/List")
    for row in ["Row 1", "Row 2", "Row 3"] { await self.expectShows(row) }
    let none = await self.shows("Row 4")
    XCTAssertFalse(none)
    try await self.tap("Append row")
    await self.expectShows("Row 4")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "appended")
  }

  func testListRemoveFirstRemovesRowOneAndTheRestSlide() async throws {
    try self.show("StateChanges/List")
    XCTAssertEqual(try self.drawnOffset(), 0)
    try await self.clickAndStep("Remove first")
    XCTAssertGreaterThan(try self.drawnOffset(), 0.5, "a row is drawn away from where it is laid out for a frame")
    self.settle()
    XCTAssertEqual(try self.drawnOffset(), 0, "then settles")
    let first = await self.shows("Row 1")
    XCTAssertFalse(first)
    await self.expectShows("Row 2")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "removed")
  }

  func testWithAnimationAndRestyleLogTheirChanges() async throws {
    try self.show("StateChanges/withAnimation")
    try await self.tap("Grow")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "grew")
    try await self.tap("Grow")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "shrank")
    try await self.tap("Dim")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "dimmed")
    try self.show("StateChanges/Restyle")
    try await self.tapTopmost("Restyle")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "restyled")
    XCTAssertTrue(self.app.isIdle)
  }

  // MARK: Keyframes, stress

  func testKeyframesReplayPlaysAndSettles() async throws {
    for story in ["Keyframes/Shake", "Keyframes/Pop", "Keyframes/Pulse", "Keyframes/Icons"] {
      try self.show(story)
      _ = try await self.call("storybook.replay")
      XCTAssertNotNil(self.app.settle(), story)
    }
  }

  /// The stress story runs as it shows, for `frames` frames, then holds still with its
  /// statistics; Replay runs it again, and off it stands still.
  func testStressRunsAsItShowsThenRestsAndReplays() async throws {
    try StorybookAutomation.select("AnimationStress/100")
    self.app.step(frames: 40)
    XCTAssertFalse(self.app.isIdle, "the stress story moves its dots without a click")
    await self.expectShows("FPS 60")
    self.settle()
    await self.expectShows("FPS 60", "at rest, the last statistics stay")
    try await self.clickAndStep("Replay")
    XCTAssertFalse(self.app.isIdle, "Replay runs it again")
    try StorybookAutomation.setArg("running", false)
    self.settle()
    XCTAssertTrue(self.app.isIdle)
  }

  func testStressCountsItsDots() async throws {
    try self.show("AnimationStress/1 000")
    await self.expectShows("Dots 1000")
    _ = try await self.call("storybook.setArg", ["name": "count", "value": 250])
    self.settle()
    await self.expectShows("Dots 250")
  }

  // MARK: Goldens

  func testFirstStoryGoldens() throws {
    for component in Self.components {
      let id = try XCTUnwrap(self.animationStories.first { $0.component == component })
      for (appearance, name) in [(1, "Light"), (2, "Dark")] {
        try self.show(id.rawValue, appearance: appearance)
        assertSnapshot(self.canvasImage(), named: "\(component)\(name)", testCase: self)
      }
    }
  }
}

/// A story's own state belongs to one app's replay counter. A new app (a relaunch, the next test)
/// starts it afresh even when its counter lands at the address of the one freed before it, as it
/// often does in a release build: an `ObjectIdentifier` there kept the last test's hidden card.
final class StoryStateOwnerTests: XCTestCase {
  func testANewAppsCounterStartsTheStateAfreshEvenAtAFreedOnesAddress() {
    let state = ImmediateStorybook.AnimationState()
    let log = ActionLog()
    var addressReused = false
    var previous: ObjectIdentifier?
    for _ in 0 ..< 50 {
      // The counter of an app, freed when the app goes (`Store.reset`).
      let counter = ReplayCounter()
      if ObjectIdentifier(counter) == previous { addressReused = true }
      previous = ObjectIdentifier(counter)
      state.begin(StoryEnv(log: log, replays: counter, revision: 0))
      XCTAssertTrue(state.shown, "each app starts with the card shown")
      state.shown = false
    }
    XCTAssertNotEqual(ReplayCounter().generation, ReplayCounter().generation)
    print("StoryStateOwnerTests: a counter landed at a freed one's address: \(addressReused)")
  }
}
