import EditorCore
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol

/// Code navigation for an app's agent, on the Editor's sourcekit-lsp client (`EditorCore`):
/// `code_definition`, `code_references`, `code_hover` and `code_diagnostics`. Kept out of
/// `MetalGraphicsAgent` so the module stays free of `EditorCore`; an app opts in (the Storybook).
///
/// The server starts on the project root on the first call, is kept for the app's life and stops
/// after 10 idle minutes. A file is opened with the server (its text from disk, sent again when it
/// changed) before it is asked about. Positions are 1-based lines and columns; a `symbol` finds the
/// column on the line (or the line in the file). Results are `mg://source/<file>#L<n>` references.
/// sourcekit-lsp answers from a build's index: when it has none, results come back empty and the
/// tools say to build first.
public final class AgentCodeTools: @unchecked Sendable {
  public static let names = ["code_definition", "code_references", "code_hover", "code_diagnostics"]

  public static let definitions: [AgentToolDefinition] = {
    typealias S = AgentSchema
    let position: [String: AutomationValue] = [
      "file": ["type": "string", "description": "A file of the package, from its root (Sources/…)."],
      "line": ["type": "integer", "description": "1-based line."],
      "column": ["type": "integer", "description": "1-based column of the symbol; or give symbol."],
      "symbol": ["type": "string", "description": "The symbol's name, found on the line (or in the file when no line is given)."],
    ]
    return [
      .init(name: "code_definition",
            description: "Where a symbol is declared, from sourcekit-lsp: file and line, column or symbol → locations as mg://source references with the line's text.",
            schema: S.object(position, required: ["file"]), effect: .readOnly),
      .init(name: "code_references",
            description: "Every use of a symbol in the package, from sourcekit-lsp's index: file and line, column or symbol → locations (declaration included) with each line's text. Needs a build's index; build first when it comes back empty.",
            schema: S.object(position, required: ["file"]), effect: .readOnly),
      .init(name: "code_hover",
            description: "What a symbol is (its declaration and documentation), from sourcekit-lsp: file and line, column or symbol.",
            schema: S.object(position, required: ["file"]), effect: .readOnly),
      .init(name: "code_diagnostics",
            description: "The compiler's errors and warnings for a file as sourcekit-lsp sees it now, without a build: file → diagnostics with line, column, severity and message.",
            schema: S.object(["file": S.string], required: ["file"]), effect: .readOnly),
    ]
  }()

  public static func summary(_ tool: String, _ a: AutomationValue) -> String? {
    guard names.contains(tool) else { return nil }
    let file = a["file"].string.map { ($0 as NSString).lastPathComponent } ?? "?"
    let place = a["line"].number.map { ":\(Int($0))" } ?? ""
    return [a["symbol"].string, file + place].compactMap { $0 }.joined(separator: " in ")
  }

  // MARK: - The service

  public let root: URL
  private let start: @Sendable (String, @escaping @Sendable (String) -> Void) -> LanguageService?
  /// The server's last log lines, shown with an empty answer.
  private var log: [String] = []
  private let lock = NSLock()
  private var service: LanguageService?
  private var opened: [String: (version: Int, text: String)] = [:]
  private var diagnostics: [String: [LSPDiagnostic]] = [:]
  private var diagnosticWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
  private var lastUse = Date()
  private var idleTimer: DispatchSourceTimer?
  /// How long a request may take before the tool gives up on it.
  public var timeout: TimeInterval = 20

  /// `start` makes the language service for a root, given where its log goes (tests pass a fake).
  public init(root: URL, start: @escaping @Sendable (String, @escaping @Sendable (String) -> Void) -> LanguageService? = {
    SourceKitLSP.start(root: $0, log: $1)
  }) {
    self.root = root.standardizedFileURL
    self.start = start
  }

  deinit { idleTimer?.cancel(); service?.shutdown() }

  /// Runs a `code_*` tool; nil for any other name.
  public func call(_ tool: String, _ a: AutomationValue) async -> AgentToolOutcome? {
    guard Self.names.contains(tool) else { return nil }
    do {
      guard let file = a["file"].string, !file.isEmpty else { throw AutomationError.invalid("file is required.") }
      let path = try absolute(file)
      guard let service = running() else {
        throw AutomationError("no_language_server", "sourcekit-lsp is not available (it comes with Xcode's toolchain).")
      }
      let text = try sync(path, service)
      if tool == "code_diagnostics" { return await diagnosticsOutcome(path, file: relative(path)) }
      let position = try Self.position(a, in: text)
      switch tool {
      case "code_hover":
        let hover: String? = await answer(nil) { reply in service.hover(path: path, at: position, reply: reply) }
        var outcome = AgentToolOutcome.text(hover ?? "Nothing is known about that position. If the symbol is right, sourcekit-lsp may still be indexing: build, then try again.")
        outcome.summary = Self.summary(tool, a)
        return outcome
      default:
        let locations: [LSPLocation] = await answer([]) { reply in
          if tool == "code_definition" { service.definition(path: path, at: position, reply: reply) }
          else { service.references(path: path, at: position, includeDeclaration: true, reply: reply) }
        }
        var outcome = AgentToolOutcome.json(locationsValue(locations, note: locations.isEmpty
          ? "Nothing found. sourcekit-lsp answers from a build's index: build (or wait for indexing), then try again." : nil,
          log: locations.isEmpty ? recentLog : []))
        outcome.summary = "\(locations.count) location\(locations.count == 1 ? "" : "s")"
        outcome.touched = locations.prefix(12).compactMap { location in
          location.path.map { .source(relative($0), lines: (location.range.start.line + 1)...(location.range.start.line + 1)) }
        }
        return outcome
      }
    } catch {
      return .text((error as? AutomationError)?.message ?? "\(error)", isError: true)
    }
  }

