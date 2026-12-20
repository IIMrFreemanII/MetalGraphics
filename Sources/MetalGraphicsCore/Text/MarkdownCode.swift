import Foundation

/// A markdown code block's highlighting: a fence's language picks a `TextStyler`, and the
/// styler's tokens become runs of text, each with its token kind for the theme's `EditorTheme` to
/// colour. What `MarkdownText` and the immediate `markdownText` draw a code block from.
public enum MarkdownCode {
  /// One stretch of a highlighted block: its text and its kind. Newlines are in `.plain` runs.
  public struct Run: Equatable, Sendable {
    public var text: String
    public var token: TextToken

    public init(_ text: String, _ token: TextToken) {
      self.text = text
      self.token = token
    }
  }

  /// The stylers the library ships, by a fence's language: `swift`, and `md` / `markdown`.
  /// A new styler each call (they keep no state between lines but their output).
  public static func builtInStyler(_ language: String) -> TextStyler? {
    switch language.lowercased() {
    case "swift": SwiftStyler()
    case "md", "markdown": MarkdownStyler()
    default: nil
    }
  }

  /// `code` as runs, line by line through `styler` with the state each line leaves; one plain
  /// run with no styler. Runs of the same kind next to each other are merged.
  public static func runs(_ code: String, styler: TextStyler?) -> [Run] {
    guard let styler else { return code.isEmpty ? [] : [Run(code, .plain)] }
    var runs: [Run] = []
    func add(_ text: String, _ token: TextToken) {
      guard !text.isEmpty else { return }
      if let last = runs.last, last.token == token {
        runs[runs.count - 1].text += text
      } else {
        runs.append(Run(text, token))
      }
    }
    var state = StyleState.initial
    var spans: [TextSpan] = []
    let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
    for (index, line) in lines.enumerated() {
      let units = Array(line.utf16)
      spans.removeAll(keepingCapacity: true)
      state = units.withUnsafeBufferPointer { styler.styleLine($0, state: state, into: &spans) }
      var column = 0
      for span in spans {
        let start = max(Int(span.start), column), end = min(Int(span.end), units.count)
        guard start < end else { continue }
        if start > column { add(String(decoding: units[column..<start], as: UTF16.self), .plain) }
        add(String(decoding: units[start..<end], as: UTF16.self), span.token)
        column = end
      }
      if column < units.count { add(String(decoding: units[column...], as: UTF16.self), .plain) }
      if index < lines.count - 1 { add("\n", .plain) }
    }
    return runs
  }
}
