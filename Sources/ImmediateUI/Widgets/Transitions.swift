import MetalGraphicsCore
import simd

extension ImmediateContext {
  /// The look of a subtree that is not there: what an inserted one animates in from, and what a
  /// removed one animates out to. The retained `TransitionState`.
  public struct TransitionState: Sendable, Equatable, BitwiseCopyable {
    public var opacity: Float
    public var scale: Float
    /// A move in points.
    public var offset: float2
    /// A move as a fraction of the subtree's own size: `move(.leading)` is `(-1, 0)`.
    public var offsetFraction: float2

    public init(opacity: Float = 1, scale: Float = 1, offset: float2 = .zero, offsetFraction: float2 = .zero) {
      self.opacity = opacity
      self.scale = scale
      self.offset = offset
      self.offsetFraction = offsetFraction
    }

    public static let identity = TransitionState()

    @inlinable
    static func mix(_ a: TransitionState, _ b: TransitionState, _ t: Float) -> TransitionState {
      TransitionState(
        opacity: a.opacity + (b.opacity - a.opacity) * t,
        scale: a.scale + (b.scale - a.scale) * t,
        offset: a.offset + (b.offset - a.offset) * t,
        offsetFraction: a.offsetFraction + (b.offsetFraction - a.offsetFraction) * t
      )
    }

    func combined(with other: TransitionState) -> TransitionState {
      TransitionState(
        opacity: self.opacity * other.opacity, scale: self.scale * other.scale,
        offset: self.offset + other.offset, offsetFraction: self.offsetFraction + other.offsetFraction
      )
    }
  }

  /// A side of a subtree, for `Transition.move(_:)`.
  public enum Edge: Sendable { case top, bottom, leading, trailing }

  /// How a subtree enters and leaves, attached with `transition(_:_:content:)`. The retained
  /// `UITransition`.
  public struct Transition: Sendable, BitwiseCopyable {
    public var insertion: TransitionState
    public var removal: TransitionState

    public init(insertion: TransitionState, removal: TransitionState) {
      self.insertion = insertion
      self.removal = removal
    }

    public static func asymmetric(insertion: Transition, removal: Transition) -> Transition {
      Transition(insertion: insertion.insertion, removal: removal.removal)
    }

    /// Fades in and out.
    public static let opacity = Transition(insertion: TransitionState(opacity: 0), removal: TransitionState(opacity: 0))
    /// Grows from and shrinks to `scale`, fading.
    public static func scale(_ scale: Float = 0.5) -> Transition {
      let s = TransitionState(opacity: 0, scale: scale)
      return Transition(insertion: s, removal: s)
    }
    /// Comes from and goes to a move in points.
    public static func offset(x: Float = 0, y: Float = 0) -> Transition {
      let s = TransitionState(offset: float2(x, y))
      return Transition(insertion: s, removal: s)
    }
    /// Comes in from and goes out past `edge`, by its own size.
    public static func move(_ edge: Edge) -> Transition {
      let f: float2 = switch edge {
      case .top: float2(0, -1)
      case .bottom: float2(0, 1)
      case .leading: float2(-1, 0)
      case .trailing: float2(1, 0)
      }
      let s = TransitionState(offsetFraction: f)
      return Transition(insertion: s, removal: s)
    }
    /// In from the leading edge, out past the trailing one.
    public static let slide = Transition(
      insertion: TransitionState(offsetFraction: float2(-1, 0)), removal: TransitionState(offsetFraction: float2(1, 0))
    )

    /// Both at once: opacities and scales multiply, moves add.
    public func combined(with other: Transition) -> Transition {
      Transition(insertion: self.insertion.combined(with: other.insertion), removal: self.removal.combined(with: other.removal))
    }
  }

