import AppKit
import simd

/// A chart's plot, axes and tooltip: one element, drawn by a `ChartEngine` it owns, hovered,
/// dragged, scrolled and keyed like a canvas. `Chart` puts a legend round it; use this alone for
/// a chart with none.
///
/// It redraws when its data changes (it observes its stores), on hover and drags, and every
/// frame only while a change morphs; otherwise it costs nothing.
public final class ChartPlot: UIRenderableElement, Hittable, CanvasInputTarget, PointerHandling, UIFrameObserver,
  ChartDataObserver, AutomationLabelled, ChartAutomationTarget
{
  public let engine: ChartEngine
  public private(set) var content: [ChartMarkContent] = []
  public private(set) var config = ChartConfig()
  /// What it reports itself as to automation, and its `.help`.
  public var title: String = "Chart"

  public var onHover: ((Bool, Input) -> Void)? { nil }
  public var onTap: ((Input) -> Void)? { nil }
  public private(set) var onPress: ((Bool, Input) -> Void)?
  public private(set) var onDrag: ((Input) -> Void)?
  public var pointer: PointerHandlers?
  public var isHovered = false
  public var isPressed = false
  public private(set) var hitPosition = float2.zero
  public private(set) var hitSize = float2.zero

  /// Called with what the pointer is over (nil when nothing).
  public var onChartHover: ((ChartHover?) -> Void)?
  /// Called with the selected x range when a brush ends or is cleared.
  public var onBrush: (((lower: Double, upper: Double)?) -> Void)?
  /// Called when the legend hides or shows a series, with the hidden ones.
  public var onSeriesToggle: ((Set<Int32>) -> Void)?
  /// Called when a zoom or pan changes the x domain.
  public var onDomainChange: (((lower: Double, upper: Double)?) -> Void)?
  /// The legend, told of toggles so it can dim its entries.
  var onLegendChange: (() -> Void)?

  public static let idealSize = float2(320, 200)

  /// The window's context while mounted.
  public private(set) weak var context: UIContext?
  private var observed: [AnyObject] = []

  public init(locale: Locale = .current, timeZone: TimeZone = .current, content: [ChartMarkContent] = [], config: ChartConfig = ChartConfig()) {
    self.engine = ChartEngine(locale: locale, timeZone: timeZone)
    super.init()
    self.onPress = { [unowned self] down, input in self.press(down, input) }
    self.onDrag = { [unowned self] input in self.drag(input) }
    self.onContinuousHover = { [unowned self] phase in self.hovered(phase) }
    self.content = content
    self.config = config
    self.apply()
  }

  package var automationLabel: String? { self.title }

  // MARK: Content

  /// Replaces the marks; a morph if the config animates and the marks are the same kinds.
  public func setContent(_ content: [ChartMarkContent]) {
    self.content = content
    self.apply()
  }

  public func setConfig(_ config: ChartConfig) {
    guard config != self.config else { return }
    self.config = config
    self.apply()
  }

  func updateConfig(_ change: (inout ChartConfig) -> Void) {
    var c = self.config
    change(&c)
    self.setConfig(c)
  }

  private func apply() {
    // Series indices by data order, for marks that did not set theirs.
    var order: [ObjectIdentifier] = []
    let now = self.context?.clock() ?? 0
    self.engine.begin()
    for item in self.content {
      var mark = item.mark
      if let s = item.series {
        mark.source = self.engine.add(series: s)
        if !item.explicitSeries, mark.kind != .rule {
          let id = ObjectIdentifier(s)
          if let i = order.firstIndex(of: id) { mark.series = Int32(i) } else {
            order.append(id)
            mark.series = Int32(order.count - 1)
          }
        }
      } else if let m = item.matrix {
        mark.source = self.engine.add(matrix: m)
      }
      self.engine.add(mark)
    }
    let change = self.engine.end(config: self.config, now: now)
    self.observeData()
    if change.contains(.legend) { self.onLegendChange?() }
    if change.contains(.redraw) { self.context?.invalidate(.render) }
  }

  private func observeData() {
    let objects = self.engine.dataObjects
    guard self.context != nil else { return }
    for o in self.observed where !objects.contains(where: { $0 === o }) {
      (o as? ChartSeriesStore)?.removeObserver(self)
      (o as? ChartMatrix)?.removeObserver(self)
    }
    for o in objects where !self.observed.contains(where: { $0 === o }) {
      (o as? ChartSeriesStore)?.addObserver(self)
      (o as? ChartMatrix)?.addObserver(self)
    }
    self.observed = objects
  }

  public func chartDataDidChange() {
    self.context?.invalidate(.render)
  }

  // MARK: Tree

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
    context.registerHittableView(self)
    context.addFrameObserver(self)
    self.observeData()
    ChartRegistry.shared.register(self, title: self.title)
  }

  public override func unmount(_ context: UIContext) {
    for o in self.observed {
      (o as? ChartSeriesStore)?.removeObserver(self)
      (o as? ChartMatrix)?.removeObserver(self)
    }
    self.observed = []
    ChartRegistry.shared.unregister(self)
    context.removeFrameObserver(self)
    context.unregisterHittableView(self)
    context.unregisterRenderableView(self)
    self.context = nil
    self.isHovered = false
    self.isPressed = false
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    simd_max(.zero, proposal.replacingUnspecified(with: Self.idealSize))
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.hitSize = self.sizeThatFits(proposal)
    self.engine.layout(size: self.hitSize)
    return self.hitSize
  }

  public override func getSize() -> float2 { self.hitSize }
  public override func calcPosition(_ position: float2) { self.hitPosition = position }
  public override var paintBounds: ClipRect? { ClipRect(position: self.hitPosition, size: self.hitSize) }

  public func hitTest(_ point: float2) -> Bool {
    let local = point - self.hitPosition
    return local.x >= 0 && local.y >= 0 && local.x < self.hitSize.x && local.y < self.hitSize.y
  }

  public func frameDidUpdate(_ input: Input, _ context: UIContext) {
    let now = context.clock()
    if self.engine.syncData(now: now).contains(.redraw) { context.invalidate(.render) }
    guard context.needsRender || self.engine.isAnimating(at: now) else { return }
    self.engine.prepare()
    if self.engine.isAnimating(at: now) { context.requestFrame() }
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, self.hitSize.x > 0 else { return }
    let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
    self.engine.draw(renderer, origin: origin, opacity: effect.opacity, scale: effect.scale, now: self.context?.clock() ?? self.engine.now)
  }

  // MARK: Input

  @inline(__always) private func local(_ input: Input) -> float2 { input.mousePosition - self.hitPosition }

  private func report(_ change: ChartChange) {
    guard !change.isEmpty else { return }
    if change.contains(.redraw) { self.context?.invalidate(.render) }
    if change.contains(.hover) { self.onChartHover?(self.engine.hover) }
    if change.contains(.domain) { self.onDomainChange?(self.engine.zoomDomain) }
    if change.contains(.legend) {
      self.onSeriesToggle?(self.engine.hiddenSeries)
      self.onLegendChange?()
    }
  }

  private func hovered(_ phase: HoverPhase) {
    switch phase {
    case .active(let point): self.report(self.engine.pointerMoved(to: point))
    case .ended: if !self.isPressed { self.report(self.engine.pointerMoved(to: nil)) }
    }
  }

  private func press(_ down: Bool, _ input: Input) {
    if down {
      if input.clickCount == 2 {
        var change = self.engine.resetZoom()
        change.formUnion(self.engine.setBrush(nil))
        self.report(change)
        if change.contains(.brush) { self.onBrush?(nil) }
        return
      }
      self.report(self.engine.dragBegan(at: self.local(input), extend: input.shiftPressed))
    } else {
      let change = self.engine.dragEnded()
      self.report(change)
      if change.contains(.brush) { self.onBrush?(self.engine.brush) }
      self.report(self.engine.pointerMoved(to: self.hitTest(input.mousePosition) ? self.local(input) : nil))
    }
  }

  private func drag(_ input: Input) {
    self.report(self.engine.pointerMoved(to: self.local(input)))
  }

  package func handleScroll(_ input: Input) -> Bool {
    let amount = input.scrollDelta.y + input.magnification * 100
    guard amount != 0, self.engine.config.interactions.contains(.zoomX) else { return false }
    let change = self.engine.scroll(delta: amount, at: self.local(input))
    self.report(change)
    return !change.isEmpty || self.engine.zoomDomain != nil
  }

  package func beginMiddleDrag(at point: float2) {}
  package func moveMiddleDrag(to point: float2) {}

  package func handleCanvasKey(_ press: KeyPress, captured: Bool) -> Bool {
    guard press.phase == .down, !captured, self.engine.config.interactions.contains(.keyboard) else { return false }
    switch press.key {
    case .leftArrow: self.report(self.engine.moveHover(by: -1))
    case .rightArrow: self.report(self.engine.moveHover(by: 1))
    case .escape:
      var change = self.engine.clearHover()
      let brushed = self.engine.setBrush(nil)
      change.formUnion(brushed)
      self.report(change)
      if !brushed.isEmpty { self.onBrush?(nil) }
    default:
      switch press.characters {
      case "=", "+": self.report(self.engine.zoom(by: 0.8))
      case "-": self.report(self.engine.zoom(by: 1.25))
      case "0": self.report(self.engine.resetZoom())
      default: return false
      }
    }
    return true
  }

  // MARK: Actions (what automation calls)

  public func automationDidChange(_ change: ChartChange) {
    self.report(change)
    if change.contains(.brush) { self.onBrush?(self.engine.brush) }
  }

  /// Hovers what is at `point`, chart coordinates.
  public func hover(at point: float2?) { self.report(self.engine.pointerMoved(to: point)) }

  public func toggleSeries(_ index: Int32, isolate: Bool = false) {
    self.report(self.engine.toggleSeries(index, isolate: isolate))
  }

  public func setZoom(_ lower: Double, _ upper: Double) { self.report(self.engine.setZoom(lower, upper)) }
  public func resetZoom() { self.report(self.engine.resetZoom()) }

  public func setBrush(_ range: (lower: Double, upper: Double)?) {
    let change = self.engine.setBrush(range)
    self.report(change)
    if !change.isEmpty { self.onBrush?(self.engine.brush) }
  }
}

