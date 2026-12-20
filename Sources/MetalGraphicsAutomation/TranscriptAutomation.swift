import Foundation
import MetalGraphicsLib

/// The `transcript.*` commands an app with a `ChatTranscript` serves: each finds the transcript
/// by its label (the newest when left out), runs on its window's thread through the paths the
/// wheel and its button take, and returns `transcript.inspect`.
@MainActor public enum TranscriptAutomation {
  public static var commands: [String: AutomationHost.Command] {
    [
      "transcript.list": { _ in ["transcripts": .array(AnyChatTranscript.registry.labels.map { .string($0) })] },
      "transcript.inspect": { a in try await transcript(a) { _, _ in nil } },
      "transcript.scroll": { a in
        let to = a["to"].string
        let id = a["id"].string
        let index = a["index"].number.map { Int($0) }
        let by = a["by"].number.map { Float($0) }
        let anchor: ChatTranscriptAnchor = switch a["anchor"].string {
        case "center": .center
        case "bottom": .bottom
        default: .top
        }
        guard to != nil || id != nil || index != nil || by != nil else {
          throw invalid("transcript.scroll needs to (\"top\", \"bottom\"), id (a row's id), index, or by (points down).")
        }
        return try await transcript(a) { t, context in
          if let by {
            t.scroll(by: by, context)
          } else if to == "bottom" {
            t.scrollToBottom(context)
          } else if to == "top" {
            t.scrollToRow(at: 0, anchor: .top, context)
          } else if let index {
            guard index >= 0, index < t.rowCount else { return "index \(index) is not a row: it has \(t.rowCount)." }
            t.scrollToRow(at: index, anchor: anchor, context)
          } else if let id {
            guard let row = (0..<t.rowCount).first(where: { t.rowIDString(at: $0) == id }) else { return "No row has id \(id)." }
            t.scrollToRow(at: row, anchor: anchor, context)
          } else if let to {
            return "transcript.scroll's to is \"top\" or \"bottom\", not \(to)."
          }
          return nil
        }
      },
    ]
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  /// Runs `change` on the transcript labelled `transcript`; a returned message is an `invalid_argument`.
  static func transcript(
    _ a: AutomationValue, _ change: @escaping @Sendable (AnyChatTranscript, UIContext) -> String?
  ) async throws -> AutomationValue {
    let label = a["transcript"].string
    let result: String?? = await AnyChatTranscript.registry.perform(label) { t in
      guard let context = t.context else { return "The transcript is not mounted." }
      return change(t, context)
    }
    guard let outcome = result else {
      throw AutomationError(
        "transcript_not_found", label.map { "No transcript labelled \($0)." } ?? "No transcript is mounted.",
        details: ["labels": .array(AnyChatTranscript.registry.labels.map { .string($0) })]
      )
    }
    if let failure = outcome { throw invalid(failure) }
    await AutomationHost.settle()
    guard let value = await AnyChatTranscript.registry.perform(label, { t in snapshot(t) }) else {
      throw AutomationError("transcript_not_found", "The transcript went away.")
    }
    return value
  }

  nonisolated static func snapshot(_ t: AnyChatTranscript) -> AutomationValue {
    let built = t.builtRows
    let first = t.firstVisibleRow
    return [
      "transcript": .string(t.label), "rows": .number(Double(t.rowCount)),
      "built": .array([.number(Double(built.lowerBound)), .number(Double(built.upperBound))]),
      "offset": .number(Double(t.offset.rounded())), "scrollable": .number(Double(t.scrollableHeight.rounded())),
      "pinned": .bool(t.isPinnedToBottom), "atBottom": .bool(t.isAtBottom),
      "firstVisible": first.map { .string(t.rowIDString(at: $0.index)) } ?? .null,
      "jumpShown": .bool(!t.isPinnedToBottom && t.scrollableHeight > 0),
    ]
  }
}
