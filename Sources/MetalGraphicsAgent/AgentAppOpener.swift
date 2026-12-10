import Foundation
import MetalGraphicsAutomationProtocol

/// Brings the Agent app to an app that has no Agent app attached: asks a running one (its
/// "agent-app" discovery record) to connect to the app, or starts one for it.
@MainActor
public enum AgentAppOpener {
  public struct Environment {
    /// The socket path of the newest live Agent app, if one runs.
    public var findAgentApp: @MainActor () -> String? = { AutomationDiscovery.agentApps().last?["socket"].string }
    /// Sends a request to that socket, without waiting on the caller's main actor for the reply.
    public var request: @MainActor (_ socket: String, _ request: AutomationValue) -> Void = { socket, request in
      Task.detached { _ = try? SocketAgentLink(path: socket).send(request) }
    }
    /// Starts a process.
    public var start: @MainActor (_ executable: String, _ arguments: [String], _ folder: URL, _ environment: [String: String]) throws -> Void = {
      executable, arguments, folder, environment in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: executable)
      process.arguments = arguments
      process.currentDirectoryURL = folder
      process.environment = environment
      try process.run()
    }
    public var fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    public var now: () -> Date = Date.init
    public init() {}
  }

  public static var environment = Environment()
  /// When it last started an Agent app (one takes a while to appear): no second start within 30 s.
  static var lastStart: Date?

  /// Returns true when it asked an Agent app or started one; false when it can do neither.
  @discardableResult
  public static func open(app: String, sourceRoot: URL?) -> Bool {
    if let socket = environment.findAgentApp() {
      environment.request(socket, ["op": "agent.connectTo", "app": .string(app)])
      return true
    }
    if let last = lastStart, environment.now().timeIntervalSince(last) < 30 { return true }
    guard let root = sourceRoot else { return false }
    var variables = ProcessInfo.processInfo.environment
    variables["METALGRAPHICS_AGENT_APP"] = app
    let built = root.appendingPathComponent(".build/debug/Agent").path
    do {
      if environment.fileExists(built) {
        try environment.start(built, [], root, variables)
      } else {
        try environment.start("/usr/bin/env", ["swift", "run", "Agent"], root, variables)
      }
    } catch { return false }
    lastStart = environment.now()
    return true
  }

  /// Clears the last start and restores the default environment (tests).
  static func resetForTesting() {
    lastStart = nil
    environment = Environment()
  }
}
