import Foundation
import MetalGraphicsLib

/// What a reference names. The raw value is the URI's host.
enum AgentReferenceKind: String, Codable, CaseIterable, Sendable {
  case object, light, viewport, view, shader, image, render, turn, tool

  /// The group title in the @ popup.
  var groupTitle: String {
    switch self {
    case .object: "Objects"
    case .light: "Lights"
    case .viewport, .view: "Views"
    case .shader: "Shaders"
    case .image: "Images"
    case .render: "Renders"
    case .turn: "Turns"
    case .tool: "Tool results"
    }
  }

  var hue: ThemeHue {
    switch self {
    case .object: .blue
    case .light: .yellow
    case .viewport, .view: .teal
    case .shader: .purple
    case .image: .pink
    case .render: .indigo
    case .turn: .gray
    case .tool: .orange
    }
  }

  var letter: String {
    switch self {
    case .object: "O"
    case .light: "L"
    case .viewport, .view: "V"
    case .shader: "M"
    case .image: "I"
    case .render: "R"
    case .turn: "#"
    case .tool: "T"
    }
  }
}

/// One item in the app, named by a stable ID: `mg://object/<uuid>`, `mg://light/<uuid>`,
/// `mg://viewport/<id>`, `mg://view/<turn>/<n>`, `mg://shader/Scene.metal#L40-L80`,
/// `mg://shader/Scene.metal/error/<n>`, `mg://image/<id>`, `mg://render/<turn>/<n>`,
/// `mg://turn/<n>`, `mg://tool/<turn>/<callID>`. Turns are numbered from 1 within a chat.
struct AgentReference: Hashable, Sendable {
  static let scheme = "mg"

  let kind: AgentReferenceKind
  /// object/light: the UUID; viewport: its ID; shader: the file name; image: the attachment ID;
  /// tool: the call ID. Empty for view, render and turn.
  let id: String
  /// view, render, turn, tool: the turn number.
  let turn: Int?
  /// view, render: the number within the turn; shader: the compile error's number.
  let index: Int?
  /// shader: the line range (1-based, inclusive).
  let lines: ClosedRange<Int>?

  private init(kind: AgentReferenceKind, id: String = "", turn: Int? = nil, index: Int? = nil, lines: ClosedRange<Int>? = nil) {
    self.kind = kind
    self.id = id
    self.turn = turn
    self.index = index
    self.lines = lines
  }

  static func object(_ id: UUID) -> Self { Self(kind: .object, id: id.uuidString) }
  static func light(_ id: UUID) -> Self { Self(kind: .light, id: id.uuidString) }
  static func viewport(_ id: String) -> Self { Self(kind: .viewport, id: id) }
  static func view(turn: Int, index: Int) -> Self { Self(kind: .view, turn: turn, index: index) }
  static func shader(_ file: String, lines: ClosedRange<Int>? = nil) -> Self { Self(kind: .shader, id: file, lines: lines) }
  static func shaderError(_ file: String, index: Int) -> Self { Self(kind: .shader, id: file, index: index) }
  static func image(_ id: String) -> Self { Self(kind: .image, id: id) }
  static func render(turn: Int, index: Int) -> Self { Self(kind: .render, turn: turn, index: index) }
  static func turn(_ number: Int) -> Self { Self(kind: .turn, turn: number) }
  static func tool(turn: Int, callID: String) -> Self { Self(kind: .tool, id: callID, turn: turn) }

  var uuid: UUID? { UUID(uuidString: id) }
  var isShaderError: Bool { kind == .shader && index != nil }

  var uri: String {
    let base = "\(Self.scheme)://\(kind.rawValue)/"
    switch kind {
    case .object, .light, .image: return base + Self.escape(id)
    case .viewport: return base + Self.escape(id)
    case .view, .render: return base + "\(turn ?? 0)/\(index ?? 0)"
    case .turn: return base + "\(turn ?? 0)"
    case .tool: return base + "\(turn ?? 0)/" + Self.escape(id)
    case .shader:
      if let index { return base + Self.escape(id) + "/error/\(index)" }
      guard let lines else { return base + Self.escape(id) }
      return base + Self.escape(id) + (lines.count == 1 ? "#L\(lines.lowerBound)" : "#L\(lines.lowerBound)-L\(lines.upperBound)")
    }
  }

