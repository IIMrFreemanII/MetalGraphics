import Foundation
import simd

/// The sizes a chart is drawn with: the Charts board's.
public enum ChartMetrics {
  /// Space round the plot, past its labels.
  public static let plotPadding: Float = 8
  /// Between a tick label and the plot.
  public static let labelGap: Float = 6
  public static let gridWidth: Float = 1
  public static let crosshairWidth: Float = 1
  public static let barCornerRadius: Float = 3
  public static let sectorGap: Float = 1.5
  public static let donutInnerRadius: Float = 0.6
  public static let tooltipRadius: Float = 6
  public static let tooltipPadding = float2(8, 6)
  public static let tooltipSwatch: Float = 8
  public static let hoverDot: Float = 3.5
  /// A tooltip's distance from the point it describes.
  public static let tooltipOffset: Float = 12
  /// Past this many points in view, a scatter is drawn as a density grid of these cells.
  public static let densityThreshold = 5000
  public static let densityCell: Float = 4
  /// How near (points) a scatter's point must be to be hovered.
  public static let pointHitRadius: Float = 12
}

/// One chart's model and drawing, shared by both UIs: the retained `Chart` element and the
/// immediate `ui.chart` each own one, hand it their marks, size, pointer and clock, and draw it
/// into `Graphics2D`. So a chart looks and behaves the same in both, to the pixel.
///
/// Work follows change. Handing it marks equal to the last, over data whose versions have not
/// moved, does nothing; a hover rebuilds only the overlay; a live series appended to decimates
/// only what is new; drawing replays the primitives it keeps. A steady frame allocates nothing.
public final class ChartEngine {
  // MARK: Content

  enum Source {
    case series(ChartSeriesStore)
    case matrix(ChartMatrix)

    var object: AnyObject {
      switch self {
      case .series(let s): s
      case .matrix(let m): m
      }
    }

    var version: UInt64 {
      switch self {
      case .series(let s): s.version
      case .matrix(let m): m.version
      }
    }
  }

  public private(set) var marks: [ChartMark] = []
  public private(set) var config = ChartConfig()
  private(set) var sources: [Source] = []
  private var nextMarks: [ChartMark] = []
  private var nextSources: [Source] = []
  private var seenVersions: [UInt64] = []
  private var seenResets: [UInt64] = []

  /// Numbers and dates, in the user's locale unless set.
  public let formatter = ChartFormatter()
  /// The type tick labels and the tooltip are set in (the same in light and dark).
  public var labelFont: TextFont = ThemeTypography.standard.footnote
  public var tooltipFont: TextFont = ThemeTypography.standard.subheadline

  // MARK: State

  public private(set) var size = float2.zero
  /// The plot's rect within the chart, in points from its top left: x, y, width, height.
  public private(set) var plotRect = float4.zero
  public private(set) var xScale = ChartScale(type: .linear, lower: 0, upper: 1, rangeLower: 0, rangeUpper: 1)
  public private(set) var yScale = ChartScale(type: .linear, lower: 0, upper: 1, rangeLower: 1, rangeUpper: 0)
  /// The x domain a zoom or pan set; nil follows the config.
  public private(set) var zoomDomain: (lower: Double, upper: Double)?
  public private(set) var hover: ChartHover?
  /// The selected x range, in data units.
  public private(set) var brush: (lower: Double, upper: Double)?
  /// Series hidden from the legend, by series index.
  public private(set) var hiddenSeries: Set<Int32> = []
  /// Whether the chart has keyboard focus, which draws its ring.
  public var isFocused = false

  private var dirty = true
  private var overlayDirty = true
  private var hasDrawn = false
  /// The domain the data gives, before a zoom: what a zoom is kept within.
  private var dataXDomain = (lower: 0.0, upper: 1.0)
  private var brushAnchor: Double?
  private var panAnchor: (point: Float, domain: (lower: Double, upper: Double))?
  private var horizontal = false
  private var bandX = false
  private var bandY = false
  private var pieOnly = false

  // Primitives, in chart coordinates (points from its top left).
  private var chrome: [ChartPrim] = []
  /// Over the marks: rules, their labels, a pie's shares.
  private var foreground: [ChartPrim] = []
  private var markPrims: [ChartPrim] = []
  /// Under the marks, inside the plot: the brush (as the web board draws it).
  private var underlay: [ChartPrim] = []
  private var overlay: [ChartPrim] = []
  private var texts: [TextLayout] = []
  private var overlayTexts: [TextLayout] = []
  private var labelCache: [String: TextLayout] = [:]
  private var legendWidths: [String: Float] = [:]
  private var legendFont: TextFont?
  private var tooltipCache: [String: TextLayout] = [:]

  // Animation: marks morph from `fromPrims` to `markPrims`.
  private var fromPrims: [ChartPrim] = []
  private var animationStart = 0.0
  private var animationDuration: Float = 0
  private var pendingAnimation = false
  public private(set) var now = 0.0

  // Scratch, reused.
  private var decimators: [ChartDecimator] = []
  private var px: [Double] = []
  private var py: [Double] = []
  private var sx: [Float] = []
  private var sy: [Float] = []
  private var sb: [Float] = []
  private var tickValues: [Double] = []
  private var stackLower: [[Double]] = []
  private var stackUpper: [[Double]] = []
  private var positiveTotals: [Double] = []
  private var negativeTotals: [Double] = []
  private var absTotals: [Double] = []
  /// Points drawn by the last rebuild: after decimation, for `inspect`.
  public private(set) var drawnPoints = 0
  public private(set) var inputPoints = 0
  /// Points the last rebuild's decimation read: all of them, or only those appended.
  public private(set) var decimationWork = 0
  public private(set) var rebuildCount = 0
  /// Bumps whenever what it draws changes: an immediate frame hashes it to know it must redraw.
  public private(set) var revision: UInt64 = 0

  public init(locale: Locale = .current, timeZone: TimeZone = .current) {
    self.formatter.locale = locale
    self.formatter.timeZone = timeZone
  }

  // MARK: Building

  /// Starts this update's content. Then `add(series:)`, `add(matrix:)` and `add(_:)` for every
  /// mark, then `end(config:now:)`.
  public func begin() {
    self.nextMarks.removeAll(keepingCapacity: true)
    self.nextSources.removeAll(keepingCapacity: true)
  }

  /// Registers a series to draw marks from; the same store twice gives the same index.
  @discardableResult
  public func add(series store: ChartSeriesStore) -> Int32 {
    for i in 0..<self.nextSources.count where self.nextSources[i].object === store { return Int32(i) }
    self.nextSources.append(.series(store))
    return Int32(self.nextSources.count - 1)
  }

  @discardableResult
  public func add(matrix: ChartMatrix) -> Int32 {
    for i in 0..<self.nextSources.count where self.nextSources[i].object === matrix { return Int32(i) }
    self.nextSources.append(.matrix(matrix))
    return Int32(self.nextSources.count - 1)
  }

  public func add(_ mark: ChartMark) {
    self.nextMarks.append(mark)
  }

  /// Ends this update: compares it with the last and remembers what must be rebuilt. A change of
  /// data (not an append) or of the marks morphs, if the config animates.
  @discardableResult
  public func end(config: ChartConfig, now: Double) -> ChartChange {
    self.now = now
    var structural = self.nextMarks != self.marks || config != self.config || self.nextSources.count != self.sources.count
    if !structural {
      for i in 0..<self.sources.count where self.sources[i].object !== self.nextSources[i].object {
        structural = true
        break
      }
    }
    var dataChanged = false
    var appendOnly = true
    if !structural {
      for i in 0..<self.sources.count where self.sources[i].version != self.seenVersions[i] {
        dataChanged = true
        if case .series(let s) = self.sources[i], s.resetVersion == self.seenResets[i] { continue }
        appendOnly = false
      }
    }
    if structural {
      let kindsMatch = self.nextMarks.count == self.marks.count && zip(self.nextMarks, self.marks).allSatisfy { $0.kind == $1.kind }
      swap(&self.marks, &self.nextMarks)
      swap(&self.sources, &self.nextSources)
      let animates = config.animationDuration > 0 && kindsMatch && self.hasDrawn
      self.config = config
      self.formatter.valueSuffix = config.valueSuffix
      self.recordVersions()
      self.decimators.removeAll(keepingCapacity: true)
      self.invalidate(animated: animates)
      return [.redraw, .legend]
    }
    guard dataChanged else { return [] }
    self.recordVersions()
    self.invalidate(animated: !appendOnly && config.animationDuration > 0 && self.hasDrawn)
    return .redraw
  }

  /// Notices data changed since the last update, with the marks kept: what a retained chart
  /// calls each time it draws. Nothing when no version moved.
  @discardableResult
  public func syncData(now: Double) -> ChartChange {
    self.now = now
    var dataChanged = false
    var appendOnly = true
    for i in 0..<self.sources.count where self.sources[i].version != self.seenVersions[i] {
      dataChanged = true
      if case .series(let s) = self.sources[i], s.resetVersion == self.seenResets[i] { continue }
      appendOnly = false
    }
    guard dataChanged else { return [] }
    self.recordVersions()
    self.invalidate(animated: !appendOnly && self.config.animationDuration > 0 && self.hasDrawn)
    return .redraw
  }

  /// The data the chart draws: for a retained chart to observe.
  public var dataObjects: [AnyObject] { self.sources.map(\.object) }

  /// Replaces the content in one call: for code that builds its marks once (the retained UI).
  @discardableResult
  public func setContent(marks: [ChartMark], series: [ChartSeriesStore], matrices: [ChartMatrix] = [], config: ChartConfig, now: Double) -> ChartChange {
    self.begin()
    for s in series { self.add(series: s) }
    for m in matrices { self.add(matrix: m) }
    for m in marks { self.add(m) }
    return self.end(config: config, now: now)
  }

  private func recordVersions() {
    self.seenVersions.removeAll(keepingCapacity: true)
    self.seenResets.removeAll(keepingCapacity: true)
    for s in self.sources {
      self.seenVersions.append(s.version)
      if case .series(let store) = s { self.seenResets.append(store.resetVersion) } else { self.seenResets.append(0) }
    }
  }

  private func invalidate(animated: Bool) {
    self.dirty = true
    self.overlayDirty = true
    if animated { self.pendingAnimation = true }
  }

  /// Sets the chart's size, in points. A new size rebuilds without animating.
  @discardableResult
  public func layout(size: float2) -> ChartChange {
    guard size != self.size else { return [] }
    self.size = size
    self.dirty = true
    self.overlayDirty = true
    return .redraw
  }

  // MARK: Names

