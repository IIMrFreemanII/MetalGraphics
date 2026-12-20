import Foundation
import simd

/// One socket of a node: a dot in its type's hue and the name beside it.
public struct NodeSocket: Hashable, Sendable {
  /// Shown as is, cut at an ellipsis when it does not fit.
  public var name: String
  /// The dot's colour: the socket's type.
  public var hue: ThemeHue
  /// An input's dot is filled when linked, a ring when not. An output's is always filled.
  public var linked: Bool
  /// What it carries, for a `NodeGraph` to check a wire by: an output connects to an input of the
  /// same type. Nil or `"*"` takes any type.
  public var type: String?

  public init(_ name: String, hue: ThemeHue, linked: Bool = true, type: String? = nil) {
    self.name = name
    self.hue = hue
    self.linked = linked
    self.type = type
  }

  /// Whether a wire may join this socket and `other`: either takes any type, or both carry the same.
  public func accepts(_ other: NodeSocket) -> Bool {
    guard let mine = self.type, mine != "*", let theirs = other.type, theirs != "*" else { return true }
    return mine == theirs
  }
}

/// How a card's widget is edited in place on a `NodeGraph`. Each edit is one
/// `NodeGraphEdit.setValue` naming the widget's `key`; the app applies it and passes the new value
/// back.
public enum NodeWidgetControl: Hashable, Sendable {
  /// Shown only: edited elsewhere (an inspector).
  case none
  /// A checkbox before the label, flipped by a click on the row: the value `"true"` or `"false"`.
  case toggle(Bool)
  /// Typed in a field laid over the well, as a number or a short string: Return or a click
  /// outside keeps it, Escape gives it up.
  case field
  /// Picked from a menu of these values that opens at the well.
  case menu([String])
}

/// A setting on a node: its label, and its value in a small well.
public struct NodeWidget: Hashable, Sendable {
  public var label: String
  public var value: String
  /// What `.setValue` names it by: the app's input name. The label when not given.
  public var key: String
  public var control: NodeWidgetControl
  /// Rows it takes. More than one shows the value alone, wrapped to that many lines in a well
  /// across the card: a multiline string's preview, edited elsewhere.
  public var lines: Int

  public init(_ label: String, _ value: String, key: String? = nil, control: NodeWidgetControl = .none, lines: Int = 1) {
    self.label = label
    self.value = value
    self.key = key ?? label
    self.control = control
    self.lines = max(lines, 1)
  }

  /// Whether a click on the card edits it.
  public var isEditable: Bool {
    guard self.lines == 1 else { return false }
    if case .none = self.control { return false }
    return true
  }
}

/// How far a node has got in a run: what its ring and its header's badge show (AIStudio's
/// `NodeRunState`). The app sets it as the run goes; a card draws it, nothing more.
public enum NodeCardState: Hashable, Sendable {
  /// Waiting its turn: "queued", or the status.
  case queued
  /// Running: a ring in the warning hue, and `step/total`, or the status while `total` is 0.
  case running(step: Int, total: Int)
  /// Its last result was reused: a check and "cached".
  case cached
  /// Finished in `seconds`: "1.2s", then the status.
  case done(seconds: Double)
  /// Failed: a ring and a warning sign in the destructive hue. The message is the app's to show.
  case failed(String)
}

/// An image on a card: a Save or Preview node's result inside it, or a sampler's live step image
/// hanging under it.
public struct NodeCardPreview: Hashable, Sendable {
  public enum Placement: Hashable, Sendable {
    /// Inside the card, under its rows: part of the card's size. Without an image, an empty well
    /// that says "No result yet".
    case inside
    /// Under the card, shadowed, outside its size, so the card does not jump while it comes and
    /// goes: AIStudio's live preview. Nothing without an image.
    case below
  }

  /// Fitted into the space, keeping its proportions. Load one with `ImageManager.shared`.
  public var image: BitmapTexture?
  /// The space's height, in card points: inside, the well's; below, the most the image takes.
  public var height: Float
  public var placement: Placement

  public init(_ image: BitmapTexture?, height: Float = 170, placement: Placement = .inside) {
    self.image = image
    self.height = height
    self.placement = placement
  }

  public static func == (a: NodeCardPreview, b: NodeCardPreview) -> Bool {
    a.image?.contentID == b.image?.contentID && a.height == b.height && a.placement == b.placement
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(self.image?.contentID)
    hasher.combine(self.height)
    hasher.combine(self.placement)
  }
}

/// What shape a node takes.
public enum NodeCardKind: Hashable, Sendable {
  /// The card: header, rows, widgets.
  case card
  /// A Reroute: a small pill, one input on the left and one output on the right, coloured by
  /// what flows through it, to bend a long wire where the user wants it.
  case reroute
  /// A note: a card washed in its hue with its title and `text` in it, no sockets; a double click
  /// on its body edits the text in place.
  case note
}

/// What a node card shows: a header (a chevron, a tile with the title's first letter, the title,
/// an optional status), a row per input and output pair, a row per widget, and a preview.
public struct NodeCardContent: Hashable, Sendable {
  public var title: String
  /// The header's category hue.
  public var hue: ThemeHue
  public var inputs: [NodeSocket]
  public var outputs: [NodeSocket]
  public var widgets: [NodeWidget]
  /// Trailing text in the header; with a `state`, after what the state shows.
  public var status: String?
  public var isSelected: Bool
  public var width: Float
  public var kind: NodeCardKind
  /// The header alone, 180 wide, one dot at each end for all its links and their count.
  public var isCollapsed: Bool
  public var state: NodeCardState?
  public var preview: NodeCardPreview?
  /// A note's words.
  public var text: String

  public init(
    title: String, hue: ThemeHue = .gray, inputs: [NodeSocket] = [], outputs: [NodeSocket] = [],
    widgets: [NodeWidget] = [], status: String? = nil, isSelected: Bool = false, width: Float = NodeCardMetrics.width,
    kind: NodeCardKind = .card, isCollapsed: Bool = false, state: NodeCardState? = nil,
    preview: NodeCardPreview? = nil, text: String = ""
  ) {
    self.text = text
    self.title = title
    self.hue = hue
    self.inputs = inputs
    self.outputs = outputs
    self.widgets = widgets
    self.status = status
    self.isSelected = isSelected
    self.width = width
    self.kind = kind
    self.isCollapsed = isCollapsed
    self.state = state
    self.preview = preview
  }

  /// A Reroute carrying `type` (nil or `"*"`: any), drawn in `hue`: its sockets `in` and `out`.
  public static func reroute(_ title: String = "Reroute", hue: ThemeHue = .gray, type: String? = nil) -> NodeCardContent {
    NodeCardContent(
      title: title, hue: hue, inputs: [NodeSocket("in", hue: hue, type: type)],
      outputs: [NodeSocket("out", hue: hue, type: type)], width: NodeCardMetrics.rerouteSize.x, kind: .reroute
    )
  }

