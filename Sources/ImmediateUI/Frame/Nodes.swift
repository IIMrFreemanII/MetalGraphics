import MetalGraphicsCore
import simd

/// What a node is. One `switch` on it per pass.
public enum NodeKind: UInt8, BitwiseCopyable, Sendable {
  case root, vstack, hstack, zstack, spacer, text, shape, scroll, list, divider, icon, custom, image, canvas
  /// An AppKit view (`ui.nativeView`): its payload is the host's index in `nativeHosts`.
  case native
  /// A chart's plot or a gauge, drawn by `ChartEngine` / `ChartGaugeRenderer`.
  case chart
  /// The candidates of `firstThatFits`: only the first that fits is laid out and shown.
  case fits
  /// Children left to right, wrapping onto the next line (`wrapStack`): its payload is the line
  /// spacing's bit pattern, its spec's spacing the gap on a line.
  case wrap
}

/// Per-node bits read by every pass.
@usableFromInline
struct NodeFlags: OptionSet, BitwiseCopyable, Sendable {
  @usableFromInline var rawValue: UInt16
  @inlinable init(rawValue: UInt16) { self.rawValue = rawValue }
  /// Keeps what is drawn and hit under it inside its rect.
  @usableFromInline static let clips = NodeFlags(rawValue: 1 << 0)
  /// Takes pointer input: has a slot in the interaction pool.
  @usableFromInline static let interactive = NodeFlags(rawValue: 1 << 1)
  /// Drawn after everything else, and hit first: a popover, a menu, a tooltip.
  @usableFromInline static let overlay = NodeFlags(rawValue: 1 << 2)
  /// Greyed out and not hit.
  @usableFromInline static let disabled = NodeFlags(rawValue: 1 << 3)
  /// Selected, for automation and drawing.
  @usableFromInline static let selected = NodeFlags(rawValue: 1 << 4)
  /// A circle or capsule: corners as round as its size allows.
  @usableFromInline static let capsule = NodeFlags(rawValue: 1 << 5)
  /// A scroll view or list that runs across instead of down.
  @usableFromInline static let horizontal = NodeFlags(rawValue: 1 << 6)
  /// An overlay that blocks what is under it: a sheet, an alert.
  @usableFromInline static let modal = NodeFlags(rawValue: 1 << 7)
  /// A `firstThatFits` candidate that did not win: zero size, not laid out further, drawn, hit or
  /// hashed, with its subtree.
  @usableFromInline static let hidden = NodeFlags(rawValue: 1 << 8)
  /// Drawn but never hit, hovered or focused, with everything inside it (`Style.hitTesting(false)`).
  @usableFromInline static let noHit = NodeFlags(rawValue: 1 << 9)
  /// A container whose children are placed by it (from the size it was handed last frame) and
  /// so ask for no room: its content size is zero, it takes what its parent offers (`dockArea`).
  @usableFromInline static let ignoresContent = NodeFlags(rawValue: 1 << 10)
  /// An `hstack` that lines its children up on the first / last line of text each has
  /// (`.alignment(.firstTextBaseline)`); one without text lines up by its bottom.
  @usableFromInline static let firstBaseline = NodeFlags(rawValue: 1 << 11)
  @usableFromInline static let lastBaseline = NodeFlags(rawValue: 1 << 12)
  @usableFromInline static let baselines: NodeFlags = [.firstBaseline, .lastBaseline]
  /// Takes the wheel before the scroll views around it: a zoomable chart.
  @usableFromInline static let takesWheel = NodeFlags(rawValue: 1 << 13)
  /// Set by `computeReach` at the end of a frame, not by recording: the node or something under
  /// it may draw outside its own rect (an effect or shadow, text wider than its box, a thick
  /// outline, a child sticking out of a parent that does not clip it). `render` skips an
  /// off-screen subtree only when neither this nor `holdsDrawing` is set.
  @usableFromInline static let escapes = NodeFlags(rawValue: 1 << 14)
  /// Set by `computeReach`: the node or something under it must be walked even off-screen,
  /// because `render` collects an overlay there or its drawing has side effects (a canvas keeps
  /// its hit rows, a chart its engine, an animated icon its player). Clipping does not stop it.
  @usableFromInline static let holdsDrawing = NodeFlags(rawValue: 1 << 15)
  /// Both `computeReach` bits: derived, so left out of the frame hash.
  @usableFromInline static let reach: NodeFlags = [.escapes, .holdsDrawing]
}

