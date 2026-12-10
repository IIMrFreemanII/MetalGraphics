import AppKit
import Foundation
import GameController
import MetalGraphicsCore
import simd

// The profiler's three data widgets: a strip of frames stacked by phase, one thread's zones on a
// time axis, and a flame graph of aggregated zones. Each is one canvas (its boxes and bars are
// rows of one shape column) with a text node per label wide enough to read, inside a clipped
// stack. They keep no state: hover, click, drag and wheel are read from the pointer against the
// rect the canvas had last frame, with the geometry the widget draws by, and the caller owns what
// is shown (the first frame, the visible time range) and applies the result.

/// What `ui.frameStrip` reports this frame. Indices are frames of the arrays passed in (not
/// columns); -1 is none.
public struct FrameStripResult: Equatable, Sendable {
  /// The frame under the pointer.
  public var hovered: Int
  /// The frame clicked this frame.
  public var clicked: Int
  /// A drag-selection that ended this frame: the frames from where the button went down to where
  /// it came up. Nil on every other frame.
  public var range: Range<Int>?
  /// Whole frames the wheel or trackpad asks to move the strip by this frame; positive is later.
  public var scroll: Int

  public init(hovered: Int = -1, clicked: Int = -1, range: Range<Int>? = nil, scroll: Int = 0) {
    self.hovered = hovered
    self.clicked = clicked
    self.range = range
    self.scroll = scroll
  }
}

/// How a frame of a `frameStrip` ended up.
public enum FrameKind: UInt8, Sendable {
  /// Rendered normally.
  case drawn = 0
  /// Nothing changed, so nothing was drawn: shown faint.
  case idle = 1
  /// Woken from idle: shown as a dashed outline.
  case wake = 2
}

/// What `ui.timelineTrack` reports this frame. Zone indices are into the `TimelineZones` passed
/// in; -1 is none.
public struct TimelineResult: Equatable, Sendable {
  public var hovered: Int
  public var clicked: Int
  public var doubleClicked: Int
  /// Milliseconds to move the visible range by (a drag or horizontal scroll): positive is later.
  public var pan: Double
  /// A factor to zoom the visible range by about `zoomAnchor` (1 is none; above 1 zooms in).
  /// Option and the wheel, or a pinch.
  public var zoom: Double
  /// The time under the pointer, in milliseconds, which a zoom keeps where it is.
  public var zoomAnchor: Double

  public init(hovered: Int = -1, clicked: Int = -1, doubleClicked: Int = -1, pan: Double = 0, zoom: Double = 1, zoomAnchor: Double = 0) {
    self.hovered = hovered
    self.clicked = clicked
    self.doubleClicked = doubleClicked
    self.pan = pan
    self.zoom = zoom
    self.zoomAnchor = zoomAnchor
  }
}

/// The zones of one thread, as columns sorted by start: what `ui.timelineTrack` draws. A zone's
/// `depth` is its row, 0 for a root; a zone lies inside the zone before it of the depth above, so
/// the zones overlapping a moment are one per depth.
public struct TimelineZones: Sendable {
  /// Milliseconds on the track's time axis.
  public var start: [Double]
  public var end: [Double]
  public var depth: [UInt8]
  public var hue: [ThemeHue]
  /// Indices into `names`.
  public var name: [Int32]
  public var names: [String]

  public init(
    start: [Double] = [], end: [Double] = [], depth: [UInt8] = [], hue: [ThemeHue] = [], name: [Int32] = [], names: [String] = []
  ) {
    self.start = start
    self.end = end
    self.depth = depth
    self.hue = hue
    self.name = name
    self.names = names
  }

  public var count: Int { self.start.count }
}

/// What `ui.flameGraph` reports this frame; -1 is none.
public struct FlameResult: Equatable, Sendable {
  public var hovered: Int
  public var clicked: Int
  public var doubleClicked: Int

  public init(hovered: Int = -1, clicked: Int = -1, doubleClicked: Int = -1) {
    self.hovered = hovered
    self.clicked = clicked
    self.doubleClicked = doubleClicked
  }
}

