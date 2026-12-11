import AppGraph
import Darwin
import Foundation
import MetalGraphicsAutomationProtocol

// The agent link: how an agent running in another process (the Agent app) drives an app's tools
// and host hooks. The app serves its `AgentSessionHost` with an `AgentLinkServer`; the agent side
// talks to it through a `RemoteAppHost`, which is an `AgentSessionHost` itself, so `AgentSession`
// does not change. Requests are automation values (`{"op": "agent.host.<hook>", …}`) over a
// transport: in process for tests, or the app's user-only link socket, found in the automation
// discovery folder with mode "agent-link".

/// A way to send link requests. `send` blocks (the session's synchronous hooks); `sendAsync`
/// does not (tool calls, snapshots).
public protocol AgentLinkTransport: AnyObject, Sendable {
  func send(_ request: AutomationValue) throws -> AutomationValue
  func sendAsync(_ request: AutomationValue) async throws -> AutomationValue
}

// MARK: - Wire

/// How the link's values are written.
public enum AgentLinkWire {
  /// The link's protocol version, sent in the app's description (`agent.host.describe`). An app built
  /// against another MetalGraphics may speak another one: the agent side refuses it rather than
  /// misread it (an app in a repository of its own that pins an older library, say). Raise it when
  /// an op or a value changes meaning.
  public static let protocolVersion = 1

  public static func encode<T: Encodable>(_ value: T) -> AutomationValue {
    (try? JSONDecoder().decode(AutomationValue.self, from: JSONEncoder().encode(value))) ?? .null
  }