  /// A note titled `title` saying `text`, washed in `hue`: AIStudio's Note, 250 by 150.
  public static func note(_ title: String = "Note", text: String, hue: ThemeHue = .yellow) -> NodeCardContent {
    NodeCardContent(title: title, hue: hue, kind: .note, text: text)
  }

  /// Whether it can collapse: a card can, a Reroute or a note cannot.
  public var collapses: Bool { self.kind == .card }
}

/// The sizes of a node card, in points, from the design canvas's `NodeCard`. A socket's dot is
/// centred on the card's left edge (inputs) or right edge (outputs).
public enum NodeCardMetrics {
  public static let width: Float = 250
  public static let headerHeight: Float = 28
  public static let rowHeight: Float = 24
  public static let widgetHeight: Float = 24
  /// A socket's dot: 11 across.
  public static let socketRadius: Float = 5.5
  /// Below the last row.
  public static let padding: Float = 8

  static let headerLeading: Float = 6
  static let headerTrailing: Float = 8
  static let headerGap: Float = 6
  static let chevronWidth: Float = 12
  static let tileSize: Float = 15
  /// The box a dot sits in; half of it is inside the card.
  static let dotSlot: Float = 22
  static let socketGap: Float = 2
  static let rowGap: Float = 4
  static let widgetInset: Float = 10
  static let widgetGap: Float = 6
  static let valueMinWidth: Float = 40
  static let valueMaxWidth: Float = 150
  static let valueHeight: Float = 20
  static let valueInset: Float = 6
  static let ringWidth: Float = 2
  static let hairline: Float = 0.5
  /// A wire's width at zoom 1.
  public static let wireWidth: Float = 1.6

  /// How far a socket's name starts from the card's edge: past the half of the dot's box that
  /// is inside it, and the gap.
  static let nameInset: Float = dotSlot * 0.5 + socketGap

  /// A collapsed card's width.
  public static let collapsedWidth: Float = 180
  /// A Reroute's pill.
  public static let rerouteSize = SIMD2<Float>(44, 22)
  /// A Reroute's dots: 10 across, 9 in from each end.
  static let rerouteDot: Float = 10
  static let rerouteDotInset: Float = 9
  /// An inside preview's well: 8 in from the sides, 4 under the last row.
  static let previewInset: Float = 8
  static let previewGap: Float = 4
  /// A preview below: 8 under the card, at most the card's width less 20.
  static let belowGap: Float = 8
  static let belowInset: Float = 10
  /// The header badge's icon (ring, check, warning sign) and the gap after it.
  static let badgeIcon: Float = 12
  static let badgeGap: Float = 4

  /// A note's height; its header's.
  public static let noteHeight: Float = 150
  public static let noteHeaderHeight: Float = 24
  /// A toggle's checkbox, and the gap after it.
  static let checkboxSize: Float = 14
  static let checkboxGap: Float = 6
  /// A note's text: this far in from its edges, at most this many lines.
  static let noteInset: Float = 10
  static let noteLines = 6

  /// The card's size for `content`, in points.
  public static func size(of content: NodeCardContent) -> SIMD2<Float> {
    if content.kind == .reroute { return rerouteSize }
    if content.kind == .note { return SIMD2(content.width, noteHeight) }
    if content.isCollapsed { return SIMD2(collapsedWidth, headerHeight) }
    let rows = Float(max(content.inputs.count, content.outputs.count))
    var lines = 0
    for widget in content.widgets { lines += widget.lines }
    var height = headerHeight + rows * rowHeight + Float(lines) * widgetHeight + padding
    if let preview = content.preview, preview.placement == .inside { height += preview.height + previewGap }
    return SIMD2(content.width, height)
  }

  /// Widget `index`'s row, relative to the card's top-left corner: its top and height. Nil for a
  /// collapsed card, a Reroute or a note, which show none.
  public static func widgetRow(_ index: Int, of content: NodeCardContent) -> (top: Float, height: Float)? {
    guard content.kind == .card, !content.isCollapsed, content.widgets.indices.contains(index) else { return nil }
    var top = headerHeight + Float(max(content.inputs.count, content.outputs.count)) * rowHeight
    for widget in content.widgets[..<index] { top += Float(widget.lines) * widgetHeight }
    return (top, Float(content.widgets[index].lines) * widgetHeight)
  }

  /// Widget `index`'s value well, relative to the card, for a well `width` wide (the card's
  /// shaped value decides it: `NodeCardLayout.wellWidth`).
  public static func wellFrame(_ index: Int, width: Float, of content: NodeCardContent) -> (min: SIMD2<Float>, max: SIMD2<Float>)? {
    guard let row = self.widgetRow(index, of: content) else { return nil }
    let mid = row.top + row.height * 0.5
    let x = content.width - widgetInset - width
    return (SIMD2(x, mid - valueHeight * 0.5), SIMD2(x + width, mid + valueHeight * 0.5))
  }

  /// A note's body, under its header, relative to the card: what a double click edits.
  public static func noteBody(of content: NodeCardContent) -> (min: SIMD2<Float>, max: SIMD2<Float>)? {
    guard content.kind == .note else { return nil }
    return (SIMD2(0, noteHeaderHeight), SIMD2(content.width, noteHeight))
  }

  /// How far under its size a card draws: a preview hanging below it. Hit tests leave it out.
  public static func overhang(of content: NodeCardContent) -> Float {
    guard content.kind == .card, let preview = content.preview, preview.placement == .below,
          preview.image != nil else { return 0 }
    return belowGap + preview.height
  }

  /// Centre of input socket `index`, relative to the card's top-left corner, in points. A
  /// collapsed card's inputs all meet at the middle of its left edge.
  public static func inputSocket(_ index: Int, of content: NodeCardContent) -> SIMD2<Float> {
    if content.kind == .reroute { return SIMD2(0, rerouteSize.y * 0.5) }
    if content.isCollapsed { return SIMD2(0, headerHeight * 0.5) }
    return SIMD2(0, headerHeight + (Float(index) + 0.5) * rowHeight)
  }

  /// Centre of output socket `index`, relative to the card's top-left corner, in points.
  public static func outputSocket(_ index: Int, of content: NodeCardContent) -> SIMD2<Float> {
    if content.kind == .reroute { return SIMD2(rerouteSize.x, rerouteSize.y * 0.5) }
    if content.isCollapsed { return SIMD2(collapsedWidth, headerHeight * 0.5) }
    return SIMD2(content.width, headerHeight + (Float(index) + 0.5) * rowHeight)
  }

