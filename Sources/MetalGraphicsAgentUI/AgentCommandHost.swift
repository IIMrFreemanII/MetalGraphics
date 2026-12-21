import AppGraph
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// An agent host for an app with no tools of its own: the shared interface, log and core tools,
/// and the app's automation commands as two tools, `app_commands` and `app_command`; and, when
/// the app gives it providers (`installGraph`), an app graph for the `graph_*` tools.
@MainActor
public final class AgentCommandHost: AgentSessionHost {
  public let appName: String
  public let launchProfile: AgentLaunchProfile
  public let projectRoot: URL?
  public let builtInRules: AgentBuiltInRules
  /// The session this host serves, for the files its chat edited (`run_tests {affected: true}`).
  public weak var session: AgentSession?
  /// The app graph the `graph_*` tools and each turn's `<graph>` block read; nil until
  /// `installGraph`, and then the tools say the app has none.
  public private(set) var graph: AppGraphSession?
  private let commands: @MainActor () -> [String: AutomationHost.Command]
  private let about: String

  public init(appName: String, toolServer: String, commands: @escaping @MainActor () -> [String: AutomationHost.Command],
              about: String, projectRoot: URL? = nil, builtInRules: AgentBuiltInRules = .none) {
    self.appName = appName
    self.commands = commands
    self.about = about
    self.projectRoot = projectRoot
    self.builtInRules = builtInRules
    launchProfile = AgentLaunchProfile(toolServer: toolServer,
                                       builtIns: projectRoot == nil ? [] : ["Read", "Edit", "Write", "Glob", "Grep", "Bash"],
                                       projectRoot: projectRoot)
  }

  public var systemPrompt: String {
    "You work inside \(appName): \(about) Find what you need with ui_inspect (labels, types, values) and the app's "
      + "*.inspect commands, change it with ui_act or app_command (list them with app_commands), and check with ui_capture, "
      + "ui_audit and perf. " + (graph == nil ? "This app has no app graph." : graphLine) + "\n\n" + AgentPrompts.shared
  }

  private let graphLine = "graph_query finds what the app holds (its documents, this chat, the windows and their labelled "
    + "controls) by words or mg:// id, with their neighbours; graph_explain reads one node, graph_report gives an overview."

  /// Gives the host an app graph: the app's `providers` (its model's documents), then the session's
  /// chats and app events, then the windows with their labelled controls. Pull-only: nothing is
  /// read until a tool or command asks, and nothing runs per frame.
  @discardableResult
  public func installGraph(_ providers: [any AppGraphProvider], session: AgentSession) -> AppGraphSession {
    let graph = AppGraphSession(providers: providers + [
      ChatGraphProvider(store: session.store, catalog: catalog),
      AgentEventGraphProvider(inbox: session.events),
      WindowsGraphProvider(),
    ])
    self.graph = graph
    return graph
  }

  public static let commandsTool = AgentToolDefinition(
    name: "app_commands", description: "The names of the app's automation commands, sorted, one per line. Run one with app_command.",
    schema: AgentSchema.object([:]), effect: .readOnly)
  public static let commandTool = AgentToolDefinition(
    name: "app_command",
    description: "Run one of the app's automation commands (list them with app_commands) with its arguments object; returns its result as JSON.",
    schema: AgentSchema.object(["name": AgentSchema.string, "arguments": ["type": "object"]], required: ["name"]), effect: .document)

  public var catalog: AgentToolCatalog {
    var definitions = AgentUITools.definitions + [AgentLogCapture.definition] + AgentCoreTools.all + [Self.commandsTool, Self.commandTool]
    if projectRoot != nil { definitions += AgentDevTools.definitions(defaultProduct: appName) }
    return AgentToolCatalog(definitions: definitions)
  }

  public func summary(_ tool: String, _ arguments: AutomationValue) -> String {
    switch tool {
    case "app_command": return arguments["name"].string ?? ""
    case "app_commands": return ""
    default:
      return AgentUITools.summary(tool, arguments) ?? AgentLogCapture.summary(tool, arguments) ?? AgentDevTools.summary(tool, arguments)
        ?? AgentCoreTools.summary(tool, arguments) ?? ""
    }
  }

  public func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String {
    if tool == "app_command" { return "Run \(arguments["name"].string ?? "a command") in \(appName)?" }
    return AgentUITools.approvalTitle(tool, arguments) ?? AgentDevTools.approvalTitle(tool, arguments) ?? "Allow \(tool)?"
  }

