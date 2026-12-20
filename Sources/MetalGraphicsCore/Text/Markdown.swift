import Foundation

/// How a table column's cells sit: `:---`, `:---:`, `---:` in its delimiter row.
public enum MarkdownTableAlignment: Equatable, Sendable {
  case leading, center, trailing
}

/// A GitHub pipe table: a header row, each column's alignment, and the body rows, every row with
/// as many cells as the header (short rows padded with empty cells, long ones cut).
public struct MarkdownTable: Equatable, Sendable {
  public var header: [String]
  public var alignments: [MarkdownTableAlignment]
  public var rows: [[String]]

  public init(header: [String], alignments: [MarkdownTableAlignment], rows: [[String]]) {
    self.header = header
    self.alignments = alignments
    self.rows = rows
  }
}

/// One block of a markdown source: what `MarkdownText` makes an element of, and compares to keep
/// the elements of blocks that did not change while text streams in.
public enum MarkdownBlock: Equatable, Sendable {
  case paragraph(String)
  /// `#` to `######`: level 1...6.
  case heading(level: Int, text: String)
  /// A list item, nested 0...2 levels deep; `marker` is "•" or the item's number and its dot.
  case item(level: Int, marker: String, text: String)
  /// `- [ ] text` or `- [x] text`: an item with a checkbox, read-only.
  case task(level: Int, checked: Bool, text: String)
  /// A fenced block (``` or ~~~), with the fence's language ("swift"; empty for none). While its
  /// closing fence has not arrived it runs to the end of the source.
  case code(language: String, text: String)
  case quote(String)
  case table(MarkdownTable)
  /// `---`, `***` or `___` on a line of its own.
  case rule
  /// A paragraph that is only `![alt](source)`: drawn by the app's attachment provider.
  case image(alt: String, source: String)

  /// The deepest list level: three levels, 0, 1 and 2.
  public static let maxListLevel = 2

  /// Splits `markdown` into blocks. Never fails: what is not understood is a paragraph.
  public static func parse(_ markdown: String) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []
    var quote: [String] = []
    /// An open fence: its character, its length, the language and the lines so far.
    var fence: (mark: Character, length: Int, language: String, lines: [String])? = nil
    var openItem: Int? = nil
    /// The indents of the list levels open, outermost first.
    var listIndents: [Int] = []