  /// Series `index`'s name: the config's, else its first mark's store's.
  public func seriesName(_ index: Int32) -> String {
    if self.pieOnlyContent, index >= 0, Int(index) < self.config.categories.count { return self.config.categories[Int(index)] }
    if Int(index) < self.config.seriesNames.count { return self.config.seriesNames[Int(index)] }
    for m in self.marks where m.series == index && m.source >= 0 && Int(m.source) < self.sources.count {
      if case .series(let s) = self.sources[Int(m.source)] { return s.name }
    }
    return "Series \(index + 1)"
  }

  /// The legend's entries: a pie's slices by category, or each series once, in order.
  public func legendItems() -> [ChartLegendItem] {
    var items: [ChartLegendItem] = []
    if self.pieOnlyContent {
      let count = self.marks.first.flatMap { self.store($0) }?.count ?? 0
      for i in 0..<count {
        let name = i < self.config.categories.count ? self.config.categories[i] : "\(i + 1)"
        items.append(ChartLegendItem(series: Int32(i), name: name, color: .chart(i), isHidden: self.hiddenSeries.contains(Int32(i))))
      }
      return items
    }
    var seen = Set<Int32>()
    for m in self.marks where m.kind != .rule && m.kind != .rect && !seen.contains(m.series) {
      seen.insert(m.series)
      items.append(ChartLegendItem(series: m.series, name: self.seriesName(m.series), color: self.color(m), isHidden: self.hiddenSeries.contains(m.series)))
    }
    return items
  }

  /// How many legend entries there are, without making them: for a frame that must not allocate.
  public var legendCount: Int {
    if self.pieOnlyContent { return self.marks.first.flatMap { self.store($0) }?.count ?? 0 }
    var n = 0
    for (i, m) in self.marks.enumerated() where self.isLegendLead(i, m) { n += 1 }
    return n
  }

  /// How wide legend entry `index`'s name is, set in `font`: what a legend that wraps its entries
  /// into rows measures. Cached by name, so a steady frame lays out no text.
  public func legendNameWidth(_ index: Int, font: TextFont) -> Float {
    if self.legendFont != font {
      self.legendFont = font
      self.legendWidths.removeAll(keepingCapacity: true)
    }
    let name = self.legendItem(index).name
    if let width = self.legendWidths[name] { return width }
    if self.legendWidths.count > 256 { self.legendWidths.removeAll(keepingCapacity: true) }
    let layout = layoutText(
      runs: [TextRunInput(string: name, style: TextRunStyle(font: font))], paragraph: TextParagraph(),
      maxSize: nil, keepsFirstLine: true
    )
    self.legendWidths[name] = layout.size.x
    return layout.size.x
  }

  /// Legend entry `index`, without making the list.
  public func legendItem(_ index: Int) -> ChartLegendItem {
    if self.pieOnlyContent {
      let name = index < self.config.categories.count ? self.config.categories[index] : self.seriesName(Int32(index))
      return ChartLegendItem(series: Int32(index), name: name, color: .chart(index), isHidden: self.hiddenSeries.contains(Int32(index)))
    }
    var n = 0
    for (i, m) in self.marks.enumerated() where self.isLegendLead(i, m) {
      if n == index {
        return ChartLegendItem(series: m.series, name: self.seriesName(m.series), color: self.color(m), isHidden: self.hiddenSeries.contains(m.series))
      }
      n += 1
    }
    return ChartLegendItem(series: -1, name: "", color: .clear, isHidden: false)
  }

  /// Whether mark `i` is the first of its series, so the one its legend entry stands for.
  private func isLegendLead(_ i: Int, _ m: ChartMark) -> Bool {
    guard m.kind != .rule, m.kind != .rect else { return false }
    for j in 0..<i where self.marks[j].series == m.series && self.marks[j].kind != .rule && self.marks[j].kind != .rect { return false }
    return true
  }

  private var pieOnlyContent: Bool {
    !self.marks.isEmpty && self.marks.allSatisfy { $0.kind == .sector }
  }

  @inline(__always) private func store(_ m: ChartMark) -> ChartSeriesStore? {
    guard m.source >= 0, Int(m.source) < self.sources.count, case .series(let s) = self.sources[Int(m.source)] else { return nil }
    return s
  }

  @inline(__always) private func matrix(_ m: ChartMark) -> ChartMatrix? {
    guard m.source >= 0, Int(m.source) < self.sources.count, case .matrix(let s) = self.sources[Int(m.source)] else { return nil }
    return s
  }

  @inline(__always) func color(_ m: ChartMark) -> float4 {
    m.color == .zero ? (m.kind == .rule ? .secondaryLabel : .chart(Int(m.series))) : m.color
  }

  // MARK: Interaction

  /// The pointer moved to `point` (chart coordinates), or left (nil).
  @discardableResult
  public func pointerMoved(to point: float2?) -> ChartChange {
    var change: ChartChange = []
    if let anchor = self.panAnchor, let point {
      // A pan in progress.
      let span = anchor.domain.upper - anchor.domain.lower
      let shift = Double(point.x - anchor.point) / Double(max(self.plotRect.z, 1)) * span
      change.formUnion(self.setZoom(anchor.domain.lower - shift, anchor.domain.upper - shift))
      return change
    }
    if let a = self.brushAnchor, let point {
      let x = self.xScale.invert(min(max(point.x, self.plotRect.x), self.plotRect.x + self.plotRect.z))
      let next = (lower: min(a, x), upper: max(a, x))
      if self.brush.map({ $0 != next }) ?? true {
        self.brush = next
        self.overlayDirty = true
        change.formUnion([.brush, .redraw])
      }
      return change
    }
    let next = point.flatMap { self.config.interactions.isDisjoint(with: [.tooltip, .crosshair]) ? nil : self.hitTest($0) }
    if next != self.hover {
      self.hover = next
      self.overlayDirty = true
      change.formUnion([.hover, .redraw])
    }
    return change
  }

  /// A scroll of `delta` points (y, positive up) at `point`: zooms x about it.
  @discardableResult
  public func scroll(delta: Float, at point: float2) -> ChartChange {
    guard self.config.interactions.contains(.zoomX), !self.bandX, self.contains(point), delta != 0 else { return [] }
    let factor = Double(exp(-delta * 0.01))
    let current = self.zoomDomain ?? (self.xScale.lower, self.xScale.upper)
    let anchor = self.xScale.invert(point.x)
    return self.setZoom(anchor + (current.lower - anchor) * factor, anchor + (current.upper - anchor) * factor)
  }

  /// Zooms x by `factor` (< 1 in) about the plot's middle: for keys and automation.
  @discardableResult
  public func zoom(by factor: Double) -> ChartChange {
    guard !self.bandX else { return [] }
    let current = self.zoomDomain ?? (self.xScale.lower, self.xScale.upper)
    let mid = (current.lower + current.upper) * 0.5
    return self.setZoom(mid + (current.lower - mid) * factor, mid + (current.upper - mid) * factor)
  }

  /// Sets the x domain, kept within the data's; nil resets.
  @discardableResult
  public func setZoom(_ lower: Double, _ upper: Double) -> ChartChange {
    let full = self.dataXDomain
    let fullSpan = full.upper - full.lower
    guard fullSpan > 0 else { return [] }
    var span = min(max(upper - lower, fullSpan / 1000), fullSpan)
    var lo = lower
    if upper - lower > span { lo = lower + (upper - lower - span) * 0.5 }
    lo = min(max(lo, full.lower), full.upper - span)
    if span >= fullSpan * 0.999 {
      lo = full.lower
      span = fullSpan
      if self.zoomDomain == nil { return [] }
      self.zoomDomain = nil
    } else {
      let next = (lower: lo, upper: lo + span)
      if let z = self.zoomDomain, z == next { return [] }
      self.zoomDomain = next
    }
    self.dirty = true
    self.overlayDirty = true
    return [.domain, .redraw]
  }

  @discardableResult
  public func resetZoom() -> ChartChange {
    guard self.zoomDomain != nil else { return [] }
    self.zoomDomain = nil
    self.dirty = true
    self.overlayDirty = true
    return [.domain, .redraw]
  }

  /// A drag began at `point`: a pan when the chart is zoomed and pans (and `extend`, ⇧, is
  /// not held), else a brush when it brushes.
  @discardableResult
  public func dragBegan(at point: float2, extend: Bool = false) -> ChartChange {
    guard self.contains(point) else { return [] }
    let i = self.config.interactions
    if i.contains(.panX), self.zoomDomain != nil, !extend || !i.contains(.brushX) {
      self.panAnchor = (point.x, self.zoomDomain!)
      return []
    }
    guard i.contains(.brushX), !self.bandX else { return [] }
    self.brushAnchor = self.xScale.invert(point.x)
    self.hover = nil
    self.overlayDirty = true
    return [.hover, .redraw]
  }

  @discardableResult
  public func dragEnded() -> ChartChange {
    self.panAnchor = nil
    guard self.brushAnchor != nil else { return [] }
    self.brushAnchor = nil
    // A click, not a drag: no range.
    if let b = self.brush, abs(self.xScale.map(b.upper) - self.xScale.map(b.lower)) < 3 {
      self.brush = nil
      self.overlayDirty = true
      return [.brush, .redraw]
    }
    return .brush
  }

  /// Sets or clears the brush, in data units.
  @discardableResult
  public func setBrush(_ range: (lower: Double, upper: Double)?) -> ChartChange {
    let next = range.map { (lower: min($0.lower, $0.upper), upper: max($0.lower, $0.upper)) }
    if next == nil && self.brush == nil { return [] }
    if let a = next, let b = self.brush, a == b { return [] }
    self.brush = next
    self.overlayDirty = true
    return [.brush, .redraw]
  }

  /// Hides or shows series `index`; `isolate` shows only it (or all again, if it was alone).
  @discardableResult
  public func toggleSeries(_ index: Int32, isolate: Bool = false) -> ChartChange {
    if isolate {
      let all = Set(self.legendItems().map(\.series))
      let others = all.subtracting([index])
      self.hiddenSeries = self.hiddenSeries == others ? [] : others
    } else if self.hiddenSeries.contains(index) {
      self.hiddenSeries.remove(index)
    } else {
      self.hiddenSeries.insert(index)
    }
    self.invalidate(animated: self.config.animationDuration > 0 && self.hasDrawn)
    return [.legend, .redraw, .domain]
  }

  /// Sets which series are hidden, as a saved state restores them.
  public func setHiddenSeries(_ hidden: Set<Int32>) {
    guard hidden != self.hiddenSeries else { return }
    self.hiddenSeries = hidden
    self.invalidate(animated: false)
  }

  /// Moves the hovered point `by` points along x, for ← and →; from the first point if none.
  @discardableResult
  public func moveHover(by step: Int) -> ChartChange {
    self.prepare()
    guard let (mark, store) = self.primarySeries(), store.count > 0 else { return [] }
    let current = self.hover.map { Int($0.index) } ?? (step > 0 ? -1 : store.count)
    let i = min(max(current + step, 0), store.count - 1)
    let x = store.x(i), y = store.y(i)
    let location = float2(self.xPoint(x, index: i), self.yScale.map(y))
    let next = ChartHover(mark: mark, series: self.marks[Int(mark)].series, index: Int32(i), x: x, y: y, location: location)
    guard next != self.hover else { return [] }
    self.hover = next
    self.overlayDirty = true
    return [.hover, .redraw]
  }

