import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest

/// `state_snapshot` / `state_restore` through the Storybook's host (the story, its args and the
/// appearance round-trip), and `record_play` turning a turn's recorded clicks into play steps.
final class StorybookSnapshotTests: StorybookTestCase {
  private var agent: StorybookAgent { .shared }

  func testASnapshotPutsTheStoryArgsAndAppearanceBack() throws {
    show(StoryID(component: "Button", story: "Styles"))
    model.setArgFromOutside("title", .text("Before"))
    let snapshot = try agent.host.captureState()
    XCTAssertEqual(snapshot["story"], "Button/Styles")

    show(StoryID(component: "Toggle", story: "On"))
    model.setAppearance(.dark)
    let turn = AgentTurnInfo(chatID: agent.store.selectedChatID, turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    try agent.host.restoreState(snapshot, turn: turn)
    XCTAssertEqual(model.selection.rawValue, "Button/Styles")
    XCTAssertEqual(model.args["title"], .text("Before"))
    XCTAssertEqual(model.appearance, .window)
  }

  func testRecordPlayTurnsTheTurnsClicksIntoSteps() throws {
    show(StoryID(component: "Toggle", story: "On"))
    let chatID = agent.store.selectedChatID
    var turn = AgentTurn(number: 99, message: AgentUserMessage(text: "Reproduce it"), mode: .auto)
    let started = Date()
    turn.blocks = [
      AgentBlockEntry(block: .tool(AgentToolRecord(callID: "1", name: "ui_act", arguments: ["action": "click", "label": "Show line numbers"],
                                                   summary: "click Show line numbers", status: .succeeded, started: started))),
      AgentBlockEntry(block: .tool(AgentToolRecord(callID: "2", name: "ui_act", arguments: ["action": "hover", "element": "W:e12"],
                                                   summary: "hover Help", status: .succeeded, started: started))),
      AgentBlockEntry(block: .tool(AgentToolRecord(callID: "3", name: "ui_act", arguments: ["action": "key", "key": "return"],
                                                   summary: "return", status: .succeeded, started: started))),
      AgentBlockEntry(block: .tool(AgentToolRecord(callID: "4", name: "ui_act", arguments: ["action": "click", "label": "Denied"],
                                                   summary: "click Denied", status: .failed, started: started))),
    ]
    agent.store.update(chatID) { $0.turns.append(turn) }
    defer { agent.store.update(chatID) { chat in chat.turns.removeAll { $0.id == turn.id } } }
    model.setArgFromOutside("isOn", .bool(false))

    let info = AgentTurnInfo(chatID: chatID, turnID: turn.id, turnNumber: 99, mode: .auto, isInline: false)
    let outcome = agent.recordPlay(turn: info)
    let value = try JSONDecoder().decode(AutomationValue.self, from: Data(outcome.recordText.utf8))
    let steps = (value["steps"].array ?? []).compactMap(\.string)
    XCTAssertEqual(Array(steps.prefix(2)), [#".click("Show line numbers")"#, #".hover("Help")"#])
    XCTAssertTrue(steps.contains(#".expectArg("isOn", .bool(false))"#), "\(steps)")
    XCTAssertEqual((value["skipped"].array ?? []).count, 1, "the key press has no play step; the failed click is not counted")
    XCTAssertTrue(value["retained"].string?.hasPrefix(#"Story("On", play: [.click("Show line numbers")"#) == true, value["retained"].string ?? "")
    XCTAssertTrue(value["immediate"].string?.hasPrefix(#"StorySpec("On", play: ["#) == true)
  }
}
