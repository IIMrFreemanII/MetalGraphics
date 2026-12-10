import AppKit
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib

/// `swift run Agent`: the chats and Claude Code for the apps, apart from them. It finds the apps
/// serving an agent link (debug builds of the Storybook and the Renderer do), works on one at a
/// time, and keeps going when that app rebuilds or relaunches. docs/AgentModule.md ▸ The Agent app.
@main
enum AgentApp {
  @MainActor static func main() {
    // Started by Claude Code as the chat's tool server: relay, never start the UI.
    if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
      AgentToolBridge.run()
      exit(0)
    }
    AgentChatStore.appFolder = "AgentChats"
    AgentLogCapture.shared.start()
    AutomationFrameStats.isRecording = true
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: [scene]) {
      AutomationHost.enableLiveIfRequested(commands: automationCommands)
      start()
    } menus: { _, _ in }
  }

  static let scene = RetainedScene("Agent", id: "agent", kind: .single, defaultSize: CGSize(width: 980, height: 760), chrome: .translucent) { _ in
    AgentRoot()
  }

  /// The Agent app's own socket (mode "agent-app"): apps ask it to connect to them.
  @MainActor private static var requestServer: AutomationSocketServer?

  /// Watches for apps and connects to the first one (or `METALGRAPHICS_AGENT_APP`'s).
  @MainActor static func start() {
    let model = AgentAppModel.shared
    requestServer = try? AutomationSocketServer(app: "Agent", mode: "agent-app") { request in
      await MainActor.run { AgentAppModel.shared.handleAgentAppRequest(request) }
    }
    model.refreshApps()
    let wanted = ProcessInfo.processInfo.environment["METALGRAPHICS_AGENT_APP"] ?? model.environment.rememberedApp()
    if model.connections.isEmpty {
      if let app = wanted.flatMap({ name in model.apps.first { $0.app == name } }) {
        try? model.connect(app: app.app)
      } else if let wanted, model.environment.launchable.contains(wanted), model.environment.sourceRoot != nil {
        Task { @MainActor in try? await model.launch(app: wanted) }
      } else if let app = model.apps.first {
        try? model.connect(app: app.app)
      }
    }
    Task { @MainActor in
      while true {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        model.refreshApps()
        if model.connections.isEmpty, model.phase == .disconnected, let app = model.apps.first(where: { wanted == nil || $0.app == wanted }) {
          try? model.connect(app: app.app)
        }
      }
    }
  }

  /// The app as automation launches it headless.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: [scene], configure: { _ in }, commands: automationCommands)
  }

  /// `chat.*` and `agent.*` for the selected app's session, and the Agent app's own:
  /// `agent.apps`, `agent.connect` (adds a connection and selects it), `agent.disconnect` (the
  /// selected one, or `app`), `agent.status`, `agent.launchable` (the apps it
  /// can launch and which run) and `agent.launch` (build and start one that is not running, then connect).
  @MainActor static var automationCommands: [String: AutomationHost.Command] {
    var commands = AgentAutomation.commands { AgentAppModel.shared.session }
    // Attach only an app that is connected and is not the chat's own.
    let attach = commands["chat.attach"]
    commands["chat.attach"] = { a in
      let model = AgentAppModel.shared
      guard let app = a["app"].string, !app.isEmpty else { throw AutomationError.invalid("app is required.") }
      guard model.connections.contains(where: { $0.app.app == app }) else { throw AutomationError.invalid("\(app) is not connected.") }
      guard app != model.selectedApp else { throw AutomationError.invalid("\(app) is the chat's own app.") }
      return try await attach?(a) ?? .null
    }
    commands["agent.apps"] = { _ in
      let model = AgentAppModel.shared
      model.refreshApps()
      return ["apps": .array(model.apps.map { ["app": .string($0.app), "pid": .number(Double($0.pid))] }),
              "connected": model.connection.map { .string($0.app.app) } ?? .null,
              "connections": .array(model.connections.map { .string($0.app.app) }), "status": .string(model.status)]
    }
    commands["agent.connect"] = { a in
      guard let app = a["app"].string else { throw AutomationError.invalid("app is required.") }
      try AgentAppModel.shared.connect(app: app)
      return ["connected": .string(app), "status": .string(AgentAppModel.shared.status)]
    }
    commands["agent.launchable"] = { _ in
      let model = AgentAppModel.shared
      model.refreshApps()
      return ["apps": .array(model.launchableApps.map {
                ["app": .string($0.app), "running": .bool($0.pid != nil), "pid": $0.pid.map { .number(Double($0)) } ?? .null]
              }),
              "connected": model.connection.map { .string($0.app.app) } ?? .null, "status": .string(model.status)]
    }
    commands["agent.launch"] = { a in
      guard let app = a["app"].string else { throw AutomationError.invalid("app is required.") }
      try await AgentAppModel.shared.launch(app: app)
      return ["connected": .string(app), "status": .string(AgentAppModel.shared.status)]
    }
    commands["agent.disconnect"] = { a in
      let model = AgentAppModel.shared
      if let app = a["app"].string {
        guard model.connections.contains(where: { $0.app.app == app }) else {
          throw AutomationError.invalid("\(app) is not connected.")
        }
        model.disconnect(app: app)
      } else {
        model.disconnect()
      }
      return ["status": .string(model.status)]
    }
    commands["agent.status"] = { _ in
      let model = AgentAppModel.shared
      func name(_ phase: AgentAppModel.Phase) -> String {
        switch phase {
        case .disconnected: "disconnected"
        case .connected: "connected"
        case .building: "building"
        case .relaunching: "relaunching"
        case .launching: "launching"
        case .waiting: "waiting"
        case .failed: "failed"
        }
      }
      let phase = name(model.phase)
      let connections = model.connections.map { connection -> AutomationValue in
        ["app": .string(connection.app.app), "phase": .string(name(connection.phase)), "selected": .bool(connection.app.app == model.selectedApp)]
      }
      var launching = AutomationValue.null
      if case .launching(let app) = model.phase { launching = .string(app) }
      return ["phase": .string(phase), "status": .string(model.status), "connected": model.connection.map { .string($0.app.app) } ?? .null,
              "launching": launching, "connections": .array(connections),
              "tools": .number(Double(model.connection?.remote.catalog.definitions.count ?? 0))]
    }
    return commands
  }
}
