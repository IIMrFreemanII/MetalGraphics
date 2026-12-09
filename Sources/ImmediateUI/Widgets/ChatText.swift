import Foundation
import MetalGraphicsCore
import simd

// The chat's text components, as the retained `MarkdownText` and `DiffView`: a markdown subset
// and a unified diff card. Both are parsed once, by the caller's document object, when their text
// changes; a frame only records what is parsed. The parsers are the core's (`MarkdownBlock`,
// `MarkdownInline`, `DiffLine`), shared with the retained UI.

/// How a markdown link is drawn: a palette hue, struck through for a reference that no longer
/// exists, with a tooltip. The retained `MarkdownLinkStyle`.
public struct MarkdownLinkLook: Sendable, Equatable {
  public var hue: ThemeHue
  public var isStruck: Bool
  public var help: String?

  public init(hue: ThemeHue, isStruck: Bool = false, help: String? = nil) {
    self.hue = hue
    self.isStruck = isStruck
    self.help = help
  }
}

/// What `markdownText` reports about its links, by their index in `MarkdownDocument` order.
public enum MarkdownLinkEvent: Equatable, Sendable {
  /// The link was clicked (the frame it was).
  case tapped(Int)
  /// The pointer is over this link, or left one (nil).
  case hovered(Int?)
}

/// A markdown source, parsed into what a frame draws: per block, the styled runs of its text in
/// a `RichTextRuns` (bold, italic, code, links in the theme's type roles and the app's link
/// looks), its marker or code text and its links' tooltips in stable bytes. The caller owns it,
/// as an `ImmediateTextEditor` is owned; `setText` parses again only when the text differs, and
/// then only the blocks whose source changed (a streaming message costs its last block). The
/// link look function is asked at parse time, not per frame.
///
///     let reply = MarkdownDocument("Moved **Cube** next to [Key Light](ref:light-1).") { url in look(url) }
///     reply.setText(streamed)
///     if case .tapped(let link)? = ui.markdownText(reply) { select(reply.url(ofLink: link)) }
public final class MarkdownDocument: @unchecked Sendable {
  public private(set) var text: String
  /// How many times the text was parsed: what a test reads to see that an unchanged text was not.
  public private(set) var parseCount = 0
  private let linkLook: ((URL) -> MarkdownLinkLook?)?
  private(set) var blocks: [Block] = []
  /// Every link in order: which block, and which of the block's links.
  private(set) var links: [LinkRef] = []
  /// The link reported as hovered last, -1 for none.
  var reportedHover = -1
  let serial: UInt64
  private nonisolated(unsafe) static var nextSerial: UInt64 = 1

  struct LinkRef: BitwiseCopyable {
    var block: Int32
    var local: Int32
  }

  /// One block as drawn: kept while its source stays the same.
  final class Block: @unchecked Sendable {
    let source: MarkdownBlock
    /// The inline runs (paragraph, heading, item and quote text).
    let runs = RichTextRuns()
    /// Run 0: a list marker or a code block's text; then a tooltip per link that has one.
    let aux = RichTextRuns()
    var linkRuns: [Int32] = []
    var linkURLs: [URL] = []
    /// Run of the link's tooltip in `aux`, -1 for none.
    var linkHelp: [Int32] = []
    var linkColors: [float4] = []
    /// A link with no look: underlined always, not only under the pointer.
    var linkAlwaysUnderlined: [Bool] = []

    init(_ source: MarkdownBlock) { self.source = source }
  }

  public init(_ text: String = "", linkLook: ((URL) -> MarkdownLinkLook?)? = nil) {
    self.text = text
    self.linkLook = linkLook
    self.serial = Self.nextSerial
    Self.nextSerial += 1
    self.parse()
  }

  /// A new source; nothing is parsed when it is the same as the one held.
  public func setText(_ text: String) {
    guard text != self.text else { return }
    self.text = text
    self.parse()
  }

  /// How many links the text has.
  public var linkCount: Int { self.links.count }

  /// The URL of link `index`.
  public func url(ofLink index: Int) -> URL {
    let ref = self.links[index]
    return self.blocks[Int(ref.block)].linkURLs[Int(ref.local)]
  }

