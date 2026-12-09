import CoreGraphics
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// Goldens are recorded in the Storybook window `ComponentGoldenTests` opens: the scene's default
/// size (1280 × 820) at 2 pixels per point, where a tall story runs under the dock's tab bar. A
/// canvas of any other size draws a different picture, so when this app's window is not that one,
/// `golden_compare` and `golden_update` run in a headless Storybook of that geometry, started the
/// first time and closed after 10 idle minutes, with the shown story and its args.
@MainActor
final class StorybookGoldenReference {
  static let shared = StorybookGoldenReference()
  static var windowSize: CGSize { StorybookScenes.main.defaultSize }
  static let scale: Double = 2

  private let queue = DispatchQueue(label: "MetalGraphics.StorybookGoldenReference", qos: .userInitiated)
  private let backend = Backend()
  private lazy var idle = StorybookIdleTimer(timeout: 600) { [weak self] in self?.close() }

  /// Whether this process draws the canvas exactly as the golden tests do (a headless window of that
  /// size and scale), so it compares and records in place.
  static var isAtGoldenGeometry: Bool {
    guard let app = StorybookCanvas.headlessApp, let window = app.window(StorybookScenes.main.id) else { return false }
    return Double(window.size.x) == Double(windowSize.width) && Double(window.size.y) == Double(windowSize.height)
      && Double(app.pixelsPerPoint) == scale
  }

  /// The Storybook executable the reference session runs: this one, or a built one beside the
  /// test bundle (`METALGRAPHICS_STORYBOOK` overrides).
  nonisolated static func executable(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
    let files = FileManager.default
    if let path = environment["METALGRAPHICS_STORYBOOK"], !path.isEmpty {
      return files.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }
    if let main = Bundle.main.executableURL, main.lastPathComponent == "Storybook" { return main }
    var folders = [Bundle.main.bundleURL.deletingLastPathComponent()]
    for bundle in Bundle.allBundles where bundle.bundleURL.pathExtension == "xctest" {
      folders.append(bundle.bundleURL.deletingLastPathComponent())
    }
    return folders.map { $0.appendingPathComponent("Storybook") }.first { files.isExecutableFile(atPath: $0.path) }
  }

  /// Runs one of the reference session's agent tools on `story` with `args`; answers its `agent.call` reply.
  func call(_ tool: String, story: StoryID, args: [String: StoryValue]) async throws -> AutomationValue {
    guard let executable = Self.executable() else {
      throw AutomationError("no_storybook", "No built Storybook was found for the golden reference. Set METALGRAPHICS_STORYBOOK.")
    }
    idle.touch()
    let plan = Backend.Plan(executable: executable.path, story: story.rawValue,
                            args: args.sorted { $0.key < $1.key }.map { ($0.key, StorybookAutomation.value($0.value)) }, tool: tool,
                            width: Double(Self.windowSize.width), height: Double(Self.windowSize.height), scale: Self.scale)
    let backend = self.backend
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do { continuation.resume(returning: try backend.run(plan)) } catch { continuation.resume(throwing: error) }
      }
    }
  }

  func close() {
    idle.cancel()
    let backend = self.backend
    queue.async { backend.close() }
  }

  /// The launcher and its session; used on `queue` only.
  final class Backend: @unchecked Sendable {
    struct Plan: Sendable {
      var executable: String
      var story: String
      var args: [(String, AutomationValue)]
      var tool: String
      var width: Double
      var height: Double
      var scale: Double
    }

    private let launcher = AutomationLauncher()
    private var session: AutomationValue?
    private var connection: AutomationConnection?

    func close() {
      if let session { try? launcher.close(session["session"].string ?? "", app: session) }
      session = nil
      connection = nil
    }

    func run(_ plan: Plan) throws -> AutomationValue {
      let connection = try ensure(plan)
      _ = try command(connection, "storybook.select", ["story": .string(plan.story)])
      for (name, value) in plan.args { _ = try? command(connection, "storybook.setArg", ["name": .string(name), "value": value]) }
      return try command(connection, "agent.call", ["tool": .string(plan.tool)])
    }

    private func ensure(_ plan: Plan) throws -> AutomationConnection {
      if let connection, session != nil, (try? connection.call(["op": "windows"]))?["error"] == .null { return connection }
      close()
      let arguments: AutomationValue = [
        "executable": .string(plan.executable), "mode": "headless", "width": .number(plan.width),
        "height": .number(plan.height), "scale": .number(plan.scale),
      ]
      let value = try launcher.launch(arguments)
      guard let name = value["session"].string, let socket = value["socket"].string else {
        throw AutomationError("launch_failed", "The golden reference Storybook published no session.")
      }
      let connection = try launcher.connection(for: name, socket: socket)
      self.connection = connection
      session = value
      return connection
    }

    private func command(_ connection: AutomationConnection, _ name: String, _ arguments: AutomationValue) throws -> AutomationValue {
      let response = try connection.call(["op": "command", "name": .string(name), "arguments": arguments])
      if response["error"] != .null {
        throw AutomationError(response["error"]["code"].string ?? "command", response["error"]["message"].string ?? "\(name) failed.")
      }
      return response
    }
  }
}
