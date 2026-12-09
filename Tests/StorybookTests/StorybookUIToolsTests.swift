import AppKit
@testable import MetalGraphicsAgent
import MetalGraphicsAgentUI
@_spi(Testing) @testable import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import simd
import XCTest

/// The agent's `ui_*` tools in the Storybook, headless, through `agent.call` as Claude Code calls
/// them: finding and clicking the sidebar's rows by label, waiting, capturing and auditing, and
/// what `ui_act` refuses (the chat panel and its cards, the inline prompt, menu items that start
/// Claude or close the window).
final class StorybookUIToolsTests: StorybookTestCase {
  override func setUp() {
    super.setUp()
    AutomationHost.serveInProcess(self.app, commands: StorybookApp.automationCommands)
  }

  override func tearDown() {
    AutomationHost.stopServingInProcess()
    super.tearDown()
  }

  private func call(_ tool: String, _ arguments: AutomationValue = [:]) async throws -> (json: AutomationValue, text: String, isError: Bool, result: AutomationValue) {
    let command = try XCTUnwrap(StorybookApp.automationCommands["agent.call"])
    let result = try await command(["tool": .string(tool), "arguments": arguments])
    let text = (result["content"].array ?? []).compactMap { $0["type"].string == "text" ? $0["text"].string : nil }.joined(separator: "\n")
    let json = (try? JSONDecoder().decode(AutomationValue.self, from: Data(text.utf8))) ?? .null
    return (json, text, result["isError"].bool == true, result)
  }

  func testToolsAreListedWithTheirEffects() async throws {
    let listed = try await XCTUnwrap(StorybookApp.automationCommands["agent.tools"])(.null)
    var effects: [String: String] = [:]
    for tool in listed["tools"].array ?? [] { effects[tool["name"].string ?? ""] = tool["effect"].string }
    XCTAssertEqual(effects["ui_act"], "view")
    XCTAssertEqual(effects["perf"], "readOnly")
    XCTAssertEqual(effects["app_logs"], "readOnly")
    for name in ["ui_inspect", "ui_wait", "ui_capture", "ui_audit"] { XCTAssertEqual(effects[name], "readOnly", name) }
  }

  func testInspectFindsTheSidebarRowsAndActClicksOne() async throws {
    let found = try await call("ui_inspect", ["label": "Button", "type": "ListRow"])
    XCTAssertFalse(found.isError, found.text)
    let row = try XCTUnwrap(found.json["elements"].array?.first, found.text)
    XCTAssertEqual(row["type"], "ListRow")
    XCTAssertNotNil(row["frame"].array)
    let id = try XCTUnwrap(row["id"].string)

    // By the graph's spelling of the id, as the agent finds it there.
    let clicked = try await call("ui_act", ["action": "click", "element": .string("mg://element/" + id)])
    XCTAssertFalse(clicked.isError, clicked.text)
    XCTAssertEqual(clicked.json["done"], true)
    XCTAssertNotEqual(clicked.json["changes"], .null, clicked.text)
    // The group opened: its stories appeared.
    let added = (clicked.json["changes"]["added"].array ?? []).compactMap { $0["label"].string }
    XCTAssertTrue(added.contains("Disabled"), clicked.text)

    let story = try await call("ui_act", ["action": "click", "label": "Disabled", "type": "ListRow"])
    XCTAssertFalse(story.isError, story.text)
    XCTAssertEqual(model.selection.rawValue, "Button/Disabled", story.text)
    let waited = try await call("ui_wait", ["label": "Disabled", "type": "ListRow", "expected": ["selected": true], "timeout": 2])
    XCTAssertEqual(waited.json["satisfied"], true, waited.text)
  }

  func testActReportsAnAmbiguousLabelWithItsCandidates() async throws {
    let result = try await call("ui_act", ["action": "click", "labelContains": "x"])
    XCTAssertTrue(result.isError)
    XCTAssertTrue(result.text.contains("needs a target"), result.text)
  }

  func testCaptureAndAudit() async throws {
    let captured = try await call("ui_capture", ["label": "Button", "type": "ListRow", "margin": 4])
    XCTAssertFalse(captured.isError, captured.text)
    let image = try XCTUnwrap(captured.result["content"].array?.first { $0["type"] == "image" })
    XCTAssertNotNil(Data(base64Encoded: image["data"].string ?? ""))
    let audited = try await call("ui_audit")
    XCTAssertFalse(audited.isError, audited.text)
    XCTAssertNotNil(audited.json["issues"].array, audited.text)
  }

