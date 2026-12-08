open class UIRenderableElement : SingleChildElement {
  /// Draws the element. `effect` is every `EffectElement` above it, already composed: apply it
  /// to the laid-out rect and multiply it into the colour's alpha.
  open func render(_ renderer: Graphics2D, _ effect: EffectState) -> Void {}

  /// The rect everything it draws stays inside, window top left origin, before effects; nil
  /// (the default) when it may draw anywhere. `UIContext.render` skips it whenever that rect
  /// misses its clip, or the window: rows scrolled out of view cost nothing to draw. Read once
  /// per frame, so keep it a few loads and adds.
  open var paintBounds: ClipRect? { nil }
}
