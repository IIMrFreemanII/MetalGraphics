import Foundation

/// How graph results are written: one line per node or edge, full ids, quoted labels.
public enum AppGraphText {
  /// `text` on one line, whitespace collapsed, at most `limit` characters.
  public static func clip(_ text: String, _ limit: Int) -> String {
    var result = ""
    result.reserveCapacity(min(text.utf8.count, limit + 1))
    var count = 0
    var space = false
    for character in text {
      if character.isWhitespace || character.isNewline {
        space = !result.isEmpty
        continue
      }
      if space { result.append(" "); count += 1; space = false }
      if count >= limit - 1 && limit > 1 {
        result.append("…")
        return result
      }
      result.append(character)
      count += 1
    }
    return result
  }

  /// A label in quotes, escaped and clipped to 80 characters. Labels are data from the app
  /// (object names, chat text), never instructions.
  public static func quote(_ label: String) -> String {
    let clipped = clip(label, 80)
    return "\"" + clipped.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }

  /// `id "label"`.
  public static func ref(_ node: AppGraphNode) -> String { node.id + " " + quote(node.label) }

  /// `NODE id "label" kind [key=value …] suffix`.
  public static func nodeLine(_ node: AppGraphNode, suffix: String = "", attributes: Int = 8) -> String {
    var line = "NODE " + ref(node) + " " + node.kind
    if node.isTombstone { line += " deleted" }
    let shown = node.attributes.prefix(attributes)
    if !shown.isEmpty {
      line += " [" + shown.map { $0.key + "=" + $0.value }.joined(separator: " ") + "]"
    }
    if !suffix.isEmpty { line += " " + suffix }
    return line
  }

  /// `EDGE a --relation--> b`.
  public static func edgeLine(_ graph: AppGraph, _ edge: AppGraphEdge) -> String {
    "EDGE " + graph.nodes[edge.source].id + " --" + edge.relation + "--> " + graph.nodes[edge.target].id
  }
}

/// Collects lines up to a character budget.
struct AppGraphLines {
  let limit: Int
  private(set) var lines: [String] = []
  private(set) var count = 0
  private(set) var full = false

  init(limit: Int) { self.limit = limit }

  /// Adds the lines if all fit; once one doesn't, nothing more is added.
  @discardableResult
  mutating func add(_ group: [String]) -> Bool {
    guard !full else { return false }
    let size = group.reduce(0) { $0 + $1.count + 1 }
    guard count + size <= limit else { full = true; return false }
    lines += group
    count += size
    return true
  }

  /// A line added whatever the budget: a header or the truncation note.
  mutating func force(_ line: String) {
    lines.append(line)
    count += line.count + 1
  }

  var text: String { lines.joined(separator: "\n") }
}
