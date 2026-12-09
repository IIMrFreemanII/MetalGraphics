import MetalGraphicsCore
import simd

/// The Renderer chat's small components, the retained `ReferenceChip`, `ToolCallCard`,
/// `PlanChecklist` and `ChatComposer`: the same metrics, theme roles, hues and glyphs. Their
/// types are nested in `ImmediateContext`, as `PickerStyle` is, so an app importing both UIs never
/// meets two of one name.
extension ImmediateContext {
  // MARK: Types

  /// Whether what a `referenceChip` names is as it was. The texts are for the frame they are made in.
  public enum ReferenceChipState: Sendable, BitwiseCopyable {
    case normal
    /// It has a new name; the chip shows that one and says the old one on hover.
    case renamed(previous: ImText)
    /// It is gone; the chip is struck through and says why on hover.
    case deleted(note: ImText)
  }

  /// What a click on a `referenceChip` was.
  public enum ReferenceChipEvent: UInt8, Sendable, BitwiseCopyable {
    case tapped, removed
  }

  /// Where a tool call is.
  public enum ToolCallStatus: UInt8, Sendable, BitwiseCopyable {
    case running, waiting, succeeded, failed, denied, cancelled
  }

  /// Where a step of a plan is.
  public enum PlanStepState: UInt8, Sendable, BitwiseCopyable {
    case pending, inProgress, completed
  }

  /// What the user did in a `chatComposer`.
  public enum ChatComposerAction: UInt8, Sendable, BitwiseCopyable {
    case send, stop
  }

  // MARK: Pieces

  /// A fixed square a status glyph sits in, centred.
  private func glyphSlot(_ side: Float, glyph: () -> Void) {
    self.open(.zstack, Style().frame(width: side, height: side), align: float2(0.5, 0.5))
    glyph()
    self.close()
  }

  /// A filled circle, `side` across.
  private func chatDot(_ side: Float, _ color: float4) {
    self.append(.shape, Style().frame(width: side, height: side).background(color).capsule())
  }

  /// An outline circle, `side` across.
  private func chatRing(_ side: Float, _ color: float4) {
    self.append(.shape, Style().frame(width: side, height: side).border(color, width: 1.2).capsule())
  }

  // MARK: ReferenceChip

  /// A small inline chip naming one thing: a coloured tile with its `letter`, and its `label`. A
  /// `renamed` or `deleted` state says so on hover (the label struck through when deleted), and
  /// with `removable` a ✕ ends the chip. 18 tall, as wide as its content (the label at most 180).
  /// Returns what was clicked: the chip (`.tapped`) or its ✕ (`.removed`). Automation finds it by
  /// `label` (its tooltip when it has one) and the ✕ as "Remove \(label)". The retained
  /// `ReferenceChip`. Give chips that share a label an id each.
  ///
  ///     switch ui.referenceChip(letter: "O", hue: .orange, label: "Cube", removable: true) {
  ///     case .tapped: select(cube)
  ///     case .removed: detach(cube)
  ///     case nil: break
  ///     }
  @discardableResult
  public func referenceChip(
    letter: ImText, hue: ThemeHue, label: ImText, state: ReferenceChipState = .normal, removable: Bool = false,
    _ style: Style = .none
  ) -> ReferenceChipEvent? {
    let theme = self.theme
    let id = self.id(label)
    let interaction = self.interact(id, disabled: style.flags.contains(.disabled))
    let hovered = interaction.hovered
    var struck = false
    var tip = ImText.empty
    switch state {
    case .normal: break
    case .renamed(let previous): tip = "Was \u{201C}\(previous)\u{201D}"
    case .deleted(let note):
      struck = true
      tip = note
    }
    let fill: float4 = struck
      ? (hovered ? .fillHover : .fill)
      : .hue(hue).withAlpha(hovered ? ChatMetrics.chipHoverAlpha : ChatMetrics.chipTileAlpha)
    var s = Style().frame(height: ChatMetrics.chipHeight).padding(horizontal: ChatMetrics.chipPadding)
      .background(fill).cornerRadius(theme.radii.xs + 1).spacing(ChatMetrics.chipGap)
    s.spec.offset = style.spec.offset
    s.flags = style.flags
    s.effect = style.effect
    s.hasEffect = style.hasEffect
    var meta = NodeMeta(label: tip.isEmpty ? label : tip, role: .button)
    meta.tooltip = !tip.isEmpty
    self.open(
      .hstack, s, id: id, align: float2(0, 0.5), flags: .interactive, interact: interaction.slot,
      meta: self.nodes.metas.append(meta)
    )
    // The tile.
    self.open(
      .zstack, Style().frame(width: ChatMetrics.chipTile, height: ChatMetrics.chipTile).background(.hue(hue))
        .cornerRadius(theme.radii.xs), align: float2(0.5, 0.5))
    self.appendText(letter, role: self.font(ChatMetrics.chipLetterFont), color: .accentForeground, lineLimit: 1, style: Style())
    self.close()
    // The label, struck through when deleted.
    let labelStyle = Style().frame(maxWidth: ChatMetrics.chipMaxLabel)
    if struck {
      self.open(.zstack, Style(), align: float2(0, 0.5))
      self.appendText(label, role: .callout, color: .secondaryLabel, lineLimit: 1, style: labelStyle)
      self.append(.shape, Style().frame(minWidth: 0, maxWidth: .infinity).frame(height: 1).background(.secondaryLabel))
      self.close()
    } else {
      self.appendText(label, role: .callout, color: .label, lineLimit: 1, style: labelStyle)
    }
    var removed = false
    if removable {
      let removeID = self.id(id &+ 0x5E)
      let remove = self.interact(removeID)
      let removeMeta = self.nodes.metas.append(NodeMeta(label: "Remove \(label)", role: .button))
      self.open(
        .zstack, Style().frame(width: ChatMetrics.chipRemove, height: ChatMetrics.chipHeight), id: removeID,
        align: float2(0.5, 0.5), flags: .interactive, interact: remove.slot, meta: removeMeta)
      self.icon(.xmark, size: ChatMetrics.chipRemove, color: .secondaryLabel)
      self.close()
      removed = remove.clicked
    }
    self.close()
    if removed { return .removed }
    return interaction.clicked ? .tapped : nil
  }

