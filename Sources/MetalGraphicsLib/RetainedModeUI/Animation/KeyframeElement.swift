import simd

/// Plays `UIKeyframes` on its own opacity, offset and scale whenever its trigger changes.
///
/// The whole play is one animator entry, a clock running from 0 to the tracks' length; each
/// frame samples every track at that time. It ends on the tracks' last values.
public final class KeyframeElement : EffectElement {
  public let keyframes: UIKeyframes

  private var trigger: Any
  /// The channels as they were when the play started: each track's first keyframe moves from here.
  private var startOpacity: Float = 1
  private var startOffset: float2 = .zero
  private var startScale: Float = 1

  public init<V: Equatable>(
    _ keyframes: UIKeyframes, trigger: V, @UIElementBuilder content: () -> [UIElement] = { [] }
  ) {
    self.keyframes = keyframes
    self.trigger = trigger
    super.init(content: content)
  }

  /// Plays the keyframes if `value` differs from the last trigger. A play still running restarts
  /// from wherever it has got to.
  public func setTrigger<V: Equatable>(_ value: V, _ context: UIContext) {
    if let old = self.trigger as? V, old == value { return }
    self.trigger = value
    self.play(context)
  }

  private func play(_ context: UIContext) {
    self.startOpacity = self.opacity
    self.startOffset = self.offset
    self.startScale = self.scale

    let total = self.keyframes.duration
    context.animator.run(
      self, .keyframes, from: Float(0).packed, to: Float(total).packed, .linear(total), context,
      restart: true,
      apply: { element, value, context in
        unsafeDowncast(element, to: KeyframeElement.self).show(at: value.x, context)
      },
      completion: nil
    )
  }

  private func show(at time: Float, _ context: UIContext) {
    let tracks = self.keyframes
    if !tracks.opacity.isEmpty {
      self.opacity = UIAnimation.sample(tracks.opacity, start: self.startOpacity.packed, t: time).value.x
    }
    if !tracks.offset.isEmpty {
      self.offset = float2(packed: UIAnimation.sample(tracks.offset, start: self.startOffset.packed, t: time).value)
    }
    if !tracks.scale.isEmpty {
      self.scale = UIAnimation.sample(tracks.scale, start: self.startScale.packed, t: time).value.x
    }
    context.invalidate()
  }
}