  /// The chevron's box in the header, relative to the card: a click there collapses or expands it.
  public static func chevron(of content: NodeCardContent) -> (min: SIMD2<Float>, max: SIMD2<Float>)? {
    guard content.collapses else { return nil }
    return (SIMD2(0, 0), SIMD2(headerLeading + chevronWidth + headerGap * 0.5, headerHeight))
  }
}

/// A card's text, shaped once: what `NodeCardDrawing.draw` reads. Build one per card and keep it
/// while the card's content is the same; a canvas that draws many cards each frame holds a layout
/// per card, so a frame shapes no text.
public final class NodeCardLayout {
  public let content: NodeCardContent
  public var size: SIMD2<Float> { NodeCardMetrics.size(of: self.content) }

  /// The title alone, for a card drawn zoomed out (`NodeCardDetail.title`): shaped on first use,
  /// once, and scaled when drawn, so zooming reshapes nothing.
  public private(set) lazy var summary: TextLayout = {
    var font = Theme.current.typography.headline
    font.weight = .semibold
    return Self.line(self.content.title, font, nil)
  }()

  /// An empty inside preview's words, shaped on first use.
  private(set) lazy var placeholder: TextLayout = Self.line("No result yet", Theme.current.typography.footnote, nil)

  /// A collapsed card's link count, shaped once per count.
  private var counts: [Int: TextLayout] = [:]
  func count(_ n: Int) -> TextLayout {
    if let layout = self.counts[n] { return layout }
    let layout = Self.line("\(n)", Theme.current.typography.footnote, nil)
    self.counts[n] = layout
    return layout
  }

  /// The badge's words for `content`: the state's, then the status.
  static func badge(_ content: NodeCardContent) -> String? {
    switch content.state {
    case .queued?: return content.status ?? "queued"
    case .running(let step, let total)?: return total > 0 ? "\(step)/\(total)" : content.status
    case .cached?: return "cached"
    case .done(let seconds)?:
      let tenths = Int((max(seconds, 0) * 10).rounded())
      return "\(tenths / 10).\(tenths % 10)s" + (content.status.map { " · \($0)" } ?? "")
    case .failed?: return nil
    case nil: return content.status
    }
  }

  /// Whether the badge starts with an icon: a ring while running, a check when cached, a
  /// warning sign when failed.
  static func badgeIcon(_ state: NodeCardState?) -> Bool {
    switch state {
    case .running?, .cached?, .failed?: true
    default: false
    }
  }

  let letter: TextLayout
  let title: TextLayout
  let status: TextLayout?
  let inputNames: [TextLayout]
  let outputNames: [TextLayout]
  let widgetLabels: [TextLayout]
  let widgetValues: [TextLayout]
  /// Each widget's value well, 40 to 150 wide.
  let valueWidths: [Float]

  public init(_ content: NodeCardContent) {
    self.content = content
    typealias M = NodeCardMetrics
    let type = Theme.current.typography
    let name = type.subheadline
    var letterFont = type.footnote
    letterFont.weight = .bold

    self.letter = Self.line(String(content.title.first ?? "?"), letterFont, nil)
    // The header is as wide as the card is drawn: 180 when collapsed.
    let width = M.size(of: content).x
    self.status = Self.badge(content).map { Self.line($0, type.footnote, width * 0.4) }
    let titleLeft = M.headerLeading + M.chevronWidth + M.headerGap + M.tileSize + M.headerGap
    var badgeWidth = self.status.map { $0.size.x + M.headerGap } ?? 0
    if Self.badgeIcon(content.state) { badgeWidth += M.badgeIcon + (self.status == nil ? M.headerGap : M.badgeGap) }
    // Room for a collapsed card's link count.
    if content.isCollapsed { badgeWidth += 24 }
    self.title = Self.line(content.title, type.headline, width - titleLeft - M.headerTrailing - badgeWidth)

    // A row's names share what is between the two dots; the longer is cut when they do not fit.
    let room = content.width - M.nameInset * 2 - M.rowGap
    let rows = max(content.inputs.count, content.outputs.count)
    var inputs: [TextLayout] = []
    var outputs: [TextLayout] = []
    inputs.reserveCapacity(content.inputs.count)
    outputs.reserveCapacity(content.outputs.count)
    for row in 0 ..< rows {
      var input = row < content.inputs.count ? Self.line(content.inputs[row].name, name, room) : nil
      var output = row < content.outputs.count ? Self.line(content.outputs[row].name, name, room) : nil
      if let a = input, let b = output, a.size.x + b.size.x > room {
        // The shorter keeps its width; the longer gets the rest, but at least half.
        let half = room * 0.5
        let inputRoom = a.size.x <= half ? a.size.x : (b.size.x <= half ? room - b.size.x : half)
        input = Self.line(content.inputs[row].name, name, inputRoom)
        output = Self.line(content.outputs[row].name, name, room - inputRoom)
      }
      if let input { inputs.append(input) }
      if let output { outputs.append(output) }
    }
    self.inputNames = inputs
    self.outputNames = outputs

    var labels: [TextLayout] = []
    var values: [TextLayout] = []
    var widths: [Float] = []
    let across = content.width - M.widgetInset * 2
    for widget in content.widgets {
      if widget.lines > 1 {
        // The value alone, wrapped, in a well across the card.
        labels.append(Self.line("", name, nil))
        values.append(Self.wrapped(widget.value, name, width: across - M.valueInset * 2, lines: widget.lines))
        widths.append(across)
        continue
      }
      if case .toggle = widget.control {
        labels.append(Self.line(widget.label, name, across - M.checkboxSize - M.checkboxGap))
        values.append(Self.line("", name, nil))
        widths.append(0)
        continue
      }
      let value = Self.line(widget.value, name, M.valueMaxWidth - M.valueInset * 2)
      let well = min(max(value.size.x + M.valueInset * 2, M.valueMinWidth), M.valueMaxWidth)
      labels.append(Self.line(widget.label, name, across - M.widgetGap - well))
      values.append(value)
      widths.append(well)
    }
    self.widgetLabels = labels
    self.widgetValues = values
    self.valueWidths = widths
    if content.kind == .note {
      var noteTitle = type.footnote
      noteTitle.weight = .semibold
      self.noteTitle = Self.line(content.title, noteTitle, content.width - M.noteInset * 2)
      self.noteText = Self.wrapped(content.text, name, width: content.width - M.noteInset * 2, lines: M.noteLines)
    } else {
      self.noteTitle = nil
      self.noteText = nil
    }
  }

  /// A note's title and its words, wrapped to the body.
  let noteTitle: TextLayout?
  let noteText: TextLayout?

