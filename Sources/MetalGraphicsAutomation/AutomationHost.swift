import AppKit
import MetalGraphicsLib
@_exported import MetalGraphicsAutomationProtocol
import simd

/// Explicit opt-in host. Ordinary launches never open a socket or change application state.
@MainActor public enum AutomationHost {
  public typealias Command = @MainActor (AutomationValue) async throws -> AutomationValue
  private static var server: AutomationSocketServer?
  private static var headless: HeadlessAutomation?
  private static var live: LiveAutomation?
  /// `inProcess`'s backend when no session serves this process, made on its first call. It is
  /// the backend only while an `inProcess` request runs (`inProcessDepth`), so the app's own
  /// commands outside one settle as they did before it existed.
  private static var inProcessLive: LiveAutomation?
  private static var inProcessDepth = 0
  /// The live backend serving now: the session's, or `inProcess`'s while one of its requests runs.
  private static var liveBackend: LiveAutomation? { live ?? (inProcessDepth > 0 ? inProcessLive : nil) }
  private static var commands: [String: Command] = [:]
  /// The process's CPU time and the wall clock at the last `perf`, which the next one measures from.
  private static var lastPerf = (wall: ProcessInfo.processInfo.systemUptime, cpu: processCPUSeconds())

  /// What `settle()` runs outside an automation session: a test calling commands over its own
  /// `HeadlessApp` sets it to settle that app.
  public static var settleForTesting: (@MainActor () -> Void)?

  /// Lets the windows take in what a command just changed, so its result can show it: a tab it
  /// opened mounted, a caret placed. Most commands change a model the windows read on their next
  /// frame; one that returns state read from the windows awaits this first. Headless: steps the
  /// app until nothing is left to draw (at most 120 frames). Live: waits until every window is
  /// idle, at most `timeout`. Outside a session it runs `settleForTesting`, and waits only while
  /// an `inProcess` request runs: the app's agent tools having used `inProcess` once does not
  /// make every later command wait. Costs nothing outside a command.
  public static func settle(timeout: TimeInterval = 2) async {
    if let headless {
      headless.app.settle(maxFrames: 120)
    } else if let live = liveBackend {
      let deadline = ProcessInfo.processInfo.systemUptime + timeout
      repeat {
        try? await Task.sleep(nanoseconds: 16_000_000)  // a frame for the windows to start on it
      } while !(await live.isIdle()) && ProcessInfo.processInfo.systemUptime < deadline
    } else {
      settleForTesting?()
    }
  }

  /// Call before creating native windows. Returns false unless headless mode was requested;
  /// when enabled, serves requests on the AppKit run loop without showing a window.
  public static func runHeadlessIfRequested(
    scenes: [RetainedScene], configure: @escaping @MainActor (HeadlessApp) -> Void = { _ in },
    commands: [String: Command] = [:],
    menus: @escaping @MainActor (NSMenu, NSMenu) -> Void = { _, _ in }
  ) -> Bool {
    runHeadlessIfRequested(AutomationApp(scenes: scenes, configure: configure, commands: commands, menus: menus))
  }

  /// `runHeadlessIfRequested` for an app described once as an `AutomationApp`, which the
  /// in-process smoke driver launches the same way.
  public static func runHeadlessIfRequested(_ automationApp: AutomationApp) -> Bool {
    let environment = ProcessInfo.processInfo.environment
    guard environment["METALGRAPHICS_AUTOMATION_MODE"] == "headless" else { return false }
    ProfilerSetup.install()
    do {
      func dimension(_ name: String, fallback: Double, maximum: Double) throws -> Double {
        guard let text = environment[name] else { return fallback }
        guard let value = Double(text), value.isFinite, value > 0, value <= maximum else {
          throw AutomationError("invalid_configuration", "\(name) must be greater than zero and at most \(maximum).")
        }
        return value
      }
      let width = try dimension("METALGRAPHICS_AUTOMATION_WIDTH", fallback: 900, maximum: 8192)
      let height = try dimension("METALGRAPHICS_AUTOMATION_HEIGHT", fallback: 600, maximum: 8192)
      let scale = try dimension("METALGRAPHICS_AUTOMATION_SCALE", fallback: 1, maximum: 4)
      let theme = environment["METALGRAPHICS_AUTOMATION_THEME"]
      let nativeApp = NSApplication.shared
      nativeApp.setActivationPolicy(.accessory)
      let state = SavedState.launching
      let app = try makeHeadless(
        automationApp, width: width, height: height, scale: scale, theme: theme,
        defaultsSuite: AutomationPreferences.suiteName,
        restoring: state.map { ($0.defaults, $0.windows) })
      let backend = HeadlessAutomation(app: app)
      headless = backend
      self.commands = automationApp.commands
      server = try AutomationSocketServer(app: ProcessInfo.processInfo.processName, mode: "headless") { request in
        await respond(request)
      }
#if DEBUG
      HotReload.startHeadless(
        windows: { app.windows.filter(\.isOpen).map(\.handle) }, rebuilt: { app.settle(maxFrames: 120) })
#endif
      nativeApp.run()
      server?.stop(); server = nil
      app.close(); headless = nil
    } catch {
      FileHandle.standardError.write(Data("MetalGraphics automation: \(error.localizedDescription)\n".utf8))
      headless?.app.close(); headless = nil
      server?.stop(); server = nil
    }
    return true
  }

