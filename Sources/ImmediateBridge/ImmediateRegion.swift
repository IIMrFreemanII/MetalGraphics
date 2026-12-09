import ImmediateUI
import QuartzCore
import MetalGraphicsLib
import simd

/// An immediate-mode region in a retained tree: `frame` runs, inside this element's rect, every
/// frame the region needs drawing, while the retained tree around it stays as it is. For the part
/// of a screen that changes every frame: a live graph, an inspector, a game view's HUD.
///
///     VStack {
///       Text("Profiler")
///       ImmediateRegion(mode: .continuous) { ui in
///         ui.text("Frame \(stats.frame): \(stats.ms, precision: 2) ms")
///       }
///       .frame(height: 120)
///     }
///
/// It fills what it is offered, like a flexible frame. The pointer reaches it through the
/// retained hit grid, so a retained popover over it takes the pointer first; key presses reach
/// it after a press inside it, until a press elsewhere. It asks the retained tree to draw again
/// only while the pointer is active over it, while something in it animates, and every frame in
/// `.continuous` mode: an idle region costs nothing. Automation sees its items under the window.
public final class ImmediateRegion: UIRenderableElement, Hittable, UIFrameObserver, AutomationItemSource {
  public let content = ImmediateContext()
  public var mode: ImmediateContent.Mode
  private let body: (ImmediateContext) -> Void
  public private(set) var position = float2()
  public private(set) var size = float2()
  private weak var input: Input?
  private var start: Double?
  private var lastTime: Double = 0
  private var hasKeys = false
  private var forceFrame = true
  private var hovering = false
  /// The theme in effect where the region was last drawn: a theme scope's, if one is around it.
  private var scopedTheme: Theme?
  private weak var uiContext: UIContext?

  public init(mode: ImmediateContent.Mode = .onDemand, frame: @escaping (ImmediateContext) -> Void) {
    self.mode = mode
    self.body = frame
    super.init()
  }

  // MARK: Tree

  public override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
    context.registerHittableView(self)
    context.addFrameObserver(self)
    self.forceFrame = true
  }

  public override func unmount(_ context: UIContext) {
    context.unregisterRenderableView(self)
    context.unregisterHittableView(self)
    context.removeFrameObserver(self)
  }

  /// What it takes when offered nothing.
  public static let idealSize = float2(200, 100)

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    proposal.replacingUnspecified(with: Self.idealSize)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    let size = proposal.replacingUnspecified(with: Self.idealSize)
    if size != self.size { self.forceFrame = true }
    self.size = size
    return size
  }

  public override func calcPosition(_ position: float2) {
    if position != self.position { self.forceFrame = true }
    self.position = position
  }

  public override func getSize() -> float2 { self.size }

  // MARK: Pointer (through the retained hit grid)

  public var hitPosition: float2 { self.position }
  public var hitSize: float2 { self.size }
  public var isHovered = false
  public var isPressed = false
  public var onTap: ((Input) -> Void)? { nil }
  public private(set) lazy var onHover: ((Bool, Input) -> Void)? = { [unowned self] hovered, _ in
    self.hovering = hovered
    self.forceFrame = true
  }
  public private(set) lazy var onPress: ((Bool, Input) -> Void)? = { [unowned self] _, _ in self.forceFrame = true }
  public private(set) lazy var onDrag: ((Input) -> Void)? = { [unowned self] _ in self.forceFrame = true }
  public var pointer: PointerHandlers? { nil }

  public func hitTest(_ point: float2) -> Bool {
    point.x >= self.position.x && point.y >= self.position.y
      && point.x < self.position.x + self.size.x && point.y < self.position.y + self.size.y
  }

  // MARK: Frames

  /// After the retained tree's update (its layout done, its hit grid updated): runs the region's
  /// frame when it needs one — input over it, keys it holds, something animating, `.continuous`
  /// — and asks for a render when that frame changed what it draws. Input is handled here, not in
  /// `render`, so frames that update without drawing (automation's) still reach it.
  public func frameDidUpdate(_ input: Input, _ context: UIContext) {
    self.input = input
    self.uiContext = context
    let over = self.hovering || self.isHovered || self.isPressed
    if input.leftMouseDown || input.rightMouseDown { self.hasKeys = over }
    let pointerActive = over && (input.mouseDelta != .zero || input.leftMouseDown || input.leftMouseUp
      || input.leftMousePressed || input.rightMouseDown || input.scrollDelta != .zero)
    let keysActive = self.hasKeys && (!input.keyPresses.isEmpty || !input.textInputs.isEmpty)
    // The pointer just left: one more frame so hover states clear.
    let left = self.wasOver && !over
    self.wasOver = over
    guard self.forceFrame || pointerActive || keysActive || left || self.mode == .continuous || self.content.wantsMoreFrames,
          self.size.x > 0, self.size.y > 0, let theme = self.scopedTheme ?? context.graphics?.theme else { return }
    // The window's clock: the wall clock, or a headless window's fake one.
    let now = context.clock()
    if self.start == nil {
      self.start = now
      self.lastTime = now
    }
    let delta = Float(now - self.lastTime)
    self.lastTime = now
    self.forceFrame = false
    let ui = self.content
    ui.origin = self.position
    ui.pointerAllowed = over
    ui.keysAllowed = self.hasKeys
    ui.beginFrame(size: self.size, input: input, theme: theme, time: now - self.start!, deltaTime: delta)
    self.body(ui)
    ui.endFrame()
    if ui.needsRender { context.invalidate(.render) }
    // Animating, or a click whose result shows next frame: keep the window's frames coming.
    if ui.wantsMoreFrames || self.mode == .continuous { context.requestFrame() }
  }
  private var wasOver = false

  /// Draws the region's last frame where the region is now.
  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard self.size.x > 0, self.size.y > 0 else { return }
    // Drawn under a theme scope (a dark canvas in a light window): record with its theme next
    // frame, and draw this one again then.
    let scoped = renderer.theme
    if scoped !== self.scopedTheme {
      self.scopedTheme = scoped
      self.forceFrame = true
      self.uiContext?.requestFrame()
    }
    self.content.origin = effect.apply(to: self.position)
    self.content.render(renderer)
    self.content.didRender()
    renderer.theme = scoped
  }

  public override var paintBounds: ClipRect? { ClipRect(position: self.position, size: self.size) }

  // MARK: Automation

  public func automationItems() -> [AutomationItem] {
    ImmediateContent.items(of: self.content, offset: self.position)
  }
}
