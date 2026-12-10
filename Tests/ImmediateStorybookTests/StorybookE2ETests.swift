@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import XCTest

/// The Storybook driven as a user would: picking stories in the sidebar, editing controls, using
/// the story, and a relaunch. By label, through the automation backend.
final class StorybookE2ETests: StorybookTestCase {
  private func item(_ label: String, type: String? = nil) async -> AutomationValue? {
    await self.items(label).first { type == nil || $0["type"].string == type }
  }

  private func bounds(_ item: AutomationValue?) -> (x: Double, y: Double, w: Double, h: Double)? {
    guard let b = item?["bounds"], let x = b["x"].number, let y = b["y"].number, let w = b["width"].number, let h = b["height"].number else {
      return nil
    }
    return (x, y, w, h)
  }

  // Every story, in four slices of the catalog: a slice is a test of its own, so a sharded run
  // (`Tools/test.py`) runs them at once. Each story's first frames are most of the cost.
  func testEveryStoryRecordsAndLaysOutInLightAndDark1() async throws { try await self.everyStoryRecordsAndLaysOut(slice: 0) }
  func testEveryStoryRecordsAndLaysOutInLightAndDark2() async throws { try await self.everyStoryRecordsAndLaysOut(slice: 1) }
  func testEveryStoryRecordsAndLaysOutInLightAndDark3() async throws { try await self.everyStoryRecordsAndLaysOut(slice: 2) }
  func testEveryStoryRecordsAndLaysOutInLightAndDark4() async throws { try await self.everyStoryRecordsAndLaysOut(slice: 3) }

  private func everyStoryRecordsAndLaysOut(slice: Int, of slices: Int = 4) async throws {
    let all = Catalog.shared.allStories
    let stories = all[(all.count * slice / slices) ..< (all.count * (slice + 1) / slices)]
    XCTAssertFalse(stories.isEmpty)
    let width = Double(self.window.size.x), height = Double(self.window.size.y)
    for appearance in [Appearance.light, .dark] {
      self.app.setAppearance(appearance)
      self.settle()
      for id in stories {
        Store.edit { $0.select(id) }
        self.settle()
        await self.expectShows("\(id.component) — \(id.story)", "\(id) in \(appearance): the bar's title")
        // Something of the story is on the canvas, inside the window.
        let canvasItems = try await self.allItems().filter {
          guard let b = self.bounds($0), let type = $0["type"].string else { return false }
          return ["Button", "Toggle", "TextField"].contains(type) && b.x > 240 && b.y > 40 && b.y < height - 240
        }
        XCTAssertFalse(canvasItems.isEmpty, "\(id) in \(appearance): the story shows no control")
        for item in canvasItems {
          let b = try XCTUnwrap(self.bounds(item))
          XCTAssertLessThanOrEqual(b.x + b.w, width + 1, "\(id) in \(appearance): inside the window")
          XCTAssertGreaterThan(b.w, 0)
        }
      }
    }
  }

  func testTheSidebarOpensAComponentAndPicksAStory() async throws {
    XCTAssertEqual(self.selection(), StoryID(component: "Button", story: "Styles"))
    let hiddenBefore = await !self.shows("Off")
    XCTAssertTrue(hiddenBefore, "a closed component lists no stories")
    try await self.tap("Toggle")
    XCTAssertEqual(self.selection(), StoryID(component: "Button", story: "Styles"), "opening a component only opens it, as retained")
    await self.expectShows("Off")
    try await self.tap("Off")
    XCTAssertEqual(self.selection(), StoryID(component: "Toggle", story: "Off"))
    await self.expectShows("Toggle — Off", "the bar's title")
    let toggle = await self.item("Show line numbers", type: "Toggle")
    XCTAssertEqual(toggle?["value"], false, "Off shows the toggle off")
    // Clicking the component again closes it, the shown story kept.
    try await self.tap("Toggle")
    XCTAssertEqual(self.selection(), StoryID(component: "Toggle", story: "Off"))
    let closed = await !self.shows("Off")
    XCTAssertTrue(closed)
  }

