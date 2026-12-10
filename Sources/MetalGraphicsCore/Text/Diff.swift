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
  /// Character offsets (`Character` counts) into `text` of the words that differ from the line
  /// this one is paired with: a removed line's changed words, an added line's. Empty is "no
  /// word-level detail".
  public var changes: [Range<Int>] = []

  public init(kind: Kind, text: String, oldLine: Int? = nil, newLine: Int? = nil, changes: [Range<Int>] = []) {
    self.kind = kind
    self.text = text
    self.oldLine = oldLine
    self.newLine = newLine
    self.changes = changes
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
    Self.pairWords(&result)
    return result
  }

  /// The longest line, in characters, that gets word-level detail.
  static let wordDiffLimit = 400
  /// The least share of a pair's characters that unchanged tokens must cover.
  static let wordDiffMinimumShared = 0.3

  /// Within each run of removed lines followed by a run of added lines, pairs them in order and
  /// sets the `changes` of each pair.
  private static func pairWords(_ lines: inout [DiffLine]) {
    var i = 0
    while i < lines.count {
      guard lines[i].kind == .removed else {
        i += 1
        continue
      }
      var removedEnd = i
      while removedEnd < lines.count, lines[removedEnd].kind == .removed { removedEnd += 1 }
      var addedEnd = removedEnd
      while addedEnd < lines.count, lines[addedEnd].kind == .added { addedEnd += 1 }
      for k in 0..<min(removedEnd - i, addedEnd - removedEnd) {
        let r = i + k
        let a = removedEnd + k
        if let (old, new) = Self.wordChanges(lines[r].text, lines[a].text) {
          lines[r].changes = old
          lines[a].changes = new
        }
      }
      i = max(addedEnd, i + 1)
    }
  }

  private struct Token {
    var range: Range<Int>
    var text: Substring
    var isSpace: Bool
  }

  private static func tokens(_ chars: [Character]) -> [Token] {
    func klass(_ c: Character) -> Int {
      if c.isLetter || c.isNumber || c == "_" { return 1 }
      return c.isWhitespace ? 2 : 0
    }
    var result: [Token] = []
    var start = 0
    while start < chars.count {
      let k = klass(chars[start])
      var end = start + 1
      if k != 0 { while end < chars.count, klass(chars[end]) == k { end += 1 } }
      result.append(Token(range: start..<end, text: Substring(String(chars[start..<end])), isSpace: k == 2))
      start = end
    }
    return result
  }

  /// The changed ranges of each line of a pair, or nil when the pair is too long or too unlike.
  private static func wordChanges(_ old: String, _ new: String) -> ([Range<Int>], [Range<Int>])? {
    let oldChars = Array(old)
    let newChars = Array(new)
    guard oldChars.count <= Self.wordDiffLimit, newChars.count <= Self.wordDiffLimit,
      !oldChars.isEmpty, !newChars.isEmpty
    else { return nil }
    let oldTokens = Self.tokens(oldChars)
    let newTokens = Self.tokens(newChars)
    let difference = newTokens.map(\.text).difference(from: oldTokens.map(\.text))
    var removed: [Range<Int>] = []
    var inserted: [Range<Int>] = []
    var removedChars = 0
    var insertedChars = 0
    for change in difference {
      switch change {
      case .remove(let offset, _, _):
        removed.append(oldTokens[offset].range)
        removedChars += oldTokens[offset].range.count
      case .insert(let offset, _, _):
        inserted.append(newTokens[offset].range)
        insertedChars += newTokens[offset].range.count
      }
    }
    let shared = min(oldChars.count - removedChars, newChars.count - insertedChars)
    guard Double(shared) >= Self.wordDiffMinimumShared * Double(max(oldChars.count, newChars.count)) else { return nil }
    return (Self.merged(removed, oldChars), Self.merged(inserted, newChars))
  }

  /// Ranges that touch, or are apart only by whitespace, become one.
  private static func merged(_ ranges: [Range<Int>], _ chars: [Character]) -> [Range<Int>] {
    var result: [Range<Int>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = result.last,
        range.lowerBound <= last.upperBound || chars[last.upperBound..<range.lowerBound].allSatisfy(\.isWhitespace)
      {
        result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        result.append(range)
      }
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