  public static func decode<T: Decodable>(_ type: T.Type, _ value: AutomationValue) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
  }

  static func data(_ value: AutomationValue) -> Data? { value.string.flatMap { Data(base64Encoded: $0) } }
  static func base64(_ data: Data?) -> AutomationValue { data.map { .string($0.base64EncodedString()) } ?? .null }

  /// A tool's definition; `asks` becomes "always", "never" or "arguments" (the app decides each call).
  public static func definition(_ d: AgentToolDefinition) -> AutomationValue {
    ["name": .string(d.name), "description": .string(d.description), "schema": d.schema, "effect": .string(d.effect.rawValue),
     "alwaysAsks": .bool(d.alwaysAsks), "asks": .string(d.asksByArguments ? "arguments" : (d.alwaysAsks ? "always" : "never"))]
  }

  public static func rules(_ r: AgentBuiltInRules) -> AutomationValue {
    ["writeFolders": .array(r.writeFolders.map(AutomationValue.string)), "autoCommands": .array(r.autoCommands.map(AutomationValue.string)),
     "readOnlyCommands": .array(r.readOnlyCommands.map(AutomationValue.string)),
     "alwaysAskCommands": .array(r.alwaysAskCommands.map(AutomationValue.string)),
     "protectedPaths": .array(r.protectedPaths.map(AutomationValue.string))]
  }

  public static func rules(from v: AutomationValue) -> AgentBuiltInRules {
    func strings(_ key: String) -> [String] { (v[key].array ?? []).compactMap(\.string) }
    return AgentBuiltInRules(writeFolders: strings("writeFolders"), autoCommands: strings("autoCommands"),
                             readOnlyCommands: strings("readOnlyCommands"), alwaysAskCommands: strings("alwaysAskCommands"),
                             protectedPaths: v["protectedPaths"] == .null ? AgentBuiltInRules.agentOwnPaths : strings("protectedPaths"))
  }

  public static func profile(_ p: AgentLaunchProfile) -> AutomationValue {
    ["toolServer": .string(p.toolServer), "builtIns": .array(p.builtIns.map(AutomationValue.string)),
     "projectRoot": p.projectRoot.map { .string($0.path) } ?? .null]
  }

  public static func profile(from v: AutomationValue) -> AgentLaunchProfile {
    AgentLaunchProfile(toolServer: v["toolServer"].string ?? "app", builtIns: (v["builtIns"].array ?? []).compactMap(\.string),
                       projectRoot: v["projectRoot"].string.map { URL(fileURLWithPath: $0, isDirectory: true) })
  }

  /// A tool's outcome, everything the session records included.
  public static func outcome(_ o: AgentToolOutcome) -> AutomationValue {
    var v: [String: AutomationValue] = ["content": .array(o.content), "isError": .bool(o.isError),
                                        "touched": .array(o.touched.map { .string($0.uri) })]
    if let summary = o.summary { v["summary"] = .string(summary) }
    if let r = o.render {
      v["render"] = ["png": base64(r.png), "before": base64(r.before), "title": .string(r.title), "camera": r.camera,
                     "index": .number(Double(r.index))]
    }
    if let d = o.diff { v["diff"] = ["file": .string(d.file), "old": .string(d.old), "new": .string(d.new)] }
    if let plan = o.plan { v["plan"] = encode(plan) }
    if let proposal = o.proposal { v["proposal"] = encode(proposal) }
    if let c = o.check {
      v["check"] = ["title": .string(c.title), "items": encode(c.items), "images": .array(c.images.map { base64($0) }),
                    "subject": c.subject.map { .string($0.uri) } ?? .null]
    }
    if let change = o.change { v["change"] = encode(change) }
    return .object(v)
  }

  public static func outcome(from v: AutomationValue) -> AgentToolOutcome {
    var o = AgentToolOutcome(content: v["content"].array ?? [], isError: v["isError"].bool ?? false)
    o.summary = v["summary"].string
    o.touched = (v["touched"].array ?? []).compactMap { $0.string.flatMap { AgentReference.parse($0) } }
    let r = v["render"]
    if r != .null, let png = data(r["png"]) {
      o.render = (png, data(r["before"]), r["title"].string ?? "", r["camera"], Int(r["index"].number ?? 0))
    }
    let d = v["diff"]
    if d != .null { o.diff = (d["file"].string ?? "", d["old"].string ?? "", d["new"].string ?? "") }
    o.plan = try? decode([AgentPlanStep].self, v["plan"])
    o.proposal = try? decode(AgentPlanProposal.self, v["proposal"])
    let c = v["check"]
    if c != .null {
      o.check = (c["title"].string ?? "", (try? decode([AgentCheckRecord.Item].self, c["items"])) ?? [],
                 (c["images"].array ?? []).compactMap(data), c["subject"].string.flatMap(AgentReference.parse))
    }
    o.change = try? decode(AgentChangeProposal.self, v["change"])
    return o
  }

  /// What the app's side needs of a turn.
  @MainActor static func turn(_ t: AgentTurnInfo) -> AutomationValue {
    ["chatID": .string(t.chatID.uuidString), "turnID": .string(t.turnID.uuidString), "number": .number(Double(t.turnNumber)),
     "undoGroup": .string(t.undoGroup.uuidString), "mode": .string(t.mode.rawValue), "inline": .bool(t.isInline),
     "scope": t.scope.map(AutomationValue.string) ?? .null, "references": encode(t.references),
     "started": .number(t.started.timeIntervalSince1970)]
  }
}

// MARK: - The app's side

/// Serves an app's `AgentSessionHost` over the link. The app keeps a mirror of each turn the agent
/// side began (its scope, app state and counters stay here); its checkpoint files go into the
/// app's own chat store, by chat. A Renderer shader edit's first text (`willEditFile`) comes back
/// with the call's result, for the agent side's checkpoint.
@MainActor
public final class AgentLinkServer {
  public let host: AgentSessionHost
  public let rules: AgentBuiltInRules
  /// Where `beginTurn` writes checkpoint files: the app's store, by chat.
  public let store: AgentChatStore
  /// Handlers of other operations (the panel hooks, which are UI types), by op.
  public var extra: [String: @MainActor (AutomationValue) throws -> AutomationValue] = [:]
  /// The app's events (hot reloads, failed checks), handed to the agent side by `agent.inbox.take`.
  public var events: AgentEventInbox?
  /// Whether an agent in another process drives this app now (`agent.attach`): the app's actions
  /// then go to it (`forward`) instead of its own chat.
  public private(set) var attached = false
  private var forwarded: [AutomationValue] = []
  private var turns: [UUID: AgentTurnInfo] = [:]
  private var edited: [UUID: [String: String]] = [:]
  private var socket: AutomationSocketServer?
  /// Called when an item is queued while no Agent app is attached: asks a running Agent app to
  /// connect to this app, or starts one. Returns true if it did either.
  public var openAgentApp: (@MainActor () -> Bool)?
  /// Whether the link is served (published for the Agent app to find).
  public var isServing: Bool { socket != nil || servesForTesting }
  /// Makes `isServing` true without a socket, for tests.
  var servesForTesting = false