    func flush() {
      if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
      if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: " "))) }
      paragraph.removeAll()
      quote.removeAll()
    }

    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
      raw.hasSuffix("\r") ? String(raw.dropLast()) : String(raw)
    }
    var index = 0
    while index < lines.count {
      let line = lines[index]
      index += 1
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if let open = fence {
        if let (mark, length, rest) = Self.fence(trimmed), mark == open.mark, length >= open.length, rest.isEmpty {
          blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
          fence = nil
        } else {
          fence!.lines.append(line)
        }
        continue
      }
      if let (mark, length, rest) = Self.fence(trimmed) {
        flush()
        openItem = nil
        let language = rest.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        fence = (mark, length, language, [])
        continue
      }
      if trimmed.isEmpty {
        flush()
        openItem = nil
        continue
      }
      if let (level, text) = Self.heading(trimmed) {
        flush()
        openItem = nil
        listIndents.removeAll()
        blocks.append(.heading(level: level, text: text))
        continue
      }
      if Self.isRule(trimmed) {
        flush()
        openItem = nil
        listIndents.removeAll()
        blocks.append(.rule)
        continue
      }
      if paragraph.isEmpty, quote.isEmpty, trimmed.contains("|"), index < lines.count,
         let alignments = Self.delimiterRow(lines[index]) {
        let header = Self.cells(trimmed)
        if header.count == alignments.count {
          flush()
          openItem = nil
          listIndents.removeAll()
          index += 1
          var rows: [[String]] = []
          while index < lines.count {
            let row = lines[index].trimmingCharacters(in: .whitespaces)
            guard !row.isEmpty, row.contains("|") else { break }
            var cells = Self.cells(row)
            if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
            rows.append(Array(cells.prefix(header.count)))
            index += 1
          }
          blocks.append(.table(MarkdownTable(header: header, alignments: alignments, rows: rows)))
          continue
        }
      }
      if let (rawIndent, marker, text) = Self.item(line) {
        flush()
        // Two columns make a level; one stray space does not.
        let indent = rawIndent / 2 * 2
        while let last = listIndents.last, last > indent { listIndents.removeLast() }
        if listIndents.last != indent {
          if listIndents.count > Self.maxListLevel { listIndents.removeLast() }
          listIndents.append(indent)
        }
        let level = min(listIndents.count - 1, Self.maxListLevel)
        if let (checked, rest) = Self.task(text) {
          blocks.append(.task(level: level, checked: checked, text: rest))
        } else {
          blocks.append(.item(level: level, marker: marker, text: text))
        }
        openItem = blocks.count - 1
        continue
      }
      if trimmed.hasPrefix(">") {
        if !paragraph.isEmpty { flush() }
        openItem = nil
        var text = trimmed.dropFirst()
        if text.hasPrefix(" ") { text = text.dropFirst() }
        quote.append(String(text))
        continue
      }
      if !quote.isEmpty { flush() }
      if let open = openItem, paragraph.isEmpty, line.hasPrefix("  ") {
        switch blocks[open] {
        case .item(let level, let marker, let text):
          blocks[open] = .item(level: level, marker: marker, text: text + " " + trimmed)
          continue
        case .task(let level, let checked, let text):
          blocks[open] = .task(level: level, checked: checked, text: text + " " + trimmed)
          continue
        default: break
        }
      }
      openItem = nil
      listIndents.removeAll()
      if paragraph.isEmpty, let (alt, source) = Self.image(trimmed) {
        blocks.append(.image(alt: alt, source: source))
        continue
      }
      paragraph.append(trimmed)
    }
    flush()
    if let fence { blocks.append(.code(language: fence.language, text: fence.lines.joined(separator: "\n"))) }
    return blocks
  }

  /// A fence line: its character (` or ~), how many, and what follows them.
  private static func fence(_ trimmed: String) -> (Character, Int, String)? {
    guard let mark = trimmed.first, mark == "`" || mark == "~" else { return nil }
    let length = trimmed.prefix { $0 == mark }.count
    guard length >= 3 else { return nil }
    let rest = trimmed.dropFirst(length).trimmingCharacters(in: .whitespaces)
    // A backtick fence's info string has no backtick: "```a`b" is inline code, not a fence.
    if mark == "`", rest.contains("`") { return nil }
    return (mark, length, rest)
  }

  private static func heading(_ trimmed: String) -> (Int, String)? {
    let hashes = trimmed.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }
    let rest = trimmed.dropFirst(hashes)
    guard rest.isEmpty || rest.hasPrefix(" ") else { return nil }
    var text = rest.trimmingCharacters(in: .whitespaces)
    // A closing run of #s is not part of the heading.
    while text.hasSuffix("#") { text.removeLast() }
    return (hashes, text.trimmingCharacters(in: .whitespaces))
  }

  /// Three or more of one of - * _, nothing else but spaces.
  private static func isRule(_ trimmed: String) -> Bool {
    guard let mark = trimmed.first, mark == "-" || mark == "*" || mark == "_" else { return false }
    var count = 0
    for character in trimmed {
      if character == mark { count += 1 } else if character != " " { return false }
    }
    return count >= 3
  }

  /// A list item: its indent in columns (a tab is four), its marker and its text.
  private static func item(_ line: String) -> (Int, String, String)? {
    var indent = 0
    for character in line {
      if character == " " { indent += 1 } else if character == "\t" { indent += 4 } else { break }
    }
    let rest = line.drop { $0 == " " || $0 == "\t" }
    if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
      return (indent, "\u{2022}", String(rest.dropFirst(2)))
    }
    let digits = rest.prefix { $0.isASCII && $0.isNumber }
    if !digits.isEmpty, digits.count <= 9 {
      let after = rest.dropFirst(digits.count)
      if after.hasPrefix(". ") || after.hasPrefix(") ") {
        return (indent, "\(digits).", String(after.dropFirst(2)))
      }
    }
    return nil
  }

  /// `[ ] rest` or `[x] rest`: a task item's box and its text.
  private static func task(_ text: String) -> (Bool, String)? {
    guard text.count >= 3, text.hasPrefix("[") else { return nil }
    let characters = Array(text.prefix(4))
    guard characters.count >= 3, characters[2] == "]" else { return nil }
    let checked: Bool
    switch characters[1] {
    case " ": checked = false
    case "x", "X": checked = true
    default: return nil
    }
    guard characters.count == 3 || characters[3] == " " else { return nil }
    return (checked, String(text.dropFirst(min(4, text.count))))
  }

  /// A table's delimiter row: `| --- | :---: | ---: |`, each column's alignment.
  private static func delimiterRow(_ line: String) -> [MarkdownTableAlignment]? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.contains("-"), trimmed.contains("|") || trimmed.hasPrefix(":") || trimmed.hasPrefix("-") else { return nil }
    var alignments: [MarkdownTableAlignment] = []
    for cell in Self.cells(trimmed) {
      let leading = cell.hasPrefix(":"), trailing = cell.hasSuffix(":")
      let dashes = cell.dropFirst(leading ? 1 : 0).dropLast(trailing && cell.count > 1 ? 1 : 0)
      guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
      alignments.append(leading && trailing ? .center : trailing ? .trailing : .leading)
    }
    return alignments.isEmpty ? nil : alignments
  }

  /// A row's cells, split on unescaped pipes, without the outer ones, trimmed. `\|` is a pipe in
  /// a cell; a pipe inside a code span splits it, as GitHub's does not; rare in chat replies.
  private static func cells(_ row: String) -> [String] {
    var trimmed = Substring(row.trimmingCharacters(in: .whitespaces))
    if trimmed.hasPrefix("|") { trimmed = trimmed.dropFirst() }
    if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { trimmed = trimmed.dropLast() }
    var cells: [String] = []
    var cell = ""
    var escaped = false
    for character in trimmed {
      if escaped {
        if character != "|" { cell.append("\\") }
        cell.append(character)
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == "|" {
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        cell = ""
      } else {
        cell.append(character)
      }
    }
    if escaped { cell.append("\\") }
    cells.append(cell.trimmingCharacters(in: .whitespaces))
    return cells
  }

  /// A line that is only `![alt](source)`.
  private static func image(_ trimmed: String) -> (String, String)? {
    guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let close = trimmed.range(of: "](") else { return nil }
    let alt = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close.lowerBound]
    let source = trimmed[close.upperBound..<trimmed.index(before: trimmed.endIndex)]
    guard !source.isEmpty, !source.contains(" "), !alt.contains("]") else { return nil }
    return (String(alt), String(source))
  }
}

