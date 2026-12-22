import Foundation
import MetalGraphicsAutomationProtocol

public struct CheckResult: Codable, Sendable {
  public enum Status: String, Codable, Sendable { case passed, failed, skipped }
  public var name: String
  public var status: Status
  public var message: String?
  public var milliseconds: Double
  public var steps: [StepLog] = []
  /// Files kept for a failure: the capture, the element tree.
  public var artifacts: [String] = []
}

public struct SuiteReport: Codable, Sendable {
  public struct Profile: Codable, Sendable {
    public var launchSeconds = 0.0
    public var isolationSeconds = 0.0
    public var isolations = 0
    public var requests = 0
    public var requestSeconds = 0.0
    public var framesStepped = 0.0
  }
  public var app: String
  public var backend: SmokeContext.Backend
  public var workers: Int
  public var results: [CheckResult]
  public var auditProblems: [String] = []
  public var auditNotes: [String] = []
  public var seconds: Double
  public var profile: Profile
  public var failures: Int { results.filter { $0.status == .failed }.count }
}

public struct SmokeOptions: Sendable {
  public var strict = false
  public var output: URL?
  /// Only checks whose name contains this (the idle check, freshness and audit always run).
  public var filter: String?
  public var workers = 1
  /// A new copy of the app for every check instead of `state.restore` of the first launch.
  public var fresh = false
  public var batching = true
  /// Seconds to wait after every step, so a live run can be watched; each step is then a request
  /// of its own (`--watch`).
  public var pace: Double = 0
  /// Told each check and step as it starts (`--watch`).
  public var narrate: (@Sendable (String) -> Void)?
  public init() {}
}

/// Runs suites: the idle check first, the checks spread over the workers, each from a fresh copy
/// (or the first launch's saved state), then the freshness check and the audit.
public enum SmokeRunner {
  public static let idleCheck = "goes idle when left alone"
  public static let freshnessCheck = "a fresh copy matches the first launch"
  public static let auditCheck = "audit"
  /// What `audit` finds that is a problem (warned, or failed with `strict`); the rest are notes.
  static let problemKinds: Set<String> = ["unlabeled", "clipped", "overlap"]

  // MARK: A whole suite

  public static func run(_ suite: SmokeSuite, options: SmokeOptions, makeDriver: @Sendable () -> any SmokeDriver) async -> SuiteReport {
    let started = ProcessInfo.processInfo.systemUptime
    let workerCount = max(1, options.workers)
    let drivers = (0 ..< workerCount).map { _ in makeDriver() }
    let context = drivers[0].context
    let all = suite.checks(for: context).enumerated().filter { pair in
      options.filter.map { pair.element.name.localizedCaseInsensitiveContains($0) } ?? true
    }
    var results: [Int: CheckResult] = [:]
    var chains: [[(Int, SmokeCheck)]] = []
    for (index, check) in all {
      guard check.needs.isSubset(of: context.capabilities) else {
        let missing = check.needs.subtracting(context.capabilities).map(\.rawValue).sorted().joined(separator: ", ")
        results[index] = CheckResult(name: check.name, status: .skipped, message: "needs \(missing): run it with `swift run Smoke`", milliseconds: 0)
        continue
      }
      if check.continuesFromPrevious, !chains.isEmpty { chains[chains.count - 1].append((index, check)) } else { chains.append([(index, check)]) }
    }
    let queue = ChainQueue(chains)
    // Live, a restore cannot close the windows a check opened: a fresh copy instead.
    let restore = context.backend == .mcp && !context.live && !options.fresh && suite.isolation == .restore

    let outcomes = await withTaskGroup(of: WorkerOutcome.self) { group in
      for (worker, driver) in drivers.enumerated() {
        group.addTask {
          await runWorker(worker, driver: driver, suite: suite, options: options, queue: queue, restore: restore)
        }
      }
      var outcomes: [WorkerOutcome] = []
      for await outcome in group { outcomes.append(outcome) }
      return outcomes
    }
    var report = SuiteReport(app: suite.app, backend: context.backend, workers: workerCount, results: [], seconds: 0, profile: .init())
    var head: [CheckResult] = [], tail: [CheckResult] = []
    for outcome in outcomes {
      for (index, result) in outcome.results { results[index] = result }
      head += outcome.head
      tail += outcome.tail
      report.auditProblems += outcome.auditProblems
      report.auditNotes += outcome.auditNotes
      report.profile.launchSeconds += outcome.profile.launchSeconds
      report.profile.isolationSeconds += outcome.profile.isolationSeconds
      report.profile.isolations += outcome.profile.isolations
      report.profile.requests += outcome.profile.requests
      report.profile.requestSeconds += outcome.profile.requestSeconds
      report.profile.framesStepped += outcome.profile.framesStepped
    }
    if !report.auditProblems.isEmpty, options.strict {
      tail.append(CheckResult(name: auditCheck, status: .failed, message: "\(report.auditProblems.count) layout problem(s)", milliseconds: 0))
    }
    report.results = head + results.keys.sorted().compactMap { results[$0] } + tail
    report.seconds = ProcessInfo.processInfo.systemUptime - started
    return report
  }

