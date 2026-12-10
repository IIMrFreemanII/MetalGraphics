import simd

/// A bar per frame, stacked bottom-up by phase: the profiler's frame-time strip. `phases` is
/// frame-major, `phases[f * phaseCount + p]` milliseconds of phase `p` in frame `f`, drawn in
/// `hues[p]`; `kinds[f]` says how frame `f` ended up (idle ones are faint, wakes a dashed
/// outline). The bars shown start at `first`, 7 points apart right of a 40 point gutter that
/// labels the 120 Hz and 60 Hz budgets; a frame over 60 Hz gets a dot above it. Hovering dims the
/// other bars. A click reports a frame, a drag a range of them, the wheel a scroll; the caller
/// owns `first` and the selection and sets them back.
///
/// Drawn by `FrameStripEngine`, the engine the immediate `ui.frameStrip` draws with, so the two
/// match to the pixel. `update(phases:kinds:)` hands it live data with no tree change.
///
/// ```swift
/// FrameStrip(phases: phases, phaseCount: 7, kinds: kinds, hues: hues)
///   .first(first).selected(selected)
///   .onSelectFrame { selected = $0 }
///   .onScrollFrames { first += $0 }
/// ```
public final class FrameStrip: ProfilingView {
  private let strip = FrameStripEngine()
  public private(set) var phases: [Float]
  public private(set) var phaseCount: Int
  public private(set) var kinds: [FrameKind]
  public private(set) var hues: [ThemeHue]
  public private(set) var firstFrame: Int
  public private(set) var selectedFrame: Int
  public private(set) var selectedRange: Range<Int>?
  public private(set) var maxMilliseconds: Float
  /// Its height, 0 to `maxMilliseconds` over it.
  public private(set) var height: Float = ProfilingMetrics.stripHeight

  /// Called with the frame a click lands on.
  public var onSelectFrame: ((Int) -> Void)?
  /// Called with the frames a drag covered, when the button comes up.
  public var onSelectRange: ((Range<Int>) -> Void)?
  /// Called with the whole frames the wheel asks to move the strip by; positive is later.
  public var onScrollFrames: ((Int) -> Void)?
  /// Called with the frame under the pointer, nil when it is over none.
  public var onHoverFrame: ((Int?) -> Void)?

  public init(
    phases: [Float] = [], phaseCount: Int, kinds: [FrameKind] = [], hues: [ThemeHue], first: Int = 0, selected: Int = -1,
    range: Range<Int>? = nil, maxMilliseconds: Float = 20, label: String = "Frame strip"
  ) {
    self.phases = phases
    self.phaseCount = phaseCount
    self.kinds = kinds
    self.hues = hues
    self.firstFrame = first
    self.selectedFrame = selected
    self.selectedRange = range
    self.maxMilliseconds = maxMilliseconds
    super.init(label: label)
    self.apply()
  }

  override var profilingEngine: ProfilingEngine { self.strip }
  override var idealHeight: Float { self.height }
  override var takesProposedHeight: Bool { true }

  /// The engine, for tests and automation.
  public var engine: FrameStripEngine { self.strip }

  private func apply() {
    if self.strip.update(
      phases: self.phases, phaseCount: self.phaseCount, kinds: self.kinds, hues: self.hues, first: self.firstFrame,
      selected: self.selectedFrame, range: self.selectedRange, maxMilliseconds: self.maxMilliseconds)
    {
      self.invalidate()
    }
  }

  // MARK: Data

  /// Replaces the frames of a live strip: one redraw, no tree change.
  public func update(phases: [Float], kinds: [FrameKind]) {
    self.phases = phases
    self.kinds = kinds
    self.apply()
  }

  public func setPhases(_ phases: [Float], _ context: UIContext) {
    self.phases = phases
    self.apply()
  }

  public func setKinds(_ kinds: [FrameKind], _ context: UIContext) {
    self.kinds = kinds
    self.apply()
  }

  public func setFirst(_ first: Int, _ context: UIContext) {
    self.firstFrame = first
    self.apply()
  }

  public func setSelected(_ selected: Int, _ context: UIContext) {
    self.selectedFrame = selected
    self.apply()
  }

  public func setRange(_ range: Range<Int>?, _ context: UIContext) {
    self.selectedRange = range
    self.apply()
  }

  public func setMaxMilliseconds(_ milliseconds: Float, _ context: UIContext) {
    self.maxMilliseconds = milliseconds
    self.apply()
  }

  // MARK: Modifiers

  /// The frame the first bar shows.
  @discardableResult
  public func first(_ frame: Int) -> FrameStrip {
    self.firstFrame = frame
    self.apply()
    return self
  }

  /// The frame outlined, or -1 for none.
  @discardableResult
  public func selected(_ frame: Int) -> FrameStrip {
    self.selectedFrame = frame
    self.apply()
    return self
  }

  /// The range of frames shaded, or nil for none.
  @discardableResult
  public func range(_ range: Range<Int>?) -> FrameStrip {
    self.selectedRange = range
    self.apply()
    return self
  }

  /// What a full-height bar means.
  @discardableResult
  public func maxMilliseconds(_ milliseconds: Float) -> FrameStrip {
    self.maxMilliseconds = milliseconds
    self.apply()
    return self
  }

  /// How tall the strip is when nothing proposes a height.
  @discardableResult
  public func stripHeight(_ height: Float) -> FrameStrip {
    guard height != self.height else { return self }
    self.height = height
    self.invalidate(layout: true)
    return self
  }

  /// Its name to automation.
  @discardableResult
  public func label(_ label: String) -> FrameStrip {
    self.label = label
    return self
  }

  @discardableResult
  public func onSelectFrame(_ action: @escaping (Int) -> Void) -> FrameStrip {
    self.onSelectFrame = action
    return self
  }

  @discardableResult
  public func onSelectRange(_ action: @escaping (Range<Int>) -> Void) -> FrameStrip {
    self.onSelectRange = action
    return self
  }

  @discardableResult
  public func onScrollFrames(_ action: @escaping (Int) -> Void) -> FrameStrip {
    self.onScrollFrames = action
    return self
  }

  @discardableResult
  public func onHoverFrame(_ action: @escaping (Int?) -> Void) -> FrameStrip {
    self.onHoverFrame = action
    return self
  }

  // MARK: Pointer

  override func pointerMoved(_ local: float2?) {
    let frame = local.map { self.strip.frame(atX: $0.x, clamped: false) } ?? -1
    let before = self.strip.hovered
    if self.strip.setHovered(frame) {
      self.invalidate()
      if frame != before { self.onHoverFrame?(frame >= 0 ? frame : nil) }
    }
  }

  override func pressMoved(_ local: float2, from press: float2, dragging: Bool) {
    guard dragging else { return }
    if self.strip.setDragRange(self.strip.dragRange(pressX: press.x, x: local.x)) { self.invalidate() }
  }

  override func pressEnded(_ local: float2, from press: float2, dragged: Bool, count: Int, inside: Bool) {
    if dragged {
      let range = self.strip.dragRange(pressX: press.x, x: local.x)
      if self.strip.setDragRange(nil) { self.invalidate() }
      if let range { self.onSelectRange?(range) }
    } else if inside {
      let frame = self.strip.frame(atX: local.x, clamped: false)
      if frame >= 0 { self.onSelectFrame?(frame) }
    }
  }

  override func scrolled(_ local: float2, _ input: Input) -> Bool {
    guard let action = self.onScrollFrames, input.scrollDelta != .zero else { return false }
    action(FrameStripEngine.scrollFrames(input.scrollDelta))
    return true
  }
}
