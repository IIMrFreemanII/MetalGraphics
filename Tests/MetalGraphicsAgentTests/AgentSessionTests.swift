import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

@MainActor
final class AgentSessionTests: XCTestCase {
  private var store: AgentChatStore!
  private var app: FakeApp!
  private var transports: [FakeClaude] = []
  private var root: URL!

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    app = FakeApp()
    transports = []
    root = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources/Kit"), withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func session(_ scripts: FakeClaude.Script..., builtIns: Bool = false) -> AgentSession {
    if builtIns {
      app.root = root
      app.builtIns = ["Read", "Edit", "Write", "Bash"]
    }
    let box = Box()
    var queue = scripts
    box.make = { [unowned self] in
      let finishOnly: FakeClaude.Script = { @Sendable agent in agent.finish() }
      let transport = FakeClaude(queue.isEmpty ? finishOnly : queue.removeFirst())
      self.transports.append(transport)
      return transport
    }
    let session = AgentSession(store: store, host: app,
                               builtInRules: AgentBuiltInRules(writeFolders: ["Sources/Kit"], autoCommands: [#"swift build"#]),
                               environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                               transportFactory: { [box] in MainActor.assumeIsolated { box.make!() } })
    return session
  }

  @MainActor private final class Box {
    var make: (() -> FakeClaude)?
  }

  private var chat: AgentChat { store.selectedChat }

  private func waitForTurnEnd(_ session: AgentSession, chat: UUID? = nil) async {
    await waitUntil(!session.isRunning && (self.store.chat(chat ?? self.store.selectedChatID)?.turns.last?.status.isTerminal == true))
  }

  // MARK: -

  func testATurnRunsAppToolsInOneUndoGroup() async throws {
    let session = session({ agent in
      let tools = try agent.toolList()
      let names = tools["tools"].array?.compactMap { $0["name"].string } ?? []
      XCTAssertTrue(names.contains("add"))
      XCTAssertFalse(names.contains("approve"), "No built-ins: no approve tool")
      XCTAssertFalse(names.contains("propose_change"), "Only inline chats propose changes")
      try await agent.tool("read_counter", [:])
      try await agent.tool("add", ["n": 2])
      try await agent.tool("add", ["n": 3])
      try await agent.tool("update_plan", ["items": [["text": "Add", "status": "completed"]]])
      agent.say("Added five.")
      agent.finish()
    })
    try await session.send(.init(text: "Add five", references: [.component("Counter")]), chat: store.selectedChatID)
    await waitForTurnEnd(session)

    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.status, .completed)
    XCTAssertEqual(turn.tools.map(\.name), ["read_counter", "add", "add", "update_plan"])
    XCTAssertEqual(turn.tools[1].summary, "+2")
    XCTAssertEqual(turn.tools[1].touched, [.component("Counter")])
    XCTAssertEqual(turn.plan, [AgentPlanStep(text: "Add", status: .completed)])
    XCTAssertEqual(app.counter, 5)
    let launch = try XCTUnwrap(transports.first?.launch)
    XCTAssertTrue(launch.arguments.contains("--restricted"))
    XCTAssertTrue(launch.arguments.contains { $0.split(separator: ",").contains("mcp__app__add") })
    let message = try XCTUnwrap(transports.first?.sentTexts.first)
    XCTAssertTrue(message.contains("<references>") && message.contains("mg://component/Counter"))

    XCTAssertTrue(session.canUndo(turn))
    try session.undo(turn: turn.id, chat: chat.id)
    XCTAssertEqual(app.counter, 0)
    XCTAssertTrue(chat.turns.last?.undone == true)
  }

