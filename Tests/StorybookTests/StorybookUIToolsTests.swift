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

  func testActSummaryNamesADoubleAndARightClick() {
    XCTAssertEqual(AgentUITools.summary("ui_act", ["action": "click", "label": "Save", "count": 2]), "double-click Save")
    XCTAssertEqual(AgentUITools.summary("ui_act", ["action": "click", "label": "Save", "button": "right"]), "right-click Save")
    XCTAssertEqual(AgentUITools.summary("ui_act", ["action": "click", "label": "Save"]), "click Save")
  }

  func testInspectFindsTheSidebarRowsAndActClicksOne() async throws {
    let found = try await call("ui_inspect", ["label": "Button", "type": "ListRow"])
    XCTAssertFalse(found.isError, found.text)
    let row = try XCTUnwrap(found.json["elements"].array?.first, found.text)
    XCTAssertEqual(row["type"], "ListRow")
    XCTAssertNotNil(row["frame"].array)
    let id = try XCTUnwrap(row["id"].string)
    // Short within the window named once at the top; the row's hit area and text fold into it.
    XCTAssertTrue(AgentUITools.isShortID(id), id)
    let window = try XCTUnwrap(found.json["window"].string, found.text)
    XCTAssertEqual(found.json["elements"].array?.count, 1, found.text)

    // By the graph's spelling of the id, as the agent finds it there.
    let clicked = try await call("ui_act", ["action": "click", "element": .string("mg://element/\(window):\(id)")])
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

  func testInspectFoldsAControlsHitAreaAndTextAndActTakesTheShortID() async throws {
    let found = try await call("ui_inspect", ["labelContains": "Button"])
    XCTAssertFalse(found.isError, found.text)
    let rows = found.json["elements"].array ?? []
    let labels = rows.compactMap { $0["label"].string }
    XCTAssertEqual(labels.filter { $0 == "Button" }.count, 1, "one row for the sidebar's Button, not its hit area and text too: \(found.text)")
    XCTAssertFalse(rows.contains { $0["type"] == "HittableView" && $0["label"] == "Button" }, found.text)
    XCTAssertEqual(rows.first { $0["label"] == "Button" }?["actions"].array?.contains("click"), true, "the hit area's actions: \(found.text)")
    let id = try XCTUnwrap(rows.first { $0["label"] == "Button" }?["id"].string)

    let clicked = try await call("ui_act", ["action": "click", "element": .string(id)])
    XCTAssertFalse(clicked.isError, clicked.text)
    let added = (clicked.json["changes"]["added"].array ?? []).compactMap { $0["label"].string }
    XCTAssertTrue(added.contains("Disabled"), clicked.text)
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
    // The Story menu's Claude submenu has no shortcuts of its own (the Claude panel's ⇧⌘C is gone), so give one an item.
    AppMenus.install(scenes: StorybookScenes.all) { main, _ in
      StorybookCommands.install(in: main)
      main.addSubmenu("Claude").addCommand("Explain", key: "j", modifiers: [.command, .shift]) {}
    }
    let result = try await call("ui_act", ["action": "key", "key": "j", "modifiers": ["command", "shift"]])
    XCTAssertTrue(result.isError, result.text)
    XCTAssertTrue(result.text.contains("Claude"), result.text)
  }
}
