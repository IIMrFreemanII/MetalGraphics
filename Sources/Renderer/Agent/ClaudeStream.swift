import Foundation
import MetalGraphicsAutomation

/// One event of Claude Code's `--output-format stream-json --include-partial-messages` output,
/// reduced to what the chat shows.
enum ClaudeEvent: Equatable, Sendable {
  /// The CLI started: its session ID and whether the renderer tools connected.
  case initialized(sessionID: String, tools: [String], toolsConnected: Bool)
  /// A content block began streaming: `text`, `thinking` or `tool_use`.
  case blockStarted(index: Int, kind: BlockKind)
  case textDelta(index: Int, text: String)
  case thinkingDelta(index: Int, text: String)
  case blockStopped(index: Int)
  /// A complete assistant message. Its tool uses carry their final input.
  case assistant(blocks: [AssistantBlock])
  /// A tool's result came back to the model.
  case toolResult(toolUseID: String, isError: Bool, text: String)
  case thinkingTokens(Int)
  case retrying(attempt: Int, error: String)
  case result(Result)
  case other

  enum BlockKind: Equatable, Sendable {
    case text, thinking
    case toolUse(id: String, name: String)
  }

  enum AssistantBlock: Equatable, Sendable {
    case text(String)
    case thinking(String)
    case toolUse(id: String, name: String, input: AutomationValue)
  }

  struct Result: Equatable, Sendable {
    var subtype: String
    var isError: Bool
    var text: String?
    var costUSD: Double?
    var sessionID: String?
    var errors: [String]
  }
}

/// Frames newline-delimited JSON at byte boundaries and decodes each line.
struct ClaudeStreamDecoder {
  static let maxLineBytes = 32 * 1024 * 1024
  private var line = Data()
  private var discarding = false

  mutating func feed(_ bytes: some Sequence<UInt8>) -> [ClaudeEvent] {
    var events: [ClaudeEvent] = []
    for byte in bytes {
      if byte == 10 {
        if !discarding, !line.isEmpty, let event = Self.decode(line) { events.append(event) }
        line.removeAll(keepingCapacity: true)
        discarding = false
      } else if !discarding {
        if line.count >= Self.maxLineBytes {
          line.removeAll(keepingCapacity: false)
          discarding = true
        } else {
          line.append(byte)
        }
      }
    }
    return events
  }

  /// The last line, if the stream ended without a newline.
  mutating func finish() -> [ClaudeEvent] {
    defer { line.removeAll(); discarding = false }
    guard !discarding, !line.isEmpty, let event = Self.decode(line) else { return [] }
    return [event]
  }

  static func decode(_ line: Data) -> ClaudeEvent? {
    guard let value = try? JSONDecoder().decode(AutomationValue.self, from: line) else { return nil }
    return decode(value)
  }

  static func decode(_ event: AutomationValue) -> ClaudeEvent {
    switch event["type"].string {
    case "system":
      switch event["subtype"].string {
      case "init":
        let tools = event["tools"].array?.compactMap(\.string) ?? []
        let connected = event["mcp_servers"].array?.contains {
          $0["name"].string == "renderer" && $0["status"].string == "connected"
        } ?? false
        return .initialized(sessionID: event["session_id"].string ?? "", tools: tools, toolsConnected: connected)
      case "thinking_tokens":
        return .thinkingTokens(Int(event["estimated_tokens"].number ?? 0))
      case "api_retry":
        return .retrying(attempt: Int(event["attempt"].number ?? 0),
                         error: event["error"].string ?? event["error_status"].number.map { "HTTP \(Int($0))" } ?? "unknown")
      default:
        return .other
      }
    case "stream_event":
      let inner = event["event"]
      let index = Int(inner["index"].number ?? -1)
      switch inner["type"].string {
      case "content_block_start":
        let block = inner["content_block"]
        switch block["type"].string {
        case "text": return .blockStarted(index: index, kind: .text)
        case "thinking", "redacted_thinking": return .blockStarted(index: index, kind: .thinking)
        case "tool_use", "server_tool_use":
          return .blockStarted(index: index, kind: .toolUse(id: block["id"].string ?? "", name: block["name"].string ?? ""))
        default: return .other
        }
      case "content_block_delta":
        let delta = inner["delta"]
        switch delta["type"].string {
        case "text_delta": return .textDelta(index: index, text: delta["text"].string ?? "")
        case "thinking_delta": return .thinkingDelta(index: index, text: delta["thinking"].string ?? "")
        default: return .other
        }
      case "content_block_stop":
        return .blockStopped(index: index)
      default:
        return .other
      }
    case "assistant":
      let blocks: [ClaudeEvent.AssistantBlock] = event["message"]["content"].array?.compactMap { block in
        switch block["type"].string {
        case "text": return .text(block["text"].string ?? "")
        case "thinking": return .thinking(block["thinking"].string ?? "")
        case "tool_use": return .toolUse(id: block["id"].string ?? "", name: block["name"].string ?? "", input: block["input"])
        default: return nil
        }
      } ?? []
      return .assistant(blocks: blocks)
    case "user":
      // Tool results come back as a user message; anything else is our own input echoed.
      guard let content = event["message"]["content"].array,
            let result = content.first(where: { $0["type"].string == "tool_result" }) else { return .other }
      let text: String
      if let string = result["content"].string {
        text = string
      } else {
        text = result["content"].array?.compactMap { $0["type"].string == "text" ? $0["text"].string : nil }
          .joined(separator: "\n") ?? ""
      }
      return .toolResult(toolUseID: result["tool_use_id"].string ?? "", isError: result["is_error"].bool ?? false, text: text)
    case "result":
      let errors = event["errors"].array?.compactMap(\.string) ?? []
      return .result(.init(subtype: event["subtype"].string ?? "", isError: event["is_error"].bool ?? false,
                           text: event["result"].string, costUSD: event["total_cost_usd"].number,
                           sessionID: event["session_id"].string, errors: errors))
    default:
      return .other
    }
  }
}
