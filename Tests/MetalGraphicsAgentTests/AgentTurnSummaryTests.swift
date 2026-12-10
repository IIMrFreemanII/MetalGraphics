import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// A host with a document tool, a build tool and a rule: every change expects a build.
@MainActor
private final class SummaryApp: AgentSessionHost {
  var built = 0
  var expectedFor: [AgentTurnSummary.Expected] = []
  var asked: [(files: [String], items: [AgentReference])] = []

  var appName: String { "SummaryApp" }
  var launchProfile: AgentLaunchProfile { AgentLaunchProfile(toolServer: "app") }
  var systemPrompt: String { AgentPrompts.shared }
  var catalog: AgentToolCatalog {
    AgentToolCatalog(definitions: [
      AgentToolDefinition(name: "read_it", description: "Read", schema: AgentSchema.object([:]), effect: .readOnly),
      AgentToolDefinition(name: "add", description: "Add", schema: AgentSchema.object([:]), effect: .document),
      AgentToolDefinition(name: "build", description: "Build", schema: AgentSchema.object([:]), effect: .process),
    ] + AgentCoreTools.plan)
  }

  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: [:]), nil)
  }

  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    switch tool {
    case "build":
      built += 1
      return .text("Build complete.")
    case "add":
      var outcome = AgentToolOutcome.text("added")
      outcome.touched = [.component("Counter")]
      return outcome
    default: return .text("ok")
    }
  }

  func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] {
    asked.append((changedFiles, items))
    return items.isEmpty ? [] : expectedFor
  }
}

@MainActor
final class AgentTurnSummaryTests: XCTestCase {
  // MARK: - Line counts

  func testLineCounts() {
    XCTAssertEqual(AgentTurnSummary.lineCounts(old: "a\nb", new: "a\nb").added, 0)
    XCTAssertEqual(AgentTurnSummary.lineCounts(old: "a\nb", new: "a\nb").removed, 0)
    let inserted = AgentTurnSummary.lineCounts(old: "a\nc", new: "a\nb\nc")
    XCTAssertEqual(inserted.added, 1)
    XCTAssertEqual(inserted.removed, 0)
    let changed = AgentTurnSummary.lineCounts(old: "a\nb\nc", new: "a\nx\nc")
    XCTAssertEqual(changed.added, 1)
    XCTAssertEqual(changed.removed, 1)
    let created = AgentTurnSummary.lineCounts(old: nil, new: "a\nb\nc")
    XCTAssertEqual(created.added, 3)
    XCTAssertEqual(created.removed, 0)
    let deleted = AgentTurnSummary.lineCounts(old: "a\nb", new: nil)
    XCTAssertEqual(deleted.added, 0)
    XCTAssertEqual(deleted.removed, 2)
    let big = AgentTurnSummary.lineCounts(old: String(repeating: "x\n", count: 6_000), new: String(repeating: "x\n", count: 6_010))
    XCTAssertEqual(big.added, 10)
    XCTAssertEqual(big.removed, 0)
  }

  // MARK: - Building

  private func tool(_ name: String, _ status: AgentToolStatus, summary: String = "", touched: [AgentReference] = [], id: String? = nil) -> AgentBlockEntry {
    AgentBlockEntry(block: .tool(AgentToolRecord(callID: id ?? "call-\(name)", name: name, arguments: [:], summary: summary, status: status,
                                                  started: Date(), touched: touched)))
  }

  func testBuildFromFacts() {
    var turn = AgentTurn(number: 1, message: AgentUserMessage(text: "Go"), status: .completed, mode: .auto)
    turn.checkpoint = AgentCheckpoint(files: [
      "Sources/B.swift": AgentFileSnapshot(old: "a\nb", new: "a\nb\nc"),
      "Sources/A.swift": AgentFileSnapshot(old: nil, new: "one\ntwo"),
      "Sources/Same.swift": AgentFileSnapshot(old: "x", new: "x"),
    ])
    let diff = AgentDiffRecord(file: "Scene.metal", oldText: "a", newText: "b")
    let again = AgentDiffRecord(file: "Scene.metal", oldText: "b\nc", newText: "b\nc\nd")
    let listed = AgentDiffRecord(file: "Sources/B.swift", oldText: "q", newText: "r")
    let story = AgentReference.story("Button", "Styles")
    let object = AgentReference.component("Counter")
    turn.blocks = [
      tool("read_it", .succeeded, touched: [.component("Read")]),
      tool("add", .succeeded, touched: [object, story]),
      tool("add", .succeeded, touched: [object]),
      tool("add", .failed, touched: [.component("Failed")]),
      tool("build", .succeeded, summary: "Build complete", touched: [.component("Build")], id: "c1"),
      tool("run_tests", .failed, summary: "2 failed", id: "c2"),
      tool("render_view", .succeeded, summary: "primary view", id: "c3"),
      tool("perf", .running),
      AgentBlockEntry(block: .diff(diff)), AgentBlockEntry(block: .diff(again)), AgentBlockEntry(block: .diff(listed)),
      AgentBlockEntry(block: .check(AgentCheckRecord(index: 1, title: "Interactions", items: [
        .init(title: "a", passed: true), .init(title: "b", passed: false),
      ], callID: "c4"))),
    ]
    let expected: [AgentTurnSummary.Expected] = [
      .init(tool: "build", title: "Build", reason: "r", arguments: [:]),
      .init(tool: "run_tests", title: "Tests", reason: "r", arguments: ["affected": true]),
      .init(tool: "golden_compare", title: "Goldens", reason: "r", arguments: [:]),
    ]
    let summary = AgentTurnSummary.build(turn: turn, readOnlyTools: ["read_it"], expected: expected)

    XCTAssertEqual(summary.files.map(\.path), ["Scene.metal", "Sources/A.swift", "Sources/B.swift"])
    XCTAssertEqual(summary.files[0], .init(path: "Scene.metal", added: 2, removed: 1, created: false))
    XCTAssertEqual(summary.files[1], .init(path: "Sources/A.swift", added: 2, removed: 0, created: true))
    XCTAssertEqual(summary.files[2], .init(path: "Sources/B.swift", added: 1, removed: 0, created: false), "the checkpoint wins over a diff of the same file")
    XCTAssertEqual(summary.items, [object, story], "no read-only tool, no check tool, no failed call, no duplicates")

    XCTAssertEqual(summary.checks.map(\.tool), ["build", "run_tests", "render_view", "check"])
    XCTAssertEqual(summary.checks[0], .init(tool: "build", title: "Build", passed: true, detail: "Build complete", callID: "c1"))
    XCTAssertEqual(summary.checks[1].passed, false)
    XCTAssertNil(summary.checks[2].passed, "a render is looked at")
    XCTAssertEqual(summary.checks[3], .init(tool: "check", title: "Interactions", passed: false, detail: "1/2 passed", callID: "c4"))
    XCTAssertEqual(summary.unchecked.map(\.tool), ["golden_compare"], "a failed check was still run")
    XCTAssertFalse(summary.verifying)
    XCTAssertFalse(summary.isEmpty)
    XCTAssertTrue(AgentTurnSummary().isEmpty)
  }