  public init(host: AgentSessionHost, rules: AgentBuiltInRules = .none, store: AgentChatStore) {
    self.host = host
    self.rules = rules
    self.store = store
  }

  /// Opens the link socket and publishes it for discovery (mode "agent-link"). Debug builds do it
  /// at launch; release builds when `METALGRAPHICS_AGENT_LINK=1`. Never under XCTest.
  @discardableResult
  public func serveIfEnabled(app: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    #if DEBUG
    let enabled = environment["METALGRAPHICS_AGENT_LINK"] != "0"
    #else
    let enabled = environment["METALGRAPHICS_AGENT_LINK"] == "1"
    #endif
    guard enabled, socket == nil, NSClassFromString("XCTestCase") == nil else { return false }
    socket = try? AutomationSocketServer(app: app, mode: "agent-link") { [weak self] request in
      await MainActor.run { self }?.handle(request) ?? ["error": AutomationError("closed", "The app's link closed.").value]
    }
    return socket != nil
  }

  /// While attached, queues a message for the agent side (an item action's prompt) and returns
  /// true; otherwise returns false and the app sends it to its own chat.
  public func forward(text: String, mode: AgentMode?, references: [AgentReference]) -> Bool {
    queue(["kind": "message", "text": .string(text), "mode": mode.map { .string($0.rawValue) } ?? .null,
           "uris": .array(references.map { .string($0.uri) })])
  }

  /// Queues an item for the agent side's next `agent.inbox.take` (a message, or an inline edit's
  /// instruction, answer or stop: `AgentInlineRelay`) and returns true. While no Agent app is
  /// attached it first asks `openAgentApp` to bring one (only a served link does); false when
  /// there is none, and the app runs the action itself. The newest 50 items are kept.
  @discardableResult
  public func queue(_ item: AutomationValue) -> Bool {
    if !attached {
      guard isServing, let openAgentApp, openAgentApp() else { return false }
    }
    forwarded.append(item)
    if forwarded.count > 50 { forwarded.removeFirst(forwarded.count - 50) }
    return true
  }

  /// What the agent side reports of an inline edit the app sent it (`agent.inline.update`): the
  /// app's inline prompt shows it.
  public var onInlineUpdate: (@MainActor (AutomationValue) -> Void)?

  /// The published link's socket, if serving.
  public var socketPath: String? { socket?.metadata["socket"].string }

  public func stop() {
    socket?.stop()
    socket = nil
  }

  private func mirror(_ v: AutomationValue) throws -> AgentTurnInfo {
    guard let id = v["turnID"].string.flatMap(UUID.init) else { throw AutomationError.invalid("turn needs a turnID.") }
    if let known = turns[id] {
      known.references = (try? AgentLinkWire.decode([AgentReferenceSnapshot].self, v["references"])) ?? known.references
      return known
    }
    guard let chat = v["chatID"].string.flatMap(UUID.init) else { throw AutomationError.invalid("turn needs a chatID.") }
    let info = AgentTurnInfo(chatID: chat, turnID: id, turnNumber: Int(v["number"].number ?? 1),
                             undoGroup: v["undoGroup"].string.flatMap(UUID.init) ?? UUID(),
                             mode: v["mode"].string.flatMap(AgentMode.init(rawValue:)) ?? .auto, isInline: v["inline"].bool ?? false)
    info.scope = v["scope"].string
    info.references = (try? AgentLinkWire.decode([AgentReferenceSnapshot].self, v["references"])) ?? []
    info.willEditFile = { [weak self] key, old in
      MainActor.assumeIsolated {
        guard let self, self.edited[id]?[key] == nil else { return }
        self.edited[id, default: [:]][key] = old
      }
    }
    turns[id] = info
    return info
  }

