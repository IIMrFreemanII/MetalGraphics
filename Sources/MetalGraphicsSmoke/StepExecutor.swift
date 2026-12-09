import Foundation
import MetalGraphicsAutomationProtocol

/// One step's line in a scenario's log.
public struct StepLog: Codable, Sendable {
  public var number: Int
  public var name: String
  public var passed: Bool
  public var milliseconds: Double
  public var note: String?
}

/// Runs a scenario's steps in order: runs of plain steps go in one `batch` request, `$refs` are
/// resolved as each step starts, `Defer` blocks run at the end (after a failure too), newest
/// first, and the first failure names its step.
final class StepExecutor: @unchecked Sendable {
  let session: SmokeSession
  private(set) var log: [StepLog] = []
  /// Off for `--profile` comparisons: every step a request of its own.
  var batching = true
  /// Seconds to wait after each step, so a live run can be watched.
  var pace: Double = 0
  /// Told each step as it starts.
  var narrate: (@Sendable (String) -> Void)?

  init(session: SmokeSession, batching: Bool = true) { self.session = session; self.batching = batching }

  func run(_ steps: [Step]) async throws {
    var refs: [String: AutomationValue] = [:]
    let known = try await session.commands()
    let unknown = Set(steps.flatMap(\.commandNames)).subtracting(known).sorted()
    if let name = unknown.first {
      let near = known.min { Self.distance($0, name) < Self.distance($1, name) }
      throw SmokeFailure("unknown command \(name)" + (near.map { Self.distance($0, name) <= 3 ? ", did you mean \($0)?" : "" } ?? "")
        + (unknown.count > 1 ? " (and \(unknown.dropFirst().joined(separator: ", ")))" : ""))
    }
    let total = steps.filter { $0.kind != .defer }.count
    var cleanups: [[Step]] = []
    var failure: Error?
    var number = 0
    var index = 0
    while index < steps.count {
      let step = steps[index]
      if step.kind == .defer { cleanups.append(step.children); index += 1; continue }
      var batch: [Step] = []
      var produced: Set<String> = []
      var next = index
      while batching, next < steps.count, Self.batchable(steps[next]), steps[next].refNames.isDisjoint(with: produced) {
        batch.append(steps[next])
        if let name = steps[next].saveAs { produced.insert(name) }
        next += 1
        if steps[next - 1].failsWith != nil { break }  // a batch stops at an error: it ends there
      }
      do {
        if batch.count >= 2 {
          try await runBatch(batch, first: number + 1, total: total, refs: &refs)
          number += batch.count
          index = next
        } else {
          number += 1
          narrate?("    \(number)/\(total) \(step.name)")
          let start = ProcessInfo.processInfo.systemUptime
          do {
            _ = try await perform(step, refs: &refs)
            log.append(StepLog(number: number, name: step.name, passed: true, milliseconds: Self.ms(since: start)))
            if pace > 0 { try? await Task.sleep(for: .seconds(pace)) }
          } catch {
            log.append(StepLog(number: number, name: step.name, passed: false, milliseconds: Self.ms(since: start), note: "\(error)"))
            throw SmokeFailure("step \(number)/\(total) \(step.name): \(error)")
          }
          index += 1
        }
      } catch {
        failure = error
        break
      }
    }
    for block in cleanups.reversed() {
      for step in block {
        narrate?("    cleanup: \(step.name)")
        let start = ProcessInfo.processInfo.systemUptime
        do {
          _ = try await perform(step, refs: &refs)
          log.append(StepLog(number: 0, name: "cleanup: " + step.name, passed: true, milliseconds: Self.ms(since: start)))
        } catch {
          log.append(StepLog(number: 0, name: "cleanup: " + step.name, passed: false, milliseconds: Self.ms(since: start), note: "\(error)"))
          if failure == nil { failure = SmokeFailure("cleanup \(step.name): \(error)") }
        }
      }
    }
    if let failure { throw failure }
  }

  // MARK: One step

