import Foundation
import MetalGraphicsCore
import simd

/// What the user answered a request for permission: the retained `ApprovalDecision`.
public enum ApprovalAnswer: UInt8, Sendable, BitwiseCopyable, Equatable {
  case allowOnce, allowForTurn, deny
}

/// Who a `chatMessage` is from: the retained `ChatRole`.
public enum ChatMessageRole: UInt8, Sendable, BitwiseCopyable {
  case user, assistant, system
}

/// One thing the @-menu offers, for `mentionPopup`: the retained `MentionItem`. Items come in the
/// order they are shown; a header is drawn wherever `group` changes.
public struct MentionEntry: Sendable {
  public var group: ImText
  public var letter: ImText
  public var hue: ThemeHue
  public var label: ImText
  public var detail: ImText

  public init(group: ImText, letter: ImText, hue: ThemeHue, label: ImText, detail: ImText = .empty) {
    self.group = group
    self.letter = letter
    self.hue = hue
    self.label = label
    self.detail = detail
  }
}

/// One answer a `choiceCard` offers: the retained `ChoiceOption` (an empty `description` for none).
public struct ChoiceEntry: Sendable {
  public var label: ImText
  public var description: ImText

  public init(_ label: ImText, description: ImText = .empty) {
    self.label = label
    self.description = description
  }
}

/// The sizes of the chat components in this file, as the retained `…Metrics`.
enum ChatChromeMetrics {
  static let mentionWidth: Float = 300
  static let mentionMaxHeight: Float = 260
  static let mentionPadding: Float = 4
  static let mentionRowHeight: Float = 26
  static let mentionGroupHeight: Float = 24
  static let mentionGroupInset: Float = 8
  static let mentionEmptyHeight: Float = 32
  static let approvalPadding: Float = 10
  static let approvalSpacing: Float = 8
  static let approvalButtonSpacing: Float = 6
  static let choiceOptionSpacing: Float = 2
  static let choiceRowHeight: Float = 26
  static let choiceTallRowHeight: Float = 38
  static let messagePadding: Float = 10
  static let dimmedOpacity: Float = 0.5
  /// Between a message's action buttons (an immediate button carries its own padding, about the
  /// retained one's 10 pt gap); how long they take to fade in or out.
  static let actionSpacing: Float = 0
  static let actionsFade: Float = 0.12
  /// Above and below the typing dots.
  static let typingInset: Float = 4
  static let thinkingHeaderHeight: Float = 22
  static let thinkingHeaderSpacing: Float = 6
  static let thinkingBodySpacing: Float = 2
  /// The bar down a quote's leading edge, and the gap after it (the quote is inset 10).
  static let quoteBar: Float = 2
  static let quoteGap: Float = 8
}

extension ImmediateContext {
  private func sameText(_ a: ImText, _ b: ImText) -> Bool {
    let x = self.arena.pointee.buffer(a)
    let y = self.arena.pointee.buffer(b)
    guard x.count == y.count else { return false }
    return x.count == 0 || memcmp(x.baseAddress!, y.baseAddress!, x.count) == 0
  }

  // MARK: Mention popup

