import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

final class AgentResultMemoTests: XCTestCase {
  private let long = AgentToolOutcome.text(String(repeating: "x", count: 500))
  private let session = UUID()

  private func text(_ outcome: AgentToolOutcome) -> String { outcome.content.first?["text"].string ?? "" }

  func testARepeatIsAnsweredUnchangedOnceThenInFull() {
    var memo = AgentResultMemo()
    XCTAssertEqual(text(memo.filter(long, tool: "story_inspect", arguments: [:], session: session)), text(long))
    let repeated = memo.filter(long, tool: "story_inspect", arguments: [:], session: session)
    XCTAssertEqual(text(repeated), AgentResultMemo.reply(tool: "story_inspect"))
    XCTAssertEqual(repeated.summary, "unchanged")
    // Asked again right after: the full result, in case the earlier one is out of reach.
    XCTAssertEqual(text(memo.filter(long, tool: "story_inspect", arguments: [:], session: session)), text(long))
    XCTAssertEqual(text(memo.filter(long, tool: "story_inspect", arguments: [:], session: session)), AgentResultMemo.reply(tool: "story_inspect"))
  }

  func testOtherArgumentsAChangedResultAnotherSessionOrAForgottenOneGetTheFullResult() {
    var memo = AgentResultMemo()
    _ = memo.filter(long, tool: "ui_inspect", arguments: ["label": "A"], session: session)
    XCTAssertEqual(text(memo.filter(long, tool: "ui_inspect", arguments: ["label": "B"], session: session)), text(long))
    let changed = AgentToolOutcome.text(String(repeating: "y", count: 500))
    XCTAssertEqual(text(memo.filter(changed, tool: "ui_inspect", arguments: ["label": "A"], session: session)), text(changed))
    XCTAssertEqual(text(memo.filter(changed, tool: "ui_inspect", arguments: ["label": "A"], session: UUID())), text(changed))
    memo.forget(session: session)
    XCTAssertEqual(text(memo.filter(changed, tool: "ui_inspect", arguments: ["label": "A"], session: session)), text(changed))
  }

  func testShortResultsErrorsCardsAndExcludedToolsAreAlwaysSent() {
    var memo = AgentResultMemo()
    let short = AgentToolOutcome.text("ok")
    let error = AgentToolOutcome.text(String(repeating: "e", count: 500), isError: true)
    var card = long
    card.diff = (file: "a.swift", old: "a", new: "b")
    for (outcome, tool) in [(short, "story_inspect"), (error, "story_inspect"), (card, "story_inspect"), (long, "perf"), (long, "app_logs")] {
      _ = memo.filter(outcome, tool: tool, arguments: [:], session: session)
      XCTAssertEqual(text(memo.filter(outcome, tool: tool, arguments: [:], session: session)), text(outcome), tool)
    }
  }

  func testTheCompactionEventDecodes() {
    XCTAssertEqual(ClaudeStreamDecoder.decode(["type": "system", "subtype": "compact_boundary"]), .compacted)
  }
}

@MainActor
final class AgentResultMemoSessionTests: XCTestCase {
  private var store: AgentChatStore!
  private var app: FakeApp!

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    app = FakeApp()
  }

  private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    func add(_ reply: AutomationValue) { lock.withLock { texts.append(reply["content"].array?.first?["text"].string ?? "") } }
    var all: [String] { lock.withLock { texts } }
  }

  func testARepeatedReadIsUnchangedAcrossTurnsUntilTheConversationIsCompacted() async throws {
    let replies = Replies()
    var scripts: [FakeClaude.Script] = [
      { agent in
        for _ in 0..<2 { replies.add(try await agent.tool("read_counter", ["verbose": true])) }
        replies.add(try await agent.tool("add", ["n": 1]))
        replies.add(try await agent.tool("read_counter", ["verbose": true]))
        agent.finish()
      },
      { agent in
        replies.add(try await agent.tool("read_counter", ["verbose": true]))
        agent.emit(.compacted)
        replies.add(try await agent.tool("read_counter", ["verbose": true]))
        agent.finish()
      },
    ]
    let session = AgentSession(store: store, host: app, builtInRules: AgentBuiltInRules(),
                               environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                               transportFactory: { MainActor.assumeIsolated { FakeClaude(scripts.removeFirst()) } })
    for text in ["Read it", "Read it again"] {
      try await session.send(.init(text: text), chat: store.selectedChatID)
      await waitUntil(!session.isRunning && self.store.selectedChat.turns.last?.status.isTerminal == true)
    }
    let unchanged = AgentResultMemo.reply(tool: "read_counter")
    let texts = replies.all
    XCTAssertEqual(texts.count, 6)
    XCTAssertTrue(texts[0].hasPrefix("The counter is 0."))
    XCTAssertEqual(texts[1], unchanged, "the same read again in the turn")
    XCTAssertTrue(texts[3].hasPrefix("The counter is 1."), "a changed result is sent in full")
    XCTAssertEqual(texts[4], unchanged, "the next turn resumes the same Claude session")
    XCTAssertTrue(texts[5].hasPrefix("The counter is 1."), "after a compaction the result is sent again")
    XCTAssertEqual(store.selectedChat.turns.first?.tools[1].summary, "unchanged")
  }
}
