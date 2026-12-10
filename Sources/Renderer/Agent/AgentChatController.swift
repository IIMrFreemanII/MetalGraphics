import Foundation
import Metal
import MetalGraphicsAutomation
import MetalGraphicsRendering

/// The Renderer's chat agent: the shared `AgentSession` (MetalGraphicsAgent) run with the
/// Renderer's tools, scene checkpoints and undo groups. Isolated: no built-in tools, no project
/// settings. The API is the session's, kept here so the panel, automation and tests read as before.
@MainActor
final class AgentChatController {
  static let shared = AgentChatController()

  typealias Draft = AgentSession.Draft
  typealias ControllerError = AgentSession.SessionError

  let store: AgentChatStore
  let document: SceneDocument
  let cameras: RendererCameras
  let host: AgentToolHost
  private let agentHost: RendererAgentHost
  let session: AgentSession

  var transportFactory: AgentTransportFactory {
    get { session.transportFactory }
    set { session.transportFactory = newValue }
  }
  var environment: [String: String] {
    get { session.environment }
    set { session.environment = newValue }
  }
  /// The live status line of the running turn ("Requesting…", "Retrying 2/10…").
  var status: String? { session.status }

  nonisolated static let maxImagesPerMessage = AgentSession.maxImagesPerMessage
  nonisolated static let maxSnapshotBytes = AgentSession.maxSnapshotBytes

  init(store: AgentChatStore = .shared, document: SceneDocument = .shared, cameras: RendererCameras = .shared,
       environment: [String: String] = ProcessInfo.processInfo.environment,
       transportFactory: @escaping AgentTransportFactory = { ClaudeCLITransport() }) {
    self.store = store
    self.document = document
    self.cameras = cameras
    host = AgentToolHost(document: document, cameras: cameras, store: store)
    agentHost = RendererAgentHost(document: document, cameras: cameras, store: store, tools: host)
    session = AgentSession(store: store, host: agentHost, environment: environment, transportFactory: transportFactory)
  }

  var isRunning: Bool { session.isRunning }
  var runningChatID: UUID? { session.runningChatID }
  var pendingApprovalID: UUID? { session.pendingApprovalID }

  func send(_ draft: Draft, chat chatID: UUID) async throws { try await session.send(draft, chat: chatID) }
  func decide(_ approvalID: UUID, _ decision: AgentApprovalDecision) { session.decide(approvalID, decision) }
  func shutDown() { session.shutDown() }
  func stop() { session.stop() }
  func canUndo(_ turn: AgentTurn) -> Bool { session.canUndo(turn) }
  func undo(turn turnID: UUID, chat chatID: UUID) throws { try session.undo(turn: turnID, chat: chatID) }
  func rewind(chat chatID: UUID, toBefore number: Int) throws { try session.rewind(chat: chatID, toBefore: number) }
  func runPlan(chat chatID: UUID, turn turnID: UUID, block blockID: UUID) async throws {
    try await session.runPlan(chat: chatID, turn: turnID, block: blockID)
  }
  func revertDiff(chat chatID: UUID, turn turnID: UUID, block blockID: UUID) throws {
    try session.revertDiff(chat: chatID, turn: turnID, block: blockID)
  }
  func setMode(_ mode: AgentMode, chat chatID: UUID) { session.setMode(mode, chat: chatID) }
  func setModel(_ model: String?, chat chatID: UUID) { session.setModel(model, chat: chatID) }
  func setEffort(_ effort: AgentEffort?, chat chatID: UUID) { session.setEffort(effort, chat: chatID) }

  nonisolated static func toolName(_ name: String) -> String { RendererAgentHost.profile.localName(name) }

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

/// What the shared session needs from the Renderer: its tools, the `<context>` block, scene
/// checkpoints, undo groups, rewind and shader diffs.
@MainActor
final class RendererAgentHost: AgentSessionHost {
  nonisolated static let profile = AgentLaunchProfile(toolServer: "renderer")

  let document: SceneDocument
  let cameras: RendererCameras
  let store: AgentChatStore
  let tools: AgentToolHost

  init(document: SceneDocument, cameras: RendererCameras, store: AgentChatStore, tools: AgentToolHost) {
    self.document = document
    self.cameras = cameras
    self.store = store
    self.tools = tools
  }

  var appName: String { "Renderer" }
  var launchProfile: AgentLaunchProfile { Self.profile }
  var systemPrompt: String { AgentPrompts.system }
  var catalog: AgentToolCatalog { AgentToolHost.catalog }
  var graph: AppGraphSession? { tools.graph }

