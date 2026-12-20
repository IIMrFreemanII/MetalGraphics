import simd

/// When a scroll view shows its scroll bars.
public enum ScrollIndicatorVisibility: Sendable {
  /// While scrolling, fading out shortly after.
  case automatic
  /// Whenever there is something to scroll.
  case visible
  case hidden
  /// Hidden, as SwiftUI spells it for indicators that must not appear even on request.
  case never
}

/// Shows content larger than itself, and moves it with the scroll wheel or trackpad.
///
/// Like SwiftUI's, it fills the space it is offered and lets its content take as much as it
/// needs along `axes`. Everything under it is clipped to its bounds, drawn and hit alike.
///
/// The wheel goes to the innermost scroll view under the pointer; whatever it cannot use — past
/// its end, or along an axis it does not scroll — goes on to the scroll views around it.
public final class ScrollView : SingleChildElement {
  public var axes: Axis
  public var showsIndicators: Bool
  public var indicatorVisibility: ScrollIndicatorVisibility = .automatic
  public var isScrollDisabled: Bool = false

  /// How far the content is scrolled from its top left, in points. Always within
  /// `0...scrollableSize`.
  public private(set) var offset: float2 = .zero

  public private(set) var position: float2 = .zero
  public private(set) var size: float2 = .zero
  public private(set) var contentSize: float2 = .zero

  /// How far the content can scroll along each axis.
  public var scrollableSize: float2 {
    simd_max(self.contentSize - self.size, .zero) * self.axes.size
  }

  // Visited after the content, so it is drawn on top of it.
  private lazy var indicator = ScrollViewIndicator(self)

  public init(
    _ axes: Axis = .vertical, showsIndicators: Bool = true,
    @UIElementBuilder content: () -> [UIElement] = { [] }
  ) {
    self.axes = axes
    self.showsIndicators = showsIndicators

    super.init()

    self.applyContent(content())
  }

  public override func mount(_ context: UIContext) {
    // Laid out where it lands, which positions its content: a write left pending in another
    // context (a panel docked into another window) is not waited for there.
    self.positionPending = false
    self.contextForLayout = context
    context.registerScrollView(self)
  }

  public override func unmount(_ context: UIContext) {
    self.contextForLayout = nil
    context.unregisterScrollView(self)
  }

  /// Its window's context while mounted: what `setOffsetInLayout` writes through.
  private weak var contextForLayout: UIContext?

  override func forEachChild(_ body: (UIElement) -> Void) {
    super.forEachChild(body)
    body(self.indicator)
  }

  override var clipRect: ClipRect? {
    ClipRect(position: self.position, size: self.size)
  }

  public override func debugHierarchy(_ offset: String) {
    print(offset + "ScrollView(size: \(self.size), content: \(self.contentSize), offset: \(self.offset))")
    self.child?.debugHierarchy(offset + "  ")
  }

  // MARK: - Layout

  public override func getSize() -> float2 {
    self.size
  }

  // Asks its content for its ideal length along the axes it scrolls, so the content takes what
  // it needs there: a `Rectangle` its ideal 10 points, not forever.
  /// The text style this scroll view was last laid out under. See `positionContent`.
  private var textScope = TextEnvironment()
  /// What its parent last proposed. With both lengths given the scroll view's size does not
  /// depend on its content, so a content size change stops here: see `contentSizeDidChange`.
  private var lastProposal: ProposedSize? = nil

  private func contentProposal(_ proposal: ProposedSize) -> ProposedSize {
    ProposedSize(
      width: self.axes.horizontal != 0 ? nil : proposal.width,
      height: self.axes.vertical != 0 ? nil : proposal.height
    )
  }

