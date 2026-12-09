import Foundation
import MetalGraphicsCore

/// Animation, the immediate way: a value worked out from the frame's time, which keeps the window
/// drawing while it changes. The curves are the retained UI's (`UIAnimation`).
public enum Curve: Sendable {
  case linear, easeIn, easeOut, easeInOut

  var core: UIAnimation.Curve {
    switch self {
    case .linear: .linear
    case .easeIn: .easeIn
    case .easeOut: .easeOut
    case .easeInOut: .easeInOut
    }
  }

  /// `x` (0...1) through the curve.
  public func callAsFunction(_ x: Float) -> Float {
    UIAnimation.ease(self.core, min(max(x, 0), 1))
  }
}

extension ImmediateContext {
  /// 0 → 1 over `period` seconds through `curve`, then back to 0 if `autoreverses`, forever,
  /// offset by `phase` seconds: `.repeatForever()` immediate. Keeps the window drawing.
  @inlinable
  public func repeating(period: Double, autoreverses: Bool = true, curve: Curve = .linear, phase: Double = 0) -> Float {
    self.wantsFrame = true
    guard period > 0 else { return 1 }
    let cycles = (self.time + phase) / period
    var x = cycles - cycles.rounded(.down)
    if autoreverses, Int(cycles.rounded(.down)) % 2 == 1 { x = 1 - x }
    return curve(Float(x))
  }

  /// A value that moves to `target` over `duration` seconds through `curve` whenever `target`
  /// changes, kept by `id`: `.animation(_:value:)` immediate. Keeps the window drawing while it
  /// moves.
  @inlinable
  public func animated(_ id: ImText, to target: Float, duration: Double = 0.25, curve: Curve = .easeInOut) -> Float {
    let slot = self.animations.slot(for: self.id(id), frame: self.frame)
    var state = self.animations.values[slot]
    if !state.started {
      state = AnimationState()
      state.from = target
      state.to = target
      state.start = self.time
      state.started = true
    } else if state.to != target {
      // From where it is now, toward the new target.
      let t = duration > 0 ? Float((self.time - state.start) / duration) : 1
      state.from = state.from + (state.to - state.from) * curve(t)
      state.to = target
      state.start = self.time
    }
    self.animations.values[slot] = state
    guard state.from != state.to else { return state.to }
    let t = duration > 0 ? Float((self.time - state.start) / duration) : 1
    if t < 1 { self.wantsFrame = true }
    return state.from + (state.to - state.from) * curve(t)
  }
}

/// What `play` and `keyframes` keep per id.
struct PlayState: BitwiseCopyable {
  var trigger = 0
  var start: Double = 0
  /// Seconds the finished play lasted, as the frame that saw it end measured it.
  var length: Float = 0
  /// 0 never seen, 1 resting (never played), 2 playing, 3 finished.
  var phase: UInt8 = 0
  init() {}
}

extension ImmediateContext {
  /// A value that moves to `target` through any `UIAnimation` (spring, keyframe curve, delay,
  /// repeats) whenever `target` changes, kept by `id`. The first call rests at `target`.
  /// Retargeting mid-flight starts from the current value, at rest. Keeps the window drawing
  /// until the animation is done (for ever under `repeatForever`).
  public func animated(_ id: ImText, to target: Float, animation: UIAnimation) -> Float {
    let slot = self.animations.slot(for: self.id(id), frame: self.frame)
    var state = self.animations.values[slot]
    if !state.started {
      state = AnimationState()
      state.from = target
      state.to = target
      state.start = self.time
      state.started = true
    } else if state.to != target {
      let s = animation.sample(
        from: SIMD4(state.from, 0, 0, 0), to: SIMD4(state.to, 0, 0, 0), velocity: .zero,
        elapsed: Float(self.time - state.start))
      state.from = s.value.x
      state.to = target
      state.start = self.time
    }
    self.animations.values[slot] = state
    guard state.from != state.to else { return state.to }
    let s = animation.sample(
      from: SIMD4(state.from, 0, 0, 0), to: SIMD4(state.to, 0, 0, 0), velocity: .zero,
      elapsed: Float(self.time - state.start))
    if !s.done { self.wantsFrame = true }
    return s.value.x
  }

  /// Where a `play` is.
  public struct Play: Sendable, Equatable {
    /// 0 to 1 through the animation (a spring may overshoot 1 while playing).
    public var progress: Float
    /// Seconds since the play started, delay included.
    public var elapsed: Float
    public var isPlaying: Bool
  }

  /// One play of `animation` from 0 to 1, started each time `trigger` differs from the last
  /// frame's. The first frame an id is seen it rests at 0; a finished play rests at 1 with
  /// `elapsed` the length it was seen to take. Keeps the window drawing while it plays.
  public func play(_ id: ImText, trigger: Int, animation: UIAnimation) -> Play {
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
    var result = Play(progress: 0, elapsed: 0, isPlaying: false)
    switch state.phase {
    case 2:
      let elapsed = Float(max(0, self.time - state.start))
      let s = animation.sample(from: .zero, to: SIMD4(1, 0, 0, 0), velocity: .zero, elapsed: elapsed)
      if s.done {
        state.phase = 3
        state.length = elapsed
        result = Play(progress: 1, elapsed: elapsed, isPlaying: false)
      } else {
        self.wantsFrame = true
        result = Play(progress: s.value.x, elapsed: elapsed, isPlaying: true)
      }
    case 3:
      result = Play(progress: 1, elapsed: state.length, isPlaying: false)
    default: break
    }
    self.plays.values[slot] = state
    return result
  }
}