/// A chart: marks over shared scales and axes, with a legend whose entries hide and show their
/// series. The marks grammar of `ChartEngine`, which the immediate `ui.chart` draws too.
///
/// ```swift
/// Chart {
///   AreaMark(cpu).gradient()
///   LineMark(cpu).interpolation(.monotone)
///   RuleMark(y: 80, label: "limit")
/// }
/// .chartXScale(.time, domain: .follow(60))
/// .chartLegend(.top)
/// .chartInteractions(.all)
/// ```
public final class Chart: SingleChildElement {
  public let plot: ChartPlot
  private let stack: VStack
  private let topLegend = ChartLegend()
  private let bottomLegend = ChartLegend()
  private weak var context: UIContext?

  /// A chart of `content`, writing numbers and dates in `locale` and `timeZone`.
  public init(locale: Locale = .current, timeZone: TimeZone = .current, @ChartContentBuilder _ content: () -> [ChartMarkContent]) {
    let plot = ChartPlot(locale: locale, timeZone: timeZone, content: content())
    self.plot = plot
    self.stack = VStack(alignment: .leading, spacing: 8) { plot }
    super.init()
    self.applyContent([self.stack])
    self.topLegend.plot = plot
    self.bottomLegend.plot = plot
    plot.onLegendChange = { [unowned self] in self.legendChanged() }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  /// Replaces the marks.
  public func update(@ChartContentBuilder _ content: () -> [ChartMarkContent]) {
    self.plot.setContent(content())
  }

  private var legendPosition: ChartLegendPosition = .none

  private func legendChanged() {
    let items = self.plot.engine.legendItems()
    self.topLegend.update(items, self.context)
    self.bottomLegend.update(items, self.context)
  }

  private func placeLegend() {
    let children: [UIElement]
    switch self.legendPosition {
    case .top: children = [self.topLegend, self.plot]
    case .bottom: children = [self.plot, self.bottomLegend]
    case .none: children = [self.plot]
    }
    if let context = self.context {
      self.stack.replaceChildren(children, context)
    } else {
      self.stack.applyContent(children)
    }
    self.legendChanged()
  }

  // MARK: Modifiers

  @discardableResult
  public func chartXScale(_ type: ChartScaleType, domain: ChartDomain = .automatic) -> Chart {
    self.plot.updateConfig { $0.xScale = type; $0.xDomain = domain }
    return self
  }

  @discardableResult
  public func chartYScale(_ type: ChartScaleType = .linear, domain: ChartDomain = .automatic) -> Chart {
    self.plot.updateConfig { $0.yScale = type; $0.yDomain = domain }
    return self
  }

  /// A band axis's names, and a pie's slices'.
  @discardableResult
  public func chartCategories(_ names: [String]) -> Chart {
    self.plot.updateConfig { $0.categories = names }
    return self
  }

  /// Names by series index, over the stores' own.
  @discardableResult
  public func chartSeriesNames(_ names: [String]) -> Chart {
    self.plot.updateConfig { $0.seriesNames = names }
    return self
  }

  @discardableResult
  public func chartLegend(_ position: ChartLegendPosition) -> Chart {
    self.plot.updateConfig { $0.legend = position }
    self.legendPosition = position
    self.placeLegend()
    return self
  }

  @discardableResult
  public func chartInteractions(_ interactions: ChartInteractions) -> Chart {
    self.plot.updateConfig { $0.interactions = interactions }
    return self
  }

  /// How long data changes morph (0 snaps), and whether the first data grows in.
  @discardableResult
  public func chartAnimation(_ duration: Float, appear: Bool = false) -> Chart {
    self.plot.updateConfig { $0.animationDuration = duration; $0.animatesAppearance = appear }
    return self
  }

  @discardableResult
  public func chartValueSuffix(_ suffix: String) -> Chart {
    self.plot.updateConfig { $0.valueSuffix = suffix }
    return self
  }

  @discardableResult
  public func chartAxes(x: Bool = true, y: Bool = true, grid: Bool = true) -> Chart {
    self.plot.updateConfig { $0.showsXAxis = x; $0.showsYAxis = y; $0.showsGrid = grid }
    return self
  }

  /// Its name to automation and in a `.help`.
  @discardableResult
  public func chartTitle(_ title: String) -> Chart {
    self.plot.title = title
    return self
  }

  @discardableResult
  public func onChartHover(_ action: @escaping (ChartHover?) -> Void) -> Chart {
    self.plot.onChartHover = action
    return self
  }

  @discardableResult
  public func onBrush(_ action: @escaping ((lower: Double, upper: Double)?) -> Void) -> Chart {
    self.plot.onBrush = action
    return self
  }

  @discardableResult
  public func onSeriesToggle(_ action: @escaping (Set<Int32>) -> Void) -> Chart {
    self.plot.onSeriesToggle = action
    return self
  }
}

/// A chart's legend: an entry per series, a swatch and its name, that hides or shows the
/// series when clicked (⌥-click shows only it) if the chart lets it.
final class ChartLegend: SingleChildElement {
  weak var plot: ChartPlot?
  private let row = LayoutView(ChartLegendFlow())
  private var items: [ChartLegendItem] = []

