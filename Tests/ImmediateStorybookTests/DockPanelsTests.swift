@testable import ImmediateStorybook
@testable import ImmediateUI
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import CoreGraphics
import XCTest
import MetalGraphicsTesting

/// The dock of the canvas and the addon panels: its default layout, the Inspector and the
/// Interactions panel (with the play functions), panels torn out into windows and the layout kept
/// across a relaunch.
final class DockPanelsTests: StorybookTestCase {
  private func show(_ story: String) throws {
    try StorybookAutomation.select(story)
    self.settle()
  }

  private func tabs() async -> [String: AutomationValue] {
    var found: [String: AutomationValue] = [:]
    for title in StoryDock.titles {
      if let tab = await self.items(title).first(where: { $0["type"].string == "Tab" && ($0["bounds"]["y"].number ?? 0) > 40 }) {
        found[title] = tab
      }
    }
    return found
  }

  private func items(in window: HeadlessWindow) -> [AutomationItem] {
    (window.renderer.content as? AutomationItemSource)?.automationItems() ?? []
  }

  private func tear(_ panel: String, into host: String = "main-window-1") {
    self.window.perform {
      _ = Store.dock.layout.move(.panel(panel), to: .newHost(host))
      Store.dock.layout.normalize()
    }
    self.window.renderer.content.invalidateRender()
    self.settle()
  }

  // MARK: Layout

  func testTheDefaultDockShowsTheCanvasAndTheFivePanelsAsTabs() async throws {
    let tabs = await self.tabs()
    XCTAssertEqual(Set(tabs.keys), Set(StoryDock.titles), "a tab each")
    let layout = Store.dock.layout
    XCTAssertEqual(layout.host("main")?.root?.panels, StoryDock.ids)
    XCTAssertEqual(layout.tabs(holding: "controls")?.selected, "controls", "Controls is shown")
    XCTAssertEqual(layout.tabs(holding: "controls")?.panels, Array(StoryDock.ids.dropFirst()))
    XCTAssertEqual(layout.tabs(holding: "canvas")?.panels, ["canvas"])
    XCTAssertEqual(tabs["Controls"]?["value"], 1)
    // The canvas is over the panels, two thirds of the room.
    let canvas = try XCTUnwrap(tabs["Canvas"]?["bounds"]["y"].number)
    let controls = try XCTUnwrap(tabs["Controls"]?["bounds"]["y"].number)
    XCTAssertLessThan(canvas, controls)
    await self.expectShows("Save", "the story is on the canvas")
    await self.expectShows("title", "and Controls under it")
    // The dock fills the room under the toolbar: no wider than the window.
    let room = self.dockRoom
    XCTAssertGreaterThan(room.z, 800)
    XCTAssertLessThanOrEqual(room.x + room.z, self.window.size.x + 0.5)
    XCTAssertLessThanOrEqual(room.y + room.w, self.window.size.y + 0.5)
  }

  func testTabsSwitchPanels() async throws {
    for title in ["Actions", "Source", "Inspector", "Interactions", "Controls"] {
      try await self.act("click", title, ["type": "Tab"])
      let id = title.lowercased()
      XCTAssertEqual(Store.dock.layout.tabs(holding: id)?.selected, id, title)
    }
    await self.expectShows("title")
  }

  func testTheLayoutIsWrittenOnChangeOnly() async throws {
    let before = Persistence.text(Persistence.Keys.dock)
    XCTAssertEqual(before, "", "the default is not written")
    try await self.act("click", "Source", ["type": "Tab"])
    let written = Persistence.text(Persistence.Keys.dock)
    XCTAssertFalse(written.isEmpty)
    XCTAssertEqual(try? JSONDecoder().decode(DockLayout.self, from: Data(written.utf8)), Store.dock.layout)
    self.settle()
    self.settle()
    XCTAssertEqual(Persistence.text(Persistence.Keys.dock), written, "idle frames write nothing more")
  }

