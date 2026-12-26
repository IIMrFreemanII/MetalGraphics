import Foundation
@_exported import MetalGraphicsAutomationProtocol
import MetalGraphicsLib

/// An app's commands without windows: what the app itself or an agent asks for by name. The one with windows is
/// `Sources/MetalGraphicsAutomation/AutomationHost.swift`; what both answer, they answer alike.
@MainActor public enum AutomationHost {
  public typealias Command = @MainActor (AutomationValue) async throws -> AutomationValue
  public static var commands = [String: Command]()
  /// What is still to be done before the app is idle: a render that runs, say.
  public static var isIdle: @MainActor () -> Bool = { true }
  /// What `capture` answers with: `image`, a PNG as base64, and whatever else there is to say of it. Nil for an app that shows nothing.
  public static var capture: Command?

  public static func settle(timeout: TimeInterval = 2) async {
    let end = ProcessInfo.processInfo.systemUptime + timeout
    while !isIdle(), ProcessInfo.processInfo.systemUptime < end { try? await Task.sleep(nanoseconds: 2_000_000) }
  }

  /// `command`, `batch`, `wait`, `perf`, `state` and `capture`. An error comes back as `{"error": …}`.
  public static func respond(_ request: AutomationValue) async -> AutomationValue {
    do {
      let op = request["op"].string ?? ""
      var result = try await perform(request, op)
      if request["until"] != .null, op != "wait" {
        var object = result.object ?? ["result": result]
        do { object["until"] = try await wait(request["until"]) } catch let error as AutomationError {
          object["until"] = ["satisfied": false]
          object["error"] = error.value
        }
        result = .object(object)
      }
      return result
    } catch let error as AutomationError { return ["error": error.value] } catch {
      return ["error": AutomationError("operation_failed", error.localizedDescription).value]
    }
  }

  private static func perform(_ request: AutomationValue, _ op: String) async throws -> AutomationValue {
    switch op {
    case "batch":
      guard let actions = request["actions"].array ?? request["steps"].array, actions.count <= 200 else {
        throw AutomationError("invalid_argument", "batch requires at most 200 actions.")
      }
      var results = [AutomationValue]()
      for (index, action) in actions.enumerated() {
        guard action["op"].string != "batch" else { throw AutomationError("invalid_argument", "Nested batches are unsupported.") }
        let result = await respond(action)
        if result["error"] != .null {
          return ["completed": false, "failedIndex": .number(Double(index)), "results": .array(results), "error": result["error"]]
        }
        results.append(result)
      }
      return ["completed": true, "results": .array(results)]
    case "command":
      guard let name = request["name"].string else { return ["commands": .array(commands.keys.sorted().map(AutomationValue.string))] }
      return try await command(name)(request["arguments"])
    case "wait": return try await wait(request["until"] != .null ? request["until"] : request)
    case "perf":
      let from = (wall: ProcessInfo.processInfo.systemUptime, cpu: cpuSeconds())
      if let duration = request["duration"].number, duration > 0 { try await Task.sleep(nanoseconds: UInt64(min(duration, 120) * 1e9)) }
      let wall = ProcessInfo.processInfo.systemUptime - from.wall, cpu = cpuSeconds() - from.cpu
      return ["idle": .bool(isIdle()), "process": ["seconds": .number((wall * 1000).rounded() / 1000), "cpuSeconds": .number((cpu * 1000).rounded() / 1000),
                                                 "cpuPercent": .number(wall > 0 ? (cpu / wall * 1000).rounded() / 10 : 0)]]
    case "state": return try await state(request)
    case "capture":
      guard let capture else { throw AutomationError("unsupported", "There is nothing to see of this app.") }
      return try await capture(request)
    default: throw AutomationError("unsupported", "Without windows there is no \(op.isEmpty ? "operation of that name" : op). There are command, batch, wait, perf, state and capture.")
    }
  }

