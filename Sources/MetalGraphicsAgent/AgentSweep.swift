import AppGraph
import Foundation
import MetalGraphicsAutomationProtocol

// MARK: - Model

/// A saved sweep: a prompt run over the items of a query in batches. The app lists its templates and the items of each.
public struct AgentSweepTemplate: Codable, Equatable, Sendable {
  public var id: String
  public var title: String
  public var prompt: String
  public var batch: Int

  public init(id: String, title: String, prompt: String, batch: Int) {
    self.id = id
    self.title = title
    self.prompt = prompt
    self.batch = batch
  }
}

/// One thing a sweep found about an item.
public struct AgentSweepFinding: Codable, Equatable, Sendable {
  public enum Severity: String, Codable, Sendable { case info, warning, error, needsCheck }
  public var item: AgentReference
  public var severity: Severity
  public var note: String

  public init(item: AgentReference, severity: Severity, note: String) {
    self.item = item
    self.severity = severity
    self.note = note
  }
}

/// A sweep's state, kept in its chat (`AgentChat.sweep`).
public struct AgentSweepRun: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable { case running, paused, cancelled, finished, failed }
  public var id = UUID()
  public var title: String
  public var prompt: String
  public var items: [AgentReference]
  public var batch: Int
  public var done = 0
  public var budgetUSD: Double?
  public var maxTurns: Int?
  public var spentUSD = 0.0
  public var turns = 0
  public var state: State = .running
  public var failure: String?
  public var findings: [AgentSweepFinding] = []
  public var reportPath: String?

  public init(id: UUID = UUID(), title: String, prompt: String, items: [AgentReference], batch: Int, done: Int = 0,
              budgetUSD: Double? = nil, maxTurns: Int? = nil, spentUSD: Double = 0, turns: Int = 0, state: State = .running,
              failure: String? = nil, findings: [AgentSweepFinding] = [], reportPath: String? = nil) {
    self.id = id
    self.title = title
    self.prompt = prompt
    self.items = items
    self.batch = batch
    self.done = done
    self.budgetUSD = budgetUSD
    self.maxTurns = maxTurns
    self.spentUSD = spentUSD
    self.turns = turns
    self.state = state
    self.failure = failure
    self.findings = findings
    self.reportPath = reportPath
  }
}

// MARK: - Read-only host

/// A sweep's host: the base host's read-only tools only, plus sweep_report, whose findings go to `report`.
@MainActor
public final class AgentSweepHost: AgentSessionHost {
  public static let reportTool = "sweep_report"
  /// Tools that wait for the user or end the turn with a proposal: nobody is there to answer them in a sweep.
  private static let interactive: Set<String> = ["ask_user", "propose_plan", "propose_change"]
  /// Effects a sweep may use: reads, moving what is shown (selecting the story to look at) and processes that
  /// check (a headless app for parity, tests); never a document or a file.
  static let allowed: Set<AgentToolEffect> = [.readOnly, .view, .process]

  public let base: AgentSessionHost
  private let report: @MainActor ([AgentSweepFinding]) -> Void

  public init(base: AgentSessionHost, report: @escaping @MainActor ([AgentSweepFinding]) -> Void) {
    self.base = base
    self.report = report
  }

  public var appName: String { base.appName }
  public var graph: AppGraphSession? { base.graph }
  public var projectRoot: URL? { base.projectRoot }

  public var launchProfile: AgentLaunchProfile {
    var profile = base.launchProfile
    profile.builtIns = ["Read", "Glob", "Grep"]
    return profile
  }

  public var systemPrompt: String {
    base.systemPrompt + "\n\nThis is a sweep: review the items you are given and report findings with sweep_report. Never change anything: you may move what is shown (select a story, a camera) and run checks, not edit."
  }

  public var catalog: AgentToolCatalog {
    typealias S = AgentSchema
    var catalog = base.catalog
    catalog.definitions = catalog.definitions.filter { Self.allowed.contains($0.effect) && !Self.interactive.contains($0.name) }
    catalog.definitions.append(AgentToolDefinition(
      name: Self.reportTool,
      description: "Report findings for the items reviewed in this batch. Call it once per batch, with an empty list when nothing is wrong. Use needsCheck when confirming would need a change.",
      schema: S.object(["findings": ["type": "array",
                                     "items": S.object(["uri": S.string, "severity": S.oneOf(["info", "warning", "error", "needsCheck"]),
                                                        "note": S.string], required: ["uri", "severity", "note"])]],
                       required: ["findings"]),
      effect: .readOnly))
    return catalog
  }