  public func clearHover() -> ChartChange {
    guard self.hover != nil else { return [] }
    self.hover = nil
    self.overlayDirty = true
    return [.hover, .redraw]
  }

  @inline(__always) func contains(_ p: float2) -> Bool {
    let r = self.plotRect
    return p.x >= r.x && p.y >= r.y && p.x <= r.x + r.z && p.y <= r.y + r.w
  }

  // MARK: Animation

  public func isAnimating(at now: Double) -> Bool {
    self.animationDuration > 0 && now - self.animationStart < Double(self.animationDuration)
  }

  @inline(__always) private func progress(_ now: Double) -> Float {
    guard self.animationDuration > 0 else { return 1 }
    let t = Float((now - self.animationStart) / Double(self.animationDuration))
    guard t < 1 else { return 1 }
    let u = 1 - max(t, 0)
    return 1 - u * u * u
  }

  // MARK: Hit testing

  /// The series hover and keys go by: the first visible line, area or bar.
  private func primarySeries() -> (Int32, ChartSeriesStore)? {
    for (i, m) in self.marks.enumerated() where (m.kind == .line || m.kind == .area || m.kind == .bar) && !self.hiddenSeries.contains(m.series) {
      if let s = self.store(m) { return (Int32(i), s) }
    }
    return nil
  }

  /// What is at `point`, chart coordinates.
  public func hitTest(_ point: float2) -> ChartHover? {
    self.prepare()
    if self.pieOnly { return self.hitSector(point) }
    guard self.contains(point) else { return nil }
    if let rect = self.marks.firstIndex(where: { $0.kind == .rect }), let m = self.matrix(self.marks[rect]) {
      guard let c = self.xScale.bandIndex(at: point.x), let r = self.yScale.bandIndex(at: point.y), c < m.columns, r < m.rows else { return nil }
      let bx = self.xScale.band(c), by = self.yScale.band(r)
      return ChartHover(
        mark: Int32(rect), series: 0, index: Int32(r * m.columns + c), x: Double(c), y: m.value(row: r, column: c),
        location: float2(bx.start + bx.width * 0.5, by.start + by.width * 0.5)
      )
    }
    if let (mark, store) = self.primarySeries() {
      let m = self.marks[Int(mark)]
      let i: Int?
      if self.horizontal && m.kind == .bar {
        i = self.yScale.bandIndex(at: point.y).flatMap { $0 < store.count ? $0 : nil }
      } else if self.bandX {
        i = self.xScale.bandIndex(at: point.x).flatMap { $0 < store.count ? $0 : nil }
      } else if store.isSortedByX {
        i = store.nearestIndex(to: self.xScale.invert(point.x))
      } else {
        i = nil
      }
      guard let i else { return nil }
      let x = store.x(i), y = store.y(i)
      let location = self.horizontal && m.kind == .bar
        ? float2(self.xScale.map(y), self.yScale.band(i).start + self.yScale.band(i).width * 0.5)
        : float2(self.xPoint(x, index: i), self.yScale.map(self.stackTop(Int(mark), i, y)))
      return ChartHover(mark: mark, series: m.series, index: Int32(i), x: x, y: y, location: location)
    }
    // Scatter: the nearest point within reach, of the visible series.
    var best: ChartHover?
    var bestDistance = ChartMetrics.pointHitRadius * ChartMetrics.pointHitRadius
    for (k, m) in self.marks.enumerated() where m.kind == .point && !self.hiddenSeries.contains(m.series) {
      guard let s = self.store(m), s.count <= ChartMetrics.densityThreshold else { continue }
      for i in 0..<s.count {
        let p = float2(self.xScale.map(s.x(i)), self.yScale.map(s.y(i)))
        let d = simd_length_squared(p - point)
        if d < bestDistance {
          bestDistance = d
          best = ChartHover(mark: Int32(k), series: m.series, index: Int32(i), x: s.x(i), y: s.y(i), location: p)
        }
      }
    }
    return best
  }

  @inline(__always) private func xPoint(_ x: Double, index: Int) -> Float {
    if self.bandX {
      let b = self.xScale.band(index)
      return b.start + b.width * 0.5
    }
    return self.xScale.map(x)
  }

  @inline(__always) private func stackTop(_ mark: Int, _ i: Int, _ y: Double) -> Double {
    if mark < self.stackUpper.count, i < self.stackUpper[mark].count, self.marks[mark].stacking != .none { return self.stackUpper[mark][i] }
    return y
  }

  private func pieGeometry() -> (center: float2, outer: Float) {
    let r = self.plotRect
    return (float2(r.x + r.z * 0.5, r.y + r.w * 0.5), max(min(r.z, r.w) * 0.5 - 2, 1))
  }

  private func hitSector(_ point: float2) -> ChartHover? {
    guard let k = self.marks.firstIndex(where: { $0.kind == .sector }), let s = self.store(self.marks[k]) else { return nil }
    let (center, outer) = self.pieGeometry()
    let d = point - center
    let r = simd_length(d)
    guard r <= outer, r >= outer * self.marks[k].innerRadius else { return nil }
    var angle = atan2(d.x, -d.y)
    if angle < 0 { angle += 2 * .pi }
    let total = self.sectorTotal(s)
    guard total > 0 else { return nil }
    var start: Float = 0
    for i in 0..<s.count {
      let v = self.hiddenSeries.contains(Int32(i)) ? 0 : max(s.y(i), 0)
      let sweep = Float(v / total) * 2 * .pi
      if angle >= start && angle < start + sweep {
        let mid = start + sweep * 0.5
        let lr = (outer * (1 + self.marks[k].innerRadius)) * 0.5
        return ChartHover(mark: Int32(k), series: Int32(i), index: Int32(i), x: Double(i), y: s.y(i), location: center + float2(sin(mid), -cos(mid)) * lr)
      }
      start += sweep
    }
    return nil
  }

  private func sectorTotal(_ s: ChartSeriesStore) -> Double {
    var total = 0.0
    for i in 0..<s.count where !self.hiddenSeries.contains(Int32(i)) { total += max(s.y(i), 0) }
    return total
  }

  // MARK: Rebuild

  /// Brings the primitives up to date; a no-op when nothing changed.
  public func prepare() {
    if self.dirty {
      self.dirty = false
      let animate = self.pendingAnimation || (!self.hasDrawn && self.config.animatesAppearance && self.config.animationDuration > 0)
      self.pendingAnimation = false
      if animate {
        // Morph from what is on screen now, mid-animation or not.
        self.snapshotDisplayed()
      }
      self.rebuild()
      if animate {
        if self.fromPrims.count != self.markPrims.count || !self.hasDrawn { self.collapse(into: &self.fromPrims) }
        self.animationStart = self.now
        self.animationDuration = self.config.animationDuration
      }
      self.rebuildCount += 1
      self.revision &+= 1
      self.overlayDirty = true
    }
    if self.overlayDirty {
      self.overlayDirty = false
      self.revision &+= 1
      self.rebuildOverlay()
    }
  }

  private func snapshotDisplayed() {
    let t = self.progress(self.now)
    if t < 1, self.fromPrims.count == self.markPrims.count {
      for i in 0..<self.markPrims.count { self.fromPrims[i] = ChartPrim.lerp(self.fromPrims[i], self.markPrims[i], t) }
    } else {
      self.fromPrims.removeAll(keepingCapacity: true)
      self.fromPrims.append(contentsOf: self.markPrims)
    }
  }

  /// `markPrims` flattened onto the baseline: where a first drawing grows from.
  private func collapse(into out: inout [ChartPrim]) {
    out.removeAll(keepingCapacity: true)
    let base = self.baselinePoint()
    for p in self.markPrims { out.append(p.collapsed(baseline: base, horizontal: self.horizontal)) }
  }

  private func baselinePoint() -> Float {
    if self.horizontal { return self.xScale.map(min(max(0, self.xScale.lower), self.xScale.upper)) }
    return self.yScale.map(min(max(0, min(self.yScale.lower, self.yScale.upper)), max(self.yScale.lower, self.yScale.upper)))
  }

