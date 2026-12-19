import AppKit
import MetalGraphicsCore

/// An AppKit view inside the tree: a web view, a PDF view, a terminal, a video player. It takes
/// the space layout gives it, like any element, and its view (`NativeViewHost`, made on the main
/// thread) is moved there after each frame, cut to the clip around it (a scroll view's bounds),
/// faded with the opacity above it, and hidden while the element is not drawn: scrolled out,
/// unmounted, or its window closed.
///
///     let host = NativeViewHost(label: "Docs") { WKWebView() }
///     NativeView(host).frame(height: 320)
///
/// The view draws above the tree, so an overlay in the tree (a toast, a drag preview) is hidden
/// under it; keep those away from it. A scroll over it goes to the view (`scrolling: .ui` sends
/// it to the tree instead). Its clip is a rectangle: a rounded container's corners do not cut it.
/// The element draws the content background under the view, seen until the view arrives.
/// Guide: `docs/NativeViews.md`.
public final class NativeView: UIRenderableElement, AutomationLabelled {
  public private(set) var host: NativeViewHost
  public private(set) var position: float2 = .zero
  public private(set) var size: float2 = .zero

  public init(_ host: NativeViewHost) {
    self.host = host
    super.init()
  }

  /// Shows another view here. The one it showed is hidden after the next frame.
  public func setHost(_ host: NativeViewHost, _ context: UIContext) {
    guard host !== self.host else { return }
    self.host = host
    context.invalidateLayout(of: self)
  }

  package var automationLabel: String? { self.host.label }

  public override func mount(_ context: UIContext) { context.registerRenderableView(self) }
  public override func unmount(_ context: UIContext) { context.unregisterRenderableView(self) }

  /// What it is offered; the host's `idealSize` where layout offers nothing.
  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    proposal.replacingUnspecified(with: float2(Float(self.host.idealSize.width), Float(self.host.idealSize.height)))
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = self.sizeThatFits(proposal)
    return self.size
  }

  public override func calcPosition(_ position: float2) { self.position = position }
  public override func getSize() -> float2 { self.size }
  public override var paintBounds: ClipRect? { ClipRect(position: self.position, size: self.size) }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    // Not placed: hidden after the frame.
    guard effect.opacity > 0, self.size.x > 0, self.size.y > 0 else { return }
    let origin = effect.apply(to: self.position)
    let drawn = self.size * effect.scale
    var color = renderer.resolve(.contentBackground)
    color.w *= effect.opacity
    renderer.draw(square: Square(position: origin - renderer.size * 0.5 + drawn * 0.5, size: drawn, color: color))

    let frame = CGRect(x: CGFloat(origin.x), y: CGFloat(origin.y), width: CGFloat(drawn.x), height: CGFloat(drawn.y))
    var visible = CGRect(x: 0, y: 0, width: CGFloat(renderer.size.x), height: CGFloat(renderer.size.y))
    if let clip = renderer.currentClipBounds {
      visible = visible.intersection(CGRect(
        x: CGFloat(clip.x), y: CGFloat(clip.y), width: CGFloat(clip.z - clip.x), height: CGFloat(clip.w - clip.y)))
    }
    let shown = frame.intersection(visible)
    guard !shown.isNull, shown.width > 0, shown.height > 0 else { return }
    renderer.nativeViews.place(self.host, NativeViewPlacement(frame: frame, clip: shown, opacity: effect.opacity))
  }
}
