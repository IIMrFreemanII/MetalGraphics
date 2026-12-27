import Foundation
import MetalGraphicsAutomationProtocol

/// An MCP server over the standard input and output for an app without windows. Each session is a process of its own that runs the same program and answers over
/// its pipes (`AutomationHost.serve`), so a crash takes only that session along, and `relaunch` goes on with a new build. The tools are those of apps with windows
/// (`Sources/MetalGraphicsMCP`), without the ones that need a window.
public final class SessionServer {
  public struct App {
    /// What it is called, and what an agent should know before it begins.
    public var name: String, instructions: String
    /// The words after the program's name that make it a session.
    public var session: [String]
    /// What builds it anew, for `relaunch`: the program, its words and where it runs. Nil where there are no sources.
    public var build: (program: URL, words: [String], folder: URL)?

    public init(name: String, instructions: String, session: [String], build: (program: URL, words: [String], folder: URL)? = nil) {
      (self.name, self.instructions, self.session, self.build) = (name, instructions, session, build)
    }
  }

  private let app: App
  private var sessions = [String: Session](), hasBegun = false
  public init(_ app: App) { self.app = app }

  /// Until the standard input ends. Then all sessions end.
  public func run() {
    // Writing to a session that is gone is an error to report, not the end of this program.
    signal(SIGPIPE, SIG_IGN)
    defer { for session in sessions.values { session.end() } }
    while let line = readLine() {
      if line.isEmpty { continue }
      guard let request = try? JSONDecoder().decode(AutomationValue.self, from: Data(line.utf8)) else {
        send(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Invalid JSON"]])
        continue
      }
      if let answer = respond(request) { send(answer) }
    }
  }
  private func send(_ value: AutomationValue) {
    guard var data = try? JSONEncoder().encode(value) else { return }
    data.append(10)
    FileHandle.standardOutput.write(data)
  }

  private func respond(_ request: AutomationValue) -> AutomationValue? {
    let id = request["id"]
    func result(_ value: AutomationValue) -> AutomationValue { ["jsonrpc": "2.0", "id": id, "result": value] }
    func failure(_ code: Int, _ message: String) -> AutomationValue { ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]] }
    guard let method = request["method"].string else { return failure(-32600, "Expected a JSON-RPC method") }
    if request.object?["id"] == nil { return nil }
    switch method {
    case "initialize":
      hasBegun = true
      let asked = request["params"]["protocolVersion"].string ?? "", known = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
      return result([
        "protocolVersion": .string(known.contains(asked) ? asked : known[0]), "capabilities": ["tools": [:]], "serverInfo": ["name": .string(app.name), "version": "1.0.0"],
        "instructions": .string(app.instructions),
      ])
    case "ping": return result([:])
    case "tools/list": return hasBegun ? result(["tools": .array(Self.tools)]) : failure(-32002, "Initialize first")
    case "tools/call":
      guard hasBegun else { return failure(-32002, "Initialize first") }
      let name = request["params"]["name"].string ?? "", arguments = request["params"]["arguments"] == .null ? [:] : request["params"]["arguments"]
      let isOfWindows = ["windows", "window", "inspect", "act", "assert", "audit", "native", "step"].contains(name)
      guard isOfWindows || Self.tools.contains(where: { $0["name"].string == name }) else { return failure(-32602, "Unknown tool \(name)") }
      guard arguments.object != nil else { return failure(-32602, "Tool arguments must be an object") }
      let value: AutomationValue
      do {
        if isOfWindows { throw AutomationError("unsupported_operation", "This app has no windows. command does what its menus and controls do.") }
        value = try call(name, arguments)
      } catch {
        value = ["error": ((error as? AutomationError) ?? AutomationError("operation_failed", error.localizedDescription)).value]
      }
      var content = [AutomationValue](), structured = value.object ?? ["value": value]
      if let image = structured.removeValue(forKey: "image")?.string { content.append(["type": "image", "data": .string(image), "mimeType": "image/png"]) }
      let text = (try? JSONEncoder().encode(AutomationValue.object(structured))).map { String(decoding: $0, as: UTF8.self) } ?? ""
      content.insert(["type": "text", "text": .string(text)], at: 0)
      return result(["content": .array(content), "structuredContent": .object(structured), "isError": .bool(value["error"] != .null)])
    default: return failure(-32601, "Unsupported method")
    }
  }

  private func call(_ name: String, _ a: AutomationValue) throws -> AutomationValue {
    switch name {
    case "apps": return ["apps": .array(sessions.values.filter(\.isRunning).sorted { $0.id < $1.id }.map(\.value))]
    case "launch": return try launch(a, state: a["state"].string).value
    default: break
    }
    let session = try session(a)
    switch name {
    case "session_close":
      session.end()
      sessions[session.id] = nil
      return ["closed": true]
    case "logs": return session.logs(a)
    case "relaunch":
      var built = false
      if a["build"].bool ?? (app.build != nil) {
        guard let build = app.build else { throw AutomationError("unsupported", "The sources are not on this machine, so there is nothing to build. Use build: false.") }
        try Self.build(build)
        built = true
      }
      var state: String?
      if a["state"].bool ?? true {
        let saved = try session.ask(["op": "state", "action": "save", "path": .string(AutomationHost.home.appendingPathComponent("state-" + UUID().uuidString).path)])
        if let error = saved.object?["error"] { return ["error": error] }
        state = saved["path"].string
      }
      let next = try launch(session.arguments, state: state)
      if let state { try? FileManager.default.removeItem(atPath: state) }
      session.end()
      sessions[session.id] = nil
      var value = next.value.object ?? [:]
      value["built"] = .bool(built)
      value["restored"] = .bool(state != nil)
      return .object(value)
    default:
      var request = a.object ?? [:]
      request["session"] = nil
      request["op"] = .string(name)
      return try session.ask(.object(request))
    }
  }

  /// The one that is named, else the only one.
  private func session(_ a: AutomationValue) throws -> Session {
    if let id = a["session"].string {
      guard let session = sessions[id] else { throw AutomationError("session_not_found", "No session \(id). apps lists them, launch starts one.") }
      return session
    }
    guard sessions.count == 1, let only = sessions.values.first else {
      throw AutomationError("session_not_found", sessions.isEmpty ? "Start a session with launch." : "Name one of the sessions: \(sessions.keys.sorted().joined(separator: ", ")).")
    }
    return only
  }

  private func launch(_ a: AutomationValue, state: String?) throws -> Session {
    let program = a["executable"].string.map { URL(fileURLWithPath: $0) } ?? Self.program
    let session = try Session(program, app.session, arguments: a, app: app.name)
    do {
      // Its first answer says that it runs.
      let ready = try session.ask(["op": "command"], within: 60)
      if let error = ready.object?["error"] { throw AutomationError(error["code"].string ?? "launch_failed", error["message"].string ?? "The session does not answer.") }
      if let state {
        let restored = try session.ask(["op": "state", "action": "restore", "path": .string(state)])
        if let error = restored.object?["error"] { throw AutomationError(error["code"].string ?? "launch_failed", error["message"].string ?? "The state could not be restored.") }
      }
    } catch {
      session.end()
      throw error
    }
    sessions[session.id] = session
    return session
  }

  /// This program's file, which a build may have replaced since it started.
  private static var program: URL {
#if os(Linux)
    let path = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"))?.replacingOccurrences(of: " (deleted)", with: "")
    if let path { return URL(fileURLWithPath: path) }
#endif
    return Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
  }

  private static func build(_ build: (program: URL, words: [String], folder: URL)) throws {
    let process = Process(), log = AutomationHost.home.appendingPathComponent("build-\(UUID().uuidString).log")
    try Data().write(to: log)
    defer { try? FileManager.default.removeItem(at: log) }
    let output = try FileHandle(forWritingTo: log)
    (process.executableURL, process.arguments, process.currentDirectoryURL) = (build.program, build.words, build.folder)
    (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, output, output)
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus != 0 else { return }
    let lines = String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self).split(separator: "\n").map(String.init)
    let errors = lines.filter { $0.contains("error:") }
    throw AutomationError("build_failed", "The build failed; the session runs on.", details: ["errors": .array((errors.isEmpty ? Array(lines.suffix(20)) : Array(errors.prefix(40))).map(AutomationValue.string))])
  }

  private static let tools: [AutomationValue] = {
    let string: AutomationValue = ["type": "string"], number: AutomationValue = ["type": "number"], flag: AutomationValue = ["type": "boolean"], object: AutomationValue = ["type": "object"]
    func tool(_ name: String, _ says: String, _ properties: [String: AutomationValue] = [:], needs: [String] = []) -> AutomationValue {
      ["name": .string(name), "description": .string(says), "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(needs.map(AutomationValue.string))]]
    }
    func of(_ properties: [String: AutomationValue]) -> [String: AutomationValue] { properties.merging(["session": string]) { a, _ in a } }
    let until: AutomationValue = ["type": "object", "description": "A condition to wait for afterwards, as wait takes it."]
    return [
      tool("apps", "The sessions that run."),
      tool("launch", "Starts a session: a process of its own with a document of its own. state is a folder that state save made. env adds variables to its environment.",
           ["executable": string, "env": object, "state": string]),
      tool("relaunch", "Builds the app anew where its sources are (build: false skips that), saves the session's state, starts the new build and goes on where it was. A build that fails leaves the session running.",
           of(["build": flag, "state": flag])),
      tool("session_close", "Ends a session and removes its folder.", of([:])),
      tool("logs", "What the session printed since the last call (all: true from the start), the latest lines (default 100). errors: true keeps lines of errors and warnings, search those with a text.",
           of(["all": flag, "lines": number, "errors": flag, "search": string])),
      tool("command", "Runs a command of the app by its name and gives its result. Without a name it lists them.", of(["name": string, "arguments": object, "until": until])),
      tool("batch", "Runs up to 200 requests in order, each with an op (command, wait, capture, state) and that tool's arguments, and stops at the first that fails.",
           of(["actions": ["type": "array", "items": object], "until": until]), needs: ["actions"]),
      tool("wait", "Until a command's result has the expected fields, by dotted paths, or with idle: true until nothing is left to do. timeout is 5 seconds, 120 at most.",
           of(["until": object, "command": string, "arguments": object, "expected": object, "idle": flag, "timeout": number])),
      tool("perf", "Whether the session is idle, and the processor time it takes over duration seconds.", of(["duration": number])),
      tool("state", "action save writes all that a new session needs to go on into a folder (path, or one of the session's own); restore reads one.",
           of(["action": string, "path": string, "only": string]), needs: ["action"]),
      tool("capture", "What the app shows now, as a PNG. With a path it is written there and not sent.", of(["width": number, "height": number, "samples": number, "path": string])),
    ]
  }()
}

