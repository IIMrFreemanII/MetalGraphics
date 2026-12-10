import Foundation
import MetalGraphicsCore
import simd

/// What a chart keeps across frames: whether its engine is new. The engine itself (a class,
/// made once per chart) sits in `ImmediateContext.chartEngines` at the same slot.
@usableFromInline
struct ChartSlot: BitwiseCopyable {
  @usableFromInline var fresh = true
  /// The pointer last frame, chart coordinates, to hover again only when it moved.
  @usableFromInline var lastPointer = float2(-1, -1)
  @inlinable init() {}
}

/// A chart node's payload: which engine draws it, or which gauge.
@usableFromInline
struct ChartPayload: BitwiseCopyable {
  @usableFromInline var slot: Int32
  /// 0 a chart, 1 a gauge, 2 a frame strip, 3 a timeline track, 4 a flame graph (the last three
  /// drawn by the `ProfilingEngine` at `slot` of `profilingEngines`).
  @usableFromInline var kind: UInt8
  @usableFromInline var style: ChartGaugeStyle = .radial
  @usableFromInline var value = 0.0
  @usableFromInline var lower = 0.0
  @usableFromInline var upper = 1.0
  @usableFromInline var thresholds = ChartThresholds()
}

/// An immediate chart as automation reaches it: its engine, and a frame asked for when a
/// command changes it.
final class ImmediateChartTarget: ChartAutomationTarget {
  let engine: ChartEngine
  unowned(unsafe) let ui: ImmediateContext

  init(engine: ChartEngine, ui: ImmediateContext) {
    self.engine = engine
    self.ui = ui
  }

  func automationDidChange(_ change: ChartChange) {
    if !change.isEmpty { self.ui.requestFrame() }
  }
}

/// What a chart's marks are recorded into, each frame: `ui.chart("cpu") { c in c.line(cpu) }`.
/// Marks equal to last frame's, over data whose versions have not moved, cost a comparison.
public struct ChartRecorder {
  @usableFromInline unowned(unsafe) let engine: ChartEngine

  @inlinable init(engine: ChartEngine) { self.engine = engine }

  @inlinable
  func add(_ store: ChartSeriesStore, _ kind: ChartMarkKind, series: Int?, color: float4, _ change: (inout ChartMark) -> Void) {
    var mark = ChartMark(kind)
    mark.source = self.engine.add(series: store)
    mark.series = series.map(Int32.init) ?? mark.source
    mark.color = color
    change(&mark)
    self.engine.add(mark)
  }

  /// A line through `store`.
  @inlinable
  public func line(_ store: ChartSeriesStore, series: Int? = nil, color: float4 = .zero, curve: ChartCurve = .linear, width: Float = 1.5) {
    self.add(store, .line, series: series, color: color) { $0.curve = curve; $0.lineWidth = width }
  }

  /// The area under `store`, or stacked on the areas before it.
  @inlinable
  public func area(
    _ store: ChartSeriesStore, series: Int? = nil, color: float4 = .zero, stacking: ChartStacking = .none,
    curve: ChartCurve = .linear, gradient: Bool = false, opacity: Float? = nil
  ) {
    self.add(store, .area, series: series, color: color) {
      $0.stacking = stacking
      $0.curve = curve
      $0.gradient = gradient
      $0.opacity = opacity ?? (stacking == .none ? 0.25 : 0.85)
    }
  }

  /// A bar per point of `store`: per category, or `width` wide on a linear x (a histogram).
  @inlinable
  public func bar(
    _ store: ChartSeriesStore, series: Int? = nil, color: float4 = .zero, stacking: ChartStacking = .none,
    orientation: ChartOrientation = .vertical, width: Double = 0, cornerRadius: Float = ChartMetrics.barCornerRadius
  ) {
    self.add(store, .bar, series: series, color: color) {
      $0.stacking = stacking
      $0.orientation = orientation
      $0.value = width
      $0.cornerRadius = cornerRadius
    }
  }

