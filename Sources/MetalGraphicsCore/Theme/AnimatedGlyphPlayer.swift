import simd

/// What its host does to an animated glyph.
public enum AnimatedGlyphTrigger: String, CaseIterable, Sendable {
  /// The host's hover and press (the default).
  case hover
  /// The same, and a click on the host toggles `active`.
  case click
  /// Kept for `active`-driven icons: the same as `hover`, whose hover and press still play.
  case active
  /// The same as `hover`, looping.
  case loop
  /// Nothing from the host: only `active`, `loop` and `mount`.
  case none
}

/// Plays one of the design system's animated glyphs (`AnimatedGlyph`) as the Claude Design
/// template "Animated icons" plays its `<mg-anim-icon>`, with no element and no context: a UI
/// owns one per icon, tells it what its host does and what time it is, and asks it to draw.
///
/// The glyph's CSS is evaluated as a browser would: when its state changes the matching rules
/// give each part new values, a changed value moves by its transition, and an animation plays
/// over it. Its shapes are baked once per window (`Graphics2D`'s glyph cache) and shared by
/// every player in it; a draw issues one vector item per shape, moved by its part's transform.
///
/// The clock is the caller's: every mutating call takes `now`, in seconds on any clock that
/// only moves forward. While `isMoving` the caller redraws every frame; a loop, which never
/// settles, steps at 30 Hz instead, on wakes the caller asks for at `nextWake` and delivers
/// with `advance(to:)`. A player holds the morph paths of its glyph, baked into the window it
/// last drew in: give them back with `release()` when it goes.
public struct AnimatedGlyphPlayer {
  public private(set) var glyph: AnimatedGlyph
  public var trigger: AnimatedGlyphTrigger
  /// Its state: `true` or `false`, or nil for none (the template's absent `active`).
  public private(set) var active: Bool?
  public private(set) var isLooping: Bool
  /// Whether it plays its entrance when it goes live.
  public var playsMount: Bool
  /// How fast it plays: 0.5 is the template's `--mgi-t: 2`.
  public private(set) var speed: Float
  /// Whether it is on screen: a change made while it is not snaps, as there is no clock to move
  /// by, and `replay` does nothing.
  public package(set) var isLive: Bool

  // MARK: State: the template's `data-*` flags

  package var flags = [Bool](repeating: false, count: GlyphFlag.allCases.count)
  /// `data-to`'s value while its pulse lasts.
  private var toValue: String? = nil
  /// When each pulsed flag (`hover`, `to`, `mount`) comes off, in clock seconds.
  private var pulseEnds = [Double?](repeating: nil, count: GlyphFlag.allCases.count)
  /// The eye's pupil offset, in box units.
  private var pointerOffset = SIMD2<Float>(0, 0)
  /// Whether the host's press was down at its last report: a press let go over it is a click.
  package var hostPressed = false

  // MARK: Per part

  package private(set) var style: AnimatedGlyphStyle
  package var computed: [PartStyle] = []
  /// Running transitions, `part * 4 + property`.
  private var transitions: [Transition?] = []
  /// Each part's animation and when it started.
  private var animations: [(animation: GlyphAnimation, start: Double)?] = []
  /// Where each part is this frame; reused.
  package var poses: [GlyphPose] = []

  /// The clock's time as of the last call.
  package var now: Double

  /// The play/pause morph: a spring the template drives by hand.
  package var morph = MorphSpring()
  package var morphPaths: [Int: VectorPath] = [:]

  /// Seconds between a loop's frames. A loop runs for as long as it is shown (the spinner
  /// always), so it steps on timed wakes rather than keep its window's display link running.
  public static let loopFrameInterval: Double = 1.0 / 30
  private var nextLoopFrame: Double? = nil

