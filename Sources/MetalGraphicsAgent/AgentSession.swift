import AppGraph
import Foundation
import MetalGraphicsAutomationProtocol

/// Runs chat turns for one app: one at a time across all its chats. A turn starts Claude Code
/// with the app's tools (over a private socket the tool bridge relays to), turns its stream into
/// chat blocks as they arrive, runs tool calls through the app's host under the chat's mode,
/// answers built-in permission checks through `AgentPermissionGate`, delivers app events, and
/// ends when the CLI reports its result. Between turns no process runs.
@MainActor
public final class AgentSession {
  /// What the user sends: markdown with `[label](mg://…)` chips, those references, and images (PNG).
  public struct Draft: Sendable {
    public var text: String
    public var references: [AgentReference]
    public var images: [Data]
    public init(text: String, references: [AgentReference] = [], images: [Data] = []) {
      self.text = text
      self.references = references
      self.images = images
    }
  }

  public enum SessionError: LocalizedError {
    case busy, empty, notFound, cannotRewind(String)
    public var errorDescription: String? {
      switch self {
      case .busy: "Another chat's turn is running. Wait for it or stop it first."
      case .empty: "Type a message first."
      case .notFound: "That chat or turn no longer exists."
      case .cannotRewind(let reason): reason
      }
    }
  }

  public let store: AgentChatStore
  /// The user's saved prompts, shared by every chat of this store.
  public private(set) lazy var prompts = AgentPromptLibrary(directory: store.directory)
  public unowned let host: any AgentSessionHost
  public var transportFactory: AgentTransportFactory
  public var environment: [String: String]
  /// The app's rules for Claude Code's built-in tools.
  public var builtInRules: AgentBuiltInRules
  /// This app's host served over the agent link, for an agent in another process (the Agent
  /// app): `link.serveIfEnabled(app:)` at launch.
  public var link: AgentLinkServer {
    if let linkServer { return linkServer }
    let server = AgentLinkServer(host: host, rules: builtInRules, store: store)
    server.events = events
    linkServer = server
    return server
  }
  private var linkServer: AgentLinkServer?

  /// While an agent in another process drives the app, its own chat sends nothing.
  private func refuseWhileAttached() throws {
    if linkServer?.attached == true {
      throw AutomationError("attached", "Claude runs in the Agent app for this app now: send from there.")
    }
  }
  /// Called after a turn that asked for a relaunch ends normally (Storybook's `app_relaunch`).
  public var onRelaunch: ((AgentResumeRecord) -> Void)?
  /// Called whenever an event is posted, for the graph and the composer's chips.
  public let events = AgentEventInbox()

  public private(set) var status: String? {
    get { store.status }
    set { store.setStatus(newValue) }
  }

  public nonisolated static let maxImagesPerMessage = 4
  public nonisolated static let maxSnapshotBytes = 32 * 1024

  // Touched only on the main actor; the closures that capture it hop there first.
  private final class Active: @unchecked Sendable {
    let info: AgentTurnInfo
    let token = UUID().uuidString
    let transport: any AgentTransport
    var chatID: UUID { info.chatID }
    var turnID: UUID { info.turnID }
    var server: AutomationSocketServer?
    var folder: URL?
    var allowForTurn = false
    var allowedScopes: Set<String> = []
    var stopping = false
    var finished = false
    /// Stream blocks of the assistant message in progress, by stream index.
    var streamBlocks: [Int: UUID] = [:]
    var thinkingStarted: [UUID: Date] = [:]
    var thinkingBlock: UUID?
    /// Tool calls the MCP side has already claimed.
    var claimed: Set<String> = []
    var approvals: [UUID: CheckedContinuation<AgentApprovalDecision, Never>] = [:]
    /// `ask_user` calls waiting for the user's answer.
    var questions: [UUID: CheckedContinuation<AgentQuestionRecord.Answer, Never>] = [:]
    var exitWatchdog: Task<Void, Never>?
    /// Built-in edits allowed and not yet reported: tool use ID → (file key, text before).
    var pendingEdits: [String: (key: String, old: String?)] = [:]
    /// App events waiting for the next delivery.
    var pendingEvents: [AgentEventRecord] = []
    var eventFlush: Task<Void, Never>?
    var relaunch: AgentResumeRecord?
    /// Token usage of the turn's model calls by message ID (several assistant events share one message).
    var usages: [String: ClaudeTokenUsage] = [:]

    init(info: AgentTurnInfo, transport: any AgentTransport) {
      self.info = info
      self.transport = transport
    }
  }

  private var active: Active?
  /// Recording the graph as the last turn ended; a send waits for it, so its diff is complete.
  private var pendingBaseline: Task<Void, Never>?

  public init(store: AgentChatStore, host: any AgentSessionHost, builtInRules: AgentBuiltInRules = .none,
              environment: [String: String] = ProcessInfo.processInfo.environment,
              transportFactory: @escaping AgentTransportFactory = { ClaudeCLITransport() }) {
    self.store = store
    self.host = host
    self.builtInRules = builtInRules
    self.environment = environment
    self.transportFactory = transportFactory
  }

  public var isRunning: Bool { active != nil }
  public var runningChatID: UUID? { active?.chatID }
  public var runningTurn: AgentTurnInfo? { active?.info }

  // MARK: - Sending

  /// Starts a turn, or delivers the message to the running turn of that chat.
  public func send(_ draft: Draft, chat chatID: UUID) async throws {
    try refuseWhileAttached()
    let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || !draft.images.isEmpty else { throw SessionError.empty }
    guard let chat = store.chat(chatID) else { throw SessionError.notFound }
    let (message, images) = try await compose(text: text, draft: draft, chat: chat)
    await pendingBaseline?.value
    if let active, active.chatID == chatID, !active.finished {
      let graph = await host.graphSummary(since: AgentCoreTools.startKey(chatID), label: "this turn began")
      deliverMidTurn(message, images: images, to: active, graph: graph)
      return
    }
    guard active == nil else { throw SessionError.busy }
    let graph = await graphBlock(chat: chatID)
    // Another send may have started a turn while the graph was read.
    guard active == nil else { throw SessionError.busy }
    try start(message, images: images, chat: store.chat(chatID) ?? chat, graph: graph)
  }

  /// The `<graph>` block of a turn's first message: the app now, and what changed since the
  /// chat's last turn ended. Records the graph as this turn begins, for `graph_report`.
  private func graphBlock(chat: UUID) async -> String? {
    let summary = await host.graphSummary(since: AgentCoreTools.endKey(chat), label: "your last turn")
    await host.graphRecord(AgentCoreTools.startKey(chat))
    return summary
  }

  private func compose(text: String, draft: Draft, chat: AgentChat) async throws -> (AgentUserMessage, [Data]) {
    var snapshots: [AgentReferenceSnapshot] = []
    var images: [Data] = []
    var budget = Self.maxSnapshotBytes
    var seen: Set<AgentReference> = []
    for reference in draft.references where seen.insert(reference).inserted {
      var (snapshot, image) = await snapshot(reference, chat: chat)
      let size = AgentPrompts.encode(snapshot.snapshot)?.utf8.count ?? 0
      if size > budget {
        snapshot.snapshot = ["truncated": true, "readWith": "ref_read"]
      } else {
        budget -= size
      }
      if let image, images.count < Self.maxImagesPerMessage - min(draft.images.count, Self.maxImagesPerMessage) {
        images.append(image)
      }
      snapshots.append(snapshot)
    }
    var imageNames: [String] = []
    for data in draft.images.prefix(Self.maxImagesPerMessage) {
      let name = try store.writeFile(chat: chat.id, data: data)
      imageNames.append(name)
      images.insert(data, at: imageNames.count - 1)
    }
    return (AgentUserMessage(text: text, references: snapshots, images: imageNames), images)
  }

