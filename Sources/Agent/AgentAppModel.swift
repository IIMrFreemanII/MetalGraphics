import AppKit
import Darwin
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The Agent app's state: the apps serving an agent link, the one it works on, and that app's
/// chats. It owns the `AgentSession` (and so Claude Code) of each app it connects to, with chats of
/// its own per app, and talks to the app through a `RemoteAppHost`. So rebuilding or relaunching
/// the app no longer ends a turn: `app_relaunch` is answered here, building the app while it runs,
/// replacing its process and reconnecting, inside the same tool call.
@MainActor
final class AgentAppModel {
  static let shared = AgentAppModel()

  /// An app serving an agent link.
  struct LinkedApp: Equatable, Sendable {
    var app: String
    var pid: Int32
    var socket: String
  }

  /// Where the connection is.
  enum Phase: Equatable {
    case disconnected
    case connected
    case building
    case relaunching
    /// An app that was not running is being built and started (its name).
    case launching(String)
    /// The connected app's process is gone (it quit or crashed, not `app_relaunch`): the
    /// connection and its turn stay, and reattach to the app's next instance serving a link.
    case waiting
    case failed(String)
  }

  /// One connected app: its link, host, session and panel host.
  @MainActor final class Connection {
    var app: LinkedApp
    let link: AgentLinkTransport
    let remote: RemoteAppHost
    let session: AgentSession
    let panel: AgentMultiAppPanelHost
    /// The host the session runs on: `remote`, plus the apps the selected chat attaches. The session holds it unowned.
    let host: AgentMultiAppHost
    /// The app's inline edits, run in this session.
    let inline: AgentInlineRelay
    /// The newest app event handed over.
    var lastEvent = 0
    /// Where this connection is, apart from the others.
    var phase: Phase = .connected
    /// What the sweeper's sessions get, the same as the chats' own.
    private let sweepEnvironment: [String: String]
    private let sweepTransportFactory: AgentTransportFactory
    /// Whether `sweeper` was made (`changed()` reads sweeps only of connections that have started one).
    private(set) var hasSweeper = false
    /// Tells the model a sweep changed.
    var onSweepChange: (@MainActor () -> Void)?
    /// The sweeps of this app: a session of their own on the primary host (read-only tools only), in this connection's chats.
    lazy var sweeper: AgentSweeper = {
      let sweeper = AgentSweeper(base: remote, store: session.store, environment: sweepEnvironment, transportFactory: sweepTransportFactory)
      sweeper.onChange = { [weak self] in self?.onSweepChange?() }
      hasSweeper = true
      return sweeper
    }()
    /// The templates, for the chat panel's `/sweep` entries on the window thread: read from the app when it connects.
    let templates = TemplateCache()

    final class TemplateCache: @unchecked Sendable {
      private let lock = NSLock()
      private var stored: [(id: String, title: String)] = []
      var value: [(id: String, title: String)] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
      }
    }

