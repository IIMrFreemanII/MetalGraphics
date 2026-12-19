@testable import AgentApp
import Foundation
@testable import MetalGraphicsAgent
@testable import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsAutomationProtocol
import MetalGraphicsLib
import XCTest

/// `TinyHost`'s sweep template and items, added here so the other Agent app tests keep their host as it was: a protocol
/// witness in an extension of the class beats the protocol's empty default.
extension TinyHost {
  var sweepTemplates: [AgentSweepTemplate] { [AgentSweepTemplate(id: "all", title: "Everything", prompt: "Look at each item.", batch: 1)] }
  func sweepItems(template id: String) -> [AgentReference] { id == "all" ? [.component("A"), .component("B")] : [] }
}

/// A stand-in for Claude Code that calls the app's `sweep_report` through the turn's tool socket, as the real bridge does
/// (the minimum of the `FakeClaude` of `MetalGraphicsAgentTests`, which this target cannot reach).
private final class SweepClaude: AgentTransport, @unchecked Sendable {
  typealias Script = @Sendable (SweepClaude) async throws -> Void
  private let lock = NSLock()
  private let script: Script
  private var eventHandler: (@Sendable ([ClaudeEvent]) -> Void)?
  private var exitHandler: (@Sendable (Int32, String) -> Void)?
  private var launch: ClaudeLaunch?
  private var connection: AutomationConnection?

  init(_ script: @escaping Script) { self.script = script }

  func start(_ launch: ClaudeLaunch, events: @escaping @Sendable ([ClaudeEvent]) -> Void,
             exit: @escaping @Sendable (Int32, String) -> Void) throws {
    lock.withLock {
      self.launch = launch
      eventHandler = events
      exitHandler = exit
    }
    Task.detached { [self] in
      events([.initialized(sessionID: "fake", tools: [], toolsConnected: true)])
      do { try await script(self) } catch { events([.result(.init(subtype: "error", isError: true, text: "\(error)", errors: []))]) }
      exit(0, "")
    }
  }

  func send(_ message: AutomationValue) {}
  func interrupt() {}
  func closeInput() {}
  func terminate() {}

  /// Reports findings through the tool socket.
  func report(_ findings: [AutomationValue]) async throws {
    let launch = lock.withLock { self.launch }
    guard let launch else { return }
    let connection = try lock.withLock { () -> AutomationConnection in
      if let connection { return connection }
      let made = try AutomationConnection(path: launch.toolSocket, timeout: 0)
      self.connection = made
      return made
    }
    _ = try await Task.detached {
      try connection.call(["op": "call", "name": "sweep_report", "arguments": ["findings": .array(findings)], "token": .string(launch.toolToken)])
    }.value
  }

  func finish() {
    eventHandler?([.result(.init(subtype: "success", isError: false, text: "done", costUSD: 0.01, sessionID: "fake", errors: []))])
  }
}

/// Which script the next turn runs.
private final class Scripts: @unchecked Sendable {
  private let lock = NSLock()
  private var turn = 0
  let slow: Bool
  init(slow: Bool = false) { self.slow = slow }

  func next() -> SweepClaude {
    let number = lock.withLock { () -> Int in turn += 1; return turn }
    let slow = self.slow
    return SweepClaude { agent in
      if slow { try await Task.sleep(nanoseconds: 400_000_000) }
      let uri = number == 1 ? "mg://component/A" : "mg://component/B"
      try await agent.report([["uri": .string(uri), "severity": number == 1 ? "warning" : "error", "note": .string("Note \(number)")]])
      agent.finish()
    }
  }
}

