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
/// under it; keep those away from it. A scroll over it goes to the view, or past it to the tree
/// in rows that scroll (a `LazyVStack`, a `ChatTranscript`), the host's `.automatic`. Its clip is a
/// rectangle: a rounded container's corners do not cut it. The element draws the content
/// background under the view, seen until the view arrives.
///
/// In a lazy list's row it is mounted and unmounted as the row is built and recycled; the host
/// and its view outlive both, so keep the host in the model (one per turn) and hand it to the
/// row each time it is made. With `sizing: .content` it is as tall as the host's `contentSize`
/// says (a web widget reporting its page height through `setContentSize`), laid out again when
/// that changes. Guide: `docs/NativeViews.md`.
public final class NativeView: UIRenderableElement, AutomationLabelled {
  /// How a `NativeView` takes its size.
  public enum Sizing: Sendable {
    /// What layout offers; the host's `idealSize` where it offers nothing.
    case layout
    /// The width layout offers and the height of the host's `contentSize` (its `idealSize`'s
    /// until the content said).
    case content
  }

  public private(set) var host: NativeViewHost
  public let sizing: Sizing
  public private(set) var position: float2 = .zero
  public private(set) var size: float2 = .zero
  /// In rows that scroll: an `.automatic` host lets the wheel past it.
  public private(set) var isInScrollingRows = false
  private weak var context: UIContext?

  public init(_ host: NativeViewHost, sizing: Sizing = .layout) {
    self.host = host
    self.sizing = sizing
    super.init()
  }

  /// Shows another view here. The one it showed is hidden after the next frame.
  public func setHost(_ host: NativeViewHost, _ context: UIContext) {
    guard host !== self.host else { return }
    self.stopObserving()
    self.host = host
    self.observe(context)
    context.invalidateLayout(of: self)
  }

  package var automationLabel: String? { self.host.label }

  public override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
    self.context = context
    var ancestor = self.parent
    var inRows = false
    while let element = ancestor {
      if element is any LazyRowGeometry { inRows = true; break }
      ancestor = element.parent
    }
    self.isInScrollingRows = inRows
    self.observe(context)
  }

  public override func unmount(_ context: UIContext) {
    self.stopObserving()
    context.unregisterRenderableView(self)
    self.context = nil
  }

  private func observe(_ context: UIContext) {
    guard self.sizing == .content, self.mounted || self.context != nil else { return }
    let box = WeakNativeView(self)
    self.host.observeContentSize(ObjectIdentifier(self), executor: CoreThreadState.current.executor) {
      box.contentSizeChanged()
    }
  }

  private func stopObserving() {
    guard self.sizing == .content else { return }
    self.host.stopObservingContentSize(ObjectIdentifier(self))
  }

  fileprivate func contentSizeChanged() {
    guard self.mounted, let context = self.context else { return }
    context.invalidateLayout(of: self)
  }

  /// What it is offered; the host's `idealSize` where layout offers nothing. Sized to its
  /// content, the content's height whatever is offered.
  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    let ideal = float2(Float(self.host.idealSize.width), Float(self.host.idealSize.height))
    if self.sizing == .content {
      let height = self.host.contentSize.map { Float($0.height) } ?? ideal.y
      return float2(proposal.width ?? ideal.x, height)
    }
    return proposal.replacingUnspecified(with: ideal)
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
    renderer.nativeViews.place(self.host, NativeViewPlacement(
      frame: frame, clip: shown, opacity: effect.opacity,
      passesScroll: self.host.scrolling.passesScroll(inScrollingRows: self.isInScrollingRows)))
  }
}

/// Holds a `NativeView` weakly for the host's content-size callback, which may outlive it.
private final class WeakNativeView: @unchecked Sendable {
  weak var view: NativeView?
  init(_ view: NativeView) { self.view = view }
  func contentSizeChanged() { self.view?.contentSizeChanged() }
}
