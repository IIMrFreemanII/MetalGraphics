import Foundation
import MetalGraphicsAutomation

/// `chat.*` automation commands: drive the chat as the panel does (send, stop, approve, undo,
/// rewind) and read its transcript, for MCP clients and tests.
enum AgentAutomation {
  @MainActor static var commands: [String: @MainActor (AutomationValue) async throws -> AutomationValue] {
    var commands: [String: @MainActor (AutomationValue) async throws -> AutomationValue] = [:]
    for name in ["inspect", "new", "select", "rename", "send", "stop", "mode", "model", "decide", "undo", "rewind", "runPlan"] {
      commands["chat." + name] = { try await perform(name, $0, controller: .shared) }
    }
    return commands
  }

  @MainActor
  static func perform(_ name: String, _ a: AutomationValue, controller: AgentChatController) async throws -> AutomationValue {
    let store = controller.store
    let chatID = try a["chatID"].string.map { value -> UUID in
      guard let id = UUID(uuidString: value) else { throw RendererAutomation.invalid("chatID must be a UUID.") }
      return id
    } ?? store.selectedChatID
    switch name {
    case "inspect": break
    case "new": store.select(store.newChat())
    case "select": store.select(chatID)
    case "rename":
      guard store.chat(chatID) != nil else { throw RendererAutomation.invalid("chatID must be an existing chat.") }
      store.rename(chatID, to: a["title"].string)
    case "send":
      guard let text = a["text"].string else { throw RendererAutomation.invalid("text is required.") }
      let references = try (a["references"].array ?? []).map { value -> AgentReference in
        guard let uri = value.string, let reference = AgentReference.parse(uri) else {
          throw RendererAutomation.invalid("references must be mg:// URIs.")
        }
        return reference
      }
      let images = try (a["images"].array ?? []).map { value -> Data in
        guard let path = value.string, path.hasPrefix("/") else { throw RendererAutomation.invalid("images must be absolute PNG paths.") }
        return try Data(contentsOf: URL(fileURLWithPath: path))
      }
      try await controller.send(.init(text: text, references: references, images: images), chat: chatID)
    case "stop": controller.stop()
    case "mode":
      guard let mode = a["mode"].string.flatMap(AgentMode.init(rawValue:)) else { throw RendererAutomation.invalid("mode must be ask, auto or plan.") }
      controller.setMode(mode, chat: chatID)
    case "model": controller.setModel(a["model"].string, chat: chatID)
    case "decide":
      guard let decision = a["decision"].string.flatMap(AgentApprovalDecision.init(rawValue:)) else {
        throw RendererAutomation.invalid("decision must be allowOnce, allowForTurn or deny.")
      }
      guard let pending = controller.pendingApprovalID else { throw AutomationError("no_approval", "Nothing is waiting for approval.") }
      controller.decide(pending, decision)
    case "undo", "rewind", "runPlan":
      guard let number = a["turn"].number.map(Int.init), let turn = store.chat(chatID)?.turn(number) else {
        throw RendererAutomation.invalid("turn must be an existing turn number.")
      }
      switch name {
      case "undo": try controller.undo(turn: turn.id, chat: chatID)
      case "rewind": try controller.rewind(chat: chatID, toBefore: number)
      default:
        guard let block = turn.blocks.last(where: { if case .proposal = $0.block { true } else { false } }) else {
          throw AutomationError("no_plan", "That turn proposed no plan.")
        }
        try await controller.runPlan(chat: chatID, turn: turn.id, block: block.id)
      }
    default: throw AutomationError("unknown_command", "Unknown chat command \(name).")
    }
    return inspect(store.chat(chatID) ?? store.selectedChat, controller: controller)
  }

  @MainActor
  static func inspect(_ chat: AgentChat, controller: AgentChatController) -> AutomationValue {
    ["chatID": .string(chat.id.uuidString), "title": .string(chat.displayTitle), "mode": .string(chat.mode.rawValue),
     "model": chat.model.map { .string($0) } ?? .null, "running": .bool(controller.runningChatID == chat.id),
     "status": controller.status.map { .string($0) } ?? .null,
     "pendingApproval": .bool(controller.pendingApprovalID != nil),
     "chats": .array(controller.store.summaries.map { ["id": .string($0.id.uuidString), "title": .string($0.title)] }),
     "turns": .array(chat.turns.map { turn in
       ["number": .number(Double(turn.number)), "status": .string(turn.status.rawValue), "message": .string(turn.message.text),
        "references": .array(turn.message.references.map { .string($0.reference.uri) }),
        "rewound": .bool(turn.rewound), "undone": .bool(turn.undone), "canUndo": .bool(controller.canUndo(turn)),
        "plan": .array(turn.plan.map { ["text": .string($0.text), "status": .string($0.status.rawValue)] }),
        "blocks": .array(turn.blocks.map { blockValue($0.block) })]
     })]
  }

  static func blockValue(_ block: AgentBlock) -> AutomationValue {
    switch block {
    case .text(let text): return ["type": "text", "text": .string(text)]
    case .thinking(let text, let tokens, _, let streaming):
      return ["type": "thinking", "text": .string(text), "tokens": tokens.map { .number(Double($0)) } ?? .null, "streaming": .bool(streaming)]
    case .tool(let tool):
      return ["type": "tool", "name": .string(tool.name), "summary": .string(tool.summary), "status": .string(tool.status.rawValue),
              "result": tool.result.map { .string(String($0.prefix(400))) } ?? .null,
              "touched": .array(tool.touched.map { .string($0.uri) })]
    case .render(let render): return ["type": "render", "index": .number(Double(render.index)), "title": .string(render.title),
                                      "hasBefore": .bool(render.before != nil)]
    case .diff(let diff): return ["type": "diff", "file": .string(diff.file), "reverted": .bool(diff.reverted)]
    case .approval(let approval):
      return ["type": "approval", "title": .string(approval.title), "detail": .string(approval.detail),
              "decision": approval.decision.map { .string($0.rawValue) } ?? .null]
    case .proposal(let proposal):
      return ["type": "proposal", "summary": .string(proposal.summary), "steps": .array(proposal.steps.map { .string($0) }),
              "accepted": .bool(proposal.accepted)]
    case .interjection(let message): return ["type": "interjection", "text": .string(message.text)]
    case .notice(let text, let isError): return ["type": "notice", "text": .string(text), "isError": .bool(isError)]
    }
  }
}