  func testTurnsRunOpus55ByDefaultAndTheChatsModelAndEffort() async throws {
    let session = self.session()
    // No model, no effort: Opus 5.5 at the CLI's own effort.
    try await session.send(.init(text: "One"), chat: store.selectedChatID)
    await waitForTurnEnd(session)
    var arguments = try XCTUnwrap(transports.last?.launch?.arguments)
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--model")! + 1], "claude-opus-5-5")
    XCTAssertFalse(arguments.contains("--effort"))

    // Through the commands, as the panel's pickers do.
    let commands = AgentAutomation.commands { session }
    var inspect = try await XCTUnwrap(commands["chat.inspect"])([:])
    XCTAssertEqual(inspect["model"], .null)
    XCTAssertEqual(inspect["runsModel"], "claude-opus-5-5")
    XCTAssertEqual(inspect["effort"], .null)
    _ = try await XCTUnwrap(commands["chat.model"])(["model": "claude-sonnet-5-5"])
    inspect = try await XCTUnwrap(commands["chat.effort"])(["effort": "xhigh"])
    XCTAssertEqual(inspect["runsModel"], "claude-sonnet-5-5")
    XCTAssertEqual(inspect["effort"], "xhigh")
    do {
      _ = try await XCTUnwrap(commands["chat.effort"])(["effort": "extreme"])
      XCTFail("an unknown effort is refused")
    } catch {}

    try await session.send(.init(text: "Two"), chat: store.selectedChatID)
    await waitForTurnEnd(session)
    arguments = try XCTUnwrap(transports.last?.launch?.arguments)
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--model")! + 1], "claude-sonnet-5-5")
    XCTAssertEqual(arguments[arguments.firstIndex(of: "--effort")! + 1], "xhigh")
    XCTAssertEqual(chat.turns.last?.effort, .xhigh, "the turn records its effort")
    XCTAssertEqual(chat.turns.last?.model, "claude-sonnet-5-5")

    // A new chat takes both; "default" clears the effort.
    store.select(store.newChat())
    XCTAssertEqual(chat.effort, .xhigh)
    XCTAssertEqual(chat.model, "claude-sonnet-5-5")
    inspect = try await XCTUnwrap(commands["chat.effort"])(["effort": "default"])
    XCTAssertEqual(inspect["effort"], .null)
  }

