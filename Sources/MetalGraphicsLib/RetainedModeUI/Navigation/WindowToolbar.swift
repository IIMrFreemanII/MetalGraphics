import simd

/// A window's unified toolbar: the bar the design canvas's Window draws with `bar: "unified"`, its
/// items in the title bar's row. At the top of a translucent window (`chrome: .translucent`) it is
/// 52 tall, starts past the traffic lights, which the window centres in it, and every part of it
/// no control takes drags the window (a double click zooms it). Anywhere else it is a 38 pt bar.
/// On the bar tint, with a hairline under it. Its content is one row: an `HStack` with the
/// leading items, a `Spacer` and the trailing ones, as the app arranges them.
///
///     WindowToolbar {
///       HStack(spacing: 8) {
///         Text("Editor").font(Theme.current.typography.headline)
///         Spacer()
///         Button("Run") { run() }.buttonStyle(.bordered)
///       }
///     }
public final class WindowToolbar: UIRenderableElement {
  /// Between the bar's edges (or the traffic lights) and its content.
  public static let inset: Float = 12

  private var position: float2 = .zero
  private var size: float2 = .zero
  private var titleBarPlacement = TitleBarPlacement()
  private weak var context: UIContext?

  public init(@UIElementBuilder content: () -> [UIElement] = { [] }) {
    super.init()
    self.applyContent(content())
  }

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
  }

  public override func unmount(_ context: UIContext) {
    context.unregisterRenderableView(self)
    self.context = nil
  }

  /// In the title bar's row: at the window's top, under a translucent window's title bar.
  private var inTitleBar: Bool { self.titleBarPlacement.atTop && TitleBarInsets.current.top > 0 }

  private var height: Float { self.inTitleBar ? TitleBarInsets.unifiedBarHeight : NavigationMetrics.barHeight }

  /// Where the content starts: past the traffic lights in the title bar's row.
  private var leading: Float {
    guard self.inTitleBar else { return Self.inset }
    return max(Self.inset, TitleBarInsets.current.leading - self.position.x)
  }

  public override func getSize() -> float2 { self.size }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    float2(proposal.width ?? (self.child?.measure(ProposedSize(width: nil, height: self.height)).x ?? 0) + 2 * Self.inset, self.height)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = self.sizeThatFits(proposal)
    _ = self.child?.layoutSize(ProposedSize(width: max(self.size.x - self.leading - Self.inset, 0), height: nil))
    return self.size
  }

  public override func calcPosition(_ position: float2) {
    self.position = position
    if self.titleBarPlacement.settle(position.y) { TitleBarPlacement.resize(self, self.context) }
    guard let child = self.child else { return }
    let childSize = child.getSize()
    child.layoutPosition(position + float2(self.leading, ((self.size.y - childSize.y) * 0.5).rounded()))
    if self.inTitleBar { self.reportDragRegions() }
  }

  /// The bar less what takes the pointer in it, as x spans: a press there drags the window.
  private func reportDragRegions() {
    var spans: [float2] = []
    func walk(_ element: UIElement) {
      if let hit = element as? Hittable, element.allowsHitTesting {
        let x0 = max(hit.hitPosition.x, self.position.x), x1 = min(hit.hitPosition.x + hit.hitSize.x, self.position.x + self.size.x)
        if x1 > x0, hit.hitSize.y > 0 { spans.append(float2(x0, x1)) }
        return
      }
      element.forEachChild(walk)
    }
    self.forEachChild(walk)
    spans.sort { $0.x < $1.x }
    var x = self.position.x
    for span in spans {
      if span.x > x { TitleBarInsets.addDragRegion(float4(x, self.position.y, span.x - x, self.size.y)) }
      x = max(x, span.y)
    }
    let end = self.position.x + self.size.x
    if end > x { TitleBarInsets.addDragRegion(float4(x, self.position.y, end - x, self.size.y)) }
  }

  public override var paintBounds: ClipRect? { ClipRect(position: self.position, size: self.size) }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let size = self.size * effect.scale
    let origin = effect.apply(to: self.position) - renderer.size * 0.5
    var color = NavigationMetrics.barColor
    color.w *= effect.opacity
    renderer.draw(square: Square(position: origin + size * 0.5, size: size, color: color))
    var line = NavigationMetrics.separatorColor
    line.w *= effect.opacity
    renderer.draw(square: Square(position: origin + float2(size.x * 0.5, size.y - 0.25), size: float2(size.x, 0.5), color: line))
  }
}
