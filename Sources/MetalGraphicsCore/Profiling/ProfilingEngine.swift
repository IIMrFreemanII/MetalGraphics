import Foundation
import simd

/// One profiling widget's model and drawing, shared by both UIs, as `ChartEngine` is for charts:
/// the retained `FrameStrip`, `TimelineTrack` and `FlameGraph` and the immediate `ui.frameStrip`,
/// `ui.timelineTrack` and `ui.flameGraph` each own one, hand it their data, size and pointer, and
/// draw it into `Graphics2D`. So they look and behave the same, to the pixel.
///
/// This base holds what the three share: the size, the hovered item, a revision that moves when
/// anything drawn changes (a UI skips redrawing while it holds still), the label text and the
/// clip. The kinds are `FrameStripEngine`, `TimelineTrackEngine` and `FlameGraphEngine`. They keep
/// no pointer state of their own: a UI reads the pointer, asks the engine what is under it
/// (`frame(atX:)`, `zone(at:)`, `node(at:)`), and tells it what to show (`setHovered`).
///
/// Work follows change. Handing one data equal to the last does nothing (arrays that share their
/// storage compare in O(1)); the boxes and their labels are made when the data or the width
/// change; drawing replays them. A steady frame allocates nothing.
public class ProfilingEngine {
  /// Moves whenever something drawn changes.
  public internal(set) var revision: UInt64 = 0
  public private(set) var size = float2.zero
  /// The item under the pointer, or -1; set by the UI.
  public private(set) var hovered = -1

  /// The type labels are set in (the same in light and dark).
  public var labelFont: TextFont = ThemeTypography.standard.footnote {
    didSet { self.labelCache.removeAll(keepingCapacity: true); self.fontChanged() }
  }
  private var labelCache: [String: TextLayout] = [:]

  public init() {}

  /// Sets the size it is drawn at; true if it changed.
  @discardableResult
  public func layout(size: float2) -> Bool {
    let size = simd_max(size, .zero)
    guard size != self.size else { return false }
    self.size = size
    self.revision &+= 1
    self.sizeChanged()
    return true
  }

  /// Marks the item under the pointer (-1 for none); true if it changed.
  @discardableResult
  public func setHovered(_ index: Int) -> Bool {
    guard index != self.hovered else { return false }
    self.hovered = index
    self.revision &+= 1
    return true
  }

  /// Draws it with its top left at `origin` (window centered, y down, as `Graphics2D` draws),
  /// faded by `opacity` and magnified by `scale` about that corner.
  public func draw(_ g: Graphics2D, origin: float2, opacity: Float = 1, scale: Float = 1) {}

  func sizeChanged() {}
  func fontChanged() {}

  // MARK: Text

  func label(_ text: String) -> TextLayout {
    if let cached = self.labelCache[text] { return cached }
    if self.labelCache.count > 512 { self.labelCache.removeAll(keepingCapacity: true) }
    let layout = layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: self.labelFont))], paragraph: TextParagraph(),
      maxSize: nil, keepsFirstLine: true
    )
    self.labelCache[text] = layout
    return layout
  }

  // MARK: Drawing helpers

  /// Clips what is drawn next to `origin` and `size` (points, scaled by `scale`) within the clip
  /// already set, and returns the clip to put back with `g.setClip(_:)`.
  @inline(__always)
  func clip(_ g: Graphics2D, origin: float2, size: float2, scale: Float) -> Int32 {
    let outer = g.currentClipIndex
    let lo = origin + g.size * 0.5
    let hi = lo + size * scale
    if let b = g.currentClipBounds {
      let low = simd_max(lo, float2(b.x, b.y))
      g.setClip(min: low, max: simd_max(simd_min(hi, float2(b.z, b.w)), low))
    } else {
      g.setClip(min: lo, max: hi)
    }
    return outer
  }

  @inline(__always)
  func fade(_ color: float4, _ opacity: Float) -> float4 {
    var c = color
    c.w *= opacity
    return c
  }
}

// MARK: - Boxes

/// The boxes of a timeline track or a flame graph: a rounded box per zone in its hue, its name
/// and duration inside when wide enough. Made when the data or the width change, then replayed.
struct ProfilingBoxes {
  struct Box {
    /// Top left, points from the widget's top left, and the width.
    var x: Float
    var y: Float
    var width: Float
    var hue: ThemeHue
    /// The zone or node it is, an index into the data.
    var item: Int32
    /// Indices into `texts` of its name and its duration, or -1.
    var name: Int32
    var detail: Int32
  }