  /// Widget `index`'s value well's width: what `NodeCardMetrics.wellFrame` takes. Zero for a
  /// toggle, which has none.
  public func wellWidth(_ index: Int) -> Float {
    self.valueWidths.indices.contains(index) ? self.valueWidths[index] : 0
  }

  /// One line of `text`, cut at an ellipsis past `width`.
  private static func line(_ text: String, _ font: TextFont, _ width: Float?) -> TextLayout {
    layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: 1),
      maxSize: float2(max(width ?? .greatestFiniteMagnitude, 1), .greatestFiniteMagnitude), keepsFirstLine: true
    )
  }

  /// `text` wrapped to `width`, at most `lines` lines, the last cut at an ellipsis.
  private static func wrapped(_ text: String, _ font: TextFont, width: Float, lines: Int) -> TextLayout {
    layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: lines),
      maxSize: float2(max(width, 1), .greatestFiniteMagnitude), keepsFirstLine: true
    )
  }
}

/// How much of a card is drawn.
public enum NodeCardDetail: Hashable, Sendable {
  /// Everything: the header's tile, title and status, the socket names, the widgets.
  case full
  /// Zoomed out, where those would be too small to read: the header a band of the category hue,
  /// the dots without names, and in the body the title alone in the hue, `size` renderer units
  /// high (smaller when it would not fit the card).
  case title(size: Float)
}

/// Draws node cards and their wires in any `Graphics2D`: the retained `NodeCard` uses it, and so
/// can a canvas that pans and zooms many cards inside one view of its own, with its own hit
/// testing. Colours are theme roles and hues, resolved through the renderer.
public enum NodeCardDrawing {
  /// Draws one card with its top-left corner at `origin` (renderer coordinates), every length
  /// multiplied by `scale` (zoom times the effect's scale), resolving roles through `renderer`.
  ///
  /// This shapes the card's text on each call: for many cards, or every frame, keep a
  /// `NodeCardLayout` per card and call `draw(_ layout:…)`.
  public static func draw(
    _ content: NodeCardContent, at origin: SIMD2<Float>, scale: Float, opacity: Float = 1, in renderer: Graphics2D
  ) {
    self.draw(NodeCardLayout(content), at: origin, scale: scale, opacity: opacity, in: renderer)
  }

