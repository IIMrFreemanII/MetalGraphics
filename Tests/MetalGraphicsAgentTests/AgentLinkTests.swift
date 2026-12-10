import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// The agent link: a session in the agent's process driving an app's host through a
/// `RemoteAppHost`, in process (every hook) and over the real link socket (the async ones, since
/// the synchronous hooks would wait on this same main thread).
@MainActor
final class AgentLinkTests: XCTestCase {
  private var appStore: AgentChatStore!
  private var agentStore: AgentChatStore!
  private var app: FakeApp!
  private var server: AgentLinkServer!

  override func setUp() async throws {
    appStore = AgentChatStore(directory: nil)
    agentStore = AgentChatStore(directory: nil)
    AgentTests.currentStore = agentStore
    app = FakeApp()
    server = AgentLinkServer(host: app, rules: AgentBuiltInRules(writeFolders: ["Sources/Kit"]), store: appStore)
  }

  override func tearDown() async throws { server.stop() }

  private func session(_ remote: RemoteAppHost, _ script: @escaping FakeClaude.Script) -> AgentSession {
    let transport = FakeClaude(script)
    return AgentSession(store: agentStore, host: remote, builtInRules: remote.rules,
                        environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                        transportFactory: { transport })
  }

  func testTheRemoteHostDescribesTheApp() throws {
    let remote = try RemoteAppHost(link: InProcessAgentLink(server))
    XCTAssertEqual(remote.appName, "FakeApp")
    XCTAssertEqual(remote.launchProfile.toolServer, "app")
    XCTAssertEqual(remote.rules.writeFolders, ["Sources/Kit"])
    XCTAssertEqual(remote.catalog.definition("add")?.effect, .document)
    XCTAssertEqual(remote.catalog.definition("reset_everything")?.alwaysAsks, true)
    let many = try XCTUnwrap(remote.catalog.definition("add_many"))
    XCTAssertTrue(many.asks(["n": 500]), "asks by its arguments, decided by the app")
    XCTAssertFalse(many.asks(["n": 5]))
    XCTAssertEqual(remote.summary("add", ["n": 3]), "+3")
  }

  func testATurnRunsTheAppsToolsOverTheLinkAndUndoesThem() async throws {
    let remote = try RemoteAppHost(link: InProcessAgentLink(server))
    let session = session(remote) { agent in
      try await agent.tool("read_counter", [:])
      let added = try await agent.tool("add", ["n": 4])
      XCTAssertEqual(added["isError"], false)
      try await agent.tool("state_snapshot", ["name": "four"])
      try await agent.tool("add", ["n": 10])
      try await agent.tool("state_restore", ["name": "four"])
      agent.say("Four.")
      agent.finish()
    }
    try await session.send(.init(text: "Add four"), chat: agentStore.selectedChatID)
    await waitUntil(!session.isRunning && self.agentStore.selectedChat.turns.last?.status.isTerminal == true)
    XCTAssertEqual(app.counter, 4)
    let turn = try XCTUnwrap(agentStore.selectedChat.turns.last)
    XCTAssertEqual(turn.status, .completed)
    XCTAssertEqual(turn.tools.map(\.name), ["read_counter", "add", "state_snapshot", "add", "state_restore"])
    XCTAssertEqual(turn.tools[1].summary, "+4", "the app wrote the card's summary")
    XCTAssertEqual(turn.tools[1].touched, [.component("Counter")])
    XCTAssertNotNil(turn.checkpoint, "the app's checkpoint came back")
    XCTAssertTrue(session.canUndo(turn))
    try session.undo(turn: turn.id, chat: agentStore.selectedChatID)
    XCTAssertEqual(app.counter, 0, "undone in the app")
  }

  func testOutcomesKeepEverythingTheChatRecords() throws {
    var outcome = AgentToolOutcome.text("done")
    outcome.summary = "s"
    outcome.render = (Data([1, 2]), Data([3]), "Front", ["fov": 50], 2)
    outcome.diff = ("Scene.metal", "a", "b")
    outcome.check = ("Golden", [.init(title: "light", passed: false, detail: "3%")], [Data([9])], .story("Button", "Styles"))
    outcome.change = AgentChangeProposal(kind: "args", summary: "Flip", arguments: ["a": 1], preview: [:])
    let back = AgentLinkWire.outcome(from: AgentLinkWire.outcome(outcome))
    XCTAssertEqual(back.summary, "s")
    XCTAssertEqual(back.render?.png, Data([1, 2]))
    XCTAssertEqual(back.render?.before, Data([3]))
    XCTAssertEqual(back.render?.index, 2)
    XCTAssertEqual(back.diff?.new, "b")
    XCTAssertEqual(back.check?.items.first?.detail, "3%")
    XCTAssertEqual(back.check?.subject, .story("Button", "Styles"))
    XCTAssertEqual(back.change?.summary, "Flip")
  }