  override init() {
    super.init()
    self.applyContent([self.row])
  }

  func update(_ items: [ChartLegendItem], _ context: UIContext?) {
    guard items != self.items else { return }
    let sameNames = items.map(\.name) == self.items.map(\.name) && items.map(\.color) == self.items.map(\.color)
    self.items = items
    if sameNames, let context {
      for (i, child) in self.row.children.enumerated() where i < items.count {
        (child as? ChartLegendEntry)?.setHidden(items[i].isHidden, context)
      }
      return
    }
    let entries: [UIElement] = items.map { item in
      ChartLegendEntry(item) { [weak self] isolate in
        guard let plot = self?.plot, plot.engine.config.interactions.contains(.legendToggle) else { return }
        plot.toggleSeries(item.series, isolate: isolate)
      }
    }
    if let context { self.row.replaceChildren(entries, context) } else { self.row.applyContent(entries) }
  }
}

/// Legend entries in a row, starting a new row where the next would not fit the width offered.
struct ChartLegendFlow: Layout {
  func sizeThatFits(proposal: ProposedSize, subviews: LayoutSubviews, cache: inout Void) -> float2 {
    self.arrange(proposal.width, subviews) { _, _ in }
  }

  func placeSubviews(in bounds: ClipRect, proposal: ProposedSize, subviews: LayoutSubviews, cache: inout Void) {
    _ = self.arrange(bounds.max.x - bounds.min.x, subviews) { index, origin in
      subviews[index].place(at: bounds.min + origin, proposal: .unspecified)
    }
  }