  func testTheLayoutSurvivesARelaunch() async throws {
    try await self.act("click", "Inspector", ["type": "Tab"])
    self.window.perform {
      _ = Store.dock.layout.move(.panel("source"), to: .float("main", DockRect(x: 40, y: 40, width: 360, height: 220)))
      Store.dock.layout.normalize()
    }
    self.window.renderer.content.invalidateRender()
    self.settle()
    let kept = Store.dock.layout
    XCTAssertEqual(kept.host("main")?.floating.count, 1)
    self.relaunch()
    XCTAssertEqual(Store.dock.layout, kept, "the layout came back as it was left")
    XCTAssertEqual(Store.dock.layout.tabs(holding: "inspector")?.selected, "inspector")
    await self.expectShows("Floating Source", "and the floating panel is drawn")
  }

  func testTheCanvasTabHasNoCloseControl() async throws {
    let canvas = await self.items("Close Canvas")
    XCTAssertTrue(canvas.isEmpty, "the canvas cannot be closed")
    let controls = await self.items("Close Controls")
    XCTAssertFalse(controls.isEmpty, "the other tabs can")
    StoryDock.show("controls")
    Store.dock.layout.close(panel: "interactions")
    XCTAssertNotNil(Store.dock.layout.panels["canvas"])
  }

  func testAClosedPanelComesBackFromThePanelsMenuAndTheCommand() async throws {
    try await self.act("click", "Close Controls")
    self.settle()
    XCTAssertNil(Store.dock.layout.host(containing: "controls"), "it stays closed")
    XCTAssertTrue(StoryDock.isValid(Store.dock.layout))
    StoryCommands.showPanel("controls")
    self.settle()
    XCTAssertEqual(Store.dock.layout.tabs(holding: "controls")?.selected, "controls")
    XCTAssertEqual(Store.dock.layout.tabs(holding: "canvas")?.panels, ["canvas"])
    await self.expectShows("title", "Controls is drawn again")

    try await self.act("click", "Close Actions")
    self.settle()
    XCTAssertNil(Store.dock.layout.host(containing: "actions"))
    let state = try await self.call("storybook.showPanel", ["panel": "actions"])
    XCTAssertNotNil(state["story"]["id"].string)
    XCTAssertEqual(Store.dock.layout.tabs(holding: "actions")?.selected, "actions")
    XCTAssertEqual(Store.dock.layout.tabs(holding: "actions")?.id, Store.dock.layout.tabs(holding: "source")?.id, "beside the others")
  }

  func testAPanelComesBackAlongTheBottomWhenItsGroupIsGone() async throws {
    for id in StoryDock.ids.dropFirst() { Store.dock.layout.close(panel: id) }
    self.settle()
    StoryCommands.showPanel("source")
    self.settle()
    XCTAssertNotNil(Store.dock.layout.host(containing: "source"))
    XCTAssertTrue(StoryDock.isValid(Store.dock.layout))
  }

  func testAStoredLayoutWithoutTheCanvasOpensWithTheDefault() async throws {
    Store.dock.layout.close(panel: "canvas")
    Persistence.setDock(Store.dock.layout)
    XCTAssertFalse(StoryDock.isValid(Store.dock.layout))
    self.relaunch()
    XCTAssertNotNil(Store.dock.layout.host(containing: "canvas"), "Canvas is back")
    XCTAssertEqual(Store.dock.layout, StoryDock.defaultLayout())
  }

  func testResetLayoutRestoresTheDefault() async throws {
    try await self.act("click", "Inspector", ["type": "Tab"])
    XCTAssertNotEqual(Store.dock.layout, StoryDock.defaultLayout())
    _ = try await self.call("storybook.resetLayout")
    XCTAssertEqual(Store.dock.layout, StoryDock.defaultLayout())
    let state = try await self.call("storybook.showPanel", ["panel": "actions"])
    XCTAssertNotNil(state["story"]["id"].string)
    XCTAssertEqual(Store.dock.layout.tabs(holding: "actions")?.selected, "actions")
    do { _ = try await self.call("storybook.showPanel", ["panel": "nope"]); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument")
    }
  }