  func perform(_ step: Step, refs: inout [String: AutomationValue]) async throws -> AutomationValue {
    let result: AutomationValue
    switch step.kind {
    case .act, .command, .menu:
      let (tool, arguments) = try request(for: step, refs: refs)
      result = try await session.attempt(tool, arguments)
    case .wait where step.condition?.kind == .command:
      result = try await poll(step.condition!, refs: refs)
    case .wait, .expect:
      result = try await session.attempt("wait", try waitArguments(step, refs: refs))
    case .capture:
      let url = try await session.capture(step.request["name"]?.string ?? "capture", window: step.request["window"]?.string)
      result = ["path": url.map { .string($0.path) } ?? .null]
    case .relaunch:
      result = try await session.call("relaunch", ["build": false])
      try await session.refreshWindow()
    case .custom:
      try await step.body?(session)
      result = [:]
    case .defer:
      result = [:]
    }
    try validate(step, result, refs: refs)
    if let name = step.saveAs { refs[name] = result }
    return result
  }

  private func runBatch(_ steps: [Step], first: Int, total: Int, refs: inout [String: AutomationValue]) async throws {
    var actions: [AutomationValue] = []
    for step in steps {
      if step.kind == .wait || step.kind == .expect {
        var arguments = try waitArguments(step, refs: refs)
        arguments["op"] = "wait"
        actions.append(.object(arguments))
      } else {
        var (tool, arguments) = try request(for: step, refs: refs)
        arguments["op"] = .string(tool)
        actions.append(.object(arguments))
      }
    }
    let start = ProcessInfo.processInfo.systemUptime
    let response = try await session.attempt("batch", [
      "actions": .array(actions), "changes": false,
      "window": session.window.map(AutomationValue.string) ?? .null,
    ])
    let elapsed = Self.ms(since: start)
    let results = response["results"].array ?? []
    let failedIndex = response["failedIndex"].number.map(Int.init)
    if failedIndex == nil, results.count < steps.count, response["error"] != .null {
      throw SmokeFailure("step \(first)/\(total) \(steps[0].name): batch failed: \(SmokeSession.describe(error: response["error"]))")
    }
    for (offset, step) in steps.enumerated() {
      let number = first + offset
      let note = offset == 0 ? "batch of \(steps.count)" : nil
      let result: AutomationValue
      if offset < results.count { result = results[offset] }
      else if offset == failedIndex { result = ["error": response["error"]] }
      else { break }
      do {
        try validate(step, result, refs: refs)
      } catch {
        log.append(StepLog(number: number, name: step.name, passed: false, milliseconds: offset == 0 ? elapsed : 0, note: "\(error)"))
        throw SmokeFailure("step \(number)/\(total) \(step.name): \(error)")
      }
      if let name = step.saveAs { refs[name] = result }
      log.append(StepLog(number: number, name: step.name, passed: true, milliseconds: offset == 0 ? elapsed : 0, note: note))
    }
  }

  // MARK: Requests

  private func request(for step: Step, refs: [String: AutomationValue]) throws -> (String, [String: AutomationValue]) {
    var arguments = try AutomationValue.object(step.request).resolving(refs).object ?? [:]
    if arguments["window"] == nil, step.kind != .menu { arguments["window"] = session.window.map(AutomationValue.string) ?? .null }
    arguments["changes"] = .bool(step.expectedChange != nil)
    if let until = step.until { arguments["until"] = until.hostQuery }
    switch step.kind {
    case .act: return ("act", arguments)
    case .command: return ("command", arguments)
    default: return ("native", arguments)
    }
  }

  private func waitArguments(_ step: Step, refs: [String: AutomationValue]) throws -> [String: AutomationValue] {
    var arguments = try (step.condition?.hostQuery ?? [:]).resolving(refs).object ?? [:]
    arguments["window"] = step.request["window"] ?? session.window.map(AutomationValue.string) ?? .null
    return arguments
  }