  private func chat(_ v: AutomationValue) throws -> AgentChat { try AgentLinkWire.decode(AgentChat.self, v) }

  /// Answers one request. Errors come back as `{"error": …}`.
  public func handle(_ request: AutomationValue) async -> AutomationValue {
    do {
      if let answer = try performNow(request) { return answer }
      return try await performLater(request)
    }
    catch let error as AutomationError { return ["error": error.value] }
    catch { return ["error": AutomationError("operation_failed", "\(error)").value] }
  }

  /// Answers a request that needs no waiting (every hook but snapshots, calls and the graph);
  /// nil for one that does.
  public func handleNow(_ request: AutomationValue) -> AutomationValue? {
    do { return try performNow(request) }
    catch let error as AutomationError { return ["error": error.value] }
    catch { return ["error": AutomationError("operation_failed", "\(error)").value] }
  }

  private func performLater(_ r: AutomationValue) async throws -> AutomationValue {
    switch r["op"].string ?? "" {
    case "agent.host.snapshot":
      guard let reference = r["uri"].string.flatMap(AgentReference.parse) else { throw AutomationError.invalid("uri must be an mg:// reference.") }
      let (snapshot, image) = await host.snapshot(reference, chat: try chat(r["chat"]))
      return ["snapshot": AgentLinkWire.encode(snapshot), "image": AgentLinkWire.base64(image)]
    case "agent.host.call":
      let turn = try mirror(r["turn"])
      let outcome = await host.call(r["tool"].string ?? "", arguments: r["arguments"], turn: turn)
      var value = AgentLinkWire.outcome(outcome).object ?? [:]
      if let files = edited.removeValue(forKey: turn.turnID) { value["willEdit"] = AgentLinkWire.encode(files) }
      return .object(value)
    case "agent.host.graphSummary":
      return await host.graphSummary(since: r["since"].string, label: r["label"].string ?? "your last turn").map(AutomationValue.string) ?? .null
    case "agent.host.graphRecord":
      await host.graphRecord(r["key"].string ?? "")
      return true
    case "agent.host.graphTool":
      let outcome = try await host.graphTool(r["tool"].string ?? "", r["arguments"], chatID: r["chatID"].string.flatMap(UUID.init) ?? UUID())
      return AgentLinkWire.outcome(outcome)
    default:
      throw AutomationError("unknown_operation", "The link has no operation \(r["op"].string ?? "").")
    }
  }