  private func rebuild() {
    self.chrome.removeAll(keepingCapacity: true)
    self.foreground.removeAll(keepingCapacity: true)
    self.markPrims.removeAll(keepingCapacity: true)
    self.texts.removeAll(keepingCapacity: true)
    self.drawnPoints = 0
    self.inputPoints = 0
    self.decimationWork = 0
    guard self.size.x > 4, self.size.y > 4, !self.marks.isEmpty else { return }
    self.hasDrawn = true

    let marks = self.marks
    self.pieOnly = self.pieOnlyContent
    self.horizontal = marks.contains { $0.kind == .bar && $0.orientation == .horizontal }
    let hasRect = marks.contains { $0.kind == .rect }
    let hasBars = marks.contains { $0.kind == .bar }
    self.bandX = hasRect || (!self.horizontal && (self.config.xScale == .band || (hasBars && !self.config.categories.isEmpty)))
    self.bandY = hasRect || self.horizontal
    let pad = self.config.padding

    if self.pieOnly {
      self.plotRect = float4(pad, pad, self.size.x - 2 * pad, self.size.y - 2 * pad)
      self.emitSectors()
      return
    }

    // Stacks, by point index.
    self.computeStacks()

    // The category or x domain.
    let xType: ChartScaleType = self.bandX ? .band : self.config.xScale
    var xLo = 0.0, xHi = 1.0
    var yLo = Double.infinity, yHi = -Double.infinity
    let categoryCount = max(self.config.categories.count, marks.compactMap { self.store($0)?.count }.max() ?? 0)
    if hasRect, let m = marks.first(where: { $0.kind == .rect }).flatMap({ self.matrix($0) }) {
      xLo = 0; xHi = Double(max(m.columns, 1))
    } else if self.bandX || self.horizontal {
      xLo = 0; xHi = Double(max(categoryCount, 1))
    } else {
      var lo = Double.infinity, hi = -Double.infinity
      var lastX = -Double.infinity
      for m in marks where m.kind != .rule {
        guard let s = self.store(m), s.count > 0 else { continue }
        let e = s.xExtent
        var a = e.lo, b = e.hi
        if m.kind == .bar {
          let w = self.barWidthData(m, s)
          a -= w * 0.5; b += w * 0.5
        }
        lo = min(lo, a); hi = max(hi, b)
        lastX = max(lastX, s.x(s.count - 1))
      }
      for m in marks where m.kind == .rule && m.axis == .x { lo = min(lo, m.value); hi = max(hi, m.value) }
      if lo > hi { lo = 0; hi = 1 }
      if lo == hi { lo -= 1; hi += 1 }
      switch self.config.xDomain {
      case .automatic: break
      case .fixed(let a, let b): lo = a; hi = b
      case .follow(let span):
        // Until the data spans the window it fills it from the left (no axis before the first
        // point); then the window follows the last point. The two agree where one hands over.
        let last = lastX.isFinite ? lastX : hi
        if last - lo < span { hi = lo + span } else { hi = last; lo = last - span }
      }
      self.dataXDomain = (lo, hi)
      if let z = self.zoomDomain { lo = z.lower; hi = z.upper }
      xLo = lo; xHi = hi
    }

    // The plot's width, quantised so a live chart's columns stay put as labels change width.
    let gutterGuess: Float = self.config.showsYAxis ? max(self.plotRect.x - pad, 28) : 0
    let columnsGuess = max(Int(((self.size.x - 2 * pad - gutterGuess) / 16).rounded(.down)) * 16, 16) * 2

    // The value domain, decimating lines and areas on the way.
    if self.decimators.count < marks.count { self.decimators.append(contentsOf: repeatElement(ChartDecimator(), count: marks.count - self.decimators.count)) }
    for (k, m) in marks.enumerated() {
      let hidden = self.hiddenSeries.contains(m.series)
      switch m.kind {
      case .line, .area, .point:
        guard let s = self.store(m), s.count > 0 else { continue }
        self.inputPoints += s.count
        if hidden { continue }
        if m.stacking != .none, k < self.stackUpper.count {
          for i in 0..<min(s.count, self.stackUpper[k].count) {
            let x = s.x(i)
            guard self.bandX || (x >= xLo && x <= xHi) else { continue }
            yLo = min(yLo, self.stackLower[k][i]); yHi = max(yHi, self.stackUpper[k][i])
          }
        } else if m.kind != .point, s.isSortedByX, !self.bandX {
          self.decimators[k].update(s, lo: xLo, hi: xHi, columns: columnsGuess)
          self.decimationWork += self.decimators[k].lastWork
          for b in self.decimators[k].buckets where b.count > 0 {
            if b.maxX >= xLo && b.minX <= xHi || b.firstX <= xHi && b.lastX >= xLo {
              yLo = min(yLo, b.minY); yHi = max(yHi, b.maxY)
            }
          }
        } else {
          for i in 0..<s.count {
            let x = s.x(i), y = s.y(i)
            guard y.isFinite, self.bandX || (x >= xLo && x <= xHi) else { continue }
            yLo = min(yLo, y); yHi = max(yHi, y)
          }
        }
        if m.kind == .area { yLo = min(yLo, 0); yHi = max(yHi, 0) }
      case .bar:
        guard let s = self.store(m), s.count > 0 else { continue }
        self.inputPoints += s.count
        if hidden { continue }
        for i in 0..<s.count {
          let lo = m.stacking != .none && k < self.stackLower.count && i < self.stackLower[k].count ? self.stackLower[k][i] : min(0, s.y(i))
          let hi = m.stacking != .none && k < self.stackUpper.count && i < self.stackUpper[k].count ? self.stackUpper[k][i] : max(0, s.y(i))
          yLo = min(yLo, lo); yHi = max(yHi, hi)
        }
      case .rule:
        if m.axis == .y { yLo = min(yLo, m.value); yHi = max(yHi, m.value) }
      case .rect:
        if let mat = self.matrix(m) { self.inputPoints += mat.values.count }
      case .sector:
        break
      }
    }
    if !yLo.isFinite || !yHi.isFinite { yLo = 0; yHi = 1 }
    let valueType: ChartScaleType = self.horizontal ? self.config.xScale == .band ? .linear : (self.config.xScale == .time ? .linear : self.config.xScale) : self.config.yScale
    if valueType == .log { yLo = max(yLo, 1e-9); yHi = max(yHi, yLo * 10) }
    switch self.horizontal ? self.config.xDomain : self.config.yDomain {
    case .fixed(let a, let b): yLo = a; yHi = b
    default:
      if marks.contains(where: { $0.stacking == .normalized && !self.hiddenSeries.contains($0.series) }) { yLo = 0; yHi = 1 }
      if yLo == yHi { yLo -= 1; yHi += 1 }
      if valueType != .log {
        let plotHeightGuess = (self.horizontal ? self.size.x : self.size.y) - 2 * pad - 16
        let n = max(Int(plotHeightGuess / 100 * self.config.tickDensity * 3), 2)
        (yLo, yHi) = ChartTicks.nice(yLo, yHi, count: n)
      }
    }

    // Axes: measure labels, place the plot.
    let labelHeight = self.measure("0").y
    let showX = self.config.showsXAxis, showY = self.config.showsYAxis
    var vertical = ChartScale(type: .linear, lower: 0, upper: 1, rangeLower: 1, rangeUpper: 0)
    var across = ChartScale(type: .linear, lower: 0, upper: 1, rangeLower: 0, rangeUpper: 1)
    if self.horizontal {
      across = ChartScale(type: valueType, lower: yLo, upper: yHi, rangeLower: 0, rangeUpper: 1)
      vertical = ChartScale(type: .band, lower: 0, upper: Double(max(categoryCount, 1)), rangeLower: 0, rangeUpper: 1)
    } else if hasRect, let mat = marks.first(where: { $0.kind == .rect }).flatMap({ self.matrix($0) }) {
      across = ChartScale(type: .band, lower: 0, upper: Double(max(mat.columns, 1)), rangeLower: 0, rangeUpper: 1)
      vertical = ChartScale(type: .band, lower: 0, upper: Double(max(mat.rows, 1)), rangeLower: 0, rangeUpper: 1)
      across.bandPadding = 0
      vertical.bandPadding = 0
    } else {
      across = ChartScale(type: xType, lower: xLo, upper: xHi, rangeLower: 0, rangeUpper: 1)
      vertical = ChartScale(type: valueType, lower: yLo, upper: yHi, rangeLower: 1, rangeUpper: 0)
    }
    let plotTop = pad
    let plotBottom = self.size.y - pad - (showX ? labelHeight + ChartMetrics.labelGap : 0)
    if vertical.type == .band {
      // Top to bottom, first category first.
      vertical.rangeLower = plotTop
      vertical.rangeUpper = plotBottom
    } else {
      vertical.rangeLower = plotBottom
      vertical.rangeUpper = plotTop
    }
    // y labels
    var gutter: Float = 0
    var yTicks: [(Float, TextLayout)] = []
    if showY {
      let count = max(Int((plotBottom - plotTop) / 100 * self.config.tickDensity * 3), 2)
      ChartTicks.values(vertical, count: vertical.type == .band ? Int(plotBottom - plotTop) / max(Int(labelHeight + 4), 1) : count, timeZone: self.formatter.timeZone, into: &self.tickValues)
      let step = self.tickValues.count > 1 ? abs(self.tickValues[1] - self.tickValues[0]) : 1
      for v in self.tickValues {
        let text = self.label(for: v, scale: vertical, step: step, rows: true)
        let layout = self.layout(text)
        gutter = max(gutter, layout.size.x)
        yTicks.append((Float(v), layout))
      }
      gutter += ChartMetrics.labelGap
    }
    let plotLeft = pad + gutter
    let plotRight = self.size.x - pad
    self.plotRect = float4(plotLeft, plotTop, max(plotRight - plotLeft, 1), max(plotBottom - plotTop, 1))
    across.rangeLower = plotLeft
    across.rangeUpper = plotRight
    self.xScale = across
    self.yScale = vertical

    // Grid and y labels.
    let gridColor = float4.separator
    let labelColor = float4.tertiaryLabel
    if showY {
      for (i, v) in self.tickValues.enumerated() {
        let layout = yTicks[i].1
        let y: Float
        if vertical.type == .band {
          let b = vertical.band(Int(v))
          y = b.start + b.width * 0.5
        } else {
          y = vertical.map(v)
          if self.config.showsGrid {
            self.chrome.append(.segment(float4(plotLeft, y, plotRight, y), width: ChartMetrics.gridWidth, color: gridColor))
          }
        }
        self.chrome.append(self.textPrim(layout, at: float2(plotLeft - ChartMetrics.labelGap - layout.size.x, y - layout.size.y * 0.5), color: labelColor))
      }
    }
    // x labels (and vertical grid for horizontal bars).
    if showX {
      let count = max(Int(self.plotRect.z / 100 * self.config.tickDensity), 2)
      ChartTicks.values(across, count: across.type == .band ? Int(self.plotRect.z / 28) : count, timeZone: self.formatter.timeZone, into: &self.tickValues)
      let step = self.tickValues.count > 1 ? abs(self.tickValues[1] - self.tickValues[0]) : 1
      var lastRight = -Float.infinity
      for v in self.tickValues {
        let x: Float
        if across.type == .band {
          let b = across.band(Int(v))
          x = b.start + b.width * 0.5
        } else {
          x = across.map(v)
          if self.horizontal && self.config.showsGrid {
            self.chrome.append(.segment(float4(x, plotTop, x, plotBottom), width: ChartMetrics.gridWidth, color: gridColor))
          }
        }
        let layout = self.layout(self.label(for: v, scale: across, step: step, rows: false))
        var left = x - layout.size.x * 0.5
        left = min(max(left, 0), self.size.x - layout.size.x)
        guard left >= lastRight + 6 else { continue }
        lastRight = left + layout.size.x
        self.chrome.append(self.textPrim(layout, at: float2(left, plotBottom + ChartMetrics.labelGap), color: labelColor))
      }
    }

    // Marks, in order.
    for (k, m) in marks.enumerated() {
      switch m.kind {
      case .line, .area: self.emitLine(k, m, xLo: xLo, xHi: xHi)
      case .bar: self.emitBars(k, m)
      case .point: self.emitPoints(k, m)
      case .rect: self.emitCells(m)
      case .rule: self.emitRule(m)
      case .sector: break
      }
    }
  }

  // MARK: Stacks

