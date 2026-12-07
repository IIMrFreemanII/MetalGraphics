import Foundation
import MetalGraphicsAutomationProtocol

private typealias JSON = AutomationValue

/// A local stdio MCP server. stdout contains only JSON-RPC; app output goes to session logs.
@main
struct MetalGraphicsMCP {
  static func main() {
    // The relay an agent CLI starts to reach a Renderer turn's tools (see AgentToolBridge).
    if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
      AgentToolBridge.run()
      return
    }
    let server = Server()
    defer { server.shutdown() }
    while let line = readLine() {
      do {
        let request = try JSONDecoder().decode(JSON.self, from: Data(line.utf8))
        if let response = server.respond(request) { output(response) }
      } catch { output(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Invalid JSON"]]) }
    }
  }
  private static func output(_ value: JSON) {
    do {
      var data = try JSONEncoder().encode(value)
      data.append(10)
      FileHandle.standardOutput.write(data)
    } catch { FileHandle.standardError.write(Data("Unable to encode MCP response\n".utf8)) }
  }
}

private final class Server {
  private var initialized = false
  private var ready = false
  private var connections: [String: AutomationConnection] = [:]
  private var owned: [String: Process] = [:]
  /// How each owned session was launched, for `relaunch`.
  private var launches: [String: JSON] = [:]
  /// Sessions left running when this server exits (`persist`).
  private var persisted: Set<String> = []
  /// How far `logs` has read each session's log.
  private var logOffsets: [String: UInt64] = [:]

  func respond(_ request: JSON) -> JSON? {
    let id = request["id"]
    guard let method = request["method"].string else { return failure(id, -32600, "Expected a JSON-RPC method") }
    if method == "notifications/initialized" { ready = initialized; return nil }
    if request.object?["id"] == nil { return nil }
    guard request["jsonrpc"].string == "2.0" else { return failure(id, -32600, "Expected JSON-RPC 2.0") }
    if method == "initialize" {
      initialized = true
      let requested = request["params"]["protocolVersion"].string ?? ""
      let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
      return result(id, ["protocolVersion": .string(supported.contains(requested) ? requested : "2025-11-25"),
                         "capabilities": ["tools": [:]],
                         "serverInfo": ["name": "MetalGraphicsMCP", "version": "1.0.0"],
                         "instructions": "Discover apps, choose a session and window, inspect before acting. Headless sessions use real offscreen Metal. Batch actions stop at the first error. Never retry a timed-out mutation without inspection."])
    }
    if method == "ping" { return result(id, [:]) }
    guard ready else { return failure(id, -32002, "Initialize and send notifications/initialized first") }
    if method == "tools/list" { return result(id, ["tools": .array(Self.tools)]) }
    guard method == "tools/call" else { return failure(id, -32601, "Unsupported method") }
    let name = request["params"]["name"].string ?? ""
    guard Self.names.contains(name) else { return failure(id, -32602, "Unknown tool \(name)") }
    let arguments = request["params"]["arguments"]
    guard arguments.object != nil else { return failure(id, -32602, "Tool arguments must be an object") }
    do {
      let value = try call(name, arguments)
      var content: [JSON] = []
      var structured = value.object ?? ["value": value]
      if let image = structured.removeValue(forKey: "image")?.string {
        content.append(["type": "image", "data": .string(image), "mimeType": "image/png"])
      }
      let encoded = try JSONEncoder().encode(JSON.object(structured))
      content.insert(["type": "text", "text": .string(String(decoding: encoded, as: UTF8.self))], at: 0)
      return result(id, ["content": .array(content), "structuredContent": .object(structured), "isError": .bool(value["error"] != .null)])
    } catch {
      let error = (error as? AutomationError) ?? AutomationError("operation", error.localizedDescription)
      return result(id, ["content": [["type": "text", "text": .string(error.message)]], "structuredContent": ["error": error.value], "isError": true])
    }
  }

