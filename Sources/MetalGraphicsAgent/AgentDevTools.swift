import Foundation
import MetalGraphicsAutomationProtocol

/// `build` and `run_tests`: SwiftPM in the project root as a child process, with the output
/// parsed into what the agent needs (diagnostics and failures as `mg://source` references, counts,
/// the tail on failure) instead of raw text. For apps with a project root (the Storybook).
///
/// - `build` (process): `product` (default: the app's own) → succeeded, seconds, diagnostics.
/// - `run_tests` (process): `filter` (a target, class or method, as `swift test --filter` takes
///   it) or `affected: true` (the suites the files edited in this chat can break, by
///   `AgentTestSelection`) → counts, failures, seconds. With neither, the whole suite: it asks in
///   every mode, as `swift test` through Bash does.
///
/// Both run in the background; Stop terminates them (the turn's `isStopping`).
public enum AgentDevTools {
  public static let names = ["build", "run_tests"]

  public static func definitions(defaultProduct: String) -> [AgentToolDefinition] {
    typealias S = AgentSchema
    return [
      .init(name: "build",
            description: "Build with swift build in the project root (default product: \(defaultProduct)). Returns succeeded, seconds and the compiler's diagnostics [{file, line, column, severity, message, uri}] (uri: an mg://source reference), and the last lines of output on failure. Prefer it to swift build through Bash.",
            schema: S.object(["product": S.string]), effect: .process),
      .init(name: "run_tests",
            description: "Run tests with swift test in the project root: filter (a test target, class or method, a regular expression as swift test --filter takes it), or affected: true for the suites the files edited in this chat can break. Returns executed, failed and skipped counts, each failure {test, file, line, message, uri} and seconds. With neither, the whole suite runs (8–10 minutes) and the user is asked first. Prefer it to swift test through Bash.",
            schema: S.object(["filter": S.string, "affected": S.boolean]), effect: .process,
            asks: { a in a["filter"].string?.isEmpty != false && a["affected"].bool != true }),
    ]
  }

  public static func summary(_ tool: String, _ a: AutomationValue) -> String? {
    switch tool {
    case "build": return a["product"].string ?? "default product"
    case "run_tests":
      if let filter = a["filter"].string, !filter.isEmpty { return filter }
      return a["affected"].bool == true ? "affected suites" : "all tests"
    default: return nil
    }
  }

  public static func approvalTitle(_ tool: String, _ a: AutomationValue) -> String? {
    switch tool {
    case "build": return "Build \(a["product"].string ?? "the app")?"
    case "run_tests":
      return a["filter"].string?.isEmpty == false || a["affected"].bool == true ? "Run tests (\(summary(tool, a) ?? ""))?" : "Run the whole test suite (8–10 minutes)?"
    default: return nil
    }
  }

  // MARK: - Running

  /// Runs a dev tool; nil for any other name. `edited` are the project-relative files this chat
  /// edited (for `affected`); `run` runs a command (tests pass a fake).
  @MainActor
  public static func call(
    _ tool: String, _ a: AutomationValue, root: URL, defaultProduct: String, selection: AgentTestSelection,
    edited: [String], turn: AgentTurnInfo, run: AgentProcessRunner = .swift
  ) async -> AgentToolOutcome? {
    guard names.contains(tool) else { return nil }
    let stopped: @Sendable () async -> Bool = { [weak turn] in await MainActor.run { turn?.isStopping ?? true } }
    switch tool {
    case "build":
      let product = a["product"].string?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? defaultProduct
      guard product.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
        return .text("product must be a product name.", isError: true)
      }
      let result = await run.run(["swift", "build", "--product", product], root, stopped)
      let report = AgentBuildReport.parse(result.output, root: root, status: result.status, seconds: result.seconds, cancelled: result.cancelled)
      var outcome = AgentToolOutcome.json(report.value)
      outcome.isError = !report.succeeded
      outcome.summary = report.summary(product)
      return outcome
    default:
      var filters: [String] = []
      if let filter = a["filter"].string?.trimmingCharacters(in: .whitespaces), !filter.isEmpty {
        filters = [filter]
      } else if a["affected"].bool == true {
        filters = selection.filters(for: edited)
        guard !filters.isEmpty else {
          let note = edited.isEmpty ? "This chat has edited no files yet: nothing to test."
            : "No suite is known for the files edited (\(edited.prefix(5).joined(separator: ", "))); pass a filter."
          return .json(["executed": 0, "note": .string(note)])
        }
      }
      guard filters.allSatisfy({ !$0.contains("\n") && !$0.hasPrefix("-") }) else {
        return .text("filter must be a test name or a regular expression, not an option.", isError: true)
      }
      var arguments = ["swift", "test"]
      if !filters.isEmpty { arguments += ["--filter", filters.joined(separator: "|")] }
      let result = await run.run(arguments, root, stopped)
      let report = AgentTestReport.parse(result.output, root: root, status: result.status, seconds: result.seconds, cancelled: result.cancelled)
      var value = report.value
      if !filters.isEmpty, case .object(var object) = value { object["filter"] = .string(filters.joined(separator: "|")); value = .object(object) }
      var outcome = AgentToolOutcome.json(value)
      outcome.isError = !report.passed
      outcome.summary = report.summary
      return outcome
    }
  }
}