  /// The label of link `index`: its text.
  public func label(ofLink index: Int) -> String {
    let ref = self.links[index]
    let block = self.blocks[Int(ref.block)]
    let text = block.runs.text(ofRun: Int(block.linkRuns[Int(ref.local)]))
    return String(decoding: UnsafeRawBufferPointer(start: text.pointer, count: Int(text.length)), as: UTF8.self)
  }

  /// The kinds of block in order, for tests and tooling.
  public var blockSources: [MarkdownBlock] { self.blocks.map(\.source) }

  /// The plain text of block `index`'s inline runs, and each run's style: what a test reads.
  public func runs(ofBlock index: Int) -> [(text: String, bold: Bool, italic: Bool, code: Bool, link: Bool)] {
    let block = self.blocks[index]
    var result: [(String, Bool, Bool, Bool, Bool)] = []
    for r in 0..<block.runs.count {
      let run = block.runs[r]
      let text = block.runs.text(ofRun: r)
      result.append((
        String(decoding: UnsafeRawBufferPointer(start: text.pointer, count: Int(text.length)), as: UTF8.self),
        run.weight == Self.boldCode, run.isItalic, run.role == .monoSmall, block.linkRuns.contains(Int32(r))
      ))
    }
    return result.map { (text: $0.0, bold: $0.1, italic: $0.2, code: $0.3, link: $0.4) }
  }

  private static let boldCode: UInt8 = UInt8(TextFont.Weight.allCases.firstIndex(of: .bold)!) + 1

  private func parse() {
    self.parseCount += 1
    let parsed = MarkdownBlock.parse(self.text)
    var next: [Block] = []
    next.reserveCapacity(parsed.count)
    for (index, source) in parsed.enumerated() {
      if index < self.blocks.count, self.blocks[index].source == source {
        next.append(self.blocks[index])
      } else {
        next.append(self.makeBlock(source))
      }
    }
    self.blocks = next
    self.links.removeAll(keepingCapacity: true)
    for (b, block) in next.enumerated() {
      for l in 0..<block.linkRuns.count { self.links.append(LinkRef(block: Int32(b), local: Int32(l))) }
    }
    if self.reportedHover >= self.links.count { self.reportedHover = -1 }
  }

  private func makeBlock(_ source: MarkdownBlock) -> Block {
    let block = Block(source)
    switch source {
    case .paragraph(let text):
      self.fill(block, text, role: .body, color: .label)
    case .heading(let level, let text):
      self.fill(block, text, role: level >= 3 ? .subheadline : .headline, weight: level >= 3 ? .semibold : nil, color: .label)
    case .item(_, let marker, let text):
      block.aux.append(marker)
      self.fill(block, text, role: .body, color: .label)
    case .quote(let text):
      self.fill(block, text, role: .body, color: .secondaryLabel)
    case .code(let code):
      block.aux.append(code)
    }
    return block
  }

  /// Makes the runs of one block's inline markup.
  private func fill(_ block: Block, _ source: String, role: TextRole, weight: TextFont.Weight? = nil, color: float4) {
    for span in MarkdownInline.parse(source) {
      var runRole = role
      var runWeight = weight
      var runColor = color
      if span.code { runRole = .monoSmall }
      if span.bold { runWeight = .bold }
      var underline = false
      var strike = false
      var underlineColor: float4 = .clear
      var strikeColor: float4 = .clear
      var look: MarkdownLinkLook?
      if let url = span.url {
        look = self.linkLook?(url)
        if let look {
          runWeight = .medium
          if look.isStruck {
            runColor = .secondaryLabel
            strike = true
            strikeColor = .secondaryLabel
          } else {
            runColor = .hue(look.hue)
          }
          underline = true
          underlineColor = .clear
        } else {
          runColor = .accent
          underline = true
          underlineColor = .accent
        }
      }
      let run = block.runs.append(
        span.text, role: runRole, weight: runWeight, italic: span.italic, underline: underline, strikethrough: strike,
        color: runColor, underlineColor: underlineColor, strikethroughColor: strikeColor)
      guard run >= 0, let url = span.url else { continue }
      block.linkRuns.append(Int32(run))
      block.linkURLs.append(url)
      block.linkColors.append(runColor)
      block.linkAlwaysUnderlined.append(look == nil)
      if let help = look?.help, !help.isEmpty {
        block.linkHelp.append(Int32(block.aux.append(help)))
      } else {
        block.linkHelp.append(-1)
      }
    }
  }
}