  private func call(_ name: String, _ arguments: JSON) throws -> JSON {
    if name == "apps" { return ["apps": .array(AutomationDiscovery.sessions())] }
    if name == "launch" { return try launch(arguments) }
    guard let session = arguments["session"].string,
          let app = AutomationDiscovery.sessions().first(where: { $0["session"].string == session }) else {
      throw AutomationError("session", "Choose a current session from apps")
    }
    if name == "session_close" {
      try close(session, app: app)
      if let suite = app["preferences"].string { removePreferences(suite) }
      return ["closed": true]
    }
    if name == "logs" { return try logs(session, app: app, arguments) }
    if name == "relaunch" { return try relaunch(session, app: app, arguments) }
    guard let path = app["socket"].string else { throw AutomationError("session", "Session has no socket") }
    let connection: AutomationConnection
    if let existing = connections[session] { connection = existing }
    else { connection = try AutomationConnection(path: path); connections[session] = connection }
    var message = arguments.object ?? [:]
    message.removeValue(forKey: "session")
    message["op"] = .string(name)
    do {
      var response = try connection.call(.object(message))
      if name == "capture", let reference = arguments["reference"].string, let image = response["image"].string {
        let comparison = try compareImage(image, reference: reference, tolerance: arguments["tolerance"].number ?? 0)
        var result = response.object ?? [:]
        result["comparison"] = comparison
        if comparison["passed"].bool == false { result["error"] = AutomationError("image_mismatch", "Capture differs from reference", details: comparison).value }
        response = .object(result)
      }
      return response
    }
    catch { connections.removeValue(forKey: session); throw error }
  }

  private func launch(_ arguments: JSON, suite reusedSuite: String? = nil) throws -> JSON {
    guard let path = arguments["executable"].string, path.hasPrefix("/") else {
      throw AutomationError("executable", "Supply the absolute path of a built executable")
    }
    var built: JSON = .null
    if arguments["build"].bool == true { built = try build(executable: path) }
    guard FileManager.default.isExecutableFile(atPath: path) else {
      throw AutomationError("executable", "Supply the absolute path of a built executable")
    }
    let mode = arguments["mode"].string ?? "headless"
    guard ["live", "headless"].contains(mode) else { throw AutomationError("mode", "Mode must be live or headless") }
    let preferences = arguments["preferences"].string ?? "isolated"
    guard ["isolated", "user"].contains(preferences) else { throw AutomationError("preferences", "preferences must be isolated or user") }
    guard mode == "live" || preferences == "isolated" else { throw AutomationError("preferences", "A headless session always has preferences of its own") }
    var savedState: String?
    if let path = arguments["state"].string {
      guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path + "/state.json") else {
        throw AutomationError("state", "state must be the absolute path of a folder a state save wrote")
      }
      guard preferences == "isolated" else { throw AutomationError("state", "A saved state restores into isolated preferences only") }
      savedState = path
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MetalGraphicsMCP-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let logURL = directory.appendingPathComponent("app.log")
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    let log = try FileHandle(forWritingTo: logURL)
    defer { try? log.close() }
    let launchID = UUID().uuidString
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.currentDirectoryURL = arguments["directory"].string.map { URL(fileURLWithPath: $0) } ?? directory
    var environment = ProcessInfo.processInfo.environment
    environment["METALGRAPHICS_AUTOMATION_MODE"] = mode
    environment["METALGRAPHICS_AUTOMATION_LAUNCH_ID"] = launchID
    environment["METALGRAPHICS_AUTOMATION_TEMP"] = directory.path
    // The session's own preferences (dock layout, viewport options, windows) and chats: it
    // neither reads nor changes the user's.
    let suite = preferences == "isolated" ? (reusedSuite ?? "MetalGraphics.Automation." + launchID) : nil
    if let suite {
      environment["METALGRAPHICS_DEFAULTS_SUITE"] = suite
      environment["METALGRAPHICS_CHAT_DIRECTORY"] = directory.appendingPathComponent("chats").path
    }
    if let savedState { environment["METALGRAPHICS_AUTOMATION_STATE"] = savedState }
    for key in ["width", "height", "scale"] {
      if let value = arguments[key].number {
        guard value.isFinite, value > 0, value <= (key == "scale" ? 4 : 8192) else { throw AutomationError("size", "Invalid \(key)") }
        environment["METALGRAPHICS_AUTOMATION_" + key.uppercased()] = String(value)
      }
    }
    if let theme = arguments["theme"].string {
      guard ["light", "dark"].contains(theme) else { throw AutomationError("theme", "Theme must be light or dark") }
      environment["METALGRAPHICS_AUTOMATION_THEME"] = theme
    }
    process.environment = environment
    process.standardOutput = log
    process.standardError = log
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline && process.isRunning {
      if let metadata = AutomationDiscovery.sessions().first(where: { $0["launchID"].string == launchID }), let session = metadata["session"].string {
        guard let socket = metadata["socket"].string,
              let connection = try? AutomationConnection(path: socket, timeout: 5),
              let state = try? connection.call(["op": "windows"]),
              let windows = state["windows"].array, !windows.isEmpty else {
          Thread.sleep(forTimeInterval: 0.025)
          continue
        }
        connections[session] = connection
        owned[session] = process
        launches[session] = arguments
        if arguments["persist"].bool == true { persisted.insert(session) }
        var value = metadata.object ?? [:]
        value["directory"] = .string(directory.path)
        value["log"] = .string(logURL.path)
        if built != .null { value["build"] = built }
        // The app's own part of the state (Renderer's scene, selection, cameras), once its
        // windows are up.
        if let savedState {
          let restored = try connection.call(["op": "state", "action": "restore", "path": .string(savedState), "only": "app"])
          // Preferences and windows came back as the app started.
          value["restored"] = restored["error"] == .null ? .array(["preferences", "windows"] + (restored["restored"].array ?? [])) : restored
        }
        return .object(value)
      }
      Thread.sleep(forTimeInterval: 0.025)
    }
    if process.isRunning { process.terminate() }
    let logText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    throw AutomationError("launch", "App did not publish an automation session", details: ["log": .string(logURL.path), "output": .string(String(logText.suffix(6000)))])
  }