  var boxes: [Box] = []
  var texts: [TextLayout] = []

  mutating func removeAll() {
    self.boxes.removeAll(keepingCapacity: true)
    self.texts.removeAll(keepingCapacity: true)
  }

  @inline(__always)
  mutating func text(_ layout: TextLayout) -> Int32 {
    self.texts.append(layout)
    return Int32(self.texts.count - 1)
  }

  func draw(
    _ g: Graphics2D, engine: ProfilingEngine, origin: float2, opacity: Float, scale k: Float, hovered: Int, selected: Int
  ) {
    typealias M = ProfilingMetrics
    let radius = g.theme.radii.xs * k
    let height = M.rowHeight * k
    let label = float4.label, secondary = float4.secondaryLabel
    for box in self.boxes {
      let position = origin + float2(box.x, box.y) * k
      let alpha = (Int(box.item) == hovered ? M.hoverOpacity : M.fillOpacity) * opacity
      g.draw(roundedRect: position, size: float2(box.width * k, height), radii: float4(repeating: radius), color: .hue(box.hue, alpha: alpha))
      if Int(box.item) == selected {
        g.draw(
          roundedRect: position, size: float2(box.width * k, height), radii: float4(repeating: radius),
          color: engine.fade(.accent, opacity), strokeWidth: M.outline * k
        )
      }
      guard box.name >= 0 else { continue }
      let name = self.texts[Int(box.name)]
      let detail: TextLayout? = box.detail >= 0 ? self.texts[Int(box.detail)] : nil
      let room = (box.width - M.boxPadding * 2)
      let wanted = name.size.x + (detail.map { M.labelGap + $0.size.x } ?? 0)
      // Only text that overflows its box needs the clip.
      var outer: Int32 = 0
      let clips = wanted > room
      if clips {
        outer = engine.clip(
          g, origin: position + float2(M.boxPadding * k, 0), size: float2(max(room, 0), M.rowHeight), scale: k)
      }
      let x = position.x + M.boxPadding * k
      g.draw(
        textLayout: name, at: float2(x, position.y + (height - name.size.y * k) * 0.5), color: engine.fade(label, opacity), scale: k)
      if let detail {
        g.draw(
          textLayout: detail, at: float2(x + (name.size.x + M.labelGap) * k, position.y + (height - detail.size.y * k) * 0.5),
          color: engine.fade(secondary, opacity), scale: k)
      }
      if clips { g.setClip(outer) }
    }
  }
}

// MARK: - Frame strip

/// A bar per frame, stacked bottom-up by phase, with budget rules and over-budget dots: see
/// `ui.frameStrip` and the retained `FrameStrip`.
public final class FrameStripEngine: ProfilingEngine {
  public private(set) var phases: [Float] = []
  public private(set) var phaseCount = 0
  public private(set) var kinds: [FrameKind] = []
  public private(set) var hues: [ThemeHue] = []
  /// The frame the first bar shows.
  public private(set) var first = 0
  public private(set) var selected = -1
  public private(set) var range: Range<Int>?
  /// What a full-height bar means, in milliseconds.
  public private(set) var maxMilliseconds: Float = 20
  /// The drag in progress, which the UI sets.
  public private(set) var dragRange: Range<Int>?

  public override init() { super.init() }

  /// The frames there are: as many as both `phases` and `kinds` have.
  public private(set) var frameCount = 0
  /// How many bars fit.
  public private(set) var columns = 0

  /// Hands it the frames and how to show them; true if anything changed.
  @discardableResult
  public func update(
    phases: [Float], phaseCount: Int, kinds: [FrameKind], hues: [ThemeHue], first: Int = 0, selected: Int = -1,
    range: Range<Int>? = nil, maxMilliseconds: Float = 20
  ) -> Bool {
    var changed = false
    if phaseCount != self.phaseCount { self.phaseCount = phaseCount; changed = true }
    if phases != self.phases { self.phases = phases; changed = true }
    if kinds != self.kinds { self.kinds = kinds; changed = true }
    if hues != self.hues { self.hues = hues; changed = true }
    if first != self.first { self.first = first; changed = true }
    if selected != self.selected { self.selected = selected; changed = true }
    if range != self.range { self.range = range; changed = true }
    if maxMilliseconds != self.maxMilliseconds { self.maxMilliseconds = maxMilliseconds; changed = true }
    if changed {
      self.frameCount = self.phaseCount > 0 ? min(self.kinds.count, self.phases.count / self.phaseCount) : 0
      self.revision &+= 1
    }
    return changed
  }