  private func performNow(_ r: AutomationValue) throws -> AutomationValue? {
    let op = r["op"].string ?? ""
    switch op {
    case "agent.host.describe":
      return ["appName": .string(host.appName), "systemPrompt": .string(host.systemPrompt), "profile": AgentLinkWire.profile(host.launchProfile),
              "catalog": .array(host.catalog.definitions.map(AgentLinkWire.definition)), "relations": AgentLinkWire.encode(host.catalog.relations),
              "rules": AgentLinkWire.rules(rules), "pid": .number(Double(getpid())),
              "executable": .string(Bundle.main.executablePath ?? CommandLine.arguments[0]),
              "protocol": .number(Double(AgentLinkWire.protocolVersion))]
    case "agent.attach":
      attached = r["attached"].bool ?? true
      if !attached { forwarded = [] }
      // The app's own chat steps aside while the Agent app drives it.
      store.setStatus(attached ? "Claude runs in the Agent app for this app now: chat there." : nil)
      return .bool(attached)
    case "agent.inline.update":
      onInlineUpdate?(r)
      return true
    case "agent.inbox.take":
      // The events after the agent side's last, and the messages queued while attached.
      let after = Int(r["afterEvent"].number ?? 0)
      let fresh = (events?.recent ?? []).filter { $0.id > after }
      if r["eventsOnly"].bool == true { return ["events": AgentLinkWire.encode(fresh), "messages": []] }
      defer { forwarded = [] }
      return ["events": AgentLinkWire.encode(fresh), "messages": .array(forwarded)]
    case "agent.host.context":
      let turn = r["turn"] == .null ? nil : try mirror(r["turn"])
      return host.turnContext(chat: try chat(r["chat"]), turn: turn)
    case "agent.host.summary": return .string(host.summary(r["tool"].string ?? "", r["arguments"]))
    case "agent.host.approvalTitle": return .string(host.approvalTitle(r["tool"].string ?? "", r["arguments"]))
    case "agent.host.asks":
      return .bool(host.catalog.definition(r["tool"].string ?? "")?.asks(r["arguments"]) ?? false)
    case "agent.host.beginTurn":
      let turn = try mirror(r["turn"])
      let checkpoint = host.beginTurn(turn, store: store)
      return ["checkpoint": checkpoint.map(AgentLinkWire.encode) ?? .null, "scope": turn.scope.map(AutomationValue.string) ?? .null]
    case "agent.host.endTurn":
      let turn = try mirror(r["turn"])
      let status = r["status"].string.flatMap(AgentTurnStatus.init(rawValue:)) ?? .completed
      let changed = host.endTurn(turn, status: status)
      turns[turn.turnID] = nil
      edited[turn.turnID] = nil
      return .bool(changed)
    case "agent.expectedChecks":
      let files = (r["files"].array ?? []).compactMap(\.string)
      let items = (r["items"].array ?? []).compactMap { $0.string.flatMap { AgentReference.parse($0) } }
      return ["expected": AgentLinkWire.encode(host.expectedChecks(changedFiles: files, items: items))]
    case "agent.sweepTemplates": return ["templates": AgentLinkWire.encode(host.sweepTemplates)]
    case "agent.sweepItems":
      return ["items": .array(host.sweepItems(template: r["id"].string ?? "").map { .string($0.uri) })]
    case "agent.host.canUndo": return .bool(r["group"].string.flatMap(UUID.init).map(host.canUndo) ?? false)
    case "agent.host.undo": return .bool(r["group"].string.flatMap(UUID.init).map(host.undo) ?? false)
    case "agent.host.rewind":
      try host.rewind(chat: try chat(r["chat"]), to: try AgentLinkWire.decode(AgentCheckpoint.self, r["checkpoint"]),
                      fromTurn: Int(r["fromTurn"].number ?? 1))
      return true
    case "agent.host.revertDiff":
      try host.revertDiff(try AgentLinkWire.decode(AgentDiffRecord.self, r["diff"]))
      return true
    case "agent.host.previewChange": return try host.previewChange(kind: r["kind"].string ?? "", arguments: r["arguments"])
    case "agent.host.applyChange":
      try host.applyChange(try AgentLinkWire.decode(AgentChangeProposal.self, r["change"]))
      return true
    case "agent.host.captureState": return try host.captureState()
    case "agent.host.restoreState":
      try host.restoreState(r["state"], turn: try mirror(r["turn"]))
      return true
    default:
      if let handler = extra[op] { return try handler(r) }
      return nil
    }
  }
}

// MARK: - Transports

/// The link within one process (tests, and an app that runs its agent and serves it).
public final class InProcessAgentLink: AgentLinkTransport, @unchecked Sendable {
  private let server: AgentLinkServer

  @MainActor public init(_ server: AgentLinkServer) { self.server = server }

  /// Answers a synchronous hook at once, on the main actor (the caller's).
  public func send(_ request: AutomationValue) throws -> AutomationValue {
    let server = self.server
    let answer = MainActor.assumeIsolated { server.handleNow(request) }
    guard let answer else { throw AutomationError("async_operation", "\(request["op"].string ?? "") needs sendAsync.") }
    return try Self.check(answer)
  }

