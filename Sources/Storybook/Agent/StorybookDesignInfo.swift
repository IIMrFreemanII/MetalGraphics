import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import simd

/// What the agent reads about the design: the web mirror's entry for a component
/// (`DesignSystemWeb/meta.mjs`), the boards that mention it, and the theme's tokens.
enum StorybookDesignInfo {
  // MARK: - meta.mjs

  struct MetaEntry {
    var name: String
    var group: String
    var swift: String
    var summary: String
    var props: [[String]]
    var jsx: String
  }

  /// The entry named `name`, read from the file's text: each component is an object literal that
  /// starts at `name: "<Name>"` and ends at the next `name:` at the same indent.
  static func metaEntry(_ name: String, in text: String) -> MetaEntry? {
    let marker = "name: \"\(name)\""
    guard let start = text.range(of: marker) else { return nil }
    let rest = text[start.lowerBound...]
    var end = rest.endIndex
    if let next = rest.range(of: "\n    name: \"", range: rest.index(rest.startIndex, offsetBy: marker.count)..<rest.endIndex) ??
        rest.range(of: "\n  },", range: rest.index(rest.startIndex, offsetBy: marker.count)..<rest.endIndex) {
      end = next.lowerBound
    }
    let body = String(rest[..<end])
    func field(_ key: String) -> String {
      guard let range = body.range(of: "\n    \(key): ") ?? body.range(of: "\(key): ") else { return "" }
      let tail = body[range.upperBound...]
      guard let literal = firstLiteral(in: tail) else { return "" }
      return literal.0
    }
    var props: [[String]] = []
    if let range = body.range(of: "props: [") {
      var depth = 1
      var index = range.upperBound
      var block = ""
      var inString: Character?
      while index < body.endIndex, depth > 0 {
        let c = body[index]
        if let quote = inString {
          if c == "\\" { block.append(c); index = body.index(after: index); if index < body.endIndex { block.append(body[index]) } }
          else { block.append(c); if c == quote { inString = nil } }
        } else {
          if c == "\"" || c == "`" { inString = c }
          if c == "[" { depth += 1 }
          if c == "]" { depth -= 1 }
          if depth > 0 { block.append(c) }
        }
        index = body.index(after: index)
      }
      var rowText = Substring(block)
      while let open = rowText.firstIndex(of: "[") {
        var cursor = rowText.index(after: open)
        var strings: [String] = []
        while cursor < rowText.endIndex {
          while cursor < rowText.endIndex, rowText[cursor] != "\"", rowText[cursor] != "`", rowText[cursor] != "]" { cursor = rowText.index(after: cursor) }
          guard cursor < rowText.endIndex, rowText[cursor] != "]" else { break }
          guard let literal = firstLiteral(in: rowText[cursor...]) else { break }
          strings.append(literal.0)
          cursor = literal.1
        }
        props.append(strings)
        guard cursor < rowText.endIndex else { break }
        rowText = rowText[rowText.index(after: cursor)...]
      }
    }
    return MetaEntry(name: name, group: field("group"), swift: field("swift"), summary: field("summary"), props: props, jsx: field("jsx"))
  }

  /// The first string literal in `text` ("…", `…` or '…'), decoded, and where it ended.
  static func firstLiteral(in text: Substring) -> (String, Substring.Index)? {
    guard let open = text.firstIndex(where: { $0 == "\"" || $0 == "`" || $0 == "'" }) else { return nil }
    let quote = text[open]
    var index = text.index(after: open)
    var raw = ""
    while index < text.endIndex {
      let c = text[index]
      if c == "\\" {
        let next = text.index(after: index)
        guard next < text.endIndex else { return nil }
        switch text[next] {
        case "n": raw.append("\n")
        case "t": raw.append("\t")
        default: raw.append(text[next])
        }
        index = text.index(after: next)
        continue
      }
      if c == quote { return (raw, text.index(after: index)) }
      raw.append(c)
      index = text.index(after: index)
    }
    return nil
  }

  /// A board's section headings (its `<h2>`s, once each, in order): what `board_capture`'s
  /// `section` takes.
  static func sections(of html: String) -> [String] {
    var found: [String] = []
    var rest = Substring(html)
    while let open = rest.range(of: "<h2") {
      guard let start = rest[open.upperBound...].firstIndex(of: ">"), let close = rest[start...].range(of: "</h2>") else { break }
      let raw = rest[rest.index(after: start)..<close.lowerBound]
      let text = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty, !found.contains(text) { found.append(text) }
      rest = rest[close.upperBound...]
    }
    return found
  }