  /// `isLive: false` is for an owner that goes live later, with `mount(now:)`.
  public init(
    _ glyph: AnimatedGlyph, trigger: AnimatedGlyphTrigger = .hover, active: Bool? = nil, loop: Bool = false,
    speed: Float = 1, playsMount: Bool = false, now: Double, isLive: Bool = true
  ) {
    self.glyph = glyph
    self.trigger = trigger
    self.active = active
    self.isLooping = loop || trigger == .loop
    self.speed = speed
    self.playsMount = playsMount
    self.isLive = isLive
    self.now = now
    self.style = glyph.style
    self.reset()
    if isLive, playsMount { _ = self.pulse(.mount, now: now) }
  }

  // MARK: - Reading

  /// Whether any part is pointer-driven: the eye's pupil. Then the host reports `setPointer`.
  public var wantsPointer: Bool { self.style.pointerReach != nil }

  /// The glyph's box in points at scale 1.
  public var naturalBox: float2 { self.glyph.box }

  /// Whether anything is moving: a transition, an animation, the morph, a loop.
  public var isMoving: Bool { self.settlesAt > self.now || self.hasLoop }

  /// When every finite motion running now has finished.
  public var settlesAt: Double {
    var end = self.now
    for t in self.transitions { if let t { end = max(end, t.end) } }
    let rate = Double(max(self.speed, 0.05))
    for a in self.animations {
      guard let (animation, start) = a, !animation.iterations.isInfinite else { continue }
      end = max(end, start + Double(animation.delay + animation.duration * animation.iterations) / rate)
    }
    if self.style.hasMorph { end = max(end, self.morph.settlesAt) }
    return end
  }

  /// The next pulse's end or loop frame, whichever comes first; nil when neither is due.
  public var nextWake: Double? {
    var next: Double? = nil
    for end in self.pulseEnds { if let end { next = min(next ?? end, end) } }
    if self.hasLoop {
      let frame = self.nextLoopFrame ?? self.now + Self.loopFrameInterval
      next = min(next ?? frame, frame)
    }
    return next
  }

  /// Whether the host's hover pose is held.
  public var isHovering: Bool { self.flags[GlyphFlag.hovering.rawValue] }
  public var isPressedDown: Bool { self.flags[GlyphFlag.press.rawValue] }

  /// Whether an animation that never ends is running: a loop, the spinner.
  package var hasLoop: Bool {
    self.animations.contains { $0?.animation.iterations.isInfinite == true }
  }

  // MARK: - Going live

  /// Goes live at `now`. Call `playEntrance` after the host is followed.
  public mutating func mount(now: Double) {
    self.isLive = true
    self.now = now
  }

  /// Plays the entrance, when `playsMount`.
  @discardableResult
  public mutating func playEntrance(now: Double) -> Bool {
    guard self.playsMount else { return false }
    return self.pulse(.mount, now: now)
  }

  /// Goes off screen: pulses end, the poses snap to rest and the morph paths give their tiles
  /// back.
  public mutating func unmount() {
    self.nextLoopFrame = nil
    for flag in [GlyphFlag.hover, .hovering, .press, .to, .mount] { self.flags[flag.rawValue] = false }
    self.pulseEnds = self.pulseEnds.map { _ in nil }
    self.toValue = nil
    self.restyle(animate: false)
    self.release()
    self.isLive = false
  }

  /// Gives the baked morph paths back to the window.
  public mutating func release() {
    for path in self.morphPaths.values { path.releaseBake() }
    self.morphPaths.removeAll()
  }

  // MARK: - Input