  var url: URL? { URL(string: uri) }

  static func parse(_ string: String) -> AgentReference? {
    guard let url = URL(string: string) else { return nil }
    return parse(url)
  }

  static func parse(_ url: URL) -> AgentReference? {
    guard url.scheme == scheme, let host = url.host, let kind = AgentReferenceKind(rawValue: host) else { return nil }
    let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map { $0.removingPercentEncoding ?? String($0) }
    func number(_ text: String) -> Int? { Int(text).flatMap { $0 > 0 && $0 < 1_000_000 ? $0 : nil } }
    switch kind {
    case .object, .light:
      guard parts.count == 1, let id = UUID(uuidString: parts[0]) else { return nil }
      return Self(kind: kind, id: id.uuidString)
    case .viewport, .image:
      guard parts.count == 1, !parts[0].isEmpty, parts[0].count <= 128 else { return nil }
      return Self(kind: kind, id: parts[0])
    case .view, .render:
      guard parts.count == 2, let turn = number(parts[0]), let index = number(parts[1]) else { return nil }
      return Self(kind: kind, turn: turn, index: index)
    case .turn:
      guard parts.count == 1, let turn = number(parts[0]) else { return nil }
      return Self(kind: .turn, turn: turn)
    case .tool:
      guard parts.count == 2, let turn = number(parts[0]), !parts[1].isEmpty, parts[1].count <= 128 else { return nil }
      return Self(kind: .tool, id: parts[1], turn: turn)
    case .shader:
      guard let file = parts.first, AgentShaderFiles.isAllowedName(file) else { return nil }
      if parts.count == 3, parts[1] == "error", let index = number(parts[2]) {
        return Self(kind: .shader, id: file, index: index)
      }
      guard parts.count == 1 else { return nil }
      guard let fragment = url.fragment, !fragment.isEmpty else { return Self(kind: .shader, id: file) }
      guard let lines = lineRange(fragment) else { return nil }
      return Self(kind: .shader, id: file, lines: lines)
    }
  }

  /// `L40`, `L40-L80` or `L40-80`.
  private static func lineRange(_ fragment: String) -> ClosedRange<Int>? {
    let pieces = fragment.split(separator: "-").map { $0.hasPrefix("L") ? $0.dropFirst() : $0[...] }
    guard (1...2).contains(pieces.count), let start = Int(pieces[0]), start > 0 else { return nil }
    let end = pieces.count == 2 ? Int(pieces[1]) : start
    guard let end, end >= start, end - start < 100_000 else { return nil }
    return start...end
  }

  private static func escape(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/#?"))) ?? text
  }

  /// Every `[label](mg://…)` in markdown, in order.
  static func links(in markdown: String) -> [(label: String, reference: AgentReference)] {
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
  init(from decoder: Decoder) throws {
    let text = try decoder.singleValueContainer().decode(String.self)
    guard let reference = Self.parse(text) else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an mg:// reference: \(text)"))
    }
    self = reference
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(uri)
  }
}

/// The shader sources the agent may read and edit: the renderer's `.metal` files only.
enum AgentShaderFiles {
  static func isAllowedName(_ name: String) -> Bool {
    name.hasSuffix(".metal") && !name.contains("/") && !name.contains("..") && !name.hasPrefix(".")
      && name.count <= 64
  }

  /// `Sources/MetalGraphicsRendering/Shaders` in the source tree, in Debug builds that have it.
  static var directory: URL? {
    #if DEBUG
    if let root = ProcessInfo.processInfo.environment["METALGRAPHICS_SOURCE_ROOT"], !root.isEmpty {
      let url = URL(fileURLWithPath: root).appendingPathComponent("Sources/MetalGraphicsRendering/Shaders", isDirectory: true)
      return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    // This file is Sources/Renderer/Agent/AgentReference.swift.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let url = root.appendingPathComponent("Sources/MetalGraphicsRendering/Shaders", isDirectory: true)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
    #else
    return nil
    #endif
  }

  static func url(_ name: String) -> URL? {
    guard isAllowedName(name), let directory else { return nil }
    return directory.appendingPathComponent(name)
  }

  static var names: [String] {
    guard let directory,
          let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
    return files.filter(isAllowedName).sorted()
  }
}
