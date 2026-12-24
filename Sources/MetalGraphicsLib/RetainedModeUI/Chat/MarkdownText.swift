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
  /// A list item's marker column, and each nesting level's inset. The column is at least this
  /// wide, and as wide as the widest marker of its list at its level ("10." in a list that
  /// reaches ten), so the markers of a list line up and none wraps.
  public static let markerWidth: Float = 16
  public static let itemSpacing: Float = 6
  public static let levelInset: Float = 16
  public static let markerColor: float4 = .secondaryLabel
  public static let quoteColor: float4 = .secondaryLabel
  /// What a link with no style of its own is drawn in.
  public static let plainLinkColor: float4 = .accent
  public static let struckColor: float4 = .secondaryLabel
}

/// Markdown as text: paragraphs, headings, lists of three levels and task lists, fenced code,
/// quotes, pipe tables, horizontal rules, images, and inline bold, italic, strikethrough, code
/// and links. Not in SwiftUI.
///
///     let reply = MarkdownText("Moved **Cube** next to [Key Light](ref:light-1).")
///     reply.onLinkTap = { url in select(url) }
///     reply.codeActions = { block in [Button("Run") { run(block.code) }.buttonStyle(.borderless)] }
///
/// **Code blocks** keep their fence's language, which picks a `TextStyler` through
/// `codeStyler` (Swift and Markdown built in, `MarkdownCode.builtInStyler`); its tokens take the
/// theme's editor colours. Each block has a bar with its language, the app's `codeActions` and
/// Copy, which writes the code to the pasteboard through the main thread (`Pasteboard.write`),
/// says "Copied" for a moment and tells `onCopyCode`. **Images** (a paragraph that is only
/// `![alt](source)`) are drawn by `attachments`, a `TextAttachmentProvider` as a `TextEditor`'s
/// block attachments are, at the size it gives for the width; without one, the alt text.
/// **Tables** are a `Grid` with a header row, each column aligned as its delimiter says.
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
        self.blockViews = self.makeBlockViews(self.blockViews.map(\.block), keeping: [])
        self.alignMarkers(nil)
        self.column.applyContent(self.blockViews.map(\.element))
      }
    }
  }
  public var onLinkTap: ((URL) -> Void)?
  /// The styler for a code block's language ("swift"; empty for none); nil draws it plain.
  /// Setting it makes the code blocks again.
  public var codeStyler: (String) -> TextStyler? = MarkdownCode.builtInStyler {
    didSet { self.remake { if case .code = $0 { true } else { false } } }
  }
  /// The app's buttons in a code block's bar, before Copy: AIStudio's Run. Setting it makes the
  /// code blocks again.
  public var codeActions: ((MarkdownCodeBlock) -> [UIElement])? {
    didSet { self.remake { if case .code = $0 { true } else { false } } }
  }
  /// After a code block's Copy wrote its code to the pasteboard.
  public var onCopyCode: ((MarkdownCodeBlock) -> Void)?
  /// What draws the images. Setting it makes the image blocks again.
  public weak var attachments: TextAttachmentProvider? {
    didSet { self.remake { if case .image = $0 { true } else { false } } }
  }
  /// The link under the pointer, nil when it leaves one.
  public var onLinkHover: ((URL?) -> Void)?

  private let column = VStack(alignment: .leading, spacing: MarkdownTextMetrics.blockSpacing)
  private var blockViews: [BlockView] = []
  private var hovered: (block: BlockView, run: Int)?
  private weak var context: UIContext?

  /// One block's element, and what it takes to find and style its links.
  private final class BlockView {
    let block: MarkdownBlock
    /// Which code block it is, for a code block; -1 for any other.
    var codeIndex = -1
    let element: UIElement
    let text: Text?
    let hit: HittableView?
    let help: HelpElement?
    /// A list item's or task's marker column, the inset that puts its text past it, its level,
    /// and how wide its marker is set (0 for a task's checkbox): what `alignMarkers` sizes the
    /// columns of a list by.
    var marker: Frame?
    var markerGap: Padding?
    var markerLevel = 0
    var markerAdvance: Float = 0
    /// What kind of list it starts at its first level: 0 bulleted, 1 numbered, 2 tasks. A list of
    /// another kind right after is a list of its own.
    var markerKind = 0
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
    self.blockViews = self.makeBlockViews(MarkdownBlock.parse(markdown), keeping: [])
    self.alignMarkers(nil)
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
    let views = self.makeBlockViews(MarkdownBlock.parse(markdown), keeping: self.blockViews)
    let old = self.blockViews
    self.blockViews = views
    self.alignMarkers(context)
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

  /// A view per block: the one in `keeping` at the same place when its block (and, for code, its
  /// index) is the same, else a new one.
  private func makeBlockViews(_ blocks: [MarkdownBlock], keeping old: [BlockView]) -> [BlockView] {
    var views: [BlockView] = []
    views.reserveCapacity(blocks.count)
    var codeIndex = 0
    for (index, block) in blocks.enumerated() {
      var code = -1
      if case .code = block {
        code = codeIndex
        codeIndex += 1
      }
      if index < old.count, old[index].block == block, old[index].codeIndex == code {
        views.append(old[index])
      } else {
        let view = self.makeBlockView(block, codeIndex: code)
        view.codeIndex = code
        views.append(view)
      }
    }
    return views
  }

  /// Sizes the marker columns of each list, a run of item and task blocks whose first-level items
  /// are of one kind, to its widest marker at each level, at least `markerWidth`: a list that
  /// reaches "10." widens all its columns together. One pass over the blocks; a column whose
  /// width is unchanged is not touched, so a streamed token re-sizes nothing here unless it adds
  /// a wider marker.
  private func alignMarkers(_ context: UIContext?) {
    let views = self.blockViews
    var start = 0
    while start < views.count {
      guard views[start].marker != nil else {
        start += 1
        continue
      }
      var end = start
      // The levels are 0...2 (`MarkdownBlock.item`): one widest per level.
      var widest = SIMD4<Float>(repeating: MarkdownTextMetrics.markerWidth)
      var kind = -1
      while end < views.count, views[end].marker != nil {
        if views[end].markerLevel == 0 {
          if kind >= 0, views[end].markerKind != kind { break }
          kind = views[end].markerKind
        }
        let level = min(max(views[end].markerLevel, 0), 3)
        widest[level] = max(widest[level], views[end].markerAdvance.rounded(.up))
        end += 1
      }
      for view in views[start..<end] {
        guard let column = view.marker else { continue }
        let width = widest[min(max(view.markerLevel, 0), 3)]
        guard column.width != width else { continue }
        let gap = Inset(left: width + MarkdownTextMetrics.itemSpacing)
        if let context {
          column.setWidth(width, context)
          view.markerGap?.setInset(gap, context)
        } else {
          column.width = width
          view.markerGap?.inset = gap
        }
      }
      start = end
    }
  }

  /// Makes the blocks that `which` picks again: a setting they are drawn by changed.
  private func remake(_ which: (MarkdownBlock) -> Bool) {
    var changed = false
    for (index, view) in self.blockViews.enumerated() where which(view.block) {
      let fresh = self.makeBlockView(view.block, codeIndex: view.codeIndex)
      fresh.codeIndex = view.codeIndex
      self.blockViews[index] = fresh
      changed = true
    }
    guard changed else { return }
    self.alignMarkers(self.context)
    if let context = self.context {
      self.column.replaceChildren(self.blockViews.map(\.element), context)
    } else {
      self.column.applyContent(self.blockViews.map(\.element))
    }
  }

  /// The code blocks' views, in order.
  var codeViews: [MarkdownCodeView] { self.blockViews.compactMap { $0.element as? MarkdownCodeView } }

  private func environment(_ span: MarkdownSpan, url: URL?, hovered: Bool) -> TextEnvironment {
    var environment = TextEnvironment()
    if span.code { environment = environment.font(MarkdownTextMetrics.codeFont) }
    if span.strikethrough { environment = environment.strikethrough(true) }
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

  private func makeBlockView(_ block: MarkdownBlock, codeIndex: Int) -> BlockView {
    switch block {
    case .paragraph(let source):
      return self.linked(block, font: MarkdownTextMetrics.bodyFont, source: source) { $0 }
    case .heading(let level, let source):
      return self.linked(block, font: level >= 3 ? MarkdownTextMetrics.subheadingFont : MarkdownTextMetrics.headingFont, source: source) { $0 }
    case .item(let level, let marker, let source):
      let font = MarkdownTextMetrics.bodyFont
      let column = Text(marker).font(font).foregroundColor(MarkdownTextMetrics.markerColor)
        .frame(width: MarkdownTextMetrics.markerWidth, alignment: .leading)
      let view = self.item(block, level: level, column: column, source: source)
      // Its advance on one line: what the column must hold for it not to wrap.
      view.markerAdvance = caretOffsets(marker, font: font).last ?? 0
      view.markerKind = marker.first?.isNumber == true ? 1 : 0
      return view
    case .task(let level, let checked, let source):
      let column = MarkdownCheckbox.make(checked: checked)
        .padding(Inset(top: MarkdownBlockMetrics.checkboxTop))
        .frame(width: MarkdownTextMetrics.markerWidth, alignment: .leading)
      let view = self.item(block, level: level, column: column, source: source)
      view.markerKind = 2
      return view
    case .quote(let source):
      return self.linked(block, font: MarkdownTextMetrics.bodyFont, source: source, color: MarkdownTextMetrics.quoteColor) { text in
        ChatChrome.quoted(text)
      }
    case .code(let language, let source):
      let info = MarkdownCodeBlock(index: codeIndex, language: language, code: source)
      let view = MarkdownCodeView(info, styler: self.codeStyler(language), actions: self.codeActions?(info) ?? [])
      view.onCopy = { [weak self] block in self?.onCopyCode?(block) }
      return BlockView(block: block, element: view, text: nil, hit: nil, help: nil, links: [:], spans: [:])
    case .rule:
      let element = Divider().padding(Inset(top: MarkdownBlockMetrics.ruleInset, bottom: MarkdownBlockMetrics.ruleInset))
      return BlockView(block: block, element: element, text: nil, hit: nil, help: nil, links: [:], spans: [:])
    case .image(let alt, let source):
      let element = MarkdownImageView(alt: alt, source: source, provider: self.attachments)
      return BlockView(block: block, element: element, text: nil, hit: nil, help: nil, links: [:], spans: [:])
    case .table(let table):
      return BlockView(block: block, element: self.tableElement(table), text: nil, hit: nil, help: nil, links: [:], spans: [:])
    }
  }

  /// A list item or task: its marker column, and its text past it, as an `HStack` of the two
  /// would set them, top aligned. Not an `HStack`, which shares its width by measuring each
  /// child at no width first: a text at no width is shaped once more, every character a line.
  /// The column's width is known, so the text is offered the rest directly.
  private func item(_ block: MarkdownBlock, level: Int, column: Frame, source: String) -> BlockView {
    var gap: Padding?
    let view = self.linked(block, font: MarkdownTextMetrics.bodyFont, source: source) { text in
      let padded = text.padding(Inset(left: MarkdownTextMetrics.markerWidth + MarkdownTextMetrics.itemSpacing))
      gap = padded
      return ZStack(alignment: .topLeading) {
        column
        padded
      }
      .padding(Inset(left: Float(level) * MarkdownTextMetrics.levelInset))
    }
    view.marker = column
    view.markerGap = gap
    view.markerLevel = level
    return view
  }

  /// A pipe table: a grid in an outline, the header row on the fill and a hairline between rows.
  private func tableElement(_ table: MarkdownTable) -> UIElement {
    func cell(_ source: String, _ alignment: MarkdownTableAlignment, header: Bool) -> UIElement {
      var font = MarkdownTextMetrics.bodyFont
      if header { font.weight = .semibold }
      let (text, _, _) = self.inlineText(source, font: font)
      let frameAlignment: Alignment = switch alignment {
      case .leading: .leading
      case .center: .center
      case .trailing: .trailing
      }
      let padded = text.padding(MarkdownBlockMetrics.cellPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment)
      return header ? padded.background(MarkdownBlockMetrics.tableHeaderFill) : padded
    }
    var rows: [UIElement] = [GridRow { return table.header.indices.map { cell(table.header[$0], table.alignments[$0], header: true) } }]
    for row in table.rows {
      rows.append(Divider(thickness: MarkdownBlockMetrics.tableBorder))
      rows.append(GridRow { return row.indices.map { cell(row[$0], table.alignments[$0], header: false) } })
    }
    let radius = MarkdownTextMetrics.codeRadius
    // At its ideal size, as wide as its columns' widest cells (a wider table runs past the text
    // and is cut): its cells fill their rows and columns (for the header's fill and each
    // column's alignment), which would otherwise take any size offered.
    return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) { rows }
      .fixedSize(horizontal: true, vertical: true)
      .clipShape(.rect(cornerRadius: radius))
      .border(.separator, width: MarkdownBlockMetrics.tableBorder, in: .rect(cornerRadius: radius))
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
    hit.pointer?.tapArea = { [weak view] point in
      guard let view, let run = view.text?.runIndex(atLocal: point) else { return false }
      return view.links[run] != nil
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