  /// Puts each subview at its ideal size, left to right, wrapping before one that would cross
  /// `width`; returns the size taken.
  private func arrange(_ width: Float?, _ subviews: LayoutSubviews, _ place: (Int, float2) -> Void) -> float2 {
    let limit = width ?? .infinity
    var x: Float = 0, y: Float = 0, rowHeight: Float = 0, widest: Float = 0
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(.unspecified)
      if x > 0, x + size.x > limit + 0.5 {
        y += rowHeight + ChartLegendMetrics.rowSpacing
        x = 0
        rowHeight = 0
      }
      place(index, float2(x, y))
      widest = max(widest, x + size.x)
      x += size.x + ChartLegendMetrics.entrySpacing
      rowHeight = max(rowHeight, size.y)
    }
    return float2(widest, y + rowHeight)
  }
}

/// The legend's sizes: the Charts board's.
public enum ChartLegendMetrics {
  public static let swatch: Float = 8
  public static let spacing: Float = 6
  /// Between entries in a row, and between rows when they wrap.
  public static let entrySpacing: Float = 12
  public static let rowSpacing: Float = 4
  public static let font = TextFont.system(size: 11)
  public static let hiddenOpacity: Float = 0.4
}

/// One legend entry: a round swatch (hollow when its series is hidden) and the series' name.
final class ChartLegendEntry: SingleChildElement {
  private let swatch: ChartSwatch
  private let fade: EffectElement

