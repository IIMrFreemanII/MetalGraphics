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
  /// Paths (relative to the project root; a folder covers what is inside it) the agent may never
  /// change, in any mode and even with the user's approval: its own code, its tests and the
  /// project's agent settings. Reading them is allowed.
  public var protectedPaths: [String]

  public init(writeFolders: [String] = [], autoCommands: [String] = [], readOnlyCommands: [String] = [],
              alwaysAskCommands: [String] = [], protectedPaths: [String] = AgentBuiltInRules.agentOwnPaths) {
    self.writeFolders = writeFolders
    self.autoCommands = autoCommands
    self.readOnlyCommands = readOnlyCommands
    self.alwaysAskCommands = alwaysAskCommands
    self.protectedPaths = protectedPaths
  }

  /// The agent's own code in this package, and the files that configure Claude Code and the build.
  /// Apps add their own agent folders.
  public static let agentOwnPaths = [
    "Sources/MetalGraphicsAgent", "Sources/MetalGraphicsAgentUI", "Tests/MetalGraphicsAgentTests",
    // The chat components the panel draws its approval, choice and change cards with.
    "Sources/MetalGraphicsLib/RetainedModeUI/Chat",
    "Sources/Renderer/Agent", "Sources/Storybook/Agent",
    ".claude", "CLAUDE.md", ".mcp.json", "Package.swift",
  ]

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
      if let owner = protectedPath(path) {
        return .deny("\(path) is part of the agent itself (\(owner)); the agent may not change its own code or settings, in any mode.")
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
      let scope = "Bash:" + command.split(separator: " ").prefix(2).joined(separator: " ")
      // Each part of a pipeline or chain is judged on its own; nil when the command does what no
      // pattern can vouch for (substitution, a redirection that writes a file, a background job).
      let parts = Self.segments(command)
      let readOnlyPatterns = Self.standardReadOnlyCommands + rules.readOnlyCommands
      if matches(command, rules.alwaysAskCommands) || (parts ?? []).contains(where: { matches($0, rules.alwaysAskCommands) }) {
        if mode == .plan || inline { return .deny("This command needs the user's approval; it is not available in Plan mode or an inline edit.") }
        return .ask(title: "Run a long command?", detail: command, scope: "\(scope)#\(command)")
      }
      let readOnly = parts.map { !$0.isEmpty && $0.allSatisfy { matches($0, readOnlyPatterns) } } ?? false
      if mode == .plan || inline {
        return readOnly ? .allow : .deny(mode == .plan
          ? "Plan mode: only read-only commands run (ls, grep, git status, git diff…). Investigate, then call propose_plan."
          : "Inline edit: only read-only commands run.")
      }
      if readOnly { return .allow }
      // A command that changes things and names the agent's own code is refused: the agent may
      // not change itself, through Bash either.
      if let owner = rules.protectedPaths.first(where: { mentions(command, $0) }) {
        return .deny("This command touches the agent's own code or settings (\(owner)); the agent may not change itself, in any mode.")
      }
      if mode == .auto, let parts, !parts.isEmpty,
         parts.allSatisfy({ matches($0, readOnlyPatterns) || matches($0, rules.autoCommands) }) {
        return .allow
      }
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

  /// The protected path a relative path is in, if any.
  public func protectedPath(_ path: String) -> String? {
    rules.protectedPaths.first { owner in
      let folder = owner.hasSuffix("/") ? String(owner.dropLast()) : owner
      return path == folder || path.hasPrefix(folder + "/")
    }
  }

  /// Whether a command names a protected path (relative, or absolute under the root).
  func mentions(_ command: String, _ owner: String) -> Bool {
    let folder = owner.hasSuffix("/") ? String(owner.dropLast()) : owner
    return command.contains(folder) || command.contains(root.appendingPathComponent(folder).path)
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

  /// Read-only utilities every app's agent may run in any mode, alone or in a pipeline: listing,
  /// searching, reading and filtering output. Whole-command regular expressions.
  public static let standardReadOnlyCommands = [
    #"(cat|head|tail|wc|sort|uniq|cut|tr|nl|column|file|stat|du|df|which|pwd|echo|printf|true|date|basename|dirname|realpath|tree|cmp|diff|jq)( .*)?"#,
    #"(grep|egrep|fgrep|rg)( .*)?"#,
    #"ls( .*)?"#,
    #"cd( .*)?"#,
    #"find(?!.*\s-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)\b)( .*)?"#,
    #"sed -n( .*)?"#,
    #"awk(?!.*(system|>|\|))( .*)?"#,
    #"git (status|diff|log|show|blame|rev-parse|ls-files|grep|shortlog|describe)( .*)?"#,
    #"swift (--version|package (describe|dump-package|show-dependencies))( .*)?"#,
  ]

  /// A shell command split into its simple commands (the parts of pipelines and of `&&`, `||`
  /// and `;` chains), with harmless redirections removed (`2>&1`, `>/dev/null`, `2>/dev/null`).
  /// Nil when it does something a pattern cannot vouch for: command or process substitution, a
  /// heredoc or input redirection, a redirection that writes a file, a background `&`, an
  /// unclosed quote or a newline. Text in single quotes is literal; in double quotes only
  /// substitution counts.
  static func segments(_ command: String) -> [String]? {
    var parts: [String] = []
    var current = ""
    var single = false, double = false
    let characters = Array(command)
    var index = 0
    func flush() {
      let trimmed = current.trimmingCharacters(in: .whitespaces)
      if !trimmed.isEmpty { parts.append(trimmed) }
      current = ""
    }
    while index < characters.count {
      let character = characters[index]
      let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
      if character == "'" && !double { single.toggle(); current.append(character); index += 1; continue }
      if character == "\"" && !single { double.toggle(); current.append(character); index += 1; continue }
      if single { current.append(character); index += 1; continue }
      if character == "`" || (character == "$" && next == "(") { return nil }
      if character == "\\", let next { current.append(character); current.append(next); index += 2; continue }
      if double { current.append(character); index += 1; continue }
      switch character {
      case "\n", "\r": return nil
      case ";": flush(); index += 1
      case "|":
        flush()
        index += next == "|" ? 2 : 1
      case "&":
        if next == "&" { flush(); index += 2 }
        else if next == ">" {
          // `&>/dev/null`: both streams to nowhere.
          guard let end = Self.redirectionTarget(characters, from: index + 2) else { return nil }
          index = end
        } else { return nil }
      case "<": return nil
      case ">":
        // A file descriptor right before it (`2>`) belongs to the redirection.
        if let last = current.last, last.isNumber,
           current.dropLast().last.map({ $0 == " " }) ?? true { current.removeLast() }
        var start = index + 1
        if start < characters.count, characters[start] == ">" { start += 1 }
        guard let end = Self.redirectionTarget(characters, from: start) else { return nil }
        index = end
      default:
        current.append(character)
        index += 1
      }
    }
    guard !single, !double else { return nil }
    flush()
    return parts
  }

  /// The end of a harmless redirection target starting at `start` (`&1`, `&2` or `/dev/null`),
  /// or nil when it writes somewhere else.
  private static func redirectionTarget(_ characters: [Character], from start: Int) -> Int? {
    var index = start
    while index < characters.count, characters[index] == " " { index += 1 }
    var target = ""
    while index < characters.count, !" ;|&<>".contains(characters[index]) {
      target.append(characters[index])
      index += 1
    }
    if target == "/dev/null" { return index }
    if target.isEmpty, index < characters.count, characters[index] == "&" {
      let digit = index + 1 < characters.count ? characters[index + 1] : " "
      return digit == "1" || digit == "2" ? index + 2 : nil
    }
    return nil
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