  // Fills what it is offered; asked for its ideal, it is its content's.
  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    if let width = proposal.width, let height = proposal.height {
      return float2(width, height)
    }
    let contentSize = self.child?.measure(self.contentProposal(proposal)) ?? .zero
    return proposal.replacingUnspecified(with: contentSize)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.lastProposal = proposal
    let wasInScrollView = LazyStackViewport.inScrollView
    LazyStackViewport.inScrollView = true
    defer { LazyStackViewport.inScrollView = wasInScrollView }
    self.textScope = TextScope.current
    self.contentSize = self.child?.layoutSize(self.contentProposal(proposal)) ?? .zero
    self.size = proposal.replacingUnspecified(with: self.contentSize)
    return self.size
  }

  // Its content moves as it scrolls, so what the content defines is not passed on.
  public override func guideValue(_ key: AlignmentKey, _ proposal: ProposedSize, _ size: float2) -> Float? {
    self.explicitGuide(key, size)
  }

  public override func calcPosition(_ position: float2) {
    self.position = position
    self.offset = simd_clamp(self.offset, .zero, self.scrollableSize)
    self.positionContent()
  }

  /// Set by a write of `offset` whose content has not been positioned for it yet: the frame
  /// positions it once (`UIContext.flushScrollPositions`), however many writes came first.
  private(set) var positionPending = false

  /// The offset the content was last positioned at. What reads the content's positions before
  /// a pending write is flushed measures from: see `contentOrigin`.
  private var positionedOffset: float2 = .zero

  /// How many times the content was positioned. For tests.
  package private(set) var contentPositionings = 0

  /// Positions the content for the offset written since it last was, if any. What
  /// `UIContext.flushScrollPositions` runs; read paths that need the new positions at once call
  /// that.
  func flushPosition() {
    guard self.positionPending else { return }
    self.positionPending = false
    guard self.mounted else { return }
    self.positionContent()
  }

  // Scrolling moves the content without sizing anything, so it skips the layout pass.
  //
  // Not through `place`: that would slide the content to every new offset in an animated pass.
  // Its placement stays put — scrolling is not the content moving within its container.
  private func positionContent() {
    self.positionPending = false
    self.positionedOffset = self.offset
    guard let child = self.child else { return }
    self.contentPositionings &+= 1
    // Content smaller than the scroll view sits in its middle across the axes it does not
    // scroll, as in SwiftUI.
    let slack = simd_max(self.size - self.contentSize, .zero) * 0.5 * (1 - self.axes.size)
    child.placement = .zero
    // What this scroll view shows, within what the ones around it do, for lazy stacks inside.
    let outer = LazyStackViewport.current
    let shown = ClipRect(position: self.position, size: self.size)
    LazyStackViewport.current = outer.map { $0.intersection(shown) } ?? shown
    defer { LazyStackViewport.current = outer }
    // A lazy stack builds and sizes the rows scrolled into view as it is placed, which may be
    // outside a layout pass: under the text style it was laid out under, not whatever is current.
    TextScope.with(self.textScope) {
      child.layoutPosition(self.position + slack - self.offset)
    }
  }


  // MARK: - Scrolling

  /// Scrolls to `offset`, clamped to what can scroll.
  public func scrollTo(offset: float2, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    // Reaches only what the last layout pass measured.
    let target = simd_clamp(offset, .zero, self.scrollableSize)
    self.indicator.flash(context)
    context.animator.set(self, .offset, from: self.offset, to: target, animation, context) { element, value, context in
      unsafeDowncast(element, to: ScrollView.self).setOffset(float2(packed: value), context)
    }
  }

  /// Stores the offset; the content is positioned for it once, in the frame (H6.2): several
  /// writes in a tick cost one pass, and a write outside the frame costs nothing.
  func setOffset(_ value: float2, _ context: UIContext) -> Void {
    let clamped = simd_clamp(value, .zero, self.scrollableSize)
    guard clamped != self.offset else { return }
    self.offset = clamped
    if !self.positionPending {
      self.positionPending = true
      context.scrollPositionPending(self)
    }
    context.invalidate([.hitGrid, .render])
  }

  /// Moves the content by `delta` — positive y moves it down — and returns what is left of
  /// `delta` for the scroll views around this one.
  func scroll(by delta: float2, _ context: UIContext) -> float2 {
    guard !self.isScrollDisabled else { return delta }
    let old = self.offset
    let target = simd_clamp(old - delta * self.axes.size, .zero, self.scrollableSize)
    // A wheel cancels a running `scrollTo`.
    context.animator.cancel(self, .offset)
    self.setOffset(target, context)
    let used = old - target
    if used != .zero {
      self.indicator.flash(context)
    }
    if delta != .zero { self.onWheel?() }
    var remaining = delta - used
    // Less than a point left over is rounding, not a push past the end.
    remaining.replace(with: 0, where: abs(remaining) .< 0.5)
    return remaining
  }

  /// Scrolls so the part of the content from `origin`, `size` long, lines up with the scroll
  /// view at `anchor` — or, without one, by as little as it takes to show it whole.
  func scrollTo(contentRect origin: float2, size: float2, anchor: Alignment?, _ context: UIContext, animation: UIAnimation?) {
    var target = self.offset
    if let anchor {
      target = origin + (size - self.size) * anchor.offset
    } else {
      let end = origin + size - self.size
      // Past the end: bring the end in. Before the start, or larger than the view: the start.
      target = simd_max(target, end)
      target = simd_min(target, origin)
    }
    target.replace(with: self.offset, where: self.axes.size .== 0)
    self.scrollTo(offset: target, context, animation: animation)
    // Scrolling to an element is followed by reads of where it is now: positioned at once, as
    // before positioning was deferred. Not per frame.
    context.flushScrollPositions()
  }

  /// After the wheel or trackpad tried to move it (whether it moved or was at its end): what a
  /// transcript decides whether it still follows the bottom by.
  var onWheel: (() -> Void)?

  /// Sets the offset from inside a layout pass, before the content is positioned in it: what a
  /// container that keeps a row still or follows the bottom uses once the content's new size is
  /// known. Clamped to what can scroll; cancels a running `scrollTo`.
  func setOffsetInLayout(_ value: float2) {
    let clamped = simd_clamp(value, .zero, self.scrollableSize)
    guard clamped != self.offset, let context = self.contextForLayout else { return }
    context.animator.cancel(self, .offset)
    self.setOffset(clamped, context)
  }

  /// The content's size changed, and it can size itself again on its own, cheaply: an editor
  /// whose lines grew, a row that grew. Sizes it again, keeping the offset within reach, and
  /// moves the offset by `delta` — what keeps the view still when content above it changed
  /// height (a scroll anchor). Without a layout pass, unless the scroll view's own size depends
  /// on its content.
  public func contentSizeDidChange(_ context: UIContext, offsetBy delta: float2 = .zero) {
    guard let child = self.child else { return }
    guard let proposal = self.lastProposal, proposal.width != nil, proposal.height != nil else {
      context.invalidate(.layout)
      return
    }
    let size = TextScope.with(self.textScope) { child.relayoutSize(self.contentProposal(proposal)) }
    let sizeChanged = size != self.contentSize
    self.contentSize = size
    let target = simd_clamp(self.offset + delta * self.axes.size, .zero, self.scrollableSize)
    guard sizeChanged || target != self.offset else { return }
    if target != self.offset {
      context.animator.cancel(self, .offset)
      self.offset = target
    }
    self.positionContent()
    context.invalidate([.hitGrid, .render])
  }

  /// Scrolls by as little as it takes to show the content's rect from `origin`, `size` long,
  /// `margin` clear of the edges — and not at all when it shows already. For a caret.
  func scrollToVisible(contentRect origin: float2, size: float2, margin: float2, _ context: UIContext) {
    let low = origin - margin
    let high = origin + size + margin
    var target = simd_max(self.offset, high - self.size)
    target = simd_min(target, low)
    target.replace(with: self.offset, where: self.axes.size .== 0)
    target = simd_clamp(target, .zero, self.scrollableSize)
    guard target != self.offset else { return }
    context.animator.cancel(self, .offset)
    self.setOffset(target, context)
    // A caret is revealed and then read where it is (input methods, the next edit): at once.
    self.flushPosition()
  }

  // MARK: - Modifiers

  /// Stops the wheel scrolling this view; it goes on to the scroll views around it instead.
  /// Sets this view's own flag and returns it.
  public func scrollDisabled(_ disabled: Bool) -> Self {
    self.isScrollDisabled = disabled
    return self
  }

  /// When the scroll bars show. Sets this view's own visibility and returns it.
  public func scrollIndicators(_ visibility: ScrollIndicatorVisibility) -> Self {
    self.indicatorVisibility = visibility
    return self
  }

  /// Where the content's top left corner is laid out, in the window: as its elements are
  /// positioned now, so a position read from one of them less this is where it sits in the
  /// content, even with a write not yet flushed.
  var contentOrigin: float2 {
    self.position - self.positionedOffset
  }
}

