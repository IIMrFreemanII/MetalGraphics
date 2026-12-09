import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

final class AgentPermissionGateTests: XCTestCase {
  private var root: URL!
  private var gate: AgentPermissionGate!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources/Storybook"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources/MetalGraphicsCore"), withIntermediateDirectories: true)
    try "x".write(to: root.appendingPathComponent("Sources/Storybook/A.swift"), atomically: true, encoding: .utf8)
    gate = AgentPermissionGate(root: root, rules: AgentBuiltInRules(
      writeFolders: ["Sources/Storybook", "Tests"],
      autoCommands: [#"swift build( --product [A-Za-z]+)?"#, #"swift test --filter [A-Za-z0-9_.|'"-]+"#],
      readOnlyCommands: [#"git (status|diff|log)( .*)?"#],
      alwaysAskCommands: [#"swift test"#, #"python3 Tools/bench/run\.py.*"#]))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func path(_ relative: String) -> AutomationValue { .string(root.appendingPathComponent(relative).path) }

  func testReadsAreAllowedInsideTheProjectOnly() {
    for mode in AgentMode.allCases {
      XCTAssertEqual(gate.check(tool: "Read", input: ["file_path": path("Sources/MetalGraphicsCore/X.swift")], mode: mode, inline: false), .allow)
      XCTAssertEqual(gate.check(tool: "Grep", input: ["pattern": "x"], mode: mode, inline: true), .allow, "No path: the working folder")
    }
    guard case .deny = gate.check(tool: "Read", input: ["file_path": "/etc/passwd"], mode: .auto, inline: false) else { return XCTFail() }
    guard case .deny = gate.check(tool: "Read", input: ["file_path": path("Sources/../../outside.txt")], mode: .auto, inline: false) else {
      return XCTFail("`..` must not escape the root")
    }
  }

  func testASymlinkInsideCannotPointOutside() throws {
    let link = root.appendingPathComponent("Sources/Storybook/escape")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: FileManager.default.temporaryDirectory)
    guard case .deny = gate.check(tool: "Edit", input: ["file_path": .string(link.appendingPathComponent("x.swift").path)], mode: .auto, inline: false) else {
      return XCTFail("A link out of the root is outside")
    }
  }

  func testEditsFollowTheModeAndTheAllowlist() {
    let inside: AutomationValue = ["file_path": path("Sources/Storybook/A.swift")]
    XCTAssertEqual(gate.check(tool: "Edit", input: inside, mode: .auto, inline: false), .allow)
    guard case .ask(_, let detail, let scope) = gate.check(tool: "Edit", input: inside, mode: .ask, inline: false) else { return XCTFail() }
    XCTAssertEqual(detail, "Edit: Sources/Storybook/A.swift")
    XCTAssertEqual(scope, "Edit:Sources/Storybook")
    XCTAssertEqual(gate.check(tool: "Edit", input: inside, mode: .ask, inline: false, allowedForTurn: [scope]), .allow)
    guard case .ask = gate.check(tool: "Write", input: inside, mode: .ask, inline: false, allowedForTurn: [scope]) else {
      return XCTFail("Allow for this turn covers that tool and folder only")
    }
    guard case .deny(let plan) = gate.check(tool: "Edit", input: inside, mode: .plan, inline: false) else { return XCTFail() }
    XCTAssertTrue(plan.contains("Plan mode"))
    guard case .deny(let inline) = gate.check(tool: "Write", input: inside, mode: .auto, inline: true) else { return XCTFail() }
    XCTAssertTrue(inline.contains("propose_change"))
    guard case .deny(let outside) = gate.check(tool: "Edit", input: ["file_path": path("Sources/MetalGraphicsCore/X.swift")], mode: .auto, inline: false) else {
      return XCTFail()
    }
    XCTAssertTrue(outside.contains("outside the folders"))
    // A new file in an allowlisted folder that does not exist yet.
    XCTAssertEqual(gate.check(tool: "Write", input: ["file_path": path("Tests/New/NewTests.swift")], mode: .auto, inline: false), .allow)
  }

  func testCommandsFollowTheCommandLists() {
    func check(_ command: String, _ mode: AgentMode, inline: Bool = false) -> AgentGateDecision {
      gate.check(tool: "Bash", input: ["command": .string(command)], mode: mode, inline: inline)
    }
    XCTAssertEqual(check("swift build --product Storybook", .auto), .allow)
    XCTAssertEqual(check("swift test --filter StorybookTests", .auto), .allow)
    XCTAssertEqual(check("git diff Sources", .plan), .allow)
    XCTAssertEqual(check("git status", .auto, inline: true), .allow)
    guard case .ask = check("swift test", .auto) else { return XCTFail("A full swift test always asks") }
    guard case .ask = check("python3 Tools/bench/run.py --matrix quick", .auto) else { return XCTFail("Benchmarks always ask") }
    guard case .ask = check("rm -rf .build", .auto) else { return XCTFail("Commands off the list ask in Auto") }
    guard case .ask = check("swift build && rm -rf /", .auto) else { return XCTFail("A chained command is not vouched for by a pattern") }
    XCTAssertEqual(check("swift test --filter 'A|B'", .auto), .allow, "A quoted | is part of the filter")
    guard case .ask = check("swift test --filter A|B", .auto) else { return XCTFail("An unquoted | is a pipe") }
    guard case .ask = check("swift test --filter \"$(rm x)\"", .auto) else { return XCTFail("Substitution in double quotes") }
    guard case .ask = check("swift build --product Storybook", .ask) else { return XCTFail("Ask mode asks for commands") }
    guard case .deny = check("swift build", .plan) else { return XCTFail("Plan mode runs read-only commands only") }
    guard case .deny = check("swift test", .plan) else { return XCTFail() }
    guard case .deny = check("swift build", .auto, inline: true) else { return XCTFail() }
    guard case .deny = gate.check(tool: "WebFetch", input: ["url": "https://example.com"], mode: .auto, inline: false) else {
      return XCTFail("Tools the app does not name are denied")
    }
  }

  func testTheAnswerHasThePromptToolShape() {
    XCTAssertEqual(AgentPermissionGate.answer(true, input: ["a": 1]), ["behavior": "allow", "updatedInput": ["a": 1]])
    XCTAssertEqual(AgentPermissionGate.answer(false, input: [:], message: "no"), ["behavior": "deny", "message": "no"])
  }

  func testCommandLineForBuiltInsUsesThePromptToolAndProjectSettings() {
    let profile = AgentLaunchProfile(toolServer: "storybook", builtIns: ["Read", "Edit"], projectRoot: root)
    let arguments = ClaudeCommand.arguments(profile: profile, session: UUID(), resume: false, model: nil, systemPrompt: "x",
                                            mcpConfig: URL(fileURLWithPath: "/tmp/m.json"), tools: ["story_select"])
    XCTAssertFalse(arguments.contains("--restricted"))
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--tools")! + 1], "Read,Edit")
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--permission-prompt-tool")! + 1], "mcp__storybook__approve")
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--setting-sources")! + 1], "project")
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--permission-mode")! + 1], "default")
    XCTAssertTrue(arguments.contains("mcp__storybook__story_select"))
    XCTAssertFalse(arguments.contains("--disable-slash-commands"), "Project skills stay available")

    let isolated = ClaudeCommand.arguments(profile: AgentLaunchProfile(toolServer: "renderer"), session: UUID(), resume: true, model: "sonnet",
                                           systemPrompt: "x", mcpConfig: URL(fileURLWithPath: "/tmp/m.json"), tools: ["a"])
    XCTAssertTrue(isolated.contains("--restricted"))
    XCTAssertEqual(isolated[isolated.firstIndex(of: "--setting-sources")! + 1], "")
    XCTAssertEqual(isolated.last, "sonnet")
  }
}

final class AgentReferenceKindsTests: XCTestCase {
  func testStorybookAndModuleURIsRoundTrip() {
    let references: [AgentReference] = [
      .component("Button"), .story("Button", "Primary Large"), .canvas("Button", "Primary", path: ["0", "2", "label:Save"]),
      .arg("Button", "Primary", "title"), .golden("ListRow", "Default", dark: true), .parity("ListRow"),
      .source("Sources/Storybook/Stories/ChatStories.swift", lines: 40...80), .source("Package.swift"),
      .board(canvas: "MetalGraphics Frosted Glass", board: "Inline prompt"), .check(turn: 3, index: 2), .event(7),
    ]
    for reference in references {
      XCTAssertEqual(AgentReference.parse(reference.uri), reference, reference.uri)
    }
    XCTAssertEqual(AgentReference.story("Button", "Primary Large").uri, "mg://story/Button/Primary%20Large")
    XCTAssertEqual(AgentReference.source("Sources/A.swift", lines: 4...4).uri, "mg://source/Sources/A.swift#L4")
    XCTAssertEqual(AgentReference.canvas("Button", "Primary", path: ["0", "1"]).segments, ["Button", "Primary", "0", "1"])
  }

  func testMalformedStorybookURIsAreRejected() {
    for bad in ["mg://story/Button", "mg://golden/Button/Primary/sepia", "mg://source/../etc/passwd", "mg://arg/Button/Primary",
                "mg://event/0", "mg://check/1", "mg://component/", "mg://board/OnlyOne"] {
      XCTAssertNil(AgentReference.parse(bad), bad)
    }
  }

  func testTheDecoderTreatsAnyAppServerAlike() {
    let line = #"{"type":"system","subtype":"init","session_id":"s","tools":[],"mcp_servers":[{"name":"storybook","status":"connected"}]}"#
    XCTAssertEqual(ClaudeStreamDecoder.decode(Data(line.utf8)), .initialized(sessionID: "s", tools: [], toolsConnected: true))
    let failed = #"{"type":"system","subtype":"init","session_id":"s","tools":[],"mcp_servers":[{"name":"storybook","status":"failed"}]}"#
    XCTAssertEqual(ClaudeStreamDecoder.decode(Data(failed.utf8)), .initialized(sessionID: "s", tools: [], toolsConnected: false))
  }

  func testCatalogRelations() {
    let catalog = AgentToolCatalog(definitions: [
      AgentToolDefinition(name: "story_select", description: "", schema: [:], effect: .view),
      AgentToolDefinition(name: "story_inspect", description: "", schema: [:], effect: .readOnly),
    ], relations: ["golden_update": "recorded"])
    XCTAssertEqual(catalog.relation("story_select"), "changed")
    XCTAssertEqual(catalog.relation("story_inspect"), "read")
    XCTAssertEqual(catalog.relation("golden_update"), "recorded")
    XCTAssertEqual(catalog.relation("Edit"), "edited")
    XCTAssertEqual(catalog.relation("Read"), "read")
  }
}