  public func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    if tool == Self.reportTool {
      var findings: [AgentSweepFinding] = []
      for entry in arguments["findings"].array ?? [] {
        guard let uri = entry["uri"].string, let item = AgentReference.parse(uri),
              let severity = entry["severity"].string.flatMap(AgentSweepFinding.Severity.init(rawValue:)) else { continue }
        findings.append(AgentSweepFinding(item: item, severity: severity, note: entry["note"].string ?? ""))
      }
      report(findings)
      return .text("Recorded \(findings.count) findings.")
    }
    guard let effect = base.catalog.definition(tool)?.effect, Self.allowed.contains(effect), !Self.interactive.contains(tool) else {
      return .text("Sweeps never change a document or a file.", isError: true)
    }
    return await base.call(tool, arguments: arguments, turn: turn)
  }

  public func turnContext(chat: AgentChat, turn: AgentTurnInfo?) -> AutomationValue { base.turnContext(chat: chat, turn: turn) }
  public func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    await base.snapshot(reference, chat: chat)
  }
  public func summary(_ tool: String, _ arguments: AutomationValue) -> String {
    tool == Self.reportTool ? "\((arguments["findings"].array ?? []).count) findings" : base.summary(tool, arguments)
  }
  public func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String { base.approvalTitle(tool, arguments) }
  public func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint? { base.beginTurn(turn, store: store) }
  public func endTurn(_ turn: AgentTurnInfo, status: AgentTurnStatus) -> Bool { base.endTurn(turn, status: status) }
  public func canUndo(group: UUID) -> Bool { base.canUndo(group: group) }
  public func undo(group: UUID) -> Bool { base.undo(group: group) }
  public func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {
    try base.rewind(chat: chat, to: checkpoint, fromTurn: number)
  }
  public func revertDiff(_ diff: AgentDiffRecord) throws { try base.revertDiff(diff) }
  public func previewChange(kind: String, arguments: AutomationValue) throws -> AutomationValue {
    try base.previewChange(kind: kind, arguments: arguments)
  }
  public func applyChange(_ change: AgentChangeProposal) throws { try base.applyChange(change) }
  public func captureState() throws -> AutomationValue { try base.captureState() }
  public func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws { try base.restoreState(state, turn: turn) }
  public func graphSummary(since key: String?, label: String) async -> String? { await base.graphSummary(since: key, label: label) }
  public func graphRecord(_ key: String) async { await base.graphRecord(key) }
  public func graphTool(_ name: String, _ arguments: AutomationValue, chatID: UUID) async throws -> AgentToolOutcome {
    try await base.graphTool(name, arguments, chatID: chatID)
  }
  public func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] {
    base.expectedChecks(changedFiles: changedFiles, items: items)
  }
  public var sweepTemplates: [AgentSweepTemplate] { base.sweepTemplates }
  public func sweepItems(template id: String) -> [AgentReference] { base.sweepItems(template: id) }
}

// MARK: - Sweeper

/// Runs sweeps on a session of their own (one turn at a time): batch after batch, each a turn that reports findings,
/// until the items are done, the budget is spent, or it is paused or cancelled; then writes the report.
@MainActor
public final class AgentSweeper {
  public let store: AgentChatStore
  /// Run id → chat id.
  public private(set) var runs: [UUID: UUID] = [:]
  public var onChange: (@MainActor () -> Void)?

  private let base: AgentSessionHost
  private let environment: [String: String]
  private let transportFactory: AgentTransportFactory
  private var sweepHost: AgentSweepHost?
  private var sessionStorage: AgentSession?
  /// The run whose turn is running: where `sweep_report` findings go.
  private var current: UUID?
  /// Bumped by pause, resume and cancel: a loop of an older epoch ends.
  private var epochs: [UUID: Int] = [:]
  /// How many findings a run had as its running batch began (a paused batch is redone, so its findings are dropped).
  private var batchStart: [UUID: Int] = [:]

  public init(base: AgentSessionHost, store: AgentChatStore, environment: [String: String] = ProcessInfo.processInfo.environment,
              transportFactory: @escaping AgentTransportFactory = { ClaudeCLITransport() }) {
    self.base = base
    self.store = store
    self.environment = environment
    self.transportFactory = transportFactory
  }

