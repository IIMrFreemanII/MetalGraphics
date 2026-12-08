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