  /// Everything needed to go on in another process: the folder has `state.json`, with the values of `UIStorage` and what the app's `state.save` answered.
  private static func state(_ request: AutomationValue) async throws -> AutomationValue {
    switch request["action"].string {
    case "save":
      let folder = request["path"].string.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? home.appendingPathComponent("state-\(Int(Date().timeIntervalSince1970 * 1000))", isDirectory: true)
      guard folder.path.hasPrefix("/") else { throw AutomationError("invalid_argument", "path must be absolute.") }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let values = UIStorage.values
      var saved: [String: AutomationValue] = ["process": .string(ProcessInfo.processInfo.processName), "values": .object(values.mapValues(AutomationValue.string))]
      if let command = commands["state.save"] { saved["app"] = try await command(["directory": .string(folder.path)]) }
      try JSONEncoder().encode(AutomationValue.object(saved)).write(to: folder.appendingPathComponent("state.json"))
      return ["path": .string(folder.path), "app": .bool(saved["app"] != nil), "keys": .number(Double(values.count))]
    case "restore":
      guard let path = request["path"].string, path.hasPrefix("/"),
            let data = try? Data(contentsOf: URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("state.json")),
            let saved = try? JSONDecoder().decode(AutomationValue.self, from: data) else {
        throw AutomationError("invalid_argument", "restore needs the absolute path of a saved state folder.")
      }
      var restored = [AutomationValue]()
      if request["only"].string != "app", let values = saved["values"].object {
        UIStorage.values = values.compactMapValues(\.string)
        restored.append("preferences")
      }
      if saved["app"] != .null, let command = commands["state.restore"] {
        _ = try await command(saved["app"])
        restored.append("app")
      }
      return ["restored": .array(restored)]
    default: throw AutomationError("invalid_argument", "action must be save or restore.")
    }
  }
  /// The folder that goes with the session, else the one for whatever is needed only for a while: `TMPDIR`, which Foundation does not always ask for.
  public nonisolated static var home: URL {
    let named = ProcessInfo.processInfo.environment
    return URL(fileURLWithPath: named["METALGRAPHICS_AUTOMATION_TEMP"] ?? named["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
  }

  private static func command(_ name: String) throws -> Command {
    guard let command = commands[name] else { throw AutomationError("unknown_command", "No command named \(name) is registered.") }
    return command
  }

  /// Until a command's result has the `expected` fields, or with `idle: true` until nothing is left to do.
  private static func wait(_ condition: AutomationValue) async throws -> AutomationValue {
    guard condition.object != nil else { throw AutomationError("invalid_argument", "until must be an object.") }
    let timeout = condition["timeout"].number ?? 5
    guard timeout.isFinite, timeout >= 0, timeout <= 120 else { throw AutomationError("invalid_argument", "timeout must be between 0 and 120 seconds.") }
    let start = ProcessInfo.processInfo.systemUptime
    var polls = 0
    while true {
      polls += 1
      let satisfied: Bool, observed: AutomationValue
      if let name = condition["command"].string {
        observed = try await command(name)(condition["arguments"])
        satisfied = matches(observed, condition["expected"])
      } else if condition["idle"].bool == true {
        satisfied = isIdle()
        observed = ["idle": .bool(satisfied)]
      } else { throw AutomationError("invalid_argument", "until needs command or idle.") }
      let elapsed = ProcessInfo.processInfo.systemUptime - start
      if satisfied { return ["satisfied": true, "seconds": .number((elapsed * 1000).rounded() / 1000), "polls": .number(Double(polls)), "observed": observed] }
      if elapsed >= timeout {
        throw AutomationError("wait_timeout", "The condition did not hold within \(timeout) s.", details: ["condition": condition, "observed": observed, "polls": .number(Double(polls))])
      }
      try await Task.sleep(nanoseconds: 4_000_000)
    }
  }

  /// Whether every `expected` field, by dotted path, equals the value's.
  static func matches(_ value: AutomationValue, _ expected: AutomationValue) -> Bool {
    guard let fields = expected.object else { return expected == .null }
    return fields.allSatisfy { path, wanted in
      path.split(separator: ".").reduce(value) { current, part in
        if let index = Int(part), let array = current.array { index < array.count ? array[index] : .null } else { current[String(part)] }
      } == wanted
    }
  }

  private static func cpuSeconds() -> Double {
    var now = timespec()
    return clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &now) == 0 ? Double(now.tv_sec) + Double(now.tv_nsec) / 1e9 : 0
  }
}