/// How a node sizes along one axis.
@usableFromInline
enum SizeMode: UInt8, BitwiseCopyable, Sendable {
  /// As big as its content, within `min`...`max`.
  case fit
  /// Exactly `value`.
  case fixed
  /// As big as its parent allows, within `min`...`max`.
  case grow
}

@usableFromInline
struct AxisSpec: BitwiseCopyable {
  @usableFromInline var mode: SizeMode = .fit
  @usableFromInline var value: Float = 0
  @usableFromInline var min: Float = 0
  @usableFromInline var max: Float = .infinity

  @inlinable init() {}

  @inlinable
  func clamp(_ length: Float) -> Float {
    self.mode == .fixed ? self.value : Swift.min(Swift.max(length, self.min), self.max)
  }
}

/// What layout reads of a node: its sizing, padding, spacing and alignment.
@usableFromInline
struct LayoutSpec: BitwiseCopyable {
  @usableFromInline var x = AxisSpec()
  @usableFromInline var y = AxisSpec()
  /// Top, leading, bottom, trailing.
  @usableFromInline var padding = float4.zero
  @usableFromInline var spacing: Float = 0
  /// Where children sit in spare room, 0 (leading, top) ... 1 (trailing, bottom), per axis.
  @usableFromInline var align = float2(0.5, 0.5)
  /// Moves the node after layout, without moving anything else.
  @usableFromInline var offset = float2.zero

  @inlinable init() {}

  @inlinable subscript(axis axis: Int) -> AxisSpec {
    get { axis == 0 ? self.x : self.y }
    set { if axis == 0 { self.x = newValue } else { self.y = newValue } }
  }
}

/// What is drawn behind a node: a fill, an outline, frosted glass, in a rounded rect.
@usableFromInline
struct BoxPaint: BitwiseCopyable {
  @usableFromInline var fill = float4.zero
  @usableFromInline var stroke = float4.zero
  @usableFromInline var strokeWidth: Float = 0
  /// Top left, top right, bottom right, bottom left, as `Graphics2D` takes them.
  @usableFromInline var radii = float4.zero
  /// A `ThemeMaterial`'s raw value, or -1 for none.
  @usableFromInline var glass: Int8 = -1
  @usableFromInline var opacity: Float = 1

  @inlinable init() {}
}

/// Where an overlay goes.
public enum OverlayPlacement: UInt8, Sendable {
  /// Under its anchor, left edges aligned; above it when there is no room below.
  case below
  case above
  /// At a point: a context menu at the pointer, a tooltip beside it.
  case pointer
  /// In the middle of the window: an alert.
  case center
  /// Centred at the window's top: a sheet.
  case top
  /// All of the window: a scrim.
  case cover
}

/// An overlay root's payload: what it is placed against.
@usableFromInline
struct OverlayPayload: BitwiseCopyable {
  /// The anchor node's index this frame, or -1 to place at `point`.
  @usableFromInline var anchor: Int32
  @usableFromInline var placement: UInt8
  @usableFromInline var point: float2
  /// Space from the anchor and the window's edges.
  @usableFromInline var gap: Float
  @inlinable init(anchor: Int32, placement: OverlayPlacement, point: float2 = .zero, gap: Float) {
    self.anchor = anchor
    self.placement = placement.rawValue
    self.point = point
    self.gap = gap
  }
}

/// An image node's payload: a slot of the context's image table and how it is drawn.
@usableFromInline
struct ImagePayload: BitwiseCopyable {
  @usableFromInline var source: Int32
  /// The foreground: a template's colour, an SVG's `currentColor`.
  @usableFromInline var tint: float4
  @usableFromInline var template: Bool
  @usableFromInline var mode: ImageMode
  /// The image's own size, in points.
  @usableFromInline var natural: float2

  @inlinable
  init(source: Int32, tint: float4, template: Bool, mode: ImageMode, natural: float2) {
    self.source = source
    self.tint = tint
    self.template = template
    self.mode = mode
    self.natural = natural
  }
}

/// A visual effect on a node and everything under it, as the retained `EffectElement`,
/// `ShadowElement` and `TransitionElement` draw: purely visual, layout and hit-testing see the
/// node where it was laid out.
@usableFromInline
struct EffectPayload: BitwiseCopyable, Equatable {
  @usableFromInline var opacity: Float = 1
  @usableFromInline var scale: Float = 1
  /// Where it scales from, as a fraction of its rect.
  @usableFromInline var anchor = float2(0.5, 0.5)
  /// A move in points, and one as a fraction of its own size (a transition's `move(edge)`).
  @usableFromInline var offset = float2.zero
  @usableFromInline var offsetFraction = float2.zero
  /// Its shape's shadow, cast by every shape under it; none when alpha is 0.
  @usableFromInline var shadowColor = float4.zero
  @usableFromInline var shadowRadius: Float = 0
  @usableFromInline var shadowOffset = float2.zero