// MARK: - Processes

/// Runs a command in a folder and returns its merged output, exit status and duration; polls
/// `stopped` (ten times a second) and terminates the process when it turns true.
public struct AgentProcessRunner: Sendable {
  public struct Result: Sendable {
    public var output: String
    public var status: Int32
    public var seconds: Double
    public var cancelled: Bool

    public init(output: String, status: Int32, seconds: Double, cancelled: Bool = false) {
      self.output = output
      self.status = status
      self.seconds = seconds
      self.cancelled = cancelled
    }
  }

  public var run: @Sendable ([String], URL, @escaping @Sendable () async -> Bool) async -> Result

  public init(run: @escaping @Sendable ([String], URL, @escaping @Sendable () async -> Bool) async -> Result) {
    self.run = run
  }

  /// `/usr/bin/env <arguments>` in the folder, keeping at most the last 2 MB of output.
  public static let swift = AgentProcessRunner { arguments, folder, stopped in
    let started = Date()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    process.currentDirectoryURL = folder
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    let buffer = OutputBuffer()
    pipe.fileHandleForReading.readabilityHandler = { handle in buffer.append(handle.availableData) }
    do { try process.run() } catch {
      return Result(output: "\(arguments.joined(separator: " ")) could not start: \(error)", status: -1, seconds: 0)
    }
    var cancelled = false
    while process.isRunning {
      if await stopped() { cancelled = true; process.terminate() }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    pipe.fileHandleForReading.readabilityHandler = nil
    buffer.append(pipe.fileHandleForReading.readDataToEndOfFile())
    return Result(output: buffer.text, status: process.terminationStatus, seconds: Date().timeIntervalSince(started), cancelled: cancelled)
  }

  private final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ more: Data) {
      guard !more.isEmpty else { return }
      lock.withLock {
        data.append(more)
        if data.count > 2_000_000 { data.removeFirst(data.count - 2_000_000) }
      }
    }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
  }
}

// MARK: - Parsing

/// A compiler diagnostic, from `file:line:col: error: message`.
public struct AgentDiagnostic: Equatable, Sendable {
  public var file: String
  public var line: Int
  public var column: Int
  public var severity: String
  public var message: String

  /// The file relative to `root` when it is inside it.
  static func relative(_ path: String, _ root: URL) -> String {
    let base = root.standardizedFileURL.path.hasSuffix("/") ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
    return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
  }