  /// Stops the server (idle, or the app is closing).
  public func stop() {
    let old = lock.withLock { () -> LanguageService? in
      defer { service = nil; opened = [:]; diagnostics = [:]; idleTimer?.cancel(); idleTimer = nil }
      return service
    }
    old?.shutdown()
  }

  // MARK: - Helpers

  private func running() -> LanguageService? {
    lock.withLock {
      lastUse = Date()
      if let service, service.isAlive { return service }
      opened = [:]
      service = start(root.path) { [weak self] text in self?.logged(text) }
      service?.onDiagnostics = { [weak self] path, _, found in self?.received(path, found) }
      scheduleIdleStop()
      return service
    }
  }

  private func scheduleIdleStop() {
    idleTimer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + 60, repeating: 60)
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      let idle = self.lock.withLock { Date().timeIntervalSince(self.lastUse) > 600 }
      if idle { self.stop() }
    }
    timer.resume()
    idleTimer = timer
  }

  private func logged(_ text: String) {
    lock.withLock {
      log.append(contentsOf: text.split(separator: "\n").map { String($0.prefix(300)) })
      if log.count > 40 { log.removeFirst(log.count - 40) }
    }
  }

  /// The server's last log lines, for an answer that came back empty.
  var recentLog: [String] { lock.withLock { Array(log.suffix(8)) } }

  private func received(_ path: String, _ found: [LSPDiagnostic]) {
    let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      diagnostics[path] = found
      defer { diagnosticWaiters[path] = nil }
      return diagnosticWaiters[path] ?? []
    }
    for waiter in waiters { waiter.resume() }
  }

  /// A package file's absolute path; files outside the root are refused.
  func absolute(_ file: String) throws -> String {
    let url = (file.hasPrefix("/") ? URL(fileURLWithPath: file) : root.appendingPathComponent(file)).standardizedFileURL.resolvingSymlinksInPath()
    let base = root.resolvingSymlinksInPath().path
    guard url.path == base || url.path.hasPrefix(base + "/") else { throw AutomationError.invalid("\(file) is outside the project.") }
    guard FileManager.default.fileExists(atPath: url.path) else { throw AutomationError.invalid("No file \(file) in the project.") }
    return url.path
  }

  func relative(_ path: String) -> String {
    let base = root.resolvingSymlinksInPath().path + "/"
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    return resolved.hasPrefix(base) ? String(resolved.dropFirst(base.count)) : path
  }

  /// Opens the file with the server, or sends its new text when it changed on disk; returns it.
  private func sync(_ path: String, _ service: LanguageService) throws -> String {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw AutomationError.invalid("\(relative(path)) is not text.") }
    let previous = lock.withLock { opened[path] }
    if let previous {
      if previous.text != text {
        lock.withLock { opened[path] = (previous.version + 1, text); diagnostics[path] = nil }
        service.replace(path: path, version: previous.version + 1, text: text)
      }
    } else {
      lock.withLock { opened[path] = (1, text) }
      service.open(path: path, text: text, version: 1)
    }
    return text
  }

  /// A callback's answer, or `fallback` after `timeout`.
  private func answer<T: Sendable>(_ fallback: T, _ ask: (@escaping @Sendable (T) -> Void) -> Void) async -> T {
    let once = Once<T>()
    return await withCheckedContinuation { continuation in
      once.continuation = continuation
      ask { value in once.resume(value) }
      let timeout = self.timeout
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(fallback) }
    }
  }

  private func diagnosticsOutcome(_ path: String, file: String) async -> AgentToolOutcome {
    let known = lock.withLock { diagnostics[path] }
    if known == nil {
      // Wait for the server to publish the file's diagnostics, at most 10 s.
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        lock.withLock { diagnosticWaiters[path, default: []].append(continuation) }
        DispatchQueue.global().asyncAfter(deadline: .now() + min(timeout, 10)) { [weak self] in
          guard let self else { return }
          let waiters = self.lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { self.diagnosticWaiters[path] = nil }
            return self.diagnosticWaiters[path] ?? []
          }
          for waiter in waiters { waiter.resume() }
        }
      }
    }
    guard let found = lock.withLock({ diagnostics[path] }) else {
      return .json(["file": .string(file), "diagnostics": [], "note": "sourcekit-lsp published nothing for it yet; it may still be loading the package."])
    }
    let rows: [AutomationValue] = found.map { diagnostic in
      let line = diagnostic.range.start.line + 1
      return ["line": .number(Double(line)), "column": .number(Double(diagnostic.range.start.character + 1)),
              "severity": .string(Self.severity(diagnostic.severity)), "message": .string(diagnostic.message),
              "uri": .string("mg://source/\(file)#L\(line)")]
    }
    var outcome = AgentToolOutcome.json(["file": .string(file), "diagnostics": .array(rows)])
    let errors = found.filter { $0.severity == .error }.count
    outcome.summary = "\(errors) error\(errors == 1 ? "" : "s"), \(found.count - errors) other"
    return outcome
  }

  static func severity(_ severity: LSPDiagnostic.Severity) -> String {
    switch severity {
    case .error: "error"
    case .warning: "warning"
    case .information: "information"
    case .hint: "hint"
    }
  }

  private func locationsValue(_ locations: [LSPLocation], note: String?, log: [String] = []) -> AutomationValue {
    var texts: [String: [Substring]] = [:]
    let rows: [AutomationValue] = locations.prefix(100).map { location in
      guard let path = location.path else { return ["uri": .string(location.uri)] }
      let file = relative(path)
      let line = location.range.start.line + 1
      if texts[path] == nil {
        texts[path] = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false)
      }
      let lines = texts[path] ?? []
      let text = location.range.start.line < lines.count ? lines[location.range.start.line].trimmingCharacters(in: .whitespaces) : ""
      return ["file": .string(file), "line": .number(Double(line)), "column": .number(Double(location.range.start.character + 1)),
              "text": .string(String(text.prefix(200))), "uri": .string("mg://source/\(file)#L\(line)")]
    }
    var value: [String: AutomationValue] = ["count": .number(Double(locations.count)), "locations": .array(rows)]
    if let note { value["note"] = .string(note) }
    if !log.isEmpty { value["serverLog"] = .array(log.map(AutomationValue.string)) }
    return .object(value)
  }

  /// The 0-based LSP position of `line`/`column` (1-based), or of `symbol` on the line (or in the
  /// file). Columns are UTF-16 units, as the protocol counts them.
  static func position(_ a: AutomationValue, in text: String) throws -> LSPPosition {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    let symbol = a["symbol"].string?.trimmingCharacters(in: .whitespaces)
    func column(of symbol: String, in line: Substring) -> Int? {
      var search = line.startIndex
      while let range = line.range(of: symbol, range: search..<line.endIndex) {
        // A whole word: not inside a longer identifier.
        let before = range.lowerBound == line.startIndex ? nil : line[line.index(before: range.lowerBound)]
        let after = range.upperBound == line.endIndex ? nil : line[range.upperBound]
        let isWord = { (c: Character?) in c.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        if !isWord(before), !isWord(after) { return line[line.startIndex..<range.lowerBound].utf16.count }
        search = range.upperBound
      }
      return nil
    }
    if let number = a["line"].number {
      let index = Int(number) - 1
      guard lines.indices.contains(index) else { throw AutomationError.invalid("line must be between 1 and \(lines.count).") }
      if let columnNumber = a["column"].number {
        guard columnNumber >= 1 else { throw AutomationError.invalid("column must be 1 or more.") }
        return LSPPosition(line: index, character: Int(columnNumber) - 1)
      }
      guard let symbol, !symbol.isEmpty else { throw AutomationError.invalid("Give column or symbol with line.") }
      guard let character = column(of: symbol, in: lines[index]) else {
        throw AutomationError.invalid("\(symbol) is not on line \(index + 1): \(lines[index].trimmingCharacters(in: .whitespaces).prefix(120))")
      }
      return LSPPosition(line: index, character: character)
    }
    guard let symbol, !symbol.isEmpty else { throw AutomationError.invalid("Give line (with column or symbol) or symbol.") }
    for (index, line) in lines.enumerated() {
      if let character = column(of: symbol, in: line) { return LSPPosition(line: index, character: character) }
    }
    throw AutomationError.invalid("\(symbol) does not appear in the file.")
  }
}

/// Resumes a continuation once: with the answer, or with the fallback when time runs out.
private final class Once<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  var continuation: CheckedContinuation<T, Never>?

  func resume(_ value: T) {
    let taken = lock.withLock { () -> CheckedContinuation<T, Never>? in
      defer { continuation = nil }
      return continuation
    }
    taken?.resume(returning: value)
  }
}