/// The Agent app's sweeps: its commands, the sidebar rows, the report card and the `/sweep` entries, on a fake app whose
/// turns are scripted.
@MainActor
final class SweepUITests: XCTestCase {
  private var tiny: TinyHost!
  private var target: AgentSession!
  private var model: AgentAppModel!
  private var directory: URL!
  private var window: HeadlessApp?

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("SweepUITests-\(UUID().uuidString)", isDirectory: true)
    tiny = TinyHost()
    target = AgentSession(store: AgentChatStore(directory: nil), host: tiny)
    model = AgentAppModel.shared
  }

  override func tearDown() async throws {
    window?.close()
    while !model.connections.isEmpty { model.disconnect() }
    target.link.stop()
    model.environment = AgentAppModel.Environment()
    try? FileManager.default.removeItem(at: directory)
  }

  private func connect(slow: Bool = false) throws {
    let server = target.link
    let directory = self.directory!
    let scripts = Scripts(slow: slow)
    var environment = AgentAppModel.Environment()
    environment.discover = { [AgentAppModel.LinkedApp(app: "Tiny", pid: 100, socket: "tiny-100")] }
    environment.makeLink = { _ in InProcessAgentLink(server) }
    environment.reconnect = { _, _ in }
    environment.store = { _ in AgentChatStore(directory: directory) }
    environment.sessionEnvironment = ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"]
    environment.transportFactory = { scripts.next() }
    environment.pollInterval = 0
    environment.launchable = ["Tiny"]
    environment.sourceRoot = nil
    environment.remember = { _ in }
    environment.rememberedApp = { nil }
    model.environment = environment
    try model.connect(app: "Tiny")
  }

  private func command(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    try await XCTUnwrap(AgentApp.automationCommands[name], name)(arguments)
  }

  private func waitUntil(timeout: Double = 15, file: StaticString = #filePath, line: UInt = #line,
                         _ condition: () async throws -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while (try? await condition()) != true {
      if Date() > deadline { XCTFail("Timed out", file: file, line: line); return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  private func state(_ id: String) async throws -> String {
    try await command("agent.sweep.status", ["id": .string(id)])["state"].string ?? ""
  }

  private func assertInvalid(_ name: String, _ arguments: AutomationValue = .null, file: StaticString = #filePath, line: UInt = #line) async {
    do {
      _ = try await command(name, arguments)
      XCTFail("\(name) should fail", file: file, line: line)
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_arguments", "\(name): \(error)", file: file, line: line)
    } catch {
      XCTFail("\(name): \(error)", file: file, line: line)
    }
  }

  // MARK: Commands

  func testSweepsListTheAppsTemplates() async throws {
    try connect()
    let listed = try await command("agent.sweeps")
    let templates = try XCTUnwrap(listed["templates"].array)
    XCTAssertEqual(templates.count, 1)
    XCTAssertEqual(templates.first?["id"].string, "all")
    XCTAssertEqual(templates.first?["title"].string, "Everything")
    XCTAssertEqual(templates.first?["batch"].number, 1)
    XCTAssertEqual(templates.first?["items"].number, 2)
    XCTAssertEqual(listed["runs"].array?.count, 0)
  }

  func testAStartedSweepRunsToFinishedWithItsFindings() async throws {
    try connect()
    let started = try await command("agent.sweep.start", ["template": "all", "budget": 5])
    let id = try XCTUnwrap(started["id"].string)
    let chatID = try XCTUnwrap(started["chatID"].string)
    XCTAssertEqual(started["total"].number, 2)
    await waitUntil { try await self.state(id) == "finished" }
    let status = try await command("agent.sweep.status", ["id": .string(id)])
    XCTAssertEqual(status["done"].number, 2)
    XCTAssertEqual(status["turns"].number, 2)
    XCTAssertEqual(status["findings"].array?.count, 2)
    XCTAssertEqual(status["findings"].array?.map { $0["uri"].string }, ["mg://component/A", "mg://component/B"])
    XCTAssertEqual(status["findings"].array?.map { $0["severity"].string }, ["warning", "error"])
    XCTAssertEqual(status["findings"].array?.first?["note"].string, "Note 1")
    XCTAssertNotNil(status["reportPath"].string)
    let inspected = try await command("chat.inspect", ["chatID": .string(chatID)])
    let sweep = inspected["sweep"]
    XCTAssertEqual(sweep["title"].string, "Everything")
    XCTAssertEqual(sweep["state"].string, "finished")
    XCTAssertEqual(sweep["total"].number, 2)
    XCTAssertEqual(sweep["findings"].array?.count, 2)
    XCTAssertEqual(sweep["reportPath"].string, status["reportPath"].string)
    let ordinary = try await command("chat.inspect")
    XCTAssertEqual(ordinary["sweep"], .null, "the user's own chat has no sweep")
    let listed = try await command("agent.sweeps")
    XCTAssertEqual(listed["runs"].array?.first?["findings"].number, 2)
  }

  func testACustomSweepNeedsItsItems() async throws {
    try connect()
    await assertInvalid("agent.sweep.start", ["title": "Mine", "prompt": "Look."])
    let started = try await command("agent.sweep.start", ["title": "Mine", "prompt": "Look.", "uris": ["mg://component/A"], "batch": 1])
    XCTAssertEqual(started["title"].string, "Mine")
    XCTAssertEqual(started["total"].number, 1)
    await waitUntil { try await self.state(started["id"].string ?? "") == "finished" }
  }

  func testPauseResumeAndCancelChangeTheState() async throws {
    try connect(slow: true)
    let started = try await command("agent.sweep.start", ["template": "all"])
    let id = try XCTUnwrap(started["id"].string)
    XCTAssertEqual(started["state"].string, "running")
    let paused = try await command("agent.sweep.pause", ["id": .string(id)])
    XCTAssertEqual(paused["state"].string, "paused")
    let resumed = try await command("agent.sweep.resume", ["id": .string(id)])
    XCTAssertEqual(resumed["state"].string, "running")
    let cancelled = try await command("agent.sweep.cancel", ["id": .string(id)])
    XCTAssertEqual(cancelled["state"].string, "cancelled")
    XCTAssertNotNil(cancelled["reportPath"].string, "a cancelled sweep keeps its findings in a report")
  }

  func testBadArgumentsAreInvalid() async throws {
    try connect()
    await assertInvalid("agent.sweep.start", ["template": "nope"])
    await assertInvalid("agent.sweep.start", [:])
    await assertInvalid("agent.sweep.start", ["template": "all", "uris": ["not a uri"]])
    await assertInvalid("agent.sweep.status", ["id": "nope"])
    await assertInvalid("agent.sweep.pause", ["id": .string(UUID().uuidString)])
    await assertInvalid("agent.sweeps", ["app": "Other"])
  }

  func testWithNoConnectionTheSweepCommandsAreInvalid() async throws {
    await assertInvalid("agent.sweeps")
    await assertInvalid("agent.sweep.start", ["template": "all"])
    await assertInvalid("agent.sweep.status", ["id": .string(UUID().uuidString)])
  }

  // MARK: Sidebar

  func testTheViewListsARunningSweepAndDropsItWhenItEnds() async throws {
    try connect(slow: true)
    XCTAssertTrue(AgentAppModel.view.sweeps.isEmpty)
    let started = try await command("agent.sweep.start", ["template": "all"])
    let id = try XCTUnwrap(started["id"].string)
    let row = try XCTUnwrap(AgentAppModel.view.sweeps.first)
    XCTAssertEqual(row.app, "Tiny")
    XCTAssertEqual(row.title, "Everything")
    XCTAssertEqual(row.state, "running")
    XCTAssertEqual(row.total, 2)
    XCTAssertEqual(row.chatID.uuidString, started["chatID"].string)
    XCTAssertEqual(AgentRoot.rows(AgentAppModel.view).count > 1, true)
    _ = try await command("agent.sweep.pause", ["id": .string(id)])
    XCTAssertEqual(AgentAppModel.view.sweeps.first?.state, "paused")
    _ = try await command("agent.sweep.cancel", ["id": .string(id)])
    XCTAssertTrue(AgentAppModel.view.sweeps.isEmpty, "a cancelled sweep leaves the sidebar")
  }

  func testShowingASweepSelectsItsChat() async throws {
    try connect(slow: true)
    let started = try await command("agent.sweep.start", ["template": "all"])
    let chatID = try XCTUnwrap(started["chatID"].string)
    model.showSweep(app: "Tiny", chatID: try XCTUnwrap(UUID(uuidString: chatID)))
    XCTAssertEqual(model.session.store.selectedChatID.uuidString, chatID)
    _ = try await command("agent.sweep.cancel", ["id": started["id"]])
  }

  func testThePanelStartsATemplateAndListsItForTheSlashPopup() async throws {
    try connect(slow: true)
    let panel = try XCTUnwrap(model.connection?.panel)
    XCTAssertEqual(panel.sweepTemplates.map(\.id), ["all"])
    try panel.startSweep(template: "all")
    XCTAssertEqual(AgentAppModel.view.sweeps.count, 1)
    XCTAssertThrowsError(try panel.startSweep(template: "nope"))
    panel.cancelSweep(try XCTUnwrap(AgentAppModel.view.sweeps.first?.runID))
  }

  // MARK: Report card

  private func finding(_ id: String, _ severity: AgentSweepFinding.Severity, _ note: String) -> AgentSweepFinding {
    AgentSweepFinding(item: .component(id), severity: severity, note: note)
  }

  private final class Calls: @unchecked Sendable {
    var fixed: [AgentSweepFinding] = []
    var paused = 0
    var cancelled = 0
  }

  private func mount(_ run: AgentSweepRun, calls: Calls, height: CGFloat = 600) throws -> HeadlessWindow {
    var actions = SweepActions()
    actions.fix = { calls.fixed.append($0) }
    actions.pause = { calls.paused += 1 }
    actions.cancel = { calls.cancelled += 1 }
    actions.display = { AgentChipDisplay(letter: "C", hue: .blue, label: $0.id) }
    nonisolated(unsafe) let card = actions
    let scene = RetainedScene("Sweep", id: "sweepCard", defaultSize: CGSize(width: 640, height: height)) { _ in
      SweepReportView.make(run, actions: card).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    let app = HeadlessApp(scenes: [scene])
    app.launch()
    window = app
    app.step(frames: 4)
    return try XCTUnwrap(app.window(scene.id))
  }

  func testTheReportCardShowsTheTitleProgressAndFindingsBySeverity() throws {
    let run = AgentSweepRun(title: "Every story", prompt: "Look.", items: (0..<4).map { .component("C\($0)") }, batch: 2, done: 2,
                            budgetUSD: 1.5, spentUSD: 0.25, turns: 1, state: .running,
                            findings: [finding("C0", .warning, "Radius is off"), finding("C1", .error, "Missing"),
                                       finding("C1", .info, "Fine"), finding("C0", .needsCheck, "Unsure")])
    let calls = Calls()
    let window = try mount(run, calls: calls)
    XCTAssertTrue(window.shows("Sweep: Every story"))
    XCTAssertTrue(window.shows("2 of 4 items · 1 turns · $0.25 · budget $1.50"), window.shownTexts.joined(separator: " | "))
    for caption in ["Errors (1)", "Warnings (1)", "Needs check (1)", "Info (1)"] { XCTAssertTrue(window.shows(caption), caption) }
    XCTAssertEqual(window.find(text: "Fix with Claude").filter(\.isShown).count, 4)
    XCTAssertTrue(window.shows("Pause"))
    XCTAssertTrue(window.shows("Cancel"))
    XCTAssertFalse(window.shows("Resume"))
    try window.tap("Pause")
    XCTAssertEqual(calls.paused, 1)
  }

  func testFixWithClaudeCallsFixWithItsFinding() throws {
    let run = AgentSweepRun(title: "T", prompt: "p", items: [.component("A")], batch: 1, done: 1, state: .finished,
                            findings: [finding("A", .warning, "Radius is off")], reportPath: "/tmp/report.md")
    let calls = Calls()
    let window = try mount(run, calls: calls)
    XCTAssertTrue(window.shows("Open Report"))
    XCTAssertFalse(window.shows("Pause"))
    try window.tap("Fix with Claude")
    XCTAssertEqual(calls.fixed, [finding("A", .warning, "Radius is off")])
  }

  func testTheReportCardSaysWhenThereAreNoFindingsAndCapsTheRows() throws {
    let empty = AgentSweepRun(title: "T", prompt: "p", items: [.component("A")], batch: 1, state: .running)
    let calls = Calls()
    var window = try mount(empty, calls: calls)
    XCTAssertTrue(window.shows("No findings yet"))
    self.window?.close()
    var done = empty
    done.state = .finished
    window = try mount(done, calls: calls)
    XCTAssertTrue(window.shows("No findings"))
    self.window?.close()
    var many = empty
    many.findings = (0..<60).map { finding("C\($0)", .info, "n\($0)") }
    XCTAssertEqual(SweepReportView.maxRows, 8)
    window = try mount(many, calls: calls, height: 3000)
    XCTAssertTrue(window.shows("Info (60)"))
    XCTAssertTrue(window.shows("and 52 more in the report"))
  }

  // MARK: Slash popup

  func testTheSlashPopupOffersASweepPerTemplate() {
    let items = SlashCommands.items(query: "sweep", chat: AgentChat(), actions: [], prompts: [], models: [],
                                    sweeps: [(id: "all", title: "Everything"), (id: "g", title: "Goldens")])
    XCTAssertEqual(items.map(\.label), ["/sweep Everything", "/sweep Goldens"])
    XCTAssertEqual(items.first?.kind, .sweep("all"))
    XCTAssertEqual(items.first?.group, "Commands")
    XCTAssertEqual(items.first?.detail, "Run a read-only sweep: Everything")
    XCTAssertTrue(SlashCommands.items(query: "sweep", chat: AgentChat(), actions: [], prompts: [], models: []).isEmpty)
  }
}
