import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// A host with sweep templates, for the link and the multi-app host (FakeApp has none).
@MainActor
private final class TemplatedApp: AgentSessionHost {
  let inner = FakeApp()
  var appName: String { inner.appName }
  var launchProfile: AgentLaunchProfile { inner.launchProfile }
  var systemPrompt: String { inner.systemPrompt }
  var catalog: AgentToolCatalog { inner.catalog }
  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) { await inner.snapshot(reference, chat: chat) }
  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    await inner.call(tool, arguments: arguments, turn: turn)
  }
  var sweepTemplates: [AgentSweepTemplate] { [AgentSweepTemplate(id: "all", title: "Everything", prompt: "Look.", batch: 4)] }
  func sweepItems(template id: String) -> [AgentReference] { id == "all" ? [.component("A"), .story("B", "Primary")] : [] }
}

/// Hands out a fresh fake Claude per turn, from a queue of scripts (then a quick one that reports nothing).
private final class Scripts: @unchecked Sendable {
  private let lock = NSLock()
  private var queue: [FakeClaude.Script]
  private var made = 0
  init(_ queue: [FakeClaude.Script]) { self.queue = queue }
  static let quick: FakeClaude.Script = { @Sendable agent in
    try await agent.tool("sweep_report", ["findings": []])
    agent.finish()
  }
  var count: Int { lock.withLock { made } }
  func next() -> FakeClaude {
    let script = lock.withLock { () -> FakeClaude.Script in
      made += 1
      return queue.isEmpty ? Self.quick : queue.removeFirst()
    }
    return FakeClaude(script)
  }
}

/// A turn that reports one finding and ends costing `cost`.
private func reporting(_ uri: String, _ severity: String, cost: Double = 0.01) -> FakeClaude.Script {
  { @Sendable agent in
    try await agent.tool("sweep_report", ["findings": [["uri": .string(uri), "severity": .string(severity), "note": .string("Note for \(uri)")]]])
    agent.emit(.result(.init(subtype: "success", isError: false, text: "done", costUSD: cost, sessionID: "fake", errors: [])))
  }
}

/// A turn that takes a while and never reports (pause and cancel stop it).
private let slow: FakeClaude.Script = { @Sendable _ in try await Task.sleep(nanoseconds: 400_000_000) }

