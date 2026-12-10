import Foundation
import MetalGraphicsAgent

/// One entry of the composer's `/` popup.
struct SlashItem: Equatable {
  enum Kind: Equatable {
    case newChat
    case mode(AgentMode)
    case model(String?)
    case effort(AgentEffort?)
    case verify, branch, summarize
    case fold(Bool)
    case action(String)
    case prompt(AgentSavedPrompt)
    case chat(UUID)
    case sweep(String)
  }

  var id: String
  var group: String
  var label: String
  var detail: String?
  var kind: Kind
}

/// The entries `/` offers: built-in commands, the app's actions for the chips in the composer, and
/// the user's saved prompts, filtered by what was typed after the slash.
enum SlashCommands {
  static let maxItems = 40
  /// The longest text after the slash that still opens the popup.
  static let maxQueryLength = 30

  static func items(query: String, chat: AgentChat, actions: [String], prompts: [AgentSavedPrompt],
                    models: [(id: String, title: String)], chats: [(id: UUID, title: String, detail: String)] = [],
                    sweeps: [(id: String, title: String)] = []) -> [SlashItem] {
    var all: [SlashItem] = []
    // The palette's chats come first.
    for other in chats {
      all.append(SlashItem(id: "chat:" + other.id.uuidString, group: "Chats", label: "Chat: " + other.title, detail: other.detail, kind: .chat(other.id)))
    }
    func command(_ label: String, _ detail: String, _ kind: SlashItem.Kind) {
      all.append(SlashItem(id: "cmd:" + label, group: "Commands", label: label, detail: detail, kind: kind))
    }
    command("/new", "Start a new chat", .newChat)
    for mode in [AgentMode.auto, .ask, .plan] { command("/mode \(mode.rawValue)", mode.title, .mode(mode)) }
    for model in models { command("/model \(model.title)", "Use \(model.title)", .model(model.id)) }
    command("/model default", "Use \(AgentModels.known.first { $0.id == AgentModels.defaultModel }?.title ?? AgentModels.defaultModel)", .model(nil))
    for effort in AgentEffort.allCases { command("/effort \(effort.rawValue)", effort.title, .effort(effort)) }
    command("/effort default", "Claude Code's own", .effort(nil))
    if chat.turns.last?.summary?.unchecked.isEmpty == false {
      command("/verify", "Run the checks the last turn did not run", .verify)
    }
    if !chat.turns.isEmpty {
      command("/branch", "New chat from the last turn", .branch)
      command("/summarize", "Summarize and continue in a new chat", .summarize)
      command("/fold all", "Fold every finished turn", .fold(true))
      command("/unfold all", "Unfold every turn", .fold(false))
    }
    for sweep in sweeps { command("/sweep \(sweep.title)", "Run a read-only sweep: \(sweep.title)", .sweep(sweep.id)) }
    for title in actions {
      all.append(SlashItem(id: "action:" + title, group: "Actions", label: "/" + title, detail: "On the items in the message", kind: .action(title)))
    }
    for prompt in prompts {
      let line = prompt.text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
      all.append(SlashItem(id: "prompt:" + prompt.name, group: "Prompts", label: "/" + prompt.name,
                           detail: String(line.prefix(60)), kind: .prompt(prompt)))
    }
    let needle = query.trimmingCharacters(in: .whitespaces)
    // A label starts with the slash, which is not searched; a chat's does not.
    let kept = needle.isEmpty ? all : all.filter { item in
      if case .chat = item.kind { return item.label.range(of: needle, options: .caseInsensitive) != nil }
      return item.label.dropFirst().range(of: needle, options: .caseInsensitive) != nil
    }
    return Array(kept.prefix(maxItems))
  }
}
