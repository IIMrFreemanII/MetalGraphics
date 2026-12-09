import Foundation

/// One block of a markdown source: what `MarkdownText` makes an element of, and compares to keep
/// the elements of blocks that did not change while text streams in.
public enum MarkdownBlock: Equatable, Sendable {
  case paragraph(String)
  case heading(level: Int, text: String)
  case item(level: Int, marker: String, text: String)
  case code(String)
  case quote(String)

  /// Splits `markdown` into blocks. Never fails: what is not understood is a paragraph.
  public static func parse(_ markdown: String) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []
    var quote: [String] = []
    var code: [String]? = nil
    var openItem: Int? = nil

    func flush() {
      if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
      if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: " "))) }
      paragraph.removeAll()
      quote.removeAll()
    }

    for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : String(rawLine)
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if code != nil {
        if trimmed.hasPrefix("```") {
          blocks.append(.code(code!.joined(separator: "\n")))
          code = nil
        } else {
          code!.append(line)
        }
        continue
      }
      if trimmed.hasPrefix("```") {
        flush()
        openItem = nil
        code = []
        continue
      }
      if trimmed.isEmpty {
        flush()
        openItem = nil
        continue
      }
      if let (level, text) = Self.heading(line) {
        flush()
        openItem = nil
        blocks.append(.heading(level: level, text: text))
        continue
      }
      if let (level, marker, text) = Self.item(line) {
        flush()
        blocks.append(.item(level: level, marker: marker, text: text))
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
      if let index = openItem, paragraph.isEmpty, line.hasPrefix("  "), case .item(let level, let marker, let text) = blocks[index] {
        blocks[index] = .item(level: level, marker: marker, text: text + " " + trimmed)
        continue
      }
      openItem = nil
      paragraph.append(trimmed)
    }
    flush()
    if let code { blocks.append(.code(code.joined(separator: "\n"))) }
    return blocks
  }

  private static func heading(_ line: String) -> (Int, String)? {
    for level in 1...3 where line.hasPrefix(String(repeating: "#", count: level) + " ") {
      return (level, String(line.dropFirst(level + 1)).trimmingCharacters(in: .whitespaces))
    }
    return nil
  }

  private static func item(_ line: String) -> (Int, String, String)? {
    let indent = line.prefix { $0 == " " }.count
    let rest = line.dropFirst(indent)
    let level = indent >= 2 ? 1 : 0
    if rest.hasPrefix("- ") || rest.hasPrefix("* ") {
      return (level, "\u{2022}", String(rest.dropFirst(2)))
    }
    let digits = rest.prefix { $0.isASCII && $0.isNumber }
    if !digits.isEmpty, rest.dropFirst(digits.count).hasPrefix(". ") {
      return (level, "\(digits).", String(rest.dropFirst(digits.count + 2)))
    }
    return nil
  }
}

/// A stretch of inline markdown in one style.
public struct MarkdownSpan: Equatable, Sendable {
  public var text: String
  public var bold = false
  public var italic = false
  public var code = false
  public var url: URL? = nil

  public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, url: URL? = nil) {
    self.text = text
    self.bold = bold
    self.italic = italic
    self.code = code
    self.url = url
  }
}

public enum MarkdownInline {
  /// `**bold**`, `*italic*`, `` `code` `` and `[label](url)`. Markup that is not closed (text
  /// that is still streaming in) stays as it was written.
  public static func parse(_ text: String) -> [MarkdownSpan] {
    var spans: [MarkdownSpan] = []
    Self.parse(Array(text), bold: false, italic: false, url: nil, into: &spans)
    return spans
  }

  private static func find(_ character: Character, from start: Int, in text: [Character]) -> Int? {
    guard start < text.count else { return nil }
    return text[start...].firstIndex(of: character)
  }

  private static func parse(_ text: [Character], bold: Bool, italic: Bool, url: URL?, into spans: inout [MarkdownSpan]) {
    var literal = ""
    func flush() {
      guard !literal.isEmpty else { return }
      spans.append(MarkdownSpan(text: literal, bold: bold, italic: italic, url: url))
      literal = ""
    }
    var index = 0
    while index < text.count {
      let character = text[index]
      if character == "`", let end = Self.find("`", from: index + 1, in: text), end > index + 1 {
        flush()
        spans.append(MarkdownSpan(text: String(text[(index + 1)..<end]), bold: bold, italic: italic, code: true, url: url))
        index = end + 1
        continue
      }
      if character == "*", index + 1 < text.count, text[index + 1] == "*" {
        var end = index + 2
        var closing: Int? = nil
        while end + 1 < text.count {
          if text[end] == "*", text[end + 1] == "*" { closing = end; break }
          end += 1
        }
        if let closing, closing > index + 2 {
          flush()
          Self.parse(Array(text[(index + 2)..<closing]), bold: true, italic: italic, url: url, into: &spans)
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
          Self.parse(Array(text[(index + 1)..<closing]), bold: bold, italic: true, url: url, into: &spans)
          index = closing + 1
          continue
        }
      }
      if character == "[", url == nil, let close = Self.find("]", from: index + 1, in: text), close > index + 1,
         close + 1 < text.count, text[close + 1] == "(", let end = Self.find(")", from: close + 2, in: text),
         let link = URL(string: String(text[(close + 2)..<end])), end > close + 2 {
        flush()
        Self.parse(Array(text[(index + 1)..<close]), bold: bold, italic: italic, url: link, into: &spans)
        index = end + 1
        continue
      }
      literal.append(character)
      index += 1
    }
    flush()
  }
}