@MainActor
final class AgentSweepTests: XCTestCase {
  private var directory: URL!
  private var store: AgentChatStore!
  private var app: FakeApp!
  private var hold: [AgentSweeper] = []

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)", isDirectory: true)
    store = AgentChatStore(directory: directory)
    AgentTests.currentStore = store
    app = FakeApp()
  }

  override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

  private func sweeper(_ scripts: Scripts) -> AgentSweeper {
    let sweeper = AgentSweeper(base: app, store: store,
                               environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                               transportFactory: { scripts.next() })
    hold.append(sweeper)
    return sweeper
  }

  private func items(_ count: Int) -> [AgentReference] { (0..<count).map { .component("C\($0)") } }

  private func waitForEnd(_ sweeper: AgentSweeper, _ id: UUID) async {
    await waitUntil(sweeper.run(id).map { $0.state != .running && $0.state != .paused } ?? false, timeout: 15)
  }

  // MARK: Host

  func testTheSweepHostOffersNoChangingToolsAndTheReport() async throws {
    let host = AgentSweepHost(base: app) { _ in }
    let names = host.catalog.names
    XCTAssertTrue(names.contains("read_counter"))
    XCTAssertTrue(names.contains("sweep_report"))
    XCTAssertFalse(names.contains("add"))
    XCTAssertFalse(names.contains("reset_everything"))
    XCTAssertFalse(names.contains("ask_user"))
    XCTAssertTrue(host.catalog.definitions.allSatisfy { [.readOnly, .view, .process].contains($0.effect) })
    XCTAssertEqual(host.launchProfile.builtIns, ["Read", "Glob", "Grep"])
    XCTAssertEqual(host.launchProfile.toolServer, "app")
    XCTAssertTrue(host.systemPrompt.contains("Never change anything"))

    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let refused = await host.call("add", arguments: ["n": 5], turn: turn)
    XCTAssertTrue(refused.isError)
    XCTAssertEqual(refused.recordText, "Sweeps never change a document or a file.")
    XCTAssertEqual(app.counter, 0)
    let read = await host.call("read_counter", arguments: [:], turn: turn)
    XCTAssertFalse(read.isError)
  }

  func testSweepReportRecordsValidFindingsAndSkipsBadOnes() async throws {
    var got: [AgentSweepFinding] = []
    let host = AgentSweepHost(base: app) { got += $0 }
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let outcome = await host.call("sweep_report", arguments: ["findings": [
      ["uri": "mg://story/Button/Primary", "severity": "warning", "note": "Radius is 6, the board says 8."],
      ["uri": "not a uri", "severity": "error", "note": "bad uri"],
      ["uri": "mg://component/Card", "severity": "loud", "note": "bad severity"],
      ["uri": "mg://component/Card", "severity": "needsCheck", "note": "Needs a closer look."],
    ]], turn: turn)
    XCTAssertEqual(outcome.recordText, "Recorded 2 findings.")
    XCTAssertEqual(got.map(\.severity), [.warning, .needsCheck])
    XCTAssertEqual(got.first?.item, .story("Button", "Primary"))
  }

  // MARK: Running

  func testASweepRunsBatchesAndWritesAGroupedReport() async throws {
    let scripts = Scripts([reporting("mg://component/C0", "error"), reporting("mg://component/C3", "warning"), reporting("mg://component/C6", "info")])
    let sweeper = sweeper(scripts)
    let id = try sweeper.start(title: "Looks", prompt: "Review.", items: items(7), batch: 3, budgetUSD: nil, maxTurns: nil)
    let chatID = try XCTUnwrap(sweeper.runs[id])
    await waitForEnd(sweeper, id)
    XCTAssertNotEqual(store.selectedChatID, chatID, "the sweep chat is not selected")
    XCTAssertEqual(store.selectedChat.turns.count, 0, "the user's chat is a fresh one")
    let run = try XCTUnwrap(sweeper.run(id))
    XCTAssertEqual(run.state, .finished)
    XCTAssertNil(run.failure)
    XCTAssertEqual(run.done, 7)
    XCTAssertEqual(run.turns, 3)
    XCTAssertEqual(scripts.count, 3)
    XCTAssertEqual(run.findings.map(\.severity), [.error, .warning, .info])
    XCTAssertEqual(store.chat(chatID)?.displayTitle, "Sweep: Looks")
    let path = try XCTUnwrap(run.reportPath)
    XCTAssertTrue(path.hasPrefix(directory.appendingPathComponent("reports").path))
    let text = try String(contentsOfFile: path, encoding: .utf8)
    XCTAssertTrue(text.contains("# Looks"))
    XCTAssertTrue(text.contains("Items: 7"))
    XCTAssertTrue(text.contains("Done: 7"))
    XCTAssertTrue(text.contains("Turns: 3"))
    XCTAssertTrue(text.contains("Spent: $0.03"))
    XCTAssertTrue(text.contains("- [C0](mg://component/C0): Note for mg://component/C0"))
    let error = try XCTUnwrap(text.range(of: "## Errors")), warning = try XCTUnwrap(text.range(of: "## Warnings")), info = try XCTUnwrap(text.range(of: "## Info"))
    XCTAssertTrue(error.lowerBound < warning.lowerBound && warning.lowerBound < info.lowerBound)
    // The batches' items went into the messages.
    let first = try XCTUnwrap(store.chat(chatID)?.turns.first?.message.text)
    XCTAssertTrue(first.contains("Items:\n- [C0](mg://component/C0)\n- [C1](mg://component/C1)\n- [C2](mg://component/C2)\n\nCall sweep_report once"))
    XCTAssertFalse(first.contains("C3"))
  }

  func testABudgetStopsTheSweep() async throws {
    let scripts = Scripts([reporting("mg://component/C0", "info", cost: 0.5), reporting("mg://component/C1", "info", cost: 0.5),
                           reporting("mg://component/C2", "info", cost: 0.5)])
    let sweeper = sweeper(scripts)
    let id = try sweeper.start(title: "Budget", prompt: "Review.", items: items(10), batch: 1, budgetUSD: 1.0, maxTurns: nil)
    await waitForEnd(sweeper, id)
    let run = try XCTUnwrap(sweeper.run(id))
    XCTAssertEqual(run.state, .finished)
    XCTAssertEqual(run.failure, "budget reached")
    XCTAssertEqual(run.turns, 2)
    XCTAssertEqual(run.done, 2)
    XCTAssertEqual(run.spentUSD, 1.0, accuracy: 0.001)
    XCTAssertNotNil(run.reportPath)
  }

  func testATurnLimitStopsTheSweep() async throws {
    let sweeper = sweeper(Scripts([]))
    let id = try sweeper.start(title: "Limit", prompt: "Review.", items: items(10), batch: 2, budgetUSD: nil, maxTurns: 2)
    await waitForEnd(sweeper, id)
    let run = try XCTUnwrap(sweeper.run(id))
    XCTAssertEqual(run.failure, "turn limit reached")
    XCTAssertEqual(run.turns, 2)
    XCTAssertEqual(run.done, 4)
  }

  func testCancelKeepsWhatWasFoundAndWritesTheReport() async throws {
    let sweeper = sweeper(Scripts([reporting("mg://component/C0", "warning"), slow]))
    let id = try sweeper.start(title: "Cancel", prompt: "Review.", items: items(6), batch: 1, budgetUSD: nil, maxTurns: nil)
    let chatID = try XCTUnwrap(sweeper.runs[id])
    await waitUntil((self.store.chat(chatID)?.turns.count ?? 0) == 2 && sweeper.run(id)?.done == 1)
    sweeper.cancel(id)
    let run = try XCTUnwrap(sweeper.run(id))
    XCTAssertEqual(run.state, .cancelled)
    XCTAssertEqual(run.findings.count, 1)
    let path = try XCTUnwrap(run.reportPath)
    XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("## Warnings"))
    try await Task.sleep(nanoseconds: 700_000_000)
    XCTAssertEqual(sweeper.run(id)?.state, .cancelled)
    XCTAssertEqual(sweeper.run(id)?.done, 1)
  }

  func testPauseThenResumeContinuesFromTheSameDone() async throws {
    let scripts = Scripts([reporting("mg://component/C0", "info"), slow])
    let sweeper = sweeper(scripts)
    let id = try sweeper.start(title: "Pause", prompt: "Review.", items: items(3), batch: 1, budgetUSD: nil, maxTurns: nil)
    let chatID = try XCTUnwrap(sweeper.runs[id])
    await waitUntil((self.store.chat(chatID)?.turns.count ?? 0) == 2 && sweeper.run(id)?.done == 1)
    sweeper.pause(id)
    XCTAssertEqual(sweeper.run(id)?.state, .paused)
    XCTAssertEqual(sweeper.run(id)?.done, 1)
    try await Task.sleep(nanoseconds: 700_000_000)
    XCTAssertEqual(sweeper.run(id)?.state, .paused, "stays paused")
    XCTAssertEqual(sweeper.run(id)?.done, 1, "the stopped batch did not count")
    sweeper.resume(id)
    await waitForEnd(sweeper, id)
    let run = try XCTUnwrap(sweeper.run(id))
    XCTAssertEqual(run.state, .finished)
    XCTAssertEqual(run.done, 3)
    XCTAssertEqual(run.turns, 4, "the stopped turn counts, its batch is redone")
  }

  func testStartRefusesBadInputAndASecondRun() async throws {
    let sweeper = sweeper(Scripts([slow, slow]))
    XCTAssertThrowsError(try sweeper.start(title: "Empty", prompt: "x", items: [], batch: 1, budgetUSD: nil, maxTurns: nil))
    XCTAssertThrowsError(try sweeper.start(title: "Batch", prompt: "x", items: items(2), batch: 0, budgetUSD: nil, maxTurns: nil))
    let id = try sweeper.start(title: "One", prompt: "x", items: items(2), batch: 1, budgetUSD: nil, maxTurns: nil)
    XCTAssertThrowsError(try sweeper.start(title: "Two", prompt: "x", items: items(2), batch: 1, budgetUSD: nil, maxTurns: nil))
    sweeper.cancel(id)
    try await Task.sleep(nanoseconds: 600_000_000)
  }

  func testStartFromATemplate() async throws {
    let sweeper = sweeper(Scripts([]))
    let template = AgentSweepTemplate(id: "t", title: "From template", prompt: "Review.", batch: 4)
    let id = try sweeper.start(template: template, items: items(5), budgetUSD: nil, maxTurns: nil)
    await waitForEnd(sweeper, id)
    XCTAssertEqual(sweeper.run(id)?.turns, 2)
    XCTAssertEqual(sweeper.run(id)?.done, 5)
    XCTAssertEqual(sweeper.run(id)?.title, "From template")
  }

  // MARK: Templates over the link and the multi-app host

  func testTemplatesAndItemsForwardOverTheLink() throws {
    let host = TemplatedApp()
    let server = AgentLinkServer(host: host, rules: .none, store: AgentChatStore(directory: nil))
    defer { server.stop() }
    let remote = try RemoteAppHost(link: InProcessAgentLink(server))
    XCTAssertEqual(remote.sweepTemplates, host.sweepTemplates)
    XCTAssertEqual(remote.sweepItems(template: "all"), [.component("A"), .story("B", "Primary")])
    XCTAssertEqual(remote.sweepItems(template: "nothing"), [])
    let multi = AgentMultiAppHost(primary: remote, others: { [] })
    XCTAssertEqual(multi.sweepTemplates.map(\.id), ["all"])
    XCTAssertEqual(multi.sweepItems(template: "all").count, 2)
    XCTAssertEqual(AgentSweepHost(base: host) { _ in }.sweepTemplates.map(\.id), ["all"])
    XCTAssertEqual(FakeApp().sweepTemplates, [], "the default is none")
  }

  // MARK: Model

  func testOldChatJSONDecodesWithoutASweep() throws {
    var chat = AgentChat(customTitle: "Old")
    XCTAssertNil(chat.sweep)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(chat)) as? [String: Any])
    object.removeValue(forKey: "sweep")
    let old = try JSONDecoder().decode(AgentChat.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(old.sweep)
    chat.sweep = AgentSweepRun(title: "T", prompt: "P", items: [.component("A")], batch: 2, budgetUSD: 1,
                               findings: [.init(item: .component("A"), severity: .needsCheck, note: "n")])
    let again = try JSONDecoder().decode(AgentChat.self, from: JSONEncoder().encode(chat))
    XCTAssertEqual(again.sweep, chat.sweep)
  }
}
