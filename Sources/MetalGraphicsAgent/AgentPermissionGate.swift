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
    // Relative to the project the agent works in: the Renderer's holds in its own repository too.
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
  /// The MetalGraphics checkout, when the app's folder is another one (an app in a repository of
  /// its own): readable, so the agent can read the library's skills, docs and sources, and never
  /// writable from here. Its agent code is protected by absolute path in commands too.
  public let library: URL?

  public init(root: URL, rules: AgentBuiltInRules, library: URL? = AgentProjectRoot.library) {
    self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    self.rules = rules
    let library = library?.standardizedFileURL.resolvingSymlinksInPath()
    self.library = library == self.root ? nil : library
  }

  public static let readTools: Set<String> = ["Read", "Glob", "Grep", "LS", "NotebookRead", "Skill", "TodoWrite", "ToolSearch"]
  public static let writeTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

  /// - Parameter allowedForTurn: scopes the user allowed for the rest of this turn.
  public func check(tool: String, input: AutomationValue, mode: AgentMode, inline: Bool,
                    allowedForTurn: Set<String> = []) -> AgentGateDecision {
    if Self.readTools.contains(tool) {
      guard let raw = Self.path(of: input) else { return .allow }
      guard relative(raw) != nil || inLibrary(raw) else {
        return .deny("\(raw) is outside the project. Read only inside \(root.path)" + (library.map { " and the library at \($0.path)" } ?? "") + ".")
      }
      return .allow
    }
    if Self.writeTools.contains(tool) {
      guard let raw = Self.path(of: input), let path = relative(raw) else {
        if let raw = Self.path(of: input), inLibrary(raw), let library {
          return .deny("\(raw) is in the MetalGraphics library (\(library.path)), which this app's agent may read but not change. Say what the library needs; it is changed in the library's own repository.")
        }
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
      let readOnly = parts.map { !$0.isEmpty && $0.allSatisfy { isReadOnly($0, readOnlyPatterns) } } ?? false
      if mode == .plan || inline {
        return readOnly ? .allow : .deny(mode == .plan
          ? "Plan mode: only read-only commands run (ls, grep, git status, git diff…). Investigate, then call propose_plan."
          : "Inline edit: only read-only commands run.")
      }
      if readOnly { return .allow }
      // A command that may change things and names the agent's own code is refused: the agent
      // may not change itself, through Bash either. Read-only commands (loops, `$(…)` and
      // `xargs` of them included) were allowed above, so this is a command the gate cannot vouch for.
      if let owner = rules.protectedPaths.first(where: { mentions(command, $0) }) {
        return .deny("This command may change files and names the agent's own code or settings (\(owner)); the agent may not change itself, in any mode. To read them, use Read or Grep, or read-only commands (cat, grep, find, wc… in pipelines, for loops, $(…) or xargs).")
      }
      if mode == .auto, let parts, !parts.isEmpty,
         parts.allSatisfy({ isReadOnly($0, readOnlyPatterns) || (!$0.contains(Self.unseenValue) && matches($0, rules.autoCommands)) }) {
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

  /// Whether a command names a protected path (relative, or absolute under the root or the
  /// library's checkout).
  func mentions(_ command: String, _ owner: String) -> Bool {
    let folder = owner.hasSuffix("/") ? String(owner.dropLast()) : owner
    return command.contains(folder) || command.contains(root.appendingPathComponent(folder).path)
      || (library.map { command.contains($0.appendingPathComponent(folder).path) } ?? false)
  }

  /// Whether `raw` (absolute) is inside the library's checkout, when the app's folder is another.
  func inLibrary(_ raw: String) -> Bool {
    guard let library, raw.hasPrefix("/") else { return false }
    let path = URL(fileURLWithPath: raw).standardizedFileURL.resolvingSymlinksInPath().path
    return path == library.path || path.hasPrefix(library.path + "/")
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

  /// Stands, in a segment, for a value the gate cannot see: the output of `$(…)`, a variable
  /// other than a `for` loop's.
  static let unseenValue = "\u{1A}"

  /// Read-only commands no argument can turn into one that writes or runs something: the only
  /// ones given values the gate cannot see (`unseenValue`) or arguments from `xargs`'s input.
  /// (`find` can be given `-delete`, `sort` `-o`, `rg` `--pre`, `git diff` `--output`…)
  static let argumentSafeCommands: Set<String> = [
    "cat", "head", "tail", "wc", "ls", "echo", "printf", "grep", "egrep", "fgrep", "basename",
    "dirname", "du", "stat", "file", "realpath", "nl", "true",
  ]

  /// Whether one segment only reads: it matches a read-only pattern, and a value the gate cannot
  /// see reaches only an argument-safe command. `xargs` is judged by the command it runs.
  func isReadOnly(_ part: String, _ patterns: [String]) -> Bool {
    if let run = Self.xargsCommand(part) {
      // A bare xargs echoes its input.
      guard let name = run.split(separator: " ").first.map(String.init) else { return true }
      return Self.argumentSafeCommands.contains(name) && matches(run, patterns)
    }
    if part.contains(Self.unseenValue) {
      guard let name = part.split(separator: " ").first.map(String.init), Self.argumentSafeCommands.contains(name) else { return false }
    }
    return matches(part, patterns)
  }

  /// The command an `xargs` segment runs (empty for a bare `xargs`), or nil when it is not one.
  static func xargsCommand(_ part: String) -> String? {
    let words = part.split(separator: " ").map(String.init)
    guard words.first == "xargs" else { return nil }
    var index = 1
    while index < words.count, words[index].hasPrefix("-") {
      index += ["-n", "-P", "-L", "-I", "-d", "-s", "-E", "-a"].contains(words[index]) ? 2 : 1
    }
    return index < words.count ? words[index...].joined(separator: " ") : ""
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
  /// A `$(…)` adds the commands inside it, and stands as `unseenValue` where it was. A `for` loop
  /// over plain words is unrolled: its body once per word, with the word for its variable. Any
  /// other variable is `unseenValue`. Nil when it does something a pattern cannot vouch for:
  /// backticks, a heredoc or input redirection, a redirection that writes a file, a background
  /// `&`, an unclosed quote, a newline, a nested or unclosed loop, a loop over anything but
  /// plain words. Text in single quotes is literal.
  static func segments(_ command: String) -> [String]? {
    rawSegments(command).flatMap(unrolled)
  }

  /// `segments` before loops are unrolled and variables replaced.
  private static func rawSegments(_ command: String) -> [String]? {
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
      if character == "`" { return nil }
      if character == "$" && next == "(" {
        // Its commands are judged as the others are; its output is a value the gate cannot see.
        guard let close = Self.closingParen(characters, from: index + 2),
              let inner = Self.rawSegments(String(characters[(index + 2)..<close])) else { return nil }
        parts.append(contentsOf: inner)
        current.append(Self.unseenValue)
        index = close + 1
        continue
      }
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

  /// The index of the `)` that closes a `$(` whose contents start at `start`.
  private static func closingParen(_ characters: [Character], from start: Int) -> Int? {
    var depth = 1, single = false, double = false, index = start
    while index < characters.count {
      let character = characters[index]
      if character == "\\" && !single { index += 2; continue }
      if character == "'" && !double { single.toggle() }
      else if character == "\"" && !single { double.toggle() }
      else if !single && !double {
        if character == "(" { depth += 1 }
        if character == ")" { depth -= 1; if depth == 0 { return index } }
      }
      index += 1
    }
    return nil
  }

  /// Unrolls `for NAME in words; do …; done` and replaces variables (see `segments`).
  private static func unrolled(_ raw: [String]) -> [String]? {
    var result: [String] = []
    var loop: (name: String, words: [String])?
    for var part in raw {
      if part == "done" {
        guard loop != nil else { return nil }
        loop = nil
        continue
      }
      if part == "for" || part.hasPrefix("for ") {
        guard loop == nil, let parsed = Self.forLoop(part) else { return nil }
        loop = parsed
        continue
      }
      if part == "do" { continue }
      if part.hasPrefix("do ") { part = part.dropFirst(3).trimmingCharacters(in: .whitespaces) }
      if let loop {
        for word in loop.words { result.append(Self.substituted(part, name: loop.name, word: word)) }
      } else {
        result.append(Self.substituted(part, name: nil, word: nil))
      }
    }
    return loop == nil ? result : nil
  }

  /// A `for` loop's variable and words, when every word is plain: no quote, glob, variable,
  /// substitution or leading `-`, which could turn into a flag. At most 32.
  private static func forLoop(_ part: String) -> (name: String, words: [String])? {
    let words = part.split(separator: " ").map(String.init)
    guard words.count >= 4, words.count <= 35, words[0] == "for", words[2] == "in",
          words[1].range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else { return nil }
    let items = Array(words[3...])
    for item in items where item.range(of: #"^[A-Za-z0-9_./+:@%,=][A-Za-z0-9_./+:@%,=-]*$"#, options: .regularExpression) == nil {
      return nil
    }
    return (words[1], items)
  }

  /// `part` with `$name`/`${name}` (outside single quotes) replaced by `word`, and every other
  /// variable by `unseenValue`.
  private static func substituted(_ part: String, name: String?, word: String?) -> String {
    let characters = Array(part)
    var result = "", single = false, double = false, index = 0
    while index < characters.count {
      let character = characters[index]
      if character == "\\", !single, index + 1 < characters.count {
        result.append(character); result.append(characters[index + 1]); index += 2; continue
      }
      if character == "'" && !double { single.toggle() }
      if character == "\"" && !single { double.toggle() }
      guard character == "$", !single, index + 1 < characters.count else {
        result.append(character)
        index += 1
        continue
      }
      let next = characters[index + 1]
      var variable = "", end = index + 1
      if next == "{" {
        guard let close = characters[(index + 2)...].firstIndex(of: "}") else { result.append(Self.unseenValue); index = characters.count; continue }
        variable = String(characters[(index + 2)..<close])
        end = close + 1
      } else if next.isLetter || next == "_" {
        end = index + 1
        while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_" { end += 1 }
        variable = String(characters[(index + 1)..<end])
      } else if next.isNumber || "?@#*!$-".contains(next) {
        end = index + 2
      } else {
        result.append(character)
        index += 1
        continue
      }
      result.append(variable == name && !variable.isEmpty ? word ?? Self.unseenValue : Self.unseenValue)
      index = end
    }
    return result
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
