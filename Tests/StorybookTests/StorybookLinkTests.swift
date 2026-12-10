import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
@testable import Storybook
import XCTest

/// The Storybook served over the agent link, as the Agent app reads it: its description and
/// tools, a tool call, and the panel's chips and actions.
final class StorybookLinkTests: StorybookTestCase {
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
