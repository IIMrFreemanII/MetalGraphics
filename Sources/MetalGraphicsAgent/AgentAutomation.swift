import Foundation
import MetalGraphicsAutomationProtocol

/// `chat.*` and `agent.*` automation commands: drive the chat as the panel does (send, stop,
/// approve, undo, rewind, accept a proposal) and read its transcript; list the app's agent tools
/// and call one (a terminal Claude Code reaches them so). For MCP clients and tests.
public enum AgentAutomation {
  public typealias Command = @MainActor (AutomationValue) async throws -> AutomationValue

  public static let chatCommands = ["inspect", "new", "select", "rename", "send", "stop", "mode", "model", "effort", "verify", "fold", "summarize", "decide", "undo",
                                    "rewind", "runPlan", "events", "accept", "reject", "inline", "answer", "queue", "unqueue", "resend", "branch", "prompts", "savePrompt", "deletePrompt", "export", "attach", "detach"]

  /// Every command, for the session `session()` returns when called.
  @MainActor public static func commands(_ session: @escaping @MainActor () -> AgentSession) -> [String: Command] {
    var commands: [String: Command] = [:]
    for name in chatCommands {
      commands["chat." + name] = { try await perform(name, $0, controller: session()) }
    }
    commands["agent.tools"] = { _ in tools(session().host.catalog) }
    commands["agent.call"] = { a in try await call(a, session: session()) }
    return commands
  }

  /// `agent.tools`: the app's tools for a terminal session (the plan and proposal tools are a chat's own).
  public static func tools(_ catalog: AgentToolCatalog) -> AutomationValue {
    let hidden: Set<String> = ["update_plan", "propose_plan", "propose_change", "ask_user", "state_snapshot", "state_restore"]
    return ["tools": .array(catalog.definitions.filter { !hidden.contains($0.name) }.map { definition in
      ["name": .string(definition.name), "description": .string(definition.description), "inputSchema": definition.schema,
       "effect": .string(definition.effect.rawValue)]
    })]
  }

  /// `agent.call {tool, arguments}`: one call, run as Auto in its own undo group.
  @MainActor public static func call(_ a: AutomationValue, session: AgentSession) async throws -> AutomationValue {
    guard let tool = a["tool"].string else { throw AutomationError.invalid("tool is required.") }
    let outcome = await session.callFromAutomation(tool, arguments: a["arguments"] == .null ? [:] : a["arguments"])
    return ["content": .array(outcome.content), "isError": .bool(outcome.isError),
            "touched": .array(outcome.touched.map { .string($0.uri) })]
  }

