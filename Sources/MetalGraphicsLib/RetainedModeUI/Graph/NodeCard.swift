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

/// A setting on a node: its label, and its value in a small well.
public struct NodeWidget: Hashable, Sendable {
  public var label: String
  public var value: String

  public init(_ label: String, _ value: String) {
    self.label = label
    self.value = value
  }
}

/// What a node card shows: a header (a tile with the title's first letter, the title, an optional
/// status), a row per input and output pair, a row per widget.
public struct NodeCardContent: Hashable, Sendable {
  public var title: String
  /// The header's category hue.
  public var hue: ThemeHue
  public var inputs: [NodeSocket]
  public var outputs: [NodeSocket]
  public var widgets: [NodeWidget]
  /// Trailing text in the header.
  public var status: String?
  public var isSelected: Bool
  public var width: Float

  public init(
    title: String, hue: ThemeHue = .gray, inputs: [NodeSocket] = [], outputs: [NodeSocket] = [],
    widgets: [NodeWidget] = [], status: String? = nil, isSelected: Bool = false, width: Float = NodeCardMetrics.width
  ) {
    self.title = title
    self.hue = hue
    self.inputs = inputs
    self.outputs = outputs
    self.widgets = widgets
    self.status = status
    self.isSelected = isSelected
    self.width = width
  }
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

  /// The card's size for `content`, in points.
  public static func size(of content: NodeCardContent) -> SIMD2<Float> {
    let rows = Float(max(content.inputs.count, content.outputs.count))
    let height = headerHeight + rows * rowHeight + Float(content.widgets.count) * widgetHeight + padding
    return SIMD2(content.width, height)
  }

  /// Centre of input socket `index`, relative to the card's top-left corner, in points.
  public static func inputSocket(_ index: Int, of content: NodeCardContent) -> SIMD2<Float> {
    SIMD2(0, headerHeight + (Float(index) + 0.5) * rowHeight)
  }

  /// Centre of output socket `index`, relative to the card's top-left corner, in points.
  public static func outputSocket(_ index: Int, of content: NodeCardContent) -> SIMD2<Float> {
    SIMD2(content.width, headerHeight + (Float(index) + 0.5) * rowHeight)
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
    self.status = content.status.map { Self.line($0, type.footnote, content.width * 0.4) }
    let titleLeft = M.headerLeading + M.chevronWidth + M.headerGap + M.tileSize + M.headerGap
    let statusWidth = self.status.map { $0.size.x + M.headerGap } ?? 0
    self.title = Self.line(content.title, type.headline, content.width - titleLeft - M.headerTrailing - statusWidth)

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
    for widget in content.widgets {
      let value = Self.line(widget.value, name, M.valueMaxWidth - M.valueInset * 2)
      let well = min(max(value.size.x + M.valueInset * 2, M.valueMinWidth), M.valueMaxWidth)
      labels.append(Self.line(widget.label, name, content.width - M.widgetInset * 2 - M.widgetGap - well))
      values.append(value)
      widths.append(well)
    }
    self.widgetLabels = labels
    self.widgetValues = values
    self.valueWidths = widths
  }

