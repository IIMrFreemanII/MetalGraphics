public class Background : UIRenderableElement {
  public var position: SIMD2<Float> = .init()
  public var size: SIMD2<Float> = .init()
  public var color: SIMD4<Float> = .black
  /// What it fills of its rect: all of it unless `.background(_:in:)` said otherwise.
  public internal(set) var shape: UIShape = .rect
  
  public init(_ color: SIMD4<Float>, in shape: UIShape = .rect, @UIElementBuilder content: () -> [UIElement] = { [] }) {
    super.init()
    
    self.color = color
    self.shape = shape
    
    self.applyContent(content())
  }
  
  public override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
  }
  
  public override func unmount(_ context: UIContext) {
    context.unregisterRenderableView(self)
  }
  
  public override func debugHierarchy(_ offset: String) {
    print(offset + "\(self)".split(separator: ".").last! + "(position: \(position), size: \(size), color: \(color)")
    child?.debugHierarchy(offset + "  ")
  }
  
  public override func getSize() -> float2 {
    self.size
  }
  
  // The size of what it is behind; without content it fills what it is offered, like a
  // SwiftUI `Color`.
  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    child?.measure(proposal) ?? proposal.replacingUnspecified(with: Rectangle.idealSize)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    let contentSize = child?.layoutSize(proposal) ?? proposal.replacingUnspecified(with: Rectangle.idealSize)
    self.size = contentSize
    
    return contentSize
  }
  
  public override func calcPosition(_ position: float2) {
    self.position = position
    
    child?.layoutPosition(position)
  }
  
  public override var paintBounds: ClipRect? {
    guard !self.shape.isPlainRect else { return ClipRect(position: self.position, size: self.size) }
    return self.shape.resolve(in: ClipRect(position: self.position, size: self.size)).rect
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let size = self.size * effect.scale
    var color = self.color
    color.w *= effect.opacity
    guard !self.shape.isPlainRect else {
      // origin -> top left
      let newPosition = effect.apply(to: self.position) - renderer.size * 0.5 + size * 0.5
      renderer.draw(square: Square(position: newPosition, size: size, color: color))
      return
    }
    let resolved = self.shape.resolve(in: ClipRect(position: self.position, size: self.size))
    renderer.draw(
      roundedRect: effect.apply(to: resolved.rect.min) - renderer.size * 0.5,
      size: (resolved.rect.max - resolved.rect.min) * effect.scale,
      radii: resolved.radii * effect.scale, color: color
    )
  }
}

/// A frosted glass panel behind its content, fitted to it like a `Background`: what is drawn
/// below it, blurred and tinted by `material`, inside `shape`.
///
/// Glass stacks: a panel above another shows the lower one frosted, since each panel's backdrop
/// is rendered, lowest first, in a pass of its own before the frame. See
/// `Graphics2D.draw(glass:...)` for the cost, which grows with the panels' area, not the blur.
public class GlassBackground : Background {
  public var material: GlassMaterial = .regular
  /// The theme's material to draw instead of `material`, resolved when drawn.
  public var materialRole: ThemeMaterial? = nil

  public init(_ material: GlassMaterial = .regular, in shape: UIShape = .rect, @UIElementBuilder content: () -> [UIElement] = { [] }) {
    super.init(.zero, in: shape, content: content)

    self.material = material
  }

  public override func debugHierarchy(_ offset: String) {
    print(offset + "GlassBackground(position: \(position), size: \(size), material: \(material))")
    child?.debugHierarchy(offset + "  ")
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let resolved = self.shape.resolve(in: ClipRect(position: self.position, size: self.size))
    let material = self.materialRole.map { renderer.theme[$0] } ?? self.material
    renderer.draw(
      glass: effect.apply(to: resolved.rect.min) - renderer.size * 0.5,
      size: (resolved.rect.max - resolved.rect.min) * effect.scale,
      radii: resolved.radii * effect.scale, material: material,
      sigma: max(material.blurRadius, 0) * ShadowState.sigmaPerRadius * effect.scale,
      opacity: effect.opacity
    )
  }
}
