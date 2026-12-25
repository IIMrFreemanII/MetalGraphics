import Foundation

/// A session `AutomationLauncher` started and connected to.
public struct AutomationLaunchedSession: @unchecked Sendable {
  public let session: String
  public let pid: Int32
  public let socketPath: String
  public let mode: String
  /// The session's temporary folder and its log.
  public let directory: String
  public let log: String
  public let connection: AutomationConnection
  /// The discovery entry plus `directory`, `log`, `build` and `restored`, as `launch` reports it.
  public let value: AutomationValue
}

/// Builds, launches, connects to, relaunches and closes automation sessions of built apps: what the
/// MCP server's `launch`, `relaunch`, `session_close` and `logs` tools do, as a library, so an app
/// can start a headless session of another app itself. Foundation only. Not thread-safe: use one
/// launcher from one thread (the MCP server, a tool call).
public final class AutomationLauncher: @unchecked Sendable {
  private var connections: [String: AutomationConnection] = [:]
  private var owned: [String: Process] = [:]
  /// How each owned session was launched, for `relaunch`.
  private var launches: [String: AutomationValue] = [:]
  /// Sessions left running when this launcher shuts down (`persist`).
  private var persisted: Set<String> = []
  /// How far `logs` has read each session's log.
  private var logOffsets: [String: UInt64] = [:]
  /// Old session folders are removed once, at the first launch.
  private var swept = false

  public init() {}

  // MARK: Launching

  /// Typed launch: an executable, a mode (`headless` or `live`), whether to `swift build` it
  /// first, and extra environment variables for the process (for instance
  /// `METALGRAPHICS_AUTOMATION_STATE`, the folder a state save wrote).
  public func launch(app executable: String, mode: String = "headless", build: Bool = false,
                     environment: [String: String] = [:]) throws -> AutomationLaunchedSession {
    var arguments: [String: AutomationValue] = ["executable": .string(executable), "mode": .string(mode), "build": .bool(build)]
    if !environment.isEmpty { arguments["environment"] = .object(environment.mapValues(AutomationValue.string)) }
    let value = try launch(.object(arguments))
    guard let session = value["session"].string, let socket = value["socket"].string, let connection = connections[session] else {
      throw AutomationError("launch", "App did not publish an automation session")
    }
    return AutomationLaunchedSession(
      session: session, pid: Int32(value["pid"].number ?? 0), socketPath: socket, mode: mode,
      directory: value["directory"].string ?? "", log: value["log"].string ?? "", connection: connection, value: value)
  }