  /// The headless app a session serves, built one way for the socket host and the in-process
  /// smoke driver: scenes at the session's size, the app's `configure`, its menu bar (so a ⌘
  /// key reaches the same items), the theme, a saved state's dock layouts and windows, then
  /// launched and settled.
  @_spi(Testing) public static func makeHeadless(
    _ automationApp: AutomationApp, width: Double, height: Double, scale: Double = 1, theme: String? = nil,
    defaultsSuite: String? = nil, restoring state: (defaults: [String: Any], windows: [(sceneID: String, storage: String)])? = nil
  ) throws -> HeadlessApp {
    guard width > 0, height > 0, scale > 0, width * height * scale * scale <= 16_777_216 else {
      throw AutomationError("invalid_configuration", "The headless target must not exceed 16 million pixels.")
    }
    if let theme, theme != "light", theme != "dark" {
      throw AutomationError("invalid_configuration", "Theme must be light or dark.")
    }
    let resizedScenes = automationApp.scenes.map { $0.withDefaultSize(CGSize(width: width, height: height)) }
    let app = HeadlessApp(scenes: resizedScenes, pixelsPerPoint: Float(scale), defaultsSuite: defaultsSuite)
    automationApp.configure(app)
    // The live app's menu bar, so a ⌘ or ⌃ key reaches the same commands. An accessory app
    // shows no menu bar.
    automationApp.installMenus()
    if let theme { app.setAppearance(theme == "dark" ? .dark : .light) }
    // A saved state's dock layouts and windows, over whatever `configure` set up.
    if let state {
      DockSpace.restoreAll(from: state.defaults)
      app.launch(restoring: state.windows)
    } else {
      app.launch()
    }
    app.settle(maxFrames: 120)
    return app
  }

  /// Call once during native app startup. Only live mode enables this endpoint.
  public static func enableLiveIfRequested(commands: [String: Command] = [:]) {
    guard ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_MODE"] == "live", server == nil else { return }
    do {
      let backend = LiveAutomation()
      live = backend
      self.commands = commands
      server = try AutomationSocketServer(app: ProcessInfo.processInfo.processName, mode: "live") { request in
        await respond(request)
      }
    } catch {
      live = nil
      FileHandle.standardError.write(Data("MetalGraphics automation: \(error.localizedDescription)\n".utf8))
    }
  }

  // MARK: - Requests

  /// Serves `backend` in this process as the socket would, for tests: `handle` is a request.
  static func serve(_ backend: HeadlessAutomation, commands: [String: Command] = [:]) {
    headless = backend; live = nil; self.commands = commands
  }
  static func handle(_ request: AutomationValue) async -> AutomationValue { await respond(request) }
  /// The app a headless session serves, whose windows the app graph reads; nil in a live app.
  static var headlessApp: HeadlessApp? { headless?.app }
  static func stopServing() { headless = nil; commands = [:] }

  /// `serve`, `handle` and `stopServing` for the in-process smoke driver
  /// (`MetalGraphicsSmokeInProcess`): one session per process at a time.
  @_spi(Testing) public static func serveInProcess(_ app: HeadlessApp, commands: [String: Command]) {
    serve(HeadlessAutomation(app: app), commands: commands)
  }
  @_spi(Testing) public static func handleInProcess(_ request: AutomationValue) async -> AutomationValue { await respond(request) }
  @_spi(Testing) public static func stopServingInProcess() { stopServing() }