  /// What its host does now. Returns whether anything it draws changed.
  @discardableResult
  public mutating func setHost(hovered: Bool, pressed: Bool, now: Double) -> Bool {
    self.now = now
    // Nothing about the host changed (no click, the same hover and press): the flags the styles
    // read are what they were, so there is nothing to restyle. The immediate UI asks every frame.
    let clicked = self.trigger == .click && self.hostPressed && !pressed && hovered
    let press = hovered || !pressed ? pressed && hovered : self.flags[GlyphFlag.press.rawValue]
    if !clicked, hovered == self.flags[GlyphFlag.hovering.rawValue], press == self.flags[GlyphFlag.press.rawValue] {
      self.hostPressed = pressed
      return false
    }
    var changed = false
    if self.trigger == .click, self.hostPressed, !pressed, hovered {
      // a press let go over the host is a click
      changed = self.setActive(!(self.active ?? false), now: now)
    }
    self.hostPressed = pressed

    let wasHovering = self.flags[GlyphFlag.hovering.rawValue]
    if hovered != wasHovering {
      self.flags[GlyphFlag.hovering.rawValue] = hovered
      if hovered {
        let pulsed = self.pulse(.hover, now: now)
        changed = changed || pulsed
      } else {
        // pointerleave: the hover pose and the press end, the pupil comes home
        self.flags[GlyphFlag.press.rawValue] = false
        self.pointerOffset = .zero
      }
    }
    // pointerdown and pointerup
    if hovered || !pressed { self.flags[GlyphFlag.press.rawValue] = pressed && hovered }
    let restyled = self.restyle(animate: true)
    return changed || restyled
  }

  /// Where the pointer is, as an offset from the glyph's center in units of 1.2 times its size,
  /// each axis clamped to -1...1: the eye's pupil follows it. Returns whether it moved.
  @discardableResult
  public mutating func setPointer(_ unit: float2, now: Double) -> Bool {
    guard let reach = self.style.pointerReach else { return false }
    func clamp(_ v: Float) -> Float { min(max(v, -1), 1) }
    let offset = SIMD2(
      (clamp(unit.x) * reach.x * 100).rounded() / 100,
      (clamp(unit.y) * reach.y * 100).rounded() / 100
    )
    guard offset != self.pointerOffset else { return false }
    self.pointerOffset = offset
    self.now = now
    return self.restyle(animate: true)
  }

  @discardableResult
  public mutating func setActive(_ active: Bool?, now: Double) -> Bool {
    guard active != self.active else { return false }
    self.active = active
    self.now = now
    guard self.isLive else {
      self.restyle(animate: false)
      return false
    }
    var changed = self.restyle(animate: true)
    if let active {
      let pulsed = self.pulse(.to, value: active ? "true" : "false", now: now)
      changed = changed || pulsed
    }
    return changed
  }

  @discardableResult
  public mutating func setLoop(_ loop: Bool, now: Double) -> Bool {
    guard loop != self.isLooping else { return false }
    self.isLooping = loop
    self.flags[GlyphFlag.loop.rawValue] = loop
    self.now = now
    return self.restyle(animate: self.isLive)
  }

  /// A state set without restyling, for a caller that calls `restyleAtRest` after.
  package mutating func setActiveAtRest(_ active: Bool?) {
    self.active = active
  }

  /// A loop set before it is live: snapped.
  package mutating func setLoopAtRest(_ loop: Bool) {
    self.isLooping = loop
    self.flags[GlyphFlag.loop.rawValue] = loop
    self.restyle(animate: false)
  }

  /// Another glyph: every part snaps to its rest values.
  public mutating func setGlyph(_ glyph: AnimatedGlyph, now: Double) {
    guard glyph != self.glyph else { return }
    self.glyph = glyph
    self.style = glyph.style
    self.now = now
    self.reset()
  }

  public mutating func setSpeed(_ speed: Float) {
    self.speed = speed
  }

  /// Plays its entrance again: the template's `replay`.
  @discardableResult
  public mutating func replay(now: Double) -> Bool {
    guard self.isLive else { return false }
    return self.pulse(.mount, now: now)
  }

  /// Gives every part its values under the current flags, snapped: a change made before it
  /// is live, when there is no clock to move by.
  package mutating func restyleAtRest() {
    self.flags[GlyphFlag.loop.rawValue] = self.isLooping
    self.restyle(animate: false)
  }

  // MARK: - Time