  private struct WorkerOutcome: Sendable {
    var results: [(Int, CheckResult)] = []
    var head: [CheckResult] = []
    var tail: [CheckResult] = []
    var auditProblems: [String] = []
    var auditNotes: [String] = []
    var profile = SuiteReport.Profile()
  }

  private static func runWorker(
    _ worker: Int, driver: any SmokeDriver, suite: SmokeSuite, options: SmokeOptions, queue: ChainQueue, restore: Bool
  ) async -> WorkerOutcome {
    var outcome = WorkerOutcome()
    let session = SmokeSession(driver: driver)
    session.outputFolder = options.output
    let launchStart = ProcessInfo.processInfo.systemUptime
    do {
      try await driver.launch(app: suite.app, arguments: suite.launch)
      try await session.refreshWindow()
    } catch {
      outcome.head.append(CheckResult(name: "launch" + (worker > 0 ? " (worker \(worker + 1))" : ""), status: .failed, message: "\(error)", milliseconds: 0))
      await driver.close()
      return outcome
    }
    outcome.profile.launchSeconds = ProcessInfo.processInfo.systemUptime - launchStart
    var first: AutomationValue?
    if worker == 0 {
      outcome.head.append(await timed(idleCheck) { try await checkIdle(session) })
      first = try? await snapshot(session, suite: suite)
    }
    var pristine: String?
    if restore { pristine = try? await session.call("state", ["action": "save"])["path"].string }
    var dirty = false
    while let chain = await queue.next() {
      if dirty {
        let start = ProcessInfo.processInfo.systemUptime
        do { try await isolate(session, pristine: pristine) }
        catch {
          for (index, check) in chain {
            outcome.results.append((index, CheckResult(name: check.name, status: .failed, message: "could not start from a fresh copy: \(error)", milliseconds: 0)))
          }
          continue
        }
        outcome.profile.isolationSeconds += ProcessInfo.processInfo.systemUptime - start
        outcome.profile.isolations += 1
      }
      for (index, check) in chain {
        options.narrate?("\(suite.app) › \(check.name)")
        outcome.results.append((index, await run(check, in: session, batching: options.batching, pace: options.pace, narrate: options.narrate)))
      }
      dirty = true
    }
    if worker == 0 {
      outcome.tail.append(await timed(freshnessCheck) {
        guard let first else { throw SmokeFailure("no snapshot of the first launch") }
        if dirty { try await isolate(session, pristine: pristine) }
        try compare(first, try await snapshot(session, suite: suite))
      })
      if let (problems, notes) = try? await audit(session) {
        outcome.auditProblems = problems
        outcome.auditNotes = notes
      }
    }
    outcome.profile.requests = session.calls
    outcome.profile.requestSeconds = session.callSeconds
    outcome.profile.framesStepped = session.framesStepped
    await driver.close()
    return outcome
  }

  // MARK: One check

  /// Runs one check on the session as it is. A failure keeps a capture and the element tree in
  /// the session's output folder.
  public static func run(
    _ check: SmokeCheck, in session: SmokeSession, batching: Bool = true, pace: Double = 0, narrate: (@Sendable (String) -> Void)? = nil
  ) async -> CheckResult {
    let start = ProcessInfo.processInfo.systemUptime
    var result = CheckResult(name: check.name, status: .passed, milliseconds: 0)
    let executor = StepExecutor(session: session, batching: batching && pace <= 0)
    executor.pace = pace
    executor.narrate = narrate
    do {
      switch check.body {
      case .scenario(let steps): try await executor.run(steps)
      case .swift(let body): try await body(session)
      }
    } catch {
      result.status = .failed
      result.message = "\(error)"
      result.artifacts = await keepFailure(check.name, session: session)
    }
    result.steps = executor.log
    result.milliseconds = StepExecutor.ms(since: start)
    return result
  }

