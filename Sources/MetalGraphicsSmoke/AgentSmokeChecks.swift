import Foundation
import MetalGraphicsAutomationProtocol

/// Smoke helpers for an app that adopts the chat agent (`MetalGraphicsAgent`, the agent link):
/// its tools, a read-only tool call, inline actions, and the chat's model and effort. The
/// library's apps and apps in repositories of their own build their agent checks on these.
public enum AgentSmokeChecks {
  /// `agent.tools` as name → effect.
  public static func tools(_ s: SmokeSession) async throws -> [String: String] {
    var listed: [String: String] = [:]
    for tool in try await s.command("agent.tools")["tools"].array ?? [] {
      if let name = tool["name"].string { listed[name] = tool["effect"].string ?? "" }
    }
    return listed
  }

  /// A read-only tool's text, failing on a tool error.
  public static func call(_ s: SmokeSession, _ tool: String) async throws -> String {
    let result = try await s.command("agent.call", ["tool": .string(tool)])
    try expect(result["isError"].bool != true, "\(tool): \(result.compact.prefix(300))")
    return (result["content"].array ?? []).compactMap { $0["text"].string }.joined(separator: " ")
  }

  /// The titles of the inline actions offered for `uri`.
  public static func actionTitles(_ s: SmokeSession, uri: String) async throws -> [String] {
    (try await s.command("agent.actions", ["uris": [.string(uri)]])["actions"].array ?? []).compactMap { $0["title"].string }
  }

  /// A chat with no model runs Opus 5.5; the model and effort commands set and clear them.
  public static var modelAndEffort: SmokeCheck {
    Check("chat model and effort") { s in
      try await s.command("chat.model", ["model": ""])
      var chat = try await s.command("chat.effort", ["effort": "default"])
      try expect(chat["runsModel"] == "claude-opus-5-5" && chat["effort"] == .null, "defaults: \(chat.compact)")
      chat = try await s.command("chat.effort", ["effort": "high"])
      try expect(chat["effort"] == "high", "chat.effort: \(chat.compact)")
      chat = try await s.command("chat.model", ["model": "claude-sonnet-5-5"])
      try expect(chat["runsModel"] == "claude-sonnet-5-5", "chat.model: \(chat.compact)")
      try await s.command("chat.model", ["model": ""])
      try await s.command("chat.effort", ["effort": "default"])
    }
  }
}