  /// Every `path:line:col: error|warning: message` line, once each, errors first.
  public static func parse(_ output: String, root: URL) -> [AgentDiagnostic] {
    var seen = Set<String>()
    var found: [AgentDiagnostic] = []
    for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
      let plain = AgentDiagnostic.stripColours(raw)
      for severity in ["error", "warning"] {
        guard let marker = plain.range(of: ": \(severity): ") else { continue }
        let location = plain[..<marker.lowerBound].split(separator: ":", omittingEmptySubsequences: false)
        guard location.count >= 3, let lineNumber = Int(location[location.count - 2]), let column = Int(location[location.count - 1]) else { continue }
        let path = location.dropLast(2).joined(separator: ":").trimmingCharacters(in: .whitespaces)
        guard path.hasPrefix("/") || path.contains("/") else { continue }
        let message = String(plain[marker.upperBound...]).trimmingCharacters(in: .whitespaces)
        let key = "\(path):\(lineNumber):\(column):\(severity):\(message)"
        guard seen.insert(key).inserted else { continue }
        found.append(AgentDiagnostic(file: relative(path, root), line: lineNumber, column: column, severity: severity, message: message))
        break
      }
    }
    return found.filter { $0.severity == "error" } + found.filter { $0.severity != "error" }
  }

  static func stripColours(_ text: some StringProtocol) -> String {
    var result = ""
    var escaping = false
    for character in text {
      if escaping { if character.isLetter { escaping = false }; continue }
      if character == "\u{1B}" { escaping = true; continue }
      result.append(character)
    }
    return result
  }

  public var uri: String { "mg://source/\(file)#L\(line)" }

  public var value: AutomationValue {
    ["file": .string(file), "line": .number(Double(line)), "column": .number(Double(column)), "severity": .string(severity),
     "message": .string(message), "uri": .string(uri)]
  }
}

/// What a `swift build` did.
public struct AgentBuildReport: Sendable {
  public var succeeded: Bool
  public var cancelled: Bool
  public var seconds: Double
  public var diagnostics: [AgentDiagnostic]
  public var tail: [String]

  public static func parse(_ output: String, root: URL, status: Int32, seconds: Double, cancelled: Bool = false) -> AgentBuildReport {
    let diagnostics = AgentDiagnostic.parse(output, root: root)
    let succeeded = status == 0 && !cancelled
    let tail = succeeded ? [] : output.split(separator: "\n").suffix(40).map { AgentDiagnostic.stripColours($0) }
    return AgentBuildReport(succeeded: succeeded, cancelled: cancelled, seconds: seconds, diagnostics: diagnostics, tail: tail)
  }

  public var value: AutomationValue {
    var value: [String: AutomationValue] = [
      "succeeded": .bool(succeeded), "seconds": .number((seconds * 10).rounded() / 10),
      "errors": .number(Double(diagnostics.filter { $0.severity == "error" }.count)),
      "warnings": .number(Double(diagnostics.filter { $0.severity == "warning" }.count)),
      "diagnostics": .array(diagnostics.prefix(50).map(\.value)),
    ]
    if cancelled { value["cancelled"] = true }
    if !tail.isEmpty { value["tail"] = .string(tail.joined(separator: "\n")) }
    return .object(value)
  }

  public func summary(_ product: String) -> String {
    if cancelled { return "\(product): stopped" }
    let errors = diagnostics.filter { $0.severity == "error" }.count
    return succeeded ? "\(product): built" : "\(product): \(errors) error\(errors == 1 ? "" : "s")"
  }
}

/// What a `swift test` did: XCTest's and swift-testing's counts and failures.
public struct AgentTestReport: Sendable {
  public struct Failure: Equatable, Sendable {
    public var test: String
    public var file: String?
    public var line: Int?
    public var message: String

    var value: AutomationValue {
      var value: [String: AutomationValue] = ["test": .string(test), "message": .string(message)]
      if let file { value["file"] = .string(file) }
      if let line { value["line"] = .number(Double(line)) }
      if let file, let line { value["uri"] = .string("mg://source/\(file)#L\(line)") }
      return .object(value)
    }
  }

  public var executed: Int
  public var failed: Int
  public var skipped: Int
  public var failures: [Failure]
  public var buildFailed: Bool
  public var diagnostics: [AgentDiagnostic]
  public var cancelled: Bool
  public var status: Int32
  public var seconds: Double
  public var tail: [String]

  public var passed: Bool { status == 0 && failed == 0 && !buildFailed && !cancelled }

