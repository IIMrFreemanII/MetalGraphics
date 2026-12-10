import Foundation
import MetalGraphicsAutomationProtocol

/// What a reference names. The raw value is the URI's host. The module knows every app's kinds,
/// so a URI parses the same in any app and in a terminal; how a kind looks (hue, letter) is the
/// UI's (`MetalGraphicsAgentUI`).
public enum AgentReferenceKind: String, Codable, CaseIterable, Sendable {
  // The module's own: images the user attached, turns, tool calls, checks and app events.
  case image, turn, tool, check, event
  // Renderer.
  case object, light, viewport, view, shader, render
  // Storybook.
  case component, story, canvas, arg, golden, parity, source, board

  /// The group title in the @ popup.
  public var groupTitle: String {
    switch self {
    case .object: "Objects"
    case .light: "Lights"
    case .viewport, .view: "Views"
    case .shader: "Shaders"
    case .image: "Images"
    case .render: "Renders"
    case .turn: "Turns"
    case .tool: "Tool results"
    case .check: "Checks"
    case .event: "Events"
    case .component: "Components"
    case .story: "Stories"
    case .canvas: "Canvas"
    case .arg: "Args"
    case .golden: "Goldens"
    case .parity: "Parity"
    case .source: "Source"
    case .board: "Boards"
    }
  }

  public var letter: String {
    switch self {
    case .object: "O"
    case .light: "L"
    case .viewport, .view: "V"
    case .shader: "M"
    case .image: "I"
    case .render: "R"
    case .turn: "#"
    case .tool: "T"
    case .check: "✓"
    case .event: "E"
    case .component: "C"
    case .story: "S"
    case .canvas: "N"
    case .arg: "A"
    case .golden: "G"
    case .parity: "P"
    case .source: "F"
    case .board: "B"
    }
  }

  /// Kinds whose id is a path of several segments (`story/<Component>/<Story>`).
  var segments: ClosedRange<Int>? {
    switch self {
    case .story, .board: 2...2
    case .arg, .golden: 3...3
    case .canvas: 2...40
    case .source: 1...40
    default: nil
    }
  }
}

/// One item in an app, named by a stable ID.
///
/// Module: `mg://image/<id>`, `mg://turn/<n>`, `mg://tool/<turn>/<callID>`, `mg://check/<turn>/<n>`,
/// `mg://event/<n>`. Renderer: `mg://object/<uuid>`, `mg://light/<uuid>`, `mg://viewport/<id>`,
/// `mg://view/<turn>/<n>`, `mg://shader/Scene.metal#L40-L80`, `mg://shader/Scene.metal/error/<n>`,
/// `mg://render/<turn>/<n>`. Storybook: `mg://component/<Name>`, `mg://story/<Component>/<Story>`,
/// `mg://canvas/<Component>/<Story>/<path…>`, `mg://arg/<Component>/<Story>/<name>`,
/// `mg://golden/<Component>/<Story>/<light|dark>`, `mg://parity/<Component>`,
/// `mg://source/<path>#L40-L80`, `mg://board/<canvas>/<board>`. Turns are numbered from 1 within a chat.
public struct AgentReference: Hashable, Sendable {
  public static let scheme = "mg"

  public let kind: AgentReferenceKind
  /// object/light: the UUID; viewport: its ID; shader: the file name; image: the attachment ID;
  /// tool: the call ID; component, parity: the name; path kinds: the segments joined by "/".
  /// Empty for view, render, turn, check and event.
  public let id: String
  /// view, render, turn, tool, check: the turn number.
  public let turn: Int?
  /// view, render, check: the number within the turn; shader: the compile error's number; event: its number.
  public let index: Int?
  /// shader, source: the line range (1-based, inclusive).
  public let lines: ClosedRange<Int>?
  /// The app the item is in, as `?app=<name>` after the path; nil is the chat's own app.
  public let app: String?

  private init(kind: AgentReferenceKind, id: String = "", turn: Int? = nil, index: Int? = nil, lines: ClosedRange<Int>? = nil,
               app: String? = nil) {
    self.app = app
    self.kind = kind
    self.id = id
    self.turn = turn
    self.index = index
    self.lines = lines
  }

