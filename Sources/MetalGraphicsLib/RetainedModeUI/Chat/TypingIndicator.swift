import simd

/// Three dots that pulse in turn: a reply on its way with no text yet. What `ChatMessage` shows
/// while `isStreaming`. Not in SwiftUI.
///
///     TypingIndicator().foregroundColor(.secondaryLabel)
///
/// It moves only while mounted, stepping at 30 Hz on timed wakes (`TypingDots`) as the spinner
/// does, so the window draws 30 frames a second while it shows and nothing once it is gone.
public final class TypingIndicator : UIRenderableElement, WakeTarget {
  /// The dots' colour: a role or a hue.
  public private(set) var color: float4 = .secondaryLabel

  public var position = float2()
  public var size = float2()
  /// The time the dots are drawn at, the last step's.
  private var now: Double = 0
  private weak var context: UIContext?

  public override init() {
    super.init()
  }

  public override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
    self.context = context
    self.now = TypingDots.step(context.clock())
    context.requestWake(at: TypingDots.nextStep(after: self.now), for: self)
  }

  public override func unmount(_ context: UIContext) {
    context.cancelWake(for: self)
    context.unregisterRenderableView(self)
    self.context = nil
  }

  public func wake(_ context: UIContext, now: Double) {
    guard self.mounted else { return }
    self.now = TypingDots.step(now)
    context.invalidate()
    context.requestWake(at: TypingDots.nextStep(after: now), for: self)
  }

  public override func getSize() -> float2 { self.size }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 { TypingDots.size }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = TypingDots.size
    return self.size
  }

  public override func calcPosition(_ position: float2) {
    self.position = position
  }

  public override var paintBounds: ClipRect? { ClipRect(position: self.position, size: self.size) }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let topLeft = effect.apply(to: self.position) - renderer.size * 0.5
    let radius = TypingDots.diameter * 0.5 * effect.scale
    for index in 0..<TypingDots.count {
      let center = topLeft + float2(TypingDots.center(index), TypingDots.diameter * 0.5) * effect.scale
      let alpha = TypingDots.opacity(index, at: self.now) * effect.opacity
      renderer.draw(circle: Circle2D(position: center, radius: radius, color: self.color.withAlpha(alpha)))
    }
  }

  /// Its colour: a role or a hue. Sets this indicator and returns it.
  public func foregroundColor(_ color: float4) -> Self {
    self.color = color
    return self
  }

  public func setForegroundColor(_ value: float4, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard value != self.color else { return }
    self.color = value
    context.invalidate()
  }
}
