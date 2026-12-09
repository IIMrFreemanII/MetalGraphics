import AppGraph
import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The Renderer's live app graph: the scene, the selected chat, the windows with their
/// controls and frame stats, and the dock. The chat agent queries it (graph_* tools and the
/// `<graph>` block of each message); automation through the `graph.*` commands.
/// See docs/AppGraph.md.
@MainActor enum RendererGraph {
  static let shared = make(document: .shared, cameras: .shared, store: .shared)

  /// Windows are read before the dock, so the dock's description of a panel wins over the
  /// bare one the windows add for elements inside it.
  static func make(document: SceneDocument, cameras: RendererCameras, store: AgentChatStore,
                   spaces: [DockSpace] = [RendererDock.space], app: HeadlessApp? = nil) -> AppGraphSession {
    AppGraphSession(providers: [
      SceneGraphProvider(document: document, cameras: cameras),
      ChatGraphProvider(store: store),
      WindowsGraphProvider(app: app),
      DockGraphProvider(spaces: spaces),
    ])
  }

  /// The graph as a chat's last turn ended: what "since your last turn" compares with.
  static func endKey(_ chat: UUID) -> String { "chat:\(chat.uuidString):end" }
  /// The graph as a chat's current turn began.
  static func startKey(_ chat: UUID) -> String { "chat:\(chat.uuidString):start" }

  static var commands: [String: AutomationHost.Command] {
    AppGraphCommands.commands({ shared }, baseline: { endKey(AgentChatStore.shared.selectedChatID) })
  }
}
