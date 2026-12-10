import AppGraph
@testable import MetalGraphicsAgent
import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest

/// The Storybook's agent back end through its automation commands (`agent.tools`, `agent.call`,
/// `graph.*`), headless: each tool, the graph provider, the permission rules, a source change's
/// allowlist, hot-reload events, and the relaunch's state and resume record.
final class StorybookAgentTests: StorybookTestCase {
  private var agent: StorybookAgent { .shared }

  override func setUp() {
    super.setUp()
    StorybookCanvas.headlessApp = self.app
  }

  override func tearDown() {
    StorybookCanvas.headlessApp = nil
    super.tearDown()
  }

  private func command(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookApp.automationCommands[name], name)
    return try await command(arguments)
  }

  private func call(_ tool: String, _ arguments: AutomationValue = [:]) async throws -> AutomationValue {
    try await self.command("agent.call", ["tool": .string(tool), "arguments": arguments])
  }

  private func text(_ result: AutomationValue) -> String {
    (result["content"].array ?? []).compactMap { $0["type"].string == "text" ? $0["text"].string : nil }.joined(separator: "\n")
  }

  private func json(_ result: AutomationValue) throws -> AutomationValue {
    let data = try XCTUnwrap(self.text(result).data(using: .utf8))
    return try JSONDecoder().decode(AutomationValue.self, from: data)
  }

  // MARK: - Tools

  func testToolsAreListedWithTheirEffects() async throws {
    let listed = try await self.command("agent.tools")
    let tools = try XCTUnwrap(listed["tools"].array)
    var effects: [String: String] = [:]
    for tool in tools { effects[tool["name"].string ?? ""] = tool["effect"].string }
    XCTAssertEqual(effects["story_select"], "view")
    XCTAssertEqual(effects["story_inspect"], "readOnly")
    XCTAssertEqual(effects["story_set_args"], "document")
    XCTAssertEqual(effects["canvas_capture"], "readOnly")
    XCTAssertEqual(effects["golden_compare"], "readOnly")
    XCTAssertEqual(effects["interactions_run"], "readOnly")
    XCTAssertEqual(effects["design_reference"], "readOnly")
    XCTAssertEqual(effects["theme_tokens"], "readOnly")
    XCTAssertEqual(effects["golden_update"], "files")
    XCTAssertEqual(effects["app_relaunch"], "process")
    XCTAssertEqual(effects["build"], "process")
    XCTAssertEqual(effects["run_tests"], "process")
    XCTAssertEqual(StorybookAgentTools.testSelection.filters(for: ["Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChoiceCard.swift"]),
                   ["^MetalGraphicsLibTests\\.", "^StorybookTests\\."])
    for name in AgentCoreTools.graphNames { XCTAssertNotNil(effects[name], name) }
    XCTAssertTrue(StorybookAgentTools.catalog.definition("golden_update")?.alwaysAsks == true)
  }

  func testSelectInspectAndSetArgs() async throws {
    var result = try await self.call("story_select", ["story": "Button/Styles"])
    XCTAssertEqual(result["isError"], false)
    XCTAssertEqual(try self.json(result)["story"], "Button/Styles")
    XCTAssertEqual(result["touched"].array?.first, "mg://story/Button/Styles")
    XCTAssertEqual(self.model.selection.rawValue, "Button/Styles")

    result = try await self.call("story_select", ["story": "NoSuchStory"])
    XCTAssertEqual(result["isError"], true)

    XCTAssertNotNil(self.app.settle())
    let inspected = try self.json(try await self.call("story_inspect"))
    XCTAssertEqual(inspected["story"], "Button/Styles")
    let args = try XCTUnwrap(inspected["args"].array)
    XCTAssertFalse(args.isEmpty)
    let textArg = try XCTUnwrap(args.first { $0["control"]["kind"] == "text" })
    XCTAssertNotNil(textArg["default"].string)
    XCTAssertNotNil(textArg["current"].string)
    let canvas = try XCTUnwrap(inspected["canvas"].array)
    XCTAssertFalse(canvas.isEmpty, "the canvas's node tree is read")
    XCTAssertTrue(canvas.contains { $0["path"].string?.contains("label:") == true })
    // By default only what is laid out or holds text, frames as [x, y, w, h].
    XCTAssertTrue(canvas.allSatisfy { $0["frame"].array?.count == 4 || $0["text"] != .null }, "\(canvas.prefix(5))")
    let full = try self.json(try await self.call("story_inspect", ["tree": "full"]))
    XCTAssertGreaterThanOrEqual(full["canvas"].array?.count ?? 0, canvas.count, "tree: full keeps the wrappers too")

    let name = try XCTUnwrap(textArg["name"].string)
    result = try await self.call("story_set_args", ["values": [name: "Changed by the agent"]])
    XCTAssertEqual(result["isError"], false)
    XCTAssertEqual(self.model.args[name], .text("Changed by the agent"))
    // A bad value changes nothing.
    result = try await self.call("story_set_args", ["values": [name: "Again", "nope": true]])
    XCTAssertEqual(result["isError"], true)
    XCTAssertEqual(self.model.args[name], .text("Changed by the agent"))
    result = try await self.call("story_set_args", ["reset": true])
    XCTAssertEqual(result["isError"], false)
    XCTAssertNotEqual(self.model.args[name], .text("Changed by the agent"))
  }

  func testCaptureReturnsImages() async throws {
    _ = try await self.call("story_select", ["story": "Button/Styles"])
    var result = try await self.call("canvas_capture", ["appearance": "light"])
    XCTAssertEqual(result["isError"], false)
    let content = try XCTUnwrap(result["content"].array)
    let image = try XCTUnwrap(content.first { $0["type"] == "image" })
    XCTAssertEqual(image["mimeType"], "image/png")
    XCTAssertGreaterThan(image["data"].string?.count ?? 0, 100)
    XCTAssertEqual(self.model.appearance, .window, "the canvas is put back as it was")

    result = try await self.call("canvas_capture", ["appearance": "both"])
    XCTAssertEqual((result["content"].array ?? []).filter { $0["type"] == "image" }.count, 2)

    // A node, by its path from the tree, is outlined.
    let tree = await StorybookCanvas.tree()
    let node = try XCTUnwrap(tree.first { $0.label != nil })
    result = try await self.call("canvas_capture", ["node": .string(node.path)])
    XCTAssertEqual(result["isError"], false, self.text(result))
    result = try await self.call("canvas_capture", ["node": "99/99"])
    XCTAssertEqual(result["isError"], true)
  }

  func testCanvasNodePathsRoundTrip() async throws {
    _ = try await self.call("story_select", ["story": "Button/Styles"])
    XCTAssertNotNil(self.app.settle())
    let root = try XCTUnwrap(StoryFrame.shown)
    let nodes = StorybookCanvas.nodes(under: root)
    XCTAssertGreaterThan(nodes.count, 2)
    for node in nodes.prefix(40) {
      let element = try XCTUnwrap(StorybookCanvas.node(at: node.path, under: root), node.path)
      XCTAssertEqual(StorybookCanvas.path(of: element, under: root), node.path)
    }
    let labelled = try XCTUnwrap(nodes.first { $0.label != nil })
    XCTAssertTrue(labelled.path.contains("label:\(labelled.label ?? "")"))
  }

  func testDesignReferenceAndThemeTokens() async throws {
    let reference = try self.json(try await self.call("design_reference", ["component": "Button"]))
    XCTAssertEqual(reference["component"], "Button")
    XCTAssertEqual(reference["entry"]["name"], "Button")
    XCTAssertFalse(reference["entry"]["summary"].string?.isEmpty ?? true)
    XCTAssertFalse((reference["entry"]["props"].array ?? []).isEmpty)
    XCTAssertTrue(reference["entry"]["jsx"].string?.contains("<Button") == true)
    XCTAssertNotNil(reference["boards"].array)

    let tokens = try self.json(try await self.call("theme_tokens"))
    XCTAssertNotNil(tokens["colors"]["secondaryLabel"]["light"].string)
    XCTAssertNotNil(tokens["colors"]["selection"]["dark"].string)
    XCTAssertNotNil(tokens["hues"]["teal"]["light"].string)
    XCTAssertTrue((tokens["glass"].array ?? []).contains(".glass(.popover)"))
    XCTAssertNotNil(tokens["radii"]["lg"].number)
    XCTAssertFalse((tokens["chart"]["series"].array ?? []).isEmpty)
  }

  func testGoldenCompareOnAStoryWithGoldens() async throws {
    let component = try XCTUnwrap(StoryRegistry.catalog().component("Button"))
    let first = component.id(of: component.stories[0])
    _ = try await self.call("story_select", ["story": .string(first.rawValue)])
    let result = try await self.call("golden_compare")
    XCTAssertEqual(result["isError"], false, self.text(result))
    let report = try self.json(result)
    XCTAssertEqual(report["passed"], true, self.text(result))
    XCTAssertEqual((report["results"].array ?? []).count, 2)
    XCTAssertNotNil(StorybookAgent.shared.lastGolden[first.rawValue]?["dark"])
    XCTAssertEqual(self.model.appearance, .window)

    // A story that is not its component's first has no golden.
    if component.stories.count > 1 {
      _ = try await self.call("story_select", ["story": .string(component.id(of: component.stories[1]).rawValue)])
      let none = try await self.call("golden_compare")
      XCTAssertTrue(self.text(none).contains("no golden"))
    }
  }

  func testInteractionsRunReportsEachStep() async throws {
    let catalog = StoryRegistry.catalog()
    let id = try XCTUnwrap(catalog.allStories.first { catalog.find($0)?.1.play.isEmpty == false })
    _ = try await self.call("story_select", ["story": .string(id.rawValue)])
    XCTAssertNotNil(self.app.settle())
    let result = try await self.call("interactions_run")
    XCTAssertEqual(result["isError"], false, self.text(result))
    let report = try self.json(result)
    let steps = try XCTUnwrap(report["steps"].array)
    XCTAssertEqual(steps.count, catalog.find(id)?.1.play.count)
    XCTAssertEqual(report["passed"], true, self.text(result))
  }

  func testAppRelaunchNeedsARunningTurn() async throws {
    let result = try await self.call("app_relaunch", ["reason": "a new stored property"])
    XCTAssertEqual(result["isError"], true, "no turn is running, so there is nothing to end")
  }

  // MARK: - Graph

  func testGraphHasStoriesGoldensAndTheReloadNode() async throws {
    let graph = StorybookAgent.shared.graph
    let current = await graph.current()
    XCTAssertNotNil(current.node("mg://story/Button/Styles"))
    XCTAssertNotNil(current.node("mg://component/Button"))
    XCTAssertNotNil(current.node("mg://group/Controls"))
    XCTAssertEqual(current.node("mg://reload")?.kind, "reload")
    let storyNodes = current.nodes.filter { $0.kind == "story" }
    XCTAssertGreaterThan(storyNodes.count, 40)
    let goldens = current.nodes.filter { $0.kind == "golden" }
    XCTAssertFalse(goldens.isEmpty)
    // "Which stories have no golden?" is a linear read of the graph, and a query for the text.
    let withGolden = Set(current.edges.filter { $0.relation == "has_golden" }.map { current.nodes[$0.source].id })
    XCTAssertLessThan(withGolden.count, storyNodes.count)
    let result = await graph.query("stories with no golden")
    XCTAssertFalse(result.text.isEmpty)
    let buttons = await graph.query("Button stories")
    XCTAssertTrue(buttons.text.contains("mg://story/Button/"))
    let explained = await graph.explain("mg://arg/Button/Styles/label")
    XCTAssertTrue(explained.text.contains("Button"))
  }

  func testGraphFollowsSelectionAndReloads() async throws {
    let graph = StorybookAgent.shared.graph
    _ = try await self.command("storybook.select", ["story": "Button/Styles"])
    var current = await graph.current()
    XCTAssertEqual(current.node("mg://story/Button/Styles")?.attribute("selected"), "true")

    StorybookReloadStatus.shared.recordInjection(files: ["StoryRegistry.swift"])
    current = await graph.current()
    XCTAssertEqual(current.node("mg://reload")?.attribute("needsRelaunch"), "true")
    let event = try XCTUnwrap(StorybookAgent.shared.session.events.recent.last)
    XCTAssertEqual(event.kind, "reload")
    XCTAssertTrue(event.detail.contains("relaunch"))

    StorybookReloadStatus.shared.recordFailure(files: ["Button.swift"], errors: ["Button.swift:3:1: error: cannot find 'x'"])
    let failure = try XCTUnwrap(StorybookAgent.shared.session.events.recent.last)
    XCTAssertEqual(failure.kind, "reload_failed")
    XCTAssertEqual(failure.subject?.uri, "mg://source/Button.swift")
    let after = await graph.current()
    XCTAssertEqual(after.node("mg://reload")?.attribute("errors")?.contains("cannot find"), true)
  }

  // MARK: - Permission rules

  func testBuiltInRulesClassifyTheDesignedCommands() throws {
    let root = try XCTUnwrap(StorybookAgent.sourceRoot)
    let gate = AgentPermissionGate(root: root, rules: StorybookAgent.builtInRules)
    func check(_ command: String, _ mode: AgentMode = .auto) -> AgentGateDecision {
      gate.check(tool: "Bash", input: ["command": .string(command)], mode: mode, inline: false)
    }
    for command in ["swift build", "swift build --product Storybook", "swift test --filter StorybookTests",
                    "swift test --filter ImmediateStorybookTests.ControlStoryTests", "swift run Smoke", "swift run Smoke --app Storybook --check charts",
                    "WRITE_COMPARISON=1 swift test --filter GoldenComparisonTests"] {
      XCTAssertEqual(check(command), .allow, command)
    }
    // The release budgets are in the auto list, but the gate treats a `|` as chaining commands
    // and asks (reported with the module): never denied.
    let budgets = check("swift test -c release --filter 'ImmediateBudgetTests|ImmediatePassBenchTests'")
    if case .deny = budgets { XCTFail("the release budgets must not be denied") }
    for command in ["swift test", "python3 Tools/bench/run.py --check"] {
      guard case .ask = check(command) else { return XCTFail("\(command) must always ask") }
    }
    // A bare `swift test` asks in Auto, and in Plan it is not available.
    guard case .deny = check("swift test", .plan) else { return XCTFail("Plan denies the full test run") }
    // Read-only commands run in Plan; others do not.
    XCTAssertEqual(check("git status", .plan), .allow)
    XCTAssertEqual(check("git diff HEAD~1", .plan), .allow)
    XCTAssertEqual(check("ls Sources", .plan), .allow)
    guard case .deny = check("swift build", .plan) else { return XCTFail("Plan does not build") }
    guard case .deny = check("rm -rf Sources", .plan) else { return XCTFail("Plan does not remove") }
    // An unlisted command asks in Auto; a chained one never rides on a listed one.
    guard case .ask = check("rm -rf .build") else { return XCTFail("an unlisted command asks") }
    guard case .ask = check("swift build && rm -rf Sources") else { return XCTFail("a chain asks") }
    // Ask mode asks for a listed command too.
    guard case .ask = check("swift build", .ask) else { return XCTFail("Ask mode asks") }

    // Files: the allowlisted folders only.
    func edit(_ path: String) -> AgentGateDecision {
      gate.check(tool: "Edit", input: ["file_path": .string(path)], mode: .auto, inline: false)
    }
    XCTAssertEqual(edit("Sources/Storybook/StorybookApp.swift"), .allow)
    XCTAssertEqual(edit("Tests/StorybookTests/ComponentGoldenTests.swift"), .allow)
    XCTAssertEqual(edit("DesignSystemWeb/meta.mjs"), .allow)
    for path in ["Package.swift", "Sources/Renderer/RendererApp.swift", "Sources/MetalGraphicsAgent/AgentSession.swift", "../outside.swift"] {
      guard case .deny = edit(path) else { return XCTFail("\(path) must be denied") }
    }
  }

  func testLaunchProfileInDebugLoadsTheProject() throws {
    let profile = StorybookAgent.launchProfile
    XCTAssertEqual(profile.toolServer, "storybook")
    XCTAssertNotNil(profile.projectRoot)
    XCTAssertEqual(profile.builtIns, ["Read", "Edit", "Write", "Glob", "Grep", "Bash", "Skill"])
    XCTAssertTrue(StorybookAgent.shared.host.systemPrompt.contains("component agent inside Storybook"))
    XCTAssertTrue(StorybookAgent.shared.host.systemPrompt.contains("The app graph:"))
  }

  // MARK: - Changes

  func testSourceChangeChecksTheAllowlist() throws {
    let host = StorybookAgent.shared.host
    let root = try XCTUnwrap(StorybookAgent.sourceRoot)
    let file = "Sources/Storybook/StorybookScenes.swift"
    let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
    XCTAssertTrue(text.contains("static let all = [main]"))

    let preview = try host.previewChange(kind: "source", arguments: [
      "file": .string(file), "old_string": "static let all = [main]", "new_string": "static let all = [main] // edited",
    ])
    XCTAssertEqual(preview["file"], .string(file))
    XCTAssertEqual(preview["old"], .string(text))
    XCTAssertEqual(preview["new"], .string(text.replacingOccurrences(of: "static let all = [main]", with: "static let all = [main] // edited")))

    for outside in ["Package.swift", "Sources/Renderer/RendererApp.swift", "../etc/hosts"] {
      XCTAssertThrowsError(try host.previewChange(kind: "source", arguments: [
        "file": .string(outside), "old_string": "a", "new_string": "b",
      ]), outside) { error in XCTAssertEqual((error as? AutomationError)?.code, "file_not_allowed") }
    }
    XCTAssertThrowsError(try host.previewChange(kind: "source", arguments: [
      "file": .string(file), "old_string": "no such text anywhere", "new_string": "b",
    ])) { error in XCTAssertEqual((error as? AutomationError)?.code, "old_string_mismatch") }
    XCTAssertThrowsError(try host.previewChange(kind: "scene", arguments: [:]))
  }

  /// Inside the allowlisted folders, the agent's own code is still out of reach: an edit in place
  /// cannot propose a change to it, and the built-in tools are denied it in every mode.
  func testTheAgentCannotChangeItsOwnCode() throws {
    let host = StorybookAgent.shared.host
    let root = try XCTUnwrap(StorybookAgent.sourceRoot)
    let gate = AgentPermissionGate(root: root, rules: StorybookAgent.builtInRules)
    for file in ["Sources/Storybook/Agent/StorybookAgent.swift", "Sources/Storybook/UI/InlineEditLayer.swift",
                 "Sources/Storybook/UI/CanvasOverlay.swift", "Tests/StorybookTests/StorybookChatTests.swift",
                 "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ApprovalCard.swift"] {
      XCTAssertThrowsError(try host.previewChange(kind: "source", arguments: [
        "file": .string(file), "old_string": "import", "new_string": "import",
      ]), file) { error in XCTAssertEqual((error as? AutomationError)?.code, "file_not_allowed") }
      for mode in AgentMode.allCases {
        guard case .deny = gate.check(tool: "Edit", input: ["file_path": .string(file)], mode: mode, inline: false) else {
          return XCTFail("\(file) must be denied in \(mode)")
        }
      }
    }
    XCTAssertEqual(gate.check(tool: "Edit", input: ["file_path": "Sources/Storybook/Stories/ControlStories.swift"], mode: .auto, inline: false), .allow)
  }

  func testArgsChangePreviewsAndApplies() throws {
    let host = StorybookAgent.shared.host
    _ = try StorybookAutomation.select("Button/Styles")
    let textArg = try XCTUnwrap(StoryRegistry.catalog().find(self.model.selection)?.0.argTypes.first {
      if case .text = $0.control { true } else { false }
    })
    let arguments: AutomationValue = ["story": "Button/Styles", "values": [.init(textArg.name): "From a proposal"]]
    let preview = try host.previewChange(kind: "args", arguments: arguments)
    XCTAssertEqual(preview["after"][textArg.name], "From a proposal")
    XCTAssertNotNil(preview["before"][textArg.name].string)
    try host.applyChange(AgentChangeProposal(kind: "args", summary: "x", arguments: arguments, preview: preview))
    XCTAssertEqual(self.model.args[textArg.name], .text("From a proposal"))
    XCTAssertThrowsError(try host.previewChange(kind: "args", arguments: ["story": "Button/Styles", "values": ["nope": 1]]))
  }

  // MARK: - Checkpoints

  func testRewindRestoresTheStoryAndItsArgs() throws {
    let agent = StorybookAgent.shared
    _ = try StorybookAutomation.select("Button/Styles")
    let before = self.model.args
    let chatID = agent.store.newChat()
    let info = AgentTurnInfo(chatID: chatID, turnID: UUID(), turnNumber: 1, mode: .ask, isInline: false)
    let checkpoint = try XCTUnwrap(agent.host.beginTurn(info, store: agent.store))
    XCTAssertFalse(checkpoint.sceneFile.isEmpty)
    let name = try XCTUnwrap(before.keys.sorted().first { if case .text? = before[$0] { true } else { false } })
    self.model.setArg(name, .text("Edited"))
    _ = try StorybookAutomation.select("Toggle/On")
    let chat = try XCTUnwrap(agent.store.chat(chatID))
    try agent.host.rewind(chat: chat, to: checkpoint, fromTurn: 1)
    XCTAssertEqual(self.model.selection.rawValue, "Button/Styles")
    XCTAssertEqual(self.model.args[name], before[name])
    agent.store.delete(chatID)
  }

  // MARK: - Relaunch

  func testRelaunchWritesStateAndResumeRecordWithoutReplacingTheProcess() async throws {
    let agent = StorybookAgent.shared
    _ = try await self.command("storybook.select", ["story": "Button/Styles"])
    _ = try await self.command("storybook.setAppearance", ["appearance": "dark"])
    let chatID = agent.store.newChat()
    let record = AgentResumeRecord(chatID: chatID, reason: "a new story", relaunches: 2)

    var built: URL?
    var replaced: URL?
    agent.build = { root in built = root; return (true, "") }
    agent.replaceProcess = { replaced = $0 }
    await agent.relaunch(record)
    XCTAssertEqual(built, StorybookAgent.sourceRoot)
    let folder = try XCTUnwrap(replaced)
    defer { try? FileManager.default.removeItem(at: folder) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("state.json").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("defaults.plist").path))

    let state = try JSONDecoder().decode(AutomationValue.self, from: Data(contentsOf: folder.appendingPathComponent("state.json")))
    XCTAssertEqual(state["app"]["story"]["id"], "Button/Styles")
    XCTAssertEqual(state["app"]["appearance"], "dark")

    // The next process restores the story and takes the record once.
    _ = try await self.command("storybook.select", ["story": "Toggle/On"])
    _ = try await self.command("storybook.setAppearance", ["appearance": "light"])
    let restored = try StorybookAutomation.restore(state["app"])
    XCTAssertEqual(restored["story"]["id"], "Button/Styles")
    XCTAssertEqual(restored["appearance"], "dark")
    let read = try XCTUnwrap(AgentResumeRecord.take(from: folder))
    XCTAssertEqual(read.chatID, chatID)
    XCTAssertEqual(read.reason, "a new story")
    XCTAssertEqual(read.relaunches, 2)
    XCTAssertNil(AgentResumeRecord.take(from: folder), "a record resumes once")
    agent.store.delete(chatID)
    agent.build = { root in await StorybookAgent.runBuild(root) }
    agent.replaceProcess = { StorybookAgent.exec(stateFolder: $0) }
  }

  func testBuildErrorsAreExtracted() {
    let output = "Compiling x\n/a/b.swift:3:5: error: cannot find 'x' in scope\nnote: here\n/a/c.swift:1:1: error: boom\n"
    XCTAssertEqual(StorybookAgent.errors(in: output), "/a/b.swift:3:5: error: cannot find 'x' in scope\n/a/c.swift:1:1: error: boom")
  }

  // MARK: - Chat commands

  func testChatAndGraphCommandsAreRegistered() async throws {
    for name in ["chat.inspect", "chat.send", "chat.events", "agent.tools", "agent.call", "graph.query", "graph.explain", "graph.report"] {
      XCTAssertNotNil(StorybookApp.automationCommands[name], name)
    }
    let result = try await self.command("graph.query", ["query": "Button"])
    XCTAssertFalse(result["text"].string?.isEmpty ?? true)
    let events = try await self.command("chat.events")
    XCTAssertNotNil(events["recent"].array)
  }
}