  /// A dot per point; a bubble when `store` has sizes.
  @inlinable
  public func point(_ store: ChartSeriesStore, series: Int? = nil, color: float4 = .zero, size: Float? = nil, opacity: Float? = nil) {
    let bubble = store.hasSizes
    self.add(store, .point, series: series, color: color) {
      $0.pointSize = size ?? (bubble ? 28 : 6)
      $0.opacity = opacity ?? (bubble ? 0.7 : 1)
    }
  }

  /// A heatmap's cells.
  @inlinable
  public func rect(_ matrix: ChartMatrix, ramp: ChartRamp = .sequential) {
    var mark = ChartMark(.rect)
    mark.source = self.engine.add(matrix: matrix)
    mark.ramp = ramp
    self.engine.add(mark)
  }

  /// A horizontal rule at `y`.
  @inlinable
  public func rule(y: Double, label: String = "", color: float4 = .zero) {
    var mark = ChartMark(.rule)
    mark.value = y
    mark.axis = .y
    mark.lineWidth = 1
    mark.label = label
    mark.color = color
    self.engine.add(mark)
  }

  /// A vertical rule at `x`.
  @inlinable
  public func rule(x: Double, label: String = "", color: float4 = .zero) {
    var mark = ChartMark(.rule)
    mark.value = x
    mark.axis = .x
    mark.lineWidth = 1
    mark.label = label
    mark.color = color
    self.engine.add(mark)
  }

  /// A pie's slices, one per point of `store`; a donut with an `innerRadius`.
  @inlinable
  public func sector(_ store: ChartSeriesStore, innerRadius: Float = 0) {
    self.add(store, .sector, series: 0, color: .zero) { $0.innerRadius = innerRadius }
  }
}

/// What a chart reports this frame.
public struct ChartResponse {
  /// What the pointer (or ←/→) is over.
  public var hovered: ChartHover?
  /// The selected x range, while there is one.
  public var brushed: (lower: Double, upper: Double)?
  /// True on the frame a brush ends or is cleared.
  public var brushChanged = false
  /// The series a legend click hid or showed this frame.
  public var toggled: Int32?
  /// The x domain a zoom or pan set; nil when not zoomed.
  public var zoomed: (lower: Double, upper: Double)?
}

extension ImmediateContext {
  /// The engine of chart `slot`, made the first time (or after the slot was freed).
  @usableFromInline
  func chartEngine(slot: Int32, label: ImText, locale: Locale?, timeZone: TimeZone?) -> ChartEngine {
    let i = Int(slot)
    while self.chartEngines.count <= i { self.chartEngines.append(ChartEngine()) }
    while self.chartTargets.count <= i { self.chartTargets.append(nil) }
    if self.chartSlots.values[slot].fresh {
      self.chartSlots.values[slot].fresh = false
      let engine = ChartEngine(locale: locale ?? .current, timeZone: timeZone ?? .current)
      self.chartEngines[i] = engine
      if let old = self.chartTargets[i] { ChartRegistry.shared.unregister(old) }
      let target = ImmediateChartTarget(engine: engine, ui: self)
      self.chartTargets[i] = target
      ChartRegistry.shared.register(target, title: self.string(label))
    } else {
      if let locale { self.chartEngines[i].formatter.locale = locale }
      if let timeZone { self.chartEngines[i].formatter.timeZone = timeZone }
    }
    return self.chartEngines[i]
  }