  /// One line of `text`, cut at an ellipsis past `width`.
  private static func line(_ text: String, _ font: TextFont, _ width: Float?) -> TextLayout {
    layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: 1),
      maxSize: float2(max(width ?? .greatestFiniteMagnitude, 1), .greatestFiniteMagnitude), keepsFirstLine: true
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
  /// own buffers.
  ///
  /// `selected` and `linkedInputs` (bit `i` for input `i`, the first 64) stand in for the
  /// content's `isSelected` and inputs' `linked` when given, so a canvas that keeps those apart
  /// from the text does not reshape a card when they change.
  public static func draw(
    _ layout: NodeCardLayout, at origin: SIMD2<Float>, scale s: Float, opacity: Float = 1, selected: Bool? = nil,
    linkedInputs: UInt64? = nil, detail: NodeCardDetail = .full, in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    guard opacity > 0, s > 0 else { return }
    let content = layout.content
    let isSelected = selected ?? content.isSelected
    let size = M.size(of: content) * s
    let radius = renderer.theme.radii.lg * s
    let radii = float4(repeating: radius)

    // The shadow: the theme's control shadow, the float one while selected, as stacked copies of
    // the card that grow and fade (a blur is not available under the caller's own effects).
    let shadow = isSelected ? renderer.theme.shadows.float : renderer.theme.shadows.control
    let layers = isSelected ? 8 : 1
    for i in 0 ..< layers {
      let t = Float(i + 1) / Float(layers)
      let grow = shadow.radius * t * s
      // Each copy covers a little more than the last, so the alpha under the card is their sum
      // and it fades outwards.
      let share = 0.5 / Float(layers)
      renderer.draw(
        roundedRect: origin + float2(shadow.x, shadow.y) * s - grow, size: size + grow * 2, radii: radii + grow,
        color: shadow.color.withAlpha(opacity * share)
      )
    }

    renderer.draw(roundedRect: origin, size: size, radii: radii, color: float4.card.withAlpha(opacity))

    if case .title(let textSize) = detail {
      self.drawSummary(
        layout, at: origin, scale: s, size: size, radii: radii, textSize: textSize, opacity: opacity,
        selected: isSelected, linkedInputs: linkedInputs, in: renderer
      )
      return
    }

    // The header: the category hue at 8%, a hairline under it.
    let headerHeight = M.headerHeight * s
    renderer.draw(
      roundedRect: origin, size: float2(size.x, headerHeight), radii: float4(0, radius, 0, radius),
      color: float4.hue(content.hue, alpha: 0.08 * opacity)
    )
    renderer.draw(
      roundedRect: origin + float2(0, headerHeight - M.hairline * s), size: float2(size.x, M.hairline * s),
      radii: .zero, color: float4.separator.withAlpha(opacity)
    )
    let midY = origin.y + headerHeight * 0.5
    let secondary = renderer.resolve(.secondaryLabel).withAlpha(opacity)
    let primary = renderer.resolve(.label).withAlpha(opacity)

    // A chevron down, then the tile with the title's first letter.
    let chevron = float2(origin.x + (M.headerLeading + M.chevronWidth * 0.5) * s, midY)
    let stroke = 1.4 * s
    renderer.draw(stroke: chevron + float2(-3.5, -1.5) * s, to: chevron + float2(0, 2) * s, width: stroke, color: secondary)
    renderer.draw(stroke: chevron + float2(0, 2) * s, to: chevron + float2(3.5, -1.5) * s, width: stroke, color: secondary)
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
    if let status = layout.status {
      renderer.draw(
        textLayout: status,
        at: float2(origin.x + size.x - (M.headerTrailing + status.size.x) * s, midY - status.size.y * s * 0.5),
        color: secondary, scale: s
      )
    }

    let ringWidth = M.ringWidth * s
    // The ring: a hairline border, or the accent while selected. Under the dots, which sit over it.
    if isSelected {
      renderer.draw(
        roundedRect: origin, size: size, radii: radii, color: renderer.resolve(.accent).withAlpha(opacity),
        strokeWidth: ringWidth
      )
    } else {
      renderer.draw(
        roundedRect: origin, size: size, radii: radii, color: float4.border.withAlpha(opacity), strokeWidth: M.hairline * s
      )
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
      let rowMid = y + M.widgetHeight * s * 0.5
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
      y += M.widgetHeight * s
    }
  }

  /// `NodeCardDetail.title`: the band, the ring, the dots, the big title.
  private static func drawSummary(
    _ layout: NodeCardLayout, at origin: SIMD2<Float>, scale s: Float, size: SIMD2<Float>, radii: float4,
    textSize: Float, opacity: Float, selected: Bool, linkedInputs: UInt64?, in renderer: Graphics2D
  ) {
    typealias M = NodeCardMetrics
    let content = layout.content
    let headerHeight = M.headerHeight * s
    renderer.draw(
      roundedRect: origin, size: float2(size.x, headerHeight), radii: float4(0, radii.x, 0, radii.x),
      color: float4.hue(content.hue, alpha: 0.5 * opacity)
    )
    let ringWidth = M.ringWidth * s
    if selected {
      renderer.draw(
        roundedRect: origin, size: size, radii: radii, color: renderer.resolve(.accent).withAlpha(opacity),
        strokeWidth: ringWidth
      )
    } else {
      renderer.draw(
        roundedRect: origin, size: size, radii: radii, color: float4.border.withAlpha(opacity), strokeWidth: M.hairline * s
      )
    }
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
    // The title, centred in the body, shrunk to fit inside the dots' boxes and the card.
    let title = layout.summary
    let body = float2(size.x - M.dotSlot * s, size.y - headerHeight - M.padding * s)
    guard title.size.x > 0, title.size.y > 0, body.x > 0, body.y > 0 else { return }
    let scale = min(textSize / title.size.y, body.x / title.size.x, body.y / title.size.y)
    let centre = origin + float2(size.x * 0.5, headerHeight + (size.y - headerHeight) * 0.5)
    renderer.draw(
      textLayout: title, at: centre - title.size * scale * 0.5, color: float4.hue(content.hue, alpha: opacity),
      scale: scale
    )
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
    return ClipRect(position: self.position - margin, size: self.size + margin * 2)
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