  public func sendAsync(_ request: AutomationValue) async throws -> AutomationValue {
    try Self.check(await server.handle(request))
  }

  static func check(_ value: AutomationValue) throws -> AutomationValue {
    if value["error"] != .null, let message = value["error"]["message"].string {
      throw AutomationError(value["error"]["code"].string ?? "link_error", message)
    }
    return value
  }
}

/// The link to another process: its socket, one connection kept and reopened when the app
/// restarts.
public final class SocketAgentLink: AgentLinkTransport, @unchecked Sendable {
  public private(set) var path: String
  private var connection: AutomationConnection?
  private let lock = NSLock()

  public init(path: String) { self.path = path }

  /// A running app's link, from the discovery folder.
  public static func discover(app: String) -> SocketAgentLink? {
    AutomationDiscovery.agentLinks().last { $0["app"].string == app }?["socket"].string
      .map(SocketAgentLink.init(path:))
  }

  /// Points the link at another socket (the app relaunched).
  public func reconnect(path: String) {
    lock.withLock { self.path = path; connection = nil }
  }

  public func send(_ request: AutomationValue) throws -> AutomationValue {
    try lock.withLock {
      if connection == nil { connection = try AutomationConnection(path: path, timeout: 600) }
      do { return try InProcessAgentLink.check(try connection!.call(request)) }
      catch let error as AutomationError where error.code == "disconnected" { connection = nil; throw error }
    }
  }

  public func sendAsync(_ request: AutomationValue) async throws -> AutomationValue {
    try await Task.detached { [self] in try self.send(request) }.value
  }
}

// MARK: - The agent's side

/// An app in another process, as the session sees a host: every hook goes over the link. Made
/// from the app's description (`connect`), so its name, prompt, profile, tools and rules are the
/// app's own; a tool that asks by its arguments asks the app.
@MainActor
public final class RemoteAppHost: AgentSessionHost {
  public let link: AgentLinkTransport
  public private(set) var appName: String
  public private(set) var systemPrompt: String
  public private(set) var launchProfile: AgentLaunchProfile
  public private(set) var catalog: AgentToolCatalog
  public private(set) var rules: AgentBuiltInRules
  /// What a failed hook did, last: for the agent app's status row.
  public private(set) var lastError: String?
  /// The app's process and executable, from its description.
  public private(set) var pid: Int32 = 0
  public private(set) var executable: String?
  /// Tools the agent side answers itself instead of the app (the Agent app's `app_relaunch`).
  public var intercept: (@MainActor (String, AutomationValue, AgentTurnInfo) async -> AgentToolOutcome?)?
  /// Descriptions the agent side gives some tools instead of the app's.
  public var descriptions: [String: String] = [:] {
    didSet { if let description = lastDescription { catalog = Self.catalog(description, link: link, descriptions: descriptions) } }
  }
  private var lastDescription: AutomationValue?

  public init(link: AgentLinkTransport) throws {
    self.link = link
    let description = try link.send(["op": "agent.host.describe"])
    try Self.checkProtocol(description)
    appName = description["appName"].string ?? "App"
    systemPrompt = description["systemPrompt"].string ?? ""
    launchProfile = AgentLinkWire.profile(from: description["profile"])
    rules = AgentLinkWire.rules(from: description["rules"])
    catalog = AgentToolCatalog(definitions: [])
    catalog = Self.catalog(description, link: link, descriptions: [:])
    read(description)
  }

  /// Refuses an app that speaks another link protocol: one built against another MetalGraphics.
  nonisolated static func checkProtocol(_ description: AutomationValue) throws {
    let theirs = description["protocol"].number.map(Int.init)
    guard theirs != AgentLinkWire.protocolVersion else { return }
    let app = description["appName"].string ?? "The app"
    throw AutomationError("protocol_mismatch",
      "\(app) was built against another MetalGraphics: its agent link speaks protocol \(theirs.map(String.init) ?? "0 (older)"), this Agent app \(AgentLinkWire.protocolVersion). Rebuild one of them against the same library.",
      details: ["app": .string(app), "theirs": .number(Double(theirs ?? 0)), "ours": .number(Double(AgentLinkWire.protocolVersion))])
  }

