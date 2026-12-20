import simd

/// Who a `ChatMessage` is from.
public enum ChatRole: Sendable {
  case user, assistant, system
}

/// A `ChatMessage`'s sizes, type and colours.
public enum ChatMessageMetrics {
  /// Around a user message's bubble content, and either side of an assistant's.
  public static let padding: Float = 10
  /// Between the header and the content, and between content elements.
  public static var spacing: Float { Theme.current.spacing.sm }
  public static var userRadius: Float { Theme.current.radii.lg }
  /// A rewound turn.
  public static let dimmedOpacity: Float = 0.5
  public static var titleFont: TextFont {
    var font = Theme.current.typography.subheadline
    font.weight = .semibold
    return font
  }
  public static var detailFont: TextFont { Theme.current.typography.subheadline }
  public static var systemFont: TextFont { Theme.current.typography.callout }
  /// Between the message's action buttons.
  public static let actionSpacing: Float = 10
  /// Under the content, before the typing dots.
  public static let typingInset: Float = 4
  public static let titleColor: float4 = .secondaryLabel
  public static let detailColor: float4 = .tertiaryLabel
  public static let userFill: float4 = .fill
}

/// What the chat components share: a bar down the leading edge, a glyph's square.
enum ChatChrome {
  /// A 2 pt bar on the left of `content`, which is inset 10 from it: a quote, a thought.
  static func quoted(_ content: UIElement) -> UIElement {
    content
      .padding(Inset(left: 10))
      .overlay(alignment: .leading) { Rectangle(.separator).frame(width: 2) }
  }

  /// A fixed square a status glyph sits in, centred; swap the glyph with `setChild`.
  static func glyphSlot(side: Float, _ glyph: UIElement) -> Frame {
    Frame(width: side, height: side) { glyph }
  }

  /// A 1 pt-line ring, `side` across: an outline circle.
  static func ring(side: Float, color: float4) -> UIElement {
    Rectangle(.clear).frame(width: side, height: side).border(color, width: 1.2, in: .circle)
  }

  /// A filled circle, `side` across.
  static func dot(side: Float, color: float4) -> UIElement {
    Rectangle(.clear).frame(width: side, height: side).background(color, in: .circle)
  }
}

/// When a `ChatMessage` shows its action buttons.
public enum ChatMessageActionsVisibility: Sendable {
  /// While the pointer is over the message: a transcript's copy, retry, edit and branch.
  case onHover
  /// Always: for a message whose actions are its point, or while a keyboard user works them.
  case always
}

/// One turn of a conversation: a title row (who, a trailing note, and the app's action buttons)
/// over content. A user turn sits on a filled bubble, an assistant's on the page, a system note
/// is centred and quiet. Not in SwiftUI.
///
///     ChatMessage(role: .assistant, title: "Claude", isStreaming: true) {
///       MarkdownText("")
///     } actions: {
///       Button("Copy") { copy(turn) }.buttonStyle(.borderless)
///       Button("Retry") { retry(turn) }.buttonStyle(.borderless)
///     }
///
/// **Actions** sit at the trailing edge of the title row (after the content for a system note).
/// They show while the message is hovered (`actionsVisibility`), fading in and out with the
/// theme's hover motion; hidden, they are still in the tree, so automation and the keyboard
/// reach them by their labels, and a click on one first hovers the message. Give each a label:
/// a title, or `.help` on an icon.
///
/// **Streaming**: while `isStreaming`, three pulsing dots (`TypingIndicator`) follow the content,
/// for a reply with no text yet. Set it off when the first text arrives (or the turn ends): the
/// dots are unmounted and the window idles again.
public final class ChatMessage : SingleChildElement {
  public let role: ChatRole
  public private(set) var title: String
  public private(set) var detail: String?
  public private(set) var isDimmed = false
  public private(set) var isStreaming: Bool
  public private(set) var actionsVisibility: ChatMessageActionsVisibility = .onHover
  /// Whether the pointer is over the message.
  public private(set) var isHovered = false
  /// The app's action buttons, as last set.
  public private(set) var actions: [UIElement] = []

  private let titleText: Text
  private var detailText: Text?
  private let header: HStack
  private let content: VStack
  private let column: VStack
  private let dimmer: EffectElement
  private let hover: HittableView
  /// The action buttons, faded out while the message is not hovered.
  private let actionsRow: HStack
  private let actionsFade: EffectElement
  private var typing: UIElement?
  private weak var context: UIContext?

