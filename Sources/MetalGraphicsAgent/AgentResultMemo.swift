import Foundation
import MetalGraphicsAutomationProtocol

/// Repeated read-only results within one Claude session. A call whose result is the same as an
/// earlier call's with the same arguments, still in the conversation, gets a one-line reply
/// instead of the whole result again: every tool result is written into the prompt cache and
/// re-read on each later model call, so a repeated `ui_inspect` or `story_inspect` costs its full
/// size each time. Asking again right after such a reply returns the full result, in case the
/// earlier one is out of reach.
///
/// Keyed by the Claude session (`AgentChat.sessionID`): a rewind, a branch or a summary starts a
/// new one, and a compaction (`ClaudeEvent.compacted`) forgets the session's entries.
struct AgentResultMemo {
  /// Results shorter than this are sent again: the reply would save little.
  static let minimumSize = 400
  /// Tools whose result is expected to change between calls, or whose repeat is the point.
  static let excluded: Set<String> = ["perf", "ui_wait", "app_logs", "profile_self"]
  /// Entries kept per session; the oldest half goes when it is full.
  static let capacity = 200

  private struct Entry {
    var digest: Int
    var answeredUnchanged: Bool
    var order: Int
  }

  private var sessions: [UUID: [String: Entry]] = [:]
  private var counter = 0

  static func reply(tool: String) -> String {
    "Unchanged: the same as your earlier \(tool) call with these arguments in this chat, which still holds. Call it again with the same arguments if you need the full result."
  }

  /// The outcome to send: `outcome` itself, or the short reply when it repeats an earlier one.
  mutating func filter(_ outcome: AgentToolOutcome, tool: String, arguments: AutomationValue, session: UUID) -> AgentToolOutcome {
    // A result that draws a card (a render, a check, a diff, a plan) keeps it: the user reads those.
    guard !outcome.isError, !Self.excluded.contains(tool), outcome.render == nil, outcome.check == nil, outcome.diff == nil,
          outcome.plan == nil, outcome.proposal == nil, outcome.change == nil, Self.size(outcome.content) >= Self.minimumSize,
          let key = Self.key(tool, arguments), let digest = Self.digest(outcome.content) else { return outcome }
    counter += 1
    var entries = sessions[session] ?? [:]
    defer { sessions[session] = entries }
    if let entry = entries[key], entry.digest == digest, !entry.answeredUnchanged {
      entries[key] = Entry(digest: digest, answeredUnchanged: true, order: counter)
      var short = AgentToolOutcome.text(Self.reply(tool: tool))
      short.summary = "unchanged"
      short.touched = outcome.touched
      return short
    }
    if entries.count >= Self.capacity {
      let oldest = entries.sorted { $0.value.order < $1.value.order }.prefix(Self.capacity / 2).map(\.key)
      for key in oldest { entries.removeValue(forKey: key) }
    }
    entries[key] = Entry(digest: digest, answeredUnchanged: false, order: counter)
    return outcome
  }

  mutating func forget(session: UUID) { sessions.removeValue(forKey: session) }

  private static func key(_ tool: String, _ arguments: AutomationValue) -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(arguments), let text = String(data: data, encoding: .utf8) else { return nil }
    return tool + " " + text
  }

  private static func digest(_ content: [AutomationValue]) -> Int? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(content) else { return nil }
    var hasher = Hasher()
    hasher.combine(data)
    return hasher.finalize()
  }

  /// Text length, with an image counted as large.
  private static func size(_ content: [AutomationValue]) -> Int {
    content.reduce(0) { total, item in
      total + (item["type"].string == "image" ? minimumSize : (item["text"].string?.count ?? 0))
    }
  }
}
