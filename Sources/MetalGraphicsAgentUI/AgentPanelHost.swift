import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// Whether an item a chip names still looks the way it did.
public enum AgentChipState: Equatable, Sendable {
  case normal
  case renamed(previous: String)
  /// The note says which turn deleted it, if one did.
  case deleted(note: String, turn: Int?)
}

/// How a reference chip looks: its letter and hue, its label and whether its item was renamed or deleted.
public struct AgentChipDisplay: Equatable, Sendable {
  public var letter: String
  public var hue: ThemeHue
  public var label: String
  public var state: AgentChipState

  public init(letter: String, hue: ThemeHue, label: String, state: AgentChipState = .normal) {
    self.letter = letter
    self.hue = hue
    self.label = label
    self.state = state
  }
}

/// One row of the @ popup and the reference it inserts.
public struct AgentReferenceCandidate: Sendable {
  public var item: MentionItem
  public var reference: AgentReference

  public init(item: MentionItem, reference: AgentReference) {
    self.item = item
    self.reference = reference
  }
}

/// What an empty chat shows in place of the transcript: a title, a line on what the agent can do,
/// starter prompts (a prompt fills the composer, never sends) and a hint.
public struct AgentEmptyContent: Equatable, Sendable {
  public var title: String
  public var detail: String
  public var prompts: [String]
  public var caption: String

  public init(title: String, detail: String, prompts: [String], caption: String) {
    self.title = title
    self.detail = detail
    self.prompts = prompts
    self.caption = caption
  }

  public static let generic = AgentEmptyContent(
    title: "Chat with Claude", detail: "Ask for changes; Claude edits the app and checks the result.", prompts: [],
    caption: "Type @ to reference items · \(AgentMode.plan.title) mode asks before changing anything")
}

/// What the chat panel needs from the app it runs in. The panel runs on its window's thread, so
/// every hook but `session` is nonisolated and answers from thread-safe state; `session` is read on the
/// main actor.
public protocol AgentPanelHost: AnyObject, Sendable {
  /// The agent the panel drives: send, stop, decide, undo, rewind…
  @MainActor var session: AgentSession { get }
  /// The chats the panel shows (the session's own store).
  var store: AgentChatStore { get }
  /// How a chip looks: letter, hue, label, and whether its item was renamed or deleted. `sentLabel` is the
  /// label the chip had when it was sent.
  func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay
  /// Clicking a chip of an app kind (the panel itself handles `.turn` and `.tool`: scroll and expand).
  func open(_ reference: AgentReference, chat: AgentChat?)
  /// Hovering a chip (nil: the hover ended).
  func highlight(_ reference: AgentReference?)
  /// The @ popup's candidates for a query.
  func referenceCandidates(query: String, chat: AgentChat) -> [AgentReferenceCandidate]
  /// A bar shown above the composer (Renderer: the selection bar), or nil. `insert` puts chips for
  /// references in the composer.
  func makeSelectionBar(insert: @escaping @Sendable ([AgentReference]) -> Void) -> UIElement?
  /// Changes of the app's own state (a document edit) that chips, the empty state and the transcript's links
  /// follow. nil when nothing in the app can rename or delete what a chip names.
  var changes: ModelObservers? { get }
  /// What an empty chat shows, read again on every change.
  func emptyContent() -> AgentEmptyContent
  /// Whether the turn's changes can still be undone as one step.
  func canUndo(_ turn: AgentTurn) -> Bool
  /// Whether the composer shows a Pick button, and its tooltip.
  var pickHelp: String? { get }
  /// The titles of the app's agent actions for these items (e.g. "Fix with Claude" on a failed check).
  func actionTitles(for references: [AgentReference]) -> [String]
  /// Runs the action of that title on the items.
  func performAction(_ title: String, on references: [AgentReference])
  /// The other connected apps a chat can also use (the Agent app); empty elsewhere. Read on the window thread.
  var attachableApps: [String] { get }
  /// Attaches or detaches an app for a chat's turns. Called from the window thread; the host hops to the main actor.
  func setAttached(_ app: String, _ on: Bool, chat: UUID)
  /// The app's sweep templates (the `/sweep` entries), read on the window thread.
  var sweepTemplates: [(id: String, title: String)] { get }
  /// Starts the template's sweep over its items, in a chat of its own (throws when it cannot start).
  @MainActor func startSweep(template: String) throws
  /// Pauses, resumes or cancels the run of that id.
  @MainActor func pauseSweep(_ id: UUID)
  @MainActor func resumeSweep(_ id: UUID)
  @MainActor func cancelSweep(_ id: UUID)
}

extension AgentPanelHost {
  public func display(_ reference: AgentReference, chat: AgentChat?) -> AgentChipDisplay {
    display(reference, chat: chat, sentLabel: nil)
  }
  public func open(_ reference: AgentReference, chat: AgentChat?) {}
  public func highlight(_ reference: AgentReference?) {}
  public func referenceCandidates(query: String, chat: AgentChat) -> [AgentReferenceCandidate] { [] }
  public func makeSelectionBar(insert: @escaping @Sendable ([AgentReference]) -> Void) -> UIElement? { nil }
  public var changes: ModelObservers? { nil }
  public func emptyContent() -> AgentEmptyContent { .generic }
  public func canUndo(_ turn: AgentTurn) -> Bool { turn.status.isTerminal && !turn.undone && turn.undoGroup != nil }
  public var pickHelp: String? { nil }
  public func actionTitles(for references: [AgentReference]) -> [String] { [] }
  public func performAction(_ title: String, on references: [AgentReference]) {}
  public var attachableApps: [String] { [] }
  public func setAttached(_ app: String, _ on: Bool, chat: UUID) {}
  public var sweepTemplates: [(id: String, title: String)] { [] }
  @MainActor public func startSweep(template: String) throws {}
  @MainActor public func pauseSweep(_ id: UUID) {}
  @MainActor public func resumeSweep(_ id: UUID) {}
  @MainActor public func cancelSweep(_ id: UUID) {}
}