  /// The @-autocomplete list, the retained `MentionPopup`: popover glass, `count` entries
  /// (`item(i)`, in display order) grouped under small headers drawn wherever the group changes,
  /// the `selected` one on the accent, scrolling when it passes 260 points, 300 wide. The pointer
  /// over a row selects it (`selected` is written) and a click chooses it: returns the index
  /// clicked. The keys are the app's: the composer's editor keeps focus, and moves `selected`.
  /// With no entries it says "No matches". Not in SwiftUI.
  ///
  ///     if let i = ui.mentionPopup(count: matches.count, selected: &selected, item: { matches[$0] }) {
  ///       insertChip(for: matches[i])
  ///     }
  @discardableResult
  public func mentionPopup(count: Int, selected: inout Int, _ style: Style = .none, item: (Int) -> MentionEntry) -> Int? {
    let theme = self.theme
    self.idStack.append(self.id("Mention popup"))
    defer { self.idStack.count -= 1 }
    var groups = 0
    var previous = ImText.empty
    for i in 0..<count {
      let group = item(i).group
      if i == 0 || !self.sameText(group, previous) { groups += 1 }
      previous = group
    }
    let height: Float
    if count == 0 {
      height = ChatChromeMetrics.mentionEmptyHeight + ChatChromeMetrics.mentionPadding * 2
    } else {
      let content = Float(groups) * ChatChromeMetrics.mentionGroupHeight + Float(count) * ChatChromeMetrics.mentionRowHeight
        + ChatChromeMetrics.mentionPadding * 2
      height = min(content, ChatChromeMetrics.mentionMaxHeight)
    }
    self.openCard(
      style.frame(width: ChatChromeMetrics.mentionWidth, height: height), glass: .popover, radius: theme.radii.lg, shadowRadius: 12,
      shadowY: 6, inner: Style().fill(), align: float2(0, 0))
    var picked: Int?
    self.scroll("Mentions", .fill()) {
      self.open(.vstack, Style().padding(ChatChromeMetrics.mentionPadding).fill(.horizontal), align: float2(0, 0))
      if count == 0 {
        self.appendText(
          "No matches", role: .callout, color: .tertiaryLabel, lineLimit: 1,
          style: Style().frame(height: ChatChromeMetrics.mentionEmptyHeight).frame(maxWidth: .infinity, alignment: .center))
      }
      var shown = ImText.empty
      var hovered: Int?
      for i in 0..<count {
        let entry = item(i)
        if i == 0 || !self.sameText(entry.group, shown) {
          shown = entry.group
          self.appendText(
            entry.group, role: .subheadline, color: .secondaryLabel, lineLimit: 1,
            style: Style().padding(horizontal: ChatChromeMetrics.mentionGroupInset)
              .frame(height: ChatChromeMetrics.mentionGroupHeight).frame(maxWidth: .infinity, alignment: .leading))
        }
        let state = self.popupRow(
          self.id(UInt64(bitPattern: Int64(i))), label: entry.label, labelRole: .body, detail: entry.detail,
          detailRole: self.font(.system(size: 11.5)), selected: i == selected, height: ChatChromeMetrics.mentionRowHeight
        ) {
          self.kindBadge(entry.letter, color: .hue(entry.hue))
        }
        if state.hovered { hovered = i }
        if state.clicked { picked = i }
      }
      self.close()
      if let hovered, hovered != selected {
        selected = hovered
        self.wantsFrame = true
      }
      if let picked { selected = picked }
    }
    self.closeCard()
    return picked
  }

  // MARK: Approval card

  /// A request for permission with its three answers, the retained `ApprovalCard`: a card with a
  /// warning border, the `title` and what is asked for in `detail`, and Allow, Allow for This
  /// Turn and Deny. Once answered, the buttons give way to the answer: pass it back as
  /// `resolved` (nil while pending). Returns the answer clicked this frame. Not in SwiftUI.
  ///
  ///     if let answer = ui.approvalCard(title: "Run a shell command?", detail: "rm -rf build", resolved: answered) {
  ///       answered = answer
  ///       agent.answer(answer)
  ///     }
  @discardableResult
  public func approvalCard(title: ImText, detail: ImText, resolved: ApprovalAnswer? = nil, _ style: Style = .none) -> ApprovalAnswer? {
    let theme = self.theme
    var answer: ApprovalAnswer?
    var card = Self.fillWidth(style).padding(ChatChromeMetrics.approvalPadding).spacing(ChatChromeMetrics.approvalSpacing)
      .background(.card).border(.warning, width: 1).cornerRadius(theme.radii.md)
    card.spec.align = float2(0, 0)
    self.open(.vstack, card, align: float2(0, 0))
    self.appendText(title, role: .headline, color: .label, lineLimit: 0, style: Style())
    self.appendText(detail, role: .callout, color: .secondaryLabel, lineLimit: 0, style: Style())
    if let resolved {
      let text: ImText = switch resolved {
      case .allowOnce: "Allowed"
      case .allowForTurn: "Allowed for this turn"
      case .deny: "Denied"
      }
      self.appendText(text, role: .callout, color: .secondaryLabel, lineLimit: 0, style: Style())
    } else {
      self.open(.hstack, Style().spacing(ChatChromeMetrics.approvalButtonSpacing).fill(.horizontal), align: float2(0, 0.5))
      if self.button("Allow", style: .borderedProminent) { answer = .allowOnce }
      if self.button("Allow for This Turn", style: .bordered) { answer = .allowForTurn }
      if self.button("Deny", style: .bordered, role: .destructive) { answer = .deny }
      self.spacer()
      self.close()
    }
    self.close()
    return answer
  }