  public func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: ["uri": .string(reference.uri)]), nil)
  }

  public func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {
    throw AutomationError("unsupported", "This app has no saved state to return to.")
  }

  public func call(_ tool: String, arguments a: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    switch tool {
    case "app_commands":
      return .text(commands().keys.sorted().joined(separator: "\n"))
    case "app_command":
      guard let name = a["name"].string, !name.isEmpty else { return .text("name is required.", isError: true) }
      guard let command = commands()[name] else {
        return .text("No command named \(name). app_commands lists them.", isError: true)
      }
      do {
        let arguments = a["arguments"]
        var outcome = AgentToolOutcome.json(try await command(arguments == .null ? .object([:]) : arguments))
        outcome.summary = name
        return outcome
      } catch {
        return .text((error as? AutomationError)?.message ?? "\(error)", isError: true)
      }
    case "app_logs":
      return AgentLogCapture.shared.call(tool, a, chatID: turn.chatID, turnStart: turn.started) ?? .text("Unknown tool \(tool).", isError: true)
    case "build", "run_tests":
      guard let projectRoot else {
        return .text("This app has no project folder: builds and tests need a debug build run from the package.", isError: true)
      }
      let edited = session?.store.chat(turn.chatID)?.editedFiles ?? []
      return await AgentDevTools.call(tool, a, root: projectRoot, defaultProduct: appName, selection: AgentTestSelection(rules: []),
                                      edited: edited, turn: turn) ?? .text("Unknown tool \(tool).", isError: true)
    default:
      if let outcome = await AgentUITools.call(tool, a, refusals: .standard) { return outcome }
      return .text("Unknown tool \(tool).", isError: true)
    }
  }
}

/// The chat panel's hooks for an app with no kinds of its own: a chip shows its kind's letter and
/// hue and the reference's id; opening and highlighting do nothing; no candidates.
public final class AgentCommandPanelHost: AgentPanelHost, @unchecked Sendable {
  @MainActor public let session: AgentSession
  public let store: AgentChatStore

  @MainActor public init(session: AgentSession) {
    self.session = session
    store = session.store
  }

  public func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay {
    AgentChipDisplay(letter: String(reference.kind.rawValue.prefix(1)).uppercased(), hue: reference.kind.hue, label: sentLabel ?? reference.id)
  }
}

/// What an app with an `AgentCommandHost` keeps alive: its session, host and panel host. The
/// app calls `runToolBridgeIfRequested` and `prepare` first in `main`, and `serve` where its
/// window is created (never in headless or test paths).
@MainActor
public final class AgentCommandApp {
  public let host: AgentCommandHost
  public let session: AgentSession
  public let panel: AgentCommandPanelHost

  /// Started by Claude Code as the chat's tool server: relay, never start the UI.
  public static func runToolBridgeIfRequested() {
    guard CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) else { return }
    AgentToolBridge.run()
    exit(0)
  }

  /// The chats' folder, the log capture for `app_logs` and the frame counts for `perf`: before
  /// anything reads the chat store and before any window opens.
  public static func prepare(chatsFolder: String) {
    AgentChatStore.appFolder = chatsFolder
    AgentLogCapture.shared.start()
    AutomationFrameStats.isRecording = true
  }

  /// The package root in debug builds: `METALGRAPHICS_SOURCE_ROOT`, else the nearest folder above
  /// the calling file with a `Package.swift`, wherever the app's package is (this repository, or an
  /// app's repository of its own). Nil in release or when the sources are not there.
  public static func sourceRoot(file: String = #filePath) -> URL? {
    #if DEBUG
    if let root = ProcessInfo.processInfo.environment["METALGRAPHICS_SOURCE_ROOT"], !root.isEmpty {
      let url = URL(fileURLWithPath: root, isDirectory: true)
      return FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) ? url : nil
    }
    return AgentProjectRoot.package(containing: file)
    #else
    return nil
    #endif
  }

  /// Serves the app's agent link: a session on a command host, the panel hooks, the way to open the
  /// Agent app, and the link itself when it is enabled (debug builds). `graph`: the app's graph
  /// providers, for an app graph (`AgentCommandHost.installGraph`); nil, none.
  @discardableResult
  public static func serve(app: String, toolServer: String, about: String, commands: @escaping @MainActor () -> [String: AutomationHost.Command],
                           sourceRoot: URL?, store: AgentChatStore? = nil, graph: [any AppGraphProvider]? = nil) -> AgentCommandApp {
    let host = AgentCommandHost(appName: app, toolServer: toolServer, commands: commands, about: about, projectRoot: sourceRoot)
    let store = store ?? AgentChatStore(directory: AgentChatStore.defaultDirectory(environment: ProcessInfo.processInfo.environment))
    let session = AgentSession(store: store, host: host, builtInRules: host.builtInRules)
    host.session = session
    if let graph { host.installGraph(graph, session: session) }
    let panel = AgentCommandPanelHost(session: session)
    let result = AgentCommandApp(host: host, session: session, panel: panel)
    AgentPanelLink.serve(panel, on: session.link)
    session.link.openAgentApp = { AgentAppOpener.open(app: app, sourceRoot: sourceRoot) }
    session.link.serveIfEnabled(app: app)
    return result
  }

  init(host: AgentCommandHost, session: AgentSession, panel: AgentCommandPanelHost) {
    self.host = host
    self.session = session
    self.panel = panel
  }
}