  public static func parse(_ output: String, root: URL, status: Int32, seconds: Double, cancelled: Bool = false) -> AgentTestReport {
    var executed = 0, failed = 0, skipped = 0
    var failures: [Failure] = []
    var seen = Set<String>()
    var countedTesting = false
    // XCTest prints "Executed N tests, with F failures" for every suite; the one right after
    // "Test Suite '<bundle>.xctest' passed|failed" is the bundle's total. Without such lines, the
    // largest is.
    var afterBundle = false
    var bundleTotal = (executed: 0, failed: 0, skipped: 0), largest = (executed: 0, failed: 0, skipped: 0), sawBundle = false
    let lines = output.split(separator: "\n").map { AgentDiagnostic.stripColours($0) }
    for line in lines {
      if line.hasPrefix("Test Suite '"), line.contains(".xctest' passed") || line.contains(".xctest' failed") {
        afterBundle = true
        sawBundle = true
        continue
      }
      // XCTest: "/path/File.swift:12: error: -[Target.Class testName] : XCTAssertEqual failed: …"
      if let range = line.range(of: ": error: -["), let close = line.range(of: "] : ", range: range.upperBound..<line.endIndex) {
        let location = line[..<range.lowerBound].split(separator: ":")
        let name = String(line[range.upperBound..<close.lowerBound]).replacingOccurrences(of: " ", with: "/")
        let message = String(line[close.upperBound...])
        let file = location.count >= 2 ? AgentDiagnostic.relative(location.dropLast().joined(separator: ":"), root) : nil
        let lineNumber = location.last.flatMap { Int($0) }
        if seen.insert("\(name)|\(message)").inserted {
          failures.append(Failure(test: name, file: file, line: lineNumber, message: message))
        }
        continue
      }
      // XCTest totals, per bundle: "Executed 24 tests, with 1 failure (0 unexpected) in …". The
      // last line of each bundle repeats the suite's, so the largest of a bundle is kept.
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("Executed "), let counts = Self.xctestCounts(line) {
        if afterBundle {
          bundleTotal = (bundleTotal.executed + counts.executed, bundleTotal.failed + counts.failed, bundleTotal.skipped + counts.skipped)
        }
        if counts.executed > largest.executed { largest = counts }
        afterBundle = false
        continue
      }
      afterBundle = false
      // swift-testing: "✘ Test foo() recorded an issue at File.swift:12:5: Expectation failed: …" (in a
      // terminal the mark is an SF Symbols glyph instead of ✘).
      if line.contains(" recorded an issue at "), let start = line.range(of: "Test ") {
        let afterTest = String(line[start.upperBound...])
        let parts = afterTest.components(separatedBy: " recorded an issue at ")
        let name = parts.first ?? "test"
        let rest = parts.count > 1 ? parts[1] : ""
        let location = rest.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        let file = location.first.map(String.init)
        let lineNumber = location.count > 1 ? Int(location[1]) : nil
        let message = location.count > 3 ? String(location[3]).trimmingCharacters(in: .whitespaces) : rest
        if seen.insert("\(name)|\(message)").inserted {
          failures.append(Failure(test: name, file: file, line: lineNumber, message: message))
        }
        continue
      }
      // swift-testing totals: "✔ Test run with 12 tests in 3 suites passed after 0.1 seconds." or
      // "✘ Test run with 12 tests in 3 suites failed after … with 2 issues."
      if line.contains("Test run with "), let n = Self.number(after: "Test run with ", in: line) {
        if !countedTesting { executed += n; countedTesting = true }
        if line.contains(" failed "), let issues = Self.number(after: " with ", in: line.components(separatedBy: " failed ").last ?? "") {
          failed += min(issues, n)
        }
      }
    }
    let bundles = sawBundle ? bundleTotal : largest
    executed += bundles.executed
    failed += bundles.failed
    skipped += bundles.skipped
    let diagnostics = AgentDiagnostic.parse(output, root: root).filter { $0.severity == "error" && !$0.message.hasPrefix("-[") }
    let buildFailed = status != 0 && executed == 0 && !diagnostics.isEmpty
    let tail = (status != 0 && failures.isEmpty) ? Array(lines.suffix(40)) : []
    return AgentTestReport(executed: executed, failed: failed, skipped: skipped, failures: failures,
                           buildFailed: buildFailed, diagnostics: diagnostics, cancelled: cancelled, status: status, seconds: seconds, tail: tail)
  }

