import Foundation
import MetalGraphicsAutomationProtocol

/// Which of Claude Code's built-in tools an app allows, and the rules for approving them.
public struct AgentBuiltInRules: Sendable, Equatable {
  /// Folders (relative to the project root) Edit and Write may change.
  public var writeFolders: [String]
  /// Regular expressions (whole command) Auto runs without asking.
  public var autoCommands: [String]
  /// Regular expressions of read-only commands Plan mode and inline edits may run.
  public var readOnlyCommands: [String]
  /// Regular expressions of commands that ask in every mode (long or costly runs).
  public var alwaysAskCommands: [String]

  public init(writeFolders: [String] = [], autoCommands: [String] = [], readOnlyCommands: [String] = [],
              alwaysAskCommands: [String] = []) {
    self.writeFolders = writeFolders
    self.autoCommands = autoCommands
    self.readOnlyCommands = readOnlyCommands
    self.alwaysAskCommands = alwaysAskCommands
  }

  public static let none = AgentBuiltInRules()
}

/// The gate's answer to one permission check.
public enum AgentGateDecision: Equatable, Sendable {
  case allow
  case deny(String)
  /// The user decides on an approval card. `scope` is what Allow for this turn covers.
  case ask(title: String, detail: String, scope: String)
}

/// Answers Claude Code's permission checks for built-in tools by the chat's mode and the app's
/// rules (see docs/AgentModulePlan.md, "Built-in tools and approvals"). Pure: no I/O but path
/// resolution, so the table is tested directly.
public struct AgentPermissionGate: Sendable {
  public let root: URL
  public let rules: AgentBuiltInRules

  public init(root: URL, rules: AgentBuiltInRules) {
    self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    self.rules = rules
  }

  public static let readTools: Set<String> = ["Read", "Glob", "Grep", "LS", "NotebookRead", "Skill", "TodoWrite", "ToolSearch"]
  public static let writeTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

  /// - Parameter allowedForTurn: scopes the user allowed for the rest of this turn.
  public func check(tool: String, input: AutomationValue, mode: AgentMode, inline: Bool,
                    allowedForTurn: Set<String> = []) -> AgentGateDecision {
    if Self.readTools.contains(tool) {
      guard let raw = Self.path(of: input) else { return .allow }
      guard relative(raw) != nil else { return .deny("\(raw) is outside the project. Read only inside \(root.path).") }
      return .allow
    }
    if Self.writeTools.contains(tool) {
      guard let raw = Self.path(of: input), let path = relative(raw) else {
        return .deny("\(tool) needs a file inside the project (\(root.path)).")
      }
      guard let folder = writeFolder(path) else {
        return .deny("\(path) is outside the folders this app may change: \(rules.writeFolders.joined(separator: ", ")).")
      }
      if inline { return .deny("Inline edit: do not edit files. Propose the change with propose_change instead.") }
      switch mode {
      case .plan: return .deny("Plan mode: changes are disabled. Investigate, then call propose_plan.")
      case .auto: return .allow
      case .ask:
        let scope = "\(tool):\(folder)"
        if allowedForTurn.contains(scope) { return .allow }
        return .ask(title: tool == "Write" ? "Write a file?" : "Edit a file?", detail: "\(tool): \(path)", scope: scope)
      }
    }
    if tool == "Bash" {
      let command = input["command"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !command.isEmpty else { return .deny("Bash needs a command.") }
      let readOnly = matches(command, rules.readOnlyCommands)
      let scope = "Bash:" + command.split(separator: " ").prefix(2).joined(separator: " ")
      if matches(command, rules.alwaysAskCommands) {
        if mode == .plan || inline { return .deny("This command needs the user's approval; it is not available in Plan mode or an inline edit.") }
        return .ask(title: "Run a long command?", detail: command, scope: "\(scope)#\(command)")
      }
      if mode == .plan || inline {
        return readOnly ? .allow : .deny(mode == .plan
          ? "Plan mode: only read-only commands run (\(rules.readOnlyCommands.isEmpty ? "none" : "git status, git diff…")). Investigate, then call propose_plan."
          : "Inline edit: only read-only commands run.")
      }
      if mode == .auto, readOnly || (!Self.chains(command) && matches(command, rules.autoCommands)) { return .allow }
      if allowedForTurn.contains(scope) { return .allow }
      return .ask(title: "Run a command?", detail: command, scope: scope)
    }
    return .deny("\(tool) is not available in this app.")
  }

  /// The path a file tool names: Read/Edit/Write `file_path`, Glob/Grep `path`, notebooks `notebook_path`.
  static func path(of input: AutomationValue) -> String? {
    input["file_path"].string ?? input["path"].string ?? input["notebook_path"].string
  }

  /// A path relative to the root, or nil when it is outside (after `..` and symlinks).
  public func relative(_ raw: String) -> String? {
    let url = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : root.appendingPathComponent(raw)
    var resolved = url.standardizedFileURL
    // Resolve symlinks of the part that exists, so a link inside cannot point outside.
    var tail: [String] = []
    while !FileManager.default.fileExists(atPath: resolved.path), resolved.pathComponents.count > 1 {
      tail.insert(resolved.lastPathComponent, at: 0)
      resolved.deleteLastPathComponent()
    }
    resolved = resolved.resolvingSymlinksInPath()
    for part in tail { resolved.appendPathComponent(part) }
    let path = resolved.standardizedFileURL.path
    let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
    if path == root.path { return "" }
    guard path.hasPrefix(base) else { return nil }
    return String(path.dropFirst(base.count))
  }

  /// The allowlisted folder a relative path is in.
  func writeFolder(_ path: String) -> String? {
    rules.writeFolders.first { folder in path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") }
  }

  func matches(_ command: String, _ patterns: [String]) -> Bool {
    patterns.contains { pattern in
      command.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil
    }
  }

  /// Whether a command chains or substitutes others, which a pattern cannot vouch for. Text in
  /// single quotes is literal (`--filter 'A|B'`); in double quotes only substitution counts.
  static func chains(_ command: String) -> Bool {
    var single = false, double = false
    var previous: Character = " "
    for character in command {
      defer { previous = character }
      if character == "'" && !double { single.toggle(); continue }
      if character == "\"" && !single { double.toggle(); continue }
      if single { continue }
      if character == "`" || (previous == "$" && character == "(") { return true }
      if double { continue }
      if ";|&<>\n".contains(character) { return true }
    }
    return single || double
  }

  /// The answer the CLI expects from the permission prompt tool.
  public static func answer(_ decision: Bool, input: AutomationValue, message: String? = nil) -> AutomationValue {
    decision ? ["behavior": "allow", "updatedInput": input]
             : ["behavior": "deny", "message": .string(message ?? "Denied.")]
  }
}

/// Files a turn's built-in tools edit: their text before the first edit, restored by Undo turn and Rewind.
public enum AgentFileCheckpoints {
  public static func read(_ root: URL, _ key: String) -> String? {
    try? String(contentsOf: root.appendingPathComponent(key), encoding: .utf8)
  }

  /// Puts each file back to `text` (nil: the turn created it, so it is removed).
  public static func restore(_ files: [String: String?], root: URL) throws {
    for (key, text) in files {
      let url = root.appendingPathComponent(key)
      if let text {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
      } else {
        try? FileManager.default.removeItem(at: url)
      }
    }
  }
}