  init(_ item: ChartLegendItem, toggle: @escaping (Bool) -> Void) {
    let swatch = ChartSwatch(color: item.color, hollow: item.isHidden)
    self.swatch = swatch
    let text = Text(item.name).font(ChartLegendMetrics.font).foregroundColor(.secondaryLabel)
    let content = HStack(spacing: ChartLegendMetrics.spacing) { swatch; text }
    let hit = HittableView(onTap: { input in toggle(input.heldModifiers.contains(.option)) }) { content }
    let fade = hit.opacity(item.isHidden ? ChartLegendMetrics.hiddenOpacity : 1)
    self.fade = fade
    super.init()
    self.applyContent([fade])
  }

  func setHidden(_ hidden: Bool, _ context: UIContext) {
    self.swatch.hollow = hidden
    self.fade.setOpacity(hidden ? ChartLegendMetrics.hiddenOpacity : 1, context, animation: Theme.current.motion.hover)
    context.invalidate(.render)
  }
}

/// A series' round swatch.
final class ChartSwatch: UIRenderableElement {
  let color: float4
  var hollow: Bool
  private var position = float2.zero

  init(color: float4, hollow: Bool) {
    self.color = color
    self.hollow = hollow
    super.init()
  }

  override func mount(_ context: UIContext) { context.registerRenderableView(self) }
  override func unmount(_ context: UIContext) { context.unregisterRenderableView(self) }
  override func sizeThatFits(_ proposal: ProposedSize) -> float2 { float2(repeating: ChartLegendMetrics.swatch) }
  override func calcSize(_ proposal: ProposedSize) -> float2 { float2(repeating: ChartLegendMetrics.swatch) }
  override func getSize() -> float2 { float2(repeating: ChartLegendMetrics.swatch) }
  override func calcPosition(_ position: float2) { self.position = position }
  override var paintBounds: ClipRect? { ClipRect(position: self.position, size: float2(repeating: ChartLegendMetrics.swatch)) }

  override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    let size = ChartLegendMetrics.swatch * effect.scale
    let origin = effect.apply(to: self.position) - renderer.size * 0.5
    var color = self.color
    color.w *= effect.opacity
    renderer.draw(roundedRect: origin, size: float2(repeating: size), radii: float4(repeating: size * 0.5), color: color, strokeWidth: self.hollow ? 1.5 * effect.scale : nil)
  }
}