  /// One named check of a suite on a new copy of the app, built-ins included: what a
  /// parameterized test runs. The driver is launched and closed here.
  public static func runOne(named name: String, of suite: SmokeSuite, driver: any SmokeDriver, output: URL? = nil) async -> CheckResult {
    let result = await runOneOpen(named: name, of: suite, driver: driver, output: output)
    await driver.close()
    return result
  }

  private static func runOneOpen(named name: String, of suite: SmokeSuite, driver: any SmokeDriver, output: URL?) async -> CheckResult {
    let session = SmokeSession(driver: driver)
    session.outputFolder = output
    do {
      try await driver.launch(app: suite.app, arguments: suite.launch)
      try await session.refreshWindow()
    } catch {
      return CheckResult(name: name, status: .failed, message: "launch: \(error)", milliseconds: 0)
    }
    let checks = suite.checks(for: driver.context)
    switch name {
    case idleCheck:
      return await timed(name) { try await checkIdle(session) }
    case auditCheck:
      return await timed(name) {
        let (problems, _) = try await audit(session)
        try expect(problems.isEmpty, "\(problems.count) layout problem(s):\n" + problems.prefix(12).map { "    " + $0 }.joined(separator: "\n"))
      }
    case freshnessCheck:
      // The first launch, then every check, then a fresh copy: it must look like the first.
      return await timed(name) {
        let first = try await snapshot(session, suite: suite)
        for check in checks where check.needs.isSubset(of: driver.context.capabilities) {
          _ = await run(check, in: session)
        }
        try await isolate(session, pristine: nil)
        try compare(first, try await snapshot(session, suite: suite))
      }
    default:
      guard let check = checks.first(where: { $0.name == name }) else {
        return CheckResult(name: name, status: .failed, message: "no check named “\(name)”", milliseconds: 0)
      }
      return await run(check, in: session)
    }
  }

  // MARK: Built-ins

  static func checkIdle(_ session: SmokeSession) async throws {
    let result = try await session.perf(duration: 0.5)
    try expect(result["idle"].bool == true, "still busy after 0.5 s alone: \(result["windows"].compact.prefix(300))")
  }

  static func audit(_ session: SmokeSession) async throws -> ([String], [String]) {
    let issues = try await session.call("audit", ["limit": 200])["issues"].array ?? []
    func line(_ issue: AutomationValue) -> String {
      let bounds = issue["bounds"]
      let at = bounds == .null ? "" : " at (\(Int(bounds["x"].number ?? 0)), \(Int(bounds["y"].number ?? 0)))"
      return "\(issue["kind"].string ?? ""): \(issue["label"].string ?? issue["type"].string ?? "")\(at): \(issue["detail"].string ?? "")"
    }
    let problems = issues.filter { problemKinds.contains($0["kind"].string ?? "") }.map(line)
    let notes = issues.filter { !problemKinds.contains($0["kind"].string ?? "") }.map(line)
    return (problems, notes)
  }

  static func isolate(_ session: SmokeSession, pristine: String?) async throws {
    if let pristine { try await session.call("state", ["action": "restore", "path": .string(pristine)]) }
    else { try await session.driver.fresh() }
    try await session.refreshWindow()
  }

  /// The app's state as its `*.inspect` commands and its main window's visible elements tell it,
  /// without what changes on its own (revisions, clocks, IDs).
  static func snapshot(_ session: SmokeSession, suite: SmokeSuite) async throws -> AutomationValue {
    var state: [String: AutomationValue] = [:]
    var names = suite.stateCommands
    if names.isEmpty { names = try await session.commands().filter { $0.hasSuffix(".inspect") }.sorted() }
    for name in names {
      let result = try await session.attempt("command", ["name": .string(name), "arguments": [:], "changes": false])
      if result["error"] == .null { state[name] = normalized(result) }
    }
    let elements = try await session.elements().filter { $0["visible"].bool ?? true }.map { element -> AutomationValue in
      normalized(["label": element["label"], "type": element["type"], "value": element["value"], "selected": element["selected"]])
    }
    state["elements"] = .array(elements.sorted { $0.compact < $1.compact })
    return .object(state)
  }