  /// A timed wake the caller asked for at `nextWake` came: pulses that are over come off, and
  /// a loop steps. `redraw` is whether it needs a frame; `restyled` whether the clock should be
  /// asked again for what is moving now.
  @discardableResult
  public mutating func advance(to now: Double) -> (redraw: Bool, restyled: Bool) {
    self.now = now
    var redraw = false
    if let frame = self.nextLoopFrame, now >= frame {
      // a loop's next frame: drawn at the new time
      self.nextLoopFrame = max(frame + Self.loopFrameInterval, now)
      redraw = true
    }
    var changed = false
    for flag in GlyphFlag.allCases {
      if let end = self.pulseEnds[flag.rawValue], now >= end {
        self.pulseEnds[flag.rawValue] = nil
        self.flags[flag.rawValue] = false
        if flag == .to { self.toValue = nil }
        changed = true
      }
    }
    var restyled = false
    if changed, self.restyle(animate: true) {
      restyled = true
      redraw = true
    }
    return (redraw, restyled)
  }

  /// Like `nextWake`, and starts the loop's frame timer when a loop has none yet: what a wake
  /// is scheduled from.
  public mutating func armWake() -> Double? {
    if self.hasLoop {
      self.nextLoopFrame = self.nextLoopFrame ?? self.now + Self.loopFrameInterval
    } else {
      self.nextLoopFrame = nil
    }
    return self.nextWake
  }

  // MARK: - The cascade

  /// A part's values and timing under the current flags.
  package struct PartStyle {
    var transform = GlyphTransform.identity.packed
    var opacity = SIMD8<Float>(repeating: 0)
    var dashOffset = SIMD8<Float>(repeating: 0)
    var dashArray = SIMD8<Float>(repeating: 0)
    var hasDashArray = false
    var origin: (GlyphLength, GlyphLength) = (.px(0), .px(0))
    var fillBox = false
    var stroke: GlyphColor? = nil
    var transitionProperties: [GlyphProperty?] = []
    var transitionDurations: [Float] = [0]
    var transitionEasings: [GlyphEasing] = [.ease]
    var transitionDelays: [Float] = [0]
    var animation: GlyphAnimation? = nil

    func value(_ property: GlyphProperty) -> SIMD8<Float> {
      switch property {
      case .transform: self.transform
      case .opacity: self.opacity
      case .dashOffset: self.dashOffset
      case .dashArray: self.dashArray
      }
    }

    /// Duration, delay (seconds at speed 1) and easing of the transition for `property`.
    func transition(for property: GlyphProperty) -> (duration: Float, delay: Float, easing: GlyphEasing)? {
      guard let i = self.transitionProperties.lastIndex(where: { $0 == property }) else { return nil }
      return (
        self.transitionDurations[i % self.transitionDurations.count],
        self.transitionDelays[i % self.transitionDelays.count],
        self.transitionEasings[i % self.transitionEasings.count]
      )
    }
  }

  private struct Transition {
    var from: SIMD8<Float>
    var to: SIMD8<Float>
    var start: Double
    var delay: Double
    var duration: Double
    var easing: GlyphEasing

    var end: Double { self.start + self.delay + self.duration }

    func value(at now: Double) -> SIMD8<Float> {
      let u = self.duration > 0 ? Float((now - self.start - self.delay) / self.duration) : 1
      if u <= 0 { return self.from }
      let e = self.easing(min(u, 1))
      return self.from + (self.to - self.from) * e
    }

    /// Its output progress now, for shortening a reversal.
    func progress(at now: Double) -> Float {
      let u = self.duration > 0 ? Float((now - self.start - self.delay) / self.duration) : 1
      return min(max(self.easing(min(max(u, 0), 1)), 0), 1)
    }
  }

  private func holds(_ condition: GlyphCondition) -> Bool {
    switch condition {
    case .has(let f): self.flags[f.rawValue]
    case .lacks(let f): !self.flags[f.rawValue]
    case .equals(.active, let v): self.activeValue == v
    case .equals(.to, let v): self.flags[GlyphFlag.to.rawValue] && self.toValue == v
    case .equals: false
    case .differs(.active, let v): self.activeValue != v
    case .differs(.to, let v): !(self.flags[GlyphFlag.to.rawValue] && self.toValue == v)
    case .differs: true
    }
  }

  private var activeValue: String? {
    self.active.map { $0 ? "true" : "false" }
  }

