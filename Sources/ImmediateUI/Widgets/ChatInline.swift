import Foundation
import MetalGraphicsCore
import simd

// The chat's edit-in-place popover, as the retained `InlinePrompt`: a one-line instruction, a
// spinner and Stop while the agent works, then its proposal as a diff or as values from and to.

/// Where an `inlinePrompt` is in its round trip: the retained `InlinePromptState`, with the
/// proposal's two kinds (`diff`, `values`) and the two answers (`accepted`, `rejected`) as phases.
public enum InlinePromptPhase: UInt8, Sendable, BitwiseCopyable, Equatable {
  /// The field and Send.
  case idle
  /// The field locked; a spinner, what the agent is doing, and Stop.
  case running
  /// A source edit proposed, as a diff.
  case diff
  /// Values proposed, each from what it is to what it would be.
  case values
  /// The answer "Accepted", and the field free for a follow-up.
  case accepted
  /// The answer "Rejected", and the field free for a follow-up.
  case rejected
}

/// What a click or Return did in an `inlinePrompt` this frame.
public enum InlinePromptAction: UInt8, Sendable, BitwiseCopyable, Equatable {
  case send, stop, accept, reject, openInChat
}

/// One property a values proposal changes, for `inlinePrompt`: the retained `InlineValueRow`.
public struct InlineValueEntry: Sendable {
  public var name: ImText
  public var before: ImText
  public var after: ImText

  public init(name: ImText = .empty, before: ImText = .empty, after: ImText = .empty) {
    self.name = name
    self.before = before
    self.after = after
  }
}

/// The sizes of the `inlinePrompt`, as the retained `InlinePromptMetrics`.
enum InlinePromptMetrics {
  static let maxWidth: Float = 360
  static let padding: Float = 8
  static let spacing: Float = 8
  static let buttonSpacing: Float = 6
  static let borderWidth: Float = 0.5
  static let spinnerSide: Float = 14
  static let maxDiffLines = 12
  static let valuesPadding: Float = 8
  static let valuesSpacing: Float = 4
  static let valueGap: Float = 6
  static let shadowRadius: Float = 12
  static let shadowY: Float = 6
}