  /// Shows the drag in progress.
  @discardableResult
  public func setDragRange(_ range: Range<Int>?) -> Bool {
    guard range != self.dragRange else { return false }
    self.dragRange = range
    self.revision &+= 1
    return true
  }

  override func sizeChanged() {
    self.columns = self.size.x > ProfilingMetrics.gutter ? Int((self.size.x - ProfilingMetrics.gutter) / ProfilingMetrics.barPitch) : 0
  }

  /// The frame of the column at local `x`, points from the left: -1 outside the bars, or with
  /// `clamped` the nearest frame there is (-1 with none).
  public func frame(atX x: Float, clamped: Bool) -> Int {
    typealias M = ProfilingMetrics
    let c = Int(((x - M.gutter) / M.barPitch).rounded(.down))
    if !clamped, x < M.gutter || c >= self.columns { return -1 }
    let f = self.first + min(max(c, 0), max(self.columns - 1, 0))
    if clamped { return self.frameCount > 0 ? min(max(f, 0), self.frameCount - 1) : -1 }
    return f >= 0 && f < self.frameCount ? f : -1
  }

  /// The frames from where the button went down (`pressX`) to `x`, local, or nil with none.
  public func dragRange(pressX: Float, x: Float) -> Range<Int>? {
    let a = self.frame(atX: pressX, clamped: true), b = self.frame(atX: x, clamped: true)
    guard a >= 0, b >= 0 else { return nil }
    return min(a, b)..<(max(a, b) + 1)
  }

  /// Whole frames a wheel or trackpad `delta` asks to move the strip by; positive is later.
  public static func scrollFrames(_ delta: float2) -> Int {
    let along = abs(delta.x) >= abs(delta.y) ? delta.x : delta.y
    // Content moving right shows earlier frames.
    let n = Int((-along / ProfilingMetrics.barPitch).rounded(.toNearestOrAwayFromZero))
    return n != 0 ? n : (along > 0 ? -1 : 1)
  }