  static let volatileKeys: Set<String> = [
    "revision", "automationRevision", "time", "frames", "idle", "completion", "id", "registrationID", "cameraRevision",
    "seconds", "polls", "milliseconds", "gpuMilliseconds", "pid", "session", "path", "directory", "log", "createdAt", "updatedAt", "modified", "date", "settled",
  ]

  static func normalized(_ value: AutomationValue) -> AutomationValue {
    switch value {
    case .object(let fields):
      // Keys that are generated IDs (a viewport's) become `<id>`, numbered in their order.
      var object: [String: AutomationValue] = [:]
      var generated = 0
      for key in fields.keys.sorted() where !volatileKeys.contains(key) {
        var name = key
        if isGeneratedID(key) { name = generated == 0 ? "<id>" : "<id>\(generated)"; generated += 1 }
        object[name] = normalized(fields[key]!)
      }
      return .object(object)
    case .array(let items): return .array(items.map(normalized))
    case .string(let text):
      if UUID(uuidString: text) != nil || isGeneratedID(text) { return "<id>" }
      if text.range(of: #"^[0-9A-Fa-f-]{8,}:e\d+$"#, options: .regularExpression) != nil { return "<element>" }
      // Measured times in labels ("GPU 27.21 ms", "60 fps") differ from frame to frame, and read
      // "GPU —" until the first one is measured.
      let timed = text.replacingOccurrences(of: #"\d+(\.\d+)?\s?(ms|µs|fps)\b"#, with: "<time>", options: .regularExpression)
        .replacingOccurrences(of: #"(?<=GPU )—"#, with: "<time>", options: .regularExpression)
      return .string(timed)
    default: return value
    }
  }

  /// A UUID, or a short random hex ID (`4ff2bdff`) a new copy of the app picks afresh.
  static func isGeneratedID(_ text: String) -> Bool {
    UUID(uuidString: text) != nil || (text.count == 8 && text.range(of: #"^[0-9a-f]{8}$"#, options: .regularExpression) != nil)
  }

  static func compare(_ first: AutomationValue, _ second: AutomationValue) throws {
    var differences: [String] = []
    func walk(_ a: AutomationValue, _ b: AutomationValue, _ path: String) {
      guard differences.count < 8 else { return }
      switch (a, b) {
      case (.object(let x), .object(let y)):
        for key in Set(x.keys).union(y.keys).sorted() { walk(x[key] ?? .null, y[key] ?? .null, path.isEmpty ? key : path + "." + key) }
      case (.array(let x), .array(let y)) where x.count == y.count:
        for (i, pair) in zip(x, y).enumerated() { walk(pair.0, pair.1, "\(path)[\(i)]") }
      default:
        if a != b { differences.append("\(path): first \(a.compact.prefix(120)), now \(b.compact.prefix(120))") }
      }
    }
    walk(first, second, "")
    try expect(differences.isEmpty, "state leaks from one check into the next:\n" + differences.map { "    " + $0 }.joined(separator: "\n"))
  }

  static func keepFailure(_ name: String, session: SmokeSession) async -> [String] {
    guard let folder = session.outputFolder else { return [] }
    var kept: [String] = []
    let base = SmokeSession.fileName(session.driver.context.backend.rawValue + "-" + name + "-failure")
    if let url = try? await session.capture(base) { kept.append(url.path) }
    if let elements = try? await session.elements() {
      let url = folder.appendingPathComponent(base + "-elements.json")
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      if (try? encoder.encode(AutomationValue.array(elements)).write(to: url)) != nil { kept.append(url.path) }
    }
    return kept
  }

  static func timed(_ name: String, _ body: () async throws -> Void) async -> CheckResult {
    let start = ProcessInfo.processInfo.systemUptime
    do {
      try await body()
      return CheckResult(name: name, status: .passed, milliseconds: StepExecutor.ms(since: start))
    } catch {
      return CheckResult(name: name, status: .failed, message: "\(error)", milliseconds: StepExecutor.ms(since: start))
    }
  }
}

/// The chains of checks not yet taken by a worker.
actor ChainQueue {
  private var chains: [[(Int, SmokeCheck)]]
  init(_ chains: [[(Int, SmokeCheck)]]) { self.chains = chains }
  func next() -> [(Int, SmokeCheck)]? { chains.isEmpty ? nil : chains.removeFirst() }
}
