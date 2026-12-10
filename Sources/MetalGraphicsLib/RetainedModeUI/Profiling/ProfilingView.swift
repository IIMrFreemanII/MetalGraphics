import AppKit
import simd

/// What the profiler's three retained widgets (`FrameStrip`, `TimelineTrack`, `FlameGraph`) have
/// in common: one element drawn by a `ProfilingEngine` it owns (the engine the immediate
/// `ui.frameStrip` and friends draw with, so the two match to the pixel), hovered, pressed,
/// dragged and scrolled like a canvas, and named to automation by its `label`.
///
/// It redraws when the engine's data changes and on hover and drags, and costs nothing otherwise.
/// A subclass says what the pointer means: `pointerMoved`, `pressBegan`, `pressMoved`,
/// `pressEnded` and `scrolled`, all in points from its top left.
public class ProfilingView: UIRenderableElement, Hittable, CanvasInputTarget, PointerHandling, AutomationLabelled {
  /// What it reports itself as to automation.
  public var label: String

  public var onHover: ((Bool, Input) -> Void)? { nil }
  public var onTap: ((Input) -> Void)? { nil }
  public private(set) var onPress: ((Bool, Input) -> Void)?
  public private(set) var onDrag: ((Input) -> Void)?
  public var pointer: PointerHandlers?
  public var isHovered = false
  public var isPressed = false
  public private(set) var hitPosition = float2.zero
  public private(set) var hitSize = float2.zero

  /// The window's context while mounted.
  public private(set) weak var context: UIContext?

  /// Where the button went down (local), and whether the pointer has moved far enough since for
  /// it to be a drag.
  private var pressPoint = float2.zero
  private var pressCount = 0
  private var isDragging = false

  /// How wide it is when nothing proposes a width.
  public static let idealWidth: Float = 480

  init(label: String) {
    self.label = label
    super.init()
    self.onPress = { [unowned self] down, input in self.press(down, input) }
    self.onDrag = { [unowned self] input in self.drag(input) }
    self.onContinuousHover = { [unowned self] phase in self.hovered(phase) }
  }

  // MARK: For subclasses

  /// The engine this draws with.
  var profilingEngine: ProfilingEngine { fatalError("subclass") }
  /// The height it takes when the proposal gives none.
  var idealHeight: Float { 0 }
  /// Whether a proposed height is taken (a strip) or the content's height is (rows).
  var takesProposedHeight: Bool { false }
  func pointerMoved(_ local: float2?) {}
  func pressBegan(_ local: float2, count: Int) {}
  func pressMoved(_ local: float2, from press: float2, dragging: Bool) {}
  func pressEnded(_ local: float2, from press: float2, dragged: Bool, count: Int, inside: Bool) {}
  func scrolled(_ local: float2, _ input: Input) -> Bool { false }

  /// Asks for a redraw, or a layout when the height it needs moved.
  func invalidate(layout: Bool = false) {
    guard let context = self.context else { return }
    if layout { context.invalidateLayout(of: self) } else { context.invalidate(.render) }
  }

  // MARK: Automation

  package var automationLabel: String? { self.label }

  // MARK: Tree

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
    context.registerHittableView(self)
  }

  public override func unmount(_ context: UIContext) {
    context.unregisterHittableView(self)
    context.unregisterRenderableView(self)
    self.context = nil
    self.isHovered = false
    self.isPressed = false
    self.isDragging = false
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    let width = max(proposal.width ?? Self.idealWidth, 0)
    let height = self.takesProposedHeight ? max(proposal.height ?? self.idealHeight, 0) : self.idealHeight
    return float2(width, height)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.hitSize = self.sizeThatFits(proposal)
    self.profilingEngine.layout(size: self.hitSize)
    return self.hitSize
  }

  public override func getSize() -> float2 { self.hitSize }
  public override func calcPosition(_ position: float2) { self.hitPosition = position }
  public override var paintBounds: ClipRect? { ClipRect(position: self.hitPosition, size: self.hitSize) }

  public func hitTest(_ point: float2) -> Bool {
    let local = point - self.hitPosition
    return local.x >= 0 && local.y >= 0 && local.x < self.hitSize.x && local.y < self.hitSize.y
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, self.hitSize.x > 0 else { return }
    let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
    self.profilingEngine.draw(renderer, origin: origin, opacity: effect.opacity, scale: effect.scale)
  }

  // MARK: Input

  @inline(__always) private func local(_ input: Input) -> float2 { input.mousePosition - self.hitPosition }

  private func hovered(_ phase: HoverPhase) {
    switch phase {
    case .active(let point): self.pointerMoved(point)
    case .ended: if !self.isPressed { self.pointerMoved(nil) }
    }
  }

  private func press(_ down: Bool, _ input: Input) {
    let point = self.local(input)
    if down {
      self.pressPoint = point
      self.pressCount = input.clickCount
      self.isDragging = false
      self.pressBegan(point, count: self.pressCount)
    } else {
      let dragged = self.isDragging
      self.isDragging = false
      self.pressEnded(point, from: self.pressPoint, dragged: dragged, count: self.pressCount, inside: self.hitTest(input.mousePosition))
      self.pointerMoved(self.hitTest(input.mousePosition) ? point : nil)
    }
  }

  private func drag(_ input: Input) {
    let point = self.local(input)
    if !self.isDragging {
      let moved = point - self.pressPoint
      let limit = ProfilingMetrics.dragThreshold
      if simd_length_squared(moved) >= limit * limit { self.isDragging = true }
    }
    self.pressMoved(point, from: self.pressPoint, dragging: self.isDragging)
    self.pointerMoved(point)
  }

  package func handleScroll(_ input: Input) -> Bool { self.scrolled(self.local(input), input) }
  package func beginMiddleDrag(at point: float2) {}
  package func moveMiddleDrag(to point: float2) {}
}