  /// "Executed 24 tests, with 3 tests skipped and 1 failure (0 unexpected) in …" → (24, 1, 3).
  static func xctestCounts(_ line: String) -> (executed: Int, failed: Int, skipped: Int)? {
    guard let executed = number(after: "Executed ", in: line) else { return nil }
    let skipped = number(before: " skipped", in: line) ?? 0
    let failed = number(before: " failure", in: line) ?? 0
    return (executed, failed, skipped)
  }

  static func number(after marker: String, in line: some StringProtocol) -> Int? {
    guard let range = line.range(of: marker) else { return nil }
    let digits = line[range.upperBound...].prefix { $0.isNumber }
    return Int(digits)
  }

  /// The number in front of the first word before `marker`: "3 tests skipped" with " skipped" → 3.
  static func number(before marker: String, in line: String) -> Int? {
    guard let range = line.range(of: marker) else { return nil }
    var head = Substring(line[..<range.lowerBound])
    if head.hasSuffix(" tests") { head = head.dropLast(6) } else if head.hasSuffix(" test") { head = head.dropLast(5) }
    let digits = head.reversed().prefix { $0.isNumber }
    return digits.isEmpty ? nil : Int(String(digits.reversed()))
  }

  public var value: AutomationValue {
    var value: [String: AutomationValue] = [
      "passed": .bool(passed), "executed": .number(Double(executed)), "failed": .number(Double(max(failed, failures.count))),
      "skipped": .number(Double(skipped)), "seconds": .number((seconds * 10).rounded() / 10),
      "failures": .array(failures.prefix(30).map(\.value)),
    ]
    if buildFailed {
      value["buildFailed"] = true
      value["diagnostics"] = .array(diagnostics.prefix(30).map(\.value))
    }
    if cancelled { value["cancelled"] = true }
    if !tail.isEmpty { value["tail"] = .string(tail.joined(separator: "\n")) }
    return .object(value)
  }

  public var summary: String {
    if cancelled { return "stopped" }
    if buildFailed { return "build failed: \(diagnostics.count) error\(diagnostics.count == 1 ? "" : "s")" }
    let failedCount = max(failed, failures.count)
    return failedCount == 0 ? "\(executed) passed" : "\(failedCount) of \(executed) failed"
  }
}

// MARK: - Test selection

/// Which test suites a change can break, by the files it touched: path prefixes → `swift test`
/// filters, the "UI tests" table of the project's CLAUDE.md kept as data. The first rule whose
/// prefix a file has decides that file; the filters of every file are run together.
public struct AgentTestSelection: Sendable, Equatable {
  public struct Rule: Sendable, Equatable {
    public var prefix: String
    public var filters: [String]

    public init(_ prefix: String, _ filters: [String]) {
      self.prefix = prefix
      self.filters = filters
    }
  }

  public var rules: [Rule]

  public init(rules: [Rule]) { self.rules = rules }

  /// The filters for `files`. A test file with no rule of its own runs its target
  /// (`Tests/<Target>/…` → `^<Target>\.`).
  public func filters(for files: [String]) -> [String] {
    var result: [String] = []
    for file in files {
      var found = rules.first(where: { file.hasPrefix($0.prefix) })?.filters
      if found == nil, file.hasPrefix("Tests/"), let target = file.split(separator: "/").dropFirst().first, file.split(separator: "/").count > 2 {
        found = ["^\(target)\\."]
      }
      for filter in found ?? [] where !result.contains(filter) { result.append(filter) }
    }
    return result
  }
}

extension AgentChat {
  /// The project-relative files this chat's turns edited with Edit or Write, oldest first.
  public var editedFiles: [String] {
    var files: [String] = []
    for turn in turns {
      for key in (turn.checkpoint?.files ?? [:]).keys.sorted() where !files.contains(key) { files.append(key) }
    }
    return files
  }
}

private extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}
