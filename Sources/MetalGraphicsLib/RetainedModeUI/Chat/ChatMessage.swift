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

/// One turn of a conversation: a title row (who, and a trailing note) over content. A user turn
/// sits on a filled bubble, an assistant's on the page, a system note is centred and quiet.
/// Not in SwiftUI.
///
///     ChatMessage(role: .assistant, title: "Claude") {
///       MarkdownText("Done. The cube is **red** now.")
///     }
public final class ChatMessage : SingleChildElement {
  public let role: ChatRole
  public private(set) var title: String
  public private(set) var detail: String?
  public private(set) var isDimmed = false

  private let titleText: Text
  private var detailText: Text?
  private let header: HStack
  private let content: VStack
  private let column: VStack
  private let dimmer: EffectElement

  public init(role: ChatRole, title: String, detail: String? = nil, @UIElementBuilder content: () -> [UIElement] = { [] }) {
    self.role = role
    self.title = title
    self.detail = detail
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
    self.dimmer = EffectElement { body }
    super.init()
    self.content.applyContent(content())
    self.header.applyContent(self.headerContent())
    self.column.applyContent(self.columnContent())
    self.applyContent([self.dimmer])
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
    return children
  }

  private func columnContent() -> [UIElement] {
    self.role == .system ? [self.content] : [self.header, self.content]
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