  @inlinable init() {}

  @inlinable var hasShadow: Bool { self.shadowColor.w != 0 }

  /// `state` on top of this: opacities and scales multiply, moves add.
  @inlinable
  func combined(_ state: ImmediateContext.TransitionState) -> EffectPayload {
    var e = self
    e.opacity *= state.opacity
    e.scale *= state.scale
    e.offset += state.offset
    e.offsetFraction += state.offsetFraction
    return e
  }
}

/// A text node's payload.
@usableFromInline
struct TextPayload: BitwiseCopyable {
  @usableFromInline var text: ImText
  @usableFromInline var hash: UInt64
  @usableFromInline var role: TextRole
  @usableFromInline var color: float4
  /// 0 for as many lines as fit.
  @usableFromInline var lineLimit: Int32
  /// Its slot in the text cache once measured; -1 before.
  @usableFromInline var layout: Int32
  /// Its row in `Nodes.richs` for a text of several styled runs (`richText`); -1 for plain text.
  @usableFromInline var rich: Int32

  @inlinable
  init(text: ImText, hash: UInt64, role: TextRole, color: float4, lineLimit: Int32, rich: Int32 = -1) {
    self.text = text
    self.hash = hash
    self.role = role
    self.color = color
    self.lineLimit = lineLimit
    self.layout = -1
    self.rich = rich
  }
}

/// What a rich text node adds to its `TextPayload`: where its runs are (kept by the caller's
/// `RichTextRuns`, valid for the frame that recorded it) and its paints, copied into
/// `Nodes.richPaints` so the node can still be drawn, as a ghost, after the runs are gone.
@usableFromInline
struct RichPayload: BitwiseCopyable {
  @usableFromInline var runs: UnsafePointer<RichRun>
  @usableFromInline var bytes: UnsafePointer<UInt8>
  @usableFromInline var count: Int32
  /// The first of its `count` rows in `Nodes.richPaints`.
  @usableFromInline var paintStart: Int32
  /// A hash of the paints: what makes the frame hash change when only a colour does.
  @usableFromInline var paintHash: UInt64
  /// The node's id, which `richTextSegments` finds its layout by.
  @usableFromInline var id: UInt64

  @inlinable
  init(runs: UnsafePointer<RichRun>, bytes: UnsafePointer<UInt8>, count: Int32, paintStart: Int32, paintHash: UInt64, id: UInt64) {
    self.id = id
    self.runs = runs
    self.bytes = bytes
    self.count = count
    self.paintStart = paintStart
    self.paintHash = paintHash
  }
}

/// The colours of one run of a rich text.
@usableFromInline
struct RichPaint: BitwiseCopyable {
  @usableFromInline var text: float4
  @usableFromInline var underline: float4
  @usableFromInline var strikethrough: float4
}

/// What automation reads of a node: the label it is found by, its role and value.
@usableFromInline
struct NodeMeta: BitwiseCopyable {
  @usableFromInline var label: ImText
  @usableFromInline var role: AutomationRole
  /// A value for automation to read: a slider's, a toggle's (0/1); NaN for none.
  @usableFromInline var value: Float
  /// A text value for automation to read: a field's text.
  @usableFromInline var text: ImText
  /// Its label came from `.help`: shown as a tooltip after the pointer rests on it.
  @usableFromInline var tooltip = false
  /// A tooltip text of its own, for a node whose label is not it (a link's label is its text).
  @usableFromInline var help: ImText = .empty

  @inlinable
  init(label: ImText, role: AutomationRole, value: Float = .nan, text: ImText = .empty) {
    self.label = label
    self.role = role
    self.value = value
    self.text = text
  }
}

/// What kind of control automation sees.
public enum AutomationRole: UInt8, BitwiseCopyable, Sendable {
  case group, text, button, toggle, slider, textField, image, list, row, menu, menuItem, tab, other, nativeView
}

/// What a text node is set in: one of the theme's type roles, resolved against the window's
/// theme when measured and drawn (so text follows the design system with nothing hard-coded),
/// or a font registered with `ImmediateContext.font(_:)`.
public struct TextRole: BitwiseCopyable, Sendable, Hashable {
  @usableFromInline let raw: UInt8
  @inlinable init(raw: UInt8) { self.raw = raw }