  // MARK: ToolCallCard

  /// One call to a tool, as a card: a status glyph (the spinner while `running`, a dot while
  /// `waiting`, a ✓, ✕, ✕ in grey, or a dash), the tool's `name`, a one-line `summary` and how long
  /// it took (`duration` in seconds, nil hides it); under the header, always, the `footer` row
  /// (chips; say `hasFooter`) and the `media` (an image; say `hasMedia`); and, while `expanded`,
  /// the `arguments` and `result` in boxes. A click on the header flips `expanded`, and the
  /// call returns true on that frame. The header is a button labelled `name`. The retained
  /// `ToolCallCard`.
  ///
  ///     if ui.toolCallCard(name: "update_objects", summary: "Cube → red", status: .succeeded,
  ///                        duration: 0.4, expanded: &open, arguments: json) { save(open) }
  @discardableResult
  public func toolCallCard(
    name: ImText, summary: ImText, status: ToolCallStatus, duration: Float? = nil, expanded: inout Bool,
    arguments: ImText = .empty, result: ImText? = nil, hasFooter: Bool = false, hasMedia: Bool = false,
    _ style: Style = .none, footer: () -> Void = {}, media: () -> Void = {}
  ) -> Bool {
    let theme = self.theme
    let id = self.id(name)
    let disabled = style.flags.contains(.disabled)
    let state = self.interact(id, disabled: disabled)
    let toggled = state.clicked
    if toggled {
      expanded.toggle()
      self.wantsFrame = true
    }
    let card = Self.fillWidth(style).background(.card).border(.border, width: ChatMetrics.cardBorder)
      .cornerRadius(theme.radii.md)
    self.open(.vstack, card, align: float2(0, 0))

    // The header.
    let inset = ChatMetrics.cardInset
    let header = Style().padding(horizontal: inset).frame(height: ChatMetrics.toolHeaderHeight).frame(maxWidth: .infinity)
      .spacing(ChatMetrics.toolHeaderSpacing)
    let meta = self.nodes.metas.append(NodeMeta(label: name, role: .button, value: expanded ? 1 : 0))
    self.open(.hstack, header, id: id, align: float2(0, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    self.glyphSlot(ChatMetrics.glyphSide) {
      switch status {
      case .running:
        self.animatedIcon(.spinner, loop: true, size: ChatMetrics.glyphSide, color: .accent)
      case .waiting: self.chatDot(8, .warning)
      case .succeeded: self.icon(.checkmark, color: .success)
      case .failed: self.icon(.xmark, color: .destructive)
      case .denied: self.icon(.xmark, color: .secondaryLabel)
      case .cancelled:
        self.append(.shape, Style().frame(width: 8, height: 1.5).background(.tertiaryLabel))
      }
    }
    let nameRole = self.font(.system(size: theme.typography.callout.size, weight: .medium, design: .monospaced))
    self.appendText(name, role: nameRole, color: .label, lineLimit: 1, style: Style())
    self.appendText(summary, role: .callout, color: .secondaryLabel, lineLimit: 1, style: Style())
    self.spacer(minLength: 4)
    if let duration {
      if duration < 10 {
        self.appendText("\(max(duration, 0), precision: 1) s", role: .subheadline, color: .tertiaryLabel, lineLimit: 1, style: Style())
      } else {
        self.appendText("\(duration, precision: 0) s", role: .subheadline, color: .tertiaryLabel, lineLimit: 1, style: Style())
      }
    }
    self.animatedIcon(.chevronRight, active: expanded, color: .secondaryLabel)
    self.close()

    if hasFooter {
      self.open(
        .hstack, Style().padding(top: 0, leading: inset, bottom: inset - 2, trailing: inset).spacing(ChatMetrics.footerSpacing),
        align: float2(0, 0.5))
      footer()
      self.close()
    }
    if hasMedia {
      self.open(.vstack, Style().padding(top: 0, leading: inset, bottom: inset, trailing: inset), align: float2(0, 0))
      media()
      self.close()
    }
    if expanded {
      self.open(
        .vstack, Style().padding(top: 0, leading: inset, bottom: inset, trailing: inset).spacing(ChatMetrics.detailSpacing)
          .frame(maxWidth: .infinity), align: float2(0, 0))
      self.appendText("Arguments", role: .subheadline, color: .secondaryLabel, lineLimit: 1, style: Style())
      self.detailBlock(arguments)
      if let result {
        self.appendText("Result", role: .subheadline, color: .secondaryLabel, lineLimit: 1, style: Style())
        self.detailBlock(result)
      }
      self.close()
    }
    self.close()
    return toggled
  }

  /// A box of monospaced text on the fill colour: a tool call's arguments, its result.
  private func detailBlock(_ text: ImText) {
    self.open(
      .hstack,
      Style().frame(maxWidth: .infinity).padding(ChatMetrics.detailPadding).background(.fill).cornerRadius(self.theme.radii.sm),
      align: float2(0, 0.5))
    self.appendText(text, role: .monoSmall, color: .label, lineLimit: 0, style: Style())
    self.close()
  }

  // MARK: PlanChecklist

  /// A plan the agent is working through: a card with the `title`, "2 of 5" (the completed over
  /// `count`) and a row per step. `step(i)` is step `i`'s text and state, asked for every frame (no
  /// array is made): a completed row's text is secondary, the one in progress is medium weight.
  /// The retained `PlanChecklist`.
  ///
  ///     ui.planChecklist(title: "Plan", count: 3) { i in (stepText(i), i < done ? .completed : .pending) }
  public func planChecklist(
    title: ImText, count: Int, _ style: Style = .none, step: (Int) -> (ImText, PlanStepState)
  ) {
    let theme = self.theme
    var completed = 0
    for i in 0 ..< count where step(i).1 == .completed { completed += 1 }
    let card = Self.fillWidth(style).background(.card).border(.border, width: ChatMetrics.cardBorder)
      .cornerRadius(theme.radii.md).padding(ChatMetrics.planPadding).spacing(ChatMetrics.planHeaderSpacing)
    self.open(.vstack, card, align: float2(0, 0))
    self.open(.hstack, Style().spacing(ChatMetrics.planHeaderSpacing).frame(maxWidth: .infinity), align: float2(0, 0.5))
    self.appendText(title, role: .headline, color: .label, lineLimit: 1, style: Style())
    self.appendText("\(completed) of \(count)", role: .subheadline, color: .secondaryLabel, lineLimit: 1, style: Style())
    self.spacer()
    self.close()
    self.open(.vstack, Style().spacing(ChatMetrics.planRowSpacing).frame(maxWidth: .infinity), align: float2(0, 0))
    let progressRole = self.font(.system(size: theme.typography.callout.size, weight: .medium))
    for i in 0 ..< count {
      let (text, state) = step(i)
      self.open(
        .hstack, Style().spacing(ChatMetrics.planRowItemSpacing).frame(maxWidth: .infinity).frame(minHeight: ChatMetrics.planRowMinHeight),
        align: float2(0, 0.5))
      self.glyphSlot(ChatMetrics.glyphSide) {
        switch state {
        case .pending: self.chatRing(10, .tertiaryLabel)
        case .inProgress: self.chatDot(8, .accent)
        case .completed: self.icon(.checkmark, color: .success)
        }
      }
      self.appendText(
        text, role: state == .inProgress ? progressRole : .callout, color: state == .completed ? .secondaryLabel : .label,
        lineLimit: 0, style: Style())
      self.close()
    }
    self.close()
    self.close()
  }

  // MARK: ChatComposer

  /// The box a message is typed in: the `editor` the app records, in a slot `editorHeight` tall
  /// (20 to 160), with a row of `attachments` above it (say `hasAttachments`), a `notice` line (nil
  /// for none), the `accessories` (a model picker) at the bottom leading edge, and Send, or Stop and
  /// Send while `running`. Send is disabled unless `canSend`; `targeted` draws the drop-target
  /// border (1.5 pt accent). Returns `.send` or `.stop` on the frame one is clicked; it never
  /// changes its own state. Automation finds the box as `label` and the buttons "Send" and "Stop".
  /// The retained `ChatComposer`.
  ///
  ///     switch ui.chatComposer("Message", editorHeight: 40, running: agent.running, canSend: !text.isEmpty,
  ///                            editor: { ui.textEditor("Draft", editor: draft) }) {
  ///     case .send: agent.send(text)
  ///     case .stop: agent.stop()
  ///     case nil: break
  ///     }
  public func chatComposer(
    _ label: ImText, editorHeight: Float, running: Bool, canSend: Bool, targeted: Bool = false, notice: ImText? = nil,
    hasAttachments: Bool = false, _ style: Style = .none, editor: () -> Void, attachments: () -> Void = {},
    accessories: () -> Void = {}
  ) -> ChatComposerAction? {
    let theme = self.theme
    let outer = Self.fillWidth(style)
    let meta = self.nodes.metas.append(NodeMeta(label: label, role: .group))
    self.idStack.append(self.id(label))
    defer { self.idStack.count -= 1 }
    self.open(.zstack, outer, align: float2(0, 0), meta: meta)
    self.append(
      .shape,
      Style().fill().background(.contentBackground)
        .border(targeted ? .accent : .border, width: targeted ? ChatMetrics.composerTargetedBorder : ChatMetrics.cardBorder)
        .cornerRadius(theme.radii.lg))
    self.open(
      .vstack, Style().padding(ChatMetrics.composerPadding).spacing(ChatMetrics.composerSpacing).frame(maxWidth: .infinity),
      align: float2(0, 0))
    if let notice, !notice.isEmpty {
      self.appendText(notice, role: .subheadline, color: .secondaryLabel, lineLimit: 0, style: Style())
    }
    if hasAttachments {
      self.open(.hstack, Style().spacing(4), align: float2(0, 0.5))
      attachments()
      self.close()
    }
    let clamped = min(max(editorHeight, ChatMetrics.composerMinEditor), ChatMetrics.composerMaxEditor)
    self.open(.zstack, Style().frame(height: clamped).frame(maxWidth: .infinity), align: float2(0, 0.5))
    editor()
    self.close()
    var action: ChatComposerAction?
    self.open(
      .hstack, Style().frame(minHeight: ChatMetrics.composerBar).frame(maxWidth: .infinity).spacing(ChatMetrics.composerSpacing),
      align: float2(0, 0.5))
    accessories()
    self.spacer()
    self.open(.hstack, Style().spacing(ChatMetrics.composerSpacing), align: float2(0.5, 0.5))
    if running, self.button("Stop") { action = .stop }
    if self.button("Send", style: .borderedProminent, .disabled(!canSend)) { action = .send }
    self.close()
    self.close()
    self.close()
    self.close()
    return action
  }
}

/// The chat components' sizes, as the retained metrics enums of the same names.
enum ChatMetrics {
  // ReferenceChipMetrics
  static let chipHeight: Float = 18
  static let chipPadding: Float = 5
  static let chipTile: Float = 12
  static let chipGap: Float = 4
  static let chipRemove: Float = 8
  static let chipMaxLabel: Float = 180
  static let chipTileAlpha: Float = 0.14
  static let chipHoverAlpha: Float = 0.24
  static var chipLetterFont: TextFont { .system(size: 9, weight: .bold) }
  // ToolCallCardMetrics
  static let toolHeaderHeight: Float = 28
  static let cardInset: Float = 8
  static let toolHeaderSpacing: Float = 6
  static let glyphSide: Float = 12
  static let cardBorder: Float = 0.5
  static let detailPadding: Float = 6
  static let detailSpacing: Float = 4
  static let footerSpacing: Float = 4
  // PlanChecklistMetrics
  static let planPadding: Float = 10
  static let planHeaderSpacing: Float = 6
  static let planRowSpacing: Float = 2
  static let planRowMinHeight: Float = 20
  static let planRowItemSpacing: Float = 8
  // ChatComposerMetrics
  static let composerPadding: Float = 8
  static let composerSpacing: Float = 6
  static let composerBar: Float = 28
  static let composerTargetedBorder: Float = 1.5
  static let composerMinEditor: Float = 20
  static let composerMaxEditor: Float = 160
}