  /// Plays `transition` when `content` starts being recorded (insertion) and when it stops
  /// (removal), as the retained `.transition(_:)`. On removal the subtree's last frame is copied
  /// once into a ghost, drawn where it was, taking no space and never hit, until the removal ends;
  /// recording it again during its removal turns it back from where it is. The window's first
  /// frame inserts without animating.
  ///
  ///     for item in items { ui.id(item.id) { ui.transition("row", .opacity.combined(with: .slide)) { row(item) } } }
  public func transition(
    _ label: ImText, _ transition: Transition, duration: Double = 0.25, curve: Curve = .easeInOut, _ style: Style = .none,
    content: () -> Void
  ) {
    let id = self.id(label)
    let existing = self.transitions.existing(id)
    let wasShown = existing >= 0 && self.transitions.lastFrame[existing] == self.frame &- 1
    let slot = self.transitions.slot(for: id, frame: self.frame)
    var t = self.transitions.values[slot]
    if !wasShown {
      // Inserted (again): from nothing, or from where its removal had got to.
      var from: Float = existing < 0 && self.frame <= 1 ? 1 : 0
      if let g = self.ghostIndex(id) {
        from = 1 - self.ghostProgress(self.ghosts[g])
        self.ghosts.remove(at: g)
        if self.ghosts.count == 0 { self.ghostNodes.removeAll() }
      }
      t.start = self.time
      t.from = from
    }
    t.transition = transition
    t.duration = Float(duration)
    t.curve = curve.code
    let raw = duration > 0 ? Float(max(0, self.time - t.start) / duration) : 1
    let p = min(1, t.from + (1 - t.from) * raw)
    if p < 1 { self.wantsFrame = true }
    t.shown = p
    var s = style
    if p < 1 {
      s.effect = s.effect.combined(TransitionState.mix(transition.insertion, .identity, curve(p)))
      s.hasEffect = true
    }
    t.node = self.open(.zstack, s, id: id)
    self.transitions.values[slot] = t
    content()
    self.close()
  }

  func ghostIndex(_ id: UInt64) -> Int? {
    for g in 0..<self.ghosts.count where self.ghosts[g].id == id { return g }
    return nil
  }

  func ghostProgress(_ g: Ghost) -> Float {
    let raw = g.duration > 0 ? Float(max(0, self.time - g.startTime)) / g.duration : 1
    return min(1, g.from + (1 - g.from) * raw)
  }

  /// At the end of a frame: copies out every transitioned subtree drawn last frame and not this
  /// one, moves the ghosts on, drops the finished ones.
  func updateGhosts() {
    let ids = self.transitions.ids.base, last = self.transitions.lastFrame.base
    let previous = self.frame &- 1
    for i in 0..<self.transitions.values.count where ids[i] != 0 && last[i] == previous {
      let t = self.transitions.values[i]
      let k = Int(t.node)
      guard k >= 0, k < self.previousNodes.count, self.previousNodes.id[k] == ids[i], self.ghostIndex(ids[i]) == nil else { continue }
      self.captureGhost(id: ids[i], node: k, t)
    }
    var g = 0
    while g < self.ghosts.count {
      let ghost = self.ghosts[g]
      let q = self.ghostProgress(ghost)
      if q >= 1 {
        self.ghosts.remove(at: g)
        continue
      }
      let curve = Curve(code: ghost.curve)
      self.ghostNodes.effects[ghost.effect] = ghost.base.combined(TransitionState.mix(.identity, ghost.transition.removal, curve(q)))
      // The texts it draws stay in the cache while it plays.
      for j in Int(ghost.first)..<Int(ghost.end) where self.ghostNodes.kind[j] == .text {
        let layout = self.ghostNodes.texts[self.ghostNodes.payload[j]].layout
        if layout >= 0 { self.textCache.touch(layout, frame: self.frame) }
      }
      g += 1
    }
    if self.ghosts.count == 0 {
      if self.ghostNodes.count > 0 { self.ghostNodes.removeAll() }
    } else {
      self.wantsFrame = true
    }
  }