  /// The module answers for its own kinds (events, checks) and the app for the rest.
  private func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    if reference.kind == .event, let event = events.event(reference.index ?? 0) {
      return (AgentReferenceSnapshot(reference: reference, label: event.title,
                                     snapshot: ["kind": .string(event.kind), "title": .string(event.title),
                                                "detail": .string(String(event.detail.prefix(4_000))),
                                                "subject": event.subject.map { .string($0.uri) } ?? .null]), nil)
    }
    return await host.snapshot(reference, chat: chat)
  }

  private func start(_ message: AgentUserMessage, images: [Data], chat: AgentChat, graph: String? = nil,
                     leading: AgentBlock? = nil) throws {
    let number = chat.nextTurnNumber
    let mode = chat.mode
    var turn = AgentTurn(number: number, message: message, mode: mode, model: chat.model)
    turn.effort = chat.effort
    let info = AgentTurnInfo(chatID: chat.id, turnID: turn.id, turnNumber: number, mode: mode, isInline: chat.isInline)
    info.references = message.references
    let transport = transportFactory()
    let active = Active(info: info, transport: transport)
    info.willEditFile = { [weak self, weak active] key, old in
      guard let self, let active else { return }
      self.store.updateTurn(active.chatID, turn: active.turnID) { turn in
        if turn.checkpoint == nil { turn.checkpoint = AgentCheckpoint() }
        if turn.checkpoint?.shaders[key] == nil { turn.checkpoint?.shaders[key] = old }
      }
    }
    turn.checkpoint = host.beginTurn(info, store: store)
    turn.undoGroup = info.undoGroup
    if let leading { turn.blocks.append(AgentBlockEntry(block: leading)) }
    let seed = chat.seed
    // A chat that continues another carries its summary into its first turn, outside the shown message.
    var sentText = message.text
    if chat.turns.isEmpty, let previous = chat.continues {
      sentText = "<previous-chat title=\"\(previous.title)\">\n\(previous.summary)\n</previous-chat>\n\n" + sentText
    }
    let userMessage = AgentPrompts.userMessage(text: sentText, references: message.references, images: images,
                                               context: host.turnContext(chat: chat, turn: info), seed: seed, graph: graph)
    store.update(chat.id) { chat in
      if chat.turns.isEmpty { chat.title = AgentPrompts.title(for: message.text) }
      chat.seed = nil
      chat.turns.append(turn)
      if chat.turns.count > AgentChatStore.maxTurnsPerChat { chat.turns.removeFirst(chat.turns.count - AgentChatStore.maxTurnsPerChat) }
    }
    self.active = active
    status = "Starting Claude…"

    do {
      let launch = try prepareLaunch(active, chat: chat)
      try transport.start(launch, events: { [weak self] events in
        Task { @MainActor [weak self] in self?.handle(events, for: active) }
      }, exit: { [weak self] status, diagnostics in
        Task { @MainActor [weak self] in self?.exited(active, status: status, diagnostics: diagnostics) }
      })
      transport.send(userMessage)
    } catch {
      finish(active, status: .failed, error: error.localizedDescription)
    }
  }

  /// The tools a turn offers: the app's, without the ones its mode never uses.
  private func offeredTools(for chat: AgentChat) -> [AgentToolDefinition] {
    host.catalog.definitions.filter { definition in
      if definition.name == "propose_change" { return chat.isInline }
      return true
    }
  }

  private func prepareLaunch(_ active: Active, chat: AgentChat) throws -> ClaudeLaunch {
    let appName = host.appName
    guard let executable = ClaudeCommand.locate(in: environment) else {
      throw AutomationError("claude_missing", "Claude Code was not found. Install it, run claude auth login in Terminal, or set METALGRAPHICS_CLAUDE_EXECUTABLE.")
    }
    guard let bridge = ClaudeCommand.bridgeExecutable(environment: environment, appName: appName) else {
      throw AutomationError("bridge_missing", "The \(appName) tool bridge was not found. Set METALGRAPHICS_AGENT_BRIDGE to a built \(appName) or MetalGraphicsMCP.")
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mga-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    active.folder = folder
    let socket = folder.appendingPathComponent("t.sock").path
    let token = active.token
    active.server = try AutomationSocketServer(socketPath: socket) { [weak self] request in
      await self?.serve(request, token: token) ?? ["error": ["code": "closed", "message": .string("\(appName) closed.")]]
    }
    let profile = host.launchProfile
    let config = folder.appendingPathComponent("mcp.json")
    let data = try JSONEncoder().encode(ClaudeCommand.mcpConfig(server: profile.toolServer, bridge: bridge, socket: socket, token: token))
    FileManager.default.createFile(atPath: config.path, contents: data, attributes: [.posixPermissions: 0o600])
    let directory: URL
    if let root = profile.projectRoot {
      directory = root
    } else {
      directory = store.directory.appendingPathComponent("workspace", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let arguments = ClaudeCommand.arguments(profile: profile, session: chat.sessionID, resume: chat.sessionStarted,
                                            model: AgentModels.resolved(chat.model), effort: chat.effort,
                                            systemPrompt: host.systemPrompt + (profile.projectRoot.map { AgentPrompts.repository(root: $0) } ?? ""), mcpConfig: config, tools: offeredTools(for: chat).map(\.name))
    return ClaudeLaunch(executable: executable, arguments: arguments, environment: ClaudeCommand.environment(base: environment),
                        directory: directory, toolSocket: socket, toolToken: token)
  }

  private func deliverMidTurn(_ message: AgentUserMessage, images: [Data], to active: Active, graph: String? = nil) {
    active.info.references += message.references
    let chat = store.chat(active.chatID)
    active.transport.send(AgentPrompts.userMessage(text: message.text, references: message.references, images: images,
                                                   context: chat.map { host.turnContext(chat: $0, turn: active.info) }, seed: nil,
                                                   graph: graph))
    appendBlock(.interjection(message), to: active)
  }

  // MARK: - Stream events

  private func handle(_ events: [ClaudeEvent], for active: Active) {
    guard self.active === active, !active.finished else { return }
    for event in events {
      switch event {
      case .initialized(_, _, let connected):
        status = "Requesting…"
        store.update(active.chatID) { $0.sessionStarted = true }
        if !connected { appendBlock(.notice("The \(host.appName) tools did not connect; the agent can only answer from text.", isError: true), to: active) }
      case .blockStarted(let index, let kind):
        status = nil
        switch kind {
        case .text:
          active.streamBlocks[index] = appendBlock(.text(""), to: active)
        case .thinking:
          let id = appendBlock(.thinking(text: "", tokens: nil, seconds: nil, streaming: true), to: active)
          active.streamBlocks[index] = id
          active.thinkingStarted[id] = Date()
          active.thinkingBlock = id
        case .toolUse(let id, let name):
          let record = AgentToolRecord(callID: id, name: toolName(name), arguments: .null, summary: "",
                                       status: .running, started: Date())
          active.streamBlocks[index] = appendBlock(.tool(record), to: active)
        }
      case .textDelta(let index, let text):
        guard let id = active.streamBlocks[index] else { continue }
        updateBlock(id, in: active) { block in
          if case .text(let current) = block { block = .text(current + text) }
        }
      case .thinkingDelta(let index, let text):
        guard let id = active.streamBlocks[index] else { continue }
        updateBlock(id, in: active) { block in
          if case .thinking(let current, let tokens, let seconds, let streaming) = block {
            block = .thinking(text: current + text, tokens: tokens, seconds: seconds, streaming: streaming)
          }
        }
      case .thinkingTokens(let tokens):
        guard let id = active.thinkingBlock else { continue }
        updateBlock(id, in: active) { block in
          if case .thinking(let text, _, let seconds, let streaming) = block {
            block = .thinking(text: text, tokens: tokens, seconds: seconds, streaming: streaming)
          }
        }
      case .blockStopped(let index):
        guard let id = active.streamBlocks[index], let started = active.thinkingStarted.removeValue(forKey: id) else { continue }
        updateBlock(id, in: active) { block in
          if case .thinking(let text, let tokens, _, _) = block {
            block = .thinking(text: text, tokens: tokens, seconds: Date().timeIntervalSince(started), streaming: false)
          }
        }
      case .assistant(let blocks, let usage, let messageID):
        reconcile(blocks, in: active)
        if let usage { record(usage, messageID: messageID ?? UUID().uuidString, in: active) }
      case .toolResult(let callID, let isError, let text):
        finishTool(callID, isError: isError, text: text, in: active)
      case .compacted:
        if let session = store.chat(active.chatID)?.sessionID { resultMemo.forget(session: session) }
      case .retrying(let attempt, let error):
        if error.contains("authentication") {
          active.transport.terminate()
          finish(active, status: .failed, error: "Claude Code isn't signed in. Run claude auth login in Terminal, then send again.")
          return
        }
        status = "Retrying (\(attempt))… \(error)"
      case .result(let result):
        let failed = result.isError && !active.stopping
        let message = failed ? ([result.text].compactMap { $0 } + result.errors).joined(separator: "\n") : nil
        store.updateTurn(active.chatID, turn: active.turnID) { turn in
          turn.costUSD = result.costUSD
          guard result.usage != nil || result.contextWindow != nil else { return }
          var usage = turn.usage ?? AgentTurnUsage()
          if let totals = result.usage {
            if turn.usage == nil { usage.context = totals.prompt + totals.output }
            usage.input = totals.input
            usage.output = totals.output
            usage.cacheRead = totals.cacheRead
            usage.cacheCreation = totals.cacheCreation
          }
          if let window = result.contextWindow { usage.contextWindow = window }
          if turn.usage != usage { turn.usage = usage }
        }
        finish(active, status: active.stopping ? .stopped : (failed ? .failed : .completed),
               error: message?.isEmpty == false ? message : (failed ? "Claude reported an error." : nil))
      case .other:
        break
      }
    }
  }

  /// Adds a model call's tokens to the turn: totals over its messages, and the context as that call left it.
  private func record(_ usage: ClaudeTokenUsage, messageID: String, in active: Active) {
    active.usages[messageID] = usage
    let all = active.usages.values
    store.updateTurn(active.chatID, turn: active.turnID) { turn in
      var next = turn.usage ?? AgentTurnUsage()
      next.input = all.reduce(0) { $0 + $1.input }
      next.output = all.reduce(0) { $0 + $1.output }
      next.cacheRead = all.reduce(0) { $0 + $1.cacheRead }
      next.cacheCreation = all.reduce(0) { $0 + $1.cacheCreation }
      next.context = usage.prompt + usage.output
      if turn.usage != next { turn.usage = next }
    }
  }

  /// A complete assistant message: final text and tool inputs for the blocks streamed so far.
  private func reconcile(_ blocks: [ClaudeEvent.AssistantBlock], in active: Active) {
    let streamed = active.streamBlocks.sorted { $0.key < $1.key }.map(\.value)
    active.streamBlocks.removeAll()
    for (offset, block) in blocks.enumerated() {
      let id = offset < streamed.count ? streamed[offset] : nil
      switch block {
      case .text(let text):
        if let id { updateBlock(id, in: active) { $0 = .text(text) } } else if !text.isEmpty { appendBlock(.text(text), to: active) }
      case .thinking(let text):
        if let id {
          updateBlock(id, in: active) { current in
            if case .thinking(let old, let tokens, let seconds, _) = current {
              current = .thinking(text: text.isEmpty ? old : text, tokens: tokens, seconds: seconds, streaming: false)
            }
          }
        }
      case .toolUse(let callID, let name, let input):
        let local = toolName(name)
        let summary = summary(local, input)
        let existing = id.flatMap { blockID in
          store.chat(active.chatID)?.turns.first { $0.id == active.turnID }?.blocks.first { $0.id == blockID }
        }
        if let existing, case .tool = existing.block {
          updateBlock(existing.id, in: active) { current in
            if case .tool(var record) = current {
              record.arguments = input
              if record.summary.isEmpty { record.summary = summary }
              current = .tool(record)
            }
          }
        } else {
          appendBlock(.tool(AgentToolRecord(callID: callID, name: local, arguments: input, summary: summary,
                                            status: .running, started: Date())), to: active)
        }
      }
    }
  }

  private func finishTool(_ callID: String, isError: Bool, text: String, in active: Active) {
    updateTool(callID, in: active) { record in
      if record.status == .running || record.status == .waiting { record.status = isError ? .failed : .succeeded }
      if record.duration == nil { record.duration = Date().timeIntervalSince(record.started) }
      if record.result == nil { record.result = text.count > 4_096 ? String(text.prefix(4_095)) + "…" : text }
    }
    // A built-in edit that ran: its diff, from the text before to the file now.
    if let edit = active.pendingEdits.removeValue(forKey: callID), !isError, let root = host.projectRoot {
      let new = AgentFileCheckpoints.read(root, edit.key) ?? ""
      if new != edit.old {
        appendBlock(.diff(AgentDiffRecord(file: edit.key, oldText: edit.old ?? "", newText: new, callID: callID)), to: active)
        updateTool(callID, in: active) { record in
          if !record.touched.contains(.source(edit.key)) { record.touched.append(.source(edit.key)) }
        }
      }
    }
  }

  /// A tool name without the app's MCP prefix.
  public func toolName(_ name: String) -> String { host.launchProfile.localName(name) }

  private func summary(_ name: String, _ arguments: AutomationValue) -> String {
    if let core = AgentCoreTools.summary(name, arguments), host.catalog.definition(name) != nil { return core }
    switch name {
    case "Read", "Edit", "Write": return arguments["file_path"].string.map { relativePath($0) } ?? ""
    case "Glob", "Grep": return arguments["pattern"].string ?? ""
    case "Bash": return arguments["description"].string ?? arguments["command"].string.map { String($0.prefix(80)) } ?? ""
    case "Skill": return arguments["skill"].string ?? arguments["command"].string ?? ""
    default: return host.summary(name, arguments)
    }
  }

  private func relativePath(_ path: String) -> String {
    guard let root = host.projectRoot else { return path }
    return AgentPermissionGate(root: root, rules: builtInRules).relative(path) ?? path
  }

  // MARK: - Tool calls from the bridge

  private func serve(_ request: AutomationValue, token: String) async -> AutomationValue {
    guard let active, request["token"].string == token, !active.finished else {
      return ["error": ["code": "denied", "message": "This turn has ended."]]
    }
    switch request["op"].string {
    case "tools":
      var tools = offeredTools(for: store.chat(active.chatID) ?? AgentChat()).map(\.mcpValue)
      if !host.launchProfile.builtIns.isEmpty {
        tools.append(["name": .string(AgentLaunchProfile.approveTool),
                      "description": "Permission checks for built-in tools (called by Claude Code, not the model).",
                      "inputSchema": AgentSchema.object(["tool_name": AgentSchema.string, "input": ["type": "object"],
                                                         "tool_use_id": AgentSchema.string], required: ["tool_name", "input"])])
      }
      return ["tools": .array(tools)]
    case "call":
      let name = request["name"].string ?? ""
      let arguments = request["arguments"]
      if name == AgentLaunchProfile.approveTool, !host.launchProfile.builtIns.isEmpty {
        let answer = await approveBuiltIn(arguments, in: active)
        return ["content": [["type": "text", "text": .string(AgentPrompts.encode(answer) ?? "{}")]], "isError": false]
      }
      let outcome = await call(name, arguments: arguments, in: active)
      return ["content": .array(outcome.content), "isError": .bool(outcome.isError)]
    default:
      return ["error": ["code": "unknown_op", "message": "Unknown request."]]
    }
  }

  /// A permission check for one of Claude Code's built-in tools, from `--permission-prompt-tool`.
  private func approveBuiltIn(_ arguments: AutomationValue, in active: Active) async -> AutomationValue {
    let tool = arguments["tool_name"].string ?? ""
    let input = arguments["input"]
    let callID = arguments["tool_use_id"].string ?? ""
    guard let root = host.projectRoot else {
      return AgentPermissionGate.answer(false, input: input, message: "This app offers no built-in tools.")
    }
    let gate = AgentPermissionGate(root: root, rules: builtInRules)
    let mode = store.chat(active.chatID)?.mode ?? .ask
    if active.stopping { return AgentPermissionGate.answer(false, input: input, message: "The user stopped this turn.") }
    var decision = gate.check(tool: tool, input: input, mode: mode, inline: active.info.isInline,
                              allowedForTurn: active.allowedScopes)
    if case .ask(let title, let detail, let scope) = decision {
      var shown = detail
      if AgentPermissionGate.writeTools.contains(tool), let path = AgentPermissionGate.path(of: input),
         let key = gate.relative(path) {
        shown = "\(tool): \(key)"
      }
      let answer = await approval(for: callID, title: title, detail: shown, in: active)
      switch answer {
      case .deny: decision = .deny(active.stopping ? "The user stopped this turn." : "The user denied this action. Do not retry it; ask or adapt.")
      case .allowForTurn: active.allowedScopes.insert(scope); decision = .allow
      case .allowOnce: decision = .allow
      }
      updateTool(callID, in: active) { if $0.status == .waiting { $0.status = .running } }
    }
    switch decision {
    case .allow:
      if AgentPermissionGate.writeTools.contains(tool), let path = AgentPermissionGate.path(of: input), let key = gate.relative(path) {
        let old = AgentFileCheckpoints.read(root, key)
        active.pendingEdits[callID] = (key, old)
        store.updateTurn(active.chatID, turn: active.turnID) { turn in
          if turn.checkpoint == nil { turn.checkpoint = AgentCheckpoint() }
          var files = turn.checkpoint?.files ?? [:]
          if files[key] == nil { files[key] = AgentFileSnapshot(old: old) }
          turn.checkpoint?.files = files
        }
      }
      return AgentPermissionGate.answer(true, input: input)
    case .deny(let message):
      updateTool(callID, in: active) { record in
        record.status = .denied
        record.result = message
      }
      return AgentPermissionGate.answer(false, input: input, message: message)
    case .ask:
      return AgentPermissionGate.answer(false, input: input, message: "Not approved.")
    }
  }

  private func call(_ name: String, arguments: AutomationValue, in active: Active) async -> AgentToolOutcome {
    guard let definition = host.catalog.definition(name) else { return .text("Unknown tool \(name).", isError: true) }
    let callID = await claimCall(name, arguments: arguments, in: active)
    let started = Date()
    let chat = store.chat(active.chatID)
    let mode = chat?.mode ?? .auto
    func refuse(_ status: AgentToolStatus, _ message: String) -> AgentToolOutcome {
      updateTool(callID, in: active) { record in
        record.status = status
        record.result = message
        record.duration = Date().timeIntervalSince(started)
      }
      return .text(message, isError: true)
    }
    if active.stopping { return refuse(.cancelled, "The user stopped this turn.") }
    if name == "propose_plan", mode != .plan {
      return refuse(.failed, "propose_plan is only for Plan mode. Carry out the request instead.")
    }
    if name == "propose_change", !active.info.isInline {
      return refuse(.failed, "propose_change is only for inline edits. Make the change with the app's tools instead.")
    }
    if name == "ask_user" {
      if active.info.isInline {
        return refuse(.failed, "ask_user is not available in inline edits: propose the most likely change instead.")
      }
      let asked: AgentQuestionRecord
      do { asked = try AgentCoreTools.question(arguments, id: UUID(), callID: callID) }
      catch { return refuse(.failed, (error as? AutomationError)?.message ?? "\(error)") }
      let answer = await question(asked, in: active)
      var outcome = AgentToolOutcome.json(AgentCoreTools.answerValue(answer))
      if answer.cancelled { outcome.isError = true }
      outcome.summary = String(asked.question.prefix(80))
      record(outcome, callID: callID, started: started, in: active)
      return outcome
    }
    if definition.effect != .readOnly {
      if active.info.isInline {
        return refuse(.denied, "Inline edit: changes are proposed, not made. Call propose_change with the change instead.")
      }
      if mode == .plan {
        return refuse(.denied, "Plan mode: changes are disabled. Investigate with read-only tools, then call propose_plan.")
      }
      let asksAlways = definition.asks(arguments)
      if asksAlways || (mode == .ask && !active.allowForTurn) {
        let decision = await approval(for: callID, title: host.approvalTitle(name, arguments),
                                      detail: "\(name): \(summary(name, arguments))", in: active)
        switch decision {
        case .deny: return refuse(.denied, active.stopping ? "The user stopped this turn." : "The user denied this action. Do not retry it; ask or adapt.")
        case .allowForTurn: if !asksAlways { active.allowForTurn = true }
        case .allowOnce: break
        }
        updateTool(callID, in: active) { $0.status = .running }
      }
    }
    var outcome = await run(name, arguments: arguments, turn: active.info)
    if definition.effect == .readOnly, let session = chat?.sessionID {
      outcome = resultMemo.filter(outcome, tool: name, arguments: arguments, session: session)
    }
    record(outcome, callID: callID, started: started, in: active)
    return outcome
  }

  /// Read-only results already in a Claude session, answered "unchanged" when repeated.
  private var resultMemo = AgentResultMemo()

  /// Runs a tool: the module's own here, the app's through its host.
  private func run(_ name: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    do {
      switch name {
      case _ where AgentCoreTools.graphNames.contains(name):
        return try await host.graphTool(name, arguments, chatID: turn.chatID)
      case "update_plan": return try AgentCoreTools.updatePlan(arguments)
      case "propose_plan": return try AgentCoreTools.proposePlan(arguments)
      case "propose_change": return try proposeChange(arguments)
      case "state_snapshot", "state_restore": return try stateTool(name, arguments, turn: turn)
      default: return await host.call(name, arguments: arguments, turn: turn)
      }
    } catch {
      return .text((error as? AutomationError)?.message ?? error.localizedDescription, isError: true)
    }
  }

  /// Named snapshots of the app's state, per chat, in memory (at most 20 a chat).
  private var snapshots: [UUID: [(name: String, state: AutomationValue, date: Date)]] = [:]

  private func stateTool(_ name: String, _ a: AutomationValue, turn: AgentTurnInfo) throws -> AgentToolOutcome {
    var kept = snapshots[turn.chatID] ?? []
    let label = a["name"].string?.trimmingCharacters(in: .whitespaces) ?? ""
    if name == "state_snapshot" {
      guard !label.isEmpty else {
        return .json(["snapshots": .array(kept.map { ["name": .string($0.name), "turn": .number(Double(turn.turnNumber))] })])
      }
      let state = try host.captureState()
      kept.removeAll { $0.name == label }
      kept.append((label, state, Date()))
      if kept.count > 20 { kept.removeFirst(kept.count - 20) }
      snapshots[turn.chatID] = kept
      var outcome = AgentToolOutcome.json(["saved": .string(label), "state": state])
      outcome.summary = label
      return outcome
    }
    guard let found = kept.last(where: { $0.name == label }) else {
      throw AutomationError.invalid("No snapshot named \(label). Snapshots: \(kept.map(\.name).joined(separator: ", ")).")
    }
    try host.restoreState(found.state, turn: turn)
    var outcome = AgentToolOutcome.json(["restored": .string(label), "state": found.state])
    outcome.summary = label
    return outcome
  }

  private func proposeChange(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let kind = a["kind"].string, let summary = a["summary"].string, a["arguments"].object != nil else {
      throw AutomationError.invalid("propose_change needs kind, summary and arguments.")
    }
    let preview = try host.previewChange(kind: kind, arguments: a["arguments"])
    var outcome = AgentToolOutcome.text("The change is shown to the user with Accept and Reject. End your turn now.")
    outcome.change = AgentChangeProposal(kind: kind, summary: String(summary.prefix(200)), arguments: a["arguments"], preview: preview)
    outcome.summary = summary
    return outcome
  }

  /// The tool_use block an MCP call belongs to: the oldest unclaimed running call of that name.
  /// The stream event announcing it can arrive just after the call itself, so wait briefly.
  private func claimCall(_ name: String, arguments: AutomationValue, in active: Active) async -> String {
    for attempt in 0..<50 {
      if let turn = store.chat(active.chatID)?.turns.first(where: { $0.id == active.turnID }) {
        let candidates = turn.tools.filter { $0.name == name && $0.status == .running && !active.claimed.contains($0.callID) }
        if let match = candidates.first(where: { $0.arguments == arguments }) ?? candidates.first(where: { $0.arguments == .null })
            ?? (attempt > 10 ? candidates.first : nil) {
          active.claimed.insert(match.callID)
          return match.callID
        }
      }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    let callID = "local-" + UUID().uuidString.prefix(8).lowercased()
    active.claimed.insert(callID)
    appendBlock(.tool(AgentToolRecord(callID: callID, name: name, arguments: arguments, summary: summary(name, arguments),
                                      status: .running, started: Date())), to: active)
    return callID
  }

  private func approval(for callID: String, title: String, detail: String, in active: Active) async -> AgentApprovalDecision {
    let id = UUID()
    updateTool(callID, in: active) { $0.status = .waiting }
    appendBlock(.approval(AgentApprovalRecord(id: id, callID: callID, title: title, detail: detail, decision: nil)), to: active)
    status = "Waiting for your approval"
    let decision = await withCheckedContinuation { continuation in active.approvals[id] = continuation }
    status = nil
    resolveApprovalBlock(id, decision, in: active)
    return decision
  }

  private func question(_ asked: AgentQuestionRecord, in active: Active) async -> AgentQuestionRecord.Answer {
    updateTool(asked.callID, in: active) { $0.status = .waiting }
    appendBlock(.question(asked), to: active)
    status = "Waiting for your answer"
    let answer = await withCheckedContinuation { continuation in active.questions[asked.id] = continuation }
    status = nil
    resolveQuestionBlock(asked.id, answer, in: active)
    updateTool(asked.callID, in: active) { $0.status = .running }
    return answer
  }

  /// The pending `ask_user` question of the running turn, if any.
  public var pendingQuestionID: UUID? { active?.questions.keys.first }

  /// The question a pending `ask_user` call asks, as the chat holds it.
  public var pendingQuestion: AgentQuestionRecord? {
    guard let active, let id = active.questions.keys.first else { return nil }
    for entry in store.chat(active.chatID)?.turns.first(where: { $0.id == active.turnID })?.blocks ?? [] {
      if case .question(let record) = entry.block, record.id == id { return record }
    }
    return nil
  }

  /// The user answered a choice card: labels of its options, text of their own, or both.
  public func answer(_ questionID: UUID, choices: [String], text: String?) throws {
    guard let active, active.questions[questionID] != nil, let asked = pendingQuestion, asked.id == questionID else {
      throw AutomationError("no_question", "No question is waiting for an answer.")
    }
    let labels = Set(asked.options.map(\.label))
    let unknown = choices.filter { !labels.contains($0) }
    guard unknown.isEmpty else { throw AutomationError.invalid("Not an option: \(unknown.joined(separator: ", ")).") }
    let typed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    let other = asked.allowOther && typed?.isEmpty == false ? typed : nil
    guard !choices.isEmpty || other != nil else {
      throw AutomationError.invalid(asked.allowOther ? "Pick an option or type an answer." : "Pick an option.")
    }
    guard asked.multiSelect || choices.count <= 1 else { throw AutomationError.invalid("This question takes one answer.") }
    let ordered = asked.options.map(\.label).filter { choices.contains($0) }
    active.questions.removeValue(forKey: questionID)?.resume(returning: .init(choices: ordered, text: other))
  }

  private func resolveQuestionBlock(_ id: UUID, _ answer: AgentQuestionRecord.Answer, in active: Active) {
    guard let entry = store.chat(active.chatID)?.turns.first(where: { $0.id == active.turnID })?.blocks.first(where: {
      if case .question(let record) = $0.block { record.id == id } else { false }
    }) else { return }
    updateBlock(entry.id, in: active) { block in
      if case .question(var record) = block { record.answer = answer; block = .question(record) }
    }
  }

  /// The user answered an approval card.
  public func decide(_ approvalID: UUID, _ decision: AgentApprovalDecision) {
    guard let active, let continuation = active.approvals.removeValue(forKey: approvalID) else { return }
    continuation.resume(returning: decision)
  }

  /// The pending approval of the running turn, if any.
  public var pendingApprovalID: UUID? { active?.approvals.keys.first }

  private func resolveApprovalBlock(_ id: UUID, _ decision: AgentApprovalDecision, in active: Active) {
    guard let blockID = store.chat(active.chatID)?.turns.first(where: { $0.id == active.turnID })?.blocks.first(where: {
      if case .approval(let record) = $0.block { record.id == id } else { false }
    })?.id else { return }
    updateBlock(blockID, in: active) { block in
      if case .approval(var record) = block { record.decision = decision; block = .approval(record) }
    }
  }

  private func record(_ outcome: AgentToolOutcome, callID: String, started: Date, in active: Active) {
    var renderIndex: Int?
    if let render = outcome.render {
      let image = try? store.writeFile(chat: active.chatID, data: render.png)
      let before = render.before.flatMap { try? store.writeFile(chat: active.chatID, data: $0) }
      if let image {
        renderIndex = render.index
        appendBlock(.render(AgentRenderRecord(index: render.index, title: render.title, image: image, camera: render.camera,
                                              before: before, callID: callID)), to: active)
      }
    }
    if let diff = outcome.diff {
      appendBlock(.diff(AgentDiffRecord(file: diff.file, oldText: diff.old, newText: diff.new, callID: callID)), to: active)
    }
    if let check = outcome.check {
      let images = check.images.compactMap { try? store.writeFile(chat: active.chatID, data: $0) }
      let index = active.info.nextCheck()
      appendBlock(.check(AgentCheckRecord(index: index, title: check.title, items: check.items, images: images,
                                          subject: check.subject, callID: callID)), to: active)
    }
    if var change = outcome.change {
      change.callID = callID
      appendBlock(.change(change), to: active)
    }
    if let proposal = outcome.proposal { appendBlock(.proposal(proposal), to: active) }
    if let plan = outcome.plan {
      store.updateTurn(active.chatID, turn: active.turnID) { $0.plan = plan }
    }
    updateTool(callID, in: active) { tool in
      tool.status = outcome.isError ? .failed : .succeeded
      tool.result = outcome.recordText
      tool.duration = Date().timeIntervalSince(started)
      tool.touched = outcome.touched
      if let summary = outcome.summary { tool.summary = summary }
      if let renderIndex { tool.render = renderIndex }
    }
  }

  // MARK: - App events

  /// Posts an app event. While a turn runs and `toRunningTurn` is set (it followed from what the
  /// turn did), it is sent to the agent, merged with others for 250 ms, and shown as an event row.
  /// Otherwise it is kept on the selected chat as a chip the user can attach; never sent alone.
  @discardableResult
  public func post(kind: String, title: String, detail: String = "", subject: AgentReference? = nil,
                   toRunningTurn: Bool = true) -> AgentEventRecord {
    let event = events.add(kind: kind, title: title, detail: detail, subject: subject)
    if let active, !active.finished, toRunningTurn {
      active.pendingEvents.append(event)
      appendBlock(.event(event), to: active)
      if active.eventFlush == nil {
        active.eventFlush = Task { @MainActor [weak self, weak active] in
          try? await Task.sleep(nanoseconds: 250_000_000)
          guard let self, let active else { return }
          self.flushEvents(active)
        }
      }
    } else {
      let chatID = store.selectedChatID
      store.update(chatID) { chat in
        var idle = chat.idleEvents ?? []
        idle.append(event)
        if idle.count > 20 { idle.removeFirst(idle.count - 20) }
        chat.idleEvents = idle
      }
    }
    return event
  }

  private func flushEvents(_ active: Active) {
    active.eventFlush = nil
    guard !active.finished, !active.pendingEvents.isEmpty else { return }
    let batch = active.pendingEvents
    active.pendingEvents.removeAll()
    active.transport.send(AgentPrompts.eventMessage(batch))
  }

  /// Removes an idle event chip (it was attached or dismissed).
  public func dismissEvent(_ id: Int, chat chatID: UUID) {
    store.update(chatID) { chat in chat.idleEvents?.removeAll { $0.id == id } }
  }

  // MARK: - Relaunch

  /// Asks for a relaunch after the running turn ends (`app_relaunch`). Returns an error message
  /// when it cannot (no turn, or a second relaunch the user has not allowed).
  public func requestRelaunch(reason: String, turn: AgentTurnInfo) -> String? {
    guard let active, active.info === turn else { return "No turn is running." }
    let chat = store.chat(active.chatID)
    active.relaunch = AgentResumeRecord(chatID: active.chatID, reason: reason, relaunches: (chat?.relaunches ?? 0) + 1)
    return nil
  }

  /// Continues a chat after the app relaunched: a new turn in the same Claude session, its first
  /// block the relaunch row.
  public func resume(_ record: AgentResumeRecord, message: String) async throws {
    guard store.chat(record.chatID) != nil else { throw SessionError.notFound }
    store.select(record.chatID)
    store.update(record.chatID) { $0.relaunches = record.relaunches }
    await pendingBaseline?.value
    guard active == nil, let chat = store.chat(record.chatID) else { throw SessionError.busy }
    let graph = await graphBlock(chat: record.chatID)
    try start(AgentUserMessage(text: message), images: [], chat: chat, graph: graph, leading: .relaunch(record.reason))
  }

  // MARK: - Calls from automation (a terminal session)

  /// One call of an app tool outside a chat turn (`agent.call`), run as Auto in its own undo group.
  public func callFromAutomation(_ name: String, arguments: AutomationValue) async -> AgentToolOutcome {
    guard let definition = host.catalog.definition(name),
          !["update_plan", "propose_plan", "propose_change", "ask_user", "state_snapshot", "state_restore"].contains(name) else {
      return .text("Unknown tool \(name). agent.tools lists them.", isError: true)
    }
    _ = definition
    let info = AgentTurnInfo(chatID: store.selectedChatID, turnID: UUID(), turnNumber: 0, mode: .auto, isInline: false)
    return await run(name, arguments: arguments, turn: info)
  }

  // MARK: - Verify

  /// Runs the checks a turn's summary lists as missing, through the app's tools with no Claude
  /// turn, and moves each into the summary's checks.
  public func verify(chat chatID: UUID, turn number: Int) async throws {
    guard active == nil else { throw AutomationError("busy", "A turn is running; verify when it ends.") }
    guard let turn = store.chat(chatID)?.turn(number), let summary = turn.summary, !summary.unchecked.isEmpty else {
      throw AutomationError.invalid("turn \(number) has nothing to verify.")
    }
    let turnID = turn.id
    store.updateTurn(chatID, turn: turnID) { $0.summary?.verifying = true }
    for expected in summary.unchecked {
      let outcome = await callFromAutomation(expected.tool, arguments: expected.arguments)
      var detail = outcome.summary ?? ""
      if detail.isEmpty {
        detail = outcome.content.lazy.compactMap { $0["type"].string == "text" ? $0["text"].string : nil }.first.map { String($0.prefix(160)) } ?? ""
      }
      let check = AgentTurnSummary.Check(
        tool: expected.tool, title: expected.title,
        passed: AgentTurnSummary.informational.contains(expected.tool) ? nil : !outcome.isError, detail: detail, callID: nil)
      store.updateTurn(chatID, turn: turnID) { turn in
        turn.summary?.checks.append(check)
        turn.summary?.unchecked.removeAll { $0 == expected }
      }
    }
    store.updateTurn(chatID, turn: turnID) { $0.summary?.verifying = false }
    store.flush()
  }

  // MARK: - Summarize and continue

  /// Has Claude summarize the chat in a short turn, then starts a new chat that carries the summary
  /// into its first turn. Returns the new chat, which is selected.
  public func summarizeAndContinue(chat chatID: UUID) async throws -> UUID {
    guard active == nil else { throw AutomationError("busy", "A turn is running; summarize when it ends.") }
    guard let old = store.chat(chatID), !old.turns.isEmpty else { throw AutomationError.invalid("The chat has no turns to summarize.") }
    try await send(.init(text: AgentChatContinuation.prompt, references: []), chat: chatID)
    // `send` returns once the turn has started.
    let deadline = Date().addingTimeInterval(180)
    while active != nil {
      if Date() > deadline {
        stop()
        throw AutomationError("summary_failed", "Claude did not write a summary in time.")
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard let turn = store.chat(chatID)?.turns.last, turn.status == .completed else {
      throw AutomationError("summary_failed", "The summary turn did not finish.")
    }
    let summary = turn.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !summary.isEmpty else { throw AutomationError("summary_failed", "Claude wrote no summary.") }
    let id = store.newChat()
    store.update(id) { chat in
      chat.continues = AgentChatContinuation(chatID: chatID, title: old.displayTitle, summary: summary)
      chat.model = old.model
      chat.effort = old.effort
      chat.mode = old.mode
    }
    store.select(id)
    return id
  }

  // MARK: - Ending a turn

  /// At quit: the running turn's process is stopped and every chat written.
  public func shutDown() {
    if let active, !active.finished {
      active.transport.terminate()
      finish(active, status: .stopped, error: nil)
      cleanUp(active)
    }
    store.flush()
  }

  /// Stops the running turn: the agent's current step is interrupted; changes so far stay.
  public func stop() {
    guard let active, !active.finished else { return }
    active.stopping = true
    active.info.isStopping = true
    status = "Stopping…"
    for (_, continuation) in active.approvals { continuation.resume(returning: .deny) }
    active.approvals.removeAll()
    for (_, continuation) in active.questions { continuation.resume(returning: .cancelled) }
    active.questions.removeAll()
    active.transport.interrupt()
    // A CLI that does not answer the interrupt is stopped.
    active.exitWatchdog = Task { @MainActor [weak self, weak active] in
      try? await Task.sleep(nanoseconds: 5_000_000_000)
      guard let self, let active, !active.finished else { return }
      active.transport.terminate()
      self.finish(active, status: .stopped, error: nil)
    }
  }

  private func exited(_ active: Active, status code: Int32, diagnostics: String) {
    guard !active.finished else {
      cleanUp(active)
      return
    }
    let detail = diagnostics.isEmpty ? "" : "\n" + diagnostics
    finish(active, status: active.stopping ? .stopped : .failed,
           error: active.stopping ? nil : "Claude Code exited before finishing (status \(code)).\(detail)")
    cleanUp(active)
  }

  private func finish(_ active: Active, status turnStatus: AgentTurnStatus, error: String?) {
    guard !active.finished else { return }
    active.finished = true
    active.exitWatchdog?.cancel()
    active.eventFlush?.cancel()
    for (_, continuation) in active.approvals { continuation.resume(returning: .deny) }
    active.approvals.removeAll()
    for (_, continuation) in active.questions { continuation.resume(returning: .cancelled) }
    active.questions.removeAll()
    let changed = host.endTurn(active.info, status: turnStatus)
    let root = host.projectRoot
    // What the app's rules expect for what the turn changed, for its summary.
    let readOnlyTools = Set(host.catalog.definitions.filter { $0.effect == .readOnly }.map(\.name))
    var expected: [AgentTurnSummary.Expected] = []
    if let finished = store.chat(active.chatID)?.turns.first(where: { $0.id == active.turnID }) {
      expected = host.expectedChecks(changedFiles: AgentTurnSummary.changedFiles(turn: finished),
                                     items: AgentTurnSummary.touchedItems(turn: finished, readOnlyTools: readOnlyTools))
    }
    store.updateTurn(active.chatID, turn: active.turnID) { turn in
      turn.status = turnStatus
      turn.finished = Date()
      for index in turn.blocks.indices {
        switch turn.blocks[index].block {
        case .tool(var tool) where tool.status == .running || tool.status == .waiting:
          tool.status = turnStatus == .completed ? .succeeded : .cancelled
          turn.blocks[index].block = .tool(tool)
        case .thinking(let text, let tokens, let seconds, true):
          turn.blocks[index].block = .thinking(text: text, tokens: tokens, seconds: seconds, streaming: false)
        case .approval(var approval) where approval.decision == nil:
          approval.decision = .deny
          turn.blocks[index].block = .approval(approval)
        case .question(var question) where question.answer == nil:
          question.answer = .cancelled
          turn.blocks[index].block = .question(question)
        default: break
        }
      }
      if turnStatus == .stopped { turn.blocks.append(AgentBlockEntry(block: .notice("Stopped. Changes made so far are kept.", isError: false))) }
      if let error { turn.blocks.append(AgentBlockEntry(block: .notice(error, isError: true))) }
      // The files as the turn left them, so Undo turn can tell they were not changed since.
      if let root, var files = turn.checkpoint?.files {
        for key in files.keys { files[key]?.new = AgentFileCheckpoints.read(root, key) }
        turn.checkpoint?.files = files
      }
      let summary = AgentTurnSummary.build(turn: turn, readOnlyTools: readOnlyTools, expected: expected)
      turn.summary = summary.isEmpty ? nil : summary
      // A turn that changed nothing has nothing to undo.
      if !changed && (turn.checkpoint?.files ?? [:]).isEmpty { turn.undoGroup = nil }
    }
    if active.relaunch == nil { store.update(active.chatID) { $0.relaunches = nil } }
    self.active = nil
    self.status = nil
    // A completed turn starts the chat's next queued message; a stopped or failed one leaves the queue to the user.
    if turnStatus == .completed, let next = store.chat(active.chatID)?.queued.first {
      let chatID = active.chatID
      store.update(chatID) { $0.queued.removeAll { $0.id == next.id } }
      Task { @MainActor [weak self] in
        do {
          try await self?.send(.init(text: next.text, references: next.references), chat: chatID)
        } catch {
          // Not lost: it goes back to the front of the queue.
          self?.store.update(chatID) { $0.queued.insert(next, at: 0) }
        }
      }
    }
    // The graph as this turn left the app: the next turn's "since your last turn" starts here.
    let key = AgentCoreTools.endKey(active.chatID)
    pendingBaseline = Task { @MainActor [host] in await host.graphRecord(key) }
    active.transport.closeInput()
    store.flush()
    if let relaunch = active.relaunch, turnStatus == .completed {
      onRelaunch?(relaunch)
    }
    // Give the process a moment to exit on its own after its input closes.
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      active.transport.terminate()
      self?.cleanUp(active)
    }
  }

  private func cleanUp(_ active: Active) {
    active.server?.stop()
    active.server = nil
    if let folder = active.folder { try? FileManager.default.removeItem(at: folder) }
    active.folder = nil
  }

  // MARK: - Undo, rewind, plans, proposals

  public func canUndo(_ turn: AgentTurn) -> Bool {
    guard turn.status.isTerminal, !turn.undone, let group = turn.undoGroup else { return false }
    if host.canUndo(group: group) { return true }
    guard let files = turn.checkpoint?.files, !files.isEmpty, let root = host.projectRoot else { return false }
    return files.allSatisfy { key, snapshot in AgentFileCheckpoints.read(root, key) == snapshot.new }
  }

  public func undo(turn turnID: UUID, chat chatID: UUID) throws {
    guard let turn = store.chat(chatID)?.turns.first(where: { $0.id == turnID }), let group = turn.undoGroup else {
      throw SessionError.notFound
    }
    let files = turn.checkpoint?.files ?? [:]
    let hostUndid = host.canUndo(group: group) && host.undo(group: group)
    if !files.isEmpty, let root = host.projectRoot,
       files.allSatisfy({ key, snapshot in AgentFileCheckpoints.read(root, key) == snapshot.new }) {
      try AgentFileCheckpoints.restore(files.mapValues(\.old), root: root)
    } else if !hostUndid {
      throw AutomationError("undo_unavailable", "The app changed after this turn; use Edit ▸ Undo or Rewind instead.")
    }
    store.updateTurn(chatID, turn: turnID) { $0.undone = true }
  }

  /// Restores the app and files to how they were before turn `number`, and continues the chat in
  /// a fresh session that knows only the turns before it.
  public func rewind(chat chatID: UUID, toBefore number: Int) throws {
    guard active?.chatID != chatID else { throw SessionError.cannotRewind("Stop the running turn first.") }
    guard let chat = store.chat(chatID), let target = chat.turn(number), !target.rewound else { throw SessionError.notFound }
    if let checkpoint = target.checkpoint {
      try host.rewind(chat: chat, to: checkpoint, fromTurn: number)
    } else if host.launchProfile.projectRoot == nil {
      throw SessionError.cannotRewind("This turn has no saved state to return to.")
    }
    // The oldest text of each file edited from this turn on.
    if let root = host.projectRoot {
      var files: [String: String?] = [:]
      for turn in chat.turns where turn.number >= number && !turn.rewound {
        for (key, snapshot) in turn.checkpoint?.files ?? [:] where files[key] == nil { files[key] = .some(snapshot.old) }
      }
      try AgentFileCheckpoints.restore(files, root: root)
    }
    store.update(chatID) { chat in
      for index in chat.turns.indices where chat.turns[index].number >= number {
        chat.turns[index].rewound = true
        chat.turns[index].undoGroup = nil
      }
      let kept = chat.turns.filter { !$0.rewound }
      chat.seed = kept.isEmpty ? nil : AgentPrompts.seed(from: kept, catalog: host.catalog)
      chat.sessionID = UUID()
      chat.sessionStarted = false
    }
  }

  // MARK: - Steering

  /// Queues a message to be sent when the running turn completes. With no turn running it is sent at once.
  /// Images are not queued (they are dropped here).
  public func queue(_ draft: Draft, chat chatID: UUID) {
    guard active != nil else {
      Task { @MainActor [weak self] in try? await self?.send(draft, chat: chatID) }
      return
    }
    store.update(chatID) { $0.queued.append(AgentQueuedMessage(text: draft.text, references: draft.references)) }
  }

  /// Removes a queued message and returns it; nil when `index` is out of range.
  @discardableResult
  public func unqueue(at index: Int, chat chatID: UUID) -> AgentQueuedMessage? {
    store.update(chatID) { chat -> AgentQueuedMessage? in
      guard chat.queued.indices.contains(index) else { return nil }
      return chat.queued.remove(at: index)
    } ?? nil
  }

  /// Rewinds to before turn `number` and sends its message again, or `text` in its place.
  /// The turn's images are not sent again.
  public func resend(chat chatID: UUID, turn number: Int, text: String? = nil) async throws {
    guard let message = store.chat(chatID)?.turn(number)?.message else { throw SessionError.notFound }
    try rewind(chat: chatID, toBefore: number)
    try await send(.init(text: text ?? message.text, references: message.references.map(\.reference)), chat: chatID)
  }

  /// A new chat with the turns up to `number` (those not rewound), in a fresh Claude Code session
  /// seeded with them. The original chat is untouched. The new chat is selected.
  @discardableResult
  public func branch(chat chatID: UUID, turn number: Int) throws -> UUID {
    guard let old = store.chat(chatID), old.turn(number) != nil else { throw SessionError.notFound }
    var copied = old.turns.filter { $0.number <= number && !$0.rewound }
    for index in copied.indices { copied[index].undoGroup = nil }
    let id = store.newChat()
    store.copyFiles(from: chatID, to: id)
    store.update(id) { chat in
      chat.turns = copied
      chat.parent = AgentChatParent(chatID: chatID, title: old.displayTitle, turn: number)
      chat.mode = old.mode
      chat.model = old.model
      chat.effort = old.effort
      chat.seed = copied.isEmpty ? nil : AgentPrompts.seed(from: copied, catalog: host.catalog)
      chat.sessionID = UUID()
      chat.sessionStarted = false
    }
    store.select(id)
    return id
  }

  /// Runs an accepted plan: switches the chat to Auto and asks the agent to proceed.
  public func runPlan(chat chatID: UUID, turn turnID: UUID, block blockID: UUID) async throws {
    store.update(chatID) { chat in
      chat.mode = .auto
      guard let turn = chat.turns.firstIndex(where: { $0.id == turnID }),
            let block = chat.turns[turn].blocks.firstIndex(where: { $0.id == blockID }),
            case .proposal(var proposal) = chat.turns[turn].blocks[block].block else { return }
      proposal.accepted = true
      chat.turns[turn].blocks[block].block = .proposal(proposal)
    }
    try await send(Draft(text: "Proceed with the plan."), chat: chatID)
  }

  /// Puts a file back as it was before a diff (the app's own, or a built-in edit's).
  public func revertDiff(chat chatID: UUID, turn turnID: UUID, block blockID: UUID) throws {
    guard let turn = store.chat(chatID)?.turns.first(where: { $0.id == turnID }),
          let entry = turn.blocks.first(where: { $0.id == blockID }), case .diff(let diff) = entry.block else {
      throw SessionError.notFound
    }
    if let root = host.projectRoot, turn.checkpoint?.files?[diff.file] != nil {
      guard AgentFileCheckpoints.read(root, diff.file) == diff.newText else {
        throw AutomationError("file_changed", "\(diff.file) changed after this edit. Revert the later edits first.")
      }
      try AgentFileCheckpoints.restore([diff.file: diff.oldText], root: root)
    } else {
      try host.revertDiff(diff)
    }
    store.updateTurn(chatID, turn: turnID) { turn in
      guard let index = turn.blocks.firstIndex(where: { $0.id == blockID }), case .diff(var record) = turn.blocks[index].block else { return }
      record.reverted = true
      turn.blocks[index].block = .diff(record)
    }
  }

  /// Starts an inline edit: a hidden chat with the item attached, run in a mode where changes
  /// are proposed (`propose_change`) instead of made. Returns the hidden chat's ID.
  @discardableResult
  public func startInline(text: String, reference: AgentReference) async throws -> UUID {
    try refuseWhileAttached()
    guard active == nil else { throw SessionError.busy }
    let chatID = store.newInlineChat()
    let label = "[\(reference.id.isEmpty ? reference.kind.rawValue : reference.id)](\(reference.uri))"
    try await send(Draft(text: text + "\n\nThe item: " + label, references: [reference]), chat: chatID)
    return chatID
  }

  /// The latest pending change proposal of a chat.
  public func pendingChange(chat chatID: UUID) -> (turn: UUID, change: AgentChangeProposal)? {
    guard let chat = store.chat(chatID) else { return nil }
    for turn in chat.turns.reversed() {
      if let change = turn.changes.last(where: { $0.state == .pending }) { return (turn.id, change) }
    }
    return nil
  }

  /// Accepts or rejects a proposed change. Accepting applies it as one undo step.
  public func resolveChange(_ id: UUID, accept: Bool, chat chatID: UUID) throws {
    guard let chat = store.chat(chatID),
          let turn = chat.turns.first(where: { $0.changes.contains { $0.id == id } }),
          let change = turn.changes.first(where: { $0.id == id }) else { throw SessionError.notFound }
    guard change.state == .pending else { throw AutomationError("already_resolved", "That change was already \(change.state.rawValue).") }
    if accept { try host.applyChange(change) }
    store.updateTurn(chatID, turn: turn.id) { turn in
      for index in turn.blocks.indices {
        if case .change(var record) = turn.blocks[index].block, record.id == id {
          record.state = accept ? .accepted : .rejected
          turn.blocks[index].block = .change(record)
        }
      }
    }
  }

  public func setMode(_ mode: AgentMode, chat chatID: UUID) {
    store.update(chatID) { $0.mode = mode }
  }

  public func setModel(_ model: String?, chat chatID: UUID) {
    store.update(chatID) { $0.model = model?.isEmpty == true ? nil : model }
  }

  /// How hard the chat's next turns think; nil for the CLI's default.
  public func setEffort(_ effort: AgentEffort?, chat chatID: UUID) {
    store.update(chatID) { $0.effort = effort }
  }

  // MARK: - Store helpers

  @discardableResult
  private func appendBlock(_ block: AgentBlock, to active: Active) -> UUID {
    let entry = AgentBlockEntry(block: block)
    store.updateTurn(active.chatID, turn: active.turnID) { $0.blocks.append(entry) }
    return entry.id
  }

  private func updateBlock(_ id: UUID, in active: Active, _ body: (inout AgentBlock) -> Void) {
    store.updateTurn(active.chatID, turn: active.turnID) { turn in
      guard let index = turn.blocks.firstIndex(where: { $0.id == id }) else { return }
      body(&turn.blocks[index].block)
    }
  }

  private func updateTool(_ callID: String, in active: Active, _ body: (inout AgentToolRecord) -> Void) {
    store.updateTurn(active.chatID, turn: active.turnID) { turn in
      guard let index = turn.blocks.lastIndex(where: { if case .tool(let tool) = $0.block { tool.callID == callID } else { false } }),
            case .tool(var tool) = turn.blocks[index].block else { return }
      body(&tool)
      turn.blocks[index].block = .tool(tool)
    }
  }
}