  func shutdown() {
    for (session, process) in owned where !persisted.contains(session) {
      if process.isRunning {
        if let app = AutomationDiscovery.sessions().first(where: { $0["session"].string == session }),
           app["mode"].string == "headless", let path = app["socket"].string,
           let connection = try? AutomationConnection(path: path, timeout: 2) {
          _ = try? connection.call(["op": "close"])
        }
        process.terminate()
      }
      if !process.isRunning {
        if let suite = launches[session]?["preferences"].string == "user" ? nil : suiteName(of: session) { removePreferences(suite) }
        cleanup(session)
      }
    }
  }

  private func suiteName(of session: String) -> String? {
    AutomationDiscovery.sessions().first(where: { $0["session"].string == session })?["preferences"].string
  }

  // MARK: - Closing, logs, building, relaunching

  /// Ends a session this server launched, or one any MCP server launched (it has a launch ID
  /// and a folder): the user's own app instances are never closed here.
  private func close(_ session: String, app: JSON) throws {
    let process = owned[session]
    guard process != nil || (app["launchID"].string?.isEmpty == false && app["directory"].string?.isEmpty == false) else {
      throw AutomationError("ownership", "Only sessions launched through MCP are closed here. Use the app's window close action for an attached app.")
    }
    if app["mode"].string == "headless", let path = app["socket"].string,
       let connection = try? AutomationConnection(path: path, timeout: 5) {
      _ = try? connection.call(["op": "close"])
    }
    let pid = Int32(app["pid"].number ?? 0)
    if let process { process.terminate() } else if pid > 0 { kill(pid, SIGTERM) }
    let until = Date().addingTimeInterval(3)
    func running() -> Bool { process?.isRunning ?? (pid > 0 && kill(pid, 0) == 0) }
    while running() && Date() < until { Thread.sleep(forTimeInterval: 0.02) }
    guard !running() else { throw AutomationError("close_pending", "The app is still running; inspect its dialogs before continuing") }
    owned.removeValue(forKey: session)
    connections.removeValue(forKey: session)
    persisted.remove(session)
    logOffsets.removeValue(forKey: session)
    cleanup(session)
  }