  public init(
    role: ChatRole, title: String, detail: String? = nil, isStreaming: Bool = false,
    @UIElementBuilder content: () -> [UIElement] = { [] }, @UIElementBuilder actions: () -> [UIElement] = { [] }
  ) {
    self.role = role
    self.title = title
    self.detail = detail
    self.isStreaming = isStreaming
    let actionsRow = HStack(spacing: ChatMessageMetrics.actionSpacing)
    self.actionsRow = actionsRow
    self.actionsFade = EffectElement(opacity: 0) { actionsRow }
    self.titleText = Text(title)
      .font(ChatMessageMetrics.titleFont)
      .foregroundColor(ChatMessageMetrics.titleColor)
      .lineLimit(1)
    self.header = HStack(spacing: ChatMessageMetrics.spacing)
    self.content = VStack(alignment: role == .system ? .center : .leading, spacing: ChatMessageMetrics.spacing)
    let column = VStack(alignment: .leading, spacing: ChatMessageMetrics.spacing)
    self.column = column
    let body: UIElement
    switch role {
    case .user:
      body = column
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ChatMessageMetrics.padding)
        .background(ChatMessageMetrics.userFill, in: .rect(cornerRadius: ChatMessageMetrics.userRadius))
    case .assistant:
      body = column
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Inset(left: ChatMessageMetrics.padding, right: ChatMessageMetrics.padding))
    case .system:
      let styled = TextStyleElement(
        overrides: TextEnvironment().font(ChatMessageMetrics.systemFont).foregroundColor(ChatMessageMetrics.detailColor)
          .multilineTextAlignment(.center)
      ) { column }
      body = styled.frame(maxWidth: .infinity, alignment: .center)
    }
    let dimmer = EffectElement { body }
    self.dimmer = dimmer
    self.hover = dimmer.onHover { _, _ in }
    super.init()
    self.content.applyContent(content())
    self.actions = actions()
    self.actionsRow.applyContent(self.actions)
    if isStreaming { self.typing = Self.makeTyping() }
    self.header.applyContent(self.headerContent())
    self.column.applyContent(self.columnContent())
    self.applyContent([self.hover])
    self.hover.onHover = { [weak self] hovered, _ in self?.setHovered(hovered) }
  }

  private static func makeTyping() -> UIElement {
    TypingIndicator()
      .foregroundColor(ChatMessageMetrics.titleColor)
      .padding(Inset(top: ChatMessageMetrics.typingInset, bottom: ChatMessageMetrics.typingInset))
  }

  private func headerContent() -> [UIElement] {
    var children: [UIElement] = [self.titleText, Spacer()]
    if let detail = self.detail {
      let text = self.detailText ?? Text(detail)
        .font(ChatMessageMetrics.detailFont)
        .foregroundColor(ChatMessageMetrics.detailColor)
        .lineLimit(1)
      self.detailText = text
      children.append(text)
    }
    if self.role != .system, !self.actions.isEmpty { children.append(self.actionsFade) }
    return children
  }

  private func columnContent() -> [UIElement] {
    var children: [UIElement] = self.role == .system ? [self.content] : [self.header, self.content]
    if let typing = self.typing { children.append(typing) }
    if self.role == .system, !self.actions.isEmpty { children.append(self.actionsFade) }
    return children
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
    if self.isHovered {
      self.isHovered = false
      self.actionsFade.opacity = self.actionsShown ? 1 : 0
    }
  }

  private var actionsShown: Bool { self.actionsVisibility == .always || self.isHovered }

  private func setHovered(_ hovered: Bool) {
    guard hovered != self.isHovered else { return }
    self.isHovered = hovered
    self.updateActionsFade(animated: true)
  }

  private func updateActionsFade(animated: Bool) {
    let target: Float = self.actionsShown ? 1 : 0
    guard let context = self.context else {
      self.actionsFade.opacity = target
      return
    }
    self.actionsFade.setOpacity(target, context, animation: animated ? Theme.current.motion.hover : nil)
  }

  /// The app's action buttons (copy, retry, edit, branch), at the title row's trailing edge;
  /// empty for none. Each needs a label for automation: a title, or `.help` on an icon.
  public func setActions(_ elements: [UIElement], _ context: UIContext) {
    let had = !self.actions.isEmpty
    self.actions = elements
    self.actionsRow.replaceChildren(elements, context)
    guard had != !elements.isEmpty else { return }
    if self.role == .system {
      self.column.replaceChildren(self.columnContent(), context)
    } else {
      self.header.replaceChildren(self.headerContent(), context)
    }
  }

  /// The door `@Component` attaches `actions:` through.
  public func replaceActions(_ elements: [UIElement], _ context: UIContext, animation: UIAnimation? = nil) {
    self.setActions(elements, context)
  }

  /// When the actions show: while hovered (the default), or always. Redraws only.
  public func setActionsVisibility(_ visibility: ChatMessageActionsVisibility, _ context: UIContext) {
    guard visibility != self.actionsVisibility else { return }
    self.actionsVisibility = visibility
    self.updateActionsFade(animated: false)
  }

  /// Three pulsing dots after the content while on: a reply with no text yet. Off unmounts them,
  /// and the window idles.
  public func setStreaming(_ streaming: Bool, _ context: UIContext) {
    guard streaming != self.isStreaming else { return }
    self.isStreaming = streaming
    self.typing = streaming ? Self.makeTyping() : nil
    self.column.replaceChildren(self.columnContent(), context)
  }

  public func setTitle(_ title: String, _ context: UIContext) {
    guard title != self.title else { return }
    self.title = title
    self.titleText.setText(title, context)
  }

  /// The trailing note in the header, e.g. "sent mid-turn"; nil for none.
  public func setDetail(_ detail: String?, _ context: UIContext) {
    guard detail != self.detail else { return }
    let had = self.detail != nil
    self.detail = detail
    if let detail, had {
      self.detailText?.setText(detail, context)
    } else {
      self.detailText?.setText(detail ?? "", context)
      self.header.replaceChildren(self.headerContent(), context)
    }
  }

  public func setContent(_ elements: [UIElement], _ context: UIContext) {
    self.content.replaceChildren(elements, context)
  }

  /// The door `@Component` attaches the content through.
  public func replaceChildren(_ elements: [UIElement], _ context: UIContext, animation: UIAnimation? = nil) {
    self.content.replaceChildren(elements, context, animation: animation)
  }

  /// Half-faded, for a turn that was rewound. Redraws only.
  public func setDimmed(_ dimmed: Bool, _ context: UIContext) {
    guard dimmed != self.isDimmed else { return }
    self.isDimmed = dimmed
    self.dimmer.setOpacity(dimmed ? ChatMessageMetrics.dimmedOpacity : 1, context)
  }
}
