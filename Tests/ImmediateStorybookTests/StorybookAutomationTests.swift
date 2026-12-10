import AppKit
@testable import ImmediateStorybook
@testable import MetalGraphicsAutomation
import XCTest

/// The `storybook.*` commands, called as the retained Storybook's tests call theirs: each does
/// what its menu item does and answers `storybook.inspect`.
final class StorybookAutomationTests: StorybookTestCase {
  func testEveryCommandDoesWhatItsMenuItemDoes() async throws {
    let first = try await self.call("storybook.inspect")
    let stories = try XCTUnwrap(first["stories"].array)
    XCTAssertGreaterThan(stories.count, 2)
    XCTAssertEqual(first["mode"], "canvas")
    XCTAssertEqual(first["story"]["id"], "Button/Styles")

    var r = try await self.call("storybook.select", ["story": "Button/Styles"])
    XCTAssertEqual(r["story"]["id"], "Button/Styles")
    let after = try await self.call("storybook.next")
    XCTAssertEqual(after["story"]["id"], "Button/Bordered")
    r = try await self.call("storybook.previous")
    XCTAssertEqual(r["story"]["id"], "Button/Styles")
    // From the first story in sidebar order, previous wraps round to the last.
    let firstID = try XCTUnwrap(stories.first?.string), lastID = try XCTUnwrap(stories.last?.string)
    r = try await self.call("storybook.select", ["story": .string(firstID)])
    r = try await self.call("storybook.previous")
    XCTAssertEqual(r["story"]["id"].string, lastID, "wraps round")
    r = try await self.call("storybook.next")
    XCTAssertEqual(r["story"]["id"].string, firstID)
    r = try await self.call("storybook.select", ["story": "Off"])
    XCTAssertEqual(r["story"]["id"], "Toggle/Off", "a bare story name picks the first story called so")

    r = try await self.call("storybook.setMode", ["mode": "docs"])
    XCTAssertEqual(r["mode"], "docs")
    r = try await self.call("storybook.setMode", ["mode": "canvas"])
    XCTAssertEqual(r["mode"], "canvas")

    r = try await self.call("storybook.setAppearance", ["appearance": "dark"])
    XCTAssertEqual(r["appearance"], "dark")
    r = try await self.call("storybook.cycleAppearance")
    XCTAssertEqual(r["appearance"], "both")
    r = try await self.call("storybook.cycleAppearance")
    XCTAssertEqual(r["appearance"], "auto")

    r = try await self.call("storybook.zoom", ["to": "in"])
    XCTAssertEqual(r["zoom"], 1.25)
    r = try await self.call("storybook.zoom", ["to": "out"])
    XCTAssertEqual(r["zoom"], 1)
    r = try await self.call("storybook.zoom", ["to": "in"])
    r = try await self.call("storybook.zoom", ["to": "actual"])
    XCTAssertEqual(r["zoom"], 1)

    r = try await self.call("storybook.toggleOutline")
    XCTAssertEqual(r["outline"], true)
    r = try await self.call("storybook.toggleOutline")
    XCTAssertEqual(r["outline"], false)

    r = try await self.call("storybook.select", ["story": "TextField/Search"])
    let before = try XCTUnwrap(r["args"].object)
    r = try await self.call("storybook.setArg", ["name": "prompt", "value": "Changed"])
    XCTAssertEqual(r["args"]["prompt"], "Changed")
    r = try await self.call("storybook.setArg", ["name": "icon", "value": "none"])
    XCTAssertEqual(r["args"]["icon"], "none")
    r = try await self.call("storybook.setArg", ["name": "disabled", "value": true])
    XCTAssertEqual(r["args"]["disabled"], true)
    r = try await self.call("storybook.resetArgs")
    XCTAssertEqual(r["args"]["prompt"], before["prompt"])
    XCTAssertEqual(r["args"]["icon"], before["icon"])
    XCTAssertEqual(r["args"]["disabled"], before["disabled"])

    Store.edit { $0.actions.append("tap", "x") }
    r = try await self.call("storybook.inspect")
    XCTAssertEqual(r["actions"], 1)
    r = try await self.call("storybook.clearActions")
    XCTAssertEqual(r["actions"], 0)
  }

  func testCanvasFrameIsTheCanvasPanelInWindowPoints() async throws {
    let frame = try await self.call("storybook.canvasFrame")
    let x = try XCTUnwrap(frame["x"].number), y = try XCTUnwrap(frame["y"].number)
    let w = try XCTUnwrap(frame["width"].number), h = try XCTUnwrap(frame["height"].number)
    XCTAssertGreaterThan(w, 100)
    XCTAssertGreaterThan(h, 100)
    // Inside the dock, under the canvas tab bar.
    let room = self.dockRoom
    XCTAssertGreaterThanOrEqual(x, Double(room.x))
    XCTAssertGreaterThan(y, Double(room.y))
    XCTAssertLessThanOrEqual(x + w, Double(room.x + room.z) + 1)
    XCTAssertLessThanOrEqual(y + h, Double(room.y + room.w) + 1)
  }