  /// `design_reference`: the component's meta entry and the boards that mention it.
  static func reference(component name: String, web: String?, root: URL?) -> AutomationValue {
    guard let root else {
      return ["component": .string(name), "available": false,
              "note": "The package sources are not available in this build, so the design reference cannot be read."]
    }
    let metaURL = root.appendingPathComponent("DesignSystemWeb/meta.mjs")
    let text = (try? String(contentsOf: metaURL, encoding: .utf8)) ?? ""
    let webName = web ?? name
    let entry = metaEntry(webName, in: text)
    var result: [String: AutomationValue] = ["component": .string(name), "webName": .string(webName)]
    if let entry {
      result["entry"] = ["name": .string(entry.name), "group": .string(entry.group), "swift": .string(entry.swift),
                         "summary": .string(entry.summary),
                         "props": .array(entry.props.map { .array($0.map { .string($0) }) }),
                         "jsx": .string(entry.jsx)]
      result["source"] = .string("DesignSystemWeb/meta.mjs")
    } else {
      result["entry"] = .null
      result["note"] = .string("DesignSystemWeb/meta.mjs has no entry named \(webName).")
    }
    let boardsDirectory = root.appendingPathComponent("DesignSystemWeb/boards", isDirectory: true)
    var boards: [AutomationValue] = []
    for file in ((try? FileManager.default.contentsOfDirectory(atPath: boardsDirectory.path)) ?? []).sorted() where file.hasSuffix(".html") {
      guard let html = try? String(contentsOf: boardsDirectory.appendingPathComponent(file), encoding: .utf8) else { continue }
      let boardName = (file as NSString).deletingPathExtension
      if html.contains(webName) || html.contains(name) || boardName == name + "Board" || boardName == webName + "Board" {
        boards.append(["name": .string((file as NSString).deletingPathExtension), "path": .string("DesignSystemWeb/boards/" + file),
                       "sections": .array(Self.sections(of: html).map(AutomationValue.string))])
      }
    }
    result["boards"] = .array(boards)
    return .object(result)
  }

  // MARK: - Theme

  static func hex(_ color: float4) -> String {
    func byte(_ v: Float) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    let a = byte(color.w)
    let rgb = String(format: "#%02X%02X%02X", byte(color.x), byte(color.y), byte(color.z))
    return a == 255 ? rgb : rgb + String(format: "%02X", a)
  }

  /// `theme_tokens`: the names a component must draw with, and what each is in light and dark.
  static func themeTokens() -> AutomationValue {
    let light = Theme.light, dark = Theme.dark
    var colors: [String: AutomationValue] = [:]
    for role in ThemeColor.allCases {
      colors["\(role)"] = ["light": .string(hex(light.colors[role])), "dark": .string(hex(dark.colors[role]))]
    }
    var hues: [String: AutomationValue] = [:]
    for hue in ThemeHue.allCases {
      hues["\(hue)"] = ["light": .string(hex(light.palette[hue])), "dark": .string(hex(dark.palette[hue]))]
    }
    func fields(_ value: Any) -> AutomationValue {
      var object: [String: AutomationValue] = [:]
      for child in Mirror(reflecting: value).children {
        guard let label = child.label else { continue }
        if let number = child.value as? Float { object[label] = .number(Double(number)) }
        else if let font = child.value as? TextFont { object[label] = .string(String(describing: font)) }
      }
      return .object(object)
    }
    return [
      "colors": .object(colors),
      "hues": .object(hues),
      "glass": .array(ThemeMaterial.allCases.map { .string(".glass(.\($0))") }),
      "radii": fields(light.radii),
      "spacing": fields(light.spacing),
      "type": fields(light.typography),
      "chart": ["series": .array(light.chart.series.map { .string(hex($0)) }),
                "usage": "`.chart(i)` for series i, `.chartRamp(.sequential | .diverging, t)` for values on a scale"],
      "usage": "Never write a colour out: `.foregroundColor(.secondaryLabel)`, `.background(.selection, in: …)`, `float4.hue(.teal)`. Type: `.font(.system(size:))` draws JetBrains Mono. Radii and spacing from the theme.",
    ]
  }
}
