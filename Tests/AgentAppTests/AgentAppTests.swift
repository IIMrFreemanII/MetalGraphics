@testable import Agent
import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import XCTest

/// The Agent app's model against an app served in process: connecting (its own session on the
/// app's host), the app's events, picks and item actions handed over, and `app_relaunch` answered
/// here: built, replaced, reconnected and restored inside the call, or a failed build that leaves
/// the app running.
@MainActor
final class AgentAppTests: XCTestCase {
  private var tiny: TinyHost!
  private var target: AgentSession!
  private var model: AgentAppModel!
  private var pids: [Int32] = [100]
  private var terminated: [Int32] = []
  private var reconnected: [Int32] = []
  private final class Build: @unchecked Sendable { var status: Int32 = 0 }
  private let build = Build()
  private var buildStatus: Int32 {
    get { build.status }
    set { build.status = newValue }
  }

  override func setUp() async throws {
    tiny = TinyHost()
    target = AgentSession(store: AgentChatStore(directory: nil), host: tiny)
    let server = target.link
    model = AgentAppModel()
    var environment = AgentAppModel.Environment()
    environment.discover = { [unowned self] in self.pids.map { AgentAppModel.LinkedApp(app: "Tiny", pid: $0, socket: "tiny-\($0)") } }
    environment.makeLink = { _ in InProcessAgentLink(server) }
    environment.reconnect = { [unowned self] _, app in self.reconnected.append(app.pid) }
    environment.store = { _ in AgentChatStore(directory: nil) }
    environment.sessionEnvironment = ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"]
    environment.pollInterval = 0
    environment.relaunchTimeout = 2
    let build = self.build
    environment.run = AgentProcessRunner { arguments, _, _ in
      XCTAssertEqual(arguments, ["swift", "build", "--product", "Tiny"])
      return build.status == 0 ? .init(output: "Build complete!", status: 0, seconds: 1.5)
        : .init(output: "/tmp/tiny/Sources/A.swift:3:7: error: cannot find 'x' in scope", status: 1, seconds: 0.5)
    }
    environment.launch = { [unowned self] _, _ in self.pids = [200]; return 200 }
    environment.terminate = { [unowned self] pid in self.terminated.append(pid) }
    model.environment = environment
  }

  override func tearDown() async throws { model.disconnect() }

  func testConnectingGivesTheAppItsOwnSessionOnItsHost() throws {
    try model.connect(app: "Tiny")
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(model.status, "Tiny · connected")
    let connection = try XCTUnwrap(model.connection)
    XCTAssertEqual(connection.remote.appName, "Tiny")
    XCTAssertNotNil(connection.remote.catalog.definition("count"))
    XCTAssertTrue(connection.remote.catalog.definition("app_relaunch")?.description.contains("then continue") == true,
                  "the Agent app's app_relaunch: the turn goes on")
    XCTAssertTrue(target.link.attached)
    XCTAssertTrue(model.session === connection.session)
    XCTAssertThrowsError(try model.connect(app: "Nope"))
  }

  func testTheAppsEventsPicksAndActionsAreHandedOver() async throws {
    target.post(kind: "reload", title: "Before connecting", toRunningTurn: false)
    try model.connect(app: "Tiny")
    target.post(kind: "reload_failed", title: "Button.swift did not reload", toRunningTurn: false)
    XCTAssertTrue(target.link.forward(text: "Why is this misaligned?", mode: .ask, references: [.component("Counter")]))
    AgentComposerInbox.shared.insert([.component("Picked")])
    await model.pollOnce()
    let session = try XCTUnwrap(model.connection?.session)
    let events = session.store.selectedChat.idleEvents ?? []
    XCTAssertEqual(events.map(\.title), ["Button.swift did not reload"], "only the events after connecting")
    let sent = session.store.summaries.compactMap { session.store.chat($0.id) }.flatMap(\.turns).map(\.message.text)
    XCTAssertTrue(sent.contains("Why is this misaligned?"), "\(sent)")
    XCTAssertTrue(AgentComposerInbox.shared.take().contains(.component("Picked")))
  }

  func testRelaunchReplacesTheAppAndRestoresItsStateInTheSameCall() async throws {
    try model.connect(app: "Tiny")
    tiny.counter = 7
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let outcome = await model.relaunch(reason: "a new stored property", turn: turn)
    XCTAssertFalse(outcome.isError, outcome.recordText)
    let value = try JSONDecoder().decode(AutomationValue.self, from: Data(outcome.recordText.utf8))
    XCTAssertEqual(value["relaunched"], true)
    XCTAssertEqual(value["stateRestored"], true)
    XCTAssertEqual(terminated, [100])
    XCTAssertEqual(reconnected, [200])
    XCTAssertEqual(model.connection?.app.pid, 200)
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(tiny.restored, [7])
  }

