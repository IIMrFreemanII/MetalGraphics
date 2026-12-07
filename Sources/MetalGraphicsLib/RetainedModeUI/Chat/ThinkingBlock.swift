import simd

/// A `ThinkingBlock`'s sizes, type and colours.
public enum ThinkingBlockMetrics {
  public static let headerHeight: Float = 22
  public static let headerSpacing: Float = 6
  /// Between the header and the body.
  public static let bodySpacing: Float = 2
  public static var font: TextFont { Theme.current.typography.callout }
  public static let color: float4 = .secondaryLabel
  public static let emptyColor: float4 = .tertiaryLabel
  public static let streamingTitle = "Thinking\u{2026}"
  public static let defaultSummary = "Thought"
  public static let emptyText = "No thinking text was shared."
}

/// The model's reasoning, folded: a row that says it is thinking (or for how long it did), and
/// under it, when opened, what it thought. Not in SwiftUI.
///
///     let thinking = ThinkingBlock(text: "Compare the two options\u{2026}")
///     thinking.setStreaming(false, summary: "Thought for 4 s", context)
public final class ThinkingBlock : SingleChildElement {
  public private(set) var text: String
  public private(set) var isStreaming: Bool
  public private(set) var summary: String?
  public private(set) var isExpanded = false

  private let label: Text
  private let chevron: AnimatedIcon
  private let header: UIElement
  private let body: UIElement
  private let bodyText: Text
  private let column = VStack(alignment: .leading, spacing: ThinkingBlockMetrics.bodySpacing)
  private weak var context: UIContext?

  public init(text: String = "", isStreaming: Bool = true, summary: String? = nil) {
    self.text = text
    self.isStreaming = isStreaming
    self.summary = summary
    let label = Text(Self.title(isStreaming, summary))
      .font(ThinkingBlockMetrics.font)
      .italic()
      .foregroundColor(ThinkingBlockMetrics.color)
      .lineLimit(1)
    self.label = label
    let chevron = AnimatedIcon(.chevronRight, active: false).foregroundColor(ThinkingBlockMetrics.color)
    self.chevron = chevron
    let hit = HStack(spacing: ThinkingBlockMetrics.headerSpacing) {
      chevron
      label
    }
    .frame(height: ThinkingBlockMetrics.headerHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .onTap { _ in }
    hit.pointerStyle = .link
    self.header = hit
    let bodyText = Text(text.isEmpty ? ThinkingBlockMetrics.emptyText : text)
      .font(ThinkingBlockMetrics.font)
      .foregroundColor(text.isEmpty ? ThinkingBlockMetrics.emptyColor : ThinkingBlockMetrics.color)
    self.bodyText = bodyText
    self.body = ChatChrome.quoted(bodyText)
    super.init()
    self.column.applyContent([hit])
    self.applyContent([self.column])
    hit.onTap = { [unowned self] _ in
      guard let context = self.context else { return }
      self.setIsExpanded(!self.isExpanded, context)
    }
  }

  private static func title(_ streaming: Bool, _ summary: String?) -> String {
    streaming ? ThinkingBlockMetrics.streamingTitle : (summary ?? ThinkingBlockMetrics.defaultSummary)
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  /// The thinking so far. Called as it streams: reshapes the body's text, and only while open
  /// does it cost anything to draw.
  public func setText(_ text: String, _ context: UIContext) {
    guard text != self.text else { return }
    let wasEmpty = self.text.isEmpty
    self.text = text
    self.bodyText.setText(text.isEmpty ? ThinkingBlockMetrics.emptyText : text, context)
    if wasEmpty != text.isEmpty {
      self.bodyText.setForegroundColor(text.isEmpty ? ThinkingBlockMetrics.emptyColor : ThinkingBlockMetrics.color, context)
    }
  }

  /// "Thinking\u{2026}" while streaming; after, `summary` ("Thought for 4 s \u{00B7} ~250 tokens"), or "Thought".
  public func setStreaming(_ streaming: Bool, summary: String?, _ context: UIContext) {
    guard streaming != self.isStreaming || summary != self.summary else { return }
    self.isStreaming = streaming
    self.summary = summary
    self.label.setText(Self.title(streaming, summary), context)
  }

  public func setIsExpanded(_ expanded: Bool, _ context: UIContext) {
    guard expanded != self.isExpanded else { return }
    self.isExpanded = expanded
    self.chevron.setActive(expanded, context)
    self.column.replaceChildren(expanded ? [self.header, self.body] : [self.header], context)
  }
}