    init(app: LinkedApp, link: AgentLinkTransport, remote: RemoteAppHost, host: AgentMultiAppHost, session: AgentSession,
         panel: AgentMultiAppPanelHost, sweepEnvironment: [String: String] = ProcessInfo.processInfo.environment,
         sweepTransportFactory: @escaping AgentTransportFactory = { ClaudeCLITransport() }) {
      self.sweepEnvironment = sweepEnvironment
      self.sweepTransportFactory = sweepTransportFactory
      self.app = app
      self.host = host
      self.link = link
      self.remote = remote
      self.session = session
      self.panel = panel
      self.inline = AgentInlineRelay(session: session, link: link)
    }
  }

  /// What the model reaches outside itself, replaceable in tests.
  struct Environment {
    var discover: @MainActor () -> [LinkedApp] = {
      AutomationDiscovery.agentLinks().compactMap { v in
        guard let app = v["app"].string, let socket = v["socket"].string, let pid = v["pid"].number else { return nil }
        return LinkedApp(app: app, pid: Int32(pid), socket: socket)
      }
    }
    var makeLink: @MainActor (LinkedApp) -> AgentLinkTransport = { SocketAgentLink(path: $0.socket) }
    var reconnect: @MainActor (AgentLinkTransport, LinkedApp) -> Void = { link, app in (link as? SocketAgentLink)?.reconnect(path: app.socket) }
    /// The chats of one app.
    var store: @MainActor (String) -> AgentChatStore = { app in
      AgentChatStore(directory: AgentChatStore.defaultDirectory(environment: ProcessInfo.processInfo.environment)?
        .appendingPathComponent(app, isDirectory: true))
    }
    var transportFactory: AgentTransportFactory = { ClaudeCLITransport() }
    var sessionEnvironment: [String: String] = ProcessInfo.processInfo.environment
    var run: AgentProcessRunner = .swift
    /// Starts the app's executable in its project folder; returns its process id.
    var launch: @MainActor (String, URL) throws -> Int32 = { executable, folder in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: executable)
      process.currentDirectoryURL = folder
      // Not the Agent app's own automation identity (when MCP launched it): the app runs as
      // itself, with windows and its agent link.
      process.environment = AutomationChildEnvironment.of(ProcessInfo.processInfo.environment)
      try process.run()
      return process.processIdentifier
    }
    /// Ends a process and waits (at most 5 s) for it to go.
    var terminate: @MainActor (Int32) async -> Void = { pid in
      guard pid > 0 else { return }
      kill(pid, SIGTERM)
      for _ in 0..<50 where kill(pid, 0) == 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
      if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }
    /// How long a relaunched app may take to serve its link again.
    var relaunchTimeout: TimeInterval = 60
    /// The apps of this repository it knows how to build and start. Apps in repositories of their
    /// own (the Renderer, the Editor…) are added by folder or remembered once connected.
    var launchable: [String] = ["Storybook", "ImmediateStorybook", "Demo"]
    /// Apps beside the library that build their own way, each with its folder relative to
    /// `sourceRoot`: listed (and launchable) when that folder exists, and a remembered entry of
    /// the same app takes their build command and executable.
    var siblingApps: [KnownApp] = [AgentAppModel.aiStudio]
    /// Apps in packages of their own it has connected to or been given, with their folders.
    var knownApps: @MainActor () -> [KnownApp] = {
      guard let data = UIStorage.defaults.data(forKey: "agent.knownApps") else { return [] }
      return (try? JSONDecoder().decode([KnownApp].self, from: data)) ?? []
    }
    var rememberKnownApps: @MainActor ([KnownApp]) -> Void = { apps in
      UIStorage.defaults.set(try? JSONEncoder().encode(apps), forKey: "agent.knownApps")
    }
    /// A package's executable products (`swift package describe`).
    var executableProducts: (URL) async throws -> [String] = { folder in
      try await Task.detached {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", "package", "describe", "--type", "json"]
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let described = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let products = described["products"] as? [[String: Any]] else {
          throw AutomationError("no_package", "swift package describe failed in \(folder.path).")
        }
        return products.compactMap { product in
          guard let type = product["type"] as? [String: Any], type["executable"] != nil else { return nil }
          return product["name"] as? String
        }
      }.value
    }
    /// The package root to build in (nil: nothing can be launched).
    var sourceRoot: URL? = AgentAppModel.defaultSourceRoot
    /// The app it worked on last.
    var rememberedApp: @MainActor () -> String? = { UIStorage.defaults.string(forKey: "agent.lastApp") }
    var remember: @MainActor (String) -> Void = { UIStorage.defaults.set($0, forKey: "agent.lastApp") }
    /// How often the app's inbox is read while connected (0: never; tests read it by hand).
    var pollInterval: TimeInterval = 0.5
    /// Brings the Agent app's window forward.
    var activate: @MainActor () -> Void = { NSApplication.shared.activate(ignoringOtherApps: true) }
  }

  /// The package root: `METALGRAPHICS_SOURCE_ROOT`, else this file's place in the tree. Debug builds
  /// only; nil in Release or when the sources are not there.
  nonisolated static var defaultSourceRoot: URL? {
    #if DEBUG
    func valid(_ url: URL) -> URL? {
      FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) ? url : nil
    }
    if let root = ProcessInfo.processInfo.environment["METALGRAPHICS_SOURCE_ROOT"], !root.isEmpty {
      return valid(URL(fileURLWithPath: root, isDirectory: true))
    }
    // This file is Sources/Agent/AgentAppModel.swift.
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    return valid(url)
    #else
    return nil
    #endif
  }

  var environment = Environment()
  /// The window's readers (on its thread).
  nonisolated static let changes = ModelObservers()

  /// What the window shows, readable from its thread (a window builds and updates its tree on a
  /// thread of its own): published on every change.
  struct View: Sendable {
    var apps: [LinkedApp] = []
    var launchable: [LaunchableApp] = []
    var status = "No app is serving an agent link"
    /// The selected app: the one whose chats the window shows.
    var connected: String?
    /// Every connected app, in connect order.
    var connectedApps: [String] = []
    var connection = 0
    var panel: AgentMultiAppPanelHost?
    /// The running and paused sweeps of every connected app.
    var sweeps: [SweepRow] = []
  }

  /// One running or paused sweep, for the sidebar.
  struct SweepRow: Equatable, Sendable {
    var app: String
    var runID: UUID
    var chatID: UUID
    var title: String
    var state: String
    var done: Int
    var total: Int
    var spentUSD: Double
  }
  private final class ViewBox: @unchecked Sendable {
    let lock = NSLock()
    var value = View()
  }
  private nonisolated static let box = ViewBox()
  nonisolated static var view: View { box.lock.withLock { box.value } }
  private var connectionNumber = 0

  /// A connection a closure made before it exists reaches, without keeping it alive.
  private final class ConnectionReference {
    weak var connection: Connection?
  }

  /// The connected apps' panels by app name, readable from a window thread (a chat panel asks which apps it can also use).
  private final class PanelRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var panels: [String: RemoteAgentPanelHost] = [:]
    var value: [String: RemoteAgentPanelHost] {
      get { lock.withLock { panels } }
      set { lock.withLock { panels = newValue } }
    }
  }
  private let panelRegistry = PanelRegistry()

  /// Publishes the panels of the connected apps and tells every chat panel, which rebuilds its "Also use" row.
  private func publishPanels() {
    var published: [String: RemoteAgentPanelHost] = [:]
    for connection in connections { published[connection.app.app] = connection.panel.primary }
    panelRegistry.value = published
    for connection in connections { connection.panel.observers.notify() }
  }

  /// Publishes the window's view and tells the window.
  private func changed() {
    let view = View(apps: apps, launchable: launchableApps, status: status, connected: connection?.app.app,
                    connectedApps: connections.map(\.app.app), connection: connection == nil ? 0 : connectionNumber,
                    panel: connection?.panel, sweeps: sweepRows())
    Self.box.lock.withLock { Self.box.value = view }
    Self.changes.notify()
  }
  /// The running and paused sweeps of every connection that has a sweeper.
  private func sweepRows() -> [SweepRow] {
    var rows: [SweepRow] = []
    for connection in connections where connection.hasSweeper {
      let sweeper = connection.sweeper
      for (runID, chatID) in sweeper.runs.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
        guard let run = sweeper.run(runID), run.state == .running || run.state == .paused else { continue }
        rows.append(SweepRow(app: connection.app.app, runID: runID, chatID: chatID, title: run.title, state: run.state.rawValue,
                             done: run.done, total: run.items.count, spentUSD: run.spentUSD))
      }
    }
    return rows
  }

  private(set) var apps: [LinkedApp] = []
  /// Every connected app, in connect order.
  private(set) var connections: [Connection] = []
  /// The app whose chats the window shows and the `chat.*` commands drive.
  private(set) var selectedApp: String?
  /// The selected app's connection.
  var connection: Connection? { selectedApp.flatMap { name in connections.first { $0.app.app == name } } }
  /// The app being built and started by `launch`.
  private var launchingApp: String?
  /// Why the last launch failed; shown while no connection is selected.
  var lastFailure: String?
  /// `.launching` while an app is built and started, else the selected connection's phase. With
  /// nothing selected, the last launch's failure (`.failed`), else `.disconnected`.
  var phase: Phase {
    if let launchingApp { return .launching(launchingApp) }
    if let connection { return connection.phase }
    if let lastFailure { return .failed(lastFailure) }
    return .disconnected
  }
  /// What the status row says.
  var status: String {
    if let connection {
      let name = connection.app.app
      switch connection.phase {
      case .disconnected: return apps.isEmpty ? "No app is serving an agent link" : "Not connected"
      case .connected: return "\(name) · connected"
      case .building: return "Building \(name)…"
      case .relaunching: return "Relaunching \(name)…"
      case .launching(let app): return "Building and starting \(app)…"
      case .waiting: return "\(name) quit · waiting for it to come back"
      case .failed(let message): return message
      }
    }
    if let launchingApp { return "Building and starting \(launchingApp)…" }
    if let lastFailure { return lastFailure }
    return apps.isEmpty ? "No app is serving an agent link" : "Not connected"
  }

  /// Selects `name`'s connection (nil: none); the window swaps its chat when the selection changes.
  private func select(_ name: String?) {
    guard selectedApp != name else { return }
    selectedApp = name
    connectionNumber += 1
  }
  /// An app the Agent app can show: one it can launch, or one serving a link.
  struct LaunchableApp: Equatable, Sendable {
    var app: String
    /// The running instance's process id; nil when it is not running.
    var pid: Int32?
    /// The package it is built in, for an app outside this repository; nil for a built-in one.
    var folder: String? = nil
  }

  /// An app in a package of its own (a repository beside the library, docs/ConsumerProjectsPlan.md)
  /// that the Agent app connected to or was given with "Add App Folder…": what it needs to build
  /// and start it. Kept in its preferences.
  struct KnownApp: Codable, Equatable, Sendable {
    var app: String
    /// The package's folder, absolute.
    var folder: String
    /// What builds it, run in `folder` through `/usr/bin/env`; nil: `swift build --product <app>`.
    /// An entry saved before this field decodes with nil.
    var build: [String]? = nil
    /// The executable it starts, relative to `folder`; nil: `.build/debug/<app>`.
    var executable: String? = nil

    /// The command that builds it.
    var buildCommand: [String] { build ?? ["swift", "build", "--product", app] }
    /// The executable to start, absolute.
    var executablePath: String {
      URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(executable ?? ".build/debug/\(app)").path
    }
  }

  /// AIStudio (`../AIStudio`): SwiftPM's command line can't compile MLX's Metal shaders, so it
  /// builds with its own script (xcodebuild) and runs from its app bundle.
  nonisolated static let aiStudio = KnownApp(app: "AIStudio", folder: "../AIStudio", build: ["scripts/build-app.sh", "Debug"],
                                             executable: "build/AIStudio.app/Contents/MacOS/AIStudio")

  /// The apps in packages of their own it can launch: those it remembers, each with its sibling's
  /// build and executable where it names none, then the siblings found beside the source root.
  func knownApps() -> [KnownApp] {
    let siblings: [KnownApp] = environment.siblingApps.compactMap { sibling in
      guard let root = environment.sourceRoot else { return nil }
      let folder = root.appendingPathComponent(sibling.folder, isDirectory: true).standardizedFileURL
      guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
      var found = sibling
      found.folder = folder.path
      return found
    }
    var result = environment.knownApps().map { known in
      var known = known
      if let sibling = siblings.first(where: { $0.app == known.app }) {
        known.build = known.build ?? sibling.build
        known.executable = known.executable ?? sibling.executable
      }
      return known
    }
    for sibling in siblings where !result.contains(where: { $0.app == sibling.app }) { result.append(sibling) }
    return result
  }

  /// The apps it can launch, in order, then the other apps serving a link.
  var launchableApps: [LaunchableApp] {
    let known = knownApps()
    var result = environment.launchable.map { name in
      LaunchableApp(app: name, pid: apps.last(where: { $0.app == name })?.pid, folder: known.first { $0.app == name }?.folder)
    }
    for app in known where !result.contains(where: { $0.app == app.app }) {
      result.append(LaunchableApp(app: app.app, pid: apps.last(where: { $0.app == app.app })?.pid, folder: app.folder))
    }
    for app in apps where !result.contains(where: { $0.app == app.app }) {
      result.append(LaunchableApp(app: app.app, pid: apps.last(where: { $0.app == app.app })?.pid))
    }
    return result
  }
  private var poller: Task<Void, Never>?
  /// The session used while no app is connected (its commands answer, its chats are empty).
  /// (A session holds its host unowned: the model keeps this one.)
  private let idleHost = DisconnectedHost()
  lazy var idleSession = AgentSession(store: AgentChatStore(directory: nil), host: idleHost)

  /// The session the window and the `chat.*` commands drive.
  var session: AgentSession { connection?.session ?? idleSession }

  /// Reads which apps serve a link now, and follows the connected app if its process is gone.
  func refreshApps() {
    let found = environment.discover()
    if found != apps {
      apps = found
      changed()
    }
    followConnectedApp()
  }

  /// A connected app's process no longer serves its link (discovery skips dead processes):
  /// reattach to the app's newest instance if one serves a link, else wait for one. Only while
  /// connected or waiting: `app_relaunch` replaces the process itself while building or relaunching.
  /// Each connection follows its own app.
  private func followConnectedApp() {
    for connection in connections {
      guard connection.phase == .connected || connection.phase == .waiting, !apps.contains(connection.app) else { continue }
      guard let next = apps.last(where: { $0.app == connection.app.app }) else {
        if connection.phase != .waiting { set(.waiting, for: connection) }
        continue
      }
      reattach(connection, to: next)
    }
  }

  /// Points the connection at another process of its app: the same session, chats and turn.
  private func reattach(_ connection: Connection, to app: LinkedApp) {
    environment.reconnect(connection.link, app)
    connection.app = app
    try? connection.remote.refresh()
    refreshTemplates(connection)
    _ = try? connection.link.send(["op": "agent.attach", "attached": true])
    // The new process's earlier events are not this agent's to answer: start after them.
    let earlier = (try? connection.link.send(["op": "agent.inbox.take", "afterEvent": 0, "eventsOnly": true])).flatMap { try? AgentLinkWire.decode([AgentEventRecord].self, $0["events"]) }
    connection.lastEvent = earlier?.map(\.id).max() ?? 0
    set(.connected, for: connection)
  }

  /// Connects to `app` (the newest instance serving one): its own session and chats.
  func connect(app name: String) throws {
    refreshApps()
    guard let app = apps.last(where: { $0.app == name }) else {
      throw AutomationError("no_app", "\(name) is not serving an agent link. Launch a debug build of it.")
    }
    // Already connected to this app (whichever process): select it. A newer instance is picked up
    // by `followConnectedApp` once the old one is gone.
    if connections.contains(where: { $0.app.app == name }) {
      select(name)
      changed()
      environment.remember(name)
      return
    }
    lastFailure = nil
    let link = environment.makeLink(app)
    let remote = try RemoteAppHost(link: link)
    remote.descriptions["app_relaunch"] = "Build \(remote.appName) and relaunch it now, then continue: the turn goes on in this chat once it is back with its state (story, args). Use it when a hot reload cannot apply the change (a new stored property, a new story in the catalog). On a build failure you get the diagnostics."
    let reference = ConnectionReference()
    // The apps the chat of the running turn (else the selected chat) attaches, among those connected.
    let host = AgentMultiAppHost(primary: remote, others: { [weak self, reference] in
      guard let self, let connection = reference.connection else { return [] }
      let store = connection.session.store
      let chat = connection.session.runningChatID.flatMap { store.chat($0) } ?? store.selectedChat
      return chat.attached.compactMap { name in
        guard name != connection.app.app, let other = self.connections.first(where: { $0.app.app == name }) else { return nil }
        return (app: name, host: other.remote)
      }
    })
    let session = AgentSession(store: environment.store(remote.appName), host: host, builtInRules: remote.rules,
                               environment: environment.sessionEnvironment, transportFactory: environment.transportFactory)
    let own = name
    let registry = panelRegistry
    let panel = AgentMultiAppPanelHost(
      primary: RemoteAgentPanelHost(session: session, link: link),
      others: { registry.value.filter { $0.key != own } },
      attachable: { registry.value.keys.filter { $0 != own }.sorted() })
    let connection = Connection(app: app, link: link, remote: remote, host: host, session: session, panel: panel,
                                sweepEnvironment: environment.sessionEnvironment, sweepTransportFactory: environment.transportFactory)
    reference.connection = connection
    connection.onSweepChange = { [weak self] in self?.changed() }
    refreshTemplates(connection)
    let templates = connection.templates
    panel.sweeps = AgentMultiAppPanelHost.SweepControls(
      templates: { templates.value },
      start: { [weak self, weak connection] id in
        guard let self, let connection else { return }
        _ = try self.startSweep(on: connection, template: id, uris: nil, budget: nil, maxTurns: nil)
      },
      pause: { [weak connection] in connection?.sweeper.pause($0) },
      resume: { [weak connection] in connection?.sweeper.resume($0) },
      cancel: { [weak connection] in connection?.sweeper.cancel($0) })
    remote.intercept = { [weak self, weak connection] tool, arguments, turn in
      guard tool == "app_relaunch", let self, let connection else { return nil }
      return await self.relaunch(connection, reason: arguments["reason"].string ?? "", turn: turn)
    }
    connections.append(connection)
    publishPanels()
    select(name)
    _ = try? link.send(["op": "agent.attach", "attached": true])
    // The app's earlier events are not this agent's to answer: start after them.
    let earlier = (try? link.send(["op": "agent.inbox.take", "afterEvent": 0, "eventsOnly": true])).flatMap { try? AgentLinkWire.decode([AgentEventRecord].self, $0["events"]) }
    connection.lastEvent = earlier?.map(\.id).max() ?? 0
    startPolling()
    rememberFolder(of: remote)
    changed()
    environment.remember(name)
    // What the app queued before this attach runs now, without waiting for the poll timer.
    if environment.pollInterval > 0 { Task { @MainActor in await self.pollOnce() } }
  }

  /// Answers a request on the Agent app's own socket (mode "agent-app"): an app with no Agent app
  /// attached asks it to connect (`agent.connectTo`). The reply is immediate: the asking app waits
  /// on the socket, and connecting sends requests back to it.
  func handleAgentAppRequest(_ r: AutomationValue) -> AutomationValue {
    guard r["op"].string == "agent.connectTo", let app = r["app"].string else {
      return ["error": AutomationError.invalid("unknown op").value]
    }
    Task { @MainActor in
      if self.connections.contains(where: { $0.app.app == app }) {
        try? self.connect(app: app)
      } else {
        try? await self.launch(app: app)
      }
      self.environment.activate()
    }
    return ["accepted": true]
  }

  /// Disconnects the selected app.
  func disconnect() {
    guard let selectedApp else {
      changed()
      return
    }
    disconnect(app: selectedApp)
  }

  /// Disconnects `app` only. If it was selected, the last remaining connection is.
  func disconnect(app name: String) {
    if let connection = connections.first(where: { $0.app.app == name }) {
      connection.session.stop()
      _ = try? connection.link.send(["op": "agent.attach", "attached": false])
      connections.removeAll { $0 === connection }
      publishPanels()
      if selectedApp == name { select(connections.last?.app.app) }
    }
    if connections.isEmpty {
      poller?.cancel()
      poller = nil
    }
    changed()
  }

  // MARK: - Sweeps

  private func refreshTemplates(_ connection: Connection) {
    connection.templates.value = connection.remote.sweepTemplates.map { (id: $0.id, title: $0.title) }
  }

  /// The connection of `app`, else the selected one.
  func sweepConnection(app: String?) throws -> Connection {
    if let app {
      guard let named = connections.first(where: { $0.app.app == app }) else { throw AutomationError.invalid("\(app) is not connected.") }
      return named
    }
    guard let connection else { throw AutomationError.invalid("No app is connected.") }
    return connection
  }

  /// Starts a template's sweep: over `uris` when given, else over the template's own items.
  @discardableResult
  func startSweep(on connection: Connection, template id: String, uris: [AgentReference]?, budget: Double?, maxTurns: Int?) throws -> UUID {
    guard let template = connection.remote.sweepTemplates.first(where: { $0.id == id }) else {
      throw AutomationError.invalid("\(id) is not a sweep template of \(connection.app.app).")
    }
    let items = uris ?? connection.remote.sweepItems(template: id)
    guard !items.isEmpty else { throw AutomationError.invalid("The template \(id) has no items to sweep.") }
    return try connection.sweeper.start(template: template, items: items, budgetUSD: budget, maxTurns: maxTurns)
  }

  /// Shows a sweep's chat: connects to its app (which selects it) and selects the chat.
  func showSweep(app: String, chatID: UUID) {
    try? connect(app: app)
    guard let connection = connections.first(where: { $0.app.app == app }), connection.session.store.chat(chatID) != nil else { return }
    connection.session.store.select(chatID)
  }

  // MARK: - The inbox

  /// One poller for all connections: started with the first, cancelled when none remain.
  private func startPolling() {
    guard poller == nil, environment.pollInterval > 0 else { return }
    let interval = environment.pollInterval
    poller = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        guard let self else { return }
        await self.pollOnce()
      }
    }
  }

  /// Hands over what the app queued: its events (to the session), items picked for the composer,
  /// and item actions' prompts (sent as the app would have).
  /// A failed read, or waiting, looks for the app's process again (`followConnectedApp`).
  func pollOnce() async {
    for connection in connections where connections.contains(where: { $0 === connection }) {
      await poll(connection)
    }
  }

  private func poll(_ connection: Connection) async {
    if connection.phase == .waiting { refreshApps(); return }
    guard connection.phase == .connected else { return }
    guard let inbox = try? await connection.link.sendAsync(["op": "agent.inbox.take", "afterEvent": .number(Double(connection.lastEvent))]) else {
      refreshApps()
      return
    }
    for event in (try? AgentLinkWire.decode([AgentEventRecord].self, inbox["events"])) ?? [] {
      connection.lastEvent = max(connection.lastEvent, event.id)
      connection.session.post(kind: event.kind, title: event.title, detail: event.detail, subject: event.subject)
    }
    for message in inbox["messages"].array ?? [] {
      // An inline edit's instruction, answer or stop: run in this session, its state sent back.
      if await connection.inline.handle(message) { continue }
      let references = (message["uris"].array ?? []).compactMap { $0.string.flatMap(AgentReference.parse) }
      let session = connection.session
      var chat = session.store.selectedChatID
      if let running = session.runningChatID, running != chat { chat = session.store.newChat() }
      if let mode = message["mode"].string.flatMap(AgentMode.init(rawValue:)) { session.setMode(mode, chat: chat) }
      try? await session.send(.init(text: message["text"].string ?? "", references: references), chat: chat)
    }
    await connection.inline.sync()
    if let picked = try? await connection.link.sendAsync(["op": "agent.panel.takeComposer"]) {
      let references = (picked.array ?? []).compactMap { $0.string.flatMap(AgentReference.parse) }
      if !references.isEmpty { AgentComposerInbox.shared.insert(references) }
    }
  }

  // MARK: - Relaunch

  /// `app_relaunch`, answered here: builds the app while it runs (a failed build leaves it running
  /// and returns the diagnostics), keeps its state, replaces its process, waits for its link,
  /// reconnects and puts the state back. The turn goes on in the same Claude Code process.
  func relaunch(reason: String, turn: AgentTurnInfo) async -> AgentToolOutcome {
    guard let connection else { return .text("No app is connected.", isError: true) }
    return await relaunch(connection, reason: reason, turn: turn)
  }

  /// `app_relaunch` of one connection: its phase, remote, link and app.
  func relaunch(_ connection: Connection, reason: String, turn: AgentTurnInfo) async -> AgentToolOutcome {
    let remote = connection.remote
    guard let root = remote.launchProfile.projectRoot, let executable = remote.executable else {
      return .text("\(remote.appName) has no project folder or executable to rebuild.", isError: true)
    }
    let started = Date()
    set(.building, for: connection)
    let stopped: @Sendable () async -> Bool = { [weak turn] in await MainActor.run { turn?.isStopping ?? true } }
    let command = knownApps().first { $0.app == remote.appName }?.buildCommand ?? ["swift", "build", "--product", remote.appName]
    let build = await environment.run.run(command, root, stopped)
    let report = AgentBuildReport.parse(build.output, root: root, status: build.status, seconds: build.seconds, cancelled: build.cancelled)
    guard report.succeeded else {
      set(.connected, for: connection)
      var outcome = AgentToolOutcome.json(report.value)
      outcome.isError = true
      outcome.summary = report.summary(remote.appName) + "; still running the old build"
      return outcome
    }
    let state = try? remote.captureState()
    set(.relaunching, for: connection)
    let oldPID = connection.app.pid
    await environment.terminate(oldPID)
    let pid: Int32
    do { pid = try environment.launch(executable, root) } catch {
      set(.failed("\(remote.appName) did not start: \(error)"), for: connection)
      return .text("\(remote.appName) was built but did not start: \(error)", isError: true)
    }
    // Wait for the new process's link.
    let found = await waitForLink(app: connection.app.app, pid: pid)
    guard let found else {
      set(.failed("\(remote.appName) did not come back"), for: connection)
      return .text("\(remote.appName) was relaunched (pid \(pid)) but did not serve its link within \(Int(environment.relaunchTimeout)) s.", isError: true)
    }
    environment.reconnect(connection.link, found)
    connection.app = found
    connection.lastEvent = 0
    try? remote.refresh()
    refreshTemplates(connection)
    var restored = false
    if let state { restored = (try? remote.restoreState(state, turn: turn)) != nil }
    _ = try? connection.link.send(["op": "agent.attach", "attached": true])
    set(.connected, for: connection)
    var outcome = AgentToolOutcome.json([
      "relaunched": true, "app": .string(remote.appName), "reason": .string(reason), "pid": .number(Double(pid)),
      "seconds": .number((Date().timeIntervalSince(started) * 10).rounded() / 10), "buildSeconds": .number((build.seconds * 10).rounded() / 10),
      "stateRestored": .bool(restored), "note": "The app runs the new build now; continue the turn.",
    ])
    outcome.summary = "\(remote.appName) relaunched"
    return outcome
  }

  /// Waits (at most `relaunchTimeout`) for the process `pid` of `app` to serve its link.
  private func waitForLink(app: String, pid: Int32) async -> LinkedApp? {
    let deadline = Date().addingTimeInterval(environment.relaunchTimeout)
    var found: LinkedApp?
    while found == nil, Date() < deadline {
      let discovered = environment.discover()
      if discovered != apps {
        apps = discovered
        changed()
      }
      found = apps.last { $0.app == app && $0.pid == pid }
      if found == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
    return found
  }

  // MARK: - Apps in packages of their own

  /// Remembers a connected app's package when it is not one of this repository's apps: it can be
  /// launched from there later. (A built-in app seen running from another checkout, a worktree
  /// say, still launches from this one.)
  private func rememberFolder(of remote: RemoteAppHost) {
    guard !environment.launchable.contains(remote.appName),
          let folder = remote.launchProfile.projectRoot?.standardizedFileURL,
          folder != environment.sourceRoot?.standardizedFileURL else { return }
    remember(KnownApp(app: remote.appName, folder: folder.path))
  }

  private func remember(_ app: KnownApp) {
    var known = environment.knownApps().filter { $0.app != app.app }
    known.append(app)
    environment.rememberKnownApps(known)
  }

  /// Adds the apps of the package in `folder` (its executable products, without the `…Smoke`
  /// runners): they can be launched from the sidebar and `agent.launch`. "Add App Folder…" and
  /// `agent.apps.add`.
  @discardableResult
  func addApps(folder: URL) async throws -> [KnownApp] {
    let folder = folder.standardizedFileURL
    guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) else {
      throw AutomationError("no_package", "\(folder.path) has no Package.swift.")
    }
    let products = try await environment.executableProducts(folder).filter { !$0.hasSuffix("Smoke") }
    guard !products.isEmpty else { throw AutomationError("no_executable", "\(folder.path) builds no app.") }
    let added = products.map { KnownApp(app: $0, folder: folder.path) }
    for app in added { remember(app) }
    changed()
    return added
  }

  /// Forgets an app added from a folder.
  func forgetApp(_ name: String) {
    environment.rememberKnownApps(environment.knownApps().filter { $0.app != name })
    changed()
  }

  // MARK: - Launch

  /// Connects to `name`, building and starting it first when it is not running.
  func launch(app name: String) async throws {
    refreshApps()
    if apps.contains(where: { $0.app == name }) {
      try connect(app: name)
      return
    }
    // An app it has seen running from a folder of its own builds there; a built-in one in this
    // repository.
    let target: KnownApp
    if let known = knownApps().first(where: { $0.app == name }) {
      target = known
    } else if environment.launchable.contains(name) {
      guard let source = environment.sourceRoot else {
        throw AutomationError("no_source", "The Agent app has no source tree to build \(name) in (a release build, or METALGRAPHICS_SOURCE_ROOT unset).")
      }
      target = KnownApp(app: name, folder: source.path)
    } else {
      let names = environment.launchable + knownApps().map(\.app)
      throw AutomationError("not_launchable", "\(name) is not one of \(names.joined(separator: ", ")). Add its package with agent.apps.add (Add App Folder…).")
    }
    if let other = launchingApp {
      throw AutomationError("busy", "\(other) is being built and started; wait for it.")
    }
    let root = URL(fileURLWithPath: target.folder, isDirectory: true)
    lastFailure = nil
    launchingApp = name
    changed()
    let build = await environment.run.run(target.buildCommand, root, { false })
    let report = AgentBuildReport.parse(build.output, root: root, status: build.status, seconds: build.seconds, cancelled: build.cancelled)
    guard report.succeeded else {
      endLaunch(failure: "\(name) did not build: " + report.summary(name))
      throw AutomationError("build_failed", report.summary(name))
    }
    let pid: Int32
    do { pid = try environment.launch(target.executablePath, root) } catch {
      endLaunch(failure: "\(name) did not start: \(error)")
      throw AutomationError("launch_failed", "\(name) was built but did not start: \(error)")
    }
    guard await waitForLink(app: name, pid: pid) != nil else {
      endLaunch(failure: "\(name) did not serve its link")
      throw AutomationError("launch_timeout", "\(name) started (pid \(pid)) but did not serve its agent link within \(Int(environment.relaunchTimeout)) s.")
    }
    endLaunch(failure: nil)
    try connect(app: name)
  }

  /// Ends `launch`: clears the busy mark and records why it failed, if it did.
  private func endLaunch(failure: String?) {
    launchingApp = nil
    lastFailure = failure
    changed()
  }

  private func set(_ phase: Phase, for connection: Connection) {
    connection.phase = phase
    changed()
  }
}

/// The host while no app is connected: no tools, and it says so.
@MainActor
final class DisconnectedHost: AgentSessionHost {
  var appName: String { "Agent" }
  var launchProfile: AgentLaunchProfile { AgentLaunchProfile(toolServer: "agent") }
  var systemPrompt: String { "No app is connected to the Agent app. Say so and ask the user to launch the Storybook or the Renderer." }
  var catalog: AgentToolCatalog { AgentToolCatalog(definitions: []) }
  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: ["unavailable": "no app is connected"]), nil)
  }
  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    .text("No app is connected.", isError: true)
  }
}
