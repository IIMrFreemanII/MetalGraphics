import Foundation
import simd

/// How a `MarkdownText` draws one of its links: a palette hue, struck through for a reference
/// that no longer exists, with a tooltip.
public struct MarkdownLinkStyle: Sendable, Equatable {
  public var hue: ThemeHue
  public var isStruck: Bool
  public var help: String?

  public init(hue: ThemeHue, isStruck: Bool = false, help: String? = nil) {
    self.hue = hue
    self.isStruck = isStruck
    self.help = help
  }
}

/// A `MarkdownText`'s sizes and type.
public enum MarkdownTextMetrics {
  /// Between blocks.
  public static var blockSpacing: Float { Theme.current.spacing.xs }
  public static var bodyFont: TextFont { Theme.current.typography.body }
  public static var headingFont: TextFont { Theme.current.typography.headline }
  public static var subheadingFont: TextFont {
    var font = Theme.current.typography.subheadline
    font.weight = .semibold
    return font
  }
  /// Code blocks and inline code.
  public static var codeFont: TextFont { Theme.current.typography.monoSmall }
  public static let codePadding: Float = 8
  public static var codeRadius: Float { Theme.current.radii.sm }
  public static let codeFill: float4 = .fill
  /// A list item's marker column, and each nesting level's inset.
  public static let markerWidth: Float = 16
  public static let itemSpacing: Float = 6
  public static let levelInset: Float = 16
  public static let markerColor: float4 = .secondaryLabel
  public static let quoteColor: float4 = .secondaryLabel
  /// What a link with no style of its own is drawn in.
  public static let plainLinkColor: float4 = .accent
  public static let struckColor: float4 = .secondaryLabel
}

/// A markdown subset as text: paragraphs, headings, lists of two levels, fenced code, quotes,
/// and inline bold, italic, code and links. Not in SwiftUI.
///
///     let reply = MarkdownText("Moved **Cube** next to [Key Light](ref:light-1).")
///     reply.onLinkTap = { url in select(url) }
///
/// Meant for text that streams in: `setMarkdown` is called with the whole text each time it
/// grows, and only the blocks whose source changed are made again, so the cost of a token is the
/// last block, not the message. Links are runs of their block's `Text`; the pointer over one
/// shows a hand, and underlines it. Markup that has not been closed yet is drawn as typed.
public final class MarkdownText : SingleChildElement {
  public private(set) var markdown: String

  /// How each link is drawn; nil for a link means `.accent` and an underline. Setting it
  /// redraws the links, as `refreshLinks` does.
  public var linkStyle: ((URL) -> MarkdownLinkStyle?)? {
    didSet {
      if let context = self.context {
        self.refreshLinks(context)
      } else {
        self.blockViews = self.blockViews.map { self.makeBlockView($0.block) }
        self.column.applyContent(self.blockViews.map(\.element))
      }
    }
  }
  public var onLinkTap: ((URL) -> Void)?
  /// The link under the pointer, nil when it leaves one.
  public var onLinkHover: ((URL?) -> Void)?

  private let column = VStack(alignment: .leading, spacing: MarkdownTextMetrics.blockSpacing)
  private var blockViews: [BlockView] = []
  private var hovered: (block: BlockView, run: Int)?
  private weak var context: UIContext?

  /// One block's element, and what it takes to find and style its links.
  private final class BlockView {
    let block: MarkdownBlock
    let element: UIElement
    let text: Text?
    let hit: HittableView?
    let help: HelpElement?
    /// Run index to the link it is.
    var links: [Int: URL]
    var spans: [Int: MarkdownSpan]

    init(block: MarkdownBlock, element: UIElement, text: Text?, hit: HittableView?, help: HelpElement?, links: [Int: URL], spans: [Int: MarkdownSpan]) {
      self.block = block
      self.element = element
      self.text = text
      self.hit = hit
      self.help = help
      self.links = links
      self.spans = spans
    }
  }