  // MARK: Tear-out

  func testATornOutPanelRunsInAWindowOfItsOwnAndDocksBackOnClose() async throws {
    self.tear("actions")
    let torn = try XCTUnwrap(self.app.presentation(over: self.window), "the detached host got a window")
    let inTorn = self.items(in: torn).compactMap(\.label)
    XCTAssertTrue(inTorn.contains("Clear"), "Actions runs there: \(inTorn)")
    let tabs = await self.tabs()
    XCTAssertNil(tabs["Actions"], "and its tab left the main window")
    // The same state, and woken when it changes (a click in the main window would not land: the
    // torn-out window is a sheet over it).
    Store.edit { $0.actions.append("tapped Save") }
    self.settle()
    XCTAssertTrue(self.items(in: torn).compactMap(\.label).contains("tapped Save"), "the torn-out Actions lists it: \(self.items(in: torn).compactMap(\.label))")
    torn.close()
    self.settle()
    XCTAssertNil(self.app.presentation(over: self.window))
    XCTAssertEqual(Store.dock.layout.host(containing: "actions")?.id, "main", "docked back")
    let after = await self.tabs()
    XCTAssertNotNil(after["Actions"])
  }

  func testATornOutLayoutIsKeptAndReopensItsWindow() async throws {
    self.tear("source")
    XCTAssertNotNil(self.app.presentation(over: self.window))
    self.relaunch()
    let torn = try XCTUnwrap(self.app.presentation(over: self.window), "the window came back")
    XCTAssertEqual(Store.dock.layout.host(containing: "source")?.isDetached, true)
    XCTAssertFalse(self.items(in: torn).isEmpty)
  }

  // MARK: Inspector

  func testTheInspectorListsTheStorysNodes() async throws {
    try self.show("Button/Bordered")
    XCTAssertEqual(Store.read { $0.inspector.count }, 0, "nothing is snapshotted while the panel is hidden")
    try await self.act("click", "Inspector", ["type": "Tab"])
    self.settle()
    let model = Store.read { $0.inspector }
    XCTAssertGreaterThan(model.count, 1)
    let labels = Store.read { $0.inspector.labels }
    let save = try XCTUnwrap(labels.firstIndex(of: "Save"), "a node labelled Save: \(labels)")
    XCTAssertEqual(Store.read { $0.inspector.snapshot.role[save] }, .button)
    await self.expectShows("\(model.count) nodes")
    await self.expectShows("text", "its kind")
    let rows = await self.items("Row \(save)")
    XCTAssertEqual(rows.count, 1, "its row")
    let state = try await self.call("storybook.inspect")
    XCTAssertEqual(state["inspector"], .number(Double(model.count)))
  }

  func testAClickOnARowOutlinesTheNodeOnTheCanvas() async throws {
    try self.show("Button/Bordered")
    try await self.act("click", "Inspector", ["type": "Tab"])
    self.settle()
    let save = try XCTUnwrap(Store.read { $0.inspector.labels }.firstIndex(of: "Save"))
    let before = self.window.snapshot(of: self.canvasRect)
    XCTAssertNil(Store.read { $0.inspector.selectedRect })
    try await self.act("click", "Row \(save)")
    self.settle()
    let rect = try XCTUnwrap(Store.read { $0.inspector.selectedRect }, "the row is selected")
    XCTAssertEqual(Store.read { $0.inspector.snapshot.rect[save] }, rect)
    let after = self.window.snapshot(of: self.canvasRect)
    XCTAssertNotEqual(after.dataProvider?.data as Data?, before.dataProvider?.data as Data?, "the canvas draws the outline")
    // A pixel of the stroke's top edge, in the canvas crop, is the accent colour; one inside is not.
    let origin = self.canvasRect.origin
    let scale = Float(after.width) / self.canvasRect.size.x
    func pixel(_ x: Float, _ y: Float) -> [UInt8] {
      let data = after.dataProvider!.data! as Data
      let px = Int((x - origin.x) * scale), py = Int((y - origin.y) * scale)
      let i = py * after.bytesPerRow + px * (after.bitsPerPixel / 8)
      return Array(data[i ..< i + 3])
    }
    let accent = float4.accent
    let edge = pixel(rect.x + rect.z / 2, rect.y + 0.5)
    XCTAssertGreaterThan(Int(edge.max()!) - Int(edge.min()!), 30, "a coloured line on the edge, not the button's grey: \(edge) vs \(accent)")
    assertSnapshot(after, named: "ButtonBorderedInspected", testCase: self)
    // Another story starts over.
    try self.show("Toggle/On")
    XCTAssertNil(Store.read { $0.inspector.selectedRect }, "a new story clears the selection")
  }