  private var session: AgentSession {
    if let sessionStorage { return sessionStorage }
    let host = AgentSweepHost(base: base) { [weak self] findings in self?.record(findings) }
    sweepHost = host // the session holds its host unowned
    let session = AgentSession(store: store, host: host, environment: environment, transportFactory: transportFactory)
    sessionStorage = session
    return session
  }

  public func run(_ id: UUID) -> AgentSweepRun? { runs[id].flatMap { store.chat($0)?.sweep } }

  // MARK: Starting

  @discardableResult
  public func start(template: AgentSweepTemplate, items: [AgentReference], budgetUSD: Double?, maxTurns: Int?) throws -> UUID {
    try start(title: template.title, prompt: template.prompt, items: items, batch: template.batch, budgetUSD: budgetUSD, maxTurns: maxTurns)
  }

  @discardableResult
  public func start(title: String, prompt: String, items: [AgentReference], batch: Int, budgetUSD: Double?, maxTurns: Int?) throws -> UUID {
    guard !items.isEmpty else { throw AutomationError.invalid("A sweep needs at least one item.") }
    guard batch >= 1 else { throw AutomationError.invalid("A sweep's batch must be at least 1.") }
    guard !runs.keys.contains(where: { run($0)?.state == .running }) else {
      throw AutomationError.invalid("A sweep is already running: pause or cancel it first.")
    }
    // `newChat` reuses an untouched selected chat (and selects what it returns): the user keeps theirs, see `leaveSelection`.
    let previous = store.selectedChatID
    let chatID = store.newChat()
    if chatID != previous { store.select(previous) }
    let sweep = AgentSweepRun(title: title, prompt: prompt, items: items, batch: batch, budgetUSD: budgetUSD, maxTurns: maxTurns)
    store.update(chatID) { chat in
      chat.sweep = sweep
      chat.customTitle = "Sweep: \(title)"
    }
    runs[sweep.id] = chatID
    launch(sweep.id)
    onChange?()
    return sweep.id
  }

  // MARK: Pause, resume, cancel

  public func pause(_ id: UUID) {
    guard run(id)?.state == .running else { return }
    epochs[id, default: 0] += 1
    if let start = batchStart[id] { update(id) { $0.findings = Array($0.findings.prefix(start)) } }
    update(id) { $0.state = .paused }
    stopTurn(of: id)
  }

  public func resume(_ id: UUID) {
    guard run(id)?.state == .paused, !runs.keys.contains(where: { run($0)?.state == .running }) else { return }
    epochs[id, default: 0] += 1
    update(id) { $0.state = .running }
    launch(id)
  }

  public func cancel(_ id: UUID) {
    guard let run = run(id), run.state == .running || run.state == .paused else { return }
    epochs[id, default: 0] += 1
    update(id) { $0.state = .cancelled }
    stopTurn(of: id)
    writeReport(id)
  }

  private func stopTurn(of id: UUID) {
    if let chatID = runs[id], session.runningChatID == chatID { session.stop() }
  }

  // MARK: The loop

  private func launch(_ id: UUID) {
    let epoch = epochs[id, default: 0]
    current = id
    Task { @MainActor [weak self] in await self?.loop(id, epoch: epoch) }
  }

  private func live(_ id: UUID, _ epoch: Int) -> AgentSweepRun? {
    guard epochs[id, default: 0] == epoch, let run = run(id), run.state == .running else { return nil }
    return run
  }