/// A stretch of inline markdown in one style.
public struct MarkdownSpan: Equatable, Sendable {
  public var text: String
  public var bold = false
  public var italic = false
  public var code = false
  public var strikethrough = false
  public var url: URL? = nil

  public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, strikethrough: Bool = false, url: URL? = nil) {
    self.text = text
    self.bold = bold
    self.italic = italic
    self.code = code
    self.strikethrough = strikethrough
    self.url = url
  }
}

public enum MarkdownInline {
  /// `**bold**`, `*italic*`, `~~struck~~`, `` `code` `` and `[label](url)`. Markup that is not
  /// closed (text that is still streaming in) stays as it was written.
  public static func parse(_ text: String) -> [MarkdownSpan] {
    var spans: [MarkdownSpan] = []
    Self.parse(Array(text), Style(), into: &spans)
    return spans
  }

  private struct Style {
    var bold = false, italic = false, strikethrough = false
    var url: URL? = nil
  }

  private static func find(_ character: Character, from start: Int, in text: [Character]) -> Int? {
    guard start < text.count else { return nil }
    return text[start...].firstIndex(of: character)
  }

  /// Where the next `pair` (two of `character`) starts at or after `start`.
  private static func findPair(_ character: Character, from start: Int, in text: [Character]) -> Int? {
    var end = start
    while end + 1 < text.count {
      if text[end] == character, text[end + 1] == character { return end }
      end += 1
    }
    return nil
  }

  private static func parse(_ text: [Character], _ style: Style, into spans: inout [MarkdownSpan]) {
    var literal = ""
    func flush() {
      guard !literal.isEmpty else { return }
      spans.append(MarkdownSpan(text: literal, bold: style.bold, italic: style.italic, strikethrough: style.strikethrough, url: style.url))
      literal = ""
    }
    var index = 0
    while index < text.count {
      let character = text[index]
      if character == "`", let end = Self.find("`", from: index + 1, in: text), end > index + 1 {
        flush()
        spans.append(MarkdownSpan(
          text: String(text[(index + 1)..<end]), bold: style.bold, italic: style.italic, code: true,
          strikethrough: style.strikethrough, url: style.url))
        index = end + 1
        continue
      }
      if character == "~", index + 1 < text.count, text[index + 1] == "~",
         let closing = Self.findPair("~", from: index + 2, in: text), closing > index + 2 {
        flush()
        var inner = style
        inner.strikethrough = true
        Self.parse(Array(text[(index + 2)..<closing]), inner, into: &spans)
        index = closing + 2
        continue
      }
      if character == "*", index + 1 < text.count, text[index + 1] == "*" {
        if let closing = Self.findPair("*", from: index + 2, in: text), closing > index + 2 {
          flush()
          var inner = style
          inner.bold = true
          Self.parse(Array(text[(index + 2)..<closing]), inner, into: &spans)
          index = closing + 2
          continue
        }
      } else if character == "*" {
        var end = index + 1
        var closing: Int? = nil
        while end < text.count {
          if text[end] == "*", end + 1 >= text.count || text[end + 1] != "*" { closing = end; break }
          end += 1
        }
        if let closing, closing > index + 1 {
          flush()
          var inner = style
          inner.italic = true
          Self.parse(Array(text[(index + 1)..<closing]), inner, into: &spans)
          index = closing + 1
          continue
        }
      }
      if character == "[", style.url == nil, let close = Self.find("]", from: index + 1, in: text), close > index + 1,
         close + 1 < text.count, text[close + 1] == "(", let end = Self.find(")", from: close + 2, in: text),
         let link = URL(string: String(text[(close + 2)..<end])), end > close + 2 {
        flush()
        var inner = style
        inner.url = link
        Self.parse(Array(text[(index + 1)..<close]), inner, into: &spans)
        index = end + 1
        continue
      }
      literal.append(character)
      index += 1
    }
    flush()
  }
}
