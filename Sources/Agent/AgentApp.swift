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

  /// `chat.*` and `agent.*` for the selected app's session, and the Agent app's own
  /// (`agent.apps.add` takes a package folder whose apps it can then launch, `agent.apps.forget` one):
  /// `agent.apps`, `agent.connect` (adds a connection and selects it), `agent.disconnect` (the
  /// selected one, or `app`), `agent.status`, `agent.launchable` (the apps it
  /// can launch and which run; an app in a package of its own with its `build` command and
  /// `executable`) and `agent.launch` (build and start one that is not running, then connect).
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
      let known = model.knownApps()
      return ["apps": .array(model.launchableApps.map { app in
                let entry = known.first { $0.app == app.app }
                return ["app": .string(app.app), "running": .bool(app.pid != nil), "pid": app.pid.map { .number(Double($0)) } ?? .null,
                        "folder": app.folder.map { .string($0) } ?? .null,
                        "build": entry.map { .array($0.buildCommand.map(AutomationValue.string)) } ?? .null,
                        "executable": entry.map { .string($0.executablePath) } ?? .null]
              }),
              "connected": model.connection.map { .string($0.app.app) } ?? .null, "status": .string(model.status)]
    }
    // Apps in packages of their own: "Add App Folder…" and its context menu's "Forget".
    commands["agent.apps.add"] = { a in
      guard let path = a["folder"].string, path.hasPrefix("/") else { throw AutomationError.invalid("folder (absolute) is required.") }
      let added = try await AgentAppModel.shared.addApps(folder: URL(fileURLWithPath: path, isDirectory: true))
      return ["added": .array(added.map { ["app": .string($0.app), "folder": .string($0.folder)] })]
    }
    commands["agent.apps.forget"] = { a in
      guard let app = a["app"].string else { throw AutomationError.invalid("app is required.") }
      AgentAppModel.shared.forgetApp(app)
      return ["forgotten": .string(app)]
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
    addSweepCommands(to: &commands)
    return commands
  }

  /// A run as `agent.sweeps` lists it.
  @MainActor static func sweepValue(_ run: AgentSweepRun, chatID: UUID) -> AutomationValue {
    ["id": .string(run.id.uuidString), "chatID": .string(chatID.uuidString), "title": .string(run.title), "state": .string(run.state.rawValue),
     "done": .number(Double(run.done)), "total": .number(Double(run.items.count)), "spentUSD": .number(run.spentUSD),
     "turns": .number(Double(run.turns)), "findings": .number(Double(run.findings.count)),
     "reportPath": run.reportPath.map { .string($0) } ?? .null]
  }

  /// `agent.sweeps`, `agent.sweep.start`, `.status`, `.pause`, `.resume` and `.cancel`: on the selected app, or the connected one `app` names.
  @MainActor private static func addSweepCommands(to commands: inout [String: AutomationHost.Command]) {
    func connection(_ a: AutomationValue) throws -> AgentAppModel.Connection {
      try AgentAppModel.shared.sweepConnection(app: a["app"].string)
    }
    func run(_ a: AutomationValue, _ connection: AgentAppModel.Connection) throws -> (run: AgentSweepRun, chatID: UUID) {
      guard let text = a["id"].string, let id = UUID(uuidString: text), let chatID = connection.sweeper.runs[id],
            let run = connection.sweeper.run(id) else { throw AutomationError.invalid("id must be the id of a sweep run.") }
      return (run, chatID)
    }
    func references(_ a: AutomationValue) throws -> [AgentReference]? {
      guard let uris = a["uris"].array else { return nil }
      return try uris.map { value in
        guard let uri = value.string, let reference = AgentReference.parse(uri) else { throw AutomationError.invalid("uris must be mg:// URIs.") }
        return reference
      }
    }
    commands["agent.sweeps"] = { a in
      let connection = try connection(a)
      let templates = connection.remote.sweepTemplates.map { template -> AutomationValue in
        ["id": .string(template.id), "title": .string(template.title), "batch": .number(Double(template.batch)),
         "items": .number(Double(connection.remote.sweepItems(template: template.id).count))]
      }
      let sweeper = connection.sweeper
      let runs = sweeper.runs.sorted { $0.key.uuidString < $1.key.uuidString }.compactMap { id, chatID in
        sweeper.run(id).map { sweepValue($0, chatID: chatID) }
      }
      return ["templates": .array(templates), "runs": .array(runs)]
    }
    commands["agent.sweep.start"] = { a in
      let model = AgentAppModel.shared
      let connection = try connection(a)
      let uris = try references(a)
      let id: UUID
      if let template = a["template"].string {
        id = try model.startSweep(on: connection, template: template, uris: uris, budget: a["budget"].number, maxTurns: a["maxTurns"].number.map(Int.init))
      } else {
        guard let title = a["title"].string, !title.isEmpty else { throw AutomationError.invalid("template, or title and prompt, is required.") }
        guard let prompt = a["prompt"].string, !prompt.isEmpty else { throw AutomationError.invalid("prompt is required.") }
        guard let uris, !uris.isEmpty else { throw AutomationError.invalid("uris is required: the items to sweep.") }
        id = try connection.sweeper.start(title: title, prompt: prompt, items: uris, batch: a["batch"].number.map(Int.init) ?? 5,
                                          budgetUSD: a["budget"].number, maxTurns: a["maxTurns"].number.map(Int.init))
      }
      let started = try run(["id": .string(id.uuidString)], connection)
      return sweepValue(started.run, chatID: started.chatID)
    }
    commands["agent.sweep.status"] = { a in
      let connection = try connection(a)
      let found = try run(a, connection)
      var value = sweepValue(found.run, chatID: found.chatID).object ?? [:]
      value["findings"] = .array(found.run.findings.map(AgentAutomation.findingValue))
      return .object(value)
    }
    for (name, action) in [("pause", { (sweeper: AgentSweeper, id: UUID) in sweeper.pause(id) }),
                           ("resume", { $0.resume($1) }), ("cancel", { $0.cancel($1) })] {
      commands["agent.sweep." + name] = { a in
        let connection = try connection(a)
        let found = try run(a, connection)
        action(connection.sweeper, found.run.id)
        let after = try run(a, connection)
        return sweepValue(after.run, chatID: after.chatID)
      }
    }
  }
}