/// A `MarkdownText`'s sizes, from the theme and the retained component's values.
enum ChatTextMetrics {
  static let codePadding: Float = 8
  static let markerWidth: Float = 16
  static let itemSpacing: Float = 6
  static let levelInset: Float = 16
  static let quoteInset: Float = 10
  static let quoteBarWidth: Float = 2
}

extension ImmediateContext {
  /// A markdown subset: paragraphs, headings, lists of two levels, fenced code, quotes, and
  /// inline bold, italic, code and links, as the retained `MarkdownText`. Draws what `document`
  /// parsed; nothing is parsed here. A link reports its click and the pointer's entering and
  /// leaving it: `.tapped(index)` the frame it is clicked, `.hovered(index)` or `.hovered(nil)`
  /// the frame the pointer moves onto or off one, as many links as `document.linkCount`. A tap
  /// wins the frame it shares with a hover change; the hover is reported the next. A link is
  /// found by automation by its text, and its look's `help` is its tooltip. The pointer over one
  /// is a hand and underlines it.
  ///
  ///     if let event = ui.markdownText(document, .frame(width: 420)) {
  ///       if case .tapped(let link) = event { select(document.url(ofLink: link)) }
  ///     }
  @discardableResult
  public func markdownText(_ document: MarkdownDocument, _ style: Style = .none) -> MarkdownLinkEvent? {
    var tapped = -1
    var hovered = -1
    self.id(document.serial) {
      self.open(.vstack, style.spacing(self.theme.spacing.xs).alignment(.leading), align: float2(0, 0.5))
      for b in 0..<document.blocks.count {
        self.id(index: b) {
          self.markdownBlock(document, b, &hovered, &tapped)
        }
      }
      self.close()
    }
    if tapped >= 0 {
      self.requestFrame()
      return .tapped(tapped)
    }
    if hovered != document.reportedHover {
      document.reportedHover = hovered
      return .hovered(hovered >= 0 ? hovered : nil)
    }
    return nil
  }

  private func markdownBlock(_ document: MarkdownDocument, _ index: Int, _ hovered: inout Int, _ tapped: inout Int) {
    let block = document.blocks[index]
    let theme = self.theme
    switch block.source {
    case .paragraph, .heading:
      self.markdownInline(document, index, block, Style(), &hovered, &tapped)
    case .item(let level, _, _):
      self.open(
        .hstack,
        Style().spacing(ChatTextMetrics.itemSpacing).padding(top: 0, leading: Float(level) * ChatTextMetrics.levelInset, bottom: 0, trailing: 0)
          .alignment(.topLeading), align: float2(0, 0))
      self.appendText(
        block.aux.text(ofRun: 0), role: .body, color: .secondaryLabel, lineLimit: 0,
        style: Style().frame(width: ChatTextMetrics.markerWidth, alignment: .leading))
      self.markdownInline(document, index, block, Style(), &hovered, &tapped)
      self.close()
    case .quote:
      self.open(.zstack, Style().alignment(.topLeading), align: float2(0, 0))
      self.append(.shape, Style().frame(width: ChatTextMetrics.quoteBarWidth).frame(maxHeight: .infinity).background(.separator))
      self.markdownInline(
        document, index, block, Style().padding(top: 0, leading: ChatTextMetrics.quoteInset, bottom: 0, trailing: 0), &hovered, &tapped)
      self.close()
    case .code:
      self.appendText(
        block.aux.text(ofRun: 0), role: .monoSmall, color: .label, lineLimit: 0,
        style: Style().frame(maxWidth: .infinity, alignment: .leading).padding(ChatTextMetrics.codePadding)
          .background(.fill).cornerRadius(theme.radii.sm))
    }
  }