  /// Runs a request in this process as the socket would, for the app's own agent tools (`ui_*`):
  /// the session's backend when one serves this process, else a `LiveAutomation` of the app's
  /// windows made on the first call, with no socket and nothing published to discovery. That one
  /// serves only `inProcess`'s requests: `settle()` outside them is unchanged. Results are the
  /// socket's, `changes` included; errors come back as `{"error": …}`. Costs nothing until the
  /// first call and nothing per frame.
  public static func inProcess(_ request: AutomationValue) async -> AutomationValue {
    guard headless == nil, live == nil else { return await respond(request) }
    if inProcessLive == nil { inProcessLive = LiveAutomation() }
    inProcessDepth += 1
    defer { inProcessDepth -= 1 }
    return await respond(request)
  }

  /// Whether `settle()` would wait on a live backend now (tests).
  static var settlesLive: Bool { headless == nil && liveBackend != nil }

  private static func execute(_ request: AutomationValue) async throws -> AutomationValue {
    if let headless { return try await headless.execute(request) }
    if let live = liveBackend { return try await live.execute(request) }
    throw AutomationError("session_closed", "No automation backend is running.")
  }

  private static func snapshots() async -> AutomationWindowSnapshots? {
    if let headless { return headless.snapshots() }
    if let live = liveBackend { return await live.snapshots() }
    return nil
  }

  /// `nested`: a batch's step, whose changes the batch reports as a whole.
  private static func respond(_ request: AutomationValue, nested: Bool = false) async -> AutomationValue {
    do {
      let op = request["op"].string ?? ""
      // What an action did to the windows, so no `inspect` is needed to see it.
      let tracked = !nested && request["changes"].bool != false &&
        (["act", "batch"].contains(op) || (op == "command" && request["name"] != .null) ||
         (op == "native" && request["action"].string == "menu"))
      let before = tracked ? await snapshots() : nil
      var result = try await perform(request, op: op)
      if request["until"] != .null, op != "wait" {
        var object = result.object ?? ["result": result]
        do { object["until"] = try await wait(request["until"], window: request["window"]) }
        catch let error as AutomationError { object["until"] = ["satisfied": false]; object["error"] = error.value }
        result = .object(object)
      }
      if let before, let after = await snapshots() {
        var object = result.object ?? ["result": result]
        object["changes"] = before.changes(to: after)
        result = .object(object)
      }
      return result
    } catch let error as AutomationError { return ["error": error.value] }
    catch { return ["error": AutomationError("operation_failed", error.localizedDescription).value] }
  }

  private static func perform(_ request: AutomationValue, op: String) async throws -> AutomationValue {
    switch op {
    case "batch":
      guard let actions = request["actions"].array ?? request["steps"].array, actions.count <= 200 else {
        throw AutomationError("invalid_argument", "batch requires at most 200 actions.")
      }
      var results: [AutomationValue] = []
      for (index, action) in actions.enumerated() {
        guard action["op"].string != "batch" else { throw AutomationError("invalid_argument", "Nested batches are unsupported.") }
        var fields = action.object ?? [:]
        if fields["window"] == nil { fields["window"] = request["window"] }
        let result = await respond(.object(fields), nested: true)
        if result["error"] != .null {
          return ["completed": false, "failedIndex": .number(Double(index)), "results": .array(results), "error": result["error"]]
        }
        results.append(result)
      }
      return ["completed": true, "results": .array(results)]
    case "command":
      guard let name = request["name"].string else {
        return ["commands": .array(commands.keys.sorted().map(AutomationValue.string))]
      }
      guard let command = commands[name] else { return try await execute(request) }
      let result = try await command(request["arguments"])
      return headless?.completeCommand(result) ?? result
    case "wait":
      return try await wait(request["until"] != .null ? request["until"] : request, window: request["window"])
    case "state":
      return try await state(request)
    case "perf":
      let before = (wall: ProcessInfo.processInfo.systemUptime, cpu: processCPUSeconds())
      var result = try await execute(request).object ?? [:]
      let now = (wall: ProcessInfo.processInfo.systemUptime, cpu: processCPUSeconds())
      // Over the duration when one was given, else since the last `perf`.
      let from = (request["duration"].number ?? 0) > 0 ? before : lastPerf
      let wall = max(now.wall - from.wall, 0.001), cpu = max(now.cpu - from.cpu, 0)
      result["process"] = ["seconds": .number((wall * 1000).rounded() / 1000), "cpuSeconds": .number((cpu * 1000).rounded() / 1000),
                           "cpuPercent": .number((cpu / wall * 1000).rounded() / 10)]
      lastPerf = now
      return .object(result)
    default:
      return try await execute(request)
    }
  }

