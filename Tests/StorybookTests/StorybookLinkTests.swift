import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
@testable import Storybook
import XCTest

/// The Storybook served over the agent link, as the Agent app reads it: its description and
/// tools, a tool call, and the panel's chips and actions.
final class StorybookLinkTests: StorybookTestCase {
  func testWhileAttachedTheInlinePromptRunsInTheAgentApp() async throws {
    let link = StorybookAgent.shared.session.link
    link.onInlineUpdate = { StorybookInlineEdit.shared.remoteUpdate($0) }  // as StorybookApp wires it
    _ = await link.handle(["op": "agent.attach", "attached": true])
    defer { Task { @MainActor in _ = await link.handle(["op": "agent.attach", "attached": false]) } }
    _ = await link.handle(["op": "agent.inbox.take", "afterEvent": 0])  // nothing left from before
    let edit = StorybookInlineEdit.shared
    edit.open(.component("Button"))
    defer { edit.open(nil) }
    try await edit.send("Make it prominent")
    let queued = await link.handle(["op": "agent.inbox.take", "afterEvent": 0])["messages"].array ?? []
    let item = try XCTUnwrap(queued.first)
    XCTAssertEqual(item["kind"], "inline")
    XCTAssertEqual(item["uri"], "mg://component/Button")
    if case .running = edit.state {} else { XCTFail("running while the Agent app works: \(edit.state)") }

    let change = AgentChangeProposal(kind: "args", summary: "Prominent", arguments: [:],
                                     preview: ["title": "Button", "before": ["style": "bordered"], "after": ["style": "borderedProminent"]])
    _ = await link.handle(["op": "agent.inline.update", "id": item["id"], "state": "proposal", "change": AgentLinkWire.encode(change)])
    guard case .proposal(.values(let title, let rows)) = edit.state else { return XCTFail("\(edit.state)") }
    XCTAssertEqual(title, "Button")
    XCTAssertEqual(rows.first?.after, "borderedProminent")
    try edit.resolve(accept: true)
    let answer = await link.handle(["op": "agent.inbox.take", "afterEvent": 0])["messages"].array?.first
    XCTAssertEqual(answer?["kind"], "inlineResolve")
    XCTAssertEqual(answer?["accept"], true)
    _ = await link.handle(["op": "agent.inline.update", "id": item["id"], "state": "accepted"])
    XCTAssertEqual(edit.state, .resolved(accepted: true))
  }

  func testTheLinkServesTheStorybooksToolsAndPanelHooks() async throws {
    let agent = StorybookAgent.shared
    let server = AgentLinkServer(host: agent.host, rules: StorybookAgent.builtInRules, store: AgentChatStore(directory: nil))
    AgentPanelLink.serve(StorybookPanelHost.shared, on: server)
    let link = InProcessAgentLink(server)
    let remote = try RemoteAppHost(link: link)
    XCTAssertEqual(remote.appName, "Storybook")
    XCTAssertNotNil(remote.catalog.definition("story_select"))
    XCTAssertTrue(remote.catalog.definition("run_tests")?.asks([:]) == true, "a whole-suite run asks, decided by the Storybook")
    XCTAssertFalse(remote.rules.protectedPaths.isEmpty)

    let turn = AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
    let selected = await remote.call("story_select", arguments: ["story": "Button/Disabled"], turn: turn)
    XCTAssertFalse(selected.isError, selected.recordText)
    XCTAssertEqual(model.selection.rawValue, "Button/Disabled")

    let panel = RemoteAgentPanelHost(session: agent.session, link: link)
    let chip = panel.display(.component("Button"), chat: nil, sentLabel: nil)
    XCTAssertEqual(chip.label, "Button")
    XCTAssertFalse(panel.actionTitles(for: [.canvas("Button", "Disabled", path: [])]).isEmpty)
    XCTAssertFalse(panel.emptyContent().title.isEmpty)
  }
}