  /// Opening a component animates as in the retained sidebar: the rows below slide down by its
  /// stories while they fade in, and it settles to idle; closing slides them back and removes them.
  func testOpeningAndClosingAComponentAnimates() async throws {
    let names = Catalog.shared.componentNames
    let index = try XCTUnwrap(names.firstIndex(of: "Toggle"))
    let below = names[index + 1]
    let count = Catalog.shared.components[index].stories.range.count
    func rowY() async throws -> Double {
      let found = await self.item(below, type: "ListRow")
      return try XCTUnwrap(self.bounds(found), below).y
    }
    // A real press and release, a frame each: the backend's click would settle the animation.
    func click() async throws {
      let found = await self.item("Toggle", type: "ListRow")
      let b = try XCTUnwrap(self.bounds(found), "the Toggle row")
      self.window.click(at: float2(Float(b.x + b.w / 2), Float(b.y + b.h / 2)))
      // A couple of frames into the 0.18 s animation.
      self.app.step(frames: 2)
    }
    let closedY = try await rowY()
    let openY = closedY + Double(count) * Double(Sidebar.rowHeight)

    try await click()
    let opening = try await rowY()
    XCTAssertGreaterThan(opening, closedY + 0.5, "the row below has started to slide")
    XCTAssertLessThan(opening, openY - 0.5, "and not yet arrived")
    self.settle()
    let opened = try await rowY()
    XCTAssertEqual(opened, openY, accuracy: 0.5)
    await self.expectShows("Off", "its stories show")
    XCTAssertTrue(self.window.isIdle, "settled, the sidebar is idle")

    try await click()
    let closing = try await rowY()
    XCTAssertLessThan(closing, openY - 0.5, "the row below slides back up")
    XCTAssertGreaterThan(closing, closedY + 0.5)
    self.settle()
    let closed = try await rowY()
    XCTAssertEqual(closed, closedY, accuracy: 0.5)
    let gone = await !self.shows("Off")
    XCTAssertTrue(gone, "closed, its stories are gone")
  }

  func testSearchFiltersTheSidebar() async throws {
    try await self.act("type", "Search Stories", ["text": "text"])
    XCTAssertEqual(Store.read { $0.search }, "text")
    await self.expectShows("TextField")
    let others = await self.shows("Toggle")
    XCTAssertFalse(others, "only TextField matches")
    await self.expectShows("Filled", "a search opens what it finds")
    let none = await self.shows("Button")
    XCTAssertFalse(none)
    Store.edit { $0.search = "zzz" }
    self.settle()
    await self.expectShows("No stories match “zzz”")
    Store.edit { $0.search = "fil" }
    self.settle()
    await self.expectShows("Filled", "a story's name matches too")
    await self.expectShows("TextField", "under its component")
    let rest = await self.shows("Search")
    XCTAssertFalse(rest, "and not its other stories")
  }

  /// Opening a component or picking a story far down the sidebar keeps the sidebar where it was
  /// scrolled to: the rows are one scroll view with a fixed id.
  func testOpeningAComponentKeepsTheSidebarsScrollPosition() async throws {
    // Short enough that the sidebar's rows overflow with every component closed.
    self.window.resize(to: float2(1280, 420))
    Store.edit { $0.expanded = Array(repeating: false, count: $0.expanded.count) }
    self.settle()
    let unscrolledItem = await self.item("TextField", type: "ListRow")
    let unscrolled = try XCTUnwrap(self.bounds(unscrolledItem))
    // Scroll down until the TextField row sits in the upper part of the window, room for its
    // stories below it: the catalog's length decides how far that is.
    var before = unscrolled
    var steps = 0
    while before.y > 200, steps < 200 {
      self.window.scroll(by: float2(0, -40), at: float2(60, 300))
      self.settle()
      let scrolledItem = await self.item("TextField", type: "ListRow")
      before = try XCTUnwrap(self.bounds(scrolledItem), "scrolled to the TextField row")
      steps += 1
    }
    XCTAssertLessThan(before.y, 420, "in view")
    XCTAssertLessThan(before.y, unscrolled.y, "and the sidebar did scroll")
    try await self.tap("TextField")
    let afterItem = await self.item("TextField", type: "ListRow")
    let after = try XCTUnwrap(self.bounds(afterItem))
    XCTAssertEqual(after.y, before.y, accuracy: 1, "opening the component kept the sidebar where it was")
    XCTAssertNotEqual(self.selection().component, "TextField", "opening it picks no story")
    try await self.tap("Filled")
    let pickedItem = await self.item("TextField", type: "ListRow")
    let picked = try XCTUnwrap(self.bounds(pickedItem))
    XCTAssertEqual(picked.y, before.y, accuracy: 1, "picking a story kept it too")
    XCTAssertEqual(self.selection(), StoryID(component: "TextField", story: "Filled"))
  }

  func testEditingAnArgThroughACommandChangesTheCanvas() async throws {
    _ = try await self.call("storybook.select", ["story": "Button/Bordered"])
    await self.expectShows("Save")
    _ = try await self.call("storybook.setArg", ["name": "title", "value": "Save All"])
    await self.expectShows("Save All", "the canvas shows the new title")
    let saved = await !self.shows("Save")
    XCTAssertTrue(saved, "and not the old")
    // Controls shows it too.
    let field = await self.item("title", type: "TextField")
    XCTAssertEqual(field?["value"], "Save All")
    _ = try await self.call("storybook.setArg", ["name": "disabled", "value": true])
    let button = await self.item("Save All", type: "Button")
    XCTAssertEqual(button?["enabled"], false)
  }