  public override func draw(_ g: Graphics2D, origin: float2, opacity: Float = 1, scale k: Float = 1) {
    typealias M = ProfilingMetrics
    guard opacity > 0, self.size.x > 0, self.size.y > 0 else { return }
    let width = self.size.x, h = self.size.y
    let outer = self.clip(g, origin: origin, size: self.size, scale: k)
    defer { g.setClip(outer) }
    let plotTop = M.dotRoom
    let plotHeight = max(h - plotTop, 1)
    let bottom = h
    let scale = plotHeight / max(self.maxMilliseconds, 0.001)
    let hoveredFrame = self.hovered
    let columns = self.columns, first = self.first, phaseCount = self.phaseCount

    // The selected range, and the drag in progress, behind the bars.
    for j in 0..<2 {
      guard let r = j == 0 ? self.range : self.dragRange, !r.isEmpty else { continue }
      let lo = max(r.lowerBound - first, 0), hi = min(r.upperBound - first, columns)
      guard hi > lo else { continue }
      g.draw(
        roundedRect: origin + float2(M.gutter + Float(lo) * M.barPitch - 1, 0) * k, size: float2(Float(hi - lo) * M.barPitch, h) * k,
        radii: .zero, color: self.fade(.role(.accent, alpha: 0.12), opacity))
    }
    // The budgets: dashed rules, a label in the gutter.
    let tertiary = self.fade(.tertiaryLabel, opacity)
    for j in 0..<2 {
      let ms = j == 0 ? M.budget120 : M.budget60
      let y = (bottom - ms * scale).rounded() + 0.5
      guard y > plotTop - 1 else { continue }
      var x = M.gutter
      while x < width {
        g.draw(stroke: origin + float2(x, y) * k, to: origin + float2(min(x + M.dash, width), y) * k, width: k, color: tertiary)
        x += M.dash * 2
      }
      let text = self.label(j == 0 ? "120 Hz" : "60 Hz")
      g.draw(textLayout: text, at: origin + float2(0, y - text.size.y * 0.5) * k, color: tertiary, scale: k)
    }
    let destructive = self.fade(.destructive, opacity)
    for col in 0..<columns {
      let f = first + col
      if f < 0 { continue }
      if f >= self.frameCount { break }
      let x = M.gutter + Float(col) * M.barPitch
      let kind = self.kinds[f]
      var total: Float = 0
      for p in 0..<phaseCount { total += self.phases[f * phaseCount + p] }
      let barHeight = min(total, self.maxMilliseconds) * scale
      let top = bottom - barHeight
      if kind == .wake {
        // A dashed outline: two dotted sides and a top.
        var y = top
        while y < bottom {
          let end = min(y + 2, bottom)
          g.draw(stroke: origin + float2(x + 0.5, y) * k, to: origin + float2(x + 0.5, end) * k, width: k, color: tertiary)
          g.draw(stroke: origin + float2(x + M.barWidth - 0.5, y) * k, to: origin + float2(x + M.barWidth - 0.5, end) * k, width: k, color: tertiary)
          y += 4
        }
        g.draw(stroke: origin + float2(x, top + 0.5) * k, to: origin + float2(x + M.barWidth, top + 0.5) * k, width: k, color: tertiary)
      } else {
        var alpha: Float = kind == .idle ? 0.35 : 1
        if hoveredFrame >= 0, f != hoveredFrame { alpha *= 0.55 }
        var y = bottom
        for p in 0..<phaseCount {
          let ms = self.phases[f * phaseCount + p]
          let segment = min(ms * scale, y - top)
          guard segment > 0.25 else { continue }
          y -= segment
          g.draw(
            roundedRect: origin + float2(x, y) * k, size: float2(M.barWidth, segment) * k, radii: .zero,
            color: .hue(self.hues[p], alpha: alpha * opacity))
        }
      }
      if total > M.budget60 {
        g.draw(
          roundedRect: origin + float2(x + M.barWidth * 0.5 - 2, max(top - 3.5, 2) - 2) * k, size: float2(4, 4) * k,
          radii: float4(repeating: 2 * k), color: destructive)
      }
      if f == self.selected {
        let o = M.outline
        let y0 = max(top - 1, 0)
        g.draw(
          roundedRect: origin + float2(x - 1 - o * 0.5, y0 - o * 0.5 + 0.5) * k,
          size: float2(M.barWidth + 2 + o, bottom - y0 + 1 + o) * k, radii: float4(repeating: k),
          color: self.fade(.accent, opacity), strokeWidth: o * k)
      }
    }
  }
}

// MARK: - Timeline track

/// One thread's zones on a time axis: see `ui.timelineTrack` and the retained `TimelineTrack`.
public final class TimelineTrackEngine: ProfilingEngine {
  public private(set) var zones = TimelineZones()
  public private(set) var visibleStart = 0.0
  public private(set) var visibleEnd = 1.0
  public private(set) var selected = -1
  /// The rows the zones in view need, at least 1.
  public private(set) var rows = 1

  /// The zones in view are `from..<to`, and `count` the zones that can be drawn at all.
  private var from = 0
  private var to = 0
  private var count = 0
  private var pxPerMs = 0.0
  private var boxes = ProfilingBoxes()
  private var dirty = true

  public override init() { super.init() }

  /// The height its zones need: a row of 18 points per depth, the rows 2 apart.
  public var contentHeight: Float { Float(self.rows) * ProfilingMetrics.rowPitch - 2 }

  /// Hands it the zones and the time range to show; true if anything changed.
  @discardableResult
  public func update(zones: TimelineZones, visibleStart: Double, visibleEnd: Double, selected: Int = -1) -> Bool {
    var changed = false
    var rebuild = false
    if zones != self.zones { self.zones = zones; rebuild = true }
    if visibleStart != self.visibleStart { self.visibleStart = visibleStart; rebuild = true }
    if visibleEnd != self.visibleEnd { self.visibleEnd = visibleEnd; rebuild = true }
    if selected != self.selected { self.selected = selected; changed = true }
    if rebuild { self.findVisible(); self.dirty = true }
    if changed || rebuild { self.revision &+= 1 }
    return changed || rebuild
  }

  override func sizeChanged() {
    self.pxPerMs = self.span > 0 ? Double(self.size.x) / self.span : 0
    self.dirty = true
  }

  override func fontChanged() { self.dirty = true }

  private var span: Double { self.visibleEnd - self.visibleStart }