  func testAskModeApprovesAndPlanModeRefusesChanges() async throws {
    store.update(store.selectedChatID) { $0.mode = .ask }
    let session = session({ agent in
      let denied = try await agent.tool("add", ["n": 1])
      XCTAssertEqual(denied["isError"], true)
      let allowed = try await agent.tool("add", ["n": 1])
      XCTAssertEqual(allowed["isError"], false)
      agent.finish()
    }, { agent in
      let refused = try await agent.tool("add", ["n": 9])
      XCTAssertEqual(refused["isError"], true)
      let plan = try await agent.tool("propose_plan", ["summary": "Add nine", "steps": ["Add"]])
      XCTAssertEqual(plan["isError"], false)
      agent.finish()
    })
    let chatID = store.selectedChatID
    try await session.send(.init(text: "Add one"), chat: chatID)
    await waitUntil(session.pendingApprovalID != nil)
    session.decide(try XCTUnwrap(session.pendingApprovalID), .deny)
    await waitUntil(session.pendingApprovalID != nil)
    session.decide(try XCTUnwrap(session.pendingApprovalID), .allowOnce)
    await waitForTurnEnd(session)
    XCTAssertEqual(app.counter, 1)
    XCTAssertEqual(chat.turns.last?.tools.map(\.status), [.denied, .succeeded])

    session.setMode(.plan, chat: chatID)
    try await session.send(.init(text: "Add nine"), chat: chatID)
    await waitForTurnEnd(session)
    XCTAssertEqual(app.counter, 1)
    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.tools.first?.status, .denied)
    XCTAssertTrue(turn.blocks.contains { if case .proposal = $0.block { true } else { false } })
  }

  // MARK: Asking the user

  nonisolated private static func text(_ reply: AutomationValue) -> String { reply["content"].array?.first?["text"].string ?? "" }

  func testAskUserHoldsTheCallUntilTheUserAnswers() async throws {
    let session = session({ agent in
      let reply = try await agent.tool("ask_user", [
        "question": "Which style?", "options": [["label": "Bordered"], ["label": "Prominent", "description": "Filled"]],
        "allowOther": true,
      ])
      XCTAssertEqual(reply["isError"], false)
      let answer = try JSONDecoder().decode(AutomationValue.self, from: Data(AgentSessionTests.text(reply).utf8))
      XCTAssertEqual(answer["choices"], ["Prominent"])
      XCTAssertEqual(answer["text"], "with an icon")
      agent.say("Prominent it is.")
      agent.finish()
    })
    try await session.send(.init(text: "Style the button"), chat: store.selectedChatID)
    await waitUntil(session.pendingQuestion != nil)
    let question = try XCTUnwrap(session.pendingQuestion)
    XCTAssertEqual(question.options.map(\.label), ["Bordered", "Prominent"])
    XCTAssertEqual(session.status, "Waiting for your answer")
    // A label that is not an option, or two for a single answer, is refused and the call keeps waiting.
    XCTAssertThrowsError(try session.answer(question.id, choices: ["Flat"], text: nil))
    XCTAssertThrowsError(try session.answer(question.id, choices: ["Bordered", "Prominent"], text: nil))
    XCTAssertThrowsError(try session.answer(question.id, choices: [], text: "  "))
    try session.answer(question.id, choices: ["Prominent"], text: " with an icon ")
    await waitForTurnEnd(session)
    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.status, .completed)
    XCTAssertEqual(turn.tools.first?.status, .succeeded)
    let recorded = turn.blocks.compactMap { if case .question(let record) = $0.block { record } else { nil } }
    XCTAssertEqual(recorded.first?.answer, .init(choices: ["Prominent"], text: "with an icon"))
  }

  func testStopCancelsAQuestion() async throws {
    let session = session({ agent in
      let reply = try await agent.tool("ask_user", ["question": "A or B?", "options": [["label": "A"], ["label": "B"]]])
      XCTAssertEqual(reply["isError"], true)
      XCTAssertTrue(AgentSessionTests.text(reply).contains("cancelled"))
      agent.finish()
    })
    try await session.send(.init(text: "Choose"), chat: store.selectedChatID)
    await waitUntil(session.pendingQuestion != nil)
    session.stop()
    await waitForTurnEnd(session)
    XCTAssertNil(session.pendingQuestion)
    let recorded = chat.turns.last?.blocks.compactMap { if case .question(let record) = $0.block { record } else { nil } }
    XCTAssertEqual(recorded?.first?.answer?.cancelled, true)
  }

  func testAskUserChecksItsOptions() throws {
    XCTAssertThrowsError(try AgentCoreTools.question(["question": "Only one?", "options": [["label": "A"]]], id: UUID(), callID: "c"))
    XCTAssertThrowsError(try AgentCoreTools.question(["question": "Twins?", "options": [["label": "A"], ["label": "A"]]], id: UUID(), callID: "c"))
    XCTAssertThrowsError(try AgentCoreTools.question(["question": " ", "options": [["label": "A"], ["label": "B"]]], id: UUID(), callID: "c"))
    let record = try AgentCoreTools.question(["question": "Pick", "options": [["label": "A"], ["label": "B", "description": ""]], "multiSelect": true],
                                             id: UUID(), callID: "c")
    XCTAssertTrue(record.multiSelect)
    XCTAssertNil(record.options[1].description, "an empty description is none")
    XCTAssertEqual(AgentCoreTools.answerValue(.cancelled), ["cancelled": true])
  }

  func testAToolAsksByItsArguments() async throws {
    let session = session({ agent in
      let small = try await agent.tool("add_many", ["n": 5])
      XCTAssertEqual(small["isError"], false, "a small call runs in Auto")
      let big = try await agent.tool("add_many", ["n": 500])
      XCTAssertEqual(big["isError"], false)
      agent.finish()
    })
    try await session.send(.init(text: "Add"), chat: store.selectedChatID)
    await waitUntil(session.pendingApprovalID != nil)
    XCTAssertEqual(app.counter, 5, "only the call above 100 waited")
    session.decide(try XCTUnwrap(session.pendingApprovalID), .allowForTurn)
    await waitForTurnEnd(session)
    XCTAssertEqual(app.counter, 505)
  }

  func testSnapshotsPutTheAppBackAsOneStepOfTheTurn() async throws {
    let session = session({ agent in
      let saved = try await agent.tool("state_snapshot", ["name": "start"])
      XCTAssertEqual(saved["isError"], false)
      try await agent.tool("add", ["n": 7])
      let restored = try await agent.tool("state_restore", ["name": "start"])
      XCTAssertEqual(restored["isError"], false)
      let missing = try await agent.tool("state_restore", ["name": "nope"])
      XCTAssertEqual(missing["isError"], true)
      XCTAssertTrue(AgentSessionTests.text(missing).contains("start"), "the error lists the snapshots")
      let listed = try await agent.tool("state_snapshot", [:])
      XCTAssertTrue(AgentSessionTests.text(listed).contains("start"))
      agent.finish()
    })
    try await session.send(.init(text: "Try and undo"), chat: store.selectedChatID)
    await waitForTurnEnd(session)
    XCTAssertEqual(app.counter, 0)
    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.tools.map(\.name), ["state_snapshot", "add", "state_restore", "state_restore", "state_snapshot"])
    XCTAssertTrue(app.groups.allSatisfy { $0.0 == turn.undoGroup }, "the restore is in the turn's undo group")
  }

  func testAToolThatAlwaysAsksAsksInAuto() async throws {
    let session = session({ agent in
      try await agent.tool("reset_everything", ["n": 4])
      agent.finish()
    })
    try await session.send(.init(text: "Reset"), chat: store.selectedChatID)
    await waitUntil(session.pendingApprovalID != nil)
    session.decide(try XCTUnwrap(session.pendingApprovalID), .allowOnce)
    await waitForTurnEnd(session)
    XCTAssertEqual(app.counter, 4)
  }

  func testBuiltInEditsAreApprovedRecordedAsDiffsAndUndone() async throws {
    let file = root.appendingPathComponent("Sources/Kit/A.swift")
    try "let a = 1\n".write(to: file, atomically: true, encoding: .utf8)
    let path = file.path
    let outside = root.appendingPathComponent("Package.swift").path
    store.update(store.selectedChatID) { $0.mode = .ask }
    let session = session({ agent in
      let tools = try agent.toolList()
      XCTAssertTrue(tools["tools"].array?.contains { $0["name"] == "approve" } == true)
      let edit = try await agent.builtIn("Edit", ["file_path": .string(path), "old_string": "1", "new_string": "2"]) {
        try "let a = 2\n".write(toFile: path, atomically: true, encoding: .utf8)
        return "edited"
      }
      XCTAssertEqual(edit["behavior"], "allow")
      let denied = try await agent.builtIn("Write", ["file_path": .string(outside), "content": "x"]) { "never" }
      XCTAssertEqual(denied["behavior"], "deny")
      agent.finish()
    }, builtIns: true)
    try await session.send(.init(text: "Make a two"), chat: store.selectedChatID)
    await waitUntil(session.pendingApprovalID != nil)
    let approval = chat.turns.last?.blocks.compactMap { if case .approval(let a) = $0.block { a } else { nil } }.last
    XCTAssertEqual(approval?.detail, "Edit: Sources/Kit/A.swift")
    session.decide(try XCTUnwrap(session.pendingApprovalID), .allowOnce)
    await waitForTurnEnd(session)

    let turn = try XCTUnwrap(chat.turns.last)
    let launch = try XCTUnwrap(transports.first?.launch)
    XCTAssertEqual(launch.directory.standardizedFileURL.path, root.standardizedFileURL.path)
    XCTAssertTrue(launch.arguments.contains("mcp__app__approve"))
    XCTAssertEqual(turn.checkpoint?.files?["Sources/Kit/A.swift"]?.old, "let a = 1\n")
    XCTAssertEqual(turn.checkpoint?.files?["Sources/Kit/A.swift"]?.new, "let a = 2\n")
    let diff = turn.blocks.compactMap { if case .diff(let d) = $0.block { d } else { nil } }.first
    XCTAssertEqual(diff?.file, "Sources/Kit/A.swift")
    XCTAssertEqual(diff?.newText, "let a = 2\n")
    XCTAssertEqual(turn.tools.first { $0.name == "Edit" }?.touched, [.source("Sources/Kit/A.swift")])
    XCTAssertEqual(turn.tools.first { $0.name == "Write" }?.status, .denied)
    XCTAssertFalse(FileManager.default.fileExists(atPath: outside))

    XCTAssertTrue(session.canUndo(turn))
    try session.undo(turn: turn.id, chat: chat.id)
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "let a = 1\n")
  }

  func testRewindRestoresTheAppAndFilesAndStartsAFreshSession() async throws {
    let file = root.appendingPathComponent("Sources/Kit/B.swift")
    try "one\n".write(to: file, atomically: true, encoding: .utf8)
    let path = file.path
    let session = session({ agent in
      try await agent.tool("add", ["n": 7])
      try await agent.builtIn("Write", ["file_path": .string(path), "content": "two\n"]) {
        try "two\n".write(toFile: path, atomically: true, encoding: .utf8)
        return "ok"
      }
      agent.finish()
    }, builtIns: true)
    let chatID = store.selectedChatID
    let before = chat.sessionID
    try await session.send(.init(text: "Change things"), chat: chatID)
    await waitForTurnEnd(session)
    XCTAssertEqual(app.counter, 7)
    try session.rewind(chat: chatID, toBefore: 1)
    XCTAssertEqual(app.counter, 0)
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "one\n")
    XCTAssertTrue(chat.turns[0].rewound)
    XCTAssertNotEqual(chat.sessionID, before)
  }

  func testEventsReachOnlyARunningTurnAndOtherwiseWaitAsChips() async throws {
    let session = session({ agent in
      try await agent.tool("add", ["n": 1])
      await agent.waitForMessages(2)
      agent.finish()
    })
    let chatID = store.selectedChatID
    session.post(kind: "reload", title: "Idle reload", toRunningTurn: true)
    XCTAssertEqual(chat.idleEvents?.map(\.title), ["Idle reload"], "No turn: kept as a chip")

    try await session.send(.init(text: "Go"), chat: chatID)
    await waitUntil(self.chat.turns.last?.tools.first?.status == .succeeded)
    session.post(kind: "reload_failed", title: "Build broke", detail: "A.swift:3: error", subject: .source("Sources/A.swift"))
    session.post(kind: "check_failed", title: "Golden differs")
    await waitForTurnEnd(session)

    let texts = try XCTUnwrap(transports.first?.sentTexts)
    XCTAssertEqual(texts.count, 2, "Two events in 250 ms are one message")
    XCTAssertTrue(texts[1].hasPrefix("<app_event>") && texts[1].contains("Build broke") && texts[1].contains("Golden differs"))
    let events = chat.turns.last?.blocks.compactMap { if case .event(let e) = $0.block { e.title } else { nil } }
    XCTAssertEqual(events, ["Build broke", "Golden differs"])
    XCTAssertEqual(session.events.recent.count, 3)
    let idle = try XCTUnwrap(chat.idleEvents?.first)
    session.dismissEvent(idle.id, chat: chatID)
    XCTAssertEqual(chat.idleEvents ?? [], [])
  }

  func testAnInlineEditProposesAChangeTheUserAccepts() async throws {
    let session = session({ agent in
      let tools = try agent.toolList()
      XCTAssertTrue(tools["tools"].array?.contains { $0["name"] == "propose_change" } == true)
      let refused = try await agent.tool("add", ["n": 5])
      XCTAssertEqual(refused["isError"], true, "Inline: changes are proposed, not made")
      let proposed = try await agent.tool("propose_change", ["kind": "count", "summary": "Add five", "arguments": ["n": 5]])
      XCTAssertEqual(proposed["isError"], false)
      agent.finish()
    })
    let selected = store.selectedChatID
    let inline = try await session.startInline(text: "Make it five", reference: .component("Counter"))
    XCTAssertNotEqual(inline, selected)
    XCTAssertEqual(store.selectedChatID, selected, "The inline chat is hidden")
    XCTAssertFalse(store.summaries.contains { $0.id == inline })
    await waitForTurnEnd(session, chat: inline)
    XCTAssertEqual(app.counter, 0)
    let pending = try XCTUnwrap(session.pendingChange(chat: inline))
    XCTAssertEqual(pending.change.summary, "Add five")
    XCTAssertEqual(pending.change.preview["after"]["counter"], 5)
    try session.resolveChange(pending.change.id, accept: true, chat: inline)
    XCTAssertEqual(app.counter, 5)
    XCTAssertNil(session.pendingChange(chat: inline))
    XCTAssertThrowsError(try session.resolveChange(pending.change.id, accept: false, chat: inline))
  }

  func testAutomationCallsRunOutsideATurnAndListTheTools() async throws {
    let session = session()
    let tools = AgentAutomation.tools(app.catalog)["tools"].array ?? []
    XCTAssertEqual(tools.compactMap { $0["name"].string }, ["read_counter", "add", "reset_everything", "add_many"])
    XCTAssertEqual(tools[1]["effect"], "document")
    let result = try await AgentAutomation.call(["tool": "add", "arguments": ["n": 3]], session: session)
    XCTAssertEqual(result["isError"], false)
    XCTAssertEqual(result["touched"], ["mg://component/Counter"])
    XCTAssertEqual(app.counter, 3)
    let unknown = try await AgentAutomation.call(["tool": "propose_change"], session: session)
    XCTAssertEqual(unknown["isError"], true)
  }

  func testARelaunchRequestIsHandedOverAfterTheTurnAndResumes() async throws {
    let session = session({ agent in
      try await agent.tool("read_counter", [:])
      agent.finish()
    }, { agent in
      agent.say("Continuing.")
      agent.finish()
    })
    var handed: AgentResumeRecord?
    session.onRelaunch = { handed = $0 }
    let chatID = store.selectedChatID
    try await session.send(.init(text: "Change a stored property"), chat: chatID)
    await waitUntil(session.runningTurn != nil)
    XCTAssertNil(session.requestRelaunch(reason: "new stored property", turn: try XCTUnwrap(session.runningTurn)))
    await waitForTurnEnd(session)
    let record = try XCTUnwrap(handed)
    XCTAssertEqual(record.chatID, chatID)
    XCTAssertEqual(record.relaunches, 1)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString)")
    try record.write(to: folder)
    let read = try XCTUnwrap(AgentResumeRecord.take(from: folder))
    XCTAssertEqual(read.chatID, record.chatID)
    XCTAssertNil(AgentResumeRecord.take(from: folder), "A record resumes once")

    try await session.resume(read, message: "Relaunched; continue.")
    await waitForTurnEnd(session)
    let turn = try XCTUnwrap(chat.turns.last)
    XCTAssertEqual(turn.number, 2)
    guard case .relaunch(let reason) = turn.blocks.first?.block else { return XCTFail("The relaunch row comes first") }
    XCTAssertEqual(reason, "new stored property")
    XCTAssertTrue(transports.last?.launch?.arguments.contains("--resume") == true, "The same Claude session continues")
  }

  func testTheChatGraphHasChecksAndEvents() async throws {
    let catalog = app.catalog
    store.update(store.selectedChatID) { chat in
      var turn = AgentTurn(number: 1, message: AgentUserMessage(text: "Check it"), mode: .auto)
      turn.blocks = [AgentBlockEntry(block: .check(AgentCheckRecord(index: 1, title: "Golden Button/Primary",
        items: [.init(title: "light", passed: true), .init(title: "dark", passed: false, detail: "3.2% differ")],
        subject: .story("Button", "Primary"))))]
      turn.status = .completed
      chat.turns = [turn]
    }
    let inbox = AgentEventInbox()
    _ = inbox.add(kind: "reload", title: "Reloaded ListRow.swift", detail: "", subject: .source("Sources/MetalGraphicsLib/ListRow.swift"))
    let graph = AppGraphSession(providers: [ChatGraphProvider(store: store, catalog: catalog), AgentEventGraphProvider(inbox: inbox)])
    let explained = await graph.explain("mg://check/1/1").text
    XCTAssertTrue(explained.contains("--failed_in--> mg://story/Button/Primary"), explained)
    let event = await graph.explain("mg://event/1").text
    XCTAssertTrue(event.contains("--about--> mg://source/Sources/MetalGraphicsLib/ListRow.swift"), event)
  }
}