  // MARK: - Waiting

  /// Polls a condition until it holds or `timeout` seconds (5) pass. Headless, each poll
  /// advances the fake clock one frame, so animations and timers run.
  ///
  /// - An element: `label`, `labelContains`, `type`, `element` (an ID), `within` (the label of
  ///   what is beside it, a row's title), optionally `expected`
  ///   fields; `absent: true` waits for no such element to be visible.
  /// - A command: `command` and `arguments`, with `expected` fields of its result (dotted paths:
  ///   `"running": false`, `"selectedIDs.0"`).
  /// - `idle: true`: nothing left to draw or animate.
  private static func wait(_ condition: AutomationValue, window: AutomationValue) async throws -> AutomationValue {
    guard condition.object != nil else { throw AutomationError("invalid_argument", "until must be an object.") }
    let timeout = condition["timeout"].number ?? 5
    guard timeout.isFinite, timeout >= 0, timeout <= 120 else { throw AutomationError("invalid_argument", "timeout must be between 0 and 120 seconds.") }
    let start = ProcessInfo.processInfo.systemUptime
    var polls = 0
    // Headless, time is the app's own: a poll while the app has work advances one frame of
    // fake time and does not sleep, so waiting on an animation is deterministic and quick. A
    // poll while it is idle waits on something outside it (a process, a file) and lets real
    // time pass, still stepping a frame so what was posted to it runs.
    var fake = 0.0, idleReal = 0.0
    while true {
      polls += 1
      let satisfied: Bool, observed: AutomationValue
      do {
        (satisfied, observed) = try await check(condition, window: condition["window"] != .null ? condition["window"] : window)
      } catch let error as AutomationError where error.code == "window_not_found" {
        // A window still opening (live windows open on their own thread): not yet.
        (satisfied, observed) = (false, ["window": "not open"])
      }
      let elapsed = headless != nil ? fake + idleReal : ProcessInfo.processInfo.systemUptime - start
      if satisfied {
        return ["satisfied": true, "seconds": .number((elapsed * 1000).rounded() / 1000), "polls": .number(Double(polls)), "observed": observed]
      }
      if elapsed >= timeout {
        throw AutomationError("wait_timeout", "The condition did not hold within \(timeout) s.", details: ["condition": condition, "observed": observed, "polls": .number(Double(polls))])
      }
      if let headless {
        let busy = !headless.app.isIdle
        headless.advance()
        if busy {
          fake += 1.0 / 60
        } else {
          let before = ProcessInfo.processInfo.systemUptime
          try await Task.sleep(nanoseconds: 2_000_000)
          idleReal += ProcessInfo.processInfo.systemUptime - before
        }
      } else {
        try await Task.sleep(nanoseconds: 16_000_000)
      }
    }
  }

  private static func check(_ condition: AutomationValue, window: AutomationValue) async throws -> (Bool, AutomationValue) {
    let expected = condition["expected"]
    if let name = condition["command"].string {
      guard let command = commands[name] else { throw AutomationError("unknown_command", "No command named \(name) is registered.") }
      let result = try await command(condition["arguments"])
      return (matches(result, expected), result)
    }
    if condition["idle"].bool == true {
      if let headless { return (headless.app.isIdle, ["idle": .bool(headless.app.isIdle)]) }
      let idle = await liveBackend?.isIdle() ?? true
      return (idle, ["idle": .bool(idle)])
    }
    var query: [String: AutomationValue] = ["op": "inspect", "visible": true, "limit": 1000, "window": window]
    for key in ["label", "type", "role", "element", "within"] where condition[key] != .null { query[key] = condition[key] }
    guard query["label"] != nil || query["element"] != nil || query["type"] != nil || condition["labelContains"] != .null else {
      throw AutomationError("invalid_argument", "until needs label, labelContains, type, element, command or idle.")
    }
    let elements = try await execute(.object(query))["elements"].array ?? []
    var matching = elements
    if let part = condition["labelContains"].string { matching = matching.filter { $0["label"].string?.contains(part) == true } }
    if expected != .null { matching = matching.filter { matches($0, expected) } }
    if condition["absent"].bool == true { return (matching.isEmpty, ["count": .number(Double(matching.count))]) }
    return (!matching.isEmpty, matching.first ?? ["count": 0])
  }