  /// The zones in view: the first starting at or after the left edge, back through the roots'
  /// children to the root that spans it, and on to the first starting past the right edge.
  private func findVisible() {
    let z = self.zones
    let n = min(z.start.count, z.end.count, z.depth.count, z.hue.count, z.name.count)
    self.count = n
    var lo = 0, hi = n
    while lo < hi {
      let mid = (lo + hi) >> 1
      if z.start[mid] < self.visibleStart { lo = mid + 1 } else { hi = mid }
    }
    var from = lo
    var j = lo - 1
    while j >= 0 {
      if z.end[j] > self.visibleStart { from = j }
      if z.depth[j] == 0 { break }
      j -= 1
    }
    var low = lo, high = n
    while low < high {
      let mid = (low + high) >> 1
      if z.start[mid] < self.visibleEnd { low = mid + 1 } else { high = mid }
    }
    self.from = from
    self.to = low
    self.pxPerMs = self.span > 0 ? Double(self.size.x) / self.span : 0
    var top: UInt8 = 0
    if self.span > 0 {
      for i in from..<low where z.end[i] > self.visibleStart && z.depth[i] > top { top = z.depth[i] }
    }
    self.rows = Int(top) + 1
  }

  /// The zone under local `point` (points from the top left), or -1.
  public func zone(at point: float2) -> Int {
    typealias M = ProfilingMetrics
    guard self.pxPerMs > 0, self.size.x > 0 else { return -1 }
    let row = Int((point.y / M.rowPitch).rounded(.down))
    guard point.y >= 0, point.y - Float(row) * M.rowPitch < M.rowHeight, row >= 0, row < self.rows else { return -1 }
    var hit = -1
    let z = self.zones, width = self.size.x
    for i in self.from..<self.to where Int(z.depth[i]) == row && z.end[i] > self.visibleStart {
      let x0 = Float((z.start[i] - self.visibleStart) * self.pxPerMs), x1 = Float((z.end[i] - self.visibleStart) * self.pxPerMs)
      if x1 - x0 < 1 { continue }
      if point.x >= max(x0, 0), point.x < min(x1, width) { hit = i }
    }
    return hit
  }

  /// The time at local `x`, milliseconds.
  public func time(atX x: Float) -> Double {
    self.pxPerMs > 0 ? self.visibleStart + Double(x) / self.pxPerMs : self.visibleStart
  }

  /// The milliseconds the visible range moves by when the content moves `dx` points right (a
  /// drag, or the wheel sideways): the range goes the other way.
  public func pan(forDeltaX dx: Float) -> Double {
    self.pxPerMs > 0 ? -Double(dx) / self.pxPerMs : 0
  }

  /// The factor Option and the wheel (`scrollY`), or a pinch (`magnification`), zoom by; 1 is none.
  public static func zoomFactor(scrollY: Float, magnification: Float) -> Double {
    exp(Double(scrollY) * 0.01 + Double(magnification))
  }

  /// How many boxes it draws: the zones in view wide enough to see.
  public var boxCount: Int {
    if self.dirty { self.rebuild() }
    return self.boxes.boxes.count
  }

  /// Whether a pan or zoom can happen: the width is known and the range is not empty.
  public var isScrollable: Bool { self.pxPerMs > 0 }

  private func rebuild() {
    typealias M = ProfilingMetrics
    self.dirty = false
    self.boxes.removeAll()
    guard self.pxPerMs > 0, self.size.x > 0 else { return }
    let z = self.zones, width = self.size.x
    for i in self.from..<self.to {
      let end = z.end[i]
      guard end > self.visibleStart else { continue }
      let x0 = Float((z.start[i] - self.visibleStart) * self.pxPerMs), x1 = Float((end - self.visibleStart) * self.pxPerMs)
      if x1 - x0 < 1 { continue }
      let cx0 = max(x0, 0), cx1 = min(x1, width)
      let boxWidth = cx1 - cx0
      var name: Int32 = -1, detail: Int32 = -1
      let nameIndex = Int(z.name[i])
      if boxWidth > M.nameWidth, nameIndex >= 0, nameIndex < z.names.count {
        name = self.boxes.text(self.label(z.names[nameIndex]))
        if boxWidth > M.detailWidth {
          detail = self.boxes.text(self.label(String(format: "%.2f ms", locale: Locale(identifier: "en_US_POSIX"), end - z.start[i])))
        }
      }
      self.boxes.boxes.append(ProfilingBoxes.Box(
        x: cx0, y: Float(z.depth[i]) * M.rowPitch, width: boxWidth, hue: z.hue[i], item: Int32(i), name: name, detail: detail))
    }
  }