import AppGraph

@MainActor
final class AgentActionsTests: XCTestCase {
  func testAnActionSendsItsPromptWithTheItemsInItsMode() async throws {
    let store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    let app = FakeApp()
    let session = AgentSession(store: store, host: app,
                               environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                               transportFactory: { FakeClaude { agent in agent.finish() } })
    var inlined: AgentReference?
    var shown = false
    let actions = AgentActions([
      AgentAction("Why is this misaligned?", kinds: [.canvas], mode: .ask) { "Why is \(AgentAction.link($0[0])) misaligned?" },
      AgentAction("Edit in place", kinds: [.canvas, .source], inline: true),
    ])
    actions.openInline = { inlined = $0 }
    actions.showChat = { shown = true }
    let node = AgentReference.canvas("Button", "Primary", path: ["0", "label:Save"])
    XCTAssertEqual(actions.actions(for: [node]).map(\.title), ["Why is this misaligned?", "Edit in place"])
    XCTAssertEqual(actions.actions(for: [.source("A.swift")]).map(\.title), ["Edit in place"])
    XCTAssertTrue(actions.actions(for: [.component("Button")]).isEmpty)

    let listed = try await actions.commands({ session })["agent.actions"]!(["uris": [.string(node.uri)]])
    XCTAssertEqual(listed["actions"].array?.count, 2)
    _ = try await actions.commands({ session })["agent.act"]!(["title": "Why is this misaligned?", "uris": [.string(node.uri)]])
    await waitUntil(!session.isRunning && store.selectedChat.turns.last?.status.isTerminal == true)
    let turn = try XCTUnwrap(store.selectedChat.turns.last)
    XCTAssertEqual(turn.message.text, "Why is [label:Save](\(node.uri)) misaligned?")
    XCTAssertEqual(turn.message.references.map(\.reference), [node])
    XCTAssertEqual(turn.mode, .ask)
    XCTAssertTrue(shown)

    try await actions.perform(actions.actions[1], on: [node], session: session)
    XCTAssertEqual(inlined, node)
    do {
      try await actions.perform(actions.actions[0], on: [.component("Button")], session: session)
      XCTFail("An action does not apply to other kinds")
    } catch {}
  }

}