  func turnContext(chat: AgentChat, turn: AgentTurnInfo?) -> AutomationValue {
    let capture = document.capture
    return ["mode": .string(chat.mode.rawValue), "turn": .number(Double(chat.nextTurnNumber)),
            "documentRevision": .number(Double(capture.revision)),
            "objects": .number(Double(capture.state.scene.objects.count)),
            "lights": .number(Double(capture.state.scene.lights.count)),
            "activeViewport": turn?.scope.map { .string(AgentReference.viewport($0).uri) } ?? .null,
            "file": capture.url.map { .string($0.lastPathComponent) } ?? .null]
  }

  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?) {
    await AgentReferenceResolver(document: document, cameras: cameras, store: store).snapshot(reference, chat: chat)
  }

  func summary(_ tool: String, _ arguments: AutomationValue) -> String { tools.summary(tool, arguments) }

  var sweepTemplates: [AgentSweepTemplate] {
    [AgentSweepTemplate(
      id: "objects-look", title: "Every object's look",
      prompt: "For each object below, inspect its material and lighting with scene_inspect and render_view, and report what reads poorly.", batch: 5)]
  }

  func sweepItems(template id: String) -> [AgentReference] {
    guard id == "objects-look" else { return [] }
    return document.capture.state.scene.objects.map { AgentReference.object($0.id) }
  }

  /// A render is expected after a shader or the scene (an object or a light) changed.
  func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] {
    Self.rules(changedFiles: changedFiles, items: items)
  }

  nonisolated static func rules(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] {
    let shader = changedFiles.contains { $0.contains("/Shaders/") || $0.hasSuffix(".metal") }
    let scene = items.contains { $0.kind == .object || $0.kind == .light }
    guard shader || scene else { return [] }
    return [.init(tool: "render_view", title: "Render", reason: "the scene or a shader changed", arguments: [:])]
  }

  func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String {
    if let title = AgentUITools.approvalTitle(tool, arguments) { return title }
    return switch AgentToolHost.definition(tool)?.effect {
    case .view: "Move the camera?"
    case .files: tool.hasPrefix("shader") ? "Change the shader?" : "Change scene files?"
    default: "Change the scene?"
    }
  }

  func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint? {
    turn.scope = cameras.contextSnapshot["viewportID"].string
    let capture = document.capture
    turn.appState = capture.state.scene
    guard let file = try? store.writeFile(chat: turn.chatID, data: AgentChatController.sceneData(capture.state.scene), extension: "json") else {
      return nil
    }
    return AgentCheckpoint(sceneFile: file, documentID: capture.documentID)
  }

  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome {
    if let logs = AgentLogCapture.shared.call(tool, arguments, chatID: turn.chatID, turnStart: turn.started) { return logs }
    let context = AgentToolContext(
      chatID: turn.chatID, turnNumber: turn.turnNumber, undoGroup: turn.undoGroup, viewportID: turn.scope,
      nextRender: { [weak turn] in MainActor.assumeIsolated { turn?.nextImage() ?? 1 } },
      checkpointScene: { [weak turn] in MainActor.assumeIsolated { turn?.appState as? RenderScene } },
      sentReferences: turn.references,
      willEditShader: { [weak turn] file, old in MainActor.assumeIsolated { turn?.willEditFile(file, old) } })
    return await tools.call(tool, arguments: arguments, context: context)
  }

  func endTurn(_ turn: AgentTurnInfo, status: AgentTurnStatus) -> Bool { document.agentGroupExists(turn.undoGroup) }
  func canUndo(group: UUID) -> Bool { document.agentGroupIsLatest(group) }
  func undo(group: UUID) -> Bool { document.undoAgentGroup(group) }

  /// `state_snapshot`: the scene, as its file would hold it.
  func captureState() throws -> AutomationValue {
    let data = AgentChatController.sceneData(document.capture.state.scene)
    guard !data.isEmpty else { throw AutomationError("snapshot_failed", "The scene could not be saved.") }
    return ["scene": try JSONDecoder().decode(AutomationValue.self, from: data), "objects": .number(Double(document.capture.state.scene.objects.count))]
  }

  /// Puts a snapshot's scene back, as one step of the turn's undo group.
  func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws {
    let scene = try AgentChatController.scene(from: JSONEncoder().encode(state["scene"]))
    try document.agentEdit(group: turn.undoGroup) { current in
      current.scene = scene
      current.removeMissingSelection()
    }
  }

  /// Restores the scene and shaders to how they were before turn `number`.
  func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {
    guard let data = store.readFile(chat: chat.id, name: checkpoint.sceneFile) else {
      throw AgentSession.SessionError.cannotRewind("This turn has no saved scene to return to.")
    }
    guard checkpoint.documentID == document.capture.documentID else {
      throw AgentSession.SessionError.cannotRewind("A different scene is open than the one this turn worked on.")
    }
    let scene = try AgentChatController.scene(from: data)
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
  }

  /// Puts a shader file back as it was before a diff, if it still has the diff's text.
  func revertDiff(_ diff: AgentDiffRecord) throws {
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
  }
}
