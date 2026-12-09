import Foundation
import simd

/// Where an `InlinePrompt` is in its round trip with the agent.
public enum InlinePromptState: Equatable, Sendable {
  /// The field and Send.
  case idle
  /// The field is locked; a spinner, what the agent is doing, if it says, and Stop.
  case running(status: String?)
  /// The change the agent proposes, with Accept, Reject and Open in Chat.
  case proposal(InlineProposal)
  /// The answer, "Accepted" or "Rejected", and the field cleared for a follow-up.
  case resolved(accepted: Bool)
}

/// One property a proposal changes, from `before` to `after`.
public struct InlineValueRow: Equatable, Sendable {
  public var name: String
  public var before: String
  public var after: String

  public init(name: String, before: String, after: String) {
    self.name = name
    self.before = before
    self.after = after
  }
}

/// The change an `InlinePrompt` proposes.
public enum InlineProposal: Equatable, Sendable {
  /// A source edit, drawn as a `DiffView` of `old` against `new`.
  case diff(file: String, old: String, new: String)
  /// Values of an object, each from what it is to what it would be.
  case values(title: String, rows: [InlineValueRow])
}

/// An `InlinePrompt`'s sizes, type and colours.
public enum InlinePromptMetrics {
  public static let maxWidth: Float = 360
  public static let padding: Float = 8
  public static let spacing: Float = 8
  public static let buttonSpacing: Float = 6
  public static let borderWidth: Float = 0.5
  public static let spinnerSide: Float = 14
  /// A proposed diff shows this many lines and a button for the rest.
  public static let maxDiffLines = 12
  public static let valuesPadding: Float = 8
  public static let valuesSpacing: Float = 4
  public static let valueGap: Float = 6
  public static let shadowRadius: Float = 12
  public static let shadowY: Float = 6
  public static let material: ThemeMaterial = .popover
  public static var radius: Float { Theme.current.radii.lg }
  public static var innerRadius: Float { Theme.current.radii.md }
  public static var titleFont: TextFont { Theme.current.typography.headline }
  public static var textFont: TextFont { Theme.current.typography.callout }
  public static let statusColor: float4 = .secondaryLabel
  public static let beforeColor: float4 = .secondaryLabel
  public static let afterColor: float4 = .label
  public static let valuesFill: float4 = .card
  public static let valuesBorder: float4 = .border
  public static let borderColor: float4 = .separator

  /// What a resolved prompt says.
  public static func resolvedText(accepted: Bool) -> String { accepted ? "Accepted" : "Rejected" }
}

/// A small frosted-glass popover for editing in place with an agent, drawn on the item it is
/// about: a one-line instruction and Send; while the agent works, a spinner and Stop; then the
/// change it proposes, as a diff or as values from and to, with Accept, Reject and Open in Chat;
/// last, what was answered, with the field cleared for a follow-up. Not in SwiftUI.
///
///     let prompt = InlinePrompt(onSend: { instruction in agent.edit(selection, instruction) })
///     prompt.setState(.running(status: "Reading Scene.metal"), context)
///     prompt.setState(.proposal(.diff(file: "Scene.metal", old: before, new: after)), context)
public final class InlinePrompt : SingleChildElement {
  public private(set) var state: InlinePromptState
  /// What the field holds.
  public private(set) var text: String = ""
  public var onSend: (String) -> Void
  public var onStop: () -> Void
  public var onAccept: () -> Void
  public var onReject: () -> Void
  public var onOpenInChat: () -> Void

  private let field: TextField
  private let fieldBox: FlexFrame
  private let sendButton: Button
  private let stopButton: Button
  private let acceptButton: Button
  private let rejectButton: Button
  private let openButton: Button
  private let spinner: AnimatedIcon
  private let statusText: Text
  private let resolvedText: Text
  private let fieldRow = HStack(spacing: InlinePromptMetrics.buttonSpacing)
  private let statusRow = HStack(spacing: InlinePromptMetrics.buttonSpacing)
  private let decisionRow = HStack(spacing: InlinePromptMetrics.buttonSpacing)
  private let column = VStack(alignment: .leading, spacing: InlinePromptMetrics.spacing)
  private var proposalView: UIElement?
  private weak var context: UIContext?