  private func resolve(_ index: Int) -> PartStyle {
    let node = self.style.nodes[index]
    var s = PartStyle()
    s.opacity[0] = node.opacity
    for rule in self.style.rules where rule.matches(node) && rule.conditions.allSatisfy(self.holds) {
      for decl in rule.declarations {
        switch decl {
        case .transform(let t): s.transform = t.packed
        case .pointerTransform: s.transform = GlyphTransform.translate(self.pointerOffset.x, self.pointerOffset.y).packed
        case .origin(let x, let y): s.origin = (x, y)
        case .fillBox(let f): s.fillBox = f
        case .opacity(let o): s.opacity[0] = o
        case .dashOffset(let o): s.dashOffset[0] = o
        case .dashArray(let a): s.dashArray[0] = a.x; s.dashArray[1] = a.y; s.hasDashArray = true
        case .stroke(let c): s.stroke = c
        case .transition(let p, let d, let e, let delay):
          s.transitionProperties = p; s.transitionDurations = d; s.transitionEasings = e; s.transitionDelays = delay
        case .transitionDuration(let d): if !d.isEmpty { s.transitionDurations = d }
        case .transitionDelay(let d): if !d.isEmpty { s.transitionDelays = d }
        case .animation(let a): s.animation = a
        }
      }
    }
    return s
  }

  /// Gives every part its values under the current flags. With `animate`, a changed value moves
  /// by its transition and a newly named animation starts; without, everything snaps.
  /// `animationsOnly` updates only which animations run: the first half of a pulse. Returns
  /// whether anything it draws changed.
  @discardableResult
  private mutating func restyle(animate: Bool, animationsOnly: Bool = false) -> Bool {
    let now = self.now
    let rate = Double(max(self.speed, 0.05))
    var changed = false
    for i in self.style.nodes.indices {
      let new = self.resolve(i)
      let old = self.computed[i]

      // Animations restart when the name they run changes.
      let running = self.animations[i]
      if let a = new.animation {
        if running?.animation.keyframes !== a.keyframes || !animate {
          self.animations[i] = (a, now)
          changed = true
        } else {
          self.animations[i]!.animation = a
        }
      } else if running != nil {
        changed = changed || self.inEffect(i)
        self.animations[i] = nil
      }
      if animationsOnly {
        self.computed[i].animation = new.animation
        continue
      }

      if new.hasDashArray != old.hasDashArray || new.stroke != old.stroke { changed = true }
      for property in GlyphProperty.allCases {
        let slot = i * 4 + property.rawValue
        let to = new.value(property), from = old.value(property)
        guard to != from else { continue }
        changed = true
        guard animate, let spec = new.transition(for: property), spec.duration + spec.delay > 0 else {
          self.transitions[slot] = nil
          continue
        }
        // from where it is now, not counting animations
        var current = from
        var duration = Double(spec.duration), delay = Double(spec.delay)
        if let t = self.transitions[slot], now < t.end {
          current = t.value(at: now)
          if to == t.from {
            // reversing: as far back as it came
            let factor = Double(t.progress(at: now))
            duration *= factor
            if delay < 0 { delay *= factor }
          }
        }
        self.transitions[slot] = Transition(
          from: current, to: to, start: now, delay: delay / rate, duration: duration / rate, easing: spec.easing
        )
      }
      self.computed[i] = new
    }

    if self.style.hasMorph {
      let target: Float = self.active == true ? 1 : 0
      if target != self.morph.target { changed = true }
      if animate { self.morph.retarget(target, at: now, speed: self.speed) } else { self.morph.snap(target) }
    }
    return changed
  }

  /// Whether a part's animation still shows: running, or holding its last frame.
  private func inEffect(_ i: Int) -> Bool {
    guard let (a, start) = self.animations[i] else { return false }
    if a.fillsForwards || a.iterations.isInfinite { return true }
    let rate = Double(max(self.speed, 0.05))
    return self.now < start + Double(a.delay + a.duration * a.iterations) / rate
  }