  // MARK: Choice card

  /// A question from an agent with the answers it offers, the retained `ChoiceCard`: a card with
  /// an accent border, the `question`, "Choose one" or "Choose any", `count` options as rows
  /// (`option(i)`: a label and a line under it), an Other field when `allowOther` (its text in
  /// `other`), and Submit, which waits for a pick or text. `picked` holds the picked options as
  /// bits (option i is bit i; at most 8). A typed answer clears a single pick. Pass `resolution`
  /// ("Answered: …" or "Cancelled") once it is settled: only the question and that line show.
  /// Returns true on the frame Submit is clicked. Not in SwiftUI.
  ///
  ///     if ui.choiceCard("Which style should Save use?", count: 3, picked: &picked, other: &other, option: { entries[$0] }) {
  ///       agent.answer(picked, other)
  ///     }
  @discardableResult
  public func choiceCard(
    _ question: ImText, count: Int, picked: inout UInt8, other: inout String, allowOther: Bool = false,
    multiSelect: Bool = false, resolution: ImText? = nil, _ style: Style = .none, option: (Int) -> ChoiceEntry
  ) -> Bool {
    let theme = self.theme
    self.idStack.append(self.id(question))
    defer { self.idStack.count -= 1 }
    var card = Self.fillWidth(style).padding(ChatChromeMetrics.approvalPadding).spacing(ChatChromeMetrics.approvalSpacing)
      .background(.card).border(.accent, width: 1).cornerRadius(theme.radii.md)
    card.spec.align = float2(0, 0)
    self.open(.vstack, card, align: float2(0, 0))
    self.appendText(question, role: .headline, color: .label, lineLimit: 0, style: Style())
    if let resolution {
      self.appendText(resolution, role: .callout, color: .secondaryLabel, lineLimit: 0, style: Style())
      self.close()
      return false
    }
    self.appendText(multiSelect ? "Choose any" : "Choose one", role: .subheadline, color: .tertiaryLabel, lineLimit: 1, style: Style())
    let shown = min(count, 8)
    var tall = false
    for i in 0..<shown where !option(i).description.isEmpty { tall = true }
    self.open(.vstack, Style().spacing(ChatChromeMetrics.choiceOptionSpacing).fill(.horizontal), align: float2(0, 0))
    for i in 0..<shown {
      let entry = option(i)
      let bit = UInt8(1) << UInt8(i)
      let row = self.listRow(
        entry.label, subtitle: entry.description, selected: picked & bit != 0,
        height: tall ? ChatChromeMetrics.choiceTallRowHeight : ChatChromeMetrics.choiceRowHeight)
      if row.clicked {
        picked = multiSelect ? picked ^ bit : (picked == bit ? 0 : bit)
        self.wantsFrame = true
      }
    }
    self.close()
    let typed = allowOther && !other.allSatisfy(\.isWhitespace)
    if allowOther {
      let before = typed
      self.textField("Other answer", text: &other, prompt: "Other\u{2026}", .fill(.horizontal))
      // A typed answer replaces a single pick.
      if !multiSelect, !before, !other.allSatisfy(\.isWhitespace), picked != 0 { picked = 0; self.wantsFrame = true }
    }
    let ready = picked != 0 || (allowOther && !other.allSatisfy(\.isWhitespace))
    self.open(.hstack, Style().spacing(ChatChromeMetrics.approvalButtonSpacing).fill(.horizontal), align: float2(0, 0.5))
    self.spacer()
    let submitted = self.button("Submit", style: .borderedProminent, .disabled(!ready)) && ready
    self.close()
    self.close()
    return submitted
  }