  private func read(_ description: AutomationValue) {
    lastDescription = description
    pid = Int32(description["pid"].number ?? 0)
    executable = description["executable"].string
  }

  /// Reads the app's description again (after it relaunched with new tools).
  public func refresh() throws {
    let description = try link.send(["op": "agent.host.describe"])
    systemPrompt = description["systemPrompt"].string ?? systemPrompt
    launchProfile = AgentLinkWire.profile(from: description["profile"])
    rules = AgentLinkWire.rules(from: description["rules"])
    catalog = Self.catalog(description, link: link, descriptions: descriptions)
    read(description)
  }

  private static func catalog(_ description: AutomationValue, link: AgentLinkTransport, descriptions: [String: String]) -> AgentToolCatalog {
    var definitions: [AgentToolDefinition] = []
    for v in description["catalog"].array ?? [] {
      guard let name = v["name"].string, let effect = v["effect"].string.flatMap(AgentToolEffect.init(rawValue:)) else { continue }
      let always = v["alwaysAsks"].bool ?? false
      var byArguments: (@Sendable (AutomationValue) -> Bool)?
      if v["asks"].string == "arguments" {
        byArguments = { arguments in Self.asks(name, arguments, link: link) }
      }
      definitions.append(AgentToolDefinition(name: name, description: descriptions[name] ?? v["description"].string ?? "", schema: v["schema"], effect: effect,
                                             alwaysAsks: always, asks: byArguments))
    }
    let relations = (try? AgentLinkWire.decode([String: String].self, description["relations"])) ?? [:]
    return AgentToolCatalog(definitions: definitions, relations: relations)
  }

  /// Whether one call of a tool that asks by its arguments asks: the app decides; unreachable, it asks.
  nonisolated static func asks(_ tool: String, _ arguments: AutomationValue, link: AgentLinkTransport) -> Bool {
    let request: AutomationValue = ["op": "agent.host.asks", "tool": .string(tool), "arguments": arguments]
    guard let reply = try? link.send(request) else { return true }
    return reply.bool ?? true
  }

  private func send(_ request: AutomationValue) -> AutomationValue? {
    do { lastError = nil; return try link.send(request) } catch {
      lastError = (error as? AutomationError)?.message ?? "\(error)"
      return nil
    }
  }

  public func turnContext(chat: AgentChat, turn: AgentTurnInfo?) -> AutomationValue {
    send(["op": "agent.host.context", "chat": AgentLinkWire.encode(chat), "turn": turn.map(AgentLinkWire.turn) ?? .null])
      ?? ["mode": .string(chat.mode.rawValue), "app": "not connected"]
  }