// MARK: - Indicators

/// A scroll view's scroll bars. Drawn over its content, inside its clip.
final class ScrollViewIndicator : UIRenderableElement {
  private unowned let scrollView: ScrollView
  private(set) var opacity: Float = 0

  static let thickness: Float = 5
  static let inset: Float = 2
  private static let minLength: Float = 20
  static let color: float4 = .scrollIndicator

  init(_ scrollView: ScrollView) {
    self.scrollView = scrollView
    super.init()
  }

  override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
  }

  override func unmount(_ context: UIContext) {
    self.holdPending = false
    context.unregisterRenderableView(self)
  }

  private var visibility: ScrollIndicatorVisibility {
    self.scrollView.showsIndicators ? self.scrollView.indicatorVisibility : .hidden
  }

  /// How long the bars stay after the last scroll before they fade.
  private static let hold: Double = 0.8

  /// When the bars were last flashed, on the context's clock.
  private var lastFlash: Double = 0
  /// A hold is running: the bars are fully shown and wait for the fade to start.
  private var holdPending = false

  /// Shows the bars, then fades them out once scrolling stops — when they come and go.
  ///
  /// While the bars are shown and waiting to fade, a flash only moves `lastFlash`: the animation
  /// is not restarted on every scroll tick. When the hold runs out, `holdEnded` starts the fade,
  /// or holds again for what is left of the time since the last flash.
  func flash(_ context: UIContext) {
    guard self.visibility == .automatic else { return }
    self.lastFlash = context.clock()
    if self.holdPending { return }
    context.animator.set(self, .opacity, from: self.opacity, to: 1, nil, context) { element, value, context in
      unsafeDowncast(element, to: ScrollViewIndicator.self).opacity = value.x
      context.invalidate()
    }
    self.startHold(Self.hold, context)
  }

  private func startHold(_ seconds: Double, _ context: UIContext) {
    self.holdPending = true
    // Moves only the unused second component, so the bars stay fully shown and nothing redraws.
    context.animator.run(
      self, .opacity, from: SIMD4(1, 0, 0, 0), to: SIMD4(1, 1, 0, 0), UIAnimation.linear(Float(seconds)), context,
      restart: true, group: nil,
      apply: { _, _, _ in },
      completion: { [weak self, weak context] in
        guard let self, let context else { return }
        self.holdEnded(context)
      }
    )
  }

  private func holdEnded(_ context: UIContext) {
    guard self.holdPending else { return }
    let left = Self.hold - (context.clock() - self.lastFlash)
    if left > 0.001 {
      self.startHold(left, context)
      return
    }
    self.holdPending = false
    context.animator.run(
      self, .opacity, from: SIMD4(1, 0, 0, 0), to: .zero, UIAnimation.easeOut(0.3), context,
      restart: true, group: nil,
      apply: { element, value, context in
        unsafeDowncast(element, to: ScrollViewIndicator.self).opacity = value.x
        context.invalidate()
      },
      completion: nil
    )
  }

  override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    let opacity: Float
    switch self.visibility {
    case .automatic: opacity = self.opacity
    case .visible: opacity = 1
    case .hidden, .never: return
    }
    guard opacity * effect.opacity > 0 else { return }

    let view = self.scrollView
    var color = Self.color
    color.w *= opacity * effect.opacity
    let both = view.scrollableSize.x > 0 && view.scrollableSize.y > 0
    // Each bar stops short of the corner the other one runs into.
    let corner = both ? Self.thickness + Self.inset : 0

    for axis in 0..<2 where view.scrollableSize[axis] > 0 {
      let cross = 1 - axis
      let track = view.size[axis] - Self.inset * 2 - corner
      guard track > 0 else { continue }
      let length = min(max(track * view.size[axis] / view.contentSize[axis], Self.minLength), track)
      let progress = view.offset[axis] / view.scrollableSize[axis]

      var origin = float2()
      origin[axis] = view.position[axis] + Self.inset + (track - length) * progress
      origin[cross] = view.position[cross] + view.size[cross] - Self.inset - Self.thickness
      var size = float2()
      size[axis] = length
      size[cross] = Self.thickness

      let drawn = effect.apply(to: origin)
      let drawnSize = size * effect.scale
      // origin -> top left
      renderer.draw(square: Square(position: drawn - renderer.size * 0.5 + drawnSize * 0.5, size: drawnSize, color: color))
    }
  }
}