  private func computeStacks() {
    let marks = self.marks
    if self.stackLower.count < marks.count {
      self.stackLower.append(contentsOf: repeatElement([], count: marks.count - self.stackLower.count))
      self.stackUpper.append(contentsOf: repeatElement([], count: marks.count - self.stackUpper.count))
    }
    // One stack per kind (bars, areas, lines), by index.
    for kind in [ChartMarkKind.bar, .area, .line] {
      let stacked = marks.indices.filter { marks[$0].kind == kind && marks[$0].stacking != .none }
      guard !stacked.isEmpty else { continue }
      let n = stacked.compactMap { self.store(marks[$0])?.count }.max() ?? 0
      self.positiveTotals.removeAll(keepingCapacity: true)
      self.negativeTotals.removeAll(keepingCapacity: true)
      self.absTotals.removeAll(keepingCapacity: true)
      self.positiveTotals.append(contentsOf: repeatElement(0, count: n))
      self.negativeTotals.append(contentsOf: repeatElement(0, count: n))
      self.absTotals.append(contentsOf: repeatElement(0, count: n))
      let normalized = stacked.contains { marks[$0].stacking == .normalized }
      if normalized {
        for k in stacked where !self.hiddenSeries.contains(marks[k].series) {
          guard let s = self.store(marks[k]) else { continue }
          for i in 0..<s.count where s.y(i).isFinite { self.absTotals[i] += abs(s.y(i)) }
        }
      }
      for k in stacked {
        self.stackLower[k].removeAll(keepingCapacity: true)
        self.stackUpper[k].removeAll(keepingCapacity: true)
        guard let s = self.store(marks[k]) else { continue }
        let hidden = self.hiddenSeries.contains(marks[k].series)
        for i in 0..<s.count {
          var v = s.y(i).isFinite && !hidden ? s.y(i) : 0
          if normalized { v = self.absTotals[i] > 0 ? v / self.absTotals[i] : 0 }
          if v >= 0 {
            self.stackLower[k].append(self.positiveTotals[i])
            self.positiveTotals[i] += v
            self.stackUpper[k].append(self.positiveTotals[i])
          } else {
            self.stackUpper[k].append(self.negativeTotals[i])
            self.negativeTotals[i] += v
            self.stackLower[k].append(self.negativeTotals[i])
          }
        }
      }
    }
  }

  // MARK: Marks

  private func barWidthData(_ m: ChartMark, _ s: ChartSeriesStore) -> Double {
    if m.value > 0 { return m.value }
    guard s.count > 1 else { return 1 }
    return (s.xExtent.hi - s.xExtent.lo) / Double(s.count - 1)
  }

  private func emitLine(_ k: Int, _ m: ChartMark, xLo: Double, xHi: Double) {
    guard let s = self.store(m), s.count > 0 else { return }
    let hidden = self.hiddenSeries.contains(m.series)
    var color = self.color(m)
    if hidden { color.w *= 0.0001 }
    self.px.removeAll(keepingCapacity: true)
    self.py.removeAll(keepingCapacity: true)
    self.sb.removeAll(keepingCapacity: true)
    let stacked = m.stacking != .none && k < self.stackUpper.count && self.stackUpper[k].count == s.count
    var decimated = false
    if stacked || self.bandX || !s.isSortedByX {
      for i in 0..<s.count {
        self.px.append(self.bandX ? Double(i) : s.x(i))
        self.py.append(stacked ? self.stackUpper[k][i] : s.y(i))
        self.sb.append(stacked ? self.yScale.map(self.stackLower[k][i]) : 0)
      }
    } else {
      let columns = max(Int(self.plotRect.z), 1)
      let visible = s.firstIndex(atOrAfter: xHi) - s.firstIndex(atOrAfter: xLo)
      if visible > columns * 2 {
        // Decimated: thinned already in `rebuild`.
        self.decimators[k].emit(lo: xLo, hi: xHi, xs: &self.px, ys: &self.py)
        decimated = true
      } else {
        let start = max(s.firstIndex(atOrAfter: xLo) - 1, 0)
        let end = min(s.firstIndex(atOrAfter: xHi) + 1, s.count)
        if start < end {
          for i in start..<end {
            self.px.append(s.x(i))
            self.py.append(s.y(i))
          }
        }
      }
    }
    let n = self.px.count
    guard n > 0 else { return }
    self.drawnPoints += n
    self.sx.removeAll(keepingCapacity: true)
    self.sy.removeAll(keepingCapacity: true)
    for i in 0..<n {
      self.sx.append(self.bandX ? self.xScale.band(Int(self.px[i])).start + self.xScale.band(Int(self.px[i])).width * 0.5 : self.xScale.map(self.px[i]))
      self.sy.append(self.py[i].isFinite ? self.yScale.map(self.py[i]) : .nan)
    }
    let baseline = self.baselinePoint()
    if !stacked {
      for _ in 0..<n { self.sb.append(baseline) }
    }
    let curve = decimated ? ChartCurve.linear : m.curve

    if m.kind == .area {
      var fill = color
      fill.w *= m.opacity
      let top = self.sy.filter { !$0.isNaN }.min() ?? self.plotRect.y
      var bottomColor = fill
      bottomColor.w *= 0.0001
      self.forEachSegment(curve) { x0, y0, x1, y1, b0, b1 in
        if m.gradient {
          self.markPrims.append(.slice(float4(x0, x1, y0, y1), bottom: float2(b0, b1), color: fill, bottomColor: bottomColor, gradient: float2(top, baseline)))
        } else {
          self.markPrims.append(.slice(float4(x0, x1, y0, y1), bottom: float2(b0, b1), color: fill, bottomColor: nil, gradient: .zero))
        }
      }
      if n == 1 {
        self.markPrims.append(.ellipse(float4(self.sx[0], self.sy[0], m.lineWidth, m.lineWidth), color: color))
      }
    } else {
      self.forEachSegment(curve) { x0, y0, x1, y1, _, _ in
        self.markPrims.append(.segment(float4(x0, y0, x1, y1), width: m.lineWidth, color: color))
      }
      if n == 1 {
        self.markPrims.append(.ellipse(float4(self.sx[0], self.sy[0], m.lineWidth * 1.5, m.lineWidth * 1.5), color: color))
      }
    }
  }

  /// Calls `body` with each straight piece of the curve through `sx`, `sy` (and the baseline
  /// `sb` under it), in order; a NaN point breaks the line.
  private func forEachSegment(_ curve: ChartCurve, _ body: (Float, Float, Float, Float, Float, Float) -> Void) {
    let n = self.sx.count
    guard n > 1 else { return }
    switch curve {
    case .linear:
      for i in 0..<(n - 1) where !self.sy[i].isNaN && !self.sy[i + 1].isNaN {
        body(self.sx[i], self.sy[i], self.sx[i + 1], self.sy[i + 1], self.sb[i], self.sb[i + 1])
      }
    case .step:
      for i in 0..<(n - 1) where !self.sy[i].isNaN && !self.sy[i + 1].isNaN {
        let mid = (self.sx[i] + self.sx[i + 1]) * 0.5
        body(self.sx[i], self.sy[i], mid, self.sy[i], self.sb[i], self.sb[i])
        body(mid, self.sy[i], mid, self.sy[i + 1], self.sb[i], self.sb[i + 1])
        body(mid, self.sy[i + 1], self.sx[i + 1], self.sy[i + 1], self.sb[i + 1], self.sb[i + 1])
      }
    case .monotone:
      // Fritsch–Carlson tangents, then each interval as a Hermite cubic in a few pieces. The
      // baseline gets the same curve, so a stacked area meets the one below with no gap.
      Self.monotoneTangents(self.sx, self.sy, into: &self.tangents)
      Self.monotoneTangents(self.sx, self.sb, into: &self.baseTangents)
      for i in 0..<(n - 1) where !self.sy[i].isNaN && !self.sy[i + 1].isNaN {
        let x0 = self.sx[i], x1 = self.sx[i + 1]
        let h = x1 - x0
        let pieces = min(max(Int(h / 4), 1), 12)
        var lx = x0, ly = self.sy[i], lb = self.sb[i]
        for j in 1...pieces {
          let t = Float(j) / Float(pieces)
          let x = x0 + h * t
          let y = Self.hermite(self.sy[i], self.sy[i + 1], self.tangents[i], self.tangents[i + 1], h, t)
          let b = Self.hermite(self.sb[i], self.sb[i + 1], self.baseTangents[i], self.baseTangents[i + 1], h, t)
          body(lx, ly, x, y, lb, b)
          lx = x; ly = y; lb = b
        }
      }
    }
  }

  private var tangents: [Float] = []
  private var baseTangents: [Float] = []

  @inline(__always) static func hermite(_ y0: Float, _ y1: Float, _ m0: Float, _ m1: Float, _ h: Float, _ t: Float) -> Float {
    let t2 = t * t, t3 = t2 * t
    return (2 * t3 - 3 * t2 + 1) * y0 + (t3 - 2 * t2 + t) * h * m0 + (-2 * t3 + 3 * t2) * y1 + (t3 - t2) * h * m1
  }

  /// Fritsch–Carlson tangents of `ys` over increasing `xs`: a cubic through them that never
  /// overshoots a point.
  static func monotoneTangents(_ xs: [Float], _ ys: [Float], into out: inout [Float]) {
    let n = xs.count
    out.removeAll(keepingCapacity: true)
    for i in 0..<n {
      let prev = i > 0 ? (ys[i] - ys[i - 1]) / max(xs[i] - xs[i - 1], 1e-6) : Float.nan
      let next = i < n - 1 ? (ys[i + 1] - ys[i]) / max(xs[i + 1] - xs[i], 1e-6) : Float.nan
      if prev.isNaN { out.append(next.isNaN ? 0 : next) }
      else if next.isNaN { out.append(prev) }
      else if prev * next <= 0 { out.append(0) }
      else { out.append(3 * (prev + next) / ((2 * next + prev) / next + (next + 2 * prev) / prev)) }
    }
  }

  private func emitBars(_ k: Int, _ m: ChartMark) {
    guard let s = self.store(m), s.count > 0 else { return }
    let hidden = self.hiddenSeries.contains(m.series)
    var color = self.color(m)
    if hidden { color.w *= 0.0001 }
    // Side by side: this mark's place among the unstacked bars.
    let grouped = self.marks.indices.filter { self.marks[$0].kind == .bar && self.marks[$0].stacking == .none }
    let groupCount = m.stacking == .none ? max(grouped.count, 1) : 1
    let groupIndex = m.stacking == .none ? (grouped.firstIndex(of: k) ?? 0) : 0
    let stacked = m.stacking != .none && k < self.stackUpper.count && self.stackUpper[k].count == s.count
    let r = m.cornerRadius
    self.drawnPoints += s.count
    for i in 0..<s.count {
      let v = s.y(i)
      let lo = stacked ? self.stackLower[k][i] : min(0, hidden ? 0 : v)
      let hi = stacked ? self.stackUpper[k][i] : max(0, hidden ? 0 : v)
      let top = stacked ? (v >= 0) : v >= 0
      if self.horizontal {
        let band = self.yScale.band(i)
        let h = band.width / Float(groupCount)
        let y = band.start + h * Float(groupIndex)
        let x0 = self.xScale.map(lo), x1 = self.xScale.map(hi)
        // Rounded at the end it grows to.
        let radii = top ? float4(r, r, 0, 0) : float4(0, 0, r, r)
        self.markPrims.append(.rect(float4(min(x0, x1), y, max(abs(x1 - x0), 0), max(h - 1, 1)), radii: radii, color: color))
      } else {
        let x: Float, w: Float
        if self.bandX {
          let band = self.xScale.band(i)
          w = band.width / Float(groupCount)
          x = band.start + w * Float(groupIndex)
        } else {
          let width = self.barWidthData(m, s)
          let a = self.xScale.map(s.x(i) - width * 0.5), b = self.xScale.map(s.x(i) + width * 0.5)
          let gap: Float = abs(b - a) > 4 ? 1 : 0
          w = (abs(b - a) - gap) / Float(groupCount)
          x = min(a, b) + gap * 0.5 + w * Float(groupIndex)
        }
        let y0 = self.yScale.map(lo), y1 = self.yScale.map(hi)
        let radii = top ? float4(0, r, 0, r) : float4(r, 0, r, 0)
        self.markPrims.append(.rect(float4(x, min(y0, y1), max(w - (groupCount > 1 ? 1 : 0), 1), abs(y1 - y0)), radii: radii, color: color))
      }
    }
  }