  public init(_ markdown: String) {
    self.markdown = markdown
    super.init()
    self.blockViews = MarkdownBlock.parse(markdown).map { self.makeBlockView($0) }
    self.column.applyContent(self.blockViews.map(\.element))
    self.applyContent([self.column])
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
    self.hovered = nil
  }

  /// The elements of the blocks, in order: what a test or an inspector compares to see which
  /// blocks were kept.
  var blockElements: [UIElement] { self.blockViews.map(\.element) }

  /// A new source: the blocks whose text is the same keep their elements.
  public func setMarkdown(_ markdown: String, _ context: UIContext) {
    guard markdown != self.markdown else { return }
    self.markdown = markdown
    let blocks = MarkdownBlock.parse(markdown)
    var views: [BlockView] = []
    views.reserveCapacity(blocks.count)
    for (index, block) in blocks.enumerated() {
      if index < self.blockViews.count, self.blockViews[index].block == block {
        views.append(self.blockViews[index])
      } else {
        views.append(self.makeBlockView(block))
      }
    }
    let old = self.blockViews
    self.blockViews = views
    if views.count != old.count || zip(views, old).contains(where: { $0 !== $1 }) {
      self.column.replaceChildren(views.map(\.element), context)
    }
    if let hovered = self.hovered, !views.contains(where: { $0 === hovered.block }) {
      self.hovered = nil
      self.onLinkHover?(nil)
    }
  }

  /// Asks `linkStyle` again for every link: its labels or states changed.
  public func refreshLinks(_ context: UIContext) {
    for view in self.blockViews {
      guard let text = view.text else { continue }
      for (run, url) in view.links {
        let isHovered = self.hovered.map { $0.block === view && $0.run == run } ?? false
        text.setRunStyle(Text.RunStyle(run, self.environment(view.spans[run] ?? MarkdownSpan(text: ""), url: url, hovered: isHovered)), context)
      }
      if let hovered = self.hovered, hovered.block === view, let url = view.links[hovered.run] {
        view.help?.setText(self.linkStyle?(url)?.help ?? "", context)
      }
    }
  }

  // MARK: - Blocks

  private func environment(_ span: MarkdownSpan, url: URL?, hovered: Bool) -> TextEnvironment {
    var environment = TextEnvironment()
    if span.code { environment = environment.font(MarkdownTextMetrics.codeFont) }
    if span.bold { environment = environment.fontWeight(.bold) }
    if span.italic { environment = environment.italic() }
    guard let url else { return environment }
    if let style = self.linkStyle?(url) {
      environment = environment.fontWeight(.medium)
      if style.isStruck {
        environment = environment.foregroundColor(MarkdownTextMetrics.struckColor).strikethrough(true)
      } else {
        environment = environment.foregroundColor(.hue(style.hue))
      }
      if hovered { environment = environment.underline(true) }
    } else {
      environment = environment.foregroundColor(MarkdownTextMetrics.plainLinkColor).underline(true)
    }
    return environment
  }

  /// The text of one block's inline markup, with its links tracked.
  private func inlineText(_ source: String, font: TextFont, color: float4? = nil) -> (Text, [Int: URL], [Int: MarkdownSpan]) {
    let spans = MarkdownInline.parse(source)
    var runs: [TextRun] = []
    var links: [Int: URL] = [:]
    var linkSpans: [Int: MarkdownSpan] = [:]
    for span in spans {
      if let url = span.url {
        links[runs.count] = url
        linkSpans[runs.count] = span
      }
      runs.append(TextRun(span.text, style: self.environment(span, url: span.url, hovered: false)))
    }
    let text = Text(runs: runs).font(font)
    if let color { _ = text.foregroundColor(color) }
    return (text, links, linkSpans)
  }

