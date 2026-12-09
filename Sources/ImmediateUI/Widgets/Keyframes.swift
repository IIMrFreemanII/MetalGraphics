import MetalGraphicsCore
import simd

extension ImmediateContext {
  /// What `keyframes` works out: the three effect channels, to hand to a style's effects.
  public struct KeyframeValues: Sendable, Equatable {
    public var opacity: Float
    public var offset: float2
    public var scale: Float

    public init(opacity: Float = 1, offset: float2 = .zero, scale: Float = 1) {
      self.opacity = opacity
      self.offset = offset
      self.scale = scale
    }

    public static let rest = KeyframeValues()
  }

  /// Plays every track of `keyframes` from its rest value each time `trigger` changes (the first
  /// frame an id is seen it rests, without playing). An empty track stays at rest; after the
  /// longest track ends each holds its last value. Keeps the window drawing while it plays. Keep
  /// the `UIKeyframes` in a `static let`: nothing is allocated per frame.
  public func keyframes(_ id: ImText, trigger: Int, _ keyframes: UIKeyframes) -> KeyframeValues {
    let slot = self.plays.slot(for: self.id(id), frame: self.frame)
    var state = self.plays.values[slot]
    if state.phase == 0 {
      state.phase = 1
      state.trigger = trigger
    } else if state.trigger != trigger {
      state.trigger = trigger
      state.phase = 2
      state.start = self.time
    }
    guard state.phase >= 2 else {
      self.plays.values[slot] = state
      return .rest
    }
    var t = Float(max(0, self.time - state.start))
    if t >= keyframes.duration {
      t = keyframes.duration
      state.phase = 3
    } else {
      self.wantsFrame = true
    }
    self.plays.values[slot] = state
    let o = UIAnimation.sample(keyframes.opacity, start: SIMD4(1, 0, 0, 0), t: t).value
    let f = UIAnimation.sample(keyframes.offset, start: .zero, t: t).value
    let s = UIAnimation.sample(keyframes.scale, start: SIMD4(1, 0, 0, 0), t: t).value
    return KeyframeValues(opacity: o.x, offset: float2(f.x, f.y), scale: s.x)
  }
}