  func testAnInlineEditFromTheAppRunsOnTheAgentSideAndAcceptingAppliesItInTheApp() async throws {
    var updates: [AutomationValue] = []
    server.onInlineUpdate = { updates.append($0) }
    let link = InProcessAgentLink(server)
    _ = try link.send(["op": "agent.attach", "attached": true])
    let remote = try RemoteAppHost(link: link)
    let session = session(remote) { agent in
      let proposed = try await agent.tool("propose_change", ["kind": "count", "summary": "Add five", "arguments": ["n": 5]])
      XCTAssertEqual(proposed["isError"], false)
      agent.finish()
    }
    let relay = AgentInlineRelay(session: session, link: link)
    // The app's prompt queued it; the agent side took it from the inbox.
    XCTAssertTrue(server.queue(["kind": "inline", "id": "e1", "uri": "mg://component/Counter", "text": "Make it five"]))
    let items = try link.send(["op": "agent.inbox.take", "afterEvent": 0])["messages"].array ?? []
    XCTAssertEqual(items.count, 1)
    _ = await relay.handle(items[0])
    await waitUntil(session.runningChatID == nil && relay.editIDs == ["e1"] && session.store.summaries.isEmpty == false)
    await relay.sync()
    let proposal = try XCTUnwrap(updates.last { $0["state"] == "proposal" }, "\(updates)")
    XCTAssertEqual(try AgentLinkWire.decode(AgentChangeProposal.self, proposal["change"]).summary, "Add five")
    XCTAssertEqual(app.counter, 0, "proposed, not made")

    _ = await relay.handle(["kind": "inlineResolve", "id": "e1", "accept": true])
    XCTAssertEqual(app.counter, 5, "applied in the app")
    XCTAssertEqual(updates.last?["state"], "accepted")
    XCTAssertEqual(relay.editIDs, [], "an answered edit is forgotten")
  }

  func testTheAppsOwnChatStepsAsideWhileAttached() async throws {
    let target = AgentSession(store: appStore, host: app)
    _ = try InProcessAgentLink(target.link).send(["op": "agent.attach", "attached": true])
    XCTAssertEqual(appStore.status, "Claude runs in the Agent app for this app now: chat there.")
    do {
      try await target.send(.init(text: "Hi"), chat: appStore.selectedChatID)
      XCTFail("an attached app's own chat sends nothing")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "attached")
    }
    _ = try InProcessAgentLink(target.link).send(["op": "agent.attach", "attached": false])
    XCTAssertNil(appStore.status)
  }

  func testTheLinkSocketServesToolCalls() async throws {
    let socket = AutomationSocketServerForTests.make(server)
    defer { socket.stop() }
    let link = SocketAgentLink(path: try XCTUnwrap(socket.metadata["socket"].string))
    let described = try await link.sendAsync(["op": "agent.host.describe"])
    XCTAssertEqual(described["appName"], "FakeApp")
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let reply = try await link.sendAsync(["op": "agent.host.call", "tool": "add", "arguments": ["n": 2], "turn": AgentLinkWire.turn(turn)])
    XCTAssertEqual(AgentLinkWire.outcome(from: reply).isError, false)
    XCTAssertEqual(app.counter, 2)
    do {
      _ = try await link.sendAsync(["op": "agent.host.nope"])
      XCTFail("unknown operations fail")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "unknown_operation")
    }
  }
}

/// A link socket for a test: the one `serveIfEnabled` opens, without its build and XCTest checks.
@MainActor
enum AutomationSocketServerForTests {
  static func make(_ server: AgentLinkServer) -> AutomationSocketServer {
    try! AutomationSocketServer(app: "FakeApp", mode: "agent-link-test") { [weak server] request in
      await MainActor.run { server }?.handle(request) ?? .null
    }
  }
}