  public override func draw(_ g: Graphics2D, origin: float2, opacity: Float = 1, scale: Float = 1) {
    guard opacity > 0, self.size.x > 0, self.size.y > 0 else { return }
    if self.dirty { self.rebuild() }
    let outer = self.clip(g, origin: origin, size: self.size, scale: scale)
    self.boxes.draw(g, engine: self, origin: origin, opacity: opacity, scale: scale, hovered: self.hovered, selected: self.selected)
    g.setClip(outer)
  }
}

// MARK: - Flame graph

/// An icicle of aggregated zones: see `ui.flameGraph` and the retained `FlameGraph`.
public final class FlameGraphEngine: ProfilingEngine {
  public private(set) var nodes = FlameNodes()
  public private(set) var selected = -1
  /// The rows the nodes need, at least 1.
  public private(set) var rows = 1

  private var count = 0
  private var boxes = ProfilingBoxes()
  private var dirty = true

  public override init() { super.init() }

  /// The height its nodes need: a row of 18 points per depth, the rows 2 apart.
  public var contentHeight: Float { Float(self.rows) * ProfilingMetrics.rowPitch - 2 }

  /// Hands it the nodes; true if anything changed.
  @discardableResult
  public func update(nodes: FlameNodes, selected: Int = -1) -> Bool {
    var changed = false
    if nodes != self.nodes {
      self.nodes = nodes
      let n = min(nodes.depth.count, nodes.x0.count, nodes.x1.count, nodes.hue.count, nodes.name.count, nodes.detail.count)
      self.count = n
      var top: UInt8 = 0
      for i in 0..<n where nodes.depth[i] > top { top = nodes.depth[i] }
      self.rows = Int(top) + 1
      self.dirty = true
      changed = true
    }
    if selected != self.selected { self.selected = selected; changed = true }
    if changed { self.revision &+= 1 }
    return changed
  }

  override func sizeChanged() { self.dirty = true }
  override func fontChanged() { self.dirty = true }

  /// How many boxes it draws: the nodes wide enough to see.
  public var boxCount: Int {
    if self.dirty { self.rebuild() }
    return self.boxes.boxes.count
  }

  /// The node under local `point` (points from the top left), or -1.
  public func node(at point: float2) -> Int {
    typealias M = ProfilingMetrics
    guard self.size.x > 0 else { return -1 }
    let row = Int((point.y / M.rowPitch).rounded(.down))
    guard point.y >= 0, point.y - Float(row) * M.rowPitch < M.rowHeight, row >= 0 else { return -1 }
    var hit = -1
    let n = self.nodes, width = self.size.x
    for i in 0..<self.count where Int(n.depth[i]) == row {
      let x0 = n.x0[i] * width, x1 = n.x1[i] * width
      if x1 - x0 < 1 { continue }
      if point.x >= x0, point.x < x1 { hit = i }
    }
    return hit
  }

  private func rebuild() {
    typealias M = ProfilingMetrics
    self.dirty = false
    self.boxes.removeAll()
    guard self.size.x > 0 else { return }
    let n = self.nodes, width = self.size.x
    for i in 0..<self.count {
      let x0 = n.x0[i] * width, x1 = n.x1[i] * width
      let boxWidth = x1 - x0
      if boxWidth < 1 { continue }
      var name: Int32 = -1, detail: Int32 = -1
      let nameIndex = Int(n.name[i])
      if boxWidth > M.nameWidth, nameIndex >= 0, nameIndex < n.names.count {
        name = self.boxes.text(self.label(n.names[nameIndex]))
        let d = Int(n.detail[i])
        if boxWidth > M.detailWidth, d >= 0, d < n.names.count { detail = self.boxes.text(self.label(n.names[d])) }
      }
      self.boxes.boxes.append(ProfilingBoxes.Box(
        x: x0, y: Float(n.depth[i]) * M.rowPitch, width: boxWidth, hue: n.hue[i], item: Int32(i), name: name, detail: detail))
    }
  }

  public override func draw(_ g: Graphics2D, origin: float2, opacity: Float = 1, scale: Float = 1) {
    guard opacity > 0, self.size.x > 0, self.size.y > 0 else { return }
    if self.dirty { self.rebuild() }
    let outer = self.clip(g, origin: origin, size: self.size, scale: scale)
    self.boxes.draw(g, engine: self, origin: origin, opacity: opacity, scale: scale, hovered: self.hovered, selected: self.selected)
    g.setClip(outer)
  }
}