  // MARK: Chat message

  /// One turn of a conversation, the retained `ChatMessage`: a title row (`title`, and `detail`
  /// at the trailing edge, e.g. "sent mid-turn"; empty for none) over `content`. A user turn sits
  /// on a filled bubble, an assistant's on the page, a system note is centred and has no title
  /// row (draw its text in `.callout`, `.tertiaryLabel`, as the retained one sets it for you).
  /// `dimmed` half-fades a rewound turn. `streaming` puts three pulsing dots after the content
  /// (`typingIndicator`): a reply with no text yet. `actions` records the app's buttons (copy,
  /// retry, edit, branch) at the title row's trailing edge (after the content for a system
  /// note), faded in while the pointer is over the message, or always with
  /// `alwaysShowsActions`; faded out, they are still recorded, so automation reaches them by
  /// label. Give messages that share a parent an id each (`ui.id(index:)`). Not in SwiftUI.
  ///
  ///     ui.chatMessage(role: .assistant, title: "Claude", streaming: reply.isEmpty) {
  ///       ui.markdownText(reply)
  ///     } actions: {
  ///       if ui.button("Copy", style: .borderless) { copy(reply) }
  ///     }
  public func chatMessage(
    role: ChatMessageRole, title: ImText, detail: ImText = .empty, dimmed: Bool = false, streaming: Bool = false,
    alwaysShowsActions: Bool = false, _ style: Style = .none, content: () -> Void, actions: () -> Void = {}
  ) {
    let theme = self.theme
    let key = self.id("Chat message")
    // Hovered while the pointer is anywhere over it, its buttons included: hit against last
    // frame's rect, as a drop target is.
    let state = self.interact(key, disabled: true)
    let r = self.interactions.values[state.slot].rect, c = self.interactions.values[state.slot].clip
    let p = self.pointer
    let inside = self.pointerInside && r.z > 0 && p.x >= max(r.x, c.x) && p.x < min(r.x + r.z, c.z)
      && p.y >= max(r.y, c.y) && p.y < min(r.y + r.w, c.w)
    let fade = self.animated(
      "Chat message actions", to: inside || alwaysShowsActions ? 1 : 0, duration: Double(ChatChromeMetrics.actionsFade),
      curve: .easeOut)
    var column = Self.fillWidth(style).spacing(theme.spacing.sm)
    switch role {
    case .user:
      column = column.padding(ChatChromeMetrics.messagePadding).background(.fill).cornerRadius(theme.radii.lg)
    case .assistant:
      column = column.padding(horizontal: ChatChromeMetrics.messagePadding)
    case .system:
      break
    }
    if dimmed { column = Self.faded(column, ChatChromeMetrics.dimmedOpacity) }
    self.open(
      .vstack, column, id: key, align: role == .system ? float2(0.5, 0) : float2(0, 0), flags: .interactive,
      interact: state.slot)
    if role != .system {
      var titleFont = theme.typography.subheadline
      titleFont.weight = .semibold
      self.open(.hstack, Style().spacing(theme.spacing.sm).fill(.horizontal), align: float2(0, 0.5))
      self.appendText(title, role: self.font(titleFont), color: .secondaryLabel, lineLimit: 1, style: Style())
      self.spacer()
      if !detail.isEmpty {
        self.appendText(detail, role: .subheadline, color: .tertiaryLabel, lineLimit: 1, style: Style())
      }
      self.messageActions(fade, actions)
      self.close()
    }
    self.open(
      .vstack, Style().spacing(theme.spacing.sm).fill(.horizontal), align: role == .system ? float2(0.5, 0) : float2(0, 0))
    content()
    self.close()
    if streaming {
      self.typingIndicator(.padding(top: ChatChromeMetrics.typingInset, bottom: ChatChromeMetrics.typingInset))
    }
    if role == .system { self.messageActions(fade, actions) }
    self.close()
  }

  /// `style` with everything under it drawn at `opacity`, as the retained `EffectElement` draws:
  /// a rewound turn, the actions fading.
  static func faded(_ style: Style, _ opacity: Float) -> Style {
    var s = style
    s.effect.opacity *= opacity
    s.hasEffect = true
    return s
  }

