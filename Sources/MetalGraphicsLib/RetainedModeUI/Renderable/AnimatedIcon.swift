import simd

/// One of the design system's animated glyphs (`AnimatedGlyph`), drawn and played as the Claude
/// Design template "Animated icons" plays its `<mg-anim-icon>`: in its own box, the size of the
/// static icon at scale 1, in the foreground colour.
///
///     ListRow("Sources", content: {
///       AnimatedIcon(.chevronRight, active: isOpen).foregroundColor(.secondaryLabel)
///       AnimatedIcon(.folder, active: isOpen).foregroundColor(.hue(.folder))
///     })
///
/// Its host is the nearest `HittableView` around it: the row, button or link it sits in. The
/// host's hover plays a one-shot as the pointer enters and holds a pose while it stays; its press
/// squashes the glyph; `active` holds an end state (nil leaves it unset: the checkmark drawn,
/// sort unsorted); `loop` repeats a motion; `mount` plays an entrance as it appears. Not in
/// SwiftUI; mirrors the web design system's `AnimatedIcon`.
///
/// The glyph's CSS is evaluated as a browser would: when its state changes the matching rules
/// give each part new values, a changed value moves by its transition, and an animation plays
/// over it. Its shapes are baked once per window and shared by every icon in it; a frame draws
/// one vector item per shape, moved by its part's transform. It renders only while something
/// moves: a finished motion stops drawing, and the spinner and loops, which go on for as long as
/// they are shown, step on timed wakes at 30 Hz instead of keeping the display link running.
///
/// What plays is the core's `AnimatedGlyphPlayer`; this element follows its host, lays out and
/// schedules the player's wakes.
public final class AnimatedIcon: UIRenderableElement, HostFollower, WakeTarget {
  /// What its host does to it.
  public typealias Trigger = AnimatedGlyphTrigger

  private var player: AnimatedGlyphPlayer

  public internal(set) var glyph: AnimatedGlyph {
    get { self.player.glyph }
    set { self.player.setGlyph(newValue, now: self.player.now) }
  }
  public internal(set) var trigger: Trigger {
    get { self.player.trigger }
    set { self.player.trigger = newValue }
  }
  /// Its state: `true` or `false`, or nil for none (the template's absent `active`).
  public internal(set) var active: Bool? {
    get { self.player.active }
    set { self.player.setActiveAtRest(newValue) }
  }
  public var isLooping: Bool { self.player.isLooping }
  /// Whether it plays its entrance when it mounts.
  public internal(set) var playsMount: Bool {
    get { self.player.playsMount }
    set { self.player.playsMount = newValue }
  }
  /// The glyph's colour: a role or a hue. The inherited text colour, else `.label`, when nil.
  public internal(set) var color: float4? = nil
  /// Its size is its glyph's box times this; 1 draws it at the static icon's size.
  public internal(set) var scale: Float = 1
  /// When set, the scale that fits the box's longer side to this many points.
  public internal(set) var iconSize: Float? = nil
  /// How fast it plays: 0.5 is the template's `--mgi-t: 2`.
  public internal(set) var speed: Float {
    get { self.player.speed }
    set { self.player.setSpeed(newValue) }
  }
  /// Colours for the parts the page may colour (a split's fill, the bell's badge…).
  public internal(set) var tints = GlyphTints()

  public var position = float2()
  public var size = float2()

  /// Whether its box is `active`-true, for a caller that toggles it.
  public var isOn: Bool { self.active == true }

  private var clockBase: Double = 0

  private weak var host: HittableView? = nil
  private weak var context: UIContext? = nil

  public init(_ glyph: AnimatedGlyph, trigger: Trigger = .hover, active: Bool? = nil, loop: Bool = false, mount: Bool = false) {
    self.player = AnimatedGlyphPlayer(
      glyph, trigger: trigger, active: active, loop: loop, playsMount: mount, now: 0, isLive: false
    )
    super.init()
  }

  /// The animated glyph of a static `ThemeIcon`: what a component that took one draws.
  public convenience init(icon: ThemeIcon, trigger: Trigger = .hover, active: Bool? = nil) {
    self.init(AnimatedGlyph(icon), trigger: trigger, active: active)
  }

  // MARK: - Element

