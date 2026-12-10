import CoreGraphics
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import simd

/// The inline edit in place: which item it is on, the hidden chat its turn runs in, and the prompt's
/// state read from that chat (running, a proposal waiting, accepted or rejected). Written on the main
/// actor; the canvas's inline layer reads it on its window's thread. Nothing draws while it is closed.
final class StorybookInlineEdit: @unchecked Sendable {
  static let shared = StorybookInlineEdit()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var target: AgentReference?
  private var chat: UUID?
  private var shown: InlinePromptState = .idle
  private var observing = false
  /// While the Agent app drives the Storybook, the edit runs there: its id on the link.
  private var remote: String?

  /// The agent link when the edit runs in the Agent app: while it is attached, or when it is
  /// served and asks an Agent app to open (the edit is queued for it, which takes it on attach).
  @MainActor private var attachedLink: AgentLinkServer? {
    let link = StorybookAgent.shared.session.link
    if link.attached { return link }
    return link.isServing && link.openAgentApp?() == true ? link : nil
  }

  /// The item the prompt is open on, or nil when it is closed.
  var reference: AgentReference? { lock.withLock { target } }
  /// The hidden chat of the edit, once sent.
  var chatID: UUID? { lock.withLock { chat } }
  var state: InlinePromptState { lock.withLock { shown } }

  /// Opens the prompt on `reference` (a fresh edit), or closes it with nil.
  @MainActor func open(_ reference: AgentReference?) {
    lock.withLock {
      target = reference
      chat = nil
      shown = .idle
      remote = nil
    }
    if let reference, reference.kind == .canvas { StorybookCanvasHighlight.shared.set(reference) }
    if reference == nil { StorybookCanvasHighlight.shared.set(nil) }
    observeStore()
    changes.notify()
  }

  /// Sends the instruction: the turn runs in a hidden chat whose changes are proposed, not made.
  @MainActor func send(_ text: String) async throws {
    guard let reference else { throw AutomationError("no_inline_edit", "Open an inline edit on an item first.") }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw AutomationError.invalid("text must not be empty.") }
    lock.withLock { shown = .running(status: nil) }
    changes.notify()
    if let link = attachedLink {
      let id = UUID().uuidString
      lock.withLock { remote = id }
      link.queue(["kind": "inline", "id": .string(id), "uri": .string(reference.uri), "text": .string(trimmed)])
      return
    }
    do {
      let id = try await StorybookAgent.shared.session.startInline(text: trimmed, reference: reference)
      lock.withLock { chat = id }
      recompute()
    } catch {
      lock.withLock { shown = .idle }
      changes.notify()
      throw error
    }
  }

  @MainActor func stop() {
    if let id = lock.withLock({ remote }), let link = attachedLink {
      link.queue(["kind": "inlineStop", "id": .string(id)])
      return
    }
    StorybookAgent.shared.session.stop()
  }

  /// Accepts or rejects the proposal: accepting applies it (a source edit is hot-reloaded).
  @MainActor func resolve(accept: Bool) throws {
    if let id = lock.withLock({ remote }) {
      guard case .proposal = state, let link = attachedLink else {
        throw AutomationError("no_proposal", "The inline edit has no proposal waiting.")
      }
      link.queue(["kind": "inlineResolve", "id": .string(id), "accept": .bool(accept)])
      return
    }
    let session = StorybookAgent.shared.session
    guard let chat = chatID, let pending = session.pendingChange(chat: chat) else {
      throw AutomationError("no_proposal", "The inline edit has no proposal waiting.")
    }
    try session.resolveChange(pending.change.id, accept: accept, chat: chat)
    recompute()
  }

  /// Continues in the chat, which is the Agent app's: the item goes to its composer (it takes the
  /// inbox over the agent link) and the prompt closes. The hidden inline chat is left as it was.
  @MainActor func openInChat() {
    if let reference { AgentComposerInbox.shared.insert([reference]) }
    open(nil)
  }

  @MainActor private func observeStore() {
    let start = lock.withLock { () -> Bool in
      defer { observing = true }
      return !observing
    }
    guard start else { return }
    StorybookAgent.shared.store.observers.observe { [weak self] in
      Task { @MainActor [weak self] in self?.recompute() }
    }
  }

  /// The prompt's state from the hidden chat: running while its turn runs, then the proposal, then
  /// what the user answered.
  /// The Agent app's report of the edit it runs for this prompt (`agent.inline.update`).
  @MainActor func remoteUpdate(_ value: AutomationValue) {
    guard let id = value["id"].string, id == lock.withLock({ remote }) else { return }
    let next: InlinePromptState
    switch value["state"].string {
    case "running": next = .running(status: value["status"].string)
    case "proposal":
      guard let change = try? AgentLinkWire.decode(AgentChangeProposal.self, value["change"]) else { return }
      next = .proposal(Self.proposal(change))
    case "accepted": next = .resolved(accepted: true)
    case "rejected": next = .resolved(accepted: false)
    default: next = .idle
    }
    let changed = lock.withLock { () -> Bool in
      guard shown != next else { return false }
      shown = next
      return true
    }
    if changed { changes.notify() }
  }

  @MainActor func recompute() {
    guard lock.withLock({ remote }) == nil else { return }
    guard let chat = chatID else { return }
    let session = StorybookAgent.shared.session
    let next: InlinePromptState
    if session.runningChatID == chat {
      next = .running(status: session.status)
    } else if let pending = session.pendingChange(chat: chat) {
      next = .proposal(Self.proposal(pending.change))
    } else if let last = session.store.chat(chat)?.turns.last?.changes.last, last.state != .pending {
      next = .resolved(accepted: last.state == .accepted)
    } else if session.store.chat(chat)?.turns.last?.status.isTerminal == true {
      next = .idle
    } else {
      next = .running(status: session.status)
    }
    let changed = lock.withLock { () -> Bool in
      guard shown != next else { return false }
      shown = next
      return true
    }
    if changed { changes.notify() }
  }

  /// A source change previews as a diff; anything else as values from and to.
  static func proposal(_ change: AgentChangeProposal) -> InlineProposal {
    let preview = change.preview
    if let file = preview["file"].string, let old = preview["old"].string, let new = preview["new"].string {
      return .diff(file: file, old: old, new: new)
    }
    let before = preview["before"].object ?? [:]
    let after = preview["after"].object ?? [:]
    let rows = Set(before.keys).union(after.keys).sorted().map { key in
      InlineValueRow(name: key, before: text(before[key]), after: text(after[key]))
    }
    return .values(title: preview["title"].string ?? change.summary, rows: rows)
  }

  private static func text(_ value: AutomationValue?) -> String {
    guard let value, value != .null else { return "—" }
    if let string = value.string { return string }
    return AgentPrompts.encode(value) ?? "—"
  }

  /// `storybook.inspect`'s `inline`.
  var inspectValue: AutomationValue {
    guard let reference else { return .null }
    let state: String
    switch self.state {
    case .idle: state = "idle"
    case .running: state = "running"
    case .proposal: state = "proposal"
    case .resolved(let accepted): state = accepted ? "accepted" : "rejected"
    }
    return ["uri": .string(reference.uri), "state": .string(state), "chatID": chatID.map { .string($0.uuidString) } ?? .null]
  }
}

