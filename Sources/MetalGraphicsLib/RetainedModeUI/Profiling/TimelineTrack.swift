import simd

/// One thread's zones on a time axis: the zones of `zones` overlapping the visible range
/// (milliseconds) laid over its width, a row of 18 points per depth, the rows 2 points apart, so
/// it is as tall as its deepest visible zone needs. A box is filled in its zone's hue (stronger
/// hovered), outlined in the accent when selected, named when wide enough, and has its duration
/// after the name when wider still. The caller owns the visible range and the selection: a drag
/// or the wheel sideways asks to pan, Option and the wheel (or a pinch) to zoom.
///
/// Drawn by `TimelineTrackEngine`, the engine the immediate `ui.timelineTrack` draws with, so
/// the two match to the pixel.
///
/// ```swift
/// TimelineTrack(zones: zones).visible(start: t0, end: t1).selected(zone)
///   .onSelectZone { zone = $0 }
///   .onPan { t0 += $0; t1 += $0 }
/// ```
public final class TimelineTrack: ProfilingView {
  private let track = TimelineTrackEngine()
  public private(set) var zones: TimelineZones
  public private(set) var visibleStart: Double
  public private(set) var visibleEnd: Double
  public private(set) var selectedZone: Int

  /// Called with the zone a click lands on.
  public var onSelectZone: ((Int) -> Void)?
  public var onDoubleClickZone: ((Int) -> Void)?
  /// Called with the milliseconds to move the visible range by; positive is later.
  public var onPan: ((Double) -> Void)?
  /// Called with the factor to zoom the range by about the time under the pointer (above 1 zooms in).
  public var onZoom: ((_ factor: Double, _ anchor: Double) -> Void)?
  /// Called with the zone under the pointer, nil when it is over none.
  public var onHoverZone: ((Int?) -> Void)?

  private var lastX: Float = 0

  public init(
    zones: TimelineZones = TimelineZones(), visibleStart: Double = 0, visibleEnd: Double = 16, selected: Int = -1,
    label: String = "Timeline track"
  ) {
    self.zones = zones
    self.visibleStart = visibleStart
    self.visibleEnd = visibleEnd
    self.selectedZone = selected
    super.init(label: label)
    self.track.update(zones: zones, visibleStart: visibleStart, visibleEnd: visibleEnd, selected: selected)
  }

  override var profilingEngine: ProfilingEngine { self.track }
  override var idealHeight: Float { self.track.contentHeight }

  /// The engine, for tests and automation.
  public var engine: TimelineTrackEngine { self.track }

  private func apply() {
    let before = self.track.contentHeight
    if self.track.update(zones: self.zones, visibleStart: self.visibleStart, visibleEnd: self.visibleEnd, selected: self.selectedZone) {
      self.invalidate(layout: self.track.contentHeight != before)
    }
  }

  // MARK: Data

  /// Replaces the zones of a live track: one redraw, a layout only when the rows it needs change.
  public func update(zones: TimelineZones) {
    self.zones = zones
    self.apply()
  }

  public func setZones(_ zones: TimelineZones, _ context: UIContext) {
    self.update(zones: zones)
  }

  public func setVisibleStart(_ start: Double, _ context: UIContext) {
    self.visibleStart = start
    self.apply()
  }

  public func setVisibleEnd(_ end: Double, _ context: UIContext) {
    self.visibleEnd = end
    self.apply()
  }

  public func setSelected(_ selected: Int, _ context: UIContext) {
    self.selectedZone = selected
    self.apply()
  }

  // MARK: Modifiers

  /// The time range shown, milliseconds.
  @discardableResult
  public func visible(start: Double, end: Double) -> TimelineTrack {
    self.visibleStart = start
    self.visibleEnd = end
    self.apply()
    return self
  }

  /// The zone outlined, or -1 for none.
  @discardableResult
  public func selected(_ zone: Int) -> TimelineTrack {
    self.selectedZone = zone
    self.apply()
    return self
  }

  /// Its name to automation.
  @discardableResult
  public func label(_ label: String) -> TimelineTrack {
    self.label = label
    return self
  }

  @discardableResult
  public func onSelectZone(_ action: @escaping (Int) -> Void) -> TimelineTrack {
    self.onSelectZone = action
    return self
  }

  @discardableResult
  public func onDoubleClickZone(_ action: @escaping (Int) -> Void) -> TimelineTrack {
    self.onDoubleClickZone = action
    return self
  }

  @discardableResult
  public func onPan(_ action: @escaping (Double) -> Void) -> TimelineTrack {
    self.onPan = action
    return self
  }

  @discardableResult
  public func onZoom(_ action: @escaping (_ factor: Double, _ anchor: Double) -> Void) -> TimelineTrack {
    self.onZoom = action
    return self
  }

  @discardableResult
  public func onHoverZone(_ action: @escaping (Int?) -> Void) -> TimelineTrack {
    self.onHoverZone = action
    return self
  }

  // MARK: Pointer

  override func pointerMoved(_ local: float2?) {
    let zone = local.map { self.track.zone(at: $0) } ?? -1
    let before = self.track.hovered
    if self.track.setHovered(zone) {
      self.invalidate()
      if zone != before { self.onHoverZone?(zone >= 0 ? zone : nil) }
    }
  }

  override func pressBegan(_ local: float2, count: Int) {
    self.lastX = local.x
  }

  override func pressMoved(_ local: float2, from press: float2, dragging: Bool) {
    guard dragging else { return }
    let dx = local.x - self.lastX
    self.lastX = local.x
    guard dx != 0, self.track.isScrollable else { return }
    self.onPan?(self.track.pan(forDeltaX: dx))
  }

  override func pressEnded(_ local: float2, from press: float2, dragged: Bool, count: Int, inside: Bool) {
    guard !dragged, inside else { return }
    let zone = self.track.zone(at: local)
    guard zone >= 0 else { return }
    self.onSelectZone?(zone)
    if count == 2 { self.onDoubleClickZone?(zone) }
  }

  override func scrolled(_ local: float2, _ input: Input) -> Bool {
    guard self.track.isScrollable else { return false }
    let option = input.heldModifiers.contains(.option)
    if option, input.scrollDelta.y != 0 || input.magnification != 0 {
      guard let action = self.onZoom else { return false }
      action(TimelineTrackEngine.zoomFactor(scrollY: input.scrollDelta.y, magnification: input.magnification), self.track.time(atX: local.x))
      return true
    }
    if !option, input.scrollDelta.x != 0, let action = self.onPan {
      action(self.track.pan(forDeltaX: input.scrollDelta.x))
      return true
    }
    return false
  }
}
