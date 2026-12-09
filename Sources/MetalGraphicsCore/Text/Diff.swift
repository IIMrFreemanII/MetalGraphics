import Foundation

/// One line of a unified diff.
public struct DiffLine: Equatable, Sendable {
  public enum Kind: Sendable {
    case context, added, removed, hunk
  }

  public var kind: Kind
  public var text: String
  public var oldLine: Int?
  public var newLine: Int?

  public init(kind: Kind, text: String, oldLine: Int? = nil, newLine: Int? = nil) {
    self.kind = kind
    self.text = text
    self.oldLine = oldLine
    self.newLine = newLine
  }
}

extension DiffLine {
  /// A unified diff of two texts, by lines: `@@ -a,b +c,d @@` headers, each followed by its
  /// changed lines and up to `context` unchanged lines either side. Changes nearer to one
  /// another than twice `context` share a hunk. Empty when the texts are the same.
  public static func lines(old: String, new: String, context: Int = 3) -> [DiffLine] {
    let oldLines = Self.split(old)
    let newLines = Self.split(new)
    let difference = newLines.difference(from: oldLines)
    var removed = Set<Int>()
    var inserted = Set<Int>()
    for change in difference {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }

    // Every line, in order, with the counts of old and new lines before it.
    var entries: [(line: DiffLine, oldBefore: Int, newBefore: Int)] = []
    var i = 0
    var j = 0
    while i < oldLines.count || j < newLines.count {
      if i < oldLines.count, removed.contains(i) {
        entries.append((DiffLine(kind: .removed, text: oldLines[i], oldLine: i + 1), i, j))
        i += 1
      } else if j < newLines.count, inserted.contains(j) {
        entries.append((DiffLine(kind: .added, text: newLines[j], newLine: j + 1), i, j))
        j += 1
      } else {
        entries.append((DiffLine(kind: .context, text: oldLines[i], oldLine: i + 1, newLine: j + 1), i, j))
        i += 1
        j += 1
      }
    }

    let context = max(context, 0)
    var visible = [Bool](repeating: false, count: entries.count)
    for (index, entry) in entries.enumerated() where entry.line.kind != .context {
      for near in max(index - context, 0)...min(index + context, entries.count - 1) {
        visible[near] = true
      }
    }

    var result: [DiffLine] = []
    var index = 0
    while index < entries.count {
      guard visible[index] else {
        index += 1
        continue
      }
      var end = index
      while end < entries.count, visible[end] { end += 1 }
      let hunk = entries[index..<end]
      let oldCount = hunk.filter { $0.line.kind != .added }.count
      let newCount = hunk.filter { $0.line.kind != .removed }.count
      let oldStart = oldCount == 0 ? entries[index].oldBefore : entries[index].oldBefore + 1
      let newStart = newCount == 0 ? entries[index].newBefore : entries[index].newBefore + 1
      result.append(DiffLine(kind: .hunk, text: "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"))
      result.append(contentsOf: hunk.map(\.line))
      index = end
    }
    return result
  }

  private static func split(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if text.hasSuffix("\n") { lines.removeLast() }
    return lines
  }
}