  /// `draw(_ content:…)` with the text shaped already: nothing is allocated but the renderer's
  /// own buffers (and, once per count, a collapsed card's link count).
  ///
  /// `selected` and `linkedInputs` (bit `i` for input `i`, the first 64) stand in for the
  /// content's `isSelected` and inputs' `linked` when given, so a canvas that keeps those apart
  /// from the text does not reshape a card when they change. `linkCount` is the number a
  /// collapsed card shows in its header: its links in and out.
  public static func draw(
    _ layout: NodeCardLayout, at origin: SIMD2<Float>, scale s: Float, opacity: Float = 1, selected: Bool? = nil,
    linkedInputs: UInt64? = nil, linkCount: Int = 0, detail: NodeCardDetail = .full, in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    guard opacity > 0, s > 0 else { return }
    let content = layout.content
    let isSelected = selected ?? content.isSelected
    let size = M.size(of: content) * s
    let reroute = content.kind == .reroute
    let radius = reroute ? size.y * 0.5 : renderer.theme.radii.lg * s
    let radii = float4(repeating: radius)

    // The shadow: the theme's control shadow, the float one while selected, as stacked copies of
    // the card that grow and fade (a blur is not available under the caller's own effects).
    let shadow = isSelected ? renderer.theme.shadows.float : renderer.theme.shadows.control
    self.drawShadow(shadow, at: origin, size: size, radii: radii, layers: isSelected ? 8 : 1, scale: s, opacity: opacity, in: renderer)

    renderer.draw(roundedRect: origin, size: size, radii: radii, color: float4.card.withAlpha(opacity))

    if reroute {
      self.drawReroute(content, at: origin, size: size, scale: s, opacity: opacity, selected: isSelected,
                       linkedInputs: linkedInputs, in: renderer)
      return
    }
    if content.kind == .note {
      self.drawNote(layout, at: origin, size: size, radii: radii, scale: s, opacity: opacity, selected: isSelected,
                    detail: detail, in: renderer)
      return
    }

    if case .title(let textSize) = detail {
      self.drawSummary(
        layout, at: origin, scale: s, size: size, radii: radii, textSize: textSize, opacity: opacity,
        selected: isSelected, linkedInputs: linkedInputs, in: renderer
      )
      return
    }

    // The header: the category hue at 8%, a hairline under it; a collapsed card is the header alone.
    let collapsed = content.isCollapsed
    let headerHeight = M.headerHeight * s
    renderer.draw(
      roundedRect: origin, size: float2(size.x, headerHeight), radii: collapsed ? radii : float4(0, radius, 0, radius),
      color: float4.hue(content.hue, alpha: 0.08 * opacity)
    )
    if !collapsed {
      renderer.draw(
        roundedRect: origin + float2(0, headerHeight - M.hairline * s), size: float2(size.x, M.hairline * s),
        radii: .zero, color: float4.separator.withAlpha(opacity)
      )
    }
    let midY = origin.y + headerHeight * 0.5
    let secondary = renderer.resolve(.secondaryLabel).withAlpha(opacity)
    let primary = renderer.resolve(.label).withAlpha(opacity)

    // A chevron, down (right while collapsed), then the tile with the title's first letter.
    let chevron = float2(origin.x + (M.headerLeading + M.chevronWidth * 0.5) * s, midY)
    let stroke = 1.4 * s
    if collapsed {
      renderer.draw(stroke: chevron + float2(-1.5, -3.5) * s, to: chevron + float2(2, 0) * s, width: stroke, color: secondary)
      renderer.draw(stroke: chevron + float2(2, 0) * s, to: chevron + float2(-1.5, 3.5) * s, width: stroke, color: secondary)
    } else {
      renderer.draw(stroke: chevron + float2(-3.5, -1.5) * s, to: chevron + float2(0, 2) * s, width: stroke, color: secondary)
      renderer.draw(stroke: chevron + float2(0, 2) * s, to: chevron + float2(3.5, -1.5) * s, width: stroke, color: secondary)
    }
    let tileX = origin.x + (M.headerLeading + M.chevronWidth + M.headerGap) * s
    let tile = M.tileSize * s
    renderer.draw(
      roundedRect: float2(tileX, midY - tile * 0.5), size: float2(repeating: tile),
      radii: float4(repeating: (renderer.theme.radii.xs + 1) * s), color: float4.hue(content.hue, alpha: opacity)
    )
    renderer.draw(
      textLayout: layout.letter,
      at: float2(tileX + (tile - layout.letter.size.x * s) * 0.5, midY - layout.letter.size.y * s * 0.5),
      color: renderer.resolve(.accentForeground).withAlpha(opacity), scale: s
    )
    let titleX = tileX + (M.tileSize + M.headerGap) * s
    renderer.draw(
      textLayout: layout.title, at: float2(titleX, midY - layout.title.size.y * s * 0.5), color: primary, scale: s
    )

    // Trailing: the badge (the state's icon, then its words), and before it a collapsed card's
    // link count, unless it is running.
    var right = origin.x + size.x - M.headerTrailing * s
    if let status = layout.status {
      right -= status.size.x * s
      renderer.draw(textLayout: status, at: float2(right, midY - status.size.y * s * 0.5), color: secondary, scale: s)
      right -= M.headerGap * s
    }
    if NodeCardLayout.badgeIcon(content.state) {
      if layout.status != nil { right += (M.headerGap - M.badgeGap) * s }
      self.drawBadgeIcon(
        content.state, centre: float2(right - M.badgeIcon * s * 0.5, midY), scale: s, opacity: opacity, in: renderer
      )
      right -= (M.badgeIcon + M.headerGap) * s
    }
    var running = false
    if case .running? = content.state { running = true }
    if collapsed, linkCount > 0, !running {
      let count = layout.count(linkCount)
      renderer.draw(
        textLayout: count, at: float2(right - count.size.x * s, midY - count.size.y * s * 0.5), color: secondary,
        scale: s
      )
    }

    // The ring: a hairline border, the accent while selected, the state's hue while it runs or
    // after it failed. Under the dots, which sit over it.
    self.drawRing(content.state, selected: isSelected, at: origin, size: size, radii: radii, scale: s, opacity: opacity,
                  in: renderer)
    let ringWidth = M.ringWidth * s

    if collapsed {
      self.drawCollapsedDots(content, at: origin, scale: s, linkedInputs: linkedInputs, opacity: opacity, in: renderer)
      self.drawBelow(content, at: origin, size: size, scale: s, opacity: opacity, in: renderer)
      return
    }

    // Socket rows: the dots on the card's edges, the names inside them.
    let dot = M.socketRadius * 2 * s
    for (i, socket) in content.inputs.enumerated() {
      let centre = origin + M.inputSocket(i, of: content) * s
      let linked = linkedInputs.map { i < 64 && $0 & (1 << UInt64(i)) != 0 } ?? socket.linked
      self.drawDot(socket, filled: linked, at: centre, diameter: dot, ring: ringWidth, opacity: opacity, in: renderer)
      let name = layout.inputNames[i]
      renderer.draw(
        textLayout: name, at: float2(centre.x + M.nameInset * s, centre.y - name.size.y * s * 0.5), color: secondary,
        scale: s
      )
    }
    for (i, socket) in content.outputs.enumerated() {
      let centre = origin + M.outputSocket(i, of: content) * s
      self.drawDot(socket, filled: true, at: centre, diameter: dot, ring: ringWidth, opacity: opacity, in: renderer)
      let name = layout.outputNames[i]
      renderer.draw(
        textLayout: name, at: float2(centre.x - (M.nameInset + name.size.x) * s, centre.y - name.size.y * s * 0.5),
        color: secondary, scale: s
      )
    }

    // Widgets: the label, and the value right-aligned in a small well.
    let rows = max(content.inputs.count, content.outputs.count)
    var y = origin.y + (M.headerHeight + Float(rows) * M.rowHeight) * s
    let fill = float4.fill.withAlpha(opacity)
    for i in 0 ..< content.widgets.count {
      let widget = content.widgets[i]
      let rowHeight = M.widgetHeight * Float(widget.lines) * s
      defer { y += rowHeight }
      if widget.lines > 1 {
        // The value alone, wrapped, in a well across the card, 2 points in from the row.
        let wellOrigin = float2(origin.x + M.widgetInset * s, y + 2 * s)
        let wellSize = float2(layout.valueWidths[i] * s, rowHeight - 4 * s)
        renderer.draw(
          roundedRect: wellOrigin, size: wellSize, radii: float4(repeating: renderer.theme.radii.md * s), color: fill
        )
        renderer.draw(
          textLayout: layout.widgetValues[i], at: wellOrigin + M.valueInset * s,
          color: widget.value.isEmpty ? secondary : primary, scale: s
        )
        continue
      }
      let rowMid = y + rowHeight * 0.5
      if case .toggle(let on) = widget.control {
        let box = M.checkboxSize * s
        let boxOrigin = float2(origin.x + M.widgetInset * s, rowMid - box * 0.5)
        let r = float4(repeating: renderer.theme.radii.xs * s)
        if on {
          renderer.draw(roundedRect: boxOrigin, size: float2(repeating: box), radii: r, color: float4.accent.withAlpha(opacity))
          let check = renderer.resolve(.accentForeground).withAlpha(opacity)
          let c = boxOrigin + box * 0.5
          renderer.draw(stroke: c + float2(-3.5, 0) * s, to: c + float2(-1, 2.5) * s, width: 1.6 * s, color: check)
          renderer.draw(stroke: c + float2(-1, 2.5) * s, to: c + float2(3.5, -2.5) * s, width: 1.6 * s, color: check)
        } else {
          renderer.draw(roundedRect: boxOrigin, size: float2(repeating: box), radii: r, color: fill)
          renderer.draw(
            roundedRect: boxOrigin, size: float2(repeating: box), radii: r, color: float4.border.withAlpha(opacity),
            strokeWidth: 1 * s
          )
        }
        let label = layout.widgetLabels[i]
        renderer.draw(
          textLayout: label,
          at: float2(boxOrigin.x + box + M.checkboxGap * s, rowMid - label.size.y * s * 0.5), color: primary, scale: s
        )
        continue
      }
      let label = layout.widgetLabels[i]
      renderer.draw(
        textLayout: label, at: float2(origin.x + M.widgetInset * s, rowMid - label.size.y * s * 0.5), color: secondary,
        scale: s
      )
      let well = layout.valueWidths[i] * s
      let wellX = origin.x + size.x - M.widgetInset * s - well
      renderer.draw(
        roundedRect: float2(wellX, rowMid - M.valueHeight * s * 0.5), size: float2(well, M.valueHeight * s),
        radii: float4(repeating: renderer.theme.radii.md * s), color: fill
      )
      let value = layout.widgetValues[i]
      renderer.draw(
        textLayout: value,
        at: float2(wellX + well - (M.valueInset + value.size.x) * s, rowMid - value.size.y * s * 0.5), color: primary,
        scale: s
      )
    }

    // The preview: inside, a well under the rows; below, the image hanging under the card.
    if let preview = content.preview, preview.placement == .inside {
      self.drawWell(
        preview, layout, at: float2(origin.x + M.previewInset * s, y + M.previewGap * s),
        size: float2(size.x - M.previewInset * 2 * s, preview.height * s), scale: s, opacity: opacity, in: renderer
      )
    }
    self.drawBelow(content, at: origin, size: size, scale: s, opacity: opacity, in: renderer)
  }