extension AgentSessionTests {
  func testAnAgentInASourceFolderIsToldWhereTheProjectsGuidanceIsInsteadOfGivenIt() async throws {
    XCTAssertEqual(AgentPrompts.repository(root: root, library: nil), "", "nothing to name in a folder without CLAUDE.md or skills")
    try "# Rules".write(to: root.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
    let skill = root.appendingPathComponent(".claude/skills/design-system", isDirectory: true)
    try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
    try "---\nname: design-system\ndescription: Design checklist. Use before building or restyling any UI.\n---\n".write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude/skills/empty"), withIntermediateDirectories: true)

    let session = session({ agent in agent.finish() }, builtIns: true)
    try await session.send(.init(text: "Hi"), chat: store.selectedChatID)
    await waitForTurnEnd(session)
    let arguments = try XCTUnwrap(transports.first?.launch?.arguments)
    let prompt = arguments[try XCTUnwrap(arguments.firstIndex(of: "--system-prompt")) + 1]
    XCTAssertTrue(prompt.hasPrefix(app.systemPrompt))
    XCTAssertTrue(prompt.contains("## The repository") && prompt.contains("CLAUDE.md"), prompt)
    XCTAssertTrue(prompt.contains("  - design-system: Use before building or restyling any UI."), "each skill with when it applies: \(prompt)")
    XCTAssertFalse(prompt.contains("empty"), "only folders with a SKILL.md")
    XCTAssertEqual(arguments[try XCTUnwrap(arguments.firstIndex(of: "--setting-sources")) + 1], "")
  }
}