  private func emitPoints(_ k: Int, _ m: ChartMark) {
    guard let s = self.store(m), s.count > 0 else { return }
    let hidden = self.hiddenSeries.contains(m.series)
    var color = self.color(m)
    color.w *= m.opacity
    if hidden { color.w *= 0.0001 }
    let r = self.plotRect
    if s.count > ChartMetrics.densityThreshold {
      // Too many to tell apart: a grid of counts, in the series' colour.
      let cell = ChartMetrics.densityCell
      let cols = max(Int(r.z / cell), 1), rows = max(Int(r.w / cell), 1)
      var counts = [Int32](repeating: 0, count: cols * rows)
      var maxCount: Int32 = 1
      for i in 0..<s.count {
        let x = self.xScale.map(s.x(i)) - r.x, y = self.yScale.map(s.y(i)) - r.y
        guard x >= 0, y >= 0, x < r.z, y < r.w else { continue }
        let j = min(Int(y / cell), rows - 1) * cols + min(Int(x / cell), cols - 1)
        counts[j] += 1
        maxCount = max(maxCount, counts[j])
      }
      let scale = log(Float(maxCount) + 1)
      for j in 0..<counts.count where counts[j] > 0 {
        var c = color
        c.w *= 0.15 + 0.85 * log(Float(counts[j]) + 1) / scale
        let x = r.x + Float(j % cols) * cell, y = r.y + Float(j / cols) * cell
        self.markPrims.append(.rect(float4(x, y, cell, cell), radii: .zero, color: c))
      }
      self.drawnPoints += counts.count
      return
    }
    var maxSize = 0.0
    if s.hasSizes { for i in 0..<s.count { maxSize = max(maxSize, s.size(i)) } }
    for i in 0..<s.count {
      let y = s.y(i)
      guard y.isFinite else { continue }
      var radius = m.pointSize * 0.5
      if s.hasSizes, maxSize > 0 { radius = max(Float((s.size(i) / maxSize).squareRoot()) * m.pointSize * 0.5, 2) }
      self.markPrims.append(.ellipse(float4(self.xScale.map(s.x(i)), self.yScale.map(y), radius, radius), color: color))
    }
    self.drawnPoints += s.count
  }

  private func emitCells(_ m: ChartMark) {
    guard let mat = self.matrix(m) else { return }
    let (lo, hi) = mat.extent
    let limit = max(abs(lo), abs(hi))
    for r in 0..<mat.rows {
      for c in 0..<mat.columns {
        let v = mat.value(row: r, column: c)
        guard v.isFinite else { continue }
        let t: Float = m.ramp == .diverging
          ? Float(limit > 0 ? (v / limit) * 0.5 + 0.5 : 0.5)
          : Float(hi > lo ? (v - lo) / (hi - lo) : 0.5)
        let bx = self.xScale.band(c), by = self.yScale.band(r)
        self.markPrims.append(.rect(float4(bx.start + 0.5, by.start + 0.5, bx.width - 1, by.width - 1), radii: float4(repeating: 2), color: .chartRamp(m.ramp, t)))
      }
    }
    self.drawnPoints += mat.values.count
  }

  private func emitRule(_ m: ChartMark) {
    let r = self.plotRect
    let color = self.color(m)
    if m.axis == .y {
      let y = self.horizontal ? 0 : self.yScale.map(m.value)
      if self.horizontal {
        let x = self.xScale.map(m.value)
        self.foreground.append(.segment(float4(x, r.y, x, r.y + r.w), width: m.lineWidth, color: color))
        return
      }
      guard y >= r.y - 0.5, y <= r.y + r.w + 0.5 else { return }
      self.foreground.append(.segment(float4(r.x, y, r.x + r.z, y), width: m.lineWidth, color: color))
      if !m.label.isEmpty {
        let layout = self.layout(m.label)
        self.foreground.append(self.textPrim(layout, at: float2(r.x + r.z - layout.size.x - 2, y - layout.size.y - 2), color: color))
      }
    } else {
      let x = self.xScale.map(m.value)
      guard x >= r.x - 0.5, x <= r.x + r.z + 0.5 else { return }
      self.foreground.append(.segment(float4(x, r.y, x, r.y + r.w), width: m.lineWidth, color: color))
      if !m.label.isEmpty {
        let layout = self.layout(m.label)
        self.foreground.append(self.textPrim(layout, at: float2(x + 4, r.y), color: color))
      }
    }
  }

  private func emitSectors() {
    guard let k = self.marks.firstIndex(where: { $0.kind == .sector }), let s = self.store(self.marks[k]) else { return }
    let m = self.marks[k]
    let (center, outer) = self.pieGeometry()
    let inner = outer * m.innerRadius
    let total = self.sectorTotal(s)
    self.inputPoints = s.count
    self.drawnPoints = s.count
    var start: Float = 0
    for i in 0..<s.count {
      let hidden = self.hiddenSeries.contains(Int32(i))
      let v = hidden || total <= 0 ? 0 : max(s.y(i), 0)
      let sweep = Float(v / max(total, 1e-12)) * 2 * .pi
      let color: float4 = m.color == .zero ? .chart(i) : m.color
      self.markPrims.append(.sector(float4(center.x, center.y, inner, outer), angles: float2(start, start + sweep), gap: ChartMetrics.sectorGap, color: color))
      start += sweep
    }
    // Percentages inside the slices that have room.
    start = 0
    let thickness = outer - inner
    for i in 0..<s.count {
      let v = self.hiddenSeries.contains(Int32(i)) || total <= 0 ? 0 : max(s.y(i), 0)
      let sweep = Float(v / max(total, 1e-12)) * 2 * .pi
      defer { start += sweep }
      guard sweep > 0 else { continue }
      let share = v / total * 100
      let layout = self.layout(self.plainNumber(share, digits: share < 10 ? 1 : 0) + "%")
      let mid = start + sweep * 0.5
      let lr = inner + thickness * 0.5
      let arc = sweep * lr
      guard arc > layout.size.x + 6, thickness > layout.size.y + 4 else { continue }
      let p = center + float2(sin(mid), -cos(mid)) * lr - layout.size * 0.5
      self.foreground.append(self.textPrim(layout, at: p, color: .accentForeground))
    }
  }

  // MARK: Overlay

  private func rebuildOverlay() {
    self.overlay.removeAll(keepingCapacity: true)
    self.overlayTexts.removeAll(keepingCapacity: true)
    self.underlay.removeAll(keepingCapacity: true)
    let r = self.plotRect
    if let b = self.brush {
      let x0 = max(self.xScale.map(b.lower), r.x), x1 = min(self.xScale.map(b.upper), r.x + r.z)
      if x1 > x0 {
        self.underlay.append(.rect(float4(x0, r.y, x1 - x0, r.w), radii: .zero, color: .selection))
        self.underlay.append(.segment(float4(x0, r.y, x0, r.y + r.w), width: 1, color: .accent))
        self.underlay.append(.segment(float4(x1, r.y, x1, r.y + r.w), width: 1, color: .accent))
      }
    }
    guard let h = self.hover, Int(h.mark) < self.marks.count else { return }
    let mark = self.marks[Int(h.mark)]
    let interactions = self.config.interactions
    var rows: [(color: float4, name: String, value: String)] = []
    var title = ""

    switch mark.kind {
    case .sector:
      guard let s = self.store(mark) else { return }
      let (center, outer) = self.pieGeometry()
      let total = self.sectorTotal(s)
      var start: Float = 0
      for i in 0..<Int(h.index) where !self.hiddenSeries.contains(Int32(i)) { start += Float(max(s.y(i), 0) / max(total, 1e-12)) * 2 * .pi }
      let sweep = Float(max(h.y, 0) / max(total, 1e-12)) * 2 * .pi
      let mid = start + sweep * 0.5
      let lift = float2(sin(mid), -cos(mid)) * 4
      let color: float4 = mark.color == .zero ? .chart(Int(h.index)) : mark.color
      self.overlay.append(.sector(float4(center.x + lift.x, center.y + lift.y, outer * mark.innerRadius, outer + 2), angles: float2(start, start + sweep), gap: ChartMetrics.sectorGap, color: color))
      title = Int(h.index) < self.config.categories.count ? self.config.categories[Int(h.index)] : "\(h.index + 1)"
      rows.append((color, self.seriesName(mark.series), self.formatter.number(h.y, digits: self.valueDigits(h.y)) + "  " + self.plainNumber(total > 0 ? h.y / total * 100 : 0, digits: 1) + "%"))
    case .rect:
      guard let mat = self.matrix(mark) else { return }
      let c = Int(h.index) % mat.columns, rr = Int(h.index) / mat.columns
      let bx = self.xScale.band(c), by = self.yScale.band(rr)
      self.overlay.append(.strokeRect(float4(bx.start, by.start, bx.width, by.width), width: 1.5, color: .label))
      let rowName = rr < mat.rowLabels.count ? mat.rowLabels[rr] : "\(rr + 1)"
      let colName = c < mat.columnLabels.count ? mat.columnLabels[c] : "\(c + 1)"
      title = "\(rowName) · \(colName)"
      rows.append((.chartRamp(mark.ramp, 0.75), "Value", self.formatter.number(h.y, digits: self.valueDigits(h.y))))
    case .point:
      self.overlay.append(.ellipse(float4(h.location.x, h.location.y, ChartMetrics.hoverDot + 2, ChartMetrics.hoverDot + 2), color: .contentBackground))
      self.overlay.append(.ellipse(float4(h.location.x, h.location.y, ChartMetrics.hoverDot, ChartMetrics.hoverDot), color: self.color(mark)))
      title = self.xLabel(h.x)
      rows.append((self.color(mark), self.seriesName(mark.series), self.formatter.number(h.y, digits: self.valueDigits(h.y))))
    default:
      // Lines, areas, bars: everything visible at that x.
      if self.bandX || self.horizontal {
        let band = self.horizontal ? self.yScale.band(Int(h.index)) : self.xScale.band(Int(h.index))
        let step = self.horizontal ? self.yScale.bandStep : self.xScale.bandStep
        let pad = (step - band.width) * 0.5
        if self.horizontal {
          self.overlay.append(.rect(float4(r.x, band.start - pad, r.z, step), radii: float4(repeating: 4), color: .hover))
        } else {
          self.overlay.append(.rect(float4(band.start - pad, r.y, step, r.w), radii: float4(repeating: 4), color: .hover))
        }
        title = Int(h.index) < self.config.categories.count ? self.config.categories[Int(h.index)] : self.xLabel(h.x)
      } else {
        title = self.xLabel(h.x)
        if interactions.contains(.crosshair) {
          self.overlay.append(.segment(float4(h.location.x, r.y, h.location.x, r.y + r.w), width: ChartMetrics.crosshairWidth, color: .secondaryLabel.withAlpha(0.6)))
        }
      }
      for (k, m) in self.marks.enumerated() where (m.kind == .line || m.kind == .area || m.kind == .bar) && !self.hiddenSeries.contains(m.series) {
        guard let s = self.store(m), s.count > 0 else { continue }
        let i: Int
        if self.bandX || self.horizontal { i = Int(h.index) } else if s.isSortedByX, let j = s.nearestIndex(to: h.x) { i = j } else { continue }
        guard i < s.count else { continue }
        let y = s.y(i)
        if m.kind != .bar, interactions.contains(.crosshair), !self.horizontal {
          let p = float2(self.xPoint(s.x(i), index: i), self.yScale.map(self.stackTop(k, i, y)))
          self.overlay.append(.ellipse(float4(p.x, p.y, ChartMetrics.hoverDot + 1.5, ChartMetrics.hoverDot + 1.5), color: .contentBackground))
          self.overlay.append(.ellipse(float4(p.x, p.y, ChartMetrics.hoverDot, ChartMetrics.hoverDot), color: self.color(m)))
        }
        if !rows.contains(where: { $0.name == self.seriesName(m.series) }) {
          rows.append((self.color(m), self.seriesName(m.series), self.formatter.number(y, digits: self.valueDigits(y))))
        }
      }
    }
    if interactions.contains(.tooltip), !rows.isEmpty { self.emitTooltip(title: title, rows: rows, at: h.location) }
  }