  func testAFailedBuildLeavesTheAppRunningAndReturnsTheDiagnostics() async throws {
    try model.connect(app: "Tiny")
    buildStatus = 1
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let outcome = await model.relaunch(reason: "x", turn: turn)
    XCTAssertTrue(outcome.isError)
    XCTAssertTrue(outcome.recordText.contains("cannot find 'x' in scope"), outcome.recordText)
    XCTAssertEqual(terminated, [])
    XCTAssertEqual(model.phase, .connected)
  }

  func testWhenTheAppQuitsTheConnectionWaitsAndReattachesToItsNextInstance() async throws {
    try model.connect(app: "Tiny")
    let session = try XCTUnwrap(model.connection?.session)
    model.refreshApps()
    XCTAssertEqual(model.phase, .connected, "the app still serves its link")

    pids = []
    model.refreshApps()
    XCTAssertEqual(model.phase, .waiting)
    XCTAssertEqual(model.status, "Tiny quit · waiting for it to come back")
    XCTAssertTrue(model.session === session, "the connection and its chats stay")
    let status = try await XCTUnwrap(AgentApp.automationCommands["agent.status"])(.null)
    XCTAssertNotNil(status["phase"].string)

    target.post(kind: "reload", title: "Before reattaching", toRunningTurn: false)
    pids = [300]
    await model.pollOnce()  // headless: the poller looks again while waiting
    XCTAssertEqual(model.phase, .connected)
    XCTAssertEqual(reconnected, [300])
    XCTAssertEqual(model.connection?.app.pid, 300)
    XCTAssertTrue(model.session === session, "the same session: a running turn goes on")
    XCTAssertTrue(target.link.attached)
    target.post(kind: "reload_failed", title: "After reattaching", toRunningTurn: false)
    await model.pollOnce()
    XCTAssertEqual((session.store.selectedChat.idleEvents ?? []).map(\.title), ["After reattaching"],
                   "only the new process's events after reattaching")
  }

  func testAQuitAppIsReplacedByAnotherInstanceAtOnce() throws {
    try model.connect(app: "Tiny")
    pids = [400]
    model.refreshApps()
    XCTAssertEqual(model.phase, .connected, "no waiting when another instance serves a link")
    XCTAssertEqual(model.connection?.app.pid, 400)
  }

  func testTheAutomationCommandsReportTheApps() async throws {
    let apps = try await XCTUnwrap(AgentApp.automationCommands["agent.apps"])(.null)
    XCTAssertNotNil(apps["apps"].array)
    XCTAssertNotNil(AgentApp.automationCommands["chat.send"])
    XCTAssertNotNil(AgentApp.automationCommands["agent.connect"])
  }
}

/// A small app: a counter, one tool, `app_relaunch`, snapshots.
@MainActor
final class TinyHost: AgentSessionHost {
  var counter = 0
  var restored: [Int] = []
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("tiny", isDirectory: true)
  var appName: String { "Tiny" }
  var launchProfile: AgentLaunchProfile { AgentLaunchProfile(toolServer: "tiny", projectRoot: root) }
  var systemPrompt: String { "Tiny." }
  var catalog: AgentToolCatalog {
    AgentToolCatalog(definitions: [
      AgentToolDefinition(name: "count", description: "Count", schema: AgentSchema.object([:]), effect: .document),
      AgentToolDefinition(name: "app_relaunch", description: "Relaunch after this turn.", schema: AgentSchema.object(["reason": AgentSchema.string]), effect: .process),
    ] + AgentCoreTools.state)
  }
  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: [:]), nil)
  }
  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    counter += 1
    return .json(["counter": .number(Double(counter))])
  }
  func captureState() throws -> AutomationValue { ["counter": .number(Double(counter))] }
  func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws { restored.append(Int(state["counter"].number ?? 0)) }
}

import MetalGraphicsSmoke
import MetalGraphicsSmokeInProcess
import SmokeChecks
import Testing

/// The Agent app's smoke checks, in memory.
@Suite(.serialized) struct AgentAppSmokeTests {
  @Test(arguments: AgentAppSmoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async {
    await InProcessSmoke.run(check, of: AgentAppSmoke.suite, app: AgentApp.automation)
  }
}