  func testCanvasFrameNamesTheStoryInsideTheCanvas() async throws {
    _ = try await self.call("storybook.select", ["story": "KindBadge/Struct"])
    let frame = try await self.call("storybook.canvasFrame")
    let story = frame["story"]
    let x = try XCTUnwrap(story["x"].number), y = try XCTUnwrap(story["y"].number)
    let w = try XCTUnwrap(story["width"].number), h = try XCTUnwrap(story["height"].number)
    // The badge's 16-point tile, not the canvas around it.
    XCTAssertEqual(w, 16, accuracy: 1)
    XCTAssertEqual(h, 16, accuracy: 1)
    let cx = try XCTUnwrap(frame["x"].number), cy = try XCTUnwrap(frame["y"].number)
    let cw = try XCTUnwrap(frame["width"].number), ch = try XCTUnwrap(frame["height"].number)
    XCTAssertTrue(x >= cx && y >= cy && x + w <= cx + cw && y + h <= cy + ch, "inside the canvas: \(frame)")
  }

  func testSetArgReadsEachControlKind() async throws {
    var r = try await self.call("storybook.select", ["story": "Button/Styles"])
    r = try await self.call("storybook.setArg", ["name": "style", "value": "plain"])
    XCTAssertEqual(r["args"]["style"], "plain")
    r = try await self.call("storybook.setArg", ["name": "title", "value": "Go"])
    XCTAssertEqual(r["args"]["title"], "Go")
    r = try await self.call("storybook.select", ["story": "Toggle/On"])
    r = try await self.call("storybook.setArg", ["name": "isOn", "value": false])
    XCTAssertEqual(r["args"]["isOn"], false)
  }

  func testErrors() async throws {
    do { _ = try await self.call("storybook.select", ["story": "Nope/Nope"]); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "story_not_found")
    }
    for (name, args) in [
      ("storybook.setMode", ["mode": "x"]), ("storybook.zoom", ["to": "x"]),
      ("storybook.setAppearance", ["appearance": "x"]), ("storybook.setArg", ["name": "nope", "value": 1]),
      ("storybook.setArg", ["name": "disabled", "value": "yes"]), ("storybook.setArg", ["name": "style", "value": "nope"]),
      ("storybook.select", [:]), ("storybook.setArg", [:]),
    ] as [(String, AutomationValue)] {
      do { _ = try await self.call(name, args); XCTFail(name) } catch {
        XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument", name)
      }
    }
    do { _ = try await self.call("state.save", ["directory": "rel"]); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument")
    }
  }

  func testSaveThenRestoreComesBackTheSame() async throws {
    _ = try await self.call("storybook.select", ["story": "Toggle/Off"])
    _ = try await self.call("storybook.setMode", ["mode": "docs"])
    _ = try await self.call("storybook.setAppearance", ["appearance": "light"])
    _ = try await self.call("storybook.zoom", ["to": "in"])
    _ = try await self.call("storybook.toggleOutline")
    let saved = try await self.call("state.save", ["directory": .string(NSTemporaryDirectory())])
    XCTAssertNil(saved["stories"].array)

    _ = try await self.call("storybook.select", ["story": "Button/Styles"])
    _ = try await self.call("storybook.next")
    _ = try await self.call("storybook.setMode", ["mode": "canvas"])
    _ = try await self.call("storybook.setAppearance", ["appearance": "dark"])
    _ = try await self.call("storybook.zoom", ["to": "actual"])
    _ = try await self.call("storybook.toggleOutline")

    let restored = try await self.call("state.restore", saved)
    XCTAssertEqual(restored["story"]["id"], "Toggle/Off")
    XCTAssertEqual(restored["mode"], "docs")
    XCTAssertEqual(restored["appearance"], "light")
    XCTAssertEqual(restored["zoom"], 1.25)
    XCTAssertEqual(restored["outline"], true)
  }

  func testTheStoryMenuHasTheRetainedStorybooksItemsAndKeys() throws {
    let main = NSMenu()
    StoryCommands.install(in: main)
    let story = try XCTUnwrap(main.item(withTitle: "Story")?.submenu)
    let titles = story.items.filter { !$0.isSeparatorItem }.map(\.title)
    XCTAssertEqual(titles, [
      "Next Story", "Previous Story", "Canvas", "Docs", "Panels", "Cycle Appearance", "Actual Size", "Zoom In", "Zoom Out",
      "Toggle Outline", "Reset Args", "Clear Actions",
    ])
    let panels = try XCTUnwrap(story.item(withTitle: "Panels")?.submenu)
    XCTAssertEqual(
      panels.items.filter { !$0.isSeparatorItem }.map(\.title),
      ["Controls", "Actions", "Source", "Inspector", "Interactions", "Reset Layout"])
    XCTAssertEqual(story.item(withTitle: "Docs")?.keyEquivalent, "2")
    XCTAssertEqual(story.item(withTitle: "Cycle Appearance")?.keyEquivalentModifierMask, [.command, .shift])
  }
}