  public static func object(_ id: UUID) -> Self { Self(kind: .object, id: id.uuidString) }
  public static func light(_ id: UUID) -> Self { Self(kind: .light, id: id.uuidString) }
  public static func viewport(_ id: String) -> Self { Self(kind: .viewport, id: id) }
  public static func view(turn: Int, index: Int) -> Self { Self(kind: .view, turn: turn, index: index) }
  public static func shader(_ file: String, lines: ClosedRange<Int>? = nil) -> Self { Self(kind: .shader, id: file, lines: lines) }
  public static func shaderError(_ file: String, index: Int) -> Self { Self(kind: .shader, id: file, index: index) }
  public static func image(_ id: String) -> Self { Self(kind: .image, id: id) }
  public static func render(turn: Int, index: Int) -> Self { Self(kind: .render, turn: turn, index: index) }
  public static func turn(_ number: Int) -> Self { Self(kind: .turn, turn: number) }
  public static func tool(turn: Int, callID: String) -> Self { Self(kind: .tool, id: callID, turn: turn) }
  public static func check(turn: Int, index: Int) -> Self { Self(kind: .check, turn: turn, index: index) }
  public static func event(_ number: Int) -> Self { Self(kind: .event, index: number) }
  public static func component(_ name: String) -> Self { Self(kind: .component, id: name) }
  public static func story(_ component: String, _ story: String) -> Self { Self(kind: .story, id: component + "/" + story) }
  /// A node of a story's canvas by its path in the story's tree (child indices, or labels).
  public static func canvas(_ component: String, _ story: String, path: [String]) -> Self {
    Self(kind: .canvas, id: ([component, story] + path).joined(separator: "/"))
  }
  public static func arg(_ component: String, _ story: String, _ name: String) -> Self {
    Self(kind: .arg, id: [component, story, name].joined(separator: "/"))
  }
  public static func golden(_ component: String, _ story: String, dark: Bool) -> Self {
    Self(kind: .golden, id: [component, story, dark ? "dark" : "light"].joined(separator: "/"))
  }
  public static func parity(_ component: String) -> Self { Self(kind: .parity, id: component) }
  /// A file of the package by its path from the root, optionally a line range.
  public static func source(_ path: String, lines: ClosedRange<Int>? = nil) -> Self { Self(kind: .source, id: path, lines: lines) }
  public static func board(canvas: String, board: String) -> Self { Self(kind: .board, id: canvas + "/" + board) }

  /// A copy that names `app` (nil: the chat's own app).
  public func withApp(_ app: String?) -> AgentReference {
    Self(kind: kind, id: id, turn: turn, index: index, lines: lines, app: app)
  }

  public var uuid: UUID? { UUID(uuidString: id) }
  public var isShaderError: Bool { kind == .shader && index != nil }
  /// The id's segments, for path kinds (`story`: component and story).
  public var segments: [String] { id.split(separator: "/", omittingEmptySubsequences: false).map(String.init) }

  public var uri: String {
    guard let app else { return bareURI }
    let query = "?app=" + Self.escapeQuery(app)
    let bare = bareURI
    guard let hash = bare.firstIndex(of: "#") else { return bare + query }
    return String(bare[..<hash]) + query + String(bare[hash...])
  }

  private var bareURI: String {
    let base = "\(Self.scheme)://\(kind.rawValue)/"
    switch kind {
    case .object, .light, .image, .viewport, .component, .parity: return base + Self.escape(id)
    case .view, .render, .check: return base + "\(turn ?? 0)/\(index ?? 0)"
    case .turn: return base + "\(turn ?? 0)"
    case .event: return base + "\(index ?? 0)"
    case .tool: return base + "\(turn ?? 0)/" + Self.escape(id)
    case .story, .canvas, .arg, .golden, .board: return base + segments.map(Self.escape).joined(separator: "/")
    case .source: return base + segments.map(Self.escape).joined(separator: "/") + Self.fragment(lines)
    case .shader:
      if let index { return base + Self.escape(id) + "/error/\(index)" }
      return base + Self.escape(id) + Self.fragment(lines)
    }
  }

  public var url: URL? { URL(string: uri) }

  public static func parse(_ string: String) -> AgentReference? {
    guard let url = URL(string: string) else { return nil }
    return parse(url)
  }

  public static func parse(_ url: URL) -> AgentReference? {
    guard let bare = parseBare(url) else { return nil }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    guard let app = items?.first(where: { $0.name == "app" })?.value, !app.isEmpty else { return bare }
    return bare.withApp(app)
  }