  /// A chart: marks over shared scales and axes, its legend's entries hiding and showing series,
  /// hover, zoom, pan, brush and keys as `config.interactions` allow. The same `ChartEngine` the
  /// retained `Chart` draws, so the two match to the pixel. Automation finds it by `label` (or
  /// its `.help`), and the legend's entries by series name.
  ///
  ///     let r = ui.chart("CPU", .frame(height: 180), config: cpuConfig) { c in
  ///       c.area(cpu, gradient: true)
  ///       c.line(cpu, curve: .monotone)
  ///       c.rule(y: 80, label: "limit")
  ///     }
  @discardableResult
  public func chart(
    _ label: ImText, _ style: Style = .none, config: ChartConfig = ChartConfig(),
    locale: Locale? = nil, timeZone: TimeZone? = nil, content: (ChartRecorder) -> Void
  ) -> ChartResponse {
    let id = self.id(label)
    let slot = self.chartSlots.slot(for: id, frame: self.frame)
    let engine = self.chartEngine(slot: slot, label: style.help.isEmpty ? label : style.help, locale: locale, timeZone: timeZone)
    engine.begin()
    content(ChartRecorder(engine: engine))
    var change = engine.end(config: config, now: self.time)
    var response = ChartResponse()

    let legend = config.legend
    var outer = style
    if outer.spec.x.mode == .fit, outer.spec.x.max == .infinity { outer.spec.x.mode = .grow }
    if outer.spec.y.mode == .fit, outer.spec.y.max == .infinity { outer.spec.y = Style.frame(height: ChartPlotDefaults.height).spec.y }
    self.open(.vstack, outer.spacing(ChartPlotDefaults.legendSpacing), align: float2(0, 0.5))
    // Entries wrap into rows at a fixed width, as the retained legend's flow does.
    let legendWidth: Float = outer.spec.x.mode == .fixed ? outer.spec.x.value : .infinity
    if legend == .top { self.chartLegend(engine, id: id, width: legendWidth, &response) }

    // The plot.
    let state = self.interact(id)
    var plotStyle = Style.fill()
    if config.interactions.contains(.zoomX) { plotStyle.flags.insert(.takesWheel) }
    plotStyle.flags.insert(.clips)
    let payload = self.nodes.charts.append(ChartPayload(slot: slot, kind: 0))
    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? label : style.help, role: .image))
    self.append(.chart, plotStyle, id: id, flags: .interactive, payload: payload, interact: state.slot, meta: meta)
    let rect = self.interactions.values[state.slot].rect
    if rect.z > 0, rect.w > 0 { change.formUnion(engine.layout(size: float2(rect.z, rect.w))) }
    let local = self.pointer - float2(rect.x, rect.y)
    let i = self.input
    if state.hovered || state.pressed || state.dragging {
      if i.leftMouseDown, state.hovered {
        if i.clickCount == 2 {
          change.formUnion(engine.resetZoom())
          let brush = engine.setBrush(nil)
          change.formUnion(brush)
          if !brush.isEmpty { response.brushChanged = true }
        } else {
          change.formUnion(engine.dragBegan(at: local, extend: i.shiftPressed))
        }
        _ = self.focusable(id, take: config.interactions.contains(.keyboard))
      }
      if i.leftMouseUp, state.pressed || state.dragging || state.clicked {
        let ended = engine.dragEnded()
        change.formUnion(ended)
        if ended.contains(.brush) { response.brushChanged = true }
      }
      if local != self.chartSlots.values[slot].lastPointer || change.contains(.redraw) {
        self.chartSlots.values[slot].lastPointer = local
        change.formUnion(engine.pointerMoved(to: state.hovered || state.pressed ? local : nil))
      }
      if state.hovered, i.scrollDelta.y != 0 || i.magnification != 0 {
        change.formUnion(engine.scroll(delta: i.scrollDelta.y + i.magnification * 100, at: local))
      }
    } else if engine.hover != nil {
      self.chartSlots.values[slot].lastPointer = float2(-1, -1)
      change.formUnion(engine.pointerMoved(to: nil))
    }
    if config.interactions.contains(.keyboard), self.isFocused(id) {
      engine.isFocused = true
      for p in 0..<min(i.keyPresses.count, 16) {
        let press = i.keyPresses[p]
        guard press.phase.contains(.down) || press.phase.contains(.repeat) else { continue }
        switch press.key {
        case .leftArrow: change.formUnion(engine.moveHover(by: -1))
        case .rightArrow: change.formUnion(engine.moveHover(by: 1))
        case .escape:
          change.formUnion(engine.clearHover())
          let brush = engine.setBrush(nil)
          change.formUnion(brush)
          if !brush.isEmpty { response.brushChanged = true }
        default: break
        }
      }
    } else {
      engine.isFocused = false
    }

    if legend == .bottom { self.chartLegend(engine, id: id, width: legendWidth, &response) }
    self.close()

    if change.contains(.redraw) || engine.isAnimating(at: self.time) { self.wantsFrame = true }
    response.hovered = engine.hover
    response.brushed = engine.brush
    response.zoomed = engine.zoomDomain
    return response
  }

  /// A chart's legend: an entry per series (or slice), its swatch hollow and the entry dimmed
  /// when hidden; a click hides or shows it, ⌥-click shows only it.
  @usableFromInline
  func chartLegend(_ engine: ChartEngine, id: UInt64, width: Float, _ response: inout ChartResponse) {
    let toggles = engine.config.interactions.contains(.legendToggle)
    let count = engine.legendCount
    let font = self.fonts.font(.subheadline)
    let gap: Float = 12
    self.idStack.append(id)
    self.vstack(.spacing(4).alignment(.leading)) {
      var k = 0
      while k < count {
        // The entries that fit this row; at least one.
        var end = k, x: Float = 0
        while end < count {
          let w = ChartPlotDefaults.swatch + 6 + engine.legendNameWidth(end, font: font)
          if end > k, x + w > width + 0.5 { break }
          x += w + gap
          end += 1
        }
        self.hstack(.spacing(gap)) {
          for i in k..<end {
            let item = engine.legendItem(i)
            let r = self.pressable(ImText(item.name), .opacity(item.isHidden ? ChartPlotDefaults.hiddenOpacity : 1).spacing(6)) {
              if item.isHidden {
                self.circle(.clear, .frame(width: ChartPlotDefaults.swatch, height: ChartPlotDefaults.swatch).border(item.color, width: 1.5))
              } else {
                self.circle(item.color, .frame(width: ChartPlotDefaults.swatch, height: ChartPlotDefaults.swatch))
              }
              self.text(ImText(item.name), role: .subheadline, color: .secondaryLabel)
            }
            if r.clicked, toggles {
              _ = engine.toggleSeries(item.series, isolate: self.input.heldModifiers.contains(.option))
              response.toggled = item.series
              self.wantsFrame = true
            }
          }
        }
        k = end
      }
    }
    self.idStack.count -= 1
  }

  /// A small line with no axes, legend or interaction: a trend beside a number.
  public func sparkline(_ label: ImText, _ store: ChartSeriesStore, color: float4 = .chart(0), area: Bool = false, _ style: Style = .none) {
    var s = style
    if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s = s.frame(width: 120) }
    if s.spec.y.mode == .fit, s.spec.y.max == .infinity { s = s.frame(height: 32) }
    self.chart(label, s, config: ChartPlotDefaults.sparkline) { c in
      if area { c.area(store, series: 0, color: color, gradient: true, opacity: 0.35) }
      c.line(store, series: 0, color: color)
    }
  }

  /// A key figure on a card: its title, value and change (▲ success, ▼ destructive) on the
  /// left and, given `spark`, a sparkline of its trend on the right, as the Charts board lays it out.
  public func statTile(_ title: ImText, value: ImText, delta: Double? = nil, spark: ChartSeriesStore? = nil, color: float4 = .chart(0), width: Float = 210) {
    self.hstack(
      .padding(12).spacing(12).alignment(.center).frame(width: width).background(.card).cornerRadius(10).border(.separator, width: 0.5)
    ) {
      self.vstack(.spacing(2).alignment(.leading).fill(.horizontal)) {
        self.text(title, role: .subheadline, color: .secondaryLabel)
        self.text(value, role: .title2, color: .label)
        if let delta {
          self.text(delta >= 0 ? "▲ \(abs(delta), precision: 1)%" : "▼ \(abs(delta), precision: 1)%", role: .footnote, color: delta >= 0 ? .success : .destructive)
        }
      }
      if let spark { self.sparkline(title, spark, color: color, area: true, .frame(width: 72, height: 32)) }
    }
  }

  /// A value in a range: three quarters of a ring, or a track, coloured by the thresholds passed.
  /// Automation finds it by `label`.
  public func gauge(
    _ label: ImText, value: Double, in range: ClosedRange<Double> = 0...1, style gaugeStyle: ChartGaugeStyle = .radial,
    thresholds: ChartThresholds = .none, suffix: String = "", _ style: Style = .none
  ) {
    let id = self.id(label)
    let slot = self.chartSlots.slot(for: id, frame: self.frame)
    let i = Int(slot)
    while self.gaugeRenderers.count <= i { self.gaugeRenderers.append(ChartGaugeRenderer()) }
    let renderer = self.gaugeRenderers[i]
    let key = IDHash.hash(self.arena.pointee.buffer(label), seed: 0)
    if key != renderer.labelKey || renderer.label.isEmpty {
      renderer.labelKey = key
      renderer.label = self.string(label)
    }
    if renderer.suffix != suffix { renderer.suffix = suffix }
    var s = style
    let ideal = ChartGaugeRenderer.idealSize(style: gaugeStyle, width: gaugeStyle == .radial ? 160 : 260)
    if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s = s.frame(width: ideal.x) }
    if s.spec.y.mode == .fit, s.spec.y.max == .infinity { s = s.frame(height: ideal.y) }
    let payload = self.nodes.charts.append(ChartPayload(
      slot: slot, kind: 1, style: gaugeStyle, value: value, lower: range.lowerBound, upper: range.upperBound, thresholds: thresholds
    ))
    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? label : style.help, role: .image))
    self.append(.chart, s, id: id, payload: payload, meta: meta)
  }

  /// Draws chart node `i`: its engine's primitives, or its gauge.
  func drawChart(_ i: Int, _ nodes: Nodes, _ graphics: Graphics2D, position: float2, size: float2, scale: Float, dim: Float) {
    let p = nodes.payload[i]
    guard p >= 0, Int(p) < nodes.charts.count else { return }
    let payload = nodes.charts[p]
    let slot = Int(payload.slot)
    if payload.kind >= 2 {
      guard slot < self.profilingEngines.count, let engine = self.profilingEngines[slot] else { return }
      engine.draw(graphics, origin: position, opacity: dim, scale: scale)
      return
    }
    if payload.kind == 1 {
      guard slot < self.gaugeRenderers.count else { return }
      self.gaugeRenderers[slot].draw(
        graphics, origin: position, size: size, value: payload.value, range: payload.lower...max(payload.upper, payload.lower),
        style: payload.style, thresholds: payload.thresholds, opacity: dim
      )
      return
    }
    guard slot < self.chartEngines.count else { return }
    self.chartEngines[slot].draw(graphics, origin: position, opacity: dim, scale: scale, now: self.time)
  }

  /// What a chart node adds to the frame's hash: its engine's revision, and the clock while it
  /// morphs; a gauge's value.
  func hashChart(_ payload: ChartPayload) -> (UInt64, UInt64) {
    if payload.kind == 1 { return (payload.value.bitPattern, UInt64(payload.style.rawValue) | 1 << 8) }
    let slot = Int(payload.slot)
    if payload.kind >= 2 {
      guard slot < self.profilingEngines.count, let engine = self.profilingEngines[slot] else { return (0, 0) }
      return (engine.revision, UInt64(payload.kind))
    }
    guard slot < self.chartEngines.count else { return (0, 0) }
    let engine = self.chartEngines[slot]
    return (engine.revision, engine.isAnimating(at: self.time) ? self.time.bitPattern : 0)
  }

  /// The engine of the chart labelled `label` this frame (for automation and tests).
  public func chartEngine(labelled label: ImText) -> ChartEngine? {
    let id = self.id(label)
    let slot = self.chartSlots.existing(id)
    guard slot >= 0, Int(slot) < self.chartEngines.count, !self.chartSlots.values[slot].fresh else { return nil }
    return self.chartEngines[Int(slot)]
  }
}

/// `ui.chart`'s defaults: the Charts board's.
public enum ChartPlotDefaults {
  public static let height: Float = 220
  public static let legendSpacing: Float = 8
  public static let swatch: Float = 8
  public static let hiddenOpacity: Float = 0.4

  /// A sparkline's config: no axes, grid, interaction or animation; 2 points of padding.
  public static let sparkline: ChartConfig = {
    var c = ChartConfig()
    c.showsXAxis = false
    c.showsYAxis = false
    c.showsGrid = false
    c.interactions = .none
    c.padding = 2
    c.animationDuration = 0
    return c
  }()
}