/// The aggregated zones of a flame graph, as columns: a box per node, at `depth` rows down, from
/// `x0` to `x1` as fractions of the width.
public struct FlameNodes: Sendable {
  public var depth: [UInt8]
  public var x0: [Float]
  public var x1: [Float]
  public var hue: [ThemeHue]
  /// Indices into `names`.
  public var name: [Int32]
  /// An index into `names` for the text after the name in a wide box (a duration), or -1.
  public var detail: [Int32]
  public var names: [String]

  public init(
    depth: [UInt8] = [], x0: [Float] = [], x1: [Float] = [], hue: [ThemeHue] = [], name: [Int32] = [], detail: [Int32] = [],
    names: [String] = []
  ) {
    self.depth = depth
    self.x0 = x0
    self.x1 = x1
    self.hue = hue
    self.name = name
    self.detail = detail
    self.names = names
  }

  public var count: Int { self.depth.count }
}

/// Metrics shared by the three widgets, in points.
enum ProfilingMetrics {
  static let rowHeight: Float = 18
  static let rowPitch: Float = 20
  /// A name is drawn in a box wider than this, and the duration after it in one wider than `detailWidth`.
  static let nameWidth: Float = 34
  static let detailWidth: Float = 110
  static let boxPadding: Float = 4
  static let fillOpacity: Float = 0.30
  static let hoverOpacity: Float = 0.46
  static let outline: Float = 1.5

  static let gutter: Float = 40
  static let barWidth: Float = 5
  static let barPitch: Float = 7
  /// Room above the tallest bar for the over-budget dot.
  static let dotRoom: Float = 6
  static let budget120: Float = 8.33
  static let budget60: Float = 16.67
  static let dash: Float = 3
}

extension ImmediateContext {
  /// Whether Option is held: what turns the wheel into a zoom.
  var optionHeld: Bool {
    let input = self.input
    return input.heldModifiers.contains(.option) || input.keysPressed.contains(.leftAlt) || input.keysPressed.contains(.rightAlt)
  }