  public func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    let request: AutomationValue = ["op": "agent.host.snapshot", "uri": .string(reference.uri), "chat": AgentLinkWire.encode(chat)]
    guard let reply = try? await link.sendAsync(request),
          let snapshot = try? AgentLinkWire.decode(AgentReferenceSnapshot.self, reply["snapshot"]) else {
      return (AgentReferenceSnapshot(reference: reference, label: reference.id, snapshot: ["unavailable": "the app is not connected"]), nil)
    }
    return (snapshot, AgentLinkWire.data(reply["image"]))
  }

  public func summary(_ tool: String, _ arguments: AutomationValue) -> String {
    send(["op": "agent.host.summary", "tool": .string(tool), "arguments": arguments])?.string ?? ""
  }

  public func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String {
    send(["op": "agent.host.approvalTitle", "tool": .string(tool), "arguments": arguments])?.string ?? "Allow \(tool)?"
  }

  public func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint? {
    guard let reply = send(["op": "agent.host.beginTurn", "turn": AgentLinkWire.turn(turn)]) else { return nil }
    if let scope = reply["scope"].string { turn.scope = scope }
    return try? AgentLinkWire.decode(AgentCheckpoint.self, reply["checkpoint"])
  }

  public func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    if let intercept, let outcome = await intercept(tool, arguments, turn) { return outcome }
    let request: AutomationValue = ["op": "agent.host.call", "tool": .string(tool), "arguments": arguments, "turn": AgentLinkWire.turn(turn)]
    do {
      let reply = try await link.sendAsync(request)
      for (key, old) in (try? AgentLinkWire.decode([String: String].self, reply["willEdit"])) ?? [:] { turn.willEditFile(key, old) }
      return AgentLinkWire.outcome(from: reply)
    } catch {
      return .text("\(appName) did not answer: \((error as? AutomationError)?.message ?? "\(error)")", isError: true)
    }
  }

  public func endTurn(_ turn: AgentTurnInfo, status: AgentTurnStatus) -> Bool {
    send(["op": "agent.host.endTurn", "turn": AgentLinkWire.turn(turn), "status": .string(status.rawValue)])?.bool ?? false
  }

  public func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] {
    let request: AutomationValue = ["op": "agent.expectedChecks", "files": .array(changedFiles.map(AutomationValue.string)),
                                    "items": .array(items.map { .string($0.uri) })]
    guard let reply = send(request), let expected = try? AgentLinkWire.decode([AgentTurnSummary.Expected].self, reply["expected"]) else { return [] }
    return expected
  }

  public var sweepTemplates: [AgentSweepTemplate] {
    send(["op": "agent.sweepTemplates"]).flatMap { try? AgentLinkWire.decode([AgentSweepTemplate].self, $0["templates"]) } ?? []
  }

  public func sweepItems(template id: String) -> [AgentReference] {
    guard let reply = send(["op": "agent.sweepItems", "id": .string(id)]) else { return [] }
    return (reply["items"].array ?? []).compactMap { $0.string.flatMap { AgentReference.parse($0) } }
  }

  public func canUndo(group: UUID) -> Bool { send(["op": "agent.host.canUndo", "group": .string(group.uuidString)])?.bool ?? false }
  public func undo(group: UUID) -> Bool { send(["op": "agent.host.undo", "group": .string(group.uuidString)])?.bool ?? false }

  public func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {
    _ = try link.send(["op": "agent.host.rewind", "chat": AgentLinkWire.encode(chat), "checkpoint": AgentLinkWire.encode(checkpoint),
                       "fromTurn": .number(Double(number))])
  }

  public func revertDiff(_ diff: AgentDiffRecord) throws {
    _ = try link.send(["op": "agent.host.revertDiff", "diff": AgentLinkWire.encode(diff)])
  }

  public func previewChange(kind: String, arguments: AutomationValue) throws -> AutomationValue {
    try link.send(["op": "agent.host.previewChange", "kind": .string(kind), "arguments": arguments])
  }

  public func applyChange(_ change: AgentChangeProposal) throws {
    _ = try link.send(["op": "agent.host.applyChange", "change": AgentLinkWire.encode(change)])
  }

  public func captureState() throws -> AutomationValue { try link.send(["op": "agent.host.captureState"]) }

  public func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws {
    _ = try link.send(["op": "agent.host.restoreState", "state": state, "turn": AgentLinkWire.turn(turn)])
  }

  public func graphSummary(since key: String?, label: String) async -> String? {
    try? await link.sendAsync(["op": "agent.host.graphSummary", "since": key.map(AutomationValue.string) ?? .null, "label": .string(label)]).string
  }

  public func graphRecord(_ key: String) async {
    _ = try? await link.sendAsync(["op": "agent.host.graphRecord", "key": .string(key)])
  }

  public func graphTool(_ name: String, _ arguments: AutomationValue, chatID: UUID) async throws -> AgentToolOutcome {
    AgentLinkWire.outcome(from: try await link.sendAsync(["op": "agent.host.graphTool", "tool": .string(name), "arguments": arguments,
                                                          "chatID": .string(chatID.uuidString)]))
  }
}