  /// A number without the value suffix.
  private func plainNumber(_ v: Double, digits: Int) -> String {
    let suffix = self.formatter.valueSuffix
    self.formatter.valueSuffix = ""
    defer { self.formatter.valueSuffix = suffix }
    return self.formatter.number(v, digits: digits)
  }

  private func valueDigits(_ v: Double) -> Int {
    let a = abs(v)
    if a == 0 || a >= 100 { return a.rounded() == a ? 0 : (a >= 100 ? 0 : 1) }
    if a >= 10 { return 1 }
    return 2
  }

  private func xLabel(_ x: Double) -> String {
    let step = (self.xScale.upper - self.xScale.lower) / 100
    switch self.xScale.type {
    case .time: return self.formatter.time(x, step: step < 1 ? 1 : step)
    default:
      let s = self.formatter.valueSuffix
      self.formatter.valueSuffix = ""
      defer { self.formatter.valueSuffix = s }
      return self.formatter.number(x, digits: x.rounded() == x ? 0 : ChartFormatter.digits(for: step))
    }
  }

  private func emitTooltip(title: String, rows: [(color: float4, name: String, value: String)], at point: float2) {
    let pad = ChartMetrics.tooltipPadding
    let swatch = ChartMetrics.tooltipSwatch
    let titleLayout = title.isEmpty ? nil : self.tooltipLayout(title)
    var nameWidth: Float = 0, valueWidth: Float = 0, rowHeight: Float = 0
    var layouts: [(TextLayout, TextLayout)] = []
    for row in rows {
      let n = self.tooltipLayout(row.name), v = self.tooltipLayout(row.value)
      nameWidth = max(nameWidth, n.size.x)
      valueWidth = max(valueWidth, v.size.x)
      rowHeight = max(rowHeight, max(n.size.y, v.size.y))
      layouts.append((n, v))
    }
    let rowWidth = swatch + 6 + nameWidth + 12 + valueWidth
    let width = max(rowWidth, titleLayout?.size.x ?? 0) + pad.x * 2
    let titleHeight = titleLayout.map { $0.size.y + 3 } ?? 0
    let height = titleHeight + Float(rows.count) * (rowHeight + 2) - 2 + pad.y * 2
    var x = point.x + ChartMetrics.tooltipOffset
    if x + width > self.size.x - 2 { x = point.x - ChartMetrics.tooltipOffset - width }
    x = max(x, 2)
    var y = point.y - height * 0.5
    y = min(max(y, 2), max(self.size.y - height - 2, 2))
    self.overlay.append(.glass(float4(x, y, width, height), radius: ChartMetrics.tooltipRadius))
    var cy = y + pad.y
    if let titleLayout {
      self.overlay.append(self.overlayText(titleLayout, at: float2(x + pad.x, cy), color: .secondaryLabel))
      cy += titleHeight
    }
    for (i, row) in rows.enumerated() {
      let (n, v) = layouts[i]
      let mid = cy + rowHeight * 0.5
      self.overlay.append(.ellipse(float4(x + pad.x + swatch * 0.5, mid, swatch * 0.5, swatch * 0.5), color: row.color))
      self.overlay.append(self.overlayText(n, at: float2(x + pad.x + swatch + 6, mid - n.size.y * 0.5), color: .label))
      self.overlay.append(self.overlayText(v, at: float2(x + width - pad.x - v.size.x, mid - v.size.y * 0.5), color: .label))
      cy += rowHeight + 2
    }
  }

  /// The tooltip's text, for automation: its title and rows, as drawn.
  public func tooltipLines() -> [String] {
    guard let h = self.hover, Int(h.mark) < self.marks.count else { return [] }
    let mark = self.marks[Int(h.mark)]
    var lines: [String] = []
    switch mark.kind {
    case .sector:
      lines.append(Int(h.index) < self.config.categories.count ? self.config.categories[Int(h.index)] : "\(h.index + 1)")
      lines.append(self.formatter.number(h.y, digits: self.valueDigits(h.y)))
    case .rect:
      lines.append(self.formatter.number(h.y, digits: self.valueDigits(h.y)))
    default:
      lines.append(self.bandX || self.horizontal
        ? (Int(h.index) < self.config.categories.count ? self.config.categories[Int(h.index)] : self.xLabel(h.x))
        : self.xLabel(h.x))
      for m in self.marks where m.kind != .rule && m.kind != .rect && !self.hiddenSeries.contains(m.series) {
        guard let s = self.store(m), s.count > 0 else { continue }
        let i = self.bandX || self.horizontal || m.kind == .point ? Int(h.index) : (s.nearestIndex(to: h.x) ?? 0)
        guard i < s.count, m.kind != .point || m.series == h.series else { continue }
        let line = "\(self.seriesName(m.series)) \(self.formatter.number(s.y(i), digits: self.valueDigits(s.y(i))))"
        if !lines.contains(line) { lines.append(line) }
      }
    }
    return lines
  }

  // MARK: Text

  private func label(for v: Double, scale: ChartScale, step: Double, rows: Bool) -> String {
    switch scale.type {
    case .band:
      let i = Int(v)
      if let rect = self.marks.first(where: { $0.kind == .rect }).flatMap({ self.matrix($0) }) {
        let names = rows ? rect.rowLabels : rect.columnLabels
        return i < names.count ? names[i] : "\(i + 1)"
      }
      return i < self.config.categories.count ? self.config.categories[i] : "\(i + 1)"
    case .time: return self.formatter.time(v, step: step)
    case .log: return self.formatter.axisNumber(v, step: max(v, 1e-9))
    default:
      if self.marks.contains(where: { $0.stacking == .normalized }) && !(self.horizontal != rows) {
        let s = self.formatter.valueSuffix
        self.formatter.valueSuffix = ""
        defer { self.formatter.valueSuffix = s }
        return self.formatter.number(v * 100, digits: 0) + "%"
      }
      return self.formatter.axisNumber(v, step: step)
    }
  }

