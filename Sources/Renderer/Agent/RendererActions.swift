import AppKit
import Foundation
import MetalGraphicsAutomation

/// The Renderer's agent actions: Object ▸ Claude on the selection, and `agent.actions` /
/// `agent.act` for automation. Each continues the selected chat with the items attached.
@MainActor
enum RendererActions {
  /// The actions, readable from any thread (the panel asks on its window's).
  nonisolated static let all: [AgentAction] = [
      AgentAction("Explain this", kinds: [.object, .light, .shader], mode: .ask) { refs in
        "Explain \(refs.map(AgentAction.link).joined(separator: ", ")): what it is, how it is set up and how it looks in the render."
      },
      AgentAction("Improve the look", kinds: [.object], mode: .auto) { refs in
        "Improve how \(refs.map(AgentAction.link).joined(separator: ", ")) looks: material and placement. Render before and after and keep what reads better."
      },
      AgentAction("Light this", kinds: [.object], mode: .auto) { refs in
        "Light \(refs.map(AgentAction.link).joined(separator: ", ")) so its form reads clearly, adding or adjusting lights. Check with a render."
      },
      AgentAction("Find what's wrong", kinds: [.shader], mode: .ask) { refs in
        "Find what is wrong in \(refs.map(AgentAction.link).joined(separator: ", ")) and propose a fix."
      },
  ]

  static let shared: AgentActions = {
    let actions = AgentActions(all)
    actions.showChat = { RendererDock.showAgent() }
    return actions
  }()

  nonisolated static func titles(for references: [AgentReference]) -> [String] {
    guard !references.isEmpty else { return [] }
    return all.filter { action in references.allSatisfy { action.kinds.contains($0.kind) } }.map(\.title)
  }

  static var commands: [String: AgentAutomation.Command] { shared.commands { AgentChatController.shared.session } }

  /// The selected objects, as references.
  static var selection: [AgentReference] { SceneDocument.shared.snapshot.selectedIDs.map { AgentReference.object($0) } }

  /// Object ▸ Claude: the actions for the selection.
  static func install(in menu: NSMenu) {
    let claude = menu.addSubmenu("Claude")
    for action in shared.actions where action.kinds.contains(.object) {
      claude.addCommand(action.title) { run(action.title, on: selection) }
    }
  }

  static func run(_ title: String, on references: [AgentReference]) {
    guard !references.isEmpty, let action = shared.actions(for: references).first(where: { $0.title == title }) else { return }
    Task { @MainActor in
      do { try await shared.perform(action, on: references, session: AgentChatController.shared.session) }
      catch { AgentChatController.shared.store.setStatus("\(title): \(error.localizedDescription)") }
    }
  }
}
