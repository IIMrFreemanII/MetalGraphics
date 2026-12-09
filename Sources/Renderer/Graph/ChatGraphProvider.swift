import AppGraph
import Foundation

/// The app graph's chat: the selected chat's turns, their tool calls, renders and saved views,
/// linked to what each turn referenced and what each call created, changed, deleted or read.
/// Items a call deleted stay as deleted nodes, so "what did turn 3 delete" has an answer.
@MainActor final class ChatGraphProvider: AppGraphProvider {
  let key = "chat"
  private let store: AgentChatStore

  init(store: AgentChatStore) {
    self.store = store
  }

  func stamp() async -> AppGraphStamp? {
    let chat = store.selectedChat
    return AppGraphStamp(chat.id, chat.revision, chat.turns.count)
  }

  /// How a call affected what it touched.
  static func relation(_ tool: String) -> String {
    switch tool {
    case "add_objects", "duplicate_objects", "add_light": "created"
    case "delete_objects", "remove_light": "deleted"
    case "shader_edit", "shader_revert": "edited"
    default:
      switch AgentToolHost.definition(tool)?.effect {
      case .readOnly, nil: "read"
      case .scene, .view, .files: "changed"
      }
    }
  }

  func contribute(into builder: inout AppGraphBuilder) async {
    let chat = store.selectedChat
    let chatID = "mg://chat/" + chat.id.uuidString
    builder.node(chatID, kind: "chat", label: chat.displayTitle, group: "chat", attributes: [
      ("mode", chat.mode.rawValue), ("model", chat.model ?? ""), ("turns", "\(chat.turns.count)"),
    ])
    var previous: String?
    for turn in chat.turns {
      let turnID = AgentReference.turn(turn.number).uri
      let group = "turn:\(turn.number)"
      let tools = turn.tools
      builder.node(turnID, kind: "turn", label: AppGraphText.clip(turn.message.text, 80), group: group, attributes: [
        ("status", turn.status.rawValue), ("mode", turn.mode.rawValue), ("tools", tools.isEmpty ? "" : "\(tools.count)"),
        ("renders", turn.renders.isEmpty ? "" : "\(turn.renders.count)"), ("undone", turn.undone ? "true" : ""),
        ("rewound", turn.rewound ? "true" : ""),
      ])
      builder.edge(chatID, turnID, "has_turn")
      if let previous { builder.edge(previous, turnID, "next") }
      previous = turnID
      for reference in turn.message.references {
        let uri = reference.reference.uri
        builder.tombstone(uri, kind: reference.reference.kind.rawValue, label: reference.label)
        builder.edge(turnID, uri, "references")
      }
      for tool in tools {
        let toolID = AgentReference.tool(turn: turn.number, callID: tool.callID).uri
        builder.node(toolID, kind: "tool", label: tool.name + ": " + tool.summary, group: group, attributes: [
          ("tool", tool.name), ("status", tool.status.rawValue),
          ("seconds", tool.duration.map { String(format: "%.1f", $0) } ?? ""),
        ])
        builder.edge(turnID, toolID, "called")
        let relation = Self.relation(tool.name)
        for touched in tool.touched {
          let uri = touched.uri
          builder.tombstone(uri, kind: touched.kind.rawValue, label: "\(touched.kind.rawValue) \(relation) in turn \(turn.number)")
          builder.edge(toolID, uri, relation)
        }
      }
      for render in turn.renders {
        let renderID = AgentReference.render(turn: turn.number, index: render.index).uri
        let viewID = AgentReference.view(turn: turn.number, index: render.index).uri
        builder.node(renderID, kind: "render", label: render.title, group: group, attributes: [("before", render.before == nil ? "" : "true")])
        builder.node(viewID, kind: "view", label: "View \(turn.number).\(render.index): " + render.title, group: group, attributes: [
          ("target", render.camera["target"].array.map { $0.compactMap(\.number).map { SceneGraphProvider.number($0) }.joined(separator: ",") } ?? ""),
          ("distance", render.camera["distance"].number.map { SceneGraphProvider.number($0) } ?? ""),
        ])
        builder.edge(renderID, viewID, "from_view")
        if let call = render.callID { builder.edge(AgentReference.tool(turn: turn.number, callID: call).uri, renderID, "rendered") }
        else { builder.edge(turnID, renderID, "rendered") }
      }
    }
    if let last = chat.turns.last {
      builder.summary("chat \(AppGraphText.quote(chat.displayTitle)) · \(chat.turns.count) turns · mode \(chat.mode.rawValue) · last turn \(last.number) \(last.status.rawValue), \(last.tools.count) tools")
    }
  }
}
