import Foundation
import Metal
import MetalGraphicsAutomation
import MetalGraphicsRendering

/// Runs chat turns: one at a time across all chats. A turn starts Claude Code with the
/// Renderer's tools (over a private socket the tool bridge relays to), turns its stream into
/// chat blocks as they arrive, runs tool calls through `AgentToolHost` under the chat's mode,
/// and ends when the CLI reports its result. Between turns no process runs.
@MainActor
final class AgentChatController {
  static let shared = AgentChatController()

  /// What the user sends: markdown with `[label](mg://…)` chips, those references, and images (PNG).
  struct Draft: Sendable {
    var text: String
    var references: [AgentReference] = []
    var images: [Data] = []
  }

  enum ControllerError: LocalizedError {
    case busy, empty, notFound, cannotRewind(String)
    var errorDescription: String? {
      switch self {
      case .busy: "Another chat's turn is running. Wait for it or stop it first."
      case .empty: "Type a message first."
      case .notFound: "That chat or turn no longer exists."
      case .cannotRewind(let reason): reason
      }
    }
  }

  let store: AgentChatStore
  let document: SceneDocument
  let cameras: RendererCameras
  let host: AgentToolHost
  var transportFactory: AgentTransportFactory
  var environment: [String: String]
  /// The live status line of the running turn ("Requesting…", "Retrying 2/10…").
  private(set) var status: String? {
    get { store.status }
    set { store.setStatus(newValue) }
  }

  nonisolated static let maxImagesPerMessage = 4
  nonisolated static let maxSnapshotBytes = 32 * 1024

  // Touched only on the main actor; the closures that capture it hop there first.
  private final class Active: @unchecked Sendable {
    let chatID: UUID
    let turnID: UUID
    let turnNumber: Int
    let undoGroup: UUID
    let viewportID: String?
    let token = UUID().uuidString
    let transport: any AgentTransport
    var server: AutomationSocketServer?
    var folder: URL?
    var renderCount = 0
    var allowForTurn = false
    var stopping = false
    var finished = false
    var references: [AgentReferenceSnapshot] = []
    var checkpointScene: RenderScene?
    /// Stream blocks of the assistant message in progress, by stream index.
    var streamBlocks: [Int: UUID] = [:]
    var thinkingStarted: [UUID: Date] = [:]
    var thinkingBlock: UUID?
    /// Tool calls the MCP side has already claimed.
    var claimed: Set<String> = []
    var approvals: [UUID: CheckedContinuation<AgentApprovalDecision, Never>] = [:]
    var exitWatchdog: Task<Void, Never>?

    init(chatID: UUID, turnID: UUID, turnNumber: Int, viewportID: String?, transport: any AgentTransport) {
      self.chatID = chatID
      self.turnID = turnID
      self.turnNumber = turnNumber
      undoGroup = UUID()
      self.viewportID = viewportID
      self.transport = transport
    }
  }

  private var active: Active?
  /// Recording the graph as the last turn ended; a send waits for it, so its diff is complete.
  private var pendingBaseline: Task<Void, Never>?

  init(store: AgentChatStore = .shared, document: SceneDocument = .shared, cameras: RendererCameras = .shared,
       environment: [String: String] = ProcessInfo.processInfo.environment,
       transportFactory: @escaping AgentTransportFactory = { ClaudeCLITransport() }) {
    self.store = store
    self.document = document
    self.cameras = cameras
    self.environment = environment
    self.transportFactory = transportFactory
    host = AgentToolHost(document: document, cameras: cameras, store: store)
  }

  var isRunning: Bool { active != nil }
  var runningChatID: UUID? { active?.chatID }

  // MARK: - Sending

  /// Starts a turn, or delivers the message to the running turn of that chat.
  func send(_ draft: Draft, chat chatID: UUID) async throws {
    let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || !draft.images.isEmpty else { throw ControllerError.empty }
    guard let chat = store.chat(chatID) else { throw ControllerError.notFound }
    let (message, images) = try await compose(text: text, draft: draft, chat: chat)
    await pendingBaseline?.value
    if let active, active.chatID == chatID, !active.finished {
      let graph = await host.graph.summary(since: RendererGraph.startKey(chatID), label: "this turn began")
      deliverMidTurn(message, images: images, to: active, graph: graph)
      return
    }
    guard active == nil else { throw ControllerError.busy }
    let graph = await graphBlock(chat: chatID)
    // Another send may have started a turn while the graph was read.
    guard active == nil else { throw ControllerError.busy }
    try start(message, images: images, chat: store.chat(chatID) ?? chat, graph: graph)
  }