/// The inline prompt over the canvas: an `InlinePrompt` anchored under the node it edits (top left
/// of the canvas for other items), with a Close button. Idle (no edit open) its child is empty.
final class InlineEditLayer: SingleChildElement {
  static let layerID = "storybook.canvas.inline"
  private unowned let area: UIElement
  private weak var context: UIContext?
  private var prompt: InlinePrompt?
  private var anchoredOn: AgentReference?

  init(area: UIElement) {
    self.area = area
    super.init()
    self.child = EmptyElement()
  }

  override func mount(_ context: UIContext) {
    self.context = context
    StorybookInlineEdit.shared.changes.add(self, token: 0)
    self.refresh(context)
  }

  override func unmount(_ context: UIContext) {
    StorybookInlineEdit.shared.changes.remove(self)
    self.context = nil
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context = self.context else { return }
    self.refresh(context)
  }

  private func refresh(_ context: UIContext) {
    let edit = StorybookInlineEdit.shared
    guard let reference = edit.reference else {
      if self.prompt != nil {
        self.prompt = nil
        self.anchoredOn = nil
        self.setChild(EmptyElement(), context)
      }
      return
    }
    if let prompt, anchoredOn == reference {
      prompt.setState(edit.state, context)
      return
    }
    context.afterLayout { [weak self] in
      guard let self, let context = self.context else { return }
      self.build(reference, context)
    }
  }

  private func build(_ reference: AgentReference, _ context: UIContext) {
    let prompt = InlinePrompt(
      onSend: { text in Task { @MainActor in try? await StorybookInlineEdit.shared.send(text) } },
      onStop: { Task { @MainActor in StorybookInlineEdit.shared.stop() } },
      onAccept: { Task { @MainActor in try? StorybookInlineEdit.shared.resolve(accept: true) } },
      onReject: { Task { @MainActor in try? StorybookInlineEdit.shared.resolve(accept: false) } },
      onOpenInChat: { Task { @MainActor in StorybookInlineEdit.shared.openInChat() } })
    self.prompt = prompt
    self.anchoredOn = reference
    let close = Button("Close") { Task { @MainActor in StorybookInlineEdit.shared.open(nil) } }.buttonStyle(.borderless)
    let at = self.anchor(for: reference)
    let body = VStack(alignment: .trailing, spacing: 2) {
      close
      prompt.frame(maxWidth: InlinePromptMetrics.maxWidth)
    }
    .padding(Inset(left: at.x, top: at.y, right: 0, bottom: 0))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    self.setChild(IDElement(Self.layerID) { body }, context)
    prompt.setState(StorybookInlineEdit.shared.state, context)
  }

  /// Under the node a canvas reference names, kept inside the canvas; else near the top left.
  private func anchor(for reference: AgentReference) -> float2 {
    let margin: Float = 12
    let origin = ElementGeometry.ownRect(of: self.area)?.origin ?? .zero
    let size = ElementGeometry.ownRect(of: self.area)?.size ?? float2(InlinePromptMetrics.maxWidth + 2 * margin, 200)
    guard reference.kind == .canvas, let root = StoryFrame.shown, root.mounted,
          let path = StorybookPanelHost.canvasPath(reference),
          let element = StorybookCanvas.node(at: path, under: root), let rect = StorybookCanvas.bounds(of: element) else {
      return float2(margin, margin)
    }
    let x = min(max(rect.origin.x - origin.x, margin), max(margin, size.x - InlinePromptMetrics.maxWidth - margin))
    let y = min(rect.origin.y - origin.y + rect.size.y + 6, max(margin, size.y - 160))
    return float2(x, max(margin, y))
  }
}