  public static let largeTitle = TextRole(raw: 0)
  public static let title = TextRole(raw: 1)
  public static let title2 = TextRole(raw: 2)
  public static let title3 = TextRole(raw: 3)
  public static let headline = TextRole(raw: 4)
  public static let body = TextRole(raw: 5)
  public static let callout = TextRole(raw: 6)
  public static let subheadline = TextRole(raw: 7)
  public static let footnote = TextRole(raw: 8)
  public static let mono = TextRole(raw: 9)
  public static let monoSmall = TextRole(raw: 10)
  /// How many theme roles there are; registered fonts follow.
  @usableFromInline static let themeRoles: UInt8 = 11

  /// The theme's font for a theme role; nil for a registered font.
  func themeFont(in theme: Theme) -> TextFont? {
    let type = theme.typography
    switch self.raw {
    case 0: return type.largeTitle
    case 1: return type.title
    case 2: return type.title2
    case 3: return type.title3
    case 4: return type.headline
    case 5: return type.body
    case 6: return type.callout
    case 7: return type.subheadline
    case 8: return type.footnote
    case 9: return type.mono
    case 10: return type.monoSmall
    default: return nil
    }
  }
}

/// Every node of one frame, as columns: a node is a row across them, by index, in pre-order (a
/// parent before its children, siblings in order). Layout and drawing scan them in order or in
/// reverse; nothing points to anything but by index.
@usableFromInline
struct Nodes {
  // Structure.
  @usableFromInline var kind = Column<NodeKind>(capacity: 256)
  @usableFromInline var flags = Column<NodeFlags>(capacity: 256)
  @usableFromInline var parent = Column<Int32>(capacity: 256)
  @usableFromInline var firstChild = Column<Int32>(capacity: 256)
  @usableFromInline var lastChild = Column<Int32>(capacity: 256)
  @usableFromInline var nextSibling = Column<Int32>(capacity: 256)
  /// One past its last descendant: a subtree is `i..<end[i]`.
  @usableFromInline var end = Column<Int32>(capacity: 256)
  @usableFromInline var id = Column<UInt64>(capacity: 256)
  // Layout in and out.
  @usableFromInline var spec = Column<LayoutSpec>(capacity: 256)
  @usableFromInline var size = Column<float2>(capacity: 256)
  /// The smallest it can be along each axis: what a parent short of room shrinks it to.
  @usableFromInline var minSize = Column<float2>(capacity: 256)
  /// x, y, width, height, window points, y down.
  @usableFromInline var rect = Column<float4>(capacity: 256)
  /// The clip it is drawn and hit inside: min x, min y, max x, max y.
  @usableFromInline var clip = Column<float4>(capacity: 256)
  // Payloads, by index into a side column, -1 for none.
  @usableFromInline var paint = Column<Int32>(capacity: 256)
  @usableFromInline var payload = Column<Int32>(capacity: 256)
  @usableFromInline var interact = Column<Int32>(capacity: 256)
  @usableFromInline var meta = Column<Int32>(capacity: 256)
  /// A visual effect (shadow, scale, a transition's fade or move) on the node and its subtree.
  @usableFromInline var effect = Column<Int32>(capacity: 256)
  /// Which theme the node draws in: a slot of the context's per-frame theme table, 0 for the window's.
  @usableFromInline var themeIndex = Column<Int8>(capacity: 256)

  // Side columns.
  @usableFromInline var paints = Column<BoxPaint>(capacity: 128)
  @usableFromInline var texts = Column<TextPayload>(capacity: 128)
  @usableFromInline var richs = Column<RichPayload>(capacity: 4)
  @usableFromInline var richPaints = Column<RichPaint>(capacity: 16)
  @usableFromInline var metas = Column<NodeMeta>(capacity: 64)
  @usableFromInline var overlays = Column<OverlayPayload>(capacity: 8)
  @usableFromInline var images = Column<ImagePayload>(capacity: 32)
  @usableFromInline var effects = Column<EffectPayload>(capacity: 16)
  @usableFromInline var glyphs = Column<GlyphPayload>(capacity: 16)
  @usableFromInline var canvases = Column<CanvasPayload>(capacity: 4)
  @usableFromInline var canvasRows = Column<CanvasRow>(capacity: 64)
  @usableFromInline var charts = Column<ChartPayload>(capacity: 8)

  @inlinable init() {}

  @inlinable var count: Int { self.kind.count }