  /// The `launch` tool's arguments: `executable` (absolute), `mode`, `width`, `height`, `scale`,
  /// `theme`, `directory`, `preferences` (isolated or user), `build`, `hotReload` (saved Swift
  /// files and shaders reload in the running app; with `build`, built for it), `state`, `persist`, and
  /// `environment` (extra variables, an object of strings). Returns the session's discovery entry
  /// with `directory`, `log` and, when built or restored, `build` and `restored`.
  public func launch(_ arguments: AutomationValue, suite reusedSuite: String? = nil) throws -> AutomationValue {
    guard var path = arguments["executable"].string, path.hasPrefix("/") else {
      throw AutomationError("executable", "Supply the absolute path of a built executable")
    }
    var arguments = arguments
    let hotReload = arguments["hotReload"].bool == true
    var built: AutomationValue = .null
    if arguments["build"].bool == true {
      built = try build(executable: path, hotReload: hotReload)
      // A build for hot reload is another file; `relaunch` starts from it.
      if hotReload, var launch = arguments.object, let made = built["executable"].string {
        path = made
        launch["executable"] = .string(made)
        arguments = .object(launch)
      }
    }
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
    if !swept {
      swept = true
      Self.sweepSessionFolders(state: savedState)
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(Self.sessionFolderPrefix + UUID().uuidString, isDirectory: true)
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
    if hotReload { environment["METALGRAPHICS_HOT_RELOAD"] = "1" }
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
    // Extra variables from a library caller; not part of the MCP tool's schema.
    if let extra = arguments["environment"].object {
      for (key, value) in extra { if let text = value.string { environment[key] = text } }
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
              let probe = try? AutomationConnection(path: socket, timeout: 5),
              let state = try? probe.call(["op": "windows"]),
              let windows = state["windows"].array, !windows.isEmpty else {
          Thread.sleep(forTimeInterval: 0.025)
          continue
        }
        // Only the startup probe has a five-second deadline. Use the regular
        // session connection for restoration and all subsequent commands.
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
          let restored = try connection(for: session, socket: socket).call(["op": "state", "action": "restore", "path": .string(savedState), "only": "app"])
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

  // MARK: Connections

  /// The connection to a session, made (and kept) on first use.
  public func connection(for session: String, socket path: String) throws -> AutomationConnection {
    if let existing = connections[session] { return existing }
    let connection = try AutomationConnection(path: path)
    connections[session] = connection
    return connection
  }

  /// Forget a session's connection (after it failed).
  public func dropConnection(_ session: String) { connections.removeValue(forKey: session) }

  public func ownsSession(_ session: String) -> Bool { owned[session] != nil }

  // MARK: Shutdown

  /// Closes the sessions this launcher started (except `persist`ed ones) and removes their
  /// discovery entries and preferences.
  public func shutdown() {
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

  // MARK: Closing, logs, building, relaunching

  /// Ends a session this launcher started, or one any MCP server launched (it has a launch ID
  /// and a folder): the user's own app instances are never closed here.
  public func close(_ session: String, app: AutomationValue) throws {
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
  public func removePreferences(_ suite: String) {
    guard suite.hasPrefix("MetalGraphics.Automation.") else { return }
    UserDefaults.standard.removePersistentDomain(forName: suite)
    // The preferences daemon writes the emptied domain out; once it has, the file can go.
    CFPreferencesAppSynchronize(suite as CFString)
    let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(suite).plist")
    try? FileManager.default.removeItem(at: file)
  }

  /// The app's output since the last call (`all`: from the start), at most `lines` of it, the
  /// latest; `errors` keeps lines naming an error, warning or failure, `search` those holding it.
  public func logs(_ session: String, app: AutomationValue, _ arguments: AutomationValue) throws -> AutomationValue {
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
    return ["lines": .array(lines.suffix(limit).map(AutomationValue.string)), "total": .number(Double(lines.count)),
            "truncated": .bool(lines.count > limit), "log": .string(url.path)]
  }

  /// `swift build` of the executable's product in the package that holds it. Fails with the
  /// compiler's errors.
  /// `hotReload` builds it with `Tools/hot-reload-build.py` instead, into the package's
  /// `.build/xcode` (docs/HotReload.md); `executable` is what that made.
  public func build(executable: String, hotReload: Bool = false) throws -> AutomationValue {
    let product = URL(fileURLWithPath: executable).lastPathComponent
    var package = URL(fileURLWithPath: executable).deletingLastPathComponent()
    while package.path != "/", !FileManager.default.fileExists(atPath: package.appendingPathComponent("Package.swift").path) {
      package.deleteLastPathComponent()
    }
    guard package.path != "/" else { throw AutomationError("build", "No Package.swift holds \(executable)") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = hotReload
      ? Self.hotReloadBuild(product)
      : ["swift", "build", "--product", product] + (executable.contains("/release/") ? ["-c", "release"] : [])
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
      throw AutomationError("build_failed", "\(hotReload ? "hot-reload-build.py" : "swift build --product") \(product) failed", details: [
        "errors": .array(errors.prefix(30).map(AutomationValue.string)), "seconds": .number(seconds), "output": .string(String(output.suffix(4000)))])
    }
    guard hotReload else { return ["product": .string(product), "seconds": .number(seconds)] }
    let made = package.appendingPathComponent(".build/xcode/Build/Products/Debug/" + product)
    return ["product": .string(product), "seconds": .number(seconds), "executable": .string(made.path)]
  }

  /// The command that builds `product` for hot reload, run in its package.
  package static func hotReloadBuild(_ product: String) -> [String] {
    let library = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return ["python3", library.appendingPathComponent("Tools/hot-reload-build.py").path, product]
  }

  /// Rebuilds (unless `build: false`), saves the session's state (unless `state: false`), quits it
  /// and launches the new build as it was launched, restoring that state: the same windows,
  /// dock layout and preferences, and the app's own `state.restore`. A failed build leaves the
  /// session running. Returns the new session's value, with `previous` the old session's ID. The
  /// saved state's folder is deleted once restored; when it was not, `state` names it.
  public func relaunch(_ session: String, app: AutomationValue, _ arguments: AutomationValue) throws -> AutomationValue {
    guard var launch = launches[session]?.object else {
      throw AutomationError("ownership", "Relaunch a session this server launched")
    }
    let start = Date()
    var built: AutomationValue = .null
    if arguments["build"].bool != false, let executable = launch["executable"]?.string {
      built = try build(executable: executable, hotReload: launch["hotReload"]?.bool == true)
    }
    var statePath: String?
    var stateError: AutomationValue = .null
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
    // A saved state is up to hundreds of MB, and this one has served once `restored` lists what
    // came back (an error otherwise).
    if let statePath {
      if result["restored"]?.array != nil, (try? FileManager.default.removeItem(atPath: statePath)) != nil {
        // Nothing left to name.
      } else {
        result["state"] = .string(statePath)
      }
    }
    if stateError != .null { result["stateError"] = stateError }
    result["seconds"] = .number((Date().timeIntervalSince(start) * 10).rounded() / 10)
    return .object(result)
  }

  private func cleanup(_ session: String) {
    // Temporary documents are retained for inspection (`sweep` removes them later). Only the
    // discovery entries are removed.
    let directory = AutomationDiscovery.directory
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(session + ".json"))
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(session + ".sock"))
  }
}