  public override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
    self.context = context
    self.player.mount(now: context.clock())
    self.attachHost()
    if self.playsMount { self.pulsed(self.player.playEntrance(now: context.clock()), context) }
    self.runClock(context)
  }

  public override func unmount(_ context: UIContext) {
    self.detachHost()
    context.cancelWake(for: self)
    context.animator.cancel(self, .progress)
    self.player.unmount()
    context.unregisterRenderableView(self)
    self.context = nil
  }

  private var naturalSize: float2 {
    let box = self.player.naturalBox
    let scale = self.iconSize.map { $0 / max(box.x, box.y) } ?? self.scale
    return box * scale
  }

  public override func getSize() -> float2 { self.size }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 { self.naturalSize }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = self.naturalSize
    return self.size
  }

  public override func calcPosition(_ position: float2) {
    self.position = position
  }

  // MARK: - Host

  /// The view whose hover plays it when that is not the nearest one around it: a dock tab's
  /// icon follows the tab's press area, a sibling. Set before it mounts.
  weak var explicitHost: HittableView? = nil

  var wantsPointer: Bool { self.player.wantsPointer }

  private func attachHost() {
    guard self.trigger != .none, let host = self.explicitHost ?? self.nearestAncestor(HittableView.self) else { return }
    self.host = host
    host.addFollower(self)
    self.player.hostPressed = host.isPressed || host.isPointerDown
    if host.isHovered, let context { self.hostChanged(hovered: true, pressed: host.isPressed, context) }
  }

  private func detachHost() {
    self.host?.removeFollower(self)
    self.host = nil
  }

  func hostChanged(hovered: Bool, pressed: Bool) {
    guard self.mounted, let context else { return }
    self.hostChanged(hovered: hovered, pressed: pressed, context)
  }

  private func hostChanged(hovered: Bool, pressed: Bool, _ context: UIContext) {
    self.pulsed(self.player.setHost(hovered: hovered, pressed: pressed, now: context.clock()), context)
  }

  func hostPointerMoved(_ point: float2) {
    guard self.player.wantsPointer, self.mounted, let context, self.size.x > 0 else { return }
    let center = self.position + self.size * 0.5
    let unit = float2((point.x - center.x) / (self.size.x * 1.2), (point.y - center.y) / (self.size.y * 1.2))
    if self.player.setPointer(unit, now: context.clock()) { context.invalidate() }
    self.runClock(context)
  }

  // MARK: - Wakes and the clock

  /// After a change to the player: redraw when anything it draws changed, and ask for the next
  /// pulse's end and for the clock.
  private func pulsed(_ changed: Bool, _ context: UIContext) {
    if changed { context.invalidate() }
    self.scheduleWake(context)
    self.runClock(context)
  }

  /// Asks for the next pulse's end or loop frame, whichever comes first; none when neither is due.
  private func scheduleWake(_ context: UIContext) {
    guard self.mounted else { return }
    if let next = self.player.armWake() {
      context.requestWake(at: next, for: self)
    } else {
      context.cancelWake(for: self)
    }
  }

  public func wake(_ context: UIContext, now: Double) {
    let (redraw, restyled) = self.player.advance(to: now)
    if redraw { context.invalidate() }
    if restyled { self.runClock(context) }
    self.scheduleWake(context)
  }

  /// Keeps frames coming, and `now` current, until every finite motion has finished; loops go on
  /// by wakes.
  private func runClock(_ context: UIContext) {
    guard self.mounted else { return }
    self.scheduleWake(context)
    let settles = self.player.settlesAt
    guard settles > self.player.now else {
      context.animator.cancel(self, .progress)
      return
    }
    self.clockBase = self.player.now
    let length = Float(settles - self.player.now)
    context.animator.run(
      self, .progress, from: Float(0).packed, to: length.packed, .linear(length), context,
      restart: true, group: nil,
      apply: { element, value, context in
        let icon = unsafeDowncast(element, to: AnimatedIcon.self)
        icon.player.now = icon.clockBase + Double(value.x)
        context.invalidate()
      },
      completion: nil
    )
    context.invalidate()
  }

  // MARK: - Drawing

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, self.size.x > 0 else { return }
    let topLeft = effect.apply(to: self.position) - renderer.size * 0.5
    let extent = self.size * effect.scale
    let base = self.color ?? renderer.textForeground ?? .label
    self.player.draw(
      in: renderer, topLeft: topLeft, extent: extent, color: base, tints: self.tints, opacity: effect.opacity
    )
  }

  /// Draws a glyph with no motion, at rest or in its end state, where no element can hold it: a
  /// code editor's fold marks, drawn line by line. `topLeft` is window centered, in points;
  /// `size` fits its box's longer side. Its pose is worked out once per window.
  static func draw(
    _ glyph: AnimatedGlyph, active: Bool?, in renderer: Graphics2D, topLeft: float2, size: Float,
    color: float4, opacity: Float = 1
  ) {
    renderer.draw(animatedGlyph: glyph, active: active, topLeft: topLeft, size: size, color: color, opacity: opacity)
  }

  /// The part's transform about its origin, as a map of box units; nil when it does not move.
  static func affine(_ t: GlyphTransform, origin: float2) -> (linear: float2x2, translation: float2)? {
    AnimatedGlyphPlayer.affine(t, origin: origin)
  }

  // MARK: - Modifiers

  /// Its colour: a role or a hue. Sets this icon and returns it.
  public func foregroundColor(_ color: float4) -> Self {
    self.color = color
    return self
  }

  /// Its size is its box times `scale`. Sets this icon and returns it.
  public func scale(_ scale: Float) -> Self {
    self.scale = scale
    self.iconSize = nil
    return self
  }

  /// Fits its box's longer side to `size` points. Sets this icon and returns it.
  public func iconSize(_ size: Float) -> Self {
    self.iconSize = size
    return self
  }

  /// How fast it plays. Sets this icon and returns it.
  public func speed(_ speed: Float) -> Self {
    self.speed = speed
    return self
  }

  /// A colour for the parts the page may colour. Sets this icon and returns it.
  public func tint(_ tint: GlyphTint, _ color: float4) -> Self {
    self.tints[tint] = color
    return self
  }

  /// Loops its motion. Sets this icon and returns it.
  public func loop(_ loop: Bool = true) -> Self {
    self.player.setLoopAtRest(loop)
    return self
  }

  /// Plays its entrance when it mounts. Sets this icon and returns it.
  public func mountAnimation(_ plays: Bool = true) -> Self {
    self.playsMount = plays
    return self
  }

  // MARK: - Setters

  public func setGlyph(_ glyph: AnimatedGlyph, _ context: UIContext, animation: UIAnimation? = nil) {
    guard glyph != self.glyph else { return }
    let wasHost = self.host != nil
    self.detachHost()
    self.player.setGlyph(glyph, now: context.clock())
    if wasHost, self.mounted { self.attachHost() }
    self.runClock(context)
    context.invalidate(.layout)
  }

  public func setTrigger(_ trigger: Trigger, _ context: UIContext, animation: UIAnimation? = nil) {
    guard trigger != self.trigger else { return }
    self.detachHost()
    self.trigger = trigger
    if self.mounted { self.attachHost() }
    if trigger == .loop { self.setLoop(true, context) }
  }

  public func setActive(_ active: Bool?, _ context: UIContext, animation: UIAnimation? = nil) {
    guard active != self.active else { return }
    let changed = self.player.setActive(active, now: context.clock())
    guard self.mounted else { return }
    self.pulsed(changed, context)
  }

  public func setLoop(_ loop: Bool, _ context: UIContext, animation: UIAnimation? = nil) {
    guard loop != self.isLooping else { return }
    if self.player.setLoop(loop, now: context.clock()) { context.invalidate() }
    self.runClock(context)
  }

  /// Plays its entrance again: the template's `replay`.
  public func replay(_ context: UIContext) {
    guard self.mounted else { return }
    self.pulsed(self.player.replay(now: context.clock()), context)
  }

  public func setForegroundColor(_ value: float4, _ context: UIContext, animation: UIAnimation? = nil) {
    context.animator.set(self, .color, from: self.color ?? value, to: value, animation, context) { element, value, context in
      unsafeDowncast(element, to: AnimatedIcon.self).color = float4(packed: value)
      context.invalidate()
    }
  }

  public func setScale(_ value: Float, _ context: UIContext, animation: UIAnimation? = nil) {
    guard value != self.scale || self.iconSize != nil else { return }
    self.scale = value
    self.iconSize = nil
    context.invalidate(.layout, animation: animation)
  }

  public func setIconSize(_ value: Float, _ context: UIContext, animation: UIAnimation? = nil) {
    guard value != self.iconSize else { return }
    self.iconSize = value
    context.invalidate(.layout, animation: animation)
  }

  public func setSpeed(_ value: Float, _ context: UIContext, animation: UIAnimation? = nil) {
    self.speed = value
  }

  public func setTint(_ tint: GlyphTint, _ value: float4, _ context: UIContext) {
    guard self.tints[tint] != value else { return }
    self.tints[tint] = value
    context.invalidate()
  }

  /// Gives every part its values under the current flags, snapped: a change made before it
  /// mounts, when there is no clock to move by.
  func restyleAtRest() {
    self.player.restyleAtRest()
  }

  // MARK: - For tests

  /// Whether anything is moving: a transition, an animation, the morph.
  var isMoving: Bool { self.player.isMoving }

  /// Whether the host's hover pose is held.
  var isHovering: Bool { self.player.isHovering }
  var isPressedDown: Bool { self.player.isPressedDown }
}