  /// A note: the card washed in its hue at 22%, its title in a 24-point header, its words under
  /// it, edged in the hue at 60% (the accent, 2 wide, while selected). Zoomed out, the title
  /// alone, big, in the body.
  private static func drawNote(
    _ layout: NodeCardLayout, at origin: SIMD2<Float>, size: SIMD2<Float>, radii: float4, scale s: Float,
    opacity: Float, selected: Bool, detail: NodeCardDetail, in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    let content = layout.content
    renderer.draw(roundedRect: origin, size: size, radii: radii, color: float4.hue(content.hue, alpha: 0.22 * opacity))
    renderer.draw(
      roundedRect: origin, size: size, radii: radii,
      color: selected ? float4.accent.withAlpha(opacity) : float4.hue(content.hue, alpha: 0.6 * opacity),
      strokeWidth: (selected ? M.ringWidth : M.hairline) * s
    )
    if case .title(let textSize) = detail {
      let title = layout.summary
      let room = size - M.noteInset * 2 * s
      guard title.size.x > 0, title.size.y > 0, room.x > 0, room.y > 0 else { return }
      let scale = min(textSize / title.size.y, room.x / title.size.x, room.y / title.size.y)
      renderer.draw(
        textLayout: title, at: origin + size * 0.5 - title.size * scale * 0.5, color: float4.label.withAlpha(opacity),
        scale: scale
      )
      return
    }
    if let title = layout.noteTitle {
      renderer.draw(
        textLayout: title,
        at: float2(origin.x + M.noteInset * s, origin.y + (M.noteHeaderHeight * s - title.size.y * s) * 0.5),
        color: renderer.resolve(.secondaryLabel).withAlpha(opacity), scale: s
      )
    }
    if let text = layout.noteText {
      renderer.draw(
        textLayout: text, at: origin + float2(M.noteInset, M.noteHeaderHeight) * s,
        color: renderer.resolve(.label).withAlpha(opacity), scale: s
      )
    }
  }

  /// `NodeCardDetail.title`: the band, the ring, the dots, the big title, the preview.
  private static func drawSummary(
    _ layout: NodeCardLayout, at origin: SIMD2<Float>, scale s: Float, size: SIMD2<Float>, radii: float4,
    textSize: Float, opacity: Float, selected: Bool, linkedInputs: UInt64?, in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    let content = layout.content
    let collapsed = content.isCollapsed
    let headerHeight = M.headerHeight * s
    renderer.draw(
      roundedRect: origin, size: float2(size.x, headerHeight), radii: collapsed ? radii : float4(0, radii.x, 0, radii.x),
      color: float4.hue(content.hue, alpha: 0.5 * opacity)
    )
    self.drawRing(content.state, selected: selected, at: origin, size: size, radii: radii, scale: s, opacity: opacity,
                  in: renderer)
    let title = layout.summary
    if collapsed {
      self.drawCollapsedDots(content, at: origin, scale: s, linkedInputs: linkedInputs, opacity: opacity, in: renderer)
      self.drawBelow(content, at: origin, size: size, scale: s, opacity: opacity, in: renderer)
      // The title in the band, in the label colour over the hue.
      let room = float2(size.x - M.dotSlot * s, headerHeight * 0.8)
      guard title.size.x > 0, title.size.y > 0, room.x > 0 else { return }
      let scale = min(textSize / title.size.y, room.x / title.size.x, room.y / title.size.y)
      renderer.draw(
        textLayout: title, at: origin + size * 0.5 - title.size * scale * 0.5, color: float4.label.withAlpha(opacity),
        scale: scale
      )
      return
    }
    let ringWidth = M.ringWidth * s
    let dot = M.socketRadius * 2 * s
    for (i, socket) in content.inputs.enumerated() {
      let linked = linkedInputs.map { i < 64 && $0 & (1 << UInt64(i)) != 0 } ?? socket.linked
      self.drawDot(
        socket, filled: linked, at: origin + M.inputSocket(i, of: content) * s, diameter: dot, ring: ringWidth,
        opacity: opacity, in: renderer
      )
    }
    for (i, socket) in content.outputs.enumerated() {
      self.drawDot(
        socket, filled: true, at: origin + M.outputSocket(i, of: content) * s, diameter: dot, ring: ringWidth,
        opacity: opacity, in: renderer
      )
    }
    // An inside preview stays: zoomed out, the result is what is worth seeing.
    var end = size.y
    var padding = M.padding * s
    if let preview = content.preview, preview.placement == .inside {
      let wellY = size.y - (M.padding + preview.height) * s
      self.drawWell(
        preview, layout, at: float2(origin.x + M.previewInset * s, origin.y + wellY),
        size: float2(size.x - M.previewInset * 2 * s, preview.height * s), scale: s, opacity: opacity, in: renderer
      )
      end = wellY - M.previewGap * s
      padding = 0
    }
    self.drawBelow(content, at: origin, size: size, scale: s, opacity: opacity, in: renderer)
    // The title, centred in the body, shrunk to fit inside the dots' boxes and the card.
    let body = float2(size.x - M.dotSlot * s, end - headerHeight - padding)
    guard title.size.x > 0, title.size.y > 0, body.x > 0, body.y > 0 else { return }
    let scale = min(textSize / title.size.y, body.x / title.size.x, body.y / title.size.y)
    let centre = origin + float2(size.x * 0.5, headerHeight + (end - headerHeight) * 0.5)
    renderer.draw(
      textLayout: title, at: centre - title.size * scale * 0.5, color: float4.hue(content.hue, alpha: opacity),
      scale: scale
    )
  }

  /// A theme shadow as `layers` stacked copies of the shape that grow and fade outwards: each
  /// covers a little more than the last, so the alpha under the shape is their sum.
  private static func drawShadow(
    _ shadow: ThemeShadow, at origin: float2, size: float2, radii: float4, layers: Int, scale s: Float, opacity: Float,
    in renderer: Graphics2D
  ) {
    for i in 0 ..< layers {
      let t = Float(i + 1) / Float(layers)
      let grow = shadow.radius * t * s
      let share = 0.5 / Float(layers)
      renderer.draw(
        roundedRect: origin + float2(shadow.x, shadow.y) * s - grow, size: size + grow * 2, radii: radii + grow,
        color: shadow.color.withAlpha(opacity * share)
      )
    }
  }