  mutating func removeAll() {
    self.kind.removeAll(); self.flags.removeAll(); self.parent.removeAll(); self.firstChild.removeAll()
    self.lastChild.removeAll(); self.nextSibling.removeAll(); self.end.removeAll(); self.id.removeAll()
    self.spec.removeAll(); self.size.removeAll(); self.minSize.removeAll(); self.rect.removeAll(); self.clip.removeAll()
    self.paint.removeAll(); self.payload.removeAll(); self.interact.removeAll(); self.meta.removeAll()
    self.effect.removeAll(); self.themeIndex.removeAll(); self.effects.removeAll(); self.glyphs.removeAll()
    self.canvases.removeAll(); self.canvasRows.removeAll(); self.charts.removeAll()
    self.paints.removeAll(); self.texts.removeAll(); self.metas.removeAll(); self.overlays.removeAll()
    self.images.removeAll(); self.richs.removeAll(); self.richPaints.removeAll()
  }

  func deallocate() {
    self.kind.deallocate(); self.flags.deallocate(); self.parent.deallocate(); self.firstChild.deallocate()
    self.lastChild.deallocate(); self.nextSibling.deallocate(); self.end.deallocate(); self.id.deallocate()
    self.spec.deallocate(); self.size.deallocate(); self.minSize.deallocate(); self.rect.deallocate(); self.clip.deallocate()
    self.paint.deallocate(); self.payload.deallocate(); self.interact.deallocate(); self.meta.deallocate()
    self.effect.deallocate(); self.themeIndex.deallocate(); self.effects.deallocate(); self.glyphs.deallocate()
    self.canvases.deallocate(); self.canvasRows.deallocate(); self.charts.deallocate()
    self.paints.deallocate(); self.texts.deallocate(); self.metas.deallocate(); self.overlays.deallocate()
    self.images.deallocate(); self.richs.deallocate(); self.richPaints.deallocate()
  }

  /// Appends `count` uninitialised rows to every node column at once (one growth at most each),
  /// returning the first new row's index. The caller fills every column from it.
  @inlinable @discardableResult
  mutating func appendUninitialized(_ count: Int) -> Int {
    let first = self.kind.count
    self.kind.appendUninitialized(count)
    self.flags.appendUninitialized(count)
    self.parent.appendUninitialized(count)
    self.firstChild.appendUninitialized(count)
    self.lastChild.appendUninitialized(count)
    self.nextSibling.appendUninitialized(count)
    self.end.appendUninitialized(count)
    self.id.appendUninitialized(count)
    self.spec.appendUninitialized(count)
    self.size.appendUninitialized(count)
    self.minSize.appendUninitialized(count)
    self.rect.appendUninitialized(count)
    self.clip.appendUninitialized(count)
    self.paint.appendUninitialized(count)
    self.payload.appendUninitialized(count)
    self.interact.appendUninitialized(count)
    self.meta.appendUninitialized(count)
    self.effect.appendUninitialized(count)
    self.themeIndex.appendUninitialized(count)
    return first
  }

  /// Ends the subtree of `index` at the node count: its last descendant is the last node so far.
  @inlinable
  mutating func close(at index: Int32) {
    self.end.base[Int(index)] = Int32(self.kind.count)
  }

  /// Appends a node under `parent` (-1 for the root) and links it as that parent's last child.
  @inlinable @discardableResult
  mutating func append(
    kind: NodeKind, parent: Int32, id: UInt64, spec: LayoutSpec, flags: NodeFlags = [],
    paint: Int32 = -1, payload: Int32 = -1, interact: Int32 = -1, meta: Int32 = -1, effect: Int32 = -1,
    themeIndex: Int8 = 0
  ) -> Int32 {
    let index = self.kind.append(kind)
    self.flags.append(flags)
    self.parent.append(parent)
    self.firstChild.append(-1)
    self.lastChild.append(-1)
    self.nextSibling.append(-1)
    self.end.append(index + 1)
    self.id.append(id)
    self.spec.append(spec)
    self.size.append(.zero)
    self.minSize.append(.zero)
    self.rect.append(.zero)
    self.clip.append(.zero)
    self.paint.append(paint)
    self.payload.append(payload)
    self.interact.append(interact)
    self.meta.append(meta)
    self.effect.append(effect)
    self.themeIndex.append(themeIndex)
    if parent >= 0 {
      let last = self.lastChild[parent]
      if last >= 0 { self.nextSibling[last] = index } else { self.firstChild[parent] = index }
      self.lastChild[parent] = index
    }
    return index
  }
}