  func testOldTurnsWithoutASummaryDecode() throws {
    var turn = AgentTurn(number: 1, message: AgentUserMessage(text: "Go"), mode: .auto)
    turn.summary = AgentTurnSummary(files: [.init(path: "a", added: 1, removed: 0, created: true)], items: [.component("C")])
    let data = try JSONEncoder().encode(turn)
    XCTAssertEqual(try JSONDecoder().decode(AgentTurn.self, from: data), turn)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["summary"] = nil
    let old = try JSONDecoder().decode(AgentTurn.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(old.summary)
  }

  // MARK: - The link

  func testExpectedChecksRoundTripOverTheLink() throws {
    let app = SummaryApp()
    app.expectedFor = [.init(tool: "build", title: "Build", reason: "because", arguments: ["affected": true])]
    let server = AgentLinkServer(host: app, rules: AgentBuiltInRules(), store: AgentChatStore(directory: nil))
    defer { server.stop() }
    let remote = try RemoteAppHost(link: InProcessAgentLink(server))
    let reference = AgentReference.component("Counter")
    let expected = remote.expectedChecks(changedFiles: ["Sources/A.swift"], items: [reference])
    XCTAssertEqual(expected, app.expectedFor)
    XCTAssertEqual(app.asked.last?.files, ["Sources/A.swift"])
    XCTAssertEqual(app.asked.last?.items, [reference])
    XCTAssertEqual(remote.expectedChecks(changedFiles: [], items: []), [], "the app's rule answered nothing")
  }

  // MARK: - The session

  func testATurnEndsWithASummaryAndVerifyRunsWhatIsMissing() async throws {
    let store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    let app = SummaryApp()
    app.expectedFor = [.init(tool: "build", title: "Build", reason: "the counter changed", arguments: [:])]
    let transport = FakeClaude { agent in
      try await agent.tool("read_it", [:])
      try await agent.tool("add", [:])
      agent.say("Added.")
      agent.finish()
    }
    let session = AgentSession(store: store, host: app, builtInRules: AgentBuiltInRules(),
                               environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                               transportFactory: { transport })
    try await session.send(.init(text: "Add"), chat: store.selectedChatID)
    await waitUntil(!session.isRunning && store.selectedChat.turns.last?.status.isTerminal == true)

    let turn = try XCTUnwrap(store.selectedChat.turns.last)
    let summary = try XCTUnwrap(turn.summary)
    XCTAssertEqual(summary.items, [.component("Counter")])
    XCTAssertEqual(summary.checks, [])
    XCTAssertEqual(summary.unchecked, app.expectedFor)
    XCTAssertEqual(app.asked.last?.items, [.component("Counter")])

    let value = AgentAutomation.inspect(store.selectedChat, controller: session)
    let shown = try XCTUnwrap(value["turns"].array?.first)["summary"]
    XCTAssertEqual(shown["unchecked"].array?.first?["tool"], "build")
    XCTAssertEqual(shown["items"].array?.first, "mg://component/Counter")

    do {
      try await session.verify(chat: store.selectedChatID, turn: 99)
      XCTFail("no such turn")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_arguments")
    }

    try await session.verify(chat: store.selectedChatID, turn: turn.number)
    XCTAssertEqual(app.built, 1)
    let verified = try XCTUnwrap(store.selectedChat.turns.last?.summary)
    XCTAssertEqual(verified.unchecked, [])
    XCTAssertEqual(verified.checks, [.init(tool: "build", title: "Build", passed: true, detail: "Build complete.", callID: nil)])
    XCTAssertFalse(verified.verifying)

    do {
      try await session.verify(chat: store.selectedChatID, turn: turn.number)
      XCTFail("nothing left to verify")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_arguments")
    }
  }
}