  private func makeBlockView(_ block: MarkdownBlock) -> BlockView {
    switch block {
    case .paragraph(let source):
      return self.linked(block, font: MarkdownTextMetrics.bodyFont, source: source) { $0 }
    case .heading(let level, let source):
      return self.linked(block, font: level >= 3 ? MarkdownTextMetrics.subheadingFont : MarkdownTextMetrics.headingFont, source: source) { $0 }
    case .item(let level, let marker, let source):
      return self.linked(block, font: MarkdownTextMetrics.bodyFont, source: source) { text in
        HStack(alignment: .top, spacing: MarkdownTextMetrics.itemSpacing) {
          Text(marker).font(MarkdownTextMetrics.bodyFont).foregroundColor(MarkdownTextMetrics.markerColor)
            .frame(width: MarkdownTextMetrics.markerWidth, alignment: .leading)
          text
        }
        .padding(Inset(left: Float(level) * MarkdownTextMetrics.levelInset))
      }
    case .quote(let source):
      return self.linked(block, font: MarkdownTextMetrics.bodyFont, source: source, color: MarkdownTextMetrics.quoteColor) { text in
        ChatChrome.quoted(text)
      }
    case .code(let source):
      let text = Text(source).font(MarkdownTextMetrics.codeFont)
      let element = text
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MarkdownTextMetrics.codePadding)
        .background(MarkdownTextMetrics.codeFill, in: .rect(cornerRadius: MarkdownTextMetrics.codeRadius))
      return BlockView(block: block, element: element, text: nil, hit: nil, help: nil, links: [:], spans: [:])
    }
  }

  /// A block of inline text; with links, its text answers the pointer.
  private func linked(
    _ block: MarkdownBlock, font: TextFont, source: String, color: float4? = nil, wrap: (UIElement) -> UIElement
  ) -> BlockView {
    let (text, links, spans) = self.inlineText(source, font: font, color: color)
    guard !links.isEmpty else {
      return BlockView(block: block, element: wrap(text), text: text, hit: nil, help: nil, links: [:], spans: [:])
    }
    let hit = text.onContinuousHover { _ in }
    let help = HelpElement("") { wrap(hit) }
    let view = BlockView(block: block, element: help, text: text, hit: hit, help: help, links: links, spans: spans)
    hit.setContinuousHover(.local) { [weak self, weak view] phase in
      guard let self, let view else { return }
      switch phase {
      case .active(let point): self.pointerMoved(over: view, at: point)
      case .ended: self.pointerLeft(view)
      }
    }
    hit.setTapGesture(1, .local) { [weak self, weak view] point in
      guard let self, let view, let run = view.text?.runIndex(atLocal: point), let url = view.links[run] else { return }
      self.onLinkTap?(url)
    }
    return view
  }

  // MARK: - Pointer

  private func pointerMoved(over view: BlockView, at point: float2) {
    let run = view.text?.runIndex(atLocal: point).flatMap { view.links[$0] != nil ? $0 : nil }
    let previous = self.hovered
    if let previous, previous.block === view, previous.run == run { return }
    if let previous {
      self.setHovered(previous.block, previous.run, false)
      self.hovered = nil
    }
    if let run {
      self.hovered = (view, run)
      self.setHovered(view, run, true)
      self.onLinkHover?(view.links[run])
    } else if previous != nil {
      self.onLinkHover?(nil)
    }
  }

  private func pointerLeft(_ view: BlockView) {
    guard let hovered = self.hovered, hovered.block === view else { return }
    self.setHovered(view, hovered.run, false)
    self.hovered = nil
    self.onLinkHover?(nil)
  }

  private func setHovered(_ view: BlockView, _ run: Int, _ isHovered: Bool) {
    guard let context = self.context, let url = view.links[run] else { return }
    view.text?.setRunStyle(Text.RunStyle(run, self.environment(view.spans[run] ?? MarkdownSpan(text: ""), url: url, hovered: isHovered)), context)
    view.hit?.setPointerStyle(isHovered ? .link : nil, context)
    view.help?.setText(isHovered ? (self.linkStyle?(url)?.help ?? "") : "", context)
  }
}