  /// The `<graph>` block of a turn's first message: the app now, and what changed since the
  /// chat's last turn ended. Records the graph as this turn begins, for `graph_report`.
  private func graphBlock(chat: UUID) async -> String {
    let summary = await host.graph.summary(since: RendererGraph.endKey(chat))
    await host.graph.record(RendererGraph.startKey(chat))
    return summary
  }

  private func compose(text: String, draft: Draft, chat: AgentChat) async throws -> (AgentUserMessage, [Data]) {
    let resolver = AgentReferenceResolver(document: document, cameras: cameras, store: store)
    var snapshots: [AgentReferenceSnapshot] = []
    var images: [Data] = []
    var budget = Self.maxSnapshotBytes
    var seen: Set<AgentReference> = []
    for reference in draft.references where seen.insert(reference).inserted {
      var (snapshot, image) = await resolver.snapshot(reference, chat: chat)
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

  private func context(for chat: AgentChat, viewportID: String?) -> AutomationValue {
    let capture = document.capture
    return ["mode": .string(chat.mode.rawValue), "turn": .number(Double(chat.nextTurnNumber)),
            "documentRevision": .number(Double(capture.revision)),
            "objects": .number(Double(capture.state.scene.objects.count)),
            "lights": .number(Double(capture.state.scene.lights.count)),
            "activeViewport": viewportID.map { .string(AgentReference.viewport($0).uri) } ?? .null,
            "file": capture.url.map { .string($0.lastPathComponent) } ?? .null]
  }

  private func start(_ message: AgentUserMessage, images: [Data], chat: AgentChat, graph: String? = nil) throws {
    let viewportID = cameras.contextSnapshot["viewportID"].string
    let number = chat.nextTurnNumber
    let mode = chat.mode
    var turn = AgentTurn(number: number, message: message, mode: mode, model: chat.model)
    let transport = transportFactory()
    let active = Active(chatID: chat.id, turnID: turn.id, turnNumber: number, viewportID: viewportID, transport: transport)
    active.references = message.references
    let capture = document.capture
    active.checkpointScene = capture.state.scene
    if let file = try? store.writeFile(chat: chat.id, data: Self.sceneData(capture.state.scene), extension: "json") {
      turn.checkpoint = AgentCheckpoint(sceneFile: file, documentID: capture.documentID)
    }
    turn.undoGroup = active.undoGroup
    let seed = chat.seed
    let userMessage = AgentPrompts.userMessage(text: message.text, references: message.references, images: images,
                                               context: context(for: chat, viewportID: viewportID), seed: seed, graph: graph)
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

  private func prepareLaunch(_ active: Active, chat: AgentChat) throws -> ClaudeLaunch {
    guard let executable = ClaudeCommand.locate(in: environment) else {
      throw AutomationError("claude_missing", "Claude Code was not found. Install it, run claude auth login in Terminal, or set METALGRAPHICS_CLAUDE_EXECUTABLE.")
    }
    guard let bridge = ClaudeCommand.bridgeExecutable(environment: environment) else {
      throw AutomationError("bridge_missing", "The Renderer tool bridge was not found. Set METALGRAPHICS_AGENT_BRIDGE to a built Renderer or MetalGraphicsMCP.")
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mga-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    active.folder = folder
    let socket = folder.appendingPathComponent("t.sock").path
    let token = active.token
    active.server = try AutomationSocketServer(socketPath: socket) { [weak self] request in
      await self?.serve(request, token: token) ?? ["error": ["code": "closed", "message": "Renderer closed."]]
    }
    let config = folder.appendingPathComponent("mcp.json")
    let data = try JSONEncoder().encode(ClaudeCommand.mcpConfig(bridge: bridge, socket: socket, token: token))
    FileManager.default.createFile(atPath: config.path, contents: data, attributes: [.posixPermissions: 0o600])
    let workspace = store.directory.appendingPathComponent("workspace", isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let arguments = ClaudeCommand.arguments(session: chat.sessionID, resume: chat.sessionStarted, model: chat.model,
                                            systemPrompt: AgentPrompts.system, mcpConfig: config, tools: AgentToolHost.names)
    return ClaudeLaunch(executable: executable, arguments: arguments, environment: ClaudeCommand.environment(base: environment),
                        directory: workspace, toolSocket: socket, toolToken: token)
  }

  private func deliverMidTurn(_ message: AgentUserMessage, images: [Data], to active: Active, graph: String? = nil) {
    active.references += message.references
    let chat = store.chat(active.chatID)
    active.transport.send(AgentPrompts.userMessage(text: message.text, references: message.references, images: images,
                                                   context: chat.map { context(for: $0, viewportID: active.viewportID) }, seed: nil,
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
        if !connected { appendBlock(.notice("The Renderer tools did not connect; the agent can only answer from text.", isError: true), to: active) }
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
          let record = AgentToolRecord(callID: id, name: Self.toolName(name), arguments: .null, summary: "",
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
      case .assistant(let blocks):
        reconcile(blocks, in: active)
      case .toolResult(let callID, let isError, let text):
        finishTool(callID, isError: isError, text: text, in: active)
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
        store.updateTurn(active.chatID, turn: active.turnID) { $0.costUSD = result.costUSD }
        finish(active, status: active.stopping ? .stopped : (failed ? .failed : .completed),
               error: message?.isEmpty == false ? message : (failed ? "Claude reported an error." : nil))
      case .other:
        break
      }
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
        let summary = host.summary(Self.toolName(name), input)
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
          appendBlock(.tool(AgentToolRecord(callID: callID, name: Self.toolName(name), arguments: input, summary: summary,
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
  }

  static func toolName(_ name: String) -> String {
    let prefix = "mcp__\(ClaudeCommand.toolServer)__"
    return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
  }

  // MARK: - Tool calls from the bridge

  private func serve(_ request: AutomationValue, token: String) async -> AutomationValue {
    guard let active, request["token"].string == token, !active.finished else {
      return ["error": ["code": "denied", "message": "This turn has ended."]]
    }
    switch request["op"].string {
    case "tools":
      return ["tools": .array(AgentToolHost.mcpTools)]
    case "call":
      let name = request["name"].string ?? ""
      let arguments = request["arguments"]
      let outcome = await call(name, arguments: arguments, in: active)
      return ["content": .array(outcome.content), "isError": .bool(outcome.isError)]
    default:
      return ["error": ["code": "unknown_op", "message": "Unknown request."]]
    }
  }

  private func call(_ name: String, arguments: AutomationValue, in active: Active) async -> AgentToolOutcome {
    guard let definition = AgentToolHost.definition(name) else { return .text("Unknown tool \(name).", isError: true) }
    let callID = await claimCall(name, arguments: arguments, in: active)
    let started = Date()
    let mode = store.chat(active.chatID)?.mode ?? .auto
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
    if definition.effect != .readOnly {
      if mode == .plan {
        return refuse(.denied, "Plan mode: changes are disabled. Investigate with read-only tools and render_view, then call propose_plan.")
      }
      if mode == .ask, !active.allowForTurn {
        let decision = await approval(for: callID, name: name, arguments: arguments, in: active)
        switch decision {
        case .deny: return refuse(.denied, active.stopping ? "The user stopped this turn." : "The user denied this action. Do not retry it; ask or adapt.")
        case .allowForTurn: active.allowForTurn = true
        case .allowOnce: break
        }
        updateTool(callID, in: active) { $0.status = .running }
      }
    }
    let context = AgentToolContext(
      chatID: active.chatID, turnNumber: active.turnNumber, undoGroup: active.undoGroup, viewportID: active.viewportID,
      nextRender: { [weak active] in MainActor.assumeIsolated { active.map { $0.renderCount += 1; return $0.renderCount } ?? 1 } },
      checkpointScene: { [weak active] in MainActor.assumeIsolated { active?.checkpointScene } },
      sentReferences: active.references,
      willEditShader: { [weak self, weak active] file, old in
        MainActor.assumeIsolated {
          guard let self, let active else { return }
          self.store.updateTurn(active.chatID, turn: active.turnID) { turn in
            if turn.checkpoint?.shaders[file] == nil { turn.checkpoint?.shaders[file] = old }
          }
        }
      })
    let outcome = await host.call(name, arguments: arguments, context: context)
    record(outcome, callID: callID, started: started, in: active)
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
    appendBlock(.tool(AgentToolRecord(callID: callID, name: name, arguments: arguments, summary: host.summary(name, arguments),
                                      status: .running, started: Date())), to: active)
    return callID
  }

  private func approval(for callID: String, name: String, arguments: AutomationValue, in active: Active) async -> AgentApprovalDecision {
    let id = UUID()
    let summary = host.summary(name, arguments)
    let title: String
    switch AgentToolHost.definition(name)?.effect {
    case .view: title = "Move the camera?"
    case .files: title = name.hasPrefix("shader") ? "Change the shader?" : "Change scene files?"
    default: title = "Change the scene?"
    }
    updateTool(callID, in: active) { $0.status = .waiting }
    appendBlock(.approval(AgentApprovalRecord(id: id, callID: callID, title: title,
                                              detail: "\(name): \(summary)", decision: nil)), to: active)
    status = "Waiting for your approval"
    let decision = await withCheckedContinuation { continuation in active.approvals[id] = continuation }
    status = nil
    resolveApprovalBlock(id, decision, in: active)
    return decision
  }

  /// The user answered an approval card.
  func decide(_ approvalID: UUID, _ decision: AgentApprovalDecision) {
    guard let active, let continuation = active.approvals.removeValue(forKey: approvalID) else { return }
    continuation.resume(returning: decision)
  }

  /// The pending approval of the running turn, if any.
  var pendingApprovalID: UUID? { active?.approvals.keys.first }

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

  // MARK: - Ending a turn

  /// At quit: the running turn's process is stopped and every chat written.
  func shutDown() {
    if let active, !active.finished {
      active.transport.terminate()
      finish(active, status: .stopped, error: nil)
      cleanUp(active)
    }
    store.flush()
  }

  /// Stops the running turn: the agent's current step is interrupted; changes so far stay.
  func stop() {
    guard let active, !active.finished else { return }
    active.stopping = true
    status = "Stopping…"
    for (_, continuation) in active.approvals { continuation.resume(returning: .deny) }
    active.approvals.removeAll()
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
    for (_, continuation) in active.approvals { continuation.resume(returning: .deny) }
    active.approvals.removeAll()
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
        default: break
        }
      }
      if turnStatus == .stopped { turn.blocks.append(AgentBlockEntry(block: .notice("Stopped. Changes made so far are kept.", isError: false))) }
      if let error { turn.blocks.append(AgentBlockEntry(block: .notice(error, isError: true))) }
      // A turn that changed nothing has nothing to undo.
      if !self.document.agentGroupExists(active.undoGroup) { turn.undoGroup = nil }
    }
    self.active = nil
    self.status = nil
    // The graph as this turn left the app: the next turn's "since your last turn" starts here.
    let graph = host.graph, key = RendererGraph.endKey(active.chatID)
    pendingBaseline = Task { @MainActor in await graph.record(key) }
    active.transport.closeInput()
    store.flush()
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

  // MARK: - Undo, rewind, plans

  func canUndo(_ turn: AgentTurn) -> Bool {
    guard turn.status.isTerminal, !turn.undone, let group = turn.undoGroup else { return false }
    return document.agentGroupIsLatest(group)
  }

  func undo(turn turnID: UUID, chat chatID: UUID) throws {
    guard let turn = store.chat(chatID)?.turns.first(where: { $0.id == turnID }), let group = turn.undoGroup else {
      throw ControllerError.notFound
    }
    guard document.undoAgentGroup(group) else {
      throw AutomationError("undo_unavailable", "The scene changed after this turn; use Edit ▸ Undo or Rewind instead.")
    }
    store.updateTurn(chatID, turn: turnID) { $0.undone = true }
  }

  /// Restores the scene and shaders to how they were before turn `number`, and continues the chat
  /// in a fresh session that knows only the turns before it.
  func rewind(chat chatID: UUID, toBefore number: Int) throws {
    guard active?.chatID != chatID else { throw ControllerError.cannotRewind("Stop the running turn first.") }
    guard let chat = store.chat(chatID), let target = chat.turn(number), !target.rewound else { throw ControllerError.notFound }
    guard let checkpoint = target.checkpoint,
          let data = store.readFile(chat: chatID, name: checkpoint.sceneFile) else {
      throw ControllerError.cannotRewind("This turn has no saved scene to return to.")
    }
    guard checkpoint.documentID == document.capture.documentID else {
      throw ControllerError.cannotRewind("A different scene is open than the one this turn worked on.")
    }
    let scene = try Self.scene(from: data)
    // The oldest text of each shader file edited from this turn on.
    var shaders: [String: String] = [:]
    for turn in chat.turns where turn.number >= number && !turn.rewound {
      for (file, text) in turn.checkpoint?.shaders ?? [:] where shaders[file] == nil { shaders[file] = text }
    }
    for (file, text) in shaders {
      guard let url = AgentShaderFiles.url(file) else { continue }
      if file == "Scene.metal", let device = MTLCreateSystemDefaultDevice() {
        try? SceneShaderLibrary.shared.load(source: text, device: device)
      }
      try text.write(to: url, atomically: true, encoding: .utf8)
    }
    if !shaders.isEmpty { AgentViewers.shared.shaderChanged() }
    try document.agentEdit(group: UUID()) { state in
      state.scene = scene
      state.removeMissingSelection()
    }
    store.update(chatID) { chat in
      for index in chat.turns.indices where chat.turns[index].number >= number {
        chat.turns[index].rewound = true
        chat.turns[index].undoGroup = nil
      }
      let kept = chat.turns.filter { !$0.rewound }
      chat.seed = kept.isEmpty ? nil : AgentPrompts.seed(from: kept)
      chat.sessionID = UUID()
      chat.sessionStarted = false
    }
  }

  /// Runs an accepted plan: switches the chat to Auto and asks the agent to proceed.
  func runPlan(chat chatID: UUID, turn turnID: UUID, block blockID: UUID) async throws {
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

  /// Puts a shader file back as it was before a diff, if it still has the diff's text.
  func revertDiff(chat chatID: UUID, turn turnID: UUID, block blockID: UUID) throws {
    guard let turn = store.chat(chatID)?.turns.first(where: { $0.id == turnID }),
          let entry = turn.blocks.first(where: { $0.id == blockID }), case .diff(let diff) = entry.block else {
      throw ControllerError.notFound
    }
    guard let url = AgentShaderFiles.url(diff.file), let current = try? String(contentsOf: url, encoding: .utf8) else {
      throw AutomationError("shader_unavailable", "The shader file is not available.")
    }
    guard current == diff.newText else {
      throw AutomationError("shader_changed", "\(diff.file) changed after this edit. Revert the later edits first.")
    }
    if diff.file == "Scene.metal", let device = MTLCreateSystemDefaultDevice() {
      try SceneShaderLibrary.shared.load(source: diff.oldText, device: device)
    }
    try diff.oldText.write(to: url, atomically: true, encoding: .utf8)
    AgentViewers.shared.shaderChanged()
    store.updateTurn(chatID, turn: turnID) { turn in
      guard let index = turn.blocks.firstIndex(where: { $0.id == blockID }), case .diff(var record) = turn.blocks[index].block else { return }
      record.reverted = true
      turn.blocks[index].block = .diff(record)
    }
  }

  func setMode(_ mode: AgentMode, chat chatID: UUID) {
    store.update(chatID) { $0.mode = mode }
  }

  func setModel(_ model: String?, chat chatID: UUID) {
    store.update(chatID) { $0.model = model?.isEmpty == true ? nil : model }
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

  // MARK: - Scene snapshots

  static func sceneData(_ scene: RenderScene) -> Data {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("checkpoint-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    guard (try? scene.save(to: url)) != nil, let data = try? Data(contentsOf: url) else { return Data() }
    return data
  }

  static func scene(from data: Data) throws -> RenderScene {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("checkpoint-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try data.write(to: url)
    return try RenderScene.load(from: url)
  }
}
