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

  /// Call before creating native windows. Returns false unless headless mode was requested;
  /// when enabled, serves requests on the AppKit run loop without showing a window.
  public static func runHeadlessIfRequested(
    scenes: [RetainedScene], configure: (HeadlessApp) -> Void = { _ in },
    commands: [String: Command] = [:],
    menus: @MainActor (NSMenu, NSMenu) -> Void = { _, _ in }
  ) -> Bool {
    let environment = ProcessInfo.processInfo.environment
    guard environment["METALGRAPHICS_AUTOMATION_MODE"] == "headless" else { return false }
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
      guard width * height * scale * scale <= 16_777_216 else {
        throw AutomationError("invalid_configuration", "The headless target must not exceed 16 million pixels.")
      }
      let resizedScenes = scenes.map { RetainedScene($0.title, id: $0.id, kind: $0.kind, defaultSize: CGSize(width: width, height: height), chrome: $0.chrome, root: $0.root) }
      let nativeApp = NSApplication.shared
      nativeApp.setActivationPolicy(.accessory)
      let app = HeadlessApp(scenes: resizedScenes, pixelsPerPoint: Float(scale))
      configure(app)
      // The live app's menu bar, so a ⌘ or ⌃ key reaches the same commands. An accessory app
      // shows no menu bar.
      RetainedAppMenus.install(scenes: scenes, customize: menus)
      if let theme = environment["METALGRAPHICS_AUTOMATION_THEME"] {
        guard theme == "light" || theme == "dark" else { app.close(); throw AutomationError("invalid_configuration", "Theme must be light or dark.") }
        app.setAppearance(theme == "dark" ? .dark : .light)
      }
      app.launch()
      app.settle(maxFrames: 120)
      let backend = HeadlessAutomation(app: app)
      headless = backend
      server = try AutomationSocketServer(app: ProcessInfo.processInfo.processName, mode: "headless") { request in
        await respond(request, commands: commands) { try await backend.execute($0) }
      }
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

  /// Call once during native app startup. Only live mode enables this endpoint.
  public static func enableLiveIfRequested(commands: [String: Command] = [:]) {
    guard ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_MODE"] == "live", server == nil else { return }
    do {
      let backend = LiveAutomation()
      live = backend
      server = try AutomationSocketServer(app: ProcessInfo.processInfo.processName, mode: "live") { request in
        await respond(request, commands: commands) { try await backend.execute($0) }
      }
    } catch {
      live = nil
      FileHandle.standardError.write(Data("MetalGraphics automation: \(error.localizedDescription)\n".utf8))
    }
  }

  private static func respond(
    _ request: AutomationValue, commands: [String: Command],
    execute: (AutomationValue) async throws -> AutomationValue
  ) async -> AutomationValue {
    do {
      if request["op"].string == "batch" {
        guard let actions = request["actions"].array ?? request["steps"].array, actions.count <= 200 else {
          throw AutomationError("invalid_argument", "batch requires at most 200 actions.")
        }
        var results: [AutomationValue] = []
        for (index, action) in actions.enumerated() {
          guard action["op"].string != "batch" else { throw AutomationError("invalid_argument", "Nested batches are unsupported.") }
          var fields = action.object ?? [:]
          if fields["window"] == nil { fields["window"] = request["window"] }
          let result = await respond(.object(fields), commands: commands, execute: execute)
          if result["error"] != .null {
            return ["completed": false, "failedIndex": .number(Double(index)), "results": .array(results), "error": result["error"]]
          }
          results.append(result)
        }
        return ["completed": true, "results": .array(results)]
      }
      if request["op"].string == "command" {
        guard let name = request["name"].string else {
          return ["commands": .array(commands.keys.sorted().map(AutomationValue.string))]
        }
        if let command = commands[name] {
          let result = try await command(request["arguments"])
          return headless?.completeCommand(result) ?? result
        }
      }
      return try await execute(request)
    } catch let error as AutomationError { return ["error": error.value] }
    catch { return ["error": AutomationError("operation_failed", error.localizedDescription).value] }
  }
}
