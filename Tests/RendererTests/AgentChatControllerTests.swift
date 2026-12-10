import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import Renderer
import XCTest

/// Stands in for Claude Code: replays a script of stream events and calls the Renderer's tools
/// through the turn's real socket, as the tool bridge would.
final class FakeAgentTransport: AgentTransport, @unchecked Sendable {
  typealias Script = @Sendable (FakeAgentTransport) async throws -> Void
  private let lock = NSLock()
  private let script: Script
  private var eventHandler: (@Sendable ([ClaudeEvent]) -> Void)?
  private var exitHandler: (@Sendable (Int32, String) -> Void)?
  private(set) var launch: ClaudeLaunch?
  private var sentMessages: [AutomationValue] = []
  private var interruptCount = 0
  private var connection: AutomationConnection?
  private var nextBlock = 0

  init(_ script: @escaping Script) { self.script = script }

  var sent: [AutomationValue] { lock.withLock { sentMessages } }
  var interrupted: Bool { lock.withLock { interruptCount > 0 } }

  func start(_ launch: ClaudeLaunch, events: @escaping @Sendable ([ClaudeEvent]) -> Void,
             exit: @escaping @Sendable (Int32, String) -> Void) throws {
    lock.withLock {
      self.launch = launch
      eventHandler = events
      exitHandler = exit
    }
    Task.detached { [self] in
      emit(.initialized(sessionID: "fake", tools: [], toolsConnected: true))
      do { try await script(self) } catch { emit(.result(.init(subtype: "error", isError: true, text: "\(error)", costUSD: nil, sessionID: nil, errors: []))) }
      exitHandler?(0, "")
    }
  }

  func send(_ message: AutomationValue) { lock.withLock { sentMessages.append(message) } }
  func interrupt() { lock.withLock { interruptCount += 1 } }
  func closeInput() {}
  func terminate() {}

  func emit(_ events: ClaudeEvent...) { eventHandler?(events) }

  /// Streams a tool use, calls the tool through the socket, and reports its result to the "model".
  @discardableResult
  func tool(_ name: String, _ arguments: AutomationValue) async throws -> AutomationValue {
    let index = lock.withLock { () -> Int in nextBlock += 1; return nextBlock }
    let id = "toolu_\(index)"
    emit(.blockStarted(index: 0, kind: .toolUse(id: id, name: "mcp__renderer__" + name)),
         .assistant(blocks: [.toolUse(id: id, name: "mcp__renderer__" + name, input: arguments)]))
    let reply = try await Task.detached { [self] in try call(["op": "call", "name": .string(name), "arguments": arguments]) }.value
    let text = reply["content"].array?.first?["text"].string ?? ""
    emit(.toolResult(toolUseID: id, isError: reply["isError"].bool ?? false, text: text))
    return reply
  }

  func toolList() throws -> AutomationValue { try call(["op": "tools"]) }

  private func call(_ message: AutomationValue) throws -> AutomationValue {
    guard let launch = lock.withLock({ self.launch }) else { throw AutomationError("no_launch", "Not started") }
    var fields = message.object ?? [:]
    fields["token"] = .string(launch.toolToken)
    let connection = try lock.withLock { () -> AutomationConnection in
      if let connection { return connection }
      let made = try AutomationConnection(path: launch.toolSocket, timeout: 0)
      self.connection = made
      return made
    }
    return try connection.call(.object(fields))
  }

  func say(_ text: String) {
    emit(.blockStarted(index: 0, kind: .text), .textDelta(index: 0, text: text), .assistant(blocks: [.text(text)]))
  }

  func finish(error: Bool = false) {
    emit(.result(.init(subtype: error ? "error_during_execution" : "success", isError: error, text: error ? nil : "done",
                       costUSD: 0.01, sessionID: "fake", errors: [])))
  }

  func waitForInterrupt() async {
    while !interrupted { try? await Task.sleep(nanoseconds: 10_000_000) }
  }

  func waitForMessages(_ count: Int) async {
    while sent.count < count { try? await Task.sleep(nanoseconds: 10_000_000) }
  }
}