  /// The ring round a card: the warning hue while it runs, the destructive one after it failed,
  /// both 2 wide; else the accent while selected, else a hairline border.
  private static func drawRing(
    _ state: NodeCardState?, selected: Bool, at origin: float2, size: float2, radii: float4, scale s: Float,
    opacity: Float, in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    let color: float4? = switch state {
    case .running?: .warning
    case .failed?: .destructive
    default: selected ? .accent : nil
    }
    if let color {
      renderer.draw(
        roundedRect: origin, size: size, radii: radii, color: renderer.resolve(color).withAlpha(opacity),
        strokeWidth: M.ringWidth * s
      )
    } else {
      renderer.draw(
        roundedRect: origin, size: size, radii: radii, color: float4.border.withAlpha(opacity), strokeWidth: M.hairline * s
      )
    }
  }

  /// The badge's icon, 12 across round `centre`: a ring filling clockwise with the steps while
  /// running (a quarter while it has none), a check when cached, a warning sign when failed. It
  /// does not spin: a running graph draws only when a step comes in.
  private static func drawBadgeIcon(
    _ state: NodeCardState?, centre c: float2, scale s: Float, opacity: Float, in renderer: Graphics2D
  ) {
    let w = 1.4 * s
    switch state {
    case .running(let step, let total)?:
      let r = NodeCardMetrics.badgeIcon * 0.42 * s
      let warning = renderer.resolve(.warning)
      renderer.draw(
        roundedRect: c - r, size: float2(repeating: r * 2), radii: float4(repeating: r),
        color: warning.withAlpha(0.3 * opacity), strokeWidth: w
      )
      let fraction = total > 0 ? min(max(Float(step) / Float(total), 0), 1) : 0.25
      guard fraction > 0 else { return }
      let steps = max(Int((24 * fraction).rounded(.up)), 1)
      var last = c + float2(0, -r)
      for i in 1 ... steps {
        let a = 2 * Float.pi * fraction * Float(i) / Float(steps)
        let p = c + float2(sin(a), -cos(a)) * r
        renderer.draw(stroke: last, to: p, width: w, color: warning.withAlpha(opacity))
        last = p
      }
    case .cached?:
      let color = renderer.resolve(.secondaryLabel).withAlpha(opacity)
      renderer.draw(stroke: c + float2(-3.5, 0) * s, to: c + float2(-1, 2.5) * s, width: w, color: color)
      renderer.draw(stroke: c + float2(-1, 2.5) * s, to: c + float2(3.5, -2.5) * s, width: w, color: color)
    case .failed?:
      let color = renderer.resolve(.destructive).withAlpha(opacity)
      let top = c + float2(0, -5) * s, left = c + float2(-5.5, 4.5) * s, right = c + float2(5.5, 4.5) * s
      renderer.draw(stroke: top, to: left, width: w, color: color)
      renderer.draw(stroke: left, to: right, width: w, color: color)
      renderer.draw(stroke: right, to: top, width: w, color: color)
      renderer.draw(stroke: c + float2(0, -1.5) * s, to: c + float2(0, 1) * s, width: w, color: color)
      renderer.draw(stroke: c + float2(0, 2.6) * s, to: c + float2(0, 3) * s, width: w, color: color)
    default: break
    }
  }

  /// A collapsed card's two dots, in the middle of its ends: the first input's, filled when any
  /// input is linked, and the first output's.
  private static func drawCollapsedDots(
    _ content: NodeCardContent, at origin: float2, scale s: Float, linkedInputs: UInt64?, opacity: Float,
    in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    let dot = M.socketRadius * 2 * s
    let ring = M.ringWidth * s
    if let first = content.inputs.first {
      let linked = linkedInputs.map { $0 != 0 } ?? content.inputs.contains { $0.linked }
      self.drawDot(first, filled: linked, at: origin + M.inputSocket(0, of: content) * s, diameter: dot, ring: ring,
                   opacity: opacity, in: renderer)
    }
    if let first = content.outputs.first {
      self.drawDot(first, filled: true, at: origin + M.outputSocket(0, of: content) * s, diameter: dot, ring: ring,
                   opacity: opacity, in: renderer)
    }
  }

  /// A Reroute: the pill's edge in its hue (the accent while selected) and a dot at each end, the
  /// input's filled while linked.
  private static func drawReroute(
    _ content: NodeCardContent, at origin: float2, size: float2, scale s: Float, opacity: Float, selected: Bool,
    linkedInputs: UInt64?, in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    let radii = float4(repeating: size.y * 0.5)
    renderer.draw(
      roundedRect: origin, size: size, radii: radii,
      color: selected ? renderer.resolve(.accent).withAlpha(opacity) : float4.hue(content.hue, alpha: 0.8 * opacity),
      strokeWidth: (selected ? 2 : 1) * s
    )
    let y = origin.y + size.y * 0.5
    let dot = M.rerouteDot * s
    if let input = content.inputs.first {
      let linked = linkedInputs.map { $0 & 1 != 0 } ?? input.linked
      self.drawDot(input, filled: linked, at: float2(origin.x + M.rerouteDotInset * s, y), diameter: dot,
                   ring: M.ringWidth * s, opacity: opacity, in: renderer)
    }
    if let output = content.outputs.first {
      self.drawDot(output, filled: true, at: float2(origin.x + size.x - M.rerouteDotInset * s, y), diameter: dot,
                   ring: M.ringWidth * s, opacity: opacity, in: renderer)
    }
  }

  /// An inside preview's well: a fill, the image fitted in it, or "No result yet".
  private static func drawWell(
    _ preview: NodeCardPreview, _ layout: NodeCardLayout, at origin: float2, size: float2, scale s: Float,
    opacity: Float, in renderer: Graphics2D
  ) {
    guard size.x > 0, size.y > 0 else { return }
    renderer.draw(
      roundedRect: origin, size: size, radii: float4(repeating: renderer.theme.radii.md * s),
      color: float4.fill.withAlpha(opacity)
    )
    if let image = preview.image {
      let drawn = self.fitted(image, in: size)
      renderer.draw(image: image, at: origin + (size - drawn) * 0.5, size: drawn, tint: float4(1, 1, 1, opacity))
    } else {
      let text = layout.placeholder
      renderer.draw(
        textLayout: text, at: origin + (size - text.size * s) * 0.5,
        color: renderer.resolve(.tertiaryLabel).withAlpha(opacity), scale: s
      )
    }
  }