  public init(
    placeholder: String = "Ask Claude to change this\u{2026}", state: InlinePromptState = .idle,
    onSend: @escaping (String) -> Void, onStop: @escaping () -> Void = {}, onAccept: @escaping () -> Void = {},
    onReject: @escaping () -> Void = {}, onOpenInChat: @escaping () -> Void = {}
  ) {
    self.state = state
    self.onSend = onSend
    self.onStop = onStop
    self.onAccept = onAccept
    self.onReject = onReject
    self.onOpenInChat = onOpenInChat
    let field = TextField("", text: "", prompt: placeholder).accessibilityLabel("Instruction")
    self.field = field
    self.fieldBox = field.frame(maxWidth: .infinity)
    self.sendButton = Button("Send").buttonStyle(.borderedProminent).disabled(true)
    self.stopButton = Button("Stop").buttonStyle(.bordered)
    self.acceptButton = Button("Accept").buttonStyle(.borderedProminent)
    self.rejectButton = Button("Reject").buttonStyle(.bordered)
    self.openButton = Button("Open in Chat").buttonStyle(.borderless)
    var running = false
    var status = ""
    var answer = ""
    switch state {
    case .running(let text): running = true; status = text ?? ""
    case .resolved(let accepted): answer = InlinePromptMetrics.resolvedText(accepted: accepted)
    case .idle, .proposal: break
    }
    self.statusText = Text(status).font(InlinePromptMetrics.textFont).foregroundColor(InlinePromptMetrics.statusColor).lineLimit(1)
    self.resolvedText = Text(answer).font(InlinePromptMetrics.textFont).foregroundColor(InlinePromptMetrics.statusColor)
    self.spinner = AnimatedIcon(.spinner, trigger: .none, loop: running)
      .foregroundColor(.accent).iconSize(InlinePromptMetrics.spinnerSide)
    super.init()
    field.onTextChange = { [unowned self] value in self.edited(value) }
    field.onSubmit = { [unowned self] in self.send() }
    self.sendButton.action = { [unowned self] in self.send() }
    self.stopButton.action = { [unowned self] in self.onStop() }
    self.acceptButton.action = { [unowned self] in self.onAccept() }
    self.rejectButton.action = { [unowned self] in self.onReject() }
    self.openButton.action = { [unowned self] in self.onOpenInChat() }
    self.decisionRow.applyContent([self.acceptButton, self.rejectButton, Spacer(), self.openButton])
    self.arrange(state, nil)
    self.column.applyContent(self.content(for: state))
    let shape = UIShape.rect(cornerRadius: InlinePromptMetrics.radius)
    self.applyContent([
      self.column
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(InlinePromptMetrics.padding)
        .frame(maxWidth: InlinePromptMetrics.maxWidth, alignment: .leading)
        .glass(.popover, in: shape)
        .border(InlinePromptMetrics.borderColor, width: InlinePromptMetrics.borderWidth, in: shape)
        .shadow(color: .shadow, radius: InlinePromptMetrics.shadowRadius, y: InlinePromptMetrics.shadowY)
    ])
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  /// Moves the prompt to `state`: the field locks while the agent runs or a proposal waits, and
  /// frees, cleared, once it is answered.
  public func setState(_ state: InlinePromptState, _ context: UIContext) {
    guard state != self.state else { return }
    let wasResolved: Bool
    if case .resolved = self.state { wasResolved = true } else { wasResolved = false }
    self.state = state
    self.arrange(state, context)
    self.column.replaceChildren(self.content(for: state), context)
    if case .resolved = state, !wasResolved {
      self.text = ""
      self.field.setText("", context)
      self.sendButton.setDisabled(true, context)
    }
  }

  public func setPlaceholder(_ placeholder: String, _ context: UIContext) {
    self.field.setPrompt(placeholder, context)
  }

  // MARK: - Content

  private func edited(_ value: String) {
    self.text = value
    if let context = self.context, case .idle = self.state { self.sendButton.setDisabled(self.isBlank, context) }
    else if let context = self.context, case .resolved = self.state { self.sendButton.setDisabled(self.isBlank, context) }
  }

  private var isBlank: Bool { self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  private func send() {
    guard self.canType, !self.isBlank else { return }
    self.onSend(self.text.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private var canType: Bool {
    switch self.state {
    case .idle, .resolved: true
    case .running, .proposal: false
    }
  }

  /// What the state changes on the persistent parts: the field's lock, the spinner, the texts and
  /// the rows they sit in. `context` is nil while building.
  private func arrange(_ state: InlinePromptState, _ context: UIContext?) {
    let locked = !self.canType
    var running = false
    var status: String?
    var resolved: String?
    var proposal: InlineProposal?
    switch state {
    case .idle: break
    case .running(let text): running = true; status = text
    case .proposal(let value): proposal = value
    case .resolved(let accepted): resolved = InlinePromptMetrics.resolvedText(accepted: accepted)
    }
    let showsSend = !locked
    let fieldChildren: [UIElement] = showsSend ? [self.fieldBox, self.sendButton] : [self.fieldBox]
    var statusChildren: [UIElement] = [self.spinner]
    if let status, !status.isEmpty { statusChildren.append(self.statusText) }
    statusChildren.append(contentsOf: [Spacer(), self.stopButton])
    if let context {
      self.field.setDisabled(locked, context)
      self.fieldRow.replaceChildren(fieldChildren, context)
      self.statusRow.replaceChildren(statusChildren, context)
      self.spinner.setLoop(running, context)
      if let status { self.statusText.setText(status, context) }
      if let resolved { self.resolvedText.setText(resolved, context) }
    } else {
      _ = self.field.disabled(locked)
      self.fieldRow.applyContent(fieldChildren)
      self.statusRow.applyContent(statusChildren)
    }
    self.proposalView = proposal.map(Self.view(for:))
  }

  /// The column's children in `state`.
  private func content(for state: InlinePromptState) -> [UIElement] {
    switch state {
    case .idle: [self.fieldRow]
    case .running: [self.fieldRow, self.statusRow]
    case .proposal: [self.fieldRow] + (self.proposalView.map { [$0] } ?? []) + [self.decisionRow]
    case .resolved: [self.resolvedText, self.fieldRow]
    }
  }

  private static func view(for proposal: InlineProposal) -> UIElement {
    switch proposal {
    case .diff(let file, let old, let new):
      return DiffView(title: file, lines: DiffLine.lines(old: old, new: new), maxVisibleLines: InlinePromptMetrics.maxDiffLines)
    case .values(let title, let rows):
      let shape = UIShape.rect(cornerRadius: InlinePromptMetrics.innerRadius)
      var children: [UIElement] = [Text(title).font(InlinePromptMetrics.titleFont).lineLimit(1)]
      for row in rows {
        let name = Text(row.name).font(InlinePromptMetrics.textFont).foregroundColor(.secondaryLabel).lineLimit(1)
        let before = Text(row.before).font(InlinePromptMetrics.textFont).foregroundColor(InlinePromptMetrics.beforeColor).lineLimit(1)
        let after = Text(row.after).font(InlinePromptMetrics.textFont).foregroundColor(InlinePromptMetrics.afterColor).lineLimit(1)
        let arrow = Image(icon: .chevronRight).foregroundColor(.tertiaryLabel)
        children.append(HStack(spacing: InlinePromptMetrics.valueGap) {
          name
          Spacer()
          before
          arrow
          after
        })
      }
      let column = VStack(alignment: .leading, spacing: InlinePromptMetrics.valuesSpacing)
      column.applyContent(children)
      return column
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(InlinePromptMetrics.valuesPadding)
        .background(InlinePromptMetrics.valuesFill, in: shape)
        .border(InlinePromptMetrics.valuesBorder, width: InlinePromptMetrics.borderWidth, in: shape)
    }
  }
}