  /// Whether every `expected` field, by dotted path, equals the value's.
  static func matches(_ value: AutomationValue, _ expected: AutomationValue) -> Bool {
    guard let fields = expected.object else { return expected == .null }
    for (path, wanted) in fields {
      var current = value
      for part in path.split(separator: ".") {
        if let index = Int(part), let array = current.array { current = index < array.count ? array[index] : .null }
        else { current = current[String(part)] }
      }
      if current != wanted { return false }
    }
    return true
  }

  // MARK: - Saved state

  /// `save`: the windows, the preferences domain (dock layouts, `UIStorage`, windows to reopen)
  /// and the app's own `state.save` command's result, into a folder. `restore`: the reverse in
  /// this process (`only: "app"` for the command alone). Launching with the folder
  /// (`METALGRAPHICS_AUTOMATION_STATE`) restores the rest before the first window opens.
  private static func state(_ request: AutomationValue) async throws -> AutomationValue {
    switch request["action"].string {
    case "save":
      let folder = request["path"].string.map { URL(fileURLWithPath: $0, isDirectory: true) } ??
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_TEMP"] ?? NSTemporaryDirectory(), isDirectory: true)
          .appendingPathComponent("state-\(Int(Date().timeIntervalSince1970 * 1000))", isDirectory: true)
      guard folder.path.hasPrefix("/") else { throw AutomationError("invalid_argument", "path must be absolute.") }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      RetainedApplication.current?.saveWindows()
      DockSpace.saveAllNow()
      let domain = UIStorage.defaults.persistentDomain(forName: AutomationPreferences.domainName) ?? [:]
      try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)
        .write(to: folder.appendingPathComponent("defaults.plist"))
      var saved: [String: AutomationValue] = ["process": .string(ProcessInfo.processInfo.processName),
                                              "windows": .array(headless?.savedWindows() ?? [])]
      if let command = commands["state.save"] {
        saved["app"] = try await command(["directory": .string(folder.path)])
      }
      try JSONEncoder().encode(AutomationValue.object(saved)).write(to: folder.appendingPathComponent("state.json"))
      return ["path": .string(folder.path), "windows": .number(Double(saved["windows"]?.array?.count ?? 0)),
              "app": .bool(saved["app"] != nil), "keys": .number(Double(domain.count))]
    case "restore":
      guard let path = request["path"].string, path.hasPrefix("/"), let state = SavedState(folder: URL(fileURLWithPath: path, isDirectory: true)) else {
        throw AutomationError("invalid_argument", "restore needs the absolute path of a saved state folder.")
      }
      var restored: [AutomationValue] = []
      if request["only"].string != "app" {
        // Never over the user's own preferences: only a session's own suite takes them.
        if let suite = AutomationPreferences.suiteName {
          UIStorage.defaults.setPersistentDomain(state.defaults, forName: suite)
          DockSpace.restoreAll(from: state.defaults)
          restored.append("preferences")
        }
        if let headless, !state.windows.isEmpty { headless.reopen(state.windows); restored.append("windows") }
      }
      if let app = state.app, app != .null, let command = commands["state.restore"] {
        _ = try await command(app)
        restored.append("app")
      }
      if let headless { _ = headless.completeCommand([:]) }
      return ["restored": .array(restored)]
    default:
      throw AutomationError("invalid_argument", "state action must be save or restore.")
    }
  }

  private struct SavedState {
    var defaults: [String: Any]
    var windows: [(sceneID: String, storage: String)]
    var app: AutomationValue?

    /// The state this process was launched to restore.
    static var launching: SavedState? {
      guard let path = ProcessInfo.processInfo.environment[AutomationPreferences.stateVariable], !path.isEmpty else { return nil }
      return SavedState(folder: URL(fileURLWithPath: path, isDirectory: true))
    }

    init?(folder: URL) {
      guard let data = try? Data(contentsOf: folder.appendingPathComponent("state.json")),
            let value = try? JSONDecoder().decode(AutomationValue.self, from: data) else { return nil }
      let plist = (try? Data(contentsOf: folder.appendingPathComponent("defaults.plist")))
        .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
      self.defaults = plist ?? [:]
      self.windows = (value["windows"].array ?? []).compactMap { window in
        window["scene"].string.map { (sceneID: $0, storage: window["storage"].string ?? "") }
      }
      self.app = value["app"]
    }
  }

  nonisolated static func processCPUSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
  }
}
