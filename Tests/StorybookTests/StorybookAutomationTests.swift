import MetalGraphicsAutomation
@testable import Storybook
import XCTest

final class StorybookAutomationTests: StorybookTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookAutomation.commands[name], name)
    return try await command(arguments)
  }

  func testEveryCommandDoesWhatItsMenuItemDoes() async throws {
    let first = try await run("storybook.inspect")
    let stories = try XCTUnwrap(first["stories"].array)
    XCTAssertGreaterThan(stories.count, 2)
    XCTAssertEqual(first["mode"], "canvas")

    var r = try await run("storybook.select", ["story": "Button/Styles"])
    XCTAssertEqual(r["story"]["id"], "Button/Styles")
    let after = try await run("storybook.next")
    XCTAssertNotEqual(after["story"]["id"], "Button/Styles")
    r = try await run("storybook.previous")
    XCTAssertEqual(r["story"]["id"], "Button/Styles")

    r = try await run("storybook.setMode", ["mode": "docs"])
    XCTAssertEqual(r["mode"], "docs")
    r = try await run("storybook.setMode", ["mode": "canvas"])
    XCTAssertEqual(r["mode"], "canvas")

    r = try await run("storybook.setAppearance", ["appearance": "dark"])
    XCTAssertEqual(r["appearance"], "dark")
    r = try await run("storybook.cycleAppearance")
    XCTAssertEqual(r["appearance"], "both")

    r = try await run("storybook.zoom", ["to": "in"])
    XCTAssertEqual(r["zoom"], 1.25)
    r = try await run("storybook.zoom", ["to": "out"])
    XCTAssertEqual(r["zoom"], 1)
    r = try await run("storybook.zoom", ["to": "in"])
    r = try await run("storybook.zoom", ["to": "actual"])
    XCTAssertEqual(r["zoom"], 1)

    r = try await run("storybook.toggleOutline")
    XCTAssertEqual(r["outline"], true)
    r = try await run("storybook.toggleOutline")
    XCTAssertEqual(r["outline"], false)

    let before = try XCTUnwrap(r["args"].object)
    let textArgs = StoryRegistry.catalog().find(self.model.selection)?.0.argTypes.filter { if case .text = $0.control { true } else { false } }
    let name = try XCTUnwrap(textArgs?.first?.name)
    r = try await run("storybook.setArg", ["name": .string(name), "value": "Changed"])
    XCTAssertEqual(r["args"][name], "Changed")
    r = try await run("storybook.resetArgs")
    XCTAssertEqual(r["args"][name], before[name])

    self.model.log("tap", "x")
    r = try await run("storybook.inspect")
    XCTAssertEqual(r["actions"], 1)
    r = try await run("storybook.clearActions")
    XCTAssertEqual(r["actions"], 0)
  }

  func testShowPanelAndResetLayoutDoWhatTheImmediateAppDoes() async throws {
    let space = StorybookDock.space
    func id(_ kind: String) -> String? { space.layout.panels.first { $0.value.kind == kind }?.key }
    space.close(panel: try XCTUnwrap(id("source")))
    XCTAssertNil(id("source"))
    var r = try await run("storybook.showPanel", ["panel": "source"])
    XCTAssertNotNil(r["story"]["id"].string, "returns storybook.inspect")
    let source = try XCTUnwrap(id("source"))
    XCTAssertEqual(space.layout.tabs(holding: source)?.selected, source)
    r = try await run("storybook.showPanel", ["panel": "Canvas"])
    XCTAssertNotNil(id("canvas"))
    space.close(panel: try XCTUnwrap(id("actions")))
    _ = try await run("storybook.resetLayout")
    XCTAssertNotNil(id("actions"), "the default layout again")
    XCTAssertEqual(space.layout.host("main")?.root?.panels.count, 6)
    do { _ = try await run("storybook.showPanel", ["panel": "nope"]); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument")
    }
    do { _ = try await run("storybook.showPanel"); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument")
    }
  }

  func testErrors() async throws {
    do { _ = try await run("storybook.select", ["story": "Nope/Nope"]); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "story_not_found")
    }
    for (name, args) in [("storybook.setMode", ["mode": "x"]), ("storybook.zoom", ["to": "x"]),
                         ("storybook.setAppearance", ["appearance": "x"]), ("storybook.setArg", ["name": "nope", "value": 1])] as [(String, AutomationValue)] {
      do { _ = try await run(name, args); XCTFail(name) } catch {
        XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument", name)
      }
    }
    do { _ = try await run("state.save", ["directory": "rel"]); XCTFail() } catch {
      XCTAssertEqual((error as? AutomationError)?.code, "invalid_argument")
    }
  }

  func testSaveThenRestoreComesBackTheSame() async throws {
    _ = try await run("storybook.select", ["story": "Button/Styles"])
    _ = try await run("storybook.setMode", ["mode": "docs"])
    _ = try await run("storybook.setAppearance", ["appearance": "light"])
    _ = try await run("storybook.zoom", ["to": "in"])
    _ = try await run("storybook.toggleOutline")
    let saved = try await run("state.save", ["directory": .string(NSTemporaryDirectory())])

    _ = try await run("storybook.select", ["story": "Button/Styles"])
    _ = try await run("storybook.next")
    _ = try await run("storybook.setMode", ["mode": "canvas"])
    _ = try await run("storybook.setAppearance", ["appearance": "dark"])
    _ = try await run("storybook.zoom", ["to": "actual"])
    _ = try await run("storybook.toggleOutline")

    let restored = try await run("state.restore", saved)
    XCTAssertEqual(restored["story"]["id"], "Button/Styles")
    XCTAssertEqual(restored["mode"], "docs")
    XCTAssertEqual(restored["appearance"], "light")
    XCTAssertEqual(restored["zoom"], 1.25)
    XCTAssertEqual(restored["outline"], true)
  }
}