  func testGoldens() async throws {
    try self.show("Button/Bordered")
    assertSnapshot(self.window.snapshot(of: HeadlessRect(origin: .zero, size: self.window.size)), named: "WindowDefaultDock", testCase: self)
    try await self.act("click", "Inspector", ["type": "Tab"])
    self.settle()
    assertSnapshot(self.window.snapshot(of: self.panelsRect), named: "InspectorPanel", testCase: self)
    try self.show("Toggle/On")
    try await self.act("click", "Interactions", ["type": "Tab"])
    assertSnapshot(self.window.snapshot(of: self.panelsRect), named: "InteractionsBefore", testCase: self)
    try await self.tap("Run")
    self.settle()
    assertSnapshot(self.window.snapshot(of: self.panelsRect), named: "InteractionsPassed", testCase: self)
    Store.edit { s in
      Player.start(&s)
      s.args[bool: ToggleStory.disabled] = true
      s.previous = s.args
    }
    self.settle()
    assertSnapshot(self.window.snapshot(of: self.panelsRect), named: "InteractionsFailed", testCase: self)
  }

  func testInspectingTheLightCopyInBoth() async throws {
    try self.show("Toggle/On")
    _ = try await self.call("storybook.setAppearance", ["appearance": "both"])
    try await self.act("click", "Inspector", ["type": "Tab"])
    self.settle()
    let both = Store.read { $0.inspector.labels }.filter { $0 == "Show line numbers" }.count
    _ = try await self.call("storybook.setAppearance", ["appearance": "auto"])
    self.settle()
    let one = Store.read { $0.inspector.labels }.filter { $0 == "Show line numbers" }.count
    XCTAssertGreaterThan(one, 0)
    XCTAssertEqual(both, one, "Both lists one copy's nodes, the light one")
  }

  func testTheInspectorDoesNotSnapshotAfterItIsHidden() async throws {
    try self.show("Button/Bordered")
    try await self.act("click", "Inspector", ["type": "Tab"])
    self.settle()
    let n = Store.read { $0.inspector.count }
    XCTAssertGreaterThan(n, 0)
    XCTAssertTrue(Store.read { $0.inspectorWanted })
    try await self.act("click", "Controls", ["type": "Tab"])
    self.settle()
    self.settle()
    XCTAssertFalse(Store.read { $0.inspectorWanted || $0.snapshotWanted }, "no frame asks for a snapshot any more")
  }

  // MARK: Interactions and play

  func testEveryStoryWithStepsPassesItsPlayFunctionHeadlessly() async throws {
    let catalog = Catalog.shared
    var played = 0
    for id in catalog.allStories {
      let (_, story) = catalog.find(id)!
      guard catalog.stories[story].play.count > 0 else { continue }
      _ = try await self.call("storybook.select", ["story": .string(id.rawValue)])
      let result = try await self.call("storybook.play")
      XCTAssertEqual(result["passed"], true, "\(id): \(result["results"])")
      XCTAssertEqual(result["finished"], true, "\(id)")
      XCTAssertEqual(result["steps"], .number(Double(catalog.stories[story].play.count)), "\(id)")
      XCTAssertEqual(result["results"].array?.compactMap(\.string), Array(repeating: "pass", count: Int(catalog.stories[story].play.count)), "\(id)")
      played += 1
    }
    XCTAssertGreaterThanOrEqual(played, 3, "Button Bordered, Toggle On and Disabled")
  }