  private static func parseBare(_ url: URL) -> AgentReference? {
    guard url.scheme == scheme, let host = url.host, let kind = AgentReferenceKind(rawValue: host) else { return nil }
    let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map { $0.removingPercentEncoding ?? String($0) }
    func number(_ text: String) -> Int? { Int(text).flatMap { $0 > 0 && $0 < 1_000_000 ? $0 : nil } }
    func plain(_ text: String) -> Bool { !text.isEmpty && text.count <= 128 && text != "." && text != ".." }
    if let range = kind.segments {
      guard range.contains(parts.count), parts.allSatisfy(plain) else { return nil }
      if kind == .golden, !["light", "dark"].contains(parts[2]) { return nil }
      if kind == .source {
        guard !parts[0].hasPrefix(".") || parts[0] == ".claude" else { return nil }
        guard let fragment = url.fragment, !fragment.isEmpty else { return Self(kind: .source, id: parts.joined(separator: "/")) }
        guard let lines = lineRange(fragment) else { return nil }
        return Self(kind: .source, id: parts.joined(separator: "/"), lines: lines)
      }
      return Self(kind: kind, id: parts.joined(separator: "/"))
    }
    switch kind {
    case .object, .light:
      guard parts.count == 1, let id = UUID(uuidString: parts[0]) else { return nil }
      return Self(kind: kind, id: id.uuidString)
    case .viewport, .image, .component, .parity:
      guard parts.count == 1, plain(parts[0]) else { return nil }
      return Self(kind: kind, id: parts[0])
    case .view, .render, .check:
      guard parts.count == 2, let turn = number(parts[0]), let index = number(parts[1]) else { return nil }
      return Self(kind: kind, turn: turn, index: index)
    case .turn:
      guard parts.count == 1, let turn = number(parts[0]) else { return nil }
      return Self(kind: .turn, turn: turn)
    case .event:
      guard parts.count == 1, let index = number(parts[0]) else { return nil }
      return Self(kind: .event, index: index)
    case .tool:
      guard parts.count == 2, let turn = number(parts[0]), plain(parts[1]) else { return nil }
      return Self(kind: .tool, id: parts[1], turn: turn)
    case .shader:
      guard let file = parts.first, isShaderName(file) else { return nil }
      if parts.count == 3, parts[1] == "error", let index = number(parts[2]) {
        return Self(kind: .shader, id: file, index: index)
      }
      guard parts.count == 1 else { return nil }
      guard let fragment = url.fragment, !fragment.isEmpty else { return Self(kind: .shader, id: file) }
      guard let lines = lineRange(fragment) else { return nil }
      return Self(kind: .shader, id: file, lines: lines)
    default:
      return nil
    }
  }

  /// A Metal source file name the Renderer's agent may read and edit.
  public static func isShaderName(_ name: String) -> Bool {
    name.hasSuffix(".metal") && !name.contains("/") && !name.contains("..") && !name.hasPrefix(".") && name.count <= 64
  }

  private static func fragment(_ lines: ClosedRange<Int>?) -> String {
    guard let lines else { return "" }
    return lines.count == 1 ? "#L\(lines.lowerBound)" : "#L\(lines.lowerBound)-L\(lines.upperBound)"
  }

  /// `L40`, `L40-L80` or `L40-80`.
  private static func lineRange(_ fragment: String) -> ClosedRange<Int>? {
    let pieces = fragment.split(separator: "-").map { $0.hasPrefix("L") ? $0.dropFirst() : $0[...] }
    guard (1...2).contains(pieces.count), let start = Int(pieces[0]), start > 0 else { return nil }
    let end = pieces.count == 2 ? Int(pieces[1]) : start
    guard let end, end >= start, end - start < 100_000 else { return nil }
    return start...end
  }

  private static func escapeQuery(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#?/"))) ?? text
  }

  private static func escape(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/#?"))) ?? text
  }

  /// Every `[label](mg://…)` in markdown, in order.
  public static func links(in markdown: String) -> [(label: String, reference: AgentReference)] {
    var result: [(String, AgentReference)] = []
    var index = markdown.startIndex
    while let open = markdown[index...].firstIndex(of: "[") {
      guard let close = markdown[open...].firstIndex(of: "]"),
            markdown.index(after: close) < markdown.endIndex,
            markdown[markdown.index(after: close)] == "(",
            let end = markdown[close...].firstIndex(of: ")") else {
        index = markdown.index(after: open)
        continue
      }
      let label = String(markdown[markdown.index(after: open)..<close])
      let target = String(markdown[markdown.index(close, offsetBy: 2)..<end])
      if let reference = parse(target) { result.append((label, reference)) }
      index = markdown.index(after: end)
    }
    return result
  }
}

extension AgentReference: Codable {
  public init(from decoder: Decoder) throws {
    let text = try decoder.singleValueContainer().decode(String.self)
    guard let reference = Self.parse(text) else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an mg:// reference: \(text)"))
    }
    self = reference
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(uri)
  }
}

extension AgentReference: CustomStringConvertible {
  public var description: String { uri }
}