  /// Sets a flag and takes it off after the template's pulse (hover 1.6 s, the others 1.4 s),
  /// restarting whatever animation it names. Returns whether anything it draws changed.
  @discardableResult
  package mutating func pulse(_ flag: GlyphFlag, value: String? = nil, now: Double) -> Bool {
    self.now = now
    // off, then on: as the template removes the attribute, reflows and sets it again
    self.flags[flag.rawValue] = false
    self.restyle(animate: true, animationsOnly: true)
    self.flags[flag.rawValue] = true
    if flag == .to { self.toValue = value }
    let changed = self.restyle(animate: true)
    let seconds = (flag == .hover ? 1.6 : 1.4) / Double(max(self.speed, 0.05))
    self.pulseEnds[flag.rawValue] = self.now + seconds
    return changed
  }

  // MARK: - Evaluating a part

  /// Where a part is now: transitions over animations over its style, as CSS layers them.
  private func presented(_ i: Int, _ property: GlyphProperty) -> SIMD8<Float> {
    let base = self.computed[i].value(property)
    if let t = self.transitions[i * 4 + property.rawValue], self.now < t.end {
      return t.value(at: self.now)
    }
    if let (animation, start) = self.animations[i],
       let v = Self.keyframeValue(animation, property, elapsed: self.now - start, speed: self.speed, underlying: base) {
      return v
    }
    return base
  }

  private static func keyframeValue(
    _ a: GlyphAnimation, _ property: GlyphProperty, elapsed: Double, speed: Float, underlying: SIMD8<Float>
  ) -> SIMD8<Float>? {
    let stops = a.keyframes.stops[property.rawValue]
    guard !stops.isEmpty else { return nil }
    let rate = Double(max(speed, 0.05))
    let duration = Double(a.duration) / rate
    let t = elapsed - Double(a.delay) / rate
    var progress: Float
    if t < 0 {
      guard a.fillsBackwards else { return nil }
      progress = 0
    } else if duration <= 0 || t >= duration * Double(a.iterations) {
      guard a.fillsForwards else { return nil }
      progress = 1
    } else {
      progress = Float((t / duration).truncatingRemainder(dividingBy: 1))
    }
    // the stops, with the underlying value where the first and last are missing
    var prevOffset: Float = 0, prevValue = underlying
    if stops[0].offset <= 0 { prevValue = stops[0].value }
    for stop in stops {
      if stop.offset < progress || (stop.offset == 0 && progress == 0) {
        prevOffset = stop.offset; prevValue = stop.value
        continue
      }
      let span = stop.offset - prevOffset
      let u = span > 0 ? (progress - prevOffset) / span : 1
      return prevValue + (stop.value - prevValue) * a.easing(u)
    }
    // past the last stop: to the underlying value at 100 %
    let span = 1 - prevOffset
    let u = span > 0 ? (progress - prevOffset) / span : 1
    return prevValue + (underlying - prevValue) * a.easing(u)
  }

  /// Fills `poses` with where every part is now.
  package mutating func updatePoses() {
    for i in self.style.nodes.indices {
      let s = self.computed[i]
      self.poses[i] = GlyphPose(
        transform: GlyphTransform(packed: self.presented(i, .transform)),
        opacity: self.presented(i, .opacity)[0],
        dashOffset: self.presented(i, .dashOffset)[0],
        dashArray: s.hasDashArray ? SIMD2(self.presented(i, .dashArray)[0], self.presented(i, .dashArray)[1]) : nil,
        stroke: s.stroke, origin: s.origin, fillBox: s.fillBox
      )
    }
  }

  // MARK: - Setting up

  /// Sizes the per-part storage for its glyph and gives every part its values, snapped.
  private mutating func reset() {
    let count = self.style.nodes.count
    self.computed = [PartStyle](repeating: PartStyle(), count: count)
    self.transitions = [Transition?](repeating: nil, count: count * 4)
    self.animations = [(animation: GlyphAnimation, start: Double)?](repeating: nil, count: count)
    self.poses = [GlyphPose](repeating: GlyphPose(), count: count)
    self.flags[GlyphFlag.loop.rawValue] = self.isLooping
    self.release()
    self.restyle(animate: false)
  }
}
