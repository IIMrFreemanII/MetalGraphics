@_exported import AppGraph
@_exported import MetalGraphicsAgent
@_exported import MetalGraphicsAgentUI
import Foundation
import MetalGraphicsAutomation

// The Renderer on the shared agent module: what keeps its own names (the tool server, the old
// command-line and automation entry points) on top of MetalGraphicsAgent's.

extension ClaudeCommand {
  static var toolServer: String { RendererAgentHost.profile.toolServer }

  static func arguments(session: UUID, resume: Bool, model: String?, systemPrompt: String, mcpConfig: URL, tools: [String]) -> [String] {
    arguments(profile: RendererAgentHost.profile, session: session, resume: resume, model: model, systemPrompt: systemPrompt,
              mcpConfig: mcpConfig, tools: tools)
  }
}

extension ChatGraphProvider {
  convenience init(store: AgentChatStore) {
    self.init(store: store, catalog: AgentToolHost.catalog)
  }

  static func relation(_ tool: String) -> String { AgentToolHost.catalog.relation(tool) }
}

extension AgentAutomation {
  @MainActor static var commands: [String: Command] { commands { AgentChatController.shared.session } }

  @MainActor
  static func perform(_ name: String, _ a: AutomationValue, controller: AgentChatController) async throws -> AutomationValue {
    try await perform(name, a, controller: controller.session)
  }
}