extension ImmediateContext {
  /// A small popover for editing in place with an agent, the retained `InlinePrompt`: popover
  /// glass, a one-line instruction field (labelled "Instruction", showing `placeholder`) and Send;
  /// while `running`, the field is locked and a spinner, `status` and Stop show; a `diff` or
  /// `values` proposal shows the change over Accept, Reject and Open in Chat; `accepted` and
  /// `rejected` show the answer over the free field for a follow-up. At most 360 pt wide. Returns
  /// the button clicked this frame (Return in the field is Send). Send is off until the field has
  /// text; a click on Accept or Reject clears `text`.
  ///
  /// A `diff` proposal draws `diff` under `diffTitle`; a `values` one draws `valueCount` rows,
  /// `value(i)` each, under `valuesTitle`. Automation finds each button by its text.
  ///
  ///     switch ui.inlinePrompt("edit", text: &instruction, phase: phase, status: "Reading Scene.metal") {
  ///     case .send: agent.edit(selection, instruction)
  ///     case .accept: apply()
  ///     default: break
  ///     }
  @discardableResult
  public func inlinePrompt(
    _ id: ImText, text: inout String, placeholder: ImText = "Ask Claude to change this\u{2026}", phase: InlinePromptPhase,
    status: ImText = .empty, diffTitle: ImText = .empty, diff: DiffDocument? = nil, valuesTitle: ImText = .empty,
    valueCount: Int = 0, _ style: Style = .none, value: (Int) -> InlineValueEntry = { _ in InlineValueEntry() }
  ) -> InlinePromptAction? {
    let theme = self.theme
    self.idStack.append(self.id(id))
    defer { self.idStack.count -= 1 }
    let locked = phase == .running || phase == .diff || phase == .values
    var action: InlinePromptAction?

    var outer = style
    if outer.spec.x.mode == .fit {
      outer.spec.x.mode = .grow
      outer.spec.x.max = min(outer.spec.x.max, InlinePromptMetrics.maxWidth)
    }
    self.openCard(
      outer, glass: .popover, radius: theme.radii.lg, shadowRadius: InlinePromptMetrics.shadowRadius,
      shadowY: InlinePromptMetrics.shadowY,
      inner: Style().padding(InlinePromptMetrics.padding).spacing(InlinePromptMetrics.spacing).fill(.horizontal), align: float2(0, 0))

    if phase == .accepted || phase == .rejected {
      self.appendText(
        phase == .accepted ? "Accepted" : "Rejected", role: .callout, color: .secondaryLabel, lineLimit: 1, style: Style())
    }

    // The field, and Send while it can be used.
    let fieldID = self.id("Instruction")
    self.open(
      .hstack, Style().spacing(InlinePromptMetrics.buttonSpacing).fill(.horizontal), align: float2(0, 0.5))
    self.textField("Instruction", text: &text, prompt: placeholder, .fill(.horizontal).disabled(locked))
    if !locked {
      let blank = text.allSatisfy(\.isWhitespace)
      if self.button("Send", style: .borderedProminent, .disabled(blank)) { action = .send }
      if !blank, self.isFocused(fieldID), self.takeKey(.return) { action = .send }
    }
    self.close()

    switch phase {
    case .running:
      self.open(
        .hstack, Style().spacing(InlinePromptMetrics.buttonSpacing).fill(.horizontal), align: float2(0, 0.5))
      self.open(
        .zstack, Style().frame(width: InlinePromptMetrics.spinnerSide, height: InlinePromptMetrics.spinnerSide),
        align: float2(0.5, 0.5))
      self.animatedIcon(.spinner, loop: true, size: InlinePromptMetrics.spinnerSide, color: .accent)
      self.close()
      if !status.isEmpty {
        self.appendText(status, role: .callout, color: .secondaryLabel, lineLimit: 1, style: Style())
      }
      self.spacer()
      if self.button("Stop", style: .bordered) { action = .stop }
      self.close()
    case .diff:
      if let diff {
        self.diffView(
          "diff", title: diffTitle, document: diff, maxVisibleLines: InlinePromptMetrics.maxDiffLines, .fill(.horizontal))
      }
      self.decisionRow(&action)
    case .values:
      let card = Style().fill(.horizontal).padding(InlinePromptMetrics.valuesPadding).spacing(InlinePromptMetrics.valuesSpacing)
        .background(.card).border(.border, width: InlinePromptMetrics.borderWidth).cornerRadius(theme.radii.md)
      self.open(.vstack, card, align: float2(0, 0))
      self.appendText(valuesTitle, role: .headline, color: .label, lineLimit: 1, style: Style())
      for i in 0..<valueCount {
        let entry = value(i)
        self.open(
          .hstack, Style().spacing(InlinePromptMetrics.valueGap).fill(.horizontal), align: float2(0, 0.5))
        self.appendText(entry.name, role: .callout, color: .secondaryLabel, lineLimit: 1, style: Style())
        self.spacer()
        self.appendText(entry.before, role: .callout, color: .secondaryLabel, lineLimit: 1, style: Style())
        self.icon(.chevronRight, color: .tertiaryLabel)
        self.appendText(entry.after, role: .callout, color: .label, lineLimit: 1, style: Style())
        self.close()
      }
      self.close()
      self.decisionRow(&action)
    case .idle, .accepted, .rejected:
      break
    }
    self.closeCard()
    if action == .accept || action == .reject { text = "" }
    return action
  }

  /// Accept, Reject and, at the trailing edge, Open in Chat.
  private func decisionRow(_ action: inout InlinePromptAction?) {
    self.open(.hstack, Style().spacing(InlinePromptMetrics.buttonSpacing).fill(.horizontal), align: float2(0, 0.5))
    if self.button("Accept", style: .borderedProminent) { action = .accept }
    if self.button("Reject", style: .bordered) { action = .reject }
    self.spacer()
    if self.button("Open in Chat", style: .borderless) { action = .openInChat }
    self.close()
  }
}
