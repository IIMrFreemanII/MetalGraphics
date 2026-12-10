import AppKit
import Foundation
import GameController
import MetalGraphicsCore
import simd

// The profiler's three data widgets: a strip of frames stacked by phase, one thread's zones on a
// time axis, and a flame graph of aggregated zones. Each is one node drawn by an engine of
// `MetalGraphicsCore/Profiling` (`FrameStripEngine`, `TimelineTrackEngine`, `FlameGraphEngine`),
// the one the retained `FrameStrip`, `TimelineTrack` and `FlameGraph` draw with, so the two UIs
// match to the pixel. They keep no state of their own but the engine: hover, click, drag and
// wheel are read from the pointer against the rect the node had last frame, with the geometry the
// engine draws by, and the caller owns what is shown (the first frame, the visible time range)
// and applies the result.

extension ImmediateContext {
  /// Whether Option is held: what turns the wheel into a zoom.
  var optionHeld: Bool {
    let input = self.input
    return input.heldModifiers.contains(.option) || input.keysPressed.contains(.leftAlt) || input.keysPressed.contains(.rightAlt)
  }

  /// The engine of the profiling widget in chart slot `slot`, made the first time (or after the
  /// slot was freed).
  func profilingEngine<E: ProfilingEngine>(slot: Int32, _ make: () -> E) -> E {
    let i = Int(slot)
    while self.profilingEngines.count <= i { self.profilingEngines.append(nil) }
    if self.chartSlots.values[slot].fresh || !(self.profilingEngines[i] is E) {
      self.chartSlots.values[slot].fresh = false
      self.profilingEngines[i] = make()
    }
    return unsafeDowncast(self.profilingEngines[i]!, to: E.self)
  }

