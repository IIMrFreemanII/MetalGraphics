import AppKit
import Foundation
@_spi(Testing) import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsSmoke

/// Serves an app's headless copy in this process, through the same automation host the socket
/// uses: what a smoke check does over MCP, without building, launching or a socket, on the
/// app's fake clock. One copy at a time per process (the library's globals belong to it);
/// `fresh()` replaces it with a new one, as a new process would start.
public final class InProcessDriver: SmokeDriver, @unchecked Sendable {
  public let context = SmokeContext.inProcess
  private let automationApp: AutomationApp
  @MainActor private var app: HeadlessApp?
  private var width = 900.0, height = 600.0

  public init(app: AutomationApp) { self.automationApp = app }

  @MainActor public func launch(app name: String, arguments: [String: AutomationValue]) async throws {
    width = arguments["width"]?.number ?? 900
    height = arguments["height"]?.number ?? 600
    try start()
  }

  @MainActor private func start() throws {
    _ = NSApplication.shared
    let app = try AutomationHost.makeHeadless(automationApp, width: width, height: height)
    self.app = app
    AutomationHost.serveInProcess(app, commands: automationApp.commands)
  }

  @MainActor public func call(_ tool: String, _ arguments: [String: AutomationValue]) async throws -> AutomationValue {
    switch tool {
    case "relaunch", "logs", "launch", "apps":
      return ["error": ["code": "unsupported", "message": .string("\(tool) needs a process: run it with `swift run Smoke`")]]
    case "session_close":
      await close()
      return ["closed": true]
    default:
      var message = arguments
      message.removeValue(forKey: "session")
      message["op"] = .string(tool)
      return await AutomationHost.handleInProcess(.object(message))
    }
  }

  @MainActor public func fresh() async throws {
    await close()
    try start()
  }

  @MainActor public func tick() async { app?.step() }

  @MainActor public func close() async {
    AutomationHost.stopServingInProcess()
    app?.close()
    app = nil
  }
}

/// One in-memory smoke session at a time per process: the library's globals belong to one app,
/// and Swift Testing runs suites side by side. Every in-process run holds this.
public actor SmokeLock {
  public static let shared = SmokeLock()
  private var held = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  public func run<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
    await acquire()
    defer { release() }
    return try await body()
  }

  private func acquire() async {
    if !held { held = true; return }
    await withCheckedContinuation { waiting.append($0) }
  }

  private func release() {
    if waiting.isEmpty { held = false } else { waiting.removeFirst().resume() }
  }
}