  private func layout(_ text: String) -> TextLayout {
    if let cached = self.labelCache[text] { return cached }
    if self.labelCache.count > 256 { self.labelCache.removeAll(keepingCapacity: true) }
    let layout = layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: self.labelFont))], paragraph: TextParagraph(),
      maxSize: nil, keepsFirstLine: true
    )
    self.labelCache[text] = layout
    return layout
  }

  private func tooltipLayout(_ text: String) -> TextLayout {
    if let cached = self.tooltipCache[text] { return cached }
    if self.tooltipCache.count > 128 { self.tooltipCache.removeAll(keepingCapacity: true) }
    let layout = layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: self.tooltipFont))], paragraph: TextParagraph(),
      maxSize: nil, keepsFirstLine: true
    )
    self.tooltipCache[text] = layout
    return layout
  }

  private func measure(_ text: String) -> float2 { self.layout(text).size }

  private func textPrim(_ layout: TextLayout, at p: float2, color: float4) -> ChartPrim {
    self.texts.append(layout)
    return .text(p, index: Int32(self.texts.count - 1), color: color)
  }

  private func overlayText(_ layout: TextLayout, at p: float2, color: float4) -> ChartPrim {
    self.overlayTexts.append(layout)
    return .text(p, index: Int32(self.overlayTexts.count - 1), color: color)
  }

  // MARK: Drawing

  /// Draws the chart with its top left at `origin` (window centered, y down, as `Graphics2D`
  /// draws), faded by `opacity`, at time `now` (for a morph in progress).
  public func draw(_ g: Graphics2D, origin: float2, opacity: Float = 1, scale: Float = 1, now: Double) {
    self.now = now
    self.prepare()
    guard opacity > 0, self.size.x > 0 else { return }
    self.drawScale = scale
    for p in self.chrome { self.emit(p, g, origin, opacity, self.texts) }
    // Marks inside the plot (a pie's are inside the chart).
    let outer = g.currentClipIndex
    let windowOrigin = origin + g.size * 0.5
    let r = self.pieOnly ? float4(0, 0, self.size.x, self.size.y) : self.plotRect
    let lo = windowOrigin + float2(r.x, r.y) * scale - float2(1, 1)
    let hi = windowOrigin + float2(r.x + r.z, r.y + r.w) * scale + float2(1, 1)
    if let bounds = g.currentClipBounds {
      g.setClip(min: simd_max(lo, float2(bounds.x, bounds.y)), max: simd_max(simd_min(hi, float2(bounds.z, bounds.w)), simd_max(lo, float2(bounds.x, bounds.y))))
    } else {
      g.setClip(min: lo, max: hi)
    }
    for p in self.underlay { self.emit(p, g, origin, opacity, self.texts) }
    let t = self.progress(now)
    if t < 1, self.fromPrims.count == self.markPrims.count {
      for i in 0..<self.markPrims.count { self.emit(ChartPrim.lerp(self.fromPrims[i], self.markPrims[i], t), g, origin, opacity, self.texts) }
    } else {
      if t >= 1 { self.animationDuration = 0 }
      for p in self.markPrims { self.emit(p, g, origin, opacity, self.texts) }
    }
    for p in self.foreground { self.emit(p, g, origin, opacity, self.texts) }
    g.setClip(outer)
    for p in self.overlay { self.emit(p, g, origin, opacity, self.overlayTexts) }
    if self.isFocused {
      g.draw(roundedRect: origin + float2(r.x - 2, r.y - 2) * scale, size: float2(r.z + 4, r.w + 4) * scale, radii: float4(repeating: 4 * scale), color: .focusRing, strokeWidth: 2)
    }
  }

  private var drawScale: Float = 1

  @inline(__always)
  private func emit(_ prim: ChartPrim, _ g: Graphics2D, _ origin: float2, _ opacity: Float, _ texts: [TextLayout]) {
    let k = self.drawScale
    let p = k == 1 ? prim : prim.scaled(k)
    var color = p.color
    color.w *= opacity
    switch p.kind {
    case .segment:
      g.draw(stroke: origin + float2(p.a.x, p.a.y), to: origin + float2(p.a.z, p.a.w), width: p.width, color: color)
    case .rect:
      guard p.a.z > 0, p.a.w > 0 else { return }
      g.draw(roundedRect: origin + float2(p.a.x, p.a.y), size: float2(p.a.z, p.a.w), radii: simd_min(p.b, float4(repeating: min(p.a.z, p.a.w) * 0.5)), color: color)
    case .strokeRect:
      g.draw(roundedRect: origin + float2(p.a.x, p.a.y), size: float2(p.a.z, p.a.w), radii: float4(repeating: 2), color: color, strokeWidth: p.width)
    case .ellipse:
      guard p.a.z > 0 else { return }
      g.draw(roundedRect: origin + float2(p.a.x - p.a.z, p.a.y - p.a.w), size: float2(p.a.z, p.a.w) * 2, radii: float4(repeating: p.a.z), color: color)
    case .sector:
      g.draw(sector: origin + float2(p.a.x, p.a.y), innerRadius: p.a.z, outerRadius: p.a.w, startAngle: p.b.x, endAngle: p.b.y, gap: p.b.z, color: color)
    case .slice:
      var bottom = p.color2
      bottom.w *= opacity
      g.draw(
        areaSlice: origin.x + p.a.x, origin.x + p.a.y, top: float2(origin.y + p.a.z, origin.y + p.a.w),
        bottom: float2(origin.y + p.b.x, origin.y + p.b.y), color: color,
        bottomColor: p.hasColor2 ? bottom : nil, gradient: float2(origin.y + p.b.z, origin.y + p.b.w)
      )
    case .text:
      guard Int(p.index) < texts.count else { return }
      g.draw(textLayout: texts[Int(p.index)], at: origin + float2(p.a.x, p.a.y), color: color, scale: k)
    case .glass:
      let material = g.theme[.tooltip]
      g.draw(
        glass: origin + float2(p.a.x, p.a.y), size: float2(p.a.z, p.a.w), radii: float4(repeating: p.width),
        material: material, sigma: max(material.blurRadius, 0) * ShadowState.sigmaPerRadius, opacity: opacity
      )
      g.draw(roundedRect: origin + float2(p.a.x, p.a.y), size: float2(p.a.z, p.a.w), radii: float4(repeating: p.width), color: float4.border, strokeWidth: 0.5)
    }
  }

  // MARK: Inspect

  /// What automation reads: the domains, series, hover, brush and costs.
  public struct Snapshot: Sendable {
    public var xDomain: [Double]
    public var yDomain: [Double]
    public var isZoomed: Bool
    public var series: [String]
    public var hidden: [String]
    public var hover: [String: Double]?
    public var tooltip: [String]
    public var brush: [Double]?
    public var marks: Int
    public var inputPoints: Int
    public var drawnPoints: Int
    public var primitives: Int
    public var plot: [Float]
  }

  public func snapshot() -> Snapshot {
    self.prepare()
    let legend = self.legendItems()
    return Snapshot(
      xDomain: [self.xScale.lower, self.xScale.upper], yDomain: [self.yScale.lower, self.yScale.upper],
      isZoomed: self.zoomDomain != nil,
      series: legend.map(\.name), hidden: legend.filter(\.isHidden).map(\.name),
      hover: self.hover.map { ["series": Double($0.series), "index": Double($0.index), "x": $0.x, "y": $0.y] },
      tooltip: self.tooltipLines(),
      brush: self.brush.map { [$0.lower, $0.upper] },
      marks: self.marks.count, inputPoints: self.inputPoints, drawnPoints: self.drawnPoints,
      primitives: self.chrome.count + self.foreground.count + self.markPrims.count + self.underlay.count + self.overlay.count,
      plot: [self.plotRect.x, self.plotRect.y, self.plotRect.z, self.plotRect.w]
    )
  }

  /// Where series `index`'s point `i` is drawn, chart coordinates: for tests and automation to
  /// point at.
  public func location(series index: Int32, point i: Int) -> float2? {
    self.prepare()
    if self.pieOnly {
      guard let k = self.marks.firstIndex(where: { $0.kind == .sector }), let s = self.store(self.marks[k]), i < s.count else { return nil }
      let (center, outer) = self.pieGeometry()
      let total = self.sectorTotal(s)
      var start: Float = 0
      for j in 0..<i where !self.hiddenSeries.contains(Int32(j)) { start += Float(max(s.y(j), 0) / max(total, 1e-12)) * 2 * .pi }
      let sweep = Float(max(s.y(i), 0) / max(total, 1e-12)) * 2 * .pi
      let mid = start + sweep * 0.5
      return center + float2(sin(mid), -cos(mid)) * outer * (1 + self.marks[k].innerRadius) * 0.5
    }
    guard let k = self.marks.firstIndex(where: { $0.series == index && $0.kind != .rule }), let s = self.store(self.marks[k]), i < s.count else { return nil }
    if self.horizontal {
      let b = self.yScale.band(i)
      return float2(self.xScale.map(s.y(i)) - 2, b.start + b.width * 0.5)
    }
    return float2(self.xPoint(s.x(i), index: i), self.yScale.map(self.stackTop(k, i, s.y(i))))
  }
}

// MARK: - Primitives

/// One thing a chart draws, in its own coordinates: what `ChartEngine` keeps between frames and
/// replays, and morphs between two of.
struct ChartPrim {
  enum Kind: UInt8 { case segment, rect, strokeRect, ellipse, sector, slice, text, glass }
  var kind: Kind
  var a = float4.zero
  var b = float4.zero
  var color = float4.zero
  var color2 = float4.zero
  var width: Float = 0
  var index: Int32 = -1
  var hasColor2 = false

  static func segment(_ a: float4, width: Float, color: float4) -> ChartPrim {
    ChartPrim(kind: .segment, a: a, color: color, width: width)
  }

  static func rect(_ a: float4, radii: float4, color: float4) -> ChartPrim {
    ChartPrim(kind: .rect, a: a, b: radii, color: color)
  }

  static func strokeRect(_ a: float4, width: Float, color: float4) -> ChartPrim {
    ChartPrim(kind: .strokeRect, a: a, color: color, width: width)
  }

  static func ellipse(_ a: float4, color: float4) -> ChartPrim {
    ChartPrim(kind: .ellipse, a: a, color: color)
  }

  static func sector(_ a: float4, angles: float2, gap: Float, color: float4) -> ChartPrim {
    ChartPrim(kind: .sector, a: a, b: float4(angles.x, angles.y, gap, 0), color: color)
  }

  static func slice(_ a: float4, bottom: float2, color: float4, bottomColor: float4?, gradient: float2) -> ChartPrim {
    ChartPrim(kind: .slice, a: a, b: float4(bottom.x, bottom.y, gradient.x, gradient.y), color: color, color2: bottomColor ?? .zero, hasColor2: bottomColor != nil)
  }

  static func text(_ p: float2, index: Int32, color: float4) -> ChartPrim {
    ChartPrim(kind: .text, a: float4(p.x, p.y, 0, 0), color: color, index: index)
  }

  static func glass(_ a: float4, radius: Float) -> ChartPrim {
    ChartPrim(kind: .glass, a: a, width: radius)
  }

  /// A colour part way from `a` to `b`: the alpha eases when both are the same colour (a role
  /// stays a role), otherwise it is `b`.
  @inline(__always) static func lerpColor(_ a: float4, _ b: float4, _ t: Float) -> float4 {
    guard a.x == b.x, a.y == b.y, a.z == b.z else { return b }
    var c = b
    c.w = a.w + (b.w - a.w) * t
    return c
  }

  @inline(__always) static func lerp(_ a: ChartPrim, _ b: ChartPrim, _ t: Float) -> ChartPrim {
    guard a.kind == b.kind else { return b }
    var p = b
    let k = float4(repeating: t)
    p.a = simd_mix(a.a, b.a, k)
    p.b = simd_mix(a.b, b.b, k)
    p.color = Self.lerpColor(a.color, b.color, t)
    p.color2 = Self.lerpColor(a.color2, b.color2, t)
    p.width = a.width + (b.width - a.width) * t
    return p
  }

  /// This primitive magnified `k` times about the chart's top left.
  func scaled(_ k: Float) -> ChartPrim {
    var p = self
    switch self.kind {
    case .segment, .strokeRect, .glass:
      p.a *= k
      p.width *= k
    case .rect, .slice:
      p.a *= k
      p.b *= k
    case .ellipse:
      p.a *= k
    case .sector:
      p.a *= k
      p.b.z *= k
    case .text:
      p.a *= k
    }
    return p
  }

  /// This primitive squashed onto `baseline` (a y, or an x for a horizontal chart): where it
  /// grows from.
  func collapsed(baseline: Float, horizontal: Bool) -> ChartPrim {
    var p = self
    switch self.kind {
    case .segment:
      if horizontal { p.a.x = baseline; p.a.z = baseline } else { p.a.y = baseline; p.a.w = baseline }
    case .rect:
      if horizontal { p.a.x = baseline; p.a.z = 0 } else { p.a.y = baseline; p.a.w = 0 }
    case .ellipse:
      p.a.z = 0; p.a.w = 0
    case .sector:
      p.b.y = p.b.x
    case .slice:
      p.a.z = baseline; p.a.w = baseline; p.b.x = baseline; p.b.y = baseline
    default: break
    }
    return p
  }
}