  @MainActor
  public static func perform(_ name: String, _ a: AutomationValue, controller: AgentSession) async throws -> AutomationValue {
    let store = controller.store
    let chatID = try a["chatID"].string.map { value -> UUID in
      guard let id = UUID(uuidString: value) else { throw AutomationError.invalid("chatID must be a UUID.") }
      return id
    } ?? store.selectedChatID
    switch name {
    case "inspect": break
    case "new": store.select(store.newChat())
    case "select": store.select(chatID)
    case "rename":
      guard store.chat(chatID) != nil else { throw AutomationError.invalid("chatID must be an existing chat.") }
      store.rename(chatID, to: a["title"].string)
    case "send":
      guard let text = a["text"].string else { throw AutomationError.invalid("text is required.") }
      let references = try (a["references"].array ?? []).map { value -> AgentReference in
        guard let uri = value.string, let reference = AgentReference.parse(uri) else {
          throw AutomationError.invalid("references must be mg:// URIs.")
        }
        return reference
      }
      let images = try (a["images"].array ?? []).map { value -> Data in
        guard let path = value.string, path.hasPrefix("/") else { throw AutomationError.invalid("images must be absolute PNG paths.") }
        return try Data(contentsOf: URL(fileURLWithPath: path))
      }
      try await controller.send(.init(text: text, references: references, images: images), chat: chatID)
    case "queue":
      guard let text = a["text"].string else { throw AutomationError.invalid("text is required.") }
      let references = try (a["references"].array ?? []).map { value -> AgentReference in
        guard let uri = value.string, let reference = AgentReference.parse(uri) else {
          throw AutomationError.invalid("references must be mg:// URIs.")
        }
        return reference
      }
      guard store.chat(chatID) != nil else { throw AutomationError.invalid("chatID must be an existing chat.") }
      controller.queue(.init(text: text, references: references), chat: chatID)
    case "unqueue":
      guard let index = a["index"].number.map(Int.init), controller.unqueue(at: index, chat: chatID) != nil else {
        throw AutomationError.invalid("index must be the position of a queued message.")
      }
    case "resend":
      guard let number = a["turn"].number.map(Int.init), store.chat(chatID)?.turn(number) != nil else {
        throw AutomationError.invalid("turn must be an existing turn number.")
      }
      try await controller.resend(chat: chatID, turn: number, text: a["text"].string)
    case "branch":
      guard let number = a["turn"].number.map(Int.init), store.chat(chatID)?.turn(number) != nil else {
        throw AutomationError.invalid("turn must be an existing turn number.")
      }
      let created = try controller.branch(chat: chatID, turn: number)
      return inspect(store.chat(created) ?? store.selectedChat, controller: controller)
    case "export":
      guard let path = a["path"].string, path.hasPrefix("/") else { throw AutomationError.invalid("path must be an absolute path.") }
      guard let chat = store.chat(chatID) else { throw AutomationError.invalid("chatID must be an existing chat.") }
      do {
        let written = try AgentChatExport.write(chat, store: store, to: URL(fileURLWithPath: path))
        return ["path": .string(written.path)]
      } catch {
        throw AutomationError("export_failed", error.localizedDescription)
      }
    case "prompts": return promptsValue(controller.prompts)
    case "savePrompt":
      guard let text = a["text"].string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw AutomationError.invalid("text is required.")
      }
      controller.prompts.save(name: a["name"].string ?? "", text: text)
      return promptsValue(controller.prompts)
    case "deletePrompt":
      guard let name = a["name"].string, controller.prompts.delete(name: name) else {
        throw AutomationError.invalid("name must be the name of a saved prompt.")
      }
      return promptsValue(controller.prompts)
    case "attach", "detach":
      guard let app = a["app"].string, !app.isEmpty else { throw AutomationError.invalid("app is required.") }
      guard store.chat(chatID) != nil else { throw AutomationError.invalid("chatID must be an existing chat.") }
      store.update(chatID) { chat in
        var apps = chat.attached.filter { $0 != app }
        if name == "attach" { apps.append(app) }
        chat.attachedApps = apps.isEmpty ? nil : apps
      }
    case "stop": controller.stop()
    case "mode":
      guard let mode = a["mode"].string.flatMap(AgentMode.init(rawValue:)) else { throw AutomationError.invalid("mode must be ask, auto or plan.") }
      controller.setMode(mode, chat: chatID)
    case "model": controller.setModel(a["model"].string, chat: chatID)
    case "effort":
      // A level, or null / "" / "default" for the CLI's own.
      let value = a["effort"].string ?? ""
      if value.isEmpty || value == "default" {
        controller.setEffort(nil, chat: chatID)
      } else {
        guard let effort = AgentEffort(rawValue: value) else {
          throw AutomationError.invalid("effort must be low, medium, high, xhigh, max or default.")
        }
        controller.setEffort(effort, chat: chatID)
      }
    case "verify":
      guard let number = a["turn"].number.map(Int.init) else { throw AutomationError.invalid("turn must be a turn number.") }
      try await controller.verify(chat: chatID, turn: number)
    case "fold":
      guard let number = a["turn"].number.map(Int.init), let turn = store.chat(chatID)?.turn(number) else {
        throw AutomationError.invalid("turn must be an existing turn number.")
      }
      guard let folded = a["folded"].bool else { throw AutomationError.invalid("folded must be true or false.") }
      store.updateTurn(chatID, turn: turn.id) { $0.folded = folded }
    case "summarize":
      let created = try await controller.summarizeAndContinue(chat: chatID)
      return inspect(store.chat(created) ?? store.selectedChat, controller: controller)
    case "inline":
      // An inline edit: a hidden chat with the item attached, whose changes are proposed.
      guard let text = a["text"].string, let uri = a["uri"].string, let reference = AgentReference.parse(uri) else {
        throw AutomationError.invalid("inline needs text and an mg:// uri.")
      }
      let inline = try await controller.startInline(text: text, reference: reference)
      return inspect(store.chat(inline) ?? store.selectedChat, controller: controller)
    case "events":
      return ["recent": .array(controller.events.recent.map(eventValue)),
              "idle": .array((store.chat(chatID)?.idleEvents ?? []).map(eventValue))]
    case "accept", "reject":
      guard let pending = controller.pendingChange(chat: chatID) else { throw AutomationError("no_proposal", "Nothing is waiting to be accepted.") }
      try controller.resolveChange(pending.change.id, accept: name == "accept", chat: chatID)
    case "decide":
      guard let decision = a["decision"].string.flatMap(AgentApprovalDecision.init(rawValue:)) else {
        throw AutomationError.invalid("decision must be allowOnce, allowForTurn or deny.")
      }
      guard let pending = controller.pendingApprovalID else { throw AutomationError("no_approval", "Nothing is waiting for approval.") }
      controller.decide(pending, decision)
    case "answer":
      guard let pending = controller.pendingQuestionID else { throw AutomationError("no_question", "No question is waiting for an answer.") }
      let choices = (a["choices"].array ?? a["choice"].string.map { [.string($0)] } ?? []).compactMap(\.string)
      try controller.answer(pending, choices: choices, text: a["text"].string)
    case "undo", "rewind", "runPlan":
      guard let number = a["turn"].number.map(Int.init), let turn = store.chat(chatID)?.turn(number) else {
        throw AutomationError.invalid("turn must be an existing turn number.")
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
  static func promptsValue(_ library: AgentPromptLibrary) -> AutomationValue {
    ["prompts": .array(library.prompts.map { ["name": .string($0.name), "text": .string($0.text)] })]
  }

  @MainActor
  public static func inspect(_ chat: AgentChat, controller: AgentSession) -> AutomationValue {
    ["chatID": .string(chat.id.uuidString), "title": .string(chat.displayTitle), "mode": .string(chat.mode.rawValue),
     "model": chat.model.map { .string($0) } ?? .null, "runsModel": .string(AgentModels.resolved(chat.model)),
     "effort": chat.effort.map { .string($0.rawValue) } ?? .null, "running": .bool(controller.runningChatID == chat.id),
     "status": controller.status.map { .string($0) } ?? .null,
     "pendingApproval": .bool(controller.pendingApprovalID != nil),
     "pendingQuestion": controller.pendingQuestion.map { question in
       ["question": .string(question.question), "options": .array(question.options.map { .string($0.label) }),
        "allowOther": .bool(question.allowOther), "multiSelect": .bool(question.multiSelect)]
     } ?? .null,
     "pendingChange": controller.pendingChange(chat: chat.id).map { .string($0.change.summary) } ?? .null,
     "idleEvents": .array((chat.idleEvents ?? []).map(eventValue)),
     "context": chat.contextUsage.map { ["used": .number(Double($0.used)), "window": .number(Double($0.window))] } ?? .null,
     "continues": chat.continues.map { ["chatID": .string($0.chatID.uuidString), "title": .string($0.title)] } ?? .null,
     "parent": chat.parent.map { ["chatID": .string($0.chatID.uuidString), "title": .string($0.title), "turn": .number(Double($0.turn))] } ?? .null,
     "apps": .array(chat.attached.map { .string($0) }),
     "sweep": chat.sweep.map { sweep in
       ["title": .string(sweep.title), "state": .string(sweep.state.rawValue), "done": .number(Double(sweep.done)),
        "total": .number(Double(sweep.items.count)), "spentUSD": .number(sweep.spentUSD), "turns": .number(Double(sweep.turns)),
        "findings": .array(sweep.findings.map(findingValue)),
        "reportPath": sweep.reportPath.map { .string($0) } ?? .null]
     } ?? .null,
     "queued": .array(chat.queued.map { ["text": .string($0.text), "references": .array($0.references.map { .string($0.uri) })] }),
     "chats": .array(controller.store.summaries.map { ["id": .string($0.id.uuidString), "title": .string($0.title)] }),
     "turns": .array(chat.turns.map { turn in
       ["number": .number(Double(turn.number)), "status": .string(turn.status.rawValue), "message": .string(turn.message.text),
        "references": .array(turn.message.references.map { .string($0.reference.uri) }),
        "rewound": .bool(turn.rewound), "folded": .bool(chat.isFolded(turn)), "undone": .bool(turn.undone), "canUndo": .bool(controller.canUndo(turn)),
        "plan": .array(turn.plan.map { ["text": .string($0.text), "status": .string($0.status.rawValue)] }),
        "summary": turn.summary.map(summaryValue) ?? .null,
        "usage": turn.usage.map { usage in
          ["input": .number(Double(usage.input)), "output": .number(Double(usage.output)), "cacheRead": .number(Double(usage.cacheRead)),
           "cacheCreation": .number(Double(usage.cacheCreation)), "context": .number(Double(usage.context)),
           "contextWindow": usage.contextWindow.map { .number(Double($0)) } ?? .null]
        } ?? .null,
        "blocks": .array(turn.blocks.map { blockValue($0.block) })]
     })]
  }

  public static func findingValue(_ finding: AgentSweepFinding) -> AutomationValue {
    ["uri": .string(finding.item.uri), "severity": .string(finding.severity.rawValue), "note": .string(finding.note)]
  }

  public static func summaryValue(_ summary: AgentTurnSummary) -> AutomationValue {
    ["files": .array(summary.files.map {
       ["path": .string($0.path), "added": .number(Double($0.added)), "removed": .number(Double($0.removed)), "created": .bool($0.created)]
     }),
     "items": .array(summary.items.map { .string($0.uri) }),
     "checks": .array(summary.checks.map {
       ["tool": .string($0.tool), "title": .string($0.title), "passed": $0.passed.map { .bool($0) } ?? .null, "detail": .string($0.detail)]
     }),
     "unchecked": .array(summary.unchecked.map { ["tool": .string($0.tool), "title": .string($0.title), "reason": .string($0.reason)] }),
     "verifying": .bool(summary.verifying)]
  }

  public static func blockValue(_ block: AgentBlock) -> AutomationValue {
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
    case .check(let check):
      return ["type": "check", "index": .number(Double(check.index)), "title": .string(check.title), "passed": .bool(check.passed),
              "items": .array(check.items.map { ["title": .string($0.title), "passed": .bool($0.passed), "detail": $0.detail.map { .string($0) } ?? .null] }),
              "subject": check.subject.map { .string($0.uri) } ?? .null, "images": .number(Double(check.images.count))]
    case .event(let event): return AutomationValue.object(["type": "event"]).merging(eventValue(event))
    case .relaunch(let reason): return ["type": "relaunch", "reason": .string(reason)]
    case .change(let change):
      return ["type": "change", "kind": .string(change.kind), "summary": .string(change.summary), "state": .string(change.state.rawValue),
              "preview": change.preview]
    case .question(let question):
      var value: [String: AutomationValue] = [
        "type": "question", "question": .string(question.question), "options": .array(question.options.map { .string($0.label) }),
        "allowOther": .bool(question.allowOther), "multiSelect": .bool(question.multiSelect),
      ]
      if let answer = question.answer {
        value["answer"] = answer.cancelled ? ["cancelled": true]
          : ["choices": .array(answer.choices.map(AutomationValue.string)), "text": answer.text.map(AutomationValue.string) ?? .null]
      }
      return .object(value)
    }
  }

  public static func eventValue(_ event: AgentEventRecord) -> AutomationValue {
    ["id": .number(Double(event.id)), "uri": .string(event.reference.uri), "kind": .string(event.kind), "title": .string(event.title),
     "detail": .string(String(event.detail.prefix(2_000))), "subject": event.subject.map { .string($0.uri) } ?? .null]
  }
}

extension AutomationValue {
  /// This object with `other`'s keys added.
  func merging(_ other: AutomationValue) -> AutomationValue {
    var fields = object ?? [:]
    for (key, value) in other.object ?? [:] { fields[key] = value }
    return .object(fields)
  }
}