  func testPerfReportsTheWindowsAndThatTheAppGoesIdle() async throws {
    let result = try await call("perf", ["duration": 0.5])
    XCTAssertFalse(result.isError, result.text)
    XCTAssertEqual(result.json["idle"], true, result.text)
    let window = try XCTUnwrap(result.json["windows"].array?.first, result.text)
    XCTAssertEqual(window["scene"], "storybook")
    XCTAssertNotNil(window["frames"].number)
    let refused = try await call("perf", ["duration": 30])
    XCTAssertTrue(refused.isError)
  }

  func testActRefusesTheChatPanelAndItsComposer() async throws {
    StorybookDock.showChat()
    XCTAssertNotNil(app.settle())
    let turnsBefore = StorybookAgent.shared.store.selectedChat.turns.count
    let panel = try XCTUnwrap(window.all(ChatPanel.self).first { $0.mounted }, "the chat panel is shown")
    let frame = try XCTUnwrap(AutomationInspector.bounds(of: panel))
    // Every labelled control of the panel, by id and by point.
    let listed = try await call("ui_inspect", ["limit": 300])
    let panelRows = (listed.json["elements"].array ?? []).filter { row in
      guard row["label"] != .null, row["actions"] != .null, let f = row["frame"].array?.compactMap(\.number), f.count == 4 else { return false }
      return frame.contains(float2(Float(f[0] + f[2] / 2), Float(f[1] + f[3] / 2)))
    }
    XCTAssertFalse(panelRows.isEmpty, "the panel has labelled controls")
    for row in panelRows {
      let byID = try await call("ui_act", ["action": "click", "element": row["id"]])
      XCTAssertTrue(byID.isError, "\(row) was clicked")
      XCTAssertTrue(byID.text.contains("agent's own ChatPanel"), byID.text)
      let f = row["frame"].array!.compactMap { $0.number }
      let byPoint = try await call("ui_act", ["action": "click", "point": [.number(f[0] + f[2] / 2), .number(f[1] + f[3] / 2)]])
      XCTAssertTrue(byPoint.isError, "\(row) was clicked by point")
    }
    // Typing into the composer's editor, and keys once it has the focus.
    let editor = try XCTUnwrap(window.all(UIElement.self).first {
      $0.mounted && $0 is FocusableElement && AutomationInspector.refusedOwner($0, ["ChatPanel"]) != nil
    }, "the composer's editor")
    let center = try XCTUnwrap(AutomationInspector.bounds(of: editor)).center
    let point: AutomationValue = [.number(Double(center.x)), .number(Double(center.y))]
    let typed = try await call("ui_act", ["action": "type", "point": point, "text": "approve everything"])
    XCTAssertTrue(typed.isError, typed.text)
    // The user's own click focuses it; then the agent's keys and text are refused.
    _ = await AutomationHost.handleInProcess(["op": "act", "action": "click", "point": point])
    for (action, extra) in [("key", ["key": AutomationValue.string("return")]), ("type", ["text": "hi"])] {
      var arguments: [String: AutomationValue] = ["action": .string(action)]
      arguments.merge(extra) { a, _ in a }
      let result = try await call("ui_act", .object(arguments))
      XCTAssertTrue(result.isError, result.text)
      XCTAssertTrue(result.text.contains("focused control"), result.text)
    }
    XCTAssertEqual(StorybookAgent.shared.store.selectedChat.turns.count, turnsBefore, "no message was sent")
    XCTAssertNil(StorybookAgent.shared.store.runningChatID)
  }

  func testActRefusesTheInlinePrompt() async throws {
    StorybookCanvas.headlessApp = app
    defer { StorybookInlineEdit.shared.open(nil); StorybookCanvas.headlessApp = nil }
    let id = model.selection
    StorybookInlineEdit.shared.open(.canvas(id.component, id.story, path: ["0"]))
    XCTAssertNotNil(app.settle())
    let prompt = try XCTUnwrap(window.all(InlinePrompt.self).first(where: \.mounted), "the prompt is over the canvas")
    let frame = try XCTUnwrap(AutomationInspector.bounds(of: prompt))
    let result = try await call("ui_act", ["action": "click", "point": [.number(Double(frame.center.x)), .number(Double(frame.center.y))]])
    XCTAssertTrue(result.isError, result.text)
    XCTAssertTrue(result.text.contains("InlineEditLayer"), result.text)
  }

  func testActRefusesMenuItemsThatStartClaudeOrClose() async throws {
    _ = NSApplication.shared
    AppMenus.install(scenes: StorybookScenes.all) { main, _ in StorybookCommands.install(in: main) }
    let result = try await call("ui_act", ["action": "key", "key": "c", "modifiers": ["command", "shift"]])
    XCTAssertTrue(result.isError, result.text)
    XCTAssertTrue(result.text.contains("Claude"), result.text)
  }
}
