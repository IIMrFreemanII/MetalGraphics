import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// Token usage per turn, the context meter's numbers, and Summarize and continue.
@MainActor
final class AgentUsageTests: XCTestCase {
  func testTheCachedShareIsTheCacheReadsOverThePromptRoundedDown() {
    XCTAssertEqual(AgentTurnUsage(input: 400, cacheRead: 11_000, cacheCreation: 1_000).cachedPercent, 88)
    XCTAssertEqual(AgentTurnUsage(input: 1, cacheRead: 999).cachedPercent, 99, "not 100 while some input was new")
    XCTAssertNil(AgentTurnUsage(input: 400, cacheCreation: 1_000).cachedPercent, "writes are not reads")
    XCTAssertNil(AgentTurnUsage().cachedPercent)
  }

  private var store: AgentChatStore!
  private var app: FakeApp!
  private var transports: [FakeClaude] = []

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    app = FakeApp()
    transports = []
  }

  private final class Box: @unchecked Sendable { var make: (() -> FakeClaude)? }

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

  private func waitForTurnEnd(_ session: AgentSession, chat: UUID? = nil) async {
    await waitUntil(!session.isRunning && (self.store.chat(chat ?? self.store.selectedChatID)?.turns.last?.status.isTerminal == true))
  }

  // MARK: - Parsing

  func testAnAssistantLineCarriesItsUsageAndMessageID() throws {
    let line = #"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"text","text":"Hi"}],"usage":{"input_tokens":3,"output_tokens":9,"cache_read_input_tokens":1000,"cache_creation_input_tokens":40}}}"#
    let event = try XCTUnwrap(ClaudeStreamDecoder.decode(Data(line.utf8)))
    XCTAssertEqual(event, .assistant(blocks: [.text("Hi")], usage: ClaudeTokenUsage(input: 3, output: 9, cacheRead: 1000, cacheCreation: 40), messageID: "msg_1"))
    guard case .assistant(_, let usage, _) = event else { return XCTFail() }
    XCTAssertEqual(usage?.prompt, 1043)
  }

  func testAnAssistantLineWithoutUsageHasNone() throws {
    let line = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi"}]}}"#
    XCTAssertEqual(ClaudeStreamDecoder.decode(Data(line.utf8)), .assistant(blocks: [.text("Hi")], usage: nil, messageID: nil))
    XCTAssertNil(ClaudeTokenUsage.parse(.null))
    XCTAssertEqual(ClaudeTokenUsage.parse(["output_tokens": 5]), ClaudeTokenUsage(output: 5))
  }

  func testAResultLineCarriesUsageAndTheLargestContextWindow() throws {
    let line = #"{"type":"result","subtype":"success","is_error":false,"result":"ok","total_cost_usd":0.5,"usage":{"input_tokens":20,"output_tokens":40,"cache_read_input_tokens":400,"cache_creation_input_tokens":60},"modelUsage":{"claude-opus-5-5":{"contextWindow":200000},"claude-haiku-5-5":{"contextWindow":1000000}}}"#
    guard case .result(let result) = try XCTUnwrap(ClaudeStreamDecoder.decode(Data(line.utf8))) else { return XCTFail() }
    XCTAssertEqual(result.usage, ClaudeTokenUsage(input: 20, output: 40, cacheRead: 400, cacheCreation: 60))
    XCTAssertEqual(result.contextWindow, 1_000_000)
    guard case .result(let bare) = try XCTUnwrap(ClaudeStreamDecoder.decode(Data(#"{"type":"result","subtype":"success"}"#.utf8))) else { return XCTFail() }
    XCTAssertNil(bare.usage)
    XCTAssertNil(bare.contextWindow)
  }

  // MARK: - A turn

  func testATurnSumsUsagePerMessageAndTakesContextFromTheLastCall() async throws {
    let session = session({ agent in
      agent.emit(.assistant(blocks: [.text("a")], usage: ClaudeTokenUsage(input: 10, output: 5, cacheRead: 100), messageID: "m1"))
      // The same message again, with its final output count.
      agent.emit(.assistant(blocks: [.text("a")], usage: ClaudeTokenUsage(input: 10, output: 20, cacheRead: 100), messageID: "m1"))
      agent.emit(.assistant(blocks: [.text("b")], usage: ClaudeTokenUsage(input: 3, output: 7, cacheRead: 200, cacheCreation: 50), messageID: "m2"))
      agent.emit(.result(.init(subtype: "success", isError: false, text: "done", costUSD: 0.01, sessionID: "fake", errors: [],
                               usage: ClaudeTokenUsage(input: 20, output: 40, cacheRead: 400, cacheCreation: 60), contextWindow: 1_000_000)))
    })
    try await session.send(.init(text: "go", references: []), chat: store.selectedChatID)
    await waitForTurnEnd(session)
    let usage = try XCTUnwrap(store.selectedChat.turns.last?.usage)
    XCTAssertEqual(usage.input, 20)
    XCTAssertEqual(usage.output, 40)
    XCTAssertEqual(usage.cacheRead, 400)
    XCTAssertEqual(usage.cacheCreation, 60)
    XCTAssertEqual(usage.context, 253 + 7)
    XCTAssertEqual(usage.contextWindow, 1_000_000)
    let context = try XCTUnwrap(store.selectedChat.contextUsage)
    XCTAssertEqual(context.used, 260)
    XCTAssertEqual(context.window, 1_000_000)
  }

  func testTotalsSumPerMessageBeforeTheResultArrives() async throws {
    let session = session({ agent in
      agent.emit(.assistant(blocks: [.text("a")], usage: ClaudeTokenUsage(input: 10, output: 5, cacheRead: 100), messageID: "m1"))
      agent.emit(.assistant(blocks: [.text("a")], usage: ClaudeTokenUsage(input: 10, output: 20, cacheRead: 100), messageID: "m1"))
      agent.emit(.assistant(blocks: [.text("b")], usage: ClaudeTokenUsage(input: 3, output: 7, cacheRead: 200, cacheCreation: 50), messageID: "m2"))
      agent.finish()
    })
    try await session.send(.init(text: "go", references: []), chat: store.selectedChatID)
    await waitForTurnEnd(session)
    let usage = try XCTUnwrap(store.selectedChat.turns.last?.usage)
    XCTAssertEqual(usage.input, 13)
    XCTAssertEqual(usage.output, 27)
    XCTAssertEqual(usage.cacheRead, 300)
    XCTAssertEqual(usage.cacheCreation, 50)
    XCTAssertEqual(usage.context, 260)
    XCTAssertNil(usage.contextWindow)
  }

  // MARK: - Context

  func testContextUsageSkipsRewoundTurnsAndDefaultsTheWindow() {
    func turn(_ number: Int, context: Int?, window: Int? = nil, rewound: Bool = false) -> AgentTurn {
      var turn = AgentTurn(number: number, message: AgentUserMessage(text: "t"), status: .completed, mode: .auto)
      turn.usage = context.map { AgentTurnUsage(context: $0, contextWindow: window) }
      turn.rewound = rewound
      return turn
    }
    XCTAssertNil(AgentChat().contextUsage)
    var chat = AgentChat(turns: [turn(1, context: 10_000), turn(2, context: 90_000, rewound: true), turn(3, context: nil)])
    XCTAssertEqual(chat.contextUsage?.used, 10_000)
    XCTAssertEqual(chat.contextUsage?.window, AgentChat.defaultContextWindow)
    XCTAssertEqual(AgentChat.defaultContextWindow, 200_000)
    chat.turns.append(turn(4, context: 50_000, window: 1_000_000))
    XCTAssertEqual(chat.contextUsage?.used, 50_000)
    XCTAssertEqual(chat.contextUsage?.window, 1_000_000)
    chat.turns[3].rewound = true
    XCTAssertEqual(chat.contextUsage?.used, 10_000)
  }

  func testOldJSONWithoutUsageOrContinuesDecodes() throws {
    var chat = AgentChat(turns: [AgentTurn(number: 1, message: AgentUserMessage(text: "t"), status: .completed, mode: .auto)])
    chat.continues = AgentChatContinuation(chatID: UUID(), title: "Old", summary: "S")
    chat.turns[0].usage = AgentTurnUsage(input: 1, context: 5)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(chat)) as? [String: Any])
    object["continues"] = nil
    var turns = try XCTUnwrap(object["turns"] as? [[String: Any]])
    turns[0]["usage"] = nil
    object["turns"] = turns
    let decoded = try JSONDecoder().decode(AgentChat.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(decoded.continues)
    XCTAssertNil(decoded.turns[0].usage)
    XCTAssertNil(decoded.contextUsage)
  }

  // MARK: - Summarize and continue

  func testSummarizeAndContinueStartsAChatThatCarriesTheSummary() async throws {
    let session = session(
      { agent in agent.say("Done."); agent.finish() },
      { agent in agent.say("S"); agent.finish() },
      { agent in agent.say("Continuing."); agent.finish() })
    let old = store.selectedChatID
    store.update(old) { $0.model = "claude-sonnet-5-5"; $0.effort = .high; $0.mode = .ask }
    try await session.send(.init(text: "Make it red", references: []), chat: old)
    await waitForTurnEnd(session)

    let created = try await session.summarizeAndContinue(chat: old)
    XCTAssertNotEqual(created, old)
    XCTAssertEqual(store.selectedChatID, created)
    let fresh = try XCTUnwrap(store.chat(created))
    XCTAssertEqual(fresh.continues?.summary, "S")
    XCTAssertEqual(fresh.continues?.chatID, old)
    XCTAssertEqual(fresh.continues?.title, store.chat(old)?.displayTitle)
    XCTAssertEqual(fresh.model, "claude-sonnet-5-5")
    XCTAssertEqual(fresh.effort, .high)
    XCTAssertEqual(fresh.mode, .ask)
    // The summary turn is the old chat's last, sent with the summary prompt.
    XCTAssertEqual(store.chat(old)?.turns.count, 2)
    XCTAssertTrue(try XCTUnwrap(transports[1].sentTexts.first).contains("under 300 words"))

    try await session.send(.init(text: "Now the blue one", references: []), chat: created)
    await waitForTurnEnd(session, chat: created)
    let sent = try XCTUnwrap(transports[2].sentTexts.first)
    XCTAssertTrue(sent.hasPrefix("<previous-chat title=\"\(store.chat(old)?.displayTitle ?? "")\">\nS\n</previous-chat>\n\n"), sent)
    XCTAssertTrue(sent.contains("Now the blue one"))
    let shown = try XCTUnwrap(store.chat(created)?.turns.first?.message.text)
    XCTAssertEqual(shown, "Now the blue one")
    XCTAssertFalse(shown.contains("<previous-chat"))

    // Only the first turn carries it.
    try await session.send(.init(text: "More", references: []), chat: created)
    await waitForTurnEnd(session, chat: created)
    XCTAssertFalse(try XCTUnwrap(transports[3].sentTexts.first).contains("<previous-chat"))
  }

  func testSummarizeRefusesAnEmptyChatAndAFailedSummary() async throws {
    let session = session({ agent in agent.say("Done."); agent.finish() }, { agent in agent.finish(error: true) })
    do {
      _ = try await session.summarizeAndContinue(chat: store.selectedChatID)
      XCTFail("an empty chat has nothing to summarize")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_arguments")
    }
    let old = store.selectedChatID
    try await session.send(.init(text: "go", references: []), chat: old)
    await waitForTurnEnd(session)
    do {
      _ = try await session.summarizeAndContinue(chat: old)
      XCTFail("a failed turn has no summary")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "summary_failed")
    }
    XCTAssertEqual(store.selectedChatID, old)
  }
}