  /// Opens the clipped stack a profiling widget is drawn in, `size` big, and records its canvas,
  /// the one node that takes the pointer, at `units` of its own (the size it had last frame, so
  /// one unit is one point). `content` then draws shapes and labels. Closes the stack.
  @inline(__always)
  func profilingSurface(
    _ label: ImText, id: UInt64, interaction: Interaction, style: Style, height: Float, units: float2, takesWheel: Bool,
    content: (Canvas) -> Void
  ) {
    var outer = Self.flexible(style)
    outer.spec.y.mode = .fixed
    outer.spec.y.value = height
    outer.flags.insert(.clips)
    self.open(.zstack, outer, align: float2(0, 0))

    let slot = self.canvasRanges.slot(for: id, frame: self.frame)
    let last = self.canvasRanges.values[slot]
    let first = Int32(self.nodes.canvasRows.count)
    let payload = self.nodes.canvases.append(CanvasPayload(first: first, count: 0, units: units, mode: .stretch))
    var s = Self.flexible(Style())
    s.flags.insert(.clips)
    if takesWheel { s.flags.insert(.takesWheel) }
    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? label : style.help, role: .image))
    self.append(.canvas, s, id: id, flags: .interactive, payload: payload, interact: interaction.slot, meta: meta)
    content(Canvas(
      ui: self, payload: payload, lastFirst: last.x, lastCount: last.y,
      hovering: interaction.hovered, clicking: interaction.pressed
    ))
    self.canvasRanges.values[slot] = SIMD2<Int32>(first, self.nodes.canvases[payload].count)
    self.close()
  }

  /// One label inside a box: `name`, and `detail` after it in the secondary colour when there is
  /// one, clipped to the box.
  @inline(__always)
  func profilingLabel(_ name: ImText, detail: ImText, x: Float, y: Float, width: Float) {
    let style = Style.frame(width: width, height: ProfilingMetrics.rowHeight, alignment: .leading).offset(x: x, y: y).clipped()
    if detail.isEmpty {
      self.text(name, role: .footnote, color: .label, lineLimit: 1, style)
    } else {
      self.hstack(style.spacing(6)) {
        self.text(name, role: .footnote, color: .label, lineLimit: 1)
        self.text(detail, role: .footnote, color: .secondaryLabel, lineLimit: 1)
      }
    }
  }

  /// A box of a track or a flame graph: filled at 30 % (46 % hovered) in its hue, outlined in the
  /// accent when selected.
  @inline(__always)
  func profilingBox(_ c: Canvas, x: Float, y: Float, width: Float, hue: ThemeHue, hovered: Bool, selected: Bool) {
    let radius = self.theme.radii.xs
    let alpha = hovered ? ProfilingMetrics.hoverOpacity : ProfilingMetrics.fillOpacity
    c.rect(origin: float2(x, y), size: float2(width, ProfilingMetrics.rowHeight), cornerRadius: radius).fill(.hue(hue, alpha: alpha))
    if selected {
      let half = ProfilingMetrics.outline * 0.5
      c.rect(
        origin: float2(x + half, y + half), size: float2(max(width - ProfilingMetrics.outline, 0), ProfilingMetrics.rowHeight - ProfilingMetrics.outline),
        cornerRadius: max(radius - half, 0)
      ).stroke(.accent, lineWidth: ProfilingMetrics.outline)
    }
  }

  // MARK: Frame strip

  /// A bar per frame, stacked bottom-up by phase: the profiler's frame-time strip. `phases` is
  /// frame-major, `phases[f * phaseCount + p]` milliseconds of phase `p` in frame `f`, drawn in
  /// `hues[p]`; `kinds[f]` says how frame `f` ended up (idle ones are faint, wakes a dashed
  /// outline). The bars shown start at frame `first`, 7 points apart right of a 40 point gutter
  /// that labels the 120 Hz and 60 Hz budgets (dashed rules, drawn as short segments); a frame
  /// over 60 Hz gets a dot above it. Hovering dims the other bars. A drag selects frames
  /// (`range` of the result), the wheel asks to scroll (`scroll`); the caller changes `first`.
  /// Height maps 0 to `maxMilliseconds`.
  ///
  ///     let r = ui.frameStrip("Frames", phases: p, phaseCount: 7, kinds: k, hues: hues, first: first, selected: sel)
  ///     if r.clicked >= 0 { sel = r.clicked }
  ///     first += r.scroll
  @discardableResult
  public func frameStrip(
    _ label: ImText, phases: [Float], phaseCount: Int, kinds: [FrameKind], hues: [ThemeHue], first: Int = 0, selected: Int = -1,
    range: Range<Int>? = nil, maxMilliseconds: Float = 20, height: Float = 64, _ style: Style = Style()
  ) -> FrameStripResult {
    typealias M = ProfilingMetrics
    let id = self.id(label)
    let state = self.interact(id)
    let rect = self.interactions.values[state.slot].rect
    let width = rect.z
    let h = style.spec.y.mode == .fixed ? style.spec.y.value : height
    if width <= 0 { self.wantsFrame = true }
    let local = self.pointer - float2(rect.x, rect.y)
    let frames = phaseCount > 0 ? min(kinds.count, phases.count / phaseCount) : 0
    let columns = width > M.gutter ? Int((width - M.gutter) / M.barPitch) : 0

    /// The frame of the column under local x, clamped to the frames there are: -1 with none.
    func frame(atX x: Float, clamped: Bool) -> Int {
      let c = Int(((x - M.gutter) / M.barPitch).rounded(.down))
      if !clamped, x < M.gutter || c >= columns { return -1 }
      let f = first + min(max(c, 0), max(columns - 1, 0))
      if clamped { return frames > 0 ? min(max(f, 0), frames - 1) : -1 }
      return f >= 0 && f < frames ? f : -1
    }

    var result = FrameStripResult()
    if state.hovered { result.hovered = frame(atX: local.x, clamped: false) }
    if state.clicked { result.clicked = frame(atX: local.x, clamped: false) }
    // A drag-selection: from where the button went down to where the pointer is.
    var dragRange: Range<Int>?
    if state.dragging || state.dragEnded {
      let a = frame(atX: self.interactions.values[state.slot].pressPoint.x - rect.x, clamped: true)
      let b = frame(atX: local.x, clamped: true)
      if a >= 0, b >= 0 {
        dragRange = min(a, b)..<(max(a, b) + 1)
        if state.dragEnded { result.range = dragRange }
      }
    }
    if state.hovered, self.input.scrollDelta != .zero {
      let d = self.input.scrollDelta
      let along = abs(d.x) >= abs(d.y) ? d.x : d.y
      // Content moving right shows earlier frames.
      let n = Int((-along / M.barPitch).rounded(.toNearestOrAwayFromZero))
      result.scroll = n != 0 ? n : (along > 0 ? -1 : 1)
    }

    let plotTop = M.dotRoom
    let plotHeight = max(h - plotTop, 1)
    let bottom = h
    let scale = plotHeight / max(maxMilliseconds, 0.001)
    let hoveredFrame = result.hovered
    self.profilingSurface(
      label, id: id, interaction: state, style: style, height: h, units: float2(max(width, 1), h), takesWheel: true
    ) { c in
      guard width > 0 else { return }
      // The selected range, and the drag in progress, behind the bars.
      for k in 0..<2 {
        guard let r = k == 0 ? range : dragRange, !r.isEmpty else { continue }
        let lo = max(r.lowerBound - first, 0), hi = min(r.upperBound - first, columns)
        guard hi > lo else { continue }
        c.rect(
          origin: float2(M.gutter + Float(lo) * M.barPitch - 1, 0), size: float2(Float(hi - lo) * M.barPitch, h)
        ).fill(.role(.accent, alpha: 0.12))
      }
      // The budgets: dashed rules, a label in the gutter.
      for k in 0..<2 {
        let ms = k == 0 ? M.budget120 : M.budget60
        let name: ImText = k == 0 ? "120 Hz" : "60 Hz"
        let y = (bottom - ms * scale).rounded() + 0.5
        guard y > plotTop - 1 else { continue }
        var x = M.gutter
        while x < width {
          c.line(from: float2(x, y), to: float2(min(x + M.dash, width), y), width: 1, color: .tertiaryLabel)
          x += M.dash * 2
        }
        self.text(
          name, role: .footnote, color: .tertiaryLabel, lineLimit: 1,
          Style.frame(width: M.gutter - 4, height: 12, alignment: .leading).offset(x: 0, y: y - 6)
        )
      }
      for col in 0..<columns {
        let f = first + col
        if f < 0 { continue }
        if f >= frames { break }
        let x = M.gutter + Float(col) * M.barPitch
        let kind = kinds[f]
        var total: Float = 0
        for p in 0..<phaseCount { total += phases[f * phaseCount + p] }
        let barHeight = min(total, maxMilliseconds) * scale
        let top = bottom - barHeight
        if kind == .wake {
          // A dashed outline: two dotted sides and a top.
          var y = top
          while y < bottom {
            let end = min(y + 2, bottom)
            c.line(from: float2(x + 0.5, y), to: float2(x + 0.5, end), width: 1, color: .tertiaryLabel)
            c.line(from: float2(x + M.barWidth - 0.5, y), to: float2(x + M.barWidth - 0.5, end), width: 1, color: .tertiaryLabel)
            y += 4
          }
          c.line(from: float2(x, top + 0.5), to: float2(x + M.barWidth, top + 0.5), width: 1, color: .tertiaryLabel)
        } else {
          var alpha: Float = kind == .idle ? 0.35 : 1
          if hoveredFrame >= 0, f != hoveredFrame { alpha *= 0.55 }
          var y = bottom
          for p in 0..<phaseCount {
            let ms = phases[f * phaseCount + p]
            let segment = min(ms * scale, y - top)
            guard segment > 0.25 else { continue }
            y -= segment
            c.rect(origin: float2(x, y), size: float2(M.barWidth, segment)).fill(.hue(hues[p], alpha: alpha))
          }
        }
        if total > M.budget60 {
          c.circle(center: float2(x + M.barWidth * 0.5, max(top - 3.5, 2)), radius: 2).fill(.destructive)
        }
        if f == selected {
          let o = M.outline
          c.rect(
            origin: float2(x - 1 - o * 0.5, max(top - 1, 0) - o * 0.5 + 0.5), size: float2(M.barWidth + 2 + o, bottom - max(top - 1, 0) + 1 + o),
            cornerRadius: 1
          ).stroke(.accent, lineWidth: o)
        }
      }
    }
    return result
  }

  // MARK: Timeline track

  /// One thread's zones on a time axis: the zones of `zones` overlapping `visibleStart` to
  /// `visibleEnd` (milliseconds) laid over the widget's width, a row of 18 points per depth, the
  /// rows 2 points apart, so it is as tall as its deepest visible zone needs. A box is filled in
  /// its zone's hue (stronger hovered), outlined in the accent when `selected`, named when wide
  /// enough, and has its duration after the name when wider still. The caller owns the visible
  /// range: it applies `pan` (a drag, or the wheel sideways) and `zoom` about `zoomAnchor`
  /// (Option and the wheel, or a pinch). Costs the zones in view and the depth, not all of them.
  ///
  ///     let r = ui.timelineTrack("Main", zones: zones, visibleStart: t0, visibleEnd: t1)
  ///     t0 += r.pan; t1 += r.pan
  @discardableResult
  public func timelineTrack(
    _ label: ImText, zones: TimelineZones, visibleStart: Double, visibleEnd: Double, selected: Int = -1, _ style: Style = Style()
  ) -> TimelineResult {
    typealias M = ProfilingMetrics
    let id = self.id(label)
    let state = self.interact(id)
    let rect = self.interactions.values[state.slot].rect
    let width = rect.z
    if width <= 0 { self.wantsFrame = true }
    let local = self.pointer - float2(rect.x, rect.y)
    let span = visibleEnd - visibleStart
    let pxPerMs = span > 0 ? Double(width) / span : 0
    let n = min(zones.start.count, zones.end.count, zones.depth.count, zones.hue.count, zones.name.count)

    // The zones in view: the first starting at or after the left edge, the roots' children back
    // to the root that spans it, and on to the first starting past the right edge.
    var lo = 0, hi = n
    while lo < hi {
      let mid = (lo + hi) >> 1
      if zones.start[mid] < visibleStart { lo = mid + 1 } else { hi = mid }
    }
    var from = lo
    var j = lo - 1
    while j >= 0 {
      if zones.end[j] > visibleStart { from = j }
      if zones.depth[j] == 0 { break }
      j -= 1
    }
    var top: UInt8 = 0
    var low = lo, high = n
    while low < high {
      let mid = (low + high) >> 1
      if zones.start[mid] < visibleEnd { low = mid + 1 } else { high = mid }
    }
    let to = low
    if pxPerMs > 0 {
      for i in from..<to where zones.end[i] > visibleStart && zones.depth[i] > top { top = zones.depth[i] }
    }
    let rows = Int(top) + 1
    let h = style.spec.y.mode == .fixed ? style.spec.y.value : Float(rows) * M.rowPitch - 2

    var result = TimelineResult()
    var hovered = -1
    if pxPerMs > 0, state.hovered || state.clicked {
      let row = Int((local.y / M.rowPitch).rounded(.down))
      if local.y >= 0, local.y - Float(row) * M.rowPitch < M.rowHeight, row >= 0, row <= Int(top) {
        for i in from..<to where Int(zones.depth[i]) == row && zones.end[i] > visibleStart {
          let x0 = Float((zones.start[i] - visibleStart) * pxPerMs), x1 = Float((zones.end[i] - visibleStart) * pxPerMs)
          if x1 - x0 < 1 { continue }
          if local.x >= max(x0, 0), local.x < min(x1, width) { hovered = i }
        }
      }
    }
    result.hovered = hovered
    if state.clicked { result.clicked = hovered }
    if state.doubleClicked { result.doubleClicked = hovered }
    if pxPerMs > 0 {
      let input = self.input
      if state.dragging { result.pan -= Double(input.mouseDelta.x) / pxPerMs }
      if state.hovered {
        let option = self.optionHeld
        if option, input.scrollDelta.y != 0 || input.magnification != 0 {
          result.zoom = exp(Double(input.scrollDelta.y) * 0.01 + Double(input.magnification))
          result.zoomAnchor = visibleStart + Double(local.x) / pxPerMs
        } else if !option, input.scrollDelta.x != 0 {
          result.pan -= Double(input.scrollDelta.x) / pxPerMs
        }
      }
    }

    self.profilingSurface(
      label, id: id, interaction: state, style: style, height: h, units: float2(max(width, 1), h), takesWheel: true
    ) { c in
      guard pxPerMs > 0, width > 0 else { return }
      for i in from..<to {
        let end = zones.end[i]
        guard end > visibleStart else { continue }
        let x0 = Float((zones.start[i] - visibleStart) * pxPerMs), x1 = Float((end - visibleStart) * pxPerMs)
        if x1 - x0 < 1 { continue }
        let cx0 = max(x0, 0), cx1 = min(x1, width)
        let y = Float(zones.depth[i]) * M.rowPitch
        self.profilingBox(c, x: cx0, y: y, width: cx1 - cx0, hue: zones.hue[i], hovered: i == hovered, selected: i == selected)
        let boxWidth = cx1 - cx0
        guard boxWidth > M.nameWidth else { continue }
        let nameIndex = Int(zones.name[i])
        guard nameIndex >= 0, nameIndex < zones.names.count else { continue }
        let detail: ImText = boxWidth > M.detailWidth ? "\(end - zones.start[i], precision: 2) ms" : .empty
        self.profilingLabel(ImText(zones.names[nameIndex]), detail: detail, x: cx0 + M.boxPadding, y: y, width: boxWidth - M.boxPadding * 2)
      }
    }
    return result
  }

  // MARK: Flame graph

  /// An icicle of aggregated zones: a box per node, `depth` rows down from the top, spanning
  /// `x0` to `x1` of the width, drawn and labelled as the track's boxes are (the `detail` text,
  /// a duration, after the name in a wide one). As tall as its deepest node needs. Costs the
  /// nodes, every frame.
  @discardableResult
  public func flameGraph(_ label: ImText, nodes: FlameNodes, selected: Int = -1, _ style: Style = Style()) -> FlameResult {
    typealias M = ProfilingMetrics
    let id = self.id(label)
    let state = self.interact(id)
    let rect = self.interactions.values[state.slot].rect
    let width = rect.z
    if width <= 0 { self.wantsFrame = true }
    let local = self.pointer - float2(rect.x, rect.y)
    let n = min(nodes.depth.count, nodes.x0.count, nodes.x1.count, nodes.hue.count, nodes.name.count, nodes.detail.count)
    var top: UInt8 = 0
    for i in 0..<n where nodes.depth[i] > top { top = nodes.depth[i] }
    let h = style.spec.y.mode == .fixed ? style.spec.y.value : Float(Int(top) + 1) * M.rowPitch - 2

    var hovered = -1
    if width > 0, state.hovered || state.clicked {
      let row = Int((local.y / M.rowPitch).rounded(.down))
      if local.y >= 0, local.y - Float(row) * M.rowPitch < M.rowHeight, row >= 0 {
        for i in 0..<n where Int(nodes.depth[i]) == row {
          let x0 = nodes.x0[i] * width, x1 = nodes.x1[i] * width
          if x1 - x0 < 1 { continue }
          if local.x >= x0, local.x < x1 { hovered = i }
        }
      }
    }
    var result = FlameResult(hovered: hovered)
    if state.clicked { result.clicked = hovered }
    if state.doubleClicked { result.doubleClicked = hovered }

    self.profilingSurface(
      label, id: id, interaction: state, style: style, height: h, units: float2(max(width, 1), h), takesWheel: false
    ) { c in
      guard width > 0 else { return }
      for i in 0..<n {
        let x0 = nodes.x0[i] * width, x1 = nodes.x1[i] * width
        let boxWidth = x1 - x0
        if boxWidth < 1 { continue }
        let y = Float(nodes.depth[i]) * M.rowPitch
        self.profilingBox(c, x: x0, y: y, width: boxWidth, hue: nodes.hue[i], hovered: i == hovered, selected: i == selected)
        guard boxWidth > M.nameWidth else { continue }
        let nameIndex = Int(nodes.name[i])
        guard nameIndex >= 0, nameIndex < nodes.names.count else { continue }
        var detail = ImText.empty
        let d = Int(nodes.detail[i])
        if boxWidth > M.detailWidth, d >= 0, d < nodes.names.count { detail = ImText(nodes.names[d]) }
        self.profilingLabel(ImText(nodes.names[nameIndex]), detail: detail, x: x0 + M.boxPadding, y: y, width: boxWidth - M.boxPadding * 2)
      }
    }
    return result
  }
}