  /// A message's action buttons at `opacity`; left out of layout when `actions` records none.
  private func messageActions(_ opacity: Float, _ actions: () -> Void) {
    let row = self.open(.hstack, Self.faded(Style().spacing(ChatChromeMetrics.actionSpacing), opacity), align: float2(1, 0.5))
    actions()
    self.close()
    if self.nodes.firstChild[Int(row)] < 0 { self.nodes.flags[Int(row)].insert(.hidden) }
  }

  // MARK: Typing indicator

  /// Three dots that pulse in turn, the retained `TypingIndicator`: a reply on its way with no
  /// text yet. Steps at 30 Hz on wakes (`TypingDots`), so a window showing it draws 30 frames a
  /// second and none once it is gone. Not in SwiftUI.
  ///
  ///     if reply.isEmpty { ui.typingIndicator() }
  public func typingIndicator(_ style: Style = .none, color: float4 = .secondaryLabel) {
    let now = self.time
    self.open(.hstack, style.spacing(TypingDots.gap), align: float2(0, 0.5))
    for index in 0..<TypingDots.count {
      self.circle(
        color.withAlpha(TypingDots.opacity(index, at: now)),
        .frame(width: TypingDots.diameter, height: TypingDots.diameter))
    }
    self.close()
    self.wake(at: TypingDots.nextStep(after: now))
  }

  // MARK: Thinking block

  /// The model's reasoning, folded, the retained `ThinkingBlock`: a row that says it is thinking
  /// ("Thinking…" while `streaming`) or, after, `summary` ("Thought for 4 s · ~250 tokens"; empty
  /// is "Thought"), and under it, while `expanded`, what it thought in a quote with a bar down its
  /// edge ("No thinking text was shared." when `text` is empty). A click on the row flips
  /// `expanded` (the caller's) and the result is true on that frame. Give blocks that share a
  /// parent an id each (`ui.id(index:)`). Not in SwiftUI.
  ///
  ///     ui.thinkingBlock(thought, streaming: false, summary: "Thought for 4 s", expanded: &open)
  @discardableResult
  public func thinkingBlock(
    _ text: ImText, streaming: Bool = false, summary: ImText = .empty, expanded: inout Bool, _ style: Style = .none
  ) -> Bool {
    let theme = self.theme
    let id = self.id("Thinking block")
    let state = self.interact(id)
    let toggled = state.clicked
    if toggled {
      expanded.toggle()
      self.wantsFrame = true
    }
    var italic = theme.typography.callout
    italic.isItalic = true
    let title: ImText = streaming ? "Thinking\u{2026}" : (summary.isEmpty ? "Thought" : summary)
    self.open(.vstack, Self.fillWidth(style).spacing(ChatChromeMetrics.thinkingBodySpacing), align: float2(0, 0))
    let meta = self.nodes.metas.append(NodeMeta(label: title, role: .button, value: expanded ? 1 : 0))
    self.open(
      .hstack,
      Style().frame(height: ChatChromeMetrics.thinkingHeaderHeight).frame(maxWidth: .infinity)
        .spacing(ChatChromeMetrics.thinkingHeaderSpacing),
      id: id, align: float2(0, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    self.animatedIcon(.chevronRight, active: expanded, color: .secondaryLabel)
    self.appendText(title, role: self.font(italic), color: .secondaryLabel, lineLimit: 1, style: Style())
    self.close()
    if expanded {
      self.open(
        .hstack, Style().spacing(ChatChromeMetrics.quoteGap).fill(.horizontal), align: float2(0, 0))
      self.divider(thickness: ChatChromeMetrics.quoteBar)
      if text.isEmpty {
        self.appendText("No thinking text was shared.", role: .callout, color: .tertiaryLabel, lineLimit: 0, style: Style())
      } else {
        self.appendText(text, role: .callout, color: .secondaryLabel, lineLimit: 0, style: Style())
      }
      self.close()
    }
    self.close()
    return toggled
  }
}