/// A process that answers over its pipes.
private final class Session {
  let id = String(UUID().uuidString.prefix(8)).lowercased(), arguments: AutomationValue
  private let process = Process(), questions = Pipe(), answers = Pipe(), folder: URL, log: URL, app: String
  private var count = 0, rest = Data(), seen: UInt64 = 0

  init(_ program: URL, _ words: [String], arguments: AutomationValue, app: String) throws {
    (self.arguments, self.app) = (arguments, app)
    folder = AutomationHost.home.appendingPathComponent("session-" + id, isDirectory: true)
    log = folder.appendingPathComponent("log.txt")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: log)
    var environment = ProcessInfo.processInfo.environment
    environment["METALGRAPHICS_AUTOMATION_TEMP"] = folder.path
    for (key, value) in arguments["env"].object ?? [:] { environment[key] = value.string }
    (process.executableURL, process.arguments, process.environment) = (program, words, environment)
    (process.standardInput, process.standardOutput, process.standardError) = (questions, answers, try FileHandle(forWritingTo: log))
    do { try process.run() } catch {
      try? FileManager.default.removeItem(at: folder)
      throw AutomationError("launch_failed", "\(program.path) could not be started: \(error.localizedDescription)")
    }
  }

  var isRunning: Bool { process.isRunning }
  var value: AutomationValue {
    ["session": .string(id), "app": .string(app), "mode": "headless", "pid": .number(Double(process.processIdentifier)), "directory": .string(folder.path), "log": .string(log.path)]
  }

  /// Waits for the answer, however long that takes: a request says itself how long it may. Only a program that has not answered yet may be one that never does:
  /// that is given so many seconds.
  func ask(_ request: AutomationValue, within seconds: Double? = nil) throws -> AutomationValue {
    count += 1
    var numbered = request.object ?? [:]
    numbered["id"] = .number(Double(count))
    var data = try JSONEncoder().encode(AutomationValue.object(numbered))
    data.append(10)
    do { try questions.fileHandleForWriting.write(contentsOf: data) } catch { throw gone() }
    let end = seconds.map { Date(timeIntervalSinceNow: $0) }
    while let line = try next(before: end) {
      guard let answer = try? JSONDecoder().decode(AutomationValue.self, from: line), answer["id"].number == Double(count) else { continue }
      return answer["answer"]
    }
    throw gone()
  }
  private func next(before limit: Date?) throws -> Data? {
    while true {
      if let end = rest.firstIndex(of: 10) {
        let line = Data(rest[rest.startIndex..<end])
        rest = Data(rest[(end + 1)...])
        return line
      }
      if let limit {
        var question = pollfd(fd: answers.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&question, 1, Int32(max(0, limit.timeIntervalSinceNow * 1000))) != 0 else {
          throw AutomationError("launch_failed", "\(process.executableURL?.path ?? "The program") runs but does not answer. Is it this app without a window?")
        }
      }
      let more = answers.fileHandleForReading.availableData
      if more.isEmpty { return nil }
      rest.append(more)
    }
  }
  private func gone() -> AutomationError {
    let lines = text().split(separator: "\n").suffix(20).map { AutomationValue.string(String($0)) }
    return AutomationError("disconnected", "The session has ended by itself. launch starts another; state it did not save is lost.", details: ["log": .array(lines)])
  }

  private func text(from start: UInt64 = 0) -> String {
    guard let file = try? FileHandle(forReadingFrom: log) else { return "" }
    defer { try? file.close() }
    try? file.seek(toOffset: start)
    return String(decoding: (try? file.readToEnd()) ?? Data(), as: UTF8.self)
  }
  func logs(_ a: AutomationValue) -> AutomationValue {
    let new = text(from: a["all"].bool == true ? 0 : seen)
    seen = ((try? FileManager.default.attributesOfItem(atPath: log.path))?[.size] as? NSNumber)?.uint64Value ?? seen
    var lines = new.split(separator: "\n").map(String.init)
    if a["errors"].bool == true { lines = lines.filter { line in ["error", "warning", "fail", "fatal"].contains { line.lowercased().contains($0) } } }
    if let search = a["search"].string { lines = lines.filter { $0.contains(search) } }
    let most = max(1, Int(a["lines"].number ?? 100))
    return ["lines": .array(lines.suffix(most).map(AutomationValue.string)), "left": .number(Double(max(0, lines.count - most))), "running": .bool(isRunning)]
  }

  /// It ends when nobody asks it any more, and is made to if it does not.
  func end() {
    try? questions.fileHandleForWriting.close()
    for _ in 0..<100 where process.isRunning { usleep(20_000) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    try? FileManager.default.removeItem(at: folder)
  }
}