@MainActor
final class AgentChatControllerTests: XCTestCase {
  private var store: AgentChatStore!
  private var cameras: RendererCameras!
  private var document: SceneDocument!
  private var transports: [FakeAgentTransport] = []

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    cameras = RendererCameras()
    cameras.register(id: "view-1", token: UUID()) { _, _ in .null }
    document = SceneDocument(cameras: cameras)
    transports = []
  }

  private func controller(_ scripts: FakeAgentTransport.Script...) -> AgentChatController {
    var queue = scripts
    let controller = AgentChatController(
      store: store, document: document, cameras: cameras,
      environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
      transportFactory: { fatalError("replaced below") })
    let box = TransportBox()
    controller.transportFactory = { [box] in
      MainActor.assumeIsolated { box.next() }
    }
    box.make = { [unowned self] in
      let finishOnly: FakeAgentTransport.Script = { @Sendable agent in agent.finish() }
      let transport = FakeAgentTransport(queue.isEmpty ? finishOnly : queue.removeFirst())
      self.transports.append(transport)
      return transport
    }
    controller.host.renderPNG = { _, _ in Self.png }
    return controller
  }

  @MainActor private final class TransportBox {
    var make: (() -> FakeAgentTransport)?
    func next() -> FakeAgentTransport { make!() }
  }

  nonisolated private static let png: Data = {
    // A 1×1 PNG.
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
  }()

  private var chat: AgentChat { store.selectedChat }

  private func waitUntil(_ condition: @autoclosure () -> Bool, timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      if Date() > deadline { XCTFail("Timed out", file: file, line: line); return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  private func waitForTurnEnd(_ controller: AgentChatController) async {
    await waitUntil(!controller.isRunning && self.chat.turns.last?.status.isTerminal == true)
  }

  // MARK: -

  func testAToolLoopChangesTheSceneInOneUndoStepAndRecordsEachStep() async throws {
    let before = document.snapshot.scene
    let controller = controller({ agent in
      let tools = try agent.toolList()
      XCTAssertTrue(tools["tools"].array?.contains { $0["name"] == "add_objects" } == true)
      try await agent.tool("scene_inspect", [:])
      try await agent.tool("add_objects", ["objects": [["shape": "sphere", "name": "Red Ball", "baseColor": [1, 0, 0]]]])
      try await agent.tool("update_plan", ["items": [["text": "Add the ball", "status": "completed"]]])
      try await agent.tool("render_view", ["view": "right"])
      agent.say("Added [Red Ball](mg://object/x).")
      agent.finish()
    })
    try await controller.send(.init(text: "Add a red ball"), chat: store.selectedChatID)
    await waitForTurnEnd(controller)

    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.status, .completed)
    XCTAssertEqual(chat.title, "Add a red ball")
    XCTAssertEqual(turn.tools.map(\.name), ["scene_inspect", "add_objects", "update_plan", "render_view"])
    XCTAssertTrue(turn.tools.allSatisfy { $0.status == .succeeded }, "\(turn.tools.map { ($0.name, $0.status, $0.result) })")
    let ball = try XCTUnwrap(document.snapshot.scene.objects.first { $0.name == "Red Ball" })
    XCTAssertEqual(ball.material.baseColor, [1, 0, 0])
    XCTAssertEqual(turn.tools[1].touched, [.object(ball.id)])
    XCTAssertEqual(turn.plan, [AgentPlanStep(text: "Add the ball", status: .completed)])
    XCTAssertEqual(turn.renders.count, 1)
    XCTAssertNotNil(turn.renders.first?.before, "A render after a change carries the turn's before image")
    XCTAssertEqual(turn.replyText, "Added [Red Ball](mg://object/x).")
    XCTAssertEqual(turn.costUSD, 0.01)

    XCTAssertTrue(controller.canUndo(turn))
    try controller.undo(turn: turn.id, chat: chat.id)
    XCTAssertEqual(document.snapshot.scene, before)
    XCTAssertTrue(chat.turns.last?.undone == true)

    // The launch names the bridge and resumes nothing yet; the next turn resumes the session.
    let first = try XCTUnwrap(transports.first?.launch)
    XCTAssertTrue(first.arguments.contains("--session-id"))
    XCTAssertTrue(chat.sessionStarted)
  }

  func testASnapshotPutsTheSceneBackInsideTheTurnsUndoStep() async throws {
    let before = document.snapshot.scene
    let controller = controller({ agent in
      try await agent.tool("state_snapshot", ["name": "empty"])
      try await agent.tool("add_objects", ["objects": [["shape": "cube", "name": "Try"]]])
      let restored = try await agent.tool("state_restore", ["name": "empty"])
      XCTAssertEqual(restored["isError"], false)
      agent.finish()
    })
    try await controller.send(.init(text: "Try a cube, then put it back"), chat: store.selectedChatID)
    await waitForTurnEnd(controller)
    XCTAssertEqual(document.snapshot.scene, before)
    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.tools.map(\.status), [.succeeded, .succeeded, .succeeded], "\(turn.tools.map { ($0.name, $0.result) })")
  }

  func testTheRendererServedOverTheLinkRunsItsSceneTools() async throws {
    let controller = controller()
    let server = AgentLinkServer(host: controller.session.link.host, store: AgentChatStore(directory: nil))
    let remote = try RemoteAppHost(link: InProcessAgentLink(server))
    XCTAssertEqual(remote.appName, "Renderer")
    XCTAssertNotNil(remote.catalog.definition("add_objects"))
    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    _ = remote.beginTurn(turn, store: store)
    let added = await remote.call("add_objects", arguments: ["objects": [["shape": "cube", "name": "Linked"]]], turn: turn)
    XCTAssertFalse(added.isError, added.recordText)
    XCTAssertTrue(document.snapshot.scene.objects.contains { $0.name == "Linked" })
    XCTAssertTrue(remote.endTurn(turn, status: .completed))
    XCTAssertTrue(remote.canUndo(group: turn.undoGroup) && remote.undo(group: turn.undoGroup))
    XCTAssertFalse(document.snapshot.scene.objects.contains { $0.name == "Linked" })
  }

  func testAskModeWaitsForApprovalAndADenialChangesNothing() async throws {
    let before = document.snapshot.scene
    let controller = controller({ agent in
      let denied = try await agent.tool("set_shadows", ["enabled": false])
      XCTAssertEqual(denied["isError"], true)
      let allowed = try await agent.tool("set_shadows", ["enabled": false])
      XCTAssertEqual(allowed["isError"], false)
      agent.finish()
    })
    controller.setMode(.ask, chat: store.selectedChatID)
    try await controller.send(.init(text: "Turn shadows off"), chat: store.selectedChatID)
    await waitUntil(controller.pendingApprovalID != nil)
    XCTAssertEqual(chat.turns.last?.tools.last?.status, .waiting)
    controller.decide(controller.pendingApprovalID!, .deny)
    await waitUntil(controller.pendingApprovalID != nil)
    XCTAssertEqual(document.snapshot.scene, before)
    controller.decide(controller.pendingApprovalID!, .allowOnce)
    await waitForTurnEnd(controller)
    XCTAssertFalse(document.snapshot.scene.shadowsEnabled)
    let tools = try XCTUnwrap(chat.turns.last?.tools)
    XCTAssertEqual(tools.map(\.status), [.denied, .succeeded])
    let decisions = chat.turns.last!.blocks.compactMap { if case .approval(let a) = $0.block { a.decision } else { nil } }
    XCTAssertEqual(decisions, [.deny, .allowOnce])
  }

  func testPlanModeRefusesChangesThenRunningThePlanSwitchesToAuto() async throws {
    let controller = controller({ agent in
      let refused = try await agent.tool("add_objects", ["objects": [["shape": "cube"]]])
      XCTAssertEqual(refused["isError"], true)
      try await agent.tool("propose_plan", ["summary": "Add a cube", "steps": ["Add a cube", "Render it"]])
      agent.finish()
    }, { agent in
      try await agent.tool("add_objects", ["objects": [["shape": "cube", "name": "Planned"]]])
      agent.finish()
    })
    controller.setMode(.plan, chat: store.selectedChatID)
    let count = document.snapshot.scene.objects.count
    try await controller.send(.init(text: "Plan a cube"), chat: store.selectedChatID)
    await waitForTurnEnd(controller)
    XCTAssertEqual(document.snapshot.scene.objects.count, count)
    XCTAssertEqual(chat.turns[0].tools.first?.status, .denied)
    XCTAssertEqual(chat.turns[0].plan.count, 2)
    let proposal = try XCTUnwrap(chat.turns[0].blocks.first { if case .proposal = $0.block { true } else { false } })

    try await controller.runPlan(chat: chat.id, turn: chat.turns[0].id, block: proposal.id)
    await waitForTurnEnd(controller)
    XCTAssertEqual(chat.mode, .auto)
    XCTAssertEqual(chat.turns.count, 2)
    XCTAssertTrue(document.snapshot.scene.objects.contains { $0.name == "Planned" })
    XCTAssertTrue(transports[1].launch?.arguments.contains("--resume") == true)
  }

  func testStopInterruptsAndKeepsChangesSoFar() async throws {
    let controller = controller({ agent in
      try await agent.tool("set_shadows", ["enabled": false])
      await agent.waitForInterrupt()
      agent.finish(error: true)
    })
    try await controller.send(.init(text: "Do several things"), chat: store.selectedChatID)
    await waitUntil(self.chat.turns.last?.tools.first?.status == .succeeded)
    controller.stop()
    await waitForTurnEnd(controller)
    XCTAssertEqual(chat.turns.last?.status, .stopped)
    XCTAssertFalse(document.snapshot.scene.shadowsEnabled)
  }

  func testAMessageSentWhileRunningReachesTheAgentAsAnInterjection() async throws {
    let controller = controller({ agent in
      await agent.waitForMessages(2)
      agent.say("Got both.")
      agent.finish()
    })
    let id = store.selectedChatID
    try await controller.send(.init(text: "First"), chat: id)
    await waitUntil(self.transports.first?.sent.count == 1)
    try await controller.send(.init(text: "Also this"), chat: id)
    await waitForTurnEnd(controller)
    let text = transports[0].sent[1]["message"]["content"].array?.first?["text"].string ?? ""
    XCTAssertTrue(text.hasPrefix("Also this"), text)
    XCTAssertTrue(chat.turns[0].blocks.contains { if case .interjection(let m) = $0.block { m.text == "Also this" } else { false } })
    XCTAssertEqual(chat.turns.count, 1)
  }

  func testReferencesAreSnapshottedAtSendAndRefReadReportsChanges() async throws {
    let cube = try XCTUnwrap(document.snapshot.scene.objects.first { $0.shape == .cube })
    let controller = controller({ agent in
      try await agent.tool("update_objects", ["updates": [["id": .string(cube.id.uuidString), "name": "Crate"]]])
      let read = try await agent.tool("ref_read", ["uri": .string(AgentReference.object(cube.id).uri)])
      let text = read["content"].array?.first?["text"].string ?? ""
      XCTAssertTrue(text.contains("changedSinceSend") && text.contains("Crate") && text.contains("Cube"), text)
      agent.finish()
    })
    try await controller.send(.init(text: "Rename [Cube](\(AgentReference.object(cube.id).uri))", references: [.object(cube.id)]),
                              chat: store.selectedChatID)
    await waitForTurnEnd(controller)
    let sent = try XCTUnwrap(chat.turns.first?.message.references.first)
    XCTAssertEqual(sent.label, "Cube")
    XCTAssertEqual(sent.snapshot["name"], "Cube")
    let firstMessage = transports[0].sent[0]["message"]["content"].array?.first?["text"].string ?? ""
    XCTAssertTrue(firstMessage.contains("<references>") && firstMessage.contains(cube.id.uuidString), firstMessage)
    XCTAssertFalse(firstMessage.contains("selectedIDs"), "The selection is never attached")

    let display = AgentReferenceResolver(document: document, cameras: cameras, store: store)
      .display(.object(cube.id), chat: chat, sentLabel: "Cube")
    XCTAssertEqual(display.label, "Crate")
    XCTAssertEqual(display.state, .renamed(previous: "Cube"))
  }

  func testRewindRestoresTheSceneAndStartsAFreshSessionSeededWithEarlierTurns() async throws {
    let document = self.document!
    let controller = controller({ agent in
      try await agent.tool("add_objects", ["objects": [["shape": "cube", "name": "One"]]])
      agent.say("Added One.")
      agent.finish()
    }, { agent in
      try await agent.tool("add_objects", ["objects": [["shape": "cube", "name": "Two"]]])
      let doomed = document.snapshot.scene.objects.first { $0.name == "One" }!.id
      try await agent.tool("delete_objects", ["ids": [.string(doomed.uuidString)]])
      agent.finish()
    }, { agent in agent.finish() })
    let id = store.selectedChatID
    try await controller.send(.init(text: "Add one"), chat: id)
    await waitForTurnEnd(controller)
    let afterFirst = document.snapshot.scene
    let one = try XCTUnwrap(afterFirst.objects.first { $0.name == "One" })
    try await controller.send(.init(text: "Add two"), chat: id)
    await waitForTurnEnd(controller)
    let resolver = AgentReferenceResolver(document: document, cameras: cameras, store: store)
    XCTAssertEqual(resolver.display(.object(one.id), chat: chat).state, .deleted(note: "Deleted in turn 2", turn: 2))

    let session = chat.sessionID
    try controller.rewind(chat: id, toBefore: 2)
    XCTAssertEqual(document.snapshot.scene, afterFirst)
    XCTAssertTrue(chat.turns[1].rewound)
    XCTAssertNotEqual(chat.sessionID, session)
    XCTAssertFalse(chat.sessionStarted)
    XCTAssertTrue(chat.seed?.contains("Add one") == true)
    XCTAssertEqual(resolver.display(.object(one.id), chat: chat).state, .normal)

    try await controller.send(.init(text: "Next"), chat: id)
    await waitForTurnEnd(controller)
    let seeded = transports[2].sent[0]["message"]["content"].array?.first?["text"].string ?? ""
    XCTAssertTrue(seeded.hasPrefix("<conversation_so_far>"), seeded)
    XCTAssertTrue(transports[2].launch?.arguments.contains("--session-id") == true)
    XCTAssertNil(chat.seed)
  }

  func testAnotherChatCannotStartWhileATurnRuns() async throws {
    let controller = controller({ agent in await agent.waitForInterrupt(); agent.finish(error: true) })
    let first = store.selectedChatID
    try await controller.send(.init(text: "Long"), chat: first)
    _ = store.newChat()
    let second = store.selectedChatID
    XCTAssertNotEqual(first, second)
    do {
      try await controller.send(.init(text: "Other"), chat: second)
      XCTFail("Expected busy")
    } catch {}
    controller.stop()
    await waitUntil(!controller.isRunning)
  }

  func testTheAgentQueriesTheAppGraphAndEachMessageCarriesItsSummary() async throws {
    let cube = try XCTUnwrap(document.snapshot.scene.objects.first)
    let controller = controller({ agent in
      let query = try await agent.tool("graph_query", ["query": .string(cube.name), "depth": 1])
      let text = query["content"].array?.first?["text"].string ?? ""
      XCTAssertTrue(text.contains("NODE " + AgentReference.object(cube.id).uri), text)
      let explain = try await agent.tool("graph_explain", ["id": .string(AgentReference.object(cube.id).uri)])
      XCTAssertTrue((explain["content"].array?.first?["text"].string ?? "").contains("--has_material-->"))
      let path = try await agent.tool("graph_path", ["from": .string(AgentReference.object(cube.id).uri), "to": "mg://viewport/view-1"])
      XCTAssertTrue((path["content"].array?.first?["text"].string ?? "").contains("--renders--"))
      let report = try await agent.tool("graph_report", [:])
      XCTAssertTrue((report["content"].array?.first?["text"].string ?? "").contains("kinds: "))
      // A graph-only item reads through ref_read too.
      let material = try await agent.tool("ref_read", ["uri": .string("mg://material/" + cube.id.uuidString)])
      XCTAssertTrue((material["content"].array?.first?["text"].string ?? "").hasPrefix("NODE mg://material/"))
      let bad = try await agent.tool("graph_query", ["query": "cube", "depth": 9])
      XCTAssertEqual(bad["isError"], true)
      agent.finish()
    })
    try await controller.send(.init(text: "What is in the scene?"), chat: store.selectedChatID)
    await waitForTurnEnd(controller)
    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.tools.map(\.status), [.succeeded, .succeeded, .succeeded, .succeeded, .succeeded, .failed])
    XCTAssertEqual(turn.tools.first?.summary, cube.name)
    let message = transports[0].sent[0]["message"]["content"].array?.first?["text"].string ?? ""
    XCTAssertTrue(message.contains("<graph>\nscene \"Untitled\" rev 0"), message)
    XCTAssertFalse(message.contains("since your last turn"), "The first turn has nothing to compare with")
    XCTAssertTrue(AgentToolHost.names.contains("graph_query"))
    for name in ["graph_query", "graph_explain", "graph_path", "graph_report"] {
      XCTAssertEqual(AgentToolHost.definition(name)?.effect, .readOnly, name)
    }
  }

  func testTheNextTurnsGraphNamesWhatTheUserChangedBetweenTurns() async throws {
    let sphere = try XCTUnwrap(document.snapshot.scene.objects.first { $0.shape == .sphere })
    let controller = controller({ agent in
      try await agent.tool("delete_objects", ["ids": [.string(sphere.id.uuidString)]])
      agent.finish()
    }, { agent in
      // What turn 1 deleted, from the chat's part of the graph.
      let query = try await agent.tool("graph_query", ["query": "delete_objects", "depth": 1])
      let text = query["content"].array?.first?["text"].string ?? ""
      XCTAssertTrue(text.contains("--deleted--> " + AgentReference.object(sphere.id).uri), text)
      let report = try await agent.tool("graph_report", ["since": "last_turn"])
      XCTAssertTrue((report["content"].array?.first?["text"].string ?? "").contains("+Crate (object)"))
      agent.finish()
    })
    try await controller.send(.init(text: "Delete the sphere"), chat: store.selectedChatID)
    await waitForTurnEnd(controller)
    // The user edits between turns.
    document.add(.cube) { $0.name = "Crate" }
    try await controller.send(.init(text: "What changed?"), chat: store.selectedChatID)
    await waitForTurnEnd(controller)
    let message = transports[1].sent[0]["message"]["content"].array?.first?["text"].string ?? ""
    XCTAssertTrue(message.contains("since your last turn: +Crate (object)"), message)
    XCTAssertFalse(message.contains("−\(sphere.name)"), "The agent's own deletion was before its last turn ended")
    XCTAssertEqual(chat.turns.last?.tools.map(\.status), [.succeeded, .succeeded])
  }

  func testChatsPersistAndReloadWithRunningWorkMarkedFailed() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chat-store-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let saved = AgentChatStore(directory: directory)
    let id = saved.selectedChatID
    saved.update(id) { chat in
      chat.title = "Kept"
      var turn = AgentTurn(number: 1, message: .init(text: "hello"), mode: .auto)
      turn.blocks = [.init(block: .text("hi")), .init(block: .tool(.init(callID: "a", name: "scene_inspect", arguments: [:],
                                                                          summary: "", status: .running, started: Date())))]
      chat.turns = [turn]
    }
    saved.flush()
    let loaded = AgentChatStore(directory: directory)
    let chat = try XCTUnwrap(loaded.chat(id))
    XCTAssertEqual(chat.title, "Kept")
    XCTAssertEqual(chat.turns.first?.status, .failed)
    XCTAssertEqual(chat.turns.first?.tools.first?.status, .cancelled)
  }
}