  /// A session's own preferences suite, gone with it.
  private func removePreferences(_ suite: String) {
    guard suite.hasPrefix("MetalGraphics.Automation.") else { return }
    UserDefaults.standard.removePersistentDomain(forName: suite)
    // The preferences daemon writes the emptied domain out; once it has, the file can go.
    CFPreferencesAppSynchronize(suite as CFString)
    let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(suite).plist")
    try? FileManager.default.removeItem(at: file)
  }

  /// The app's output since the last call (`all`: from the start), at most `lines` of it, the
  /// latest; `errors` keeps lines naming an error, warning or failure, `search` those holding it.
  private func logs(_ session: String, app: JSON, _ arguments: JSON) throws -> JSON {
    guard let folder = app["directory"].string, !folder.isEmpty else {
      throw AutomationError("logs", "Only sessions launched through MCP keep a log")
    }
    let url = URL(fileURLWithPath: folder).appendingPathComponent("app.log")
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let from = arguments["all"].bool == true ? 0 : (logOffsets[session] ?? 0)
    try handle.seek(toOffset: from)
    let data = handle.readDataToEndOfFile()
    logOffsets[session] = from + UInt64(data.count)
    var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    if arguments["errors"].bool == true {
      lines = lines.filter { line in ["error", "warning", "fail", "fatal", "exception", "assert"].contains { line.lowercased().contains($0) } }
    }
    if let search = arguments["search"].string { lines = lines.filter { $0.contains(search) } }
    let limit = max(1, min(1000, Int(arguments["lines"].number ?? 100)))
    return ["lines": .array(lines.suffix(limit).map(JSON.string)), "total": .number(Double(lines.count)),
            "truncated": .bool(lines.count > limit), "log": .string(url.path)]
  }