  /// Copies last frame's subtree at `node` into the ghost columns: its rects, paints, texts,
  /// images and effects, nothing interactive.
  private func captureGhost(id: UInt64, node k: Int, _ t: TransitionSlot) {
    // A ghost would outlive anything a frame keeps: cap them, dropping the oldest.
    if self.ghosts.count >= 32 { self.ghosts.remove(at: 0) }
    let prev = self.previousNodes
    let end = Int(prev.end[k])
    let base = Int32(self.ghostNodes.count)
    for j in k..<end {
      let paint: Int32 = prev.paint[j] >= 0 ? self.ghostNodes.paints.append(prev.paints[prev.paint[j]]) : -1
      var payload: Int32 = -1
      switch prev.kind[j] {
      case .text:
        var text = prev.texts[prev.payload[j]]
        if text.rich >= 0 {
          var rich = prev.richs[text.rich]
          let paints = Int32(self.ghostNodes.richPaints.count)
          for r in 0..<Int(rich.count) { self.ghostNodes.richPaints.append(prev.richPaints[rich.paintStart + Int32(r)]) }
          rich.paintStart = paints
          text.rich = self.ghostNodes.richs.append(rich)
        }
        payload = self.ghostNodes.texts.append(text)
      case .image: payload = self.ghostNodes.images.append(prev.images[prev.payload[j]])
      case .icon: payload = self.ghostNodes.glyphs.append(prev.glyphs[prev.payload[j]])
      case .canvas:
        var c = prev.canvases[prev.payload[j]]
        let rows = Int32(self.ghostNodes.canvasRows.count)
        for r in Int(c.first)..<Int(c.first + c.count) { self.ghostNodes.canvasRows.append(prev.canvasRows[r]) }
        c.first = rows
        payload = self.ghostNodes.canvases.append(c)
      default: break
      }
      var effect: Int32 = prev.effect[j] >= 0 ? self.ghostNodes.effects.append(prev.effects[prev.effect[j]]) : -1
      if j == k, effect < 0 { effect = self.ghostNodes.effects.append(EffectPayload()) }
      var flags = prev.flags[j]
      flags.remove(.interactive)
      flags.remove(.overlay)
      let index = self.ghostNodes.append(
        kind: prev.kind[j], parent: -1, id: 0, spec: prev.spec[j], flags: flags, paint: paint, payload: payload, effect: effect,
        themeIndex: prev.themeIndex[j]
      )
      self.ghostNodes.rect[index] = prev.rect[j]
      self.ghostNodes.clip[index] = prev.clip[j]
      self.ghostNodes.end[index] = base + (prev.end[j] - Int32(k))
    }
    // Its own effect without the insertion still playing: what it looked like, settled.
    let effect = self.ghostNodes.effect[Int(base)]
    var settled = self.ghostNodes.effects[effect]
    if t.shown < 1 {
      let showing = TransitionState.mix(t.transition.insertion, .identity, Curve(code: t.curve)(t.shown))
      settled.opacity /= max(showing.opacity, 0.001)
      settled.scale /= max(showing.scale, 0.001)
      settled.offset -= showing.offset
      settled.offsetFraction -= showing.offsetFraction
    }
    self.ghosts.append(Ghost(
      id: id, start: base, end: Int32(self.ghostNodes.count), effect: effect, base: settled, transition: t.transition,
      startTime: self.time, from: 1 - t.shown, duration: t.duration, curve: t.curve
    ))
  }
}

/// A transition's state across frames, by id.
@usableFromInline
struct TransitionSlot: BitwiseCopyable {
  /// Its node's index in the frame it was last recorded in.
  @usableFromInline var node: Int32 = -1
  @usableFromInline var start: Double = 0
  /// The insertion progress it started from (0 from nothing, 1 already in).
  @usableFromInline var from: Float = 1
  /// The insertion progress last drawn.
  @usableFromInline var shown: Float = 1
  @usableFromInline var duration: Float = 0.25
  @usableFromInline var curve: UInt8 = 3
  @usableFromInline var transition = ImmediateContext.Transition.opacity
  @inlinable init() {}
}

/// A removed subtree playing its removal: `start..<end` in the ghost columns.
struct Ghost: BitwiseCopyable {
  var id: UInt64
  var first: Int32
  var end: Int32
  /// Its root's effect slot, rewritten every frame.
  var effect: Int32
  var base: EffectPayload
  var transition: ImmediateContext.Transition
  var startTime: Double
  var from: Float
  var duration: Float
  var curve: UInt8

  init(id: UInt64, start: Int32, end: Int32, effect: Int32, base: EffectPayload, transition: ImmediateContext.Transition,
       startTime: Double, from: Float, duration: Float, curve: UInt8) {
    self.id = id
    self.first = start
    self.end = end
    self.effect = effect
    self.base = base
    self.transition = transition
    self.startTime = startTime
    self.from = from
    self.duration = duration
    self.curve = curve
  }
}

extension Curve {
  @usableFromInline var code: UInt8 {
    switch self {
    case .linear: 0
    case .easeIn: 1
    case .easeOut: 2
    case .easeInOut: 3
    }
  }

  @usableFromInline init(code: UInt8) {
    switch code {
    case 0: self = .linear
    case 1: self = .easeIn
    case 2: self = .easeOut
    default: self = .easeInOut
    }
  }
}

/// One effect the draw scan is inside: its accumulated state, the index it ends at, and its
/// shadow (alpha 0 for none) to put back when an inner one is popped.
struct EffectFrame: BitwiseCopyable {
  var opacity: Float
  var scale: Float
  var translate: float2
  var end: Int32
  var shadowColor: float4
  var shadowSigma: Float
  var shadowOffset: float2
  var shadowClip: Int32

  static let identity = EffectFrame(
    opacity: 1, scale: 1, translate: .zero, end: .max, shadowColor: .zero, shadowSigma: 0, shadowOffset: .zero, shadowClip: -1
  )

  @inline(__always) func apply(_ p: float2) -> float2 { p * self.scale + self.translate }
}