  private func loop(_ id: UUID, epoch: Int) async {
    guard let chatID = runs[id] else { return }
    // A turn of an earlier loop (stopped by pause) may still be ending.
    while session.isRunning, session.runningChatID == chatID { try? await Task.sleep(nanoseconds: 20_000_000) }
    while let run = live(id, epoch) {
      if run.done >= run.items.count { return end(id, state: .finished, failure: nil) }
      if let budget = run.budgetUSD, run.spentUSD >= budget { return end(id, state: .finished, failure: "budget reached") }
      if let limit = run.maxTurns, run.turns >= limit { return end(id, state: .finished, failure: "turn limit reached") }
      let batch = Array(run.items[run.done..<min(run.done + run.batch, run.items.count)])
      let text = run.prompt + "\n\nItems:\n" + batch.map { "- " + AgentAction.link($0) }.joined(separator: "\n")
        + "\n\nCall sweep_report once with your findings for these items."
      batchStart[id] = run.findings.count
      let turnsBefore = store.chat(chatID)?.turns.count ?? 0
      do {
        try await session.send(.init(text: text, references: batch), chat: chatID)
      } catch {
        guard live(id, epoch) != nil else { return }
        return end(id, state: .failed, failure: (error as? LocalizedError)?.errorDescription ?? "\(error)")
      }
      leaveSelection(of: chatID)
      // The pause or cancel came while the turn was starting.
      if live(id, epoch) == nil { stopTurn(of: id) }
      while session.isRunning, session.runningChatID == chatID { try? await Task.sleep(nanoseconds: 20_000_000) }
      let turn = store.chat(chatID).flatMap { $0.turns.count > turnsBefore ? $0.turns.last : nil }
      update(id) { run in
        run.spentUSD += turn?.costUSD ?? 0
        run.turns += 1
        if let turn, turn.status == .completed, self.epochs[id, default: 0] == epoch, run.state == .running {
          run.done = min(run.items.count, run.done + batch.count)
        }
      }
      guard live(id, epoch) != nil else { return }
      if turn?.status != .completed {
        return end(id, state: .failed, failure: turn?.status == .failed ? "A batch failed." : "A batch did not finish.")
      }
    }
  }

  /// The sweep chat reused the user's untouched selected chat: now that it has a turn, they get a fresh one.
  private func leaveSelection(of chatID: UUID) {
    if store.selectedChatID == chatID { store.newChat() }
  }

  private func end(_ id: UUID, state: AgentSweepRun.State, failure: String?) {
    update(id) {
      $0.state = state
      $0.failure = failure
    }
    if current == id { current = nil }
    writeReport(id)
  }

  /// Adds findings to the run whose turn is running.
  private func record(_ findings: [AgentSweepFinding]) {
    guard let id = current, run(id)?.state == .running else { return }
    update(id) { $0.findings += findings }
  }

  private func update(_ id: UUID, _ body: (inout AgentSweepRun) -> Void) {
    guard let chatID = runs[id] else { return }
    store.update(chatID) { chat in
      guard var sweep = chat.sweep else { return }
      body(&sweep)
      chat.sweep = sweep
    }
    onChange?()
  }

  // MARK: Report

  private func writeReport(_ id: UUID) {
    guard let run = run(id) else { return }
    if current == id { current = nil }
    let folder = store.directory.appendingPathComponent("reports", isDirectory: true)
    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.dateFormat = "yyyy-MM-dd-HHmm"
    let safeTitle = run.title.map { "/:\\".contains($0) ? "-" : String($0) }.joined()
    let base = "\(stamp.string(from: Date())) \(safeTitle)"
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var url = folder.appendingPathComponent(base + ".md")
      var number = 2
      while FileManager.default.fileExists(atPath: url.path) {
        url = folder.appendingPathComponent("\(base) \(number).md")
        number += 1
      }
      try Self.markdown(run).write(to: url, atomically: true, encoding: .utf8)
      update(id) { $0.reportPath = url.path }
    } catch {
      // The report is a convenience: the findings stay in the chat.
    }
  }

  /// The report of a run: its numbers and its findings by severity.
  public static func markdown(_ run: AgentSweepRun) -> String {
    var text = "# \(run.title)\n\n"
    text += "- Items: \(run.items.count)\n- Done: \(run.done)\n- Turns: \(run.turns)\n"
    text += "- Spent: $" + String(format: "%.2f", run.spentUSD) + "\n"
    text += "- State: \(run.state.rawValue)" + (run.failure.map { " (\($0))" } ?? "") + "\n"
    let groups: [(AgentSweepFinding.Severity, String)] = [(.error, "Errors"), (.warning, "Warnings"), (.needsCheck, "Needs check"), (.info, "Info")]
    for (severity, heading) in groups {
      let found = run.findings.filter { $0.severity == severity }
      guard !found.isEmpty else { continue }
      text += "\n## \(heading) (\(found.count))\n\n"
      for finding in found {
        let label = finding.item.segments.last.flatMap { $0.isEmpty ? nil : $0 } ?? finding.item.kind.rawValue
        text += "- [\(label)](\(finding.item.uri)): \(finding.note)\n"
      }
    }
    if run.findings.isEmpty { text += "\nNo findings.\n" }
    return text
  }
}