  /// `swift build` of the executable's product in the package that holds it. Fails with the
  /// compiler's errors.
  private func build(executable: String) throws -> JSON {
    let product = URL(fileURLWithPath: executable).lastPathComponent
    var package = URL(fileURLWithPath: executable).deletingLastPathComponent()
    while package.path != "/", !FileManager.default.fileExists(atPath: package.appendingPathComponent("Package.swift").path) {
      package.deleteLastPathComponent()
    }
    guard package.path != "/" else { throw AutomationError("build", "No Package.swift holds \(executable)") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swift", "build", "--product", product] + (executable.contains("/release/") ? ["-c", "release"] : [])
    process.currentDirectoryURL = package
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    let start = Date()
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    let seconds = (Date().timeIntervalSince(start) * 10).rounded() / 10
    guard process.terminationStatus == 0 else {
      var seen = Set<String>()
      let errors = output.split(separator: "\n").map(String.init).filter { $0.contains("error:") && seen.insert($0).inserted }
      throw AutomationError("build_failed", "swift build --product \(product) failed", details: [
        "errors": .array(errors.prefix(30).map(JSON.string)), "seconds": .number(seconds), "output": .string(String(output.suffix(4000)))])
    }
    return ["product": .string(product), "seconds": .number(seconds)]
  }

  /// Rebuilds (unless `build: false`), saves the session's state (unless `state: false`), quits it
  /// and launches the new build as it was launched, restoring that state: the same windows,
  /// dock layout and preferences, and the app's own `state.restore`. A failed build leaves the
  /// session running.
  private func relaunch(_ session: String, app: JSON, _ arguments: JSON) throws -> JSON {
    guard var launch = launches[session]?.object else {
      throw AutomationError("ownership", "Relaunch a session this server launched")
    }
    let start = Date()
    var built: JSON = .null
    if arguments["build"].bool != false, let executable = launch["executable"]?.string {
      built = try build(executable: executable)
    }
    var statePath: String?
    var stateError: JSON = .null
    if arguments["state"].bool != false, launch["preferences"]?.string != "user", let connection = connections[session] {
      let saved = try connection.call(["op": "state", "action": "save"])
      if let path = saved["path"].string { statePath = path } else { stateError = saved["error"] }
    }
    let suite = app["preferences"].string.flatMap { $0.isEmpty ? nil : $0 }
    try close(session, app: app)
    launch.removeValue(forKey: "build")
    if let statePath { launch["state"] = .string(statePath) } else { launch.removeValue(forKey: "state") }
    var result = try self.launch(.object(launch), suite: suite).object ?? [:]
    result["previous"] = .string(session)
    if built != .null { result["build"] = built }
    if let statePath { result["state"] = .string(statePath) }
    if stateError != .null { result["stateError"] = stateError }
    result["seconds"] = .number((Date().timeIntervalSince(start) * 10).rounded() / 10)
    return .object(result)
  }
  private func cleanup(_ session: String) {
    // Temporary documents are retained for inspection. Only the discovery entries are removed.
    let directory = AutomationDiscovery.directory
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(session + ".json"))
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(session + ".sock"))
  }
  private func result(_ id: JSON, _ value: JSON) -> JSON { ["jsonrpc": "2.0", "id": id, "result": value] }
  private func failure(_ id: JSON, _ code: Int, _ message: String) -> JSON { ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]] }

  private static let names = Set(["apps", "launch", "relaunch", "session_close", "logs", "windows", "inspect", "act", "batch", "capture", "step", "assert", "command", "native", "window", "wait", "audit", "perf", "state"])
  private static var tools: [JSON] {
    let string: JSON = ["type": "string"]
    let number: JSON = ["type": "number"]
    let point: JSON = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
    let common: [String: JSON] = ["session": string, "window": string]
    func tool(_ name: String, _ description: String, _ properties: [String: JSON], required: [String] = ["session"]) -> JSON {
      ["name": .string(name), "description": .string(description), "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(required.map(JSON.string))]]
    }
    func props(_ extra: [String: JSON]) -> [String: JSON] { common.merging(extra) { _, new in new } }
    let boolean: JSON = ["type": "boolean"]
    let object: JSON = ["type": "object"]
    // What every mutating tool takes: `changes` (default on) reports what the action did to the
    // windows; `until` waits for a condition after it.
    let effects: [String: JSON] = ["changes": boolean, "until": object]
    let condition: [String: JSON] = ["label": string, "labelContains": string, "type": string, "element": string, "expected": object, "absent": boolean, "command": string, "arguments": object, "idle": boolean, "timeout": number]
    let action: [String: JSON] = ["action": string, "element": string, "label": string, "type": string, "point": point, "to": point, "text": string, "key": string, "button": ["type": "string", "enum": ["left", "right", "middle"]], "modifiers": ["type": "array", "items": string], "steps": number, "settleFrames": number, "delta": point, "wait": ["type": "string", "enum": ["input", "gpu"]], "menu": boolean].merging(effects) { _, new in new }
    return [
      tool("apps", "Discover enabled local applications and session IDs.", [:], required: []),
      tool("launch", "Launch a built application with automation enabled. Headless is the default and uses offscreen Metal. Preferences (dock layout, viewport options, windows) and Renderer chats are the session's own unless preferences is user (live only). build: true runs swift build for the product first. state: a folder state save wrote, restored at launch. persist: true keeps it running after this server exits. Returns session, temporary directory and log.", ["executable": string, "mode": ["type": "string", "enum": ["headless", "live"]], "width": number, "height": number, "scale": number, "theme": string, "directory": string, "preferences": ["type": "string", "enum": ["isolated", "user"]], "build": boolean, "state": string, "persist": boolean], required: ["executable"]),
      tool("relaunch", "Rebuild the session's app (build: false skips), save its state (state: false skips), quit it and launch the new build the same way with that state restored: windows, dock layout, preferences and the app's own state (Renderer: scene, selection, cameras). A failed build returns the compiler errors and leaves the session running. Returns the new session.", props(["build": boolean, "state": boolean])),
      tool("session_close", "Close an app process launched through MCP, and remove its preferences. Attached user sessions remain user-owned.", common),
      tool("logs", "The app's stdout and stderr since the last call (all: true from the start), the latest lines (default 100). errors: true keeps lines naming an error, warning or failure; search keeps those containing it.", props(["lines": number, "errors": boolean, "search": string, "all": boolean])),
      tool("windows", "List windows and their stable instance IDs.", common),
      tool("inspect", "Inspect live controls. Filter by label, role/type or element. Returns bounded structured elements with IDs, bounds and values; use IDs to disambiguate.", props(["label": string, "element": string, "type": string, "role": string, "limit": number, "visible": ["type": "boolean"]])),
      tool("act", "Send actual input. action click, type, key, drag, scroll, pointer, mouseDown, mouseUp, keyDown or keyUp. Target an element ID, exact label (type narrows it) or point. Click/drag accept button and modifiers; held mouse/key input must be released. Drag uses to; typing uses text; key uses key and modifiers (a ⌘/⌃ key runs its menu item unless menu: false); scroll uses delta. Coordinates are window points. Returns changes: the elements added, removed or changed, focus, windows opened or closed (changes: false skips). until: a wait condition to hold afterwards. Headless held inputs default to zero settle frames; use step to advance time.", props(action)),
      tool("batch", "Execute actions in order, stopping at the first failure. Each item is a full request with op and optional window (and its own until). Returns completed results, the failing index, and the changes of the whole batch.", props(["actions": ["type": "array", "items": ["type": "object"]]]).merging(effects) { _, new in new }),
      tool("wait", "Wait until a condition holds, polling (headless: advancing one frame per poll) up to timeout seconds (5). Element: label, labelContains, type or element, with expected fields, or absent: true. Command: command and arguments with expected fields of its result by dotted path ({\"running\": false}). idle: true for nothing left to draw. Fails with the last observation.", props(condition)),
      tool("audit", "Find layout problems as text: truncated text, controls clipped by the window, controls partly overlapping, hit areas under minTarget (12 pt), controls with no label an agent could use. kinds filters them. All windows unless window is given.", props(["kinds": ["type": "array", "items": string], "minTarget": number, "limit": number])),
      tool("perf", "Frames since the last perf per window (count, drawn, mean and max ms, slow over 16.7 ms, idle) and the process's CPU time and percent. duration: seconds to leave the app alone first (headless: its own clock), to check it goes idle and draws nothing.", props(["duration": number])),
      tool("state", "action save: the windows, preferences (dock layout, UI storage) and the app's own state (state.save command; Renderer: scene, selection, cameras) into a folder (path, or a new one in the session folder); returns path. action restore with path: puts them back in this session (preferences only in isolated sessions; only: app for the app's part). Launch or relaunch with state restores everything at launch.", props(["action": ["type": "string", "enum": ["save", "restore"]], "path": string, "only": string])),
      tool("capture", "Return a rendered window or element PNG as MCP image content. Optional reference absolute path compares decoded pixels with tolerance 0...255 per channel.", props(["element": string, "label": string, "reference": string, "tolerance": number])),
      tool("step", "Headless only. Advance deterministic time by dt seconds and frames, or settle with maxFrames.", props(["dt": number, "frames": number, "maxFrames": number, "settle": ["type": "boolean"]])),
      tool("assert", "Assert inspected element fields. Supply element or label and expected object. A mismatch returns an error with observed state.", props(["element": string, "label": string, "expected": ["type": "object"]])),
      tool("command", "Call a registered app command by name with arguments, returning its result and the changes it made to the windows (changes: false skips); until waits for a condition after it. Omit name to discover available commands.", props(["name": string, "arguments": ["type": "object"]].merging(effects) { _, new in new })),
      tool("native", "AppKit menus and dialogs, live and headless. action menus, menu, dialogs or dialog. menu uses path; dialog uses path and response accept/cancel.", props(["action": string, "path": string, "response": string, "dialog": string].merging(effects) { _, new in new })),
      tool("window", "Manage a window. action open, activate, resize or close. Open uses a registered scene ID; resize uses size in points.", props(["action": string, "size": point, "scene": string]))
    ]
  }
}