  func testTypingInControlsEditsTheStoryAndKeepsFocus() async throws {
    _ = try await self.call("storybook.select", ["story": "Button/Bordered"])
    let revision = Store.read { $0.revision }
    try await self.act("click", "title")
    self.window.type(" All")
    self.settle()
    XCTAssertEqual(Store.read { $0.args[text: 0] }, "Save All", "typed after what the field holds")
    await self.expectShows("Save All", "the story shows it")
    XCTAssertEqual(Store.read { $0.revision }, revision, "a text edit leaves the story's widgets in place")
    let field = await self.item("title", type: "TextField")
    XCTAssertEqual(field?["focused"], true, "and the field keeps its focus")
  }

  func testAControlInControlsStartsTheStoryAfresh() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    let revision = Store.read { $0.revision }
    try await self.act("click", "disabled", ["type": "Toggle"])
    XCTAssertEqual(Store.read { $0.args[bool: ToggleStory.disabled] }, true)
    XCTAssertGreaterThan(Store.read { $0.revision }, revision)
    XCTAssertEqual(Store.read { $0.actions.count }, 0, "an edit in Controls is no callback of the story")
    let toggle = await self.item("Show line numbers", type: "Toggle")
    XCTAssertEqual(toggle?["enabled"], false)
  }

  func testTheStoryWritesBackAndLogsIt() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/On"])
    let revision = Store.read { $0.revision }
    try await self.act("click", "Show line numbers")
    XCTAssertEqual(Store.read { $0.args[bool: ToggleStory.isOn] }, false, "the click wrote the toggle back to its arg")
    XCTAssertEqual(Store.read { $0.revision }, revision, "a write-back leaves the story where it is")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "isOn changed")
    let controls = await self.item("isOn", type: "Toggle")
    XCTAssertEqual(controls?["value"], false, "Controls shows it")
    try await self.tap("Actions")
    await self.expectShows("isOn changed")
    await self.expectShows("false", "and its value")
    try await self.tap("Clear")
    XCTAssertEqual(Store.read { $0.actions.count }, 0)
    let gone = await !self.shows("isOn changed")
    XCTAssertTrue(gone)
  }

  func testAButtonTapIsLogged() async throws {
    _ = try await self.call("storybook.select", ["story": "Button/Bordered"])
    try await self.act("click", "Save")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "tapped Save")
    try await self.tap("Actions")
    await self.expectShows("tapped Save")
  }

  func testATextFieldInTheStoryWritesBack() async throws {
    _ = try await self.call("storybook.select", ["story": "TextField/Filled"])
    let field = await self.item("Input", type: "TextField")
    XCTAssertEqual(field?["value"], "Greeter.swift")
    // Typed at the field's trailing end, past its text (its middle is inside the text).
    let b = try XCTUnwrap(self.bounds(field))
    _ = try await self.backend.execute(["op": "act", "action": "type", "text": "x", "point": [.number(b.x + b.w - 6), .number(b.y + b.h / 2)]])
    self.settle()
    XCTAssertEqual(Store.read { $0.args[text: TextFieldStory.text] }, "Greeter.swiftx")
    XCTAssertEqual(Store.read { $0.actions.newestName }, "text changed")
  }

  func testToolbarModeAndReset() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/Off"])
    try await self.tap("Docs")
    XCTAssertEqual(Store.read { $0.mode }, 1)
    await self.expectShows("Docs")
    try await self.tapTopmost("Canvas")
    XCTAssertEqual(Store.read { $0.mode }, 0)
    _ = try await self.call("storybook.setArg", ["name": "isOn", "value": true])
    try await self.tap("Reset")
    XCTAssertEqual(Store.read { $0.args[bool: ToggleStory.isOn] }, false, "Reset is back to the story's own args")
  }

  func testRelaunchKeepsSelectionModeAppearanceAndEditedArgs() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/Off"])
    _ = try await self.call("storybook.setArg", ["name": "label", "value": "Changed"])
    _ = try await self.call("storybook.setMode", ["mode": "docs"])
    _ = try await self.call("storybook.setAppearance", ["appearance": "dark"])
    _ = try await self.call("storybook.zoom", ["to": "in"])
    _ = try await self.call("storybook.toggleOutline")

    self.relaunch()
    let state = try await self.call("storybook.inspect")
    XCTAssertEqual(state["story"]["id"], "Toggle/Off")
    XCTAssertEqual(state["mode"], "docs")
    XCTAssertEqual(state["appearance"], "dark")
    XCTAssertEqual(state["zoom"], 1.25)
    XCTAssertEqual(state["outline"], true)
    XCTAssertEqual(state["args"]["label"], "Changed")
    XCTAssertEqual(state["args"]["isOn"], false)
    await self.expectShows("Toggle — Off")
    // The component the story is in is open in the sidebar.
    await self.expectShows("Disabled")
    _ = try await self.call("storybook.setMode", ["mode": "canvas"])
    await self.expectShows("Changed", "the canvas draws the kept label")
  }
}