  /// A `.below` preview: the image under the card, centred, with the popover shadow.
  private static func drawBelow(
    _ content: NodeCardContent, at origin: float2, size: float2, scale s: Float, opacity: Float,
    in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    guard let preview = content.preview, preview.placement == .below, let image = preview.image else { return }
    let room = float2(size.x - M.belowInset * 2 * s, preview.height * s)
    guard room.x > 0, room.y > 0 else { return }
    let drawn = self.fitted(image, in: room)
    let at = float2(origin.x + (size.x - drawn.x) * 0.5, origin.y + size.y + M.belowGap * s)
    let radii = float4(repeating: renderer.theme.radii.md * s)
    self.drawShadow(renderer.theme.shadows.popover, at: at, size: drawn, radii: radii, layers: 6, scale: s,
                    opacity: opacity, in: renderer)
    renderer.draw(image: image, at: at, size: drawn, tint: float4(1, 1, 1, opacity))
  }

  /// `image` as large as fits `room`, in its proportions.
  private static func fitted(_ image: BitmapTexture, in room: float2) -> float2 {
    let natural = simd_max(image.pointSize, float2(repeating: 1))
    return natural * min(room.x / natural.x, room.y / natural.y)
  }

  private static func drawDot(
    _ socket: NodeSocket, filled: Bool, at centre: float2, diameter: Float, ring: Float, opacity: Float,
    in renderer: Graphics2D
  ) {
    let origin = centre - diameter * 0.5
    let radii = float4(repeating: diameter * 0.5)
    let hue = float4.hue(socket.hue, alpha: opacity)
    if filled {
      renderer.draw(roundedRect: origin, size: float2(repeating: diameter), radii: radii, color: hue)
    } else {
      renderer.draw(roundedRect: origin, size: float2(repeating: diameter), radii: radii, color: float4.card.withAlpha(opacity))
      renderer.draw(roundedRect: origin, size: float2(repeating: diameter), radii: radii, color: hue, strokeWidth: ring)
    }
  }

  /// A wire between two socket centres (renderer coordinates): a cubic leaving `start` and
  /// arriving at `end` horizontally, in `hue`, 1.6 wide times `scale`. Sixteen short strokes; no
  /// allocation.
  ///
  /// `width` replaces the 1.6 (before `scale`); `dashed` draws every other of 32 strokes, for a
  /// wire still being dragged.
  public static func drawWire(
    from start: SIMD2<Float>, to end: SIMD2<Float>, hue: ThemeHue, scale: Float, opacity: Float = 1,
    width: Float = NodeCardMetrics.wireWidth, dashed: Bool = false, in renderer: Graphics2D
  ) {
    self.drawWire(
      from: start, to: end, color: float4.hue(hue, alpha: opacity), scale: scale, width: width, dashed: dashed,
      in: renderer
    )
  }

  /// `drawWire(…hue:…)` in any colour: a halo under a selected wire.
  public static func drawWire(
    from start: SIMD2<Float>, to end: SIMD2<Float>, color: float4, scale: Float,
    width: Float = NodeCardMetrics.wireWidth, dashed: Bool = false, in renderer: Graphics2D
  ) {
    // A role or hue keeps its alpha negated: zero is the only invisible one.
    guard color.w != 0, scale > 0 else { return }
    let (b, c) = self.wireControls(from: start, to: end, scale: scale)
    let w = width * scale
    let steps = dashed ? 32 : 16
    var last = start
    for i in 1 ... steps {
      let p = self.wirePoint(start, b, c, end, Float(i) / Float(steps))
      if !dashed || i % 2 == 1 { renderer.draw(stroke: last, to: p, width: w, color: color) }
      last = p
    }
  }

  /// The inner control points of the wire from `start` to `end`: each end leaves horizontally,
  /// reaching half the horizontal gap, at least 38 times `scale`.
  @inline(__always)
  public static func wireControls(
    from start: SIMD2<Float>, to end: SIMD2<Float>, scale: Float
  ) -> (SIMD2<Float>, SIMD2<Float>) {
    let reach = SIMD2<Float>(max(38 * scale, abs(end.x - start.x) * 0.5), 0)
    return (start + reach, end - reach)
  }

  /// The point at `u` (0 to 1) along the cubic `a`, `b`, `c`, `d`.
  @inline(__always)
  public static func wirePoint(
    _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>, _ u: Float
  ) -> SIMD2<Float> {
    let t = 1 - u
    return a * (t * t * t) + b * (3 * t * t * u) + c * (3 * t * u * u) + d * (u * u * u)
  }
}

/// One node card as an element, for stories and simple UIs: the card at its size, in its place.
/// A graph editor that pans and zooms many cards draws them with `NodeCardDrawing` instead.
///
///     NodeCard(NodeCardContent(title: "KSampler", hue: .indigo, inputs: [NodeSocket("model", hue: .purple)]))
public final class NodeCard : UIRenderableElement {
  public private(set) var content: NodeCardContent
  private var layout: NodeCardLayout
  public private(set) var position: float2 = .zero
  public private(set) var size: float2

  public init(_ content: NodeCardContent) {
    self.content = content
    self.layout = NodeCardLayout(content)
    self.size = NodeCardMetrics.size(of: content)
    super.init()
  }

  /// Skips an equal value; asks for layout when the size changed, else only for a redraw.
  public func setContent(_ value: NodeCardContent, _ context: UIContext) {
    guard value != self.content else { return }
    let resized = NodeCardMetrics.size(of: value) != NodeCardMetrics.size(of: self.content)
    self.content = value
    self.layout = NodeCardLayout(value)
    if resized {
      context.invalidateLayout(of: self)
    } else {
      context.invalidate(.render)
    }
  }

  public override func mount(_ context: UIContext) { context.registerRenderableView(self) }
  public override func unmount(_ context: UIContext) { context.unregisterRenderableView(self) }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    NodeCardMetrics.size(of: self.content)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = self.sizeThatFits(proposal)
    return self.size
  }

  public override func calcPosition(_ position: float2) { self.position = position }
  public override func getSize() -> float2 { self.size }

  /// The card and the shadow around it.
  public override var paintBounds: ClipRect? {
    let margin: Float = self.content.isSelected ? 28 : 4
    let below = NodeCardMetrics.overhang(of: self.content) + (NodeCardMetrics.overhang(of: self.content) > 0 ? 24 : 0)
    return ClipRect(position: self.position - margin, size: self.size + margin * 2 + float2(0, below))
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let origin = effect.apply(to: self.position) - renderer.size * 0.5
    NodeCardDrawing.draw(self.layout, at: origin, scale: effect.scale, opacity: effect.opacity, in: renderer)
  }
}

extension NodeCard: AutomationLabelled {
  package var automationLabel: String? { self.content.title }
}