  /// A command condition, polled from here: its expectations can be any test, not only equality.
  private func poll(_ condition: Condition, refs: [String: AutomationValue]) async throws -> AutomationValue {
    let name = condition.command ?? ""
    let arguments = try condition.arguments.resolving(refs)
    let timeout = condition.timeout ?? 5
    let inMemory = session.context.backend == .inProcess
    let start = ProcessInfo.processInfo.systemUptime
    var ticks = 0
    while true {
      let result = try await session.command(name, arguments)
      let failures = try condition.expectations.compactMap { try $0.resolving(refs).failure(in: result) }
      if failures.isEmpty { return result }
      let elapsed = inMemory ? Double(ticks) / 60 : ProcessInfo.processInfo.systemUptime - start
      if elapsed >= timeout { throw SmokeFailure("after \(timeout) s: \(failures.joined(separator: "; "))") }
      await session.driver.tick()
      ticks += 1
    }
  }

  // MARK: Checking a result

  private func validate(_ step: Step, _ result: AutomationValue, refs: [String: AutomationValue]) throws {
    let error = result["error"]
    if let code = step.failsWith {
      guard error != .null else { throw SmokeFailure("expected the error \(code), but it succeeded") }
      guard error["code"].string == code else { throw SmokeFailure("expected the error \(code), got \(SmokeSession.describe(error: error))") }
      return
    }
    if error != .null {
      if step.kind == .expect { throw SmokeFailure("does not hold" + Self.observed(error)) }
      if step.kind == .wait { throw SmokeFailure("timed out" + Self.observed(error)) }
      throw SmokeFailure(SmokeSession.describe(error: error))
    }
    if result["settled"].bool == false, !step.unsettledAllowed {
      throw SmokeFailure("the app was still busy 120 frames later (.allowsUnsettled() if that is expected)")
    }
    for expectation in step.expectations {
      if let failure = try expectation.resolving(refs).failure(in: result) { throw SmokeFailure(failure) }
    }
    if let menu = step.expectedMenu {
      let ran = result["menu"].array?.compactMap(\.string)
      try expect(ran == menu, "ran \(ran.map { $0.joined(separator: " › ") } ?? "no menu item"), expected \(menu.joined(separator: " › "))")
      try expect(result["completed"].bool != false, "returned before its menu item finished")
    }
    if let added = step.expectedChange?["added"], added != .null {
      let labels = (result["changes"]["added"].array ?? []).map { $0["label"] }
      try expect(labels.contains(added), "no new “\(added.string ?? "")” in the changes: \(labels.compactMap(\.string).prefix(12))")
    } else if let change = step.expectedChange {
      let label = change["label"], field = change["field"].string ?? ""
      let changed = result["changes"]["changed"].array ?? []
      let match = changed.first { $0["label"] == label }
      try expect(match?["changed"][field] == ["from": change["from"], "to": change["to"]],
                 "no \(field) change \(change["from"].compact) → \(change["to"].compact) on \(label.compact): \(match?["changed"].compact ?? "not changed")")
    }
  }

  private static func observed(_ error: AutomationValue) -> String {
    let observed = error["details"]["observed"]
    return observed == .null ? "" : " (observed \(observed.compact.prefix(200)))"
  }

  // MARK: Helpers

  static func batchable(_ step: Step) -> Bool {
    switch step.kind {
    case .act, .command, .menu, .expect: step.expectedChange == nil
    case .wait: step.condition?.kind != .command
    default: false
    }
  }

  static func ms(since start: Double) -> Double { ((ProcessInfo.processInfo.systemUptime - start) * 10000).rounded() / 10 }

  static func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    var row = Array(0 ... b.count)
    for i in 1 ... max(a.count, 1) where !a.isEmpty {
      var previous = row[0]
      row[0] = i
      for j in stride(from: 1, through: b.count, by: 1) {
        let current = row[j]
        row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
        previous = current
      }
    }
    return a.isEmpty ? b.count : row[b.count]
  }
}

extension Step {
  var refNames: Set<String> {
    var names = AutomationValue.object(request).refNames
    if let condition { names.formUnion(condition.arguments.refNames) }
    return names
  }
}