  /// Opens the stack a profiling widget is in, `height` tall, and records its node, the one that
  /// takes the pointer: a chart node of `kind` 2 (frame strip), 3 (timeline) or 4 (flame graph),
  /// drawn by the engine in `slot`. Closes the stack.
  @inline(__always)
  func profilingSurface(
    _ label: ImText, id: UInt64, interaction: Interaction, style: Style, height: Float, slot: Int32, kind: UInt8, takesWheel: Bool
  ) {
    var outer = Self.flexible(style)
    outer.spec.y.mode = .fixed
    outer.spec.y.value = height
    outer.flags.insert(.clips)
    self.open(.zstack, outer, align: float2(0, 0))
    var s = Style.fill()
    if takesWheel { s.flags.insert(.takesWheel) }
    let payload = self.nodes.charts.append(ChartPayload(slot: slot, kind: kind))
    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? label : style.help, role: .image))
    self.append(.chart, s, id: id, flags: .interactive, payload: payload, interact: interaction.slot, meta: meta)
    self.close()
  }

  // MARK: Frame strip

  /// A bar per frame, stacked bottom-up by phase: the profiler's frame-time strip. `phases` is
  /// frame-major, `phases[f * phaseCount + p]` milliseconds of phase `p` in frame `f`, drawn in
  /// `hues[p]`; `kinds[f]` says how frame `f` ended up (idle ones are faint, wakes a dashed
  /// outline). The bars shown start at frame `first`, 7 points apart right of a 40 point gutter
  /// that labels the 120 Hz and 60 Hz budgets (dashed rules, drawn as short segments); a frame
  /// over 60 Hz gets a dot above it. Hovering dims the other bars. A drag selects frames
  /// (`range` of the result), the wheel asks to scroll (`scroll`); the caller changes `first`.
  /// Height maps 0 to `maxMilliseconds`. Drawn by `FrameStripEngine`, as the retained `FrameStrip`.
  ///
  ///     let r = ui.frameStrip("Frames", phases: p, phaseCount: 7, kinds: k, hues: hues, first: first, selected: sel)
  ///     if r.clicked >= 0 { sel = r.clicked }
  ///     first += r.scroll
  @discardableResult
  public func frameStrip(
    _ label: ImText, phases: [Float], phaseCount: Int, kinds: [FrameKind], hues: [ThemeHue], first: Int = 0, selected: Int = -1,
    range: Range<Int>? = nil, maxMilliseconds: Float = 20, height: Float = 64, _ style: Style = Style()
  ) -> FrameStripResult {
    let id = self.id(label)
    let state = self.interact(id)
    let rect = self.interactions.values[state.slot].rect
    let width = rect.z
    let h = style.spec.y.mode == .fixed ? style.spec.y.value : height
    if width <= 0 { self.wantsFrame = true }
    let slot = self.chartSlots.slot(for: id, frame: self.frame)
    let engine = self.profilingEngine(slot: slot) { FrameStripEngine() }
    engine.update(
      phases: phases, phaseCount: phaseCount, kinds: kinds, hues: hues, first: first, selected: selected, range: range,
      maxMilliseconds: maxMilliseconds)
    engine.layout(size: float2(max(width, 0), h))
    let local = self.pointer - float2(rect.x, rect.y)

    var result = FrameStripResult()
    if state.hovered { result.hovered = engine.frame(atX: local.x, clamped: false) }
    if state.clicked { result.clicked = engine.frame(atX: local.x, clamped: false) }
    // A drag-selection: from where the button went down to where the pointer is.
    var dragRange: Range<Int>?
    if state.dragging || state.dragEnded {
      dragRange = engine.dragRange(pressX: self.interactions.values[state.slot].pressPoint.x - rect.x, x: local.x)
      if state.dragEnded { result.range = dragRange }
    }
    if state.hovered, self.input.scrollDelta != .zero { result.scroll = FrameStripEngine.scrollFrames(self.input.scrollDelta) }
    engine.setHovered(result.hovered)
    engine.setDragRange(dragRange)
    self.profilingSurface(label, id: id, interaction: state, style: style, height: h, slot: slot, kind: 2, takesWheel: true)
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
  /// Drawn by `TimelineTrackEngine`, as the retained `TimelineTrack`.
  ///
  ///     let r = ui.timelineTrack("Main", zones: zones, visibleStart: t0, visibleEnd: t1)
  ///     t0 += r.pan; t1 += r.pan
  @discardableResult
  public func timelineTrack(
    _ label: ImText, zones: TimelineZones, visibleStart: Double, visibleEnd: Double, selected: Int = -1, _ style: Style = Style()
  ) -> TimelineResult {
    let id = self.id(label)
    let state = self.interact(id)
    let rect = self.interactions.values[state.slot].rect
    let width = rect.z
    if width <= 0 { self.wantsFrame = true }
    let slot = self.chartSlots.slot(for: id, frame: self.frame)
    let engine = self.profilingEngine(slot: slot) { TimelineTrackEngine() }
    engine.update(zones: zones, visibleStart: visibleStart, visibleEnd: visibleEnd, selected: selected)
    let h = style.spec.y.mode == .fixed ? style.spec.y.value : engine.contentHeight
    engine.layout(size: float2(max(width, 0), h))
    let local = self.pointer - float2(rect.x, rect.y)

    var result = TimelineResult()
    var hovered = -1
    if state.hovered || state.clicked { hovered = engine.zone(at: local) }
    result.hovered = hovered
    if state.clicked { result.clicked = hovered }
    if state.doubleClicked { result.doubleClicked = hovered }
    if engine.isScrollable {
      let input = self.input
      if state.dragging { result.pan += engine.pan(forDeltaX: input.mouseDelta.x) }
      if state.hovered {
        let option = self.optionHeld
        if option, input.scrollDelta.y != 0 || input.magnification != 0 {
          result.zoom = TimelineTrackEngine.zoomFactor(scrollY: input.scrollDelta.y, magnification: input.magnification)
          result.zoomAnchor = engine.time(atX: local.x)
        } else if !option, input.scrollDelta.x != 0 {
          result.pan += engine.pan(forDeltaX: input.scrollDelta.x)
        }
      }
    }
    engine.setHovered(hovered)
    self.profilingSurface(label, id: id, interaction: state, style: style, height: h, slot: slot, kind: 3, takesWheel: true)
    return result
  }

  // MARK: Flame graph

  /// An icicle of aggregated zones: a box per node, `depth` rows down from the top, spanning
  /// `x0` to `x1` of the width, drawn and labelled as the track's boxes are (the `detail` text,
  /// a duration, after the name in a wide one). As tall as its deepest node needs. Costs the
  /// nodes when they or the width change. Drawn by `FlameGraphEngine`, as the retained `FlameGraph`.
  @discardableResult
  public func flameGraph(_ label: ImText, nodes: FlameNodes, selected: Int = -1, _ style: Style = Style()) -> FlameResult {
    let id = self.id(label)
    let state = self.interact(id)
    let rect = self.interactions.values[state.slot].rect
    let width = rect.z
    if width <= 0 { self.wantsFrame = true }
    let slot = self.chartSlots.slot(for: id, frame: self.frame)
    let engine = self.profilingEngine(slot: slot) { FlameGraphEngine() }
    engine.update(nodes: nodes, selected: selected)
    let h = style.spec.y.mode == .fixed ? style.spec.y.value : engine.contentHeight
    engine.layout(size: float2(max(width, 0), h))
    let local = self.pointer - float2(rect.x, rect.y)

    var hovered = -1
    if width > 0, state.hovered || state.clicked { hovered = engine.node(at: local) }
    var result = FlameResult(hovered: hovered)
    if state.clicked { result.clicked = hovered }
    if state.doubleClicked { result.doubleClicked = hovered }
    engine.setHovered(hovered)
    self.profilingSurface(label, id: id, interaction: state, style: style, height: h, slot: slot, kind: 4, takesWheel: false)
    return result
  }
}
