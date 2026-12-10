import Foundation

/// Text search over a chat: which turns hold a word. Used by the panel's find bar and, through
/// `AgentChatStore.chatIDs(matching:)`, by the chat list's search.
public enum AgentChatSearch {
  /// What of a turn is searched: its message, replies, tool summaries, notices and the messages
  /// sent while it ran, one per line.
  public static func text(of turn: AgentTurn) -> String {
    var parts = [turn.message.text]
    for entry in turn.blocks {
      switch entry.block {
      case .text(let text): parts.append(text)
      case .tool(let tool): parts.append(tool.summary)
      case .notice(let text, _): parts.append(text)
      case .interjection(let message): parts.append(message.text)
      default: break
      }
    }
    return parts.joined(separator: "\n")
  }

  /// The numbers of the turns whose text contains `query`, ignoring case; the chat's title counts
  /// for turn 1. A query that is blank gives none.
  public static func matches(_ chat: AgentChat, query: String) -> [Int] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return [] }
    let title = chat.displayTitle
    return chat.turns.compactMap { turn in
      if turn.number == 1, title.range(of: needle, options: .caseInsensitive) != nil { return turn.number }
      return text(of: turn).range(of: needle, options: .caseInsensitive) != nil ? turn.number : nil
    }
  }

  /// Lowercased and without diacritics, for the store's per-chat index.
  static func folded(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
  }
}