  /// A block's runs as one rich text; with links, in a box that holds a hit node over each.
  private func markdownInline(
    _ document: MarkdownDocument, _ index: Int, _ block: MarkdownDocument.Block, _ style: Style, _ hovered: inout Int,
    _ tapped: inout Int
  ) {
    guard block.linkRuns.count > 0 else {
      self.richText(block.runs, id: "text", style)
      return
    }
    self.open(.zstack, Style().alignment(.topLeading), align: float2(0, 0))
    var first = 0
    while first < document.links.count, Int(document.links[first].block) != index { first += 1 }
    for l in 0..<block.linkRuns.count {
      let global = first + l
      let run = Int(block.linkRuns[l])
      var isHovered = false
      var segment = 0
      self.richTextSegments("text", run: run) { rect in
        let hitID = self.id(UInt64(truncatingIfNeeded: global) << 8 | UInt64(segment & 0xFF))
        segment += 1
        let state = self.interact(hitID)
        var meta = NodeMeta(label: block.runs.text(ofRun: run), role: .button)
        if block.linkHelp[l] >= 0 { meta.help = block.aux.text(ofRun: Int(block.linkHelp[l])) }
        let metaIndex = self.nodes.metas.append(meta)
        self.open(
          .hstack, Style().frame(width: max(rect.z, 1), height: max(rect.w, 1)).offset(x: rect.x, y: rect.y), id: hitID,
          flags: .interactive, interact: state.slot, meta: metaIndex)
        self.close()
        if state.hovered {
          isHovered = true
          self.pointerStyle = .link
        }
        if state.clicked { tapped = global }
      }
      if isHovered { hovered = global }
      let underline = isHovered || block.linkAlwaysUnderlined[l]
      block.runs.setPaint(run, underlineColor: underline ? block.linkColors[l] : .clear)
    }
    self.richText(block.runs, id: "text", style)
    self.close()
  }
}

// MARK: - DiffView

/// A unified diff, parsed into what a card draws: per line its kind and its gutter and text in
/// stable bytes. The caller owns it; `setLines` parses again only when the lines differ. The
/// retained `DiffView` makes its rows again for every change; here a row is two texts, recorded
/// from these.
public final class DiffDocument: @unchecked Sendable {
  public private(set) var lines: [DiffLine]
  /// How many times the lines were turned into rows.
  public private(set) var parseCount = 0

  /// One line as drawn: its kind (0 context, 1 added, 2 removed, 3 hunk) and its runs, the gutter
  /// and then the marker and text, laid out as one line so the gap after the numbers is kept.
  final class Row: @unchecked Sendable {
    let kind: UInt8
    let runs = RichTextRuns()
    init(kind: UInt8) { self.kind = kind }
  }

  private(set) var rows: [Row] = []

  public init(_ lines: [DiffLine] = []) {
    self.lines = lines
    self.parse()
  }

  /// The diff of two texts, `DiffLine.lines(old:new:context:)`.
  public convenience init(old: String, new: String, context: Int = 3) {
    self.init(DiffLine.lines(old: old, new: new, context: context))
  }

  public func setLines(_ lines: [DiffLine]) {
    guard lines != self.lines else { return }
    self.lines = lines
    self.parse()
  }

  private func parse() {
    self.parseCount += 1
    self.rows.removeAll(keepingCapacity: true)
    let largest = self.lines.compactMap { max($0.oldLine ?? 0, $0.newLine ?? 0) }.max() ?? 0
    let digits = max(String(largest).count, 3)
    let pad = { (number: Int?) -> String in
      let text = number.map(String.init) ?? ""
      return String(repeating: " ", count: max(digits - text.count, 0)) + text
    }
    for line in self.lines {
      switch line.kind {
      case .hunk:
        let row = Row(kind: 3)
        row.runs.append(line.text, role: .monoSmall, color: .secondaryLabel)
        self.rows.append(row)
      case .context, .added, .removed:
        let marker = line.kind == .added ? "+" : (line.kind == .removed ? "\u{2212}" : " ")
        let kind: UInt8 = line.kind == .added ? 1 : (line.kind == .removed ? 2 : 0)
        let row = Row(kind: kind)
        row.runs.append(pad(line.oldLine) + " " + pad(line.newLine) + "  ", role: .monoSmall, color: .tertiaryLabel)
        row.runs.append(marker + " " + line.text, role: .monoSmall, color: .label)
        self.rows.append(row)
      }
    }
  }
}

