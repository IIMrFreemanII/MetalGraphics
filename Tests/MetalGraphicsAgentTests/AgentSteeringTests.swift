import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// Queued follow-ups, edit and resend, and branching a chat, on the session and through `chat.*`.
@MainActor
final class AgentSteeringTests: XCTestCase {
  private var store: AgentChatStore!
  private var app: FakeApp!
  private var transports: [FakeClaude] = []
  private var root: URL!

  /// Held open by a script that stands in for a turn that is still running.
  private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    func open() { lock.withLock { isOpen = true } }
    var opened: Bool { lock.withLock { isOpen } }
  }

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    app = FakeApp()
    transports = []
    root = FileManager.default.temporaryDirectory.appendingPathComponent("steering-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    app.root = root
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func session(_ scripts: FakeClaude.Script...) -> AgentSession {
    let box = Box()
    var queue = scripts
    box.make = { [unowned self] in
      let finishOnly: FakeClaude.Script = { @Sendable agent in agent.finish() }
      let transport = FakeClaude(queue.isEmpty ? finishOnly : queue.removeFirst())
      self.transports.append(transport)
      return transport
    }
    return AgentSession(store: store, host: app,
                        environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                        transportFactory: { [box] in MainActor.assumeIsolated { box.make!() } })
  }

  @MainActor private final class Box {
    var make: (() -> FakeClaude)?
  }

  /// A script that waits for the gate, then finishes (or, with `finishing` false, just exits).
  private func held(_ gate: Gate, finishing: Bool = true) -> FakeClaude.Script {
    { @Sendable agent in
      while !gate.opened { try await Task.sleep(nanoseconds: 5_000_000) }
      if finishing { agent.finish() }
    }
  }

  private var chat: AgentChat { store.selectedChat }

  private func waitForIdle(_ session: AgentSession, turns: Int) async {
    await waitUntil(!session.isRunning && self.chat.turns.count == turns && self.chat.turns.last?.status.isTerminal == true)
  }

  private func turn(_ number: Int, _ text: String, rewound: Bool = false) -> AgentTurn {
    var turn = AgentTurn(number: number, message: AgentUserMessage(text: text), status: .completed, mode: .auto)
    turn.rewound = rewound
    turn.undoGroup = UUID()
    return turn
  }

  // MARK: - Queue

  func testAQueuedMessageIsSentAsTheNextTurnWhenTheRunningOneCompletes() async throws {
    let gate = Gate()
    let session = session(held(gate))
    let chatID = store.selectedChatID
    try await session.send(.init(text: "First"), chat: chatID)
    let reference = AgentReference.turn(1)
    session.queue(.init(text: "Second", references: [reference], images: [Data([1])]), chat: chatID)
    XCTAssertEqual(chat.queued.map(\.text), ["Second"])
    XCTAssertEqual(chat.queued.first?.references, [reference])
    XCTAssertEqual(chat.turns.count, 1, "queued, not sent")
    gate.open()
    await waitForIdle(session, turns: 2)
    XCTAssertEqual(chat.turns.map(\.message.text), ["First", "Second"])
    XCTAssertEqual(chat.turns[1].message.references.map(\.reference), [reference])
    XCTAssertTrue(chat.queued.isEmpty)
  }

  func testQueuedMessagesStartTheNextTurnsInOrder() async throws {
    let gate = Gate()
    let session = session(held(gate))
    let chatID = store.selectedChatID
    try await session.send(.init(text: "First"), chat: chatID)
    session.queue(.init(text: "Second"), chat: chatID)
    session.queue(.init(text: "Third"), chat: chatID)
    gate.open()
    await waitForIdle(session, turns: 3)
    XCTAssertEqual(chat.turns.map(\.message.text), ["First", "Second", "Third"])
    XCTAssertTrue(chat.queued.isEmpty)
  }

  func testAStoppedTurnLeavesTheQueueAlone() async throws {
    let gate = Gate()
    let session = session(held(gate, finishing: false))
    let chatID = store.selectedChatID
    try await session.send(.init(text: "First"), chat: chatID)
    session.queue(.init(text: "Later"), chat: chatID)
    session.stop()
    gate.open()
    await waitUntil(!session.isRunning && self.chat.turns.last?.status == .stopped)
    try await Task.sleep(nanoseconds: 150_000_000)
    XCTAssertEqual(chat.turns.count, 1)
    XCTAssertEqual(chat.queued.map(\.text), ["Later"], "the composer row shows it")
  }

  func testQueueingWhileIdleSendsAtOnce() async throws {
    let session = session()
    session.queue(.init(text: "Now"), chat: store.selectedChatID)
    await waitUntil(self.chat.turns.count == 1)
    XCTAssertEqual(chat.turns.first?.message.text, "Now")
    XCTAssertTrue(chat.queued.isEmpty)
  }

  func testUnqueueTakesAnEntryOutAndAnOutOfRangeIndexReturnsNil() async throws {
    let gate = Gate()
    let session = session(held(gate))
    let chatID = store.selectedChatID
    try await session.send(.init(text: "First"), chat: chatID)
    session.queue(.init(text: "A"), chat: chatID)
    session.queue(.init(text: "B"), chat: chatID)
    XCTAssertNil(session.unqueue(at: 2, chat: chatID))
    XCTAssertNil(session.unqueue(at: -1, chat: chatID))
    XCTAssertEqual(session.unqueue(at: 0, chat: chatID)?.text, "A")
    XCTAssertEqual(chat.queued.map(\.text), ["B"])
    gate.open()
    await waitForIdle(session, turns: 2)
    XCTAssertEqual(chat.turns.map(\.message.text), ["First", "B"])
  }

  // MARK: - Resend

  func testResendRewindsAndSendsTheOriginalTextOrAReplacement() async throws {
    let session = session()
    let chatID = store.selectedChatID
    try await session.send(.init(text: "Original", references: [.turn(1)]), chat: chatID)
    await waitForIdle(session, turns: 1)
    let first = chat.sessionID
    try await session.resend(chat: chatID, turn: 1)
    await waitForIdle(session, turns: 2)
    XCTAssertTrue(chat.turns[0].rewound)
    XCTAssertEqual(chat.turns[1].message.text, "Original")
    XCTAssertEqual(chat.turns[1].message.references.map(\.reference), [.turn(1)])
    XCTAssertNotEqual(chat.sessionID, first, "a fresh session")
    try await session.resend(chat: chatID, turn: 2, text: "Changed")
    await waitForIdle(session, turns: 3)
    XCTAssertTrue(chat.turns[1].rewound)
    XCTAssertEqual(chat.turns[2].message.text, "Changed")
  }

  func testResendOfAMissingTurnThrows() async throws {
    let session = session()
    do {
      try await session.resend(chat: store.selectedChatID, turn: 9)
      XCTFail("no such turn")
    } catch AgentSession.SessionError.notFound {}
  }

  // MARK: - Branch

  func testBranchCopiesTheTurnsUpToOneAndLeavesTheOldChatAlone() throws {
    let session = session()
    let old = store.selectedChatID
    var turns = [turn(1, "One"), turn(2, "Two", rewound: true), turn(3, "Three"), turn(4, "Four")]
    turns[2].checkpoint = nil
    store.update(old) { chat in
      chat.title = "Fix the toolbar"
      chat.turns = turns
      chat.mode = .plan
      chat.model = "claude-sonnet-5-5"
      chat.effort = .high
    }
    let name = try store.writeFile(chat: old, data: Data([1, 2, 3]))
    let before = store.chat(old)
    let created = try session.branch(chat: old, turn: 3)
    XCTAssertNotEqual(created, old)
    let branch = try XCTUnwrap(store.chat(created))
    XCTAssertEqual(branch.turns.map(\.number), [1, 3], "up to turn 3, the rewound one left out")
    XCTAssertTrue(branch.turns.allSatisfy { $0.undoGroup == nil }, "no Undo turn in a branch")
    XCTAssertEqual(branch.parent, AgentChatParent(chatID: old, title: "Fix the toolbar", turn: 3))
    XCTAssertEqual(branch.mode, .plan)
    XCTAssertEqual(branch.model, "claude-sonnet-5-5")
    XCTAssertEqual(branch.effort, .high)
    XCTAssertEqual(branch.seed, AgentPrompts.seed(from: branch.turns, catalog: app.catalog))
    XCTAssertNotNil(branch.seed)
    XCTAssertNotEqual(branch.sessionID, before?.sessionID)
    XCTAssertFalse(branch.sessionStarted)
    XCTAssertEqual(store.selectedChatID, created)
    XCTAssertEqual(store.readFile(chat: created, name: name), Data([1, 2, 3]), "its files came along")
    XCTAssertEqual(store.chat(old), before, "the original is as it was")
  }

  func testBranchOfAMissingTurnThrows() throws {
    let session = session()
    store.update(store.selectedChatID) { $0.turns = [turn(1, "One")] }
    let chats = store.summaries.count
    XCTAssertThrowsError(try session.branch(chat: store.selectedChatID, turn: 999)) { error in
      guard case AgentSession.SessionError.notFound = error else { return XCTFail("\(error)") }
    }
    XCTAssertEqual(store.summaries.count, chats)
  }

  // MARK: - Commands

  func testTheFourCommandsAndInspect() async throws {
    let gate = Gate()
    let session = session(held(gate))
    let chatID = store.selectedChatID
    XCTAssertTrue(["queue", "unqueue", "resend", "branch"].allSatisfy(AgentAutomation.chatCommands.contains))
    var inspected = try await AgentAutomation.perform("inspect", [:], controller: session)
    XCTAssertEqual(inspected["queued"].array?.count, 0)
    XCTAssertEqual(inspected["parent"], .null)

    try await session.send(.init(text: "First"), chat: chatID)
    inspected = try await AgentAutomation.perform("queue", ["text": "Later", "references": [.string(AgentReference.turn(1).uri)]], controller: session)
    XCTAssertEqual(inspected["queued"].array?.map { $0["text"] }, ["Later"])
    XCTAssertEqual(inspected["queued"].array?.first?["references"].array?.compactMap(\.string), [AgentReference.turn(1).uri])
    do {
      _ = try await AgentAutomation.perform("unqueue", ["index": 5], controller: session)
      XCTFail("index 5 is out of range")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_arguments")
    }
    do {
      _ = try await AgentAutomation.perform("queue", ["text": "x", "references": ["nope"]], controller: session)
      XCTFail("not a URI")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_arguments")
    }
    inspected = try await AgentAutomation.perform("unqueue", ["index": 0], controller: session)
    XCTAssertEqual(inspected["queued"].array?.count, 0)
    gate.open()
    await waitForIdle(session, turns: 1)

    inspected = try await AgentAutomation.perform("resend", ["turn": 1, "text": "Again"], controller: session)
    await waitForIdle(session, turns: 2)
    XCTAssertEqual(chat.turns[1].message.text, "Again")
    XCTAssertEqual(inspected["turns"].array?.first?["rewound"], true)

    inspected = try await AgentAutomation.perform("branch", ["turn": 2], controller: session)
    XCTAssertNotEqual(inspected["chatID"].string, chatID.uuidString, "the new chat")
    XCTAssertEqual(inspected["parent"]["chatID"].string, chatID.uuidString)
    XCTAssertEqual(inspected["parent"]["turn"].number, 2)
    XCTAssertEqual(inspected["turns"].array?.count, 1)
    XCTAssertEqual(store.selectedChatID.uuidString, inspected["chatID"].string)

    for (name, arguments) in [("branch", ["turn": 999] as AutomationValue), ("resend", ["turn": 999]), ("branch", [:])] {
      do {
        _ = try await AgentAutomation.perform(name, arguments, controller: session)
        XCTFail("\(name) \(arguments) should be invalid")
      } catch let error as AutomationError {
        XCTAssertEqual(error.code, "invalid_arguments")
      }
    }
  }

  func testOldJSONWithoutQueuedAndParentDecodes() throws {
    var chat = AgentChat(turns: [turn(1, "One")])
    chat.queued = [AgentQueuedMessage(text: "Later", references: [.turn(1)])]
    chat.parent = AgentChatParent(chatID: UUID(), title: "Parent", turn: 2)
    let decoded = try JSONDecoder().decode(AgentChat.self, from: JSONEncoder().encode(chat))
    XCTAssertEqual(decoded, chat)

    let data = try JSONEncoder().encode(AgentChat(turns: [turn(1, "One")]))
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object.removeValue(forKey: "queuedMessages")
    object.removeValue(forKey: "parent")
    let old = try JSONDecoder().decode(AgentChat.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertEqual(old.queued, [])
    XCTAssertNil(old.parent)
  }
}
