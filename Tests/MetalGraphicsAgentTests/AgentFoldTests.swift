import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// Which turns fold by default, an explicit choice over it, `chat.fold`, and old JSON.
@MainActor
final class AgentFoldTests: XCTestCase {
  private var store: AgentChatStore!
  private var app: FakeApp!

  override func setUp() async throws {
    store = AgentChatStore(directory: nil)
    AgentTests.currentStore = store
    app = FakeApp()
  }

  private func turn(_ number: Int, _ status: AgentTurnStatus = .completed, rewound: Bool = false, folded: Bool? = nil) -> AgentTurn {
    var turn = AgentTurn(number: number, message: AgentUserMessage(text: "Turn \(number)"), status: status, mode: .auto)
    turn.rewound = rewound
    turn.folded = folded
    return turn
  }

  private func session() -> AgentSession {
    AgentSession(store: store, host: app,
                 environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
                 transportFactory: { FakeClaude({ @Sendable agent in agent.finish() }) })
  }

  func testARunningTurnIsOpenAndTheNewestFinishedOneToo() {
    let chat = AgentChat(turns: [turn(1), turn(2), turn(3, .running)])
    XCTAssertTrue(chat.isFolded(chat.turns[0]))
    XCTAssertFalse(chat.isFolded(chat.turns[1]), "the newest finished turn stays open while the next one runs")
    XCTAssertFalse(chat.isFolded(chat.turns[2]))
  }

  func testOlderFinishedTurnsFold() {
    let chat = AgentChat(turns: [turn(1), turn(2, .failed), turn(3, .stopped)])
    XCTAssertEqual(chat.turns.map(chat.isFolded), [true, true, false])
  }

  func testARewoundNewestTurnFoldsAndTheOneBeforeItStaysOpen() {
    let chat = AgentChat(turns: [turn(1), turn(2, rewound: true)])
    XCTAssertEqual(chat.turns.map(chat.isFolded), [false, true])
  }

  func testAnExplicitChoiceWinsEitherWay() {
    let chat = AgentChat(turns: [turn(1, folded: false), turn(2, folded: true), turn(3, .running, folded: true)])
    XCTAssertFalse(chat.isFolded(chat.turns[0]), "an older turn the user opened")
    XCTAssertTrue(chat.isFolded(chat.turns[1]), "the newest finished turn the user folded")
    XCTAssertTrue(chat.isFolded(chat.turns[2]))
  }

  func testOldJSONDecodesWithNoFoldChoice() throws {
    var chat = AgentChat(turns: [turn(1), turn(2, folded: true)])
    let data = try JSONEncoder().encode(chat)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var turns = try XCTUnwrap(object["turns"] as? [[String: Any]])
    for index in turns.indices { turns[index].removeValue(forKey: "folded") }
    object["turns"] = turns
    let old = try JSONSerialization.data(withJSONObject: object)
    chat = try JSONDecoder().decode(AgentChat.self, from: old)
    XCTAssertEqual(chat.turns.map(\.folded), [nil, nil])
    let roundTrip = try JSONDecoder().decode(AgentChat.self, from: JSONEncoder().encode(AgentChat(turns: [turn(1, folded: true)])))
    XCTAssertEqual(roundTrip.turns.first?.folded, true)
  }

  func testChatFoldSetsTheTurnAndInspectShowsIt() async throws {
    let session = session()
    store.update(store.selectedChatID) { $0.turns = [turn(1), turn(2)] }
    var inspected = AgentAutomation.inspect(store.selectedChat, controller: session)
    XCTAssertEqual(inspected["turns"].array?.map { $0["folded"] }, [true, false])

    inspected = try await AgentAutomation.perform("fold", ["turn": 1, "folded": false], controller: session)
    XCTAssertEqual(store.selectedChat.turns[0].folded, false)
    XCTAssertEqual(inspected["turns"].array?.map { $0["folded"] }, [false, false])

    inspected = try await AgentAutomation.perform("fold", ["turn": 2, "folded": true], controller: session)
    XCTAssertEqual(inspected["turns"].array?.map { $0["folded"] }, [false, true])
    XCTAssertTrue(AgentAutomation.chatCommands.contains("fold"))
  }

  func testChatFoldRejectsAnUnknownTurnAndAMissingFlag() async throws {
    let session = session()
    store.update(store.selectedChatID) { $0.turns = [turn(1)] }
    for arguments: AutomationValue in [["turn": 999, "folded": true], ["turn": 1], ["folded": true]] {
      do {
        _ = try await AgentAutomation.perform("fold", arguments, controller: session)
        XCTFail("\(arguments) should be invalid")
      } catch let error as AutomationError {
        XCTAssertEqual(error.code, "invalid_arguments")
      }
    }
  }
}