/// A `DiffView`'s sizes.
enum DiffMetrics {
  static let headerHeight: Float = 28
  static let headerInset: Float = 8
  static let rowHeight: Float = 16
  static let rowInset: Float = 8
  static let borderWidth: Float = 0.5
  static let addedFill: float4 = .success.withAlpha(0.14)
  static let removedFill: float4 = .destructive.withAlpha(0.14)
}

extension ImmediateContext {
  /// A unified diff as a card, as the retained `DiffView`: a title with `actions` at the header's
  /// trailing edge, and a row per line with the old and new line numbers, a marker, and the text
  /// on a green or red wash. A diff longer than `maxVisibleLines` shows that many and a button for
  /// the rest ("Show N more lines"); the button's state is kept by `id`. Automation finds the
  /// button by its text.
  ///
  ///     ui.diffView("diff", title: "Scene.metal", document: diff, .frame(width: 520)) {
  ///       if ui.button("Revert") { revert() }
  ///     }
  public func diffView(
    _ id: ImText, title: ImText, document: DiffDocument, maxVisibleLines: Int = 40, _ style: Style = .none,
    actions: () -> Void = {}
  ) {
    let key = self.id(id)
    let theme = self.theme
    let foldSlot = self.toggles.slot(for: key ^ 0xD1FF, frame: self.frame)
    let limit = max(maxVisibleLines, 1)
    let total = document.rows.count
    let expanded = self.toggles.values[foldSlot] || total <= limit
    let shown = expanded ? total : limit
    let titleRole = self.font(.system(size: theme.typography.callout.size, design: .monospaced))
    var card = style.cornerRadius(theme.radii.md).background(.card).border(.border, width: DiffMetrics.borderWidth).clipped()
    card.spec.x.min = max(card.spec.x.min, 0)
    self.open(.vstack, card.alignment(.leading), id: key, align: float2(0, 0.5))
    self.open(
      .hstack,
      Style().frame(height: DiffMetrics.headerHeight).frame(maxWidth: .infinity, alignment: .leading)
        .padding(horizontal: DiffMetrics.headerInset).spacing(theme.spacing.xs), align: float2(0, 0.5))
    self.appendText(title, role: titleRole, color: .label, lineLimit: 1, style: Style())
    self.spacer()
    actions()
    self.close()
    self.append(.shape, Style().frame(height: DiffMetrics.borderWidth).fill(.horizontal).background(.separator))
    self.open(.vstack, Style().frame(maxWidth: .infinity, alignment: .leading).alignment(.leading), align: float2(0, 0.5))
    for r in 0..<shown {
      let row = document.rows[r]
      var rowStyle = Style().frame(height: DiffMetrics.rowHeight).frame(maxWidth: .infinity, alignment: .leading)
        .padding(horizontal: DiffMetrics.rowInset)
      switch row.kind {
      case 1: rowStyle = rowStyle.background(DiffMetrics.addedFill)
      case 2: rowStyle = rowStyle.background(DiffMetrics.removedFill)
      case 3: rowStyle = rowStyle.background(.fill)
      default: break
      }
      self.id(index: r) { self.richText(row.runs, id: "row", lineLimit: 1, rowStyle) }
    }
    self.close()
    if shown < total {
      let hidden = total - shown
      if self.button(
        "Show \(hidden) more lines", style: .borderless,
        Style().padding(top: 4, leading: DiffMetrics.rowInset, bottom: 4, trailing: DiffMetrics.rowInset))
      {
        self.toggles.values[foldSlot] = true
      }
    }
    self.close()
  }
}
