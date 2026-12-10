import AppGraph
import Foundation
import MetalGraphicsAutomationProtocol

/// What one turn is, as the app's tools see it.
@MainActor
public final class AgentTurnInfo {
  public let chatID: UUID
  public let turnID: UUID
  public let turnNumber: Int
  /// Every change of the turn goes into this undo group: one Command-Z for the turn.
  public let undoGroup: UUID
  public let mode: AgentMode
  /// A hidden inline-edit chat: changes are proposed, not made.
  public let isInline: Bool
  /// Where the user was when they sent the message (Renderer: the viewport they last used).
  public var scope: String?
  /// The references of the turn's messages, for `ref_read`'s "what changed since".
  public internal(set) var references: [AgentReferenceSnapshot] = []
  /// The app's own state as the turn began (Renderer: the scene, for Before / After).
  public var appState: Any?
  /// When the turn began (`app_logs` since turn_start).
  public let started = Date()
  /// The user stopped the turn: a tool that runs a long process (a build, tests) ends it.
  public internal(set) var isStopping = false
  /// Records a file's old text the first time the turn edits it, for Undo turn and Rewind.
  public internal(set) var willEditFile: (_ key: String, _ oldText: String) -> Void = { _, _ in }
  private var imageCount = 0
  private var checkCount = 0

  init(chatID: UUID, turnID: UUID, turnNumber: Int, undoGroup: UUID = UUID(), mode: AgentMode, isInline: Bool) {
    self.chatID = chatID
    self.turnID = turnID
    self.turnNumber = turnNumber
    self.undoGroup = undoGroup
    self.mode = mode
    self.isInline = isInline
  }

  /// The turn's next image (render) number.
  public func nextImage() -> Int {
    imageCount += 1
    return imageCount
  }

  /// The turn's next check number.
  public func nextCheck() -> Int {
    checkCount += 1
    return checkCount
  }
}

/// What an app gives the agent session: its launch profile, prompt and tools, and the hooks that
/// tie turns to its own model (checkpoints, undo, rewind, inline changes). Everything is on the
/// main actor; none of it takes a UI type.
@MainActor
public protocol AgentSessionHost: AnyObject {
  /// The app's executable name: the tool bridge is the app itself (`<App> --agent-tool-bridge`).
  var appName: String { get }
  var launchProfile: AgentLaunchProfile { get }
  var systemPrompt: String { get }
  /// The app's tools, the module's core tools among them (the session runs graph_*, update_plan,
  /// propose_plan and propose_change itself).
  var catalog: AgentToolCatalog { get }
  /// The live app graph, or nil when the app has none.
  var graph: AppGraphSession? { get }

  /// The `<context>` block of a message.
  func turnContext(chat: AgentChat, turn: AgentTurnInfo?) -> AutomationValue
  /// A reference as it is now, for the `<references>` block, and its image if it has one.
  func snapshot(_ reference: AgentReference, chat: AgentChat) async -> (AgentReferenceSnapshot, Data?)
  /// A one-line description of a call for its card.
  func summary(_ tool: String, _ arguments: AutomationValue) -> String
  /// The question an approval card asks for one of the app's tools.
  func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String

  /// A turn begins: set its scope and app state, and return what Rewind restores (nil: nothing).
  func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint?
  func call(_ tool: String, arguments: AutomationValue, turn: AgentTurnInfo) async -> AgentToolOutcome
  /// The turn ended. Returns whether its undo group changed the app.
  func endTurn(_ turn: AgentTurnInfo, status: AgentTurnStatus) -> Bool
  /// Whether this undo group is still the app's latest, and undoing it.
  func canUndo(group: UUID) -> Bool
  func undo(group: UUID) -> Bool
  /// Restores the app's own state (not files: the session restores those) to a checkpoint.
  func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws
  func revertDiff(_ diff: AgentDiffRecord) throws

  /// Checks a proposed change of one of the app's kinds and returns what the panel previews.
  func previewChange(kind: String, arguments: AutomationValue) throws -> AutomationValue
  /// Applies an accepted change, as one undo step.
  func applyChange(_ change: AgentChangeProposal) throws

  /// The project root for built-in file tools; files outside it are refused.
  var projectRoot: URL? { get }

  /// The app's state as `state_snapshot` keeps it (Storybook: the story, args and appearance;
  /// Renderer: the scene), and putting one back, as one undo step of the turn.
  func captureState() throws -> AutomationValue
  func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws

  /// The graph as the session uses it: a summary since a recorded key, recording one, and the
  /// `graph_*` tools. Default: the host's `graph`; a remote host forwards them.
  func graphSummary(since key: String?, label: String) async -> String?
  func graphRecord(_ key: String) async
  func graphTool(_ name: String, _ arguments: AutomationValue, chatID: UUID) async throws -> AgentToolOutcome

  /// The checks the app's rules expect for what a turn changed (files by path from the project
  /// root, and the items its tools touched); the turn summary lists those it did not run.
  func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected]

  /// The app's saved sweeps (a prompt run over many items), and the items of one of them now.
  var sweepTemplates: [AgentSweepTemplate] { get }
  func sweepItems(template id: String) -> [AgentReference]
}

public extension AgentSessionHost {
  var graph: AppGraphSession? { nil }
  var projectRoot: URL? { launchProfile.projectRoot }
  func turnContext(chat: AgentChat, turn: AgentTurnInfo?) -> AutomationValue {
    ["mode": .string(chat.mode.rawValue), "turn": .number(Double(chat.nextTurnNumber))]
  }
  func expectedChecks(changedFiles: [String], items: [AgentReference]) -> [AgentTurnSummary.Expected] { [] }
  var sweepTemplates: [AgentSweepTemplate] { [] }
  func sweepItems(template id: String) -> [AgentReference] { [] }
  func summary(_ tool: String, _ arguments: AutomationValue) -> String { "" }
  func approvalTitle(_ tool: String, _ arguments: AutomationValue) -> String { "Allow \(tool)?" }
  func beginTurn(_ turn: AgentTurnInfo, store: AgentChatStore) -> AgentCheckpoint? { nil }
  func endTurn(_ turn: AgentTurnInfo, status: AgentTurnStatus) -> Bool { false }
  func canUndo(group: UUID) -> Bool { false }
  func undo(group: UUID) -> Bool { false }
  func rewind(chat: AgentChat, to checkpoint: AgentCheckpoint, fromTurn number: Int) throws {}
  func revertDiff(_ diff: AgentDiffRecord) throws {
    throw AutomationError("unsupported", "This app cannot revert that diff.")
  }
  func previewChange(kind: String, arguments: AutomationValue) throws -> AutomationValue {
    throw AutomationError("unsupported_change", "This app has no \(kind) changes.")
  }
  func applyChange(_ change: AgentChangeProposal) throws {
    throw AutomationError("unsupported_change", "This app has no \(change.kind) changes.")
  }
  func captureState() throws -> AutomationValue {
    throw AutomationError("unsupported", "This app cannot take snapshots of its state.")
  }
  func graphSummary(since key: String?, label: String) async -> String? {
    await graph?.summary(since: key, label: label)
  }
  func graphRecord(_ key: String) async { await graph?.record(key) }
  func graphTool(_ name: String, _ arguments: AutomationValue, chatID: UUID) async throws -> AgentToolOutcome {
    guard let graph else { return .text("This app has no graph.", isError: true) }
    return try await AgentCoreTools.graphTool(name, arguments, graph: graph, chatID: chatID)
  }
  func restoreState(_ state: AutomationValue, turn: AgentTurnInfo) throws {
    throw AutomationError("unsupported", "This app cannot restore snapshots of its state.")
  }
}