  func testPlayResetsTheArgsAndLogsWhatTheClickDid() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    _ = try await self.call("storybook.setArg", ["name": "isOn", "value": false])
    let result = try await self.call("storybook.play")
    XCTAssertEqual(result["passed"], true, "\(result["results"])")
    XCTAssertEqual(Store.read { $0.args[bool: ToggleStory.isOn] }, false, "the story's own on, then the click turned it off")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "isOn changed")
    let state = try await self.call("storybook.inspect")
    XCTAssertEqual(state["play"].array?.count, 3)
  }

  func testAFailedExpectationReportsItsReasonAndEndsTheRun() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    // The story's toggle is disabled after the run began, so the click does nothing.
    Store.edit { s in
      Player.start(&s)
      s.args[bool: ToggleStory.disabled] = true
      s.previous = s.args
    }
    self.settle()
    let results = Store.read { $0.play.results }
    XCTAssertEqual(results, ["pass", "isOn is true", ""], "the failing step says why; the rest did not run")
    XCTAssertFalse(Store.read { $0.play.running })
    XCTAssertTrue(Store.read { $0.play.failed })
    try await self.act("click", "Interactions", ["type": "Tab"])
    await self.expectShows("Failed at step 2")
    await self.expectShows("isOn is true")
  }

  func testAMissingNodeFailsAfterItWaited() async throws {
    _ = try await self.call("storybook.select", ["story": "Button/Bordered"])
    // Its title no longer says "Save": the click finds nothing.
    Store.edit { s in
      Player.start(&s)
      s.args[text: ButtonStory.title] = "Other"
      s.previous = s.args
    }
    self.settle()
    XCTAssertEqual(Store.read { $0.play.results }.first, "no “Save” in the story")
  }

  func testTheInteractionsPanelListsStepsAndRunsThem() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    try await self.act("click", "Interactions", ["type": "Tab"])
    await self.expectShows("3 steps")
    await self.expectShows("click “Show line numbers”")
    await self.expectShows("expect isOn = false")
    await self.expectShows("expect action “isOn changed”")
    try await self.tap("Run")
    self.settle()
    await self.expectShows("Passed")
    XCTAssertEqual(Store.read { $0.play.results }, ["pass", "pass", "pass"])
    // A story with no steps says so.
    _ = try await self.call("storybook.select", ["story": "Toggle/Off"])
    await self.expectShows("No play function")
    await self.expectShows("This story has no play function.")
    let run = await self.items("Run").first
    XCTAssertEqual(run?["enabled"], false)
    do { _ = try await self.call("storybook.play"); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument")
    }
  }

  func testPlayDrivesTheLightCopyInBoth() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    _ = try await self.call("storybook.setAppearance", ["appearance": "both"])
    let result = try await self.call("storybook.play")
    XCTAssertEqual(result["passed"], true, "\(result["results"])")
  }

  func testPlayInAZoomedStoryFailsAsItTakesNoInput() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    _ = try await self.call("storybook.zoom", ["to": "in"])
    let result = try await self.call("storybook.play")
    XCTAssertEqual(result["passed"], false, "a story that takes no input cannot be clicked")
  }

  func testChangingTheStoryStopsARun() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    Store.edit { Player.start(&$0) }
    _ = try await self.call("storybook.select", ["story": "Button/Bordered"])
    XCTAssertFalse(Store.read { $0.play.running })
  }

  /// A torn-out panel's window floats beside the main one and blocks nothing: the play runs.
  func testPlayWithAPanelTornOutStillRuns() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    self.tear("actions")
    let result = try await self.call("storybook.play")
    XCTAssertEqual(result["passed"], true, "\(result["results"])")
  }

  func testPlayWhileTheCanvasIsInAnotherWindowSaysSo() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    self.tear("canvas")
    let result = try await self.call("storybook.play")
    XCTAssertEqual(result["passed"], false)
    XCTAssertEqual(result["results"].array?.first?.string, "the canvas is in another window")
  }
}
