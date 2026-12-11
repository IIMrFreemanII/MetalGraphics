import QuartzCore
import simd

/// What a change has made stale. `UIContext.invalidate(_:)` expands it to everything that
/// follows from it, so callers only name the direct effect.
public struct Invalidation: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let render    = Invalidation(rawValue: 1 << 0)
  public static let layout    = Invalidation(rawValue: 1 << 1)
  public static let hitGrid   = Invalidation(rawValue: 1 << 2)
  /// The tree-order lists: what is drawn, and what is hit-tested, in which order.
  public static let treeOrder = Invalidation(rawValue: 1 << 3)

  public static let all: Invalidation = [.render, .layout, .hitGrid, .treeOrder]
}

/// Something that asked to run again at a time: a caret's blink, a drag's autoscroll. See
/// `UIContext.requestWake(at:for:)`.
public protocol WakeTarget: AnyObject {
  func wake(_ context: UIContext, now: Double)
}

/// Something a press drags that Escape cancels. See `UIContext.escapeTarget`.
protocol EscapeCancellable: AnyObject {
  func cancelOnEscape()
}

public class UIContext {
  private var renderableViews: [ObjectIdentifier : UIRenderableElement] = [:]
  private var hittableViews: [ObjectIdentifier : any Hittable] = [:]

  /// Registered renderables in the order they are drawn: tree pre-order, so a parent is drawn
  /// before its children and an earlier sibling's whole subtree before a later sibling.
  ///
  /// `Graphics2D` stacks each draw call on top of the previous one, so this order is the z-order.
  /// Sorting the registry by a per-element depth instead left ties — a `Background` and its
  /// content shared one — to dictionary hash order, and a background could cover what it sits
  /// behind.
  private var paintOrder: [UIRenderableElement] = []

  /// Registered hittable views in the same tree pre-order, so the last one is the one drawn on
  /// top. Built by the same walk as `paintOrder`, which is what keeps what is clicked and what
  /// is seen from disagreeing.
  private var hitOrder: [any Hittable] = []

  /// Every element with an effect in the tree — each `EffectElement`, and each element that is
  /// sliding — in pre-order, so a parent always comes before its children. `effectParents[i]` is the index of the nearest effect above `effectOrder[i]`,
  /// or -1, and `paintEffects[i]` the nearest effect above `paintOrder[i]`, or -1.
  ///
  /// Indices rather than references, so resolving is one pass over a flat array per frame, each
  /// effect composed once onto its already-resolved parent, instead of each renderable walking
  /// up its own chain.
  private var effectOrder: [UIElement] = []
  private var effectParents: [Int] = []
  private var effectResolved: [EffectState] = []
  private var paintEffects: [Int] = []

  /// Every `ShadowElement` in the tree, in pre-order like `effectOrder`. `shadowParents[i]` is
  /// the nearest shadow above `shadowOrder[i]`, or -1, `shadowEffects[i]` the nearest effect at
  /// or above it, `shadowClips[i]` the nearest clip above it, or -1, and `paintShadows[i]` the
  /// nearest shadow above `paintOrder[i]`, or -1. `shadowResolved[i]` is resolved each frame,
  /// scaled by the effects above it.
  private var shadowOrder: [ShadowElement] = []
  private var shadowParents: [Int] = []
  private var shadowEffects: [Int] = []
  private var shadowClips: [Int] = []
  private var shadowResolved: [ShadowState] = []
  private var paintShadows: [Int] = []

  /// Every `BlurElement` in the tree, in pre-order like `shadowOrder`. `blurParents[i]` is the
  /// nearest blur above `blurOrder[i]`, or -1, `blurEffects[i]` the nearest effect at or above
  /// it, and `paintBlurs[i]` the nearest blur above `paintOrder[i]`, or -1. `blurResolved[i]` is
  /// resolved each frame: its standard deviation combined with every blur above it.
  private var blurOrder: [BlurElement] = []
  private var blurParents: [Int] = []
  private var blurEffects: [Int] = []
  private var blurResolved: [Float] = []
  private var paintBlurs: [Int] = []

  /// Every `TextStyleElement` that sets a colour, in pre-order; `paintForegrounds[i]` is the
  /// nearest one above `paintOrder[i]`, or -1. Nearest wins, so there is nothing to resolve: the
  /// render loop hands the renderer that one's colour, which its texts draw in.
  private var foregroundOrder: [TextStyleElement] = []
  private var paintForegrounds: [Int] = []

  /// Every mounted `ThemeScopeElement` in the tree, in pre-order; `paintThemes[i]` is the
  /// nearest one above `paintOrder[i]`, or -1 for the window's theme. Nearest wins, as for
  /// foregrounds: the render loop hands the renderer that scope's theme. Empty, and never read,
  /// in a window without scopes.
  private var themeOrder: [ThemeScopeElement] = []
  private var paintThemes: [Int] = []
  /// How many scopes are mounted: while none are, nothing looks for one.
  private var themeScopeCount = 0

  /// Every element that clips what is under it, in pre-order like `effectOrder`.
  /// `clipParents[i]` is the nearest clip above `clipOrder[i]`, or -1, `clipEffects[i]` the
  /// nearest effect at or above it, or -1. `paintClips` and `hitClips` are the nearest clip
  /// above each entry of `paintOrder` and `hitOrder`, or -1.
  ///
  /// Resolved each frame: `clipResolved[i]` is the rect the clip and all above it leave,
  /// `clipOwnRects[i]` and `clipRadii[i]` its own rounded rect, `clipRounded[i]` the nearest
  /// rounded clip at or above it, or -1, and `clipGPU[i]` its index in this frame's
  /// `Graphics2D` clip table, or -1 until something is drawn under it.
  private var clipOrder: [UIElement] = []
  private var clipParents: [Int] = []
  private var clipEffects: [Int] = []
  private var clipResolved: [ClipRect] = []
  private var clipOwnRects: [ClipRect] = []
  private var clipRadii: [float4] = []
  private var clipRounded: [Int] = []
  private var clipGPU: [Int32] = []
  private var paintClips: [Int] = []
  private var hitClips: [Int] = []
  /// The nearest element of `hitOrder` each sits in, or -1: what a hover spreads out along.
  private var hitParents: [Int32] = []

  /// Mounted scroll views, and those in the tree in pre-order with the clip above each, which
  /// is where the wheel is routed from.
  private var scrollViews: [ObjectIdentifier : ScrollView] = [:]
  private var scrollOrder: [ScrollView] = []
  private var scrollClips: [Int] = []

  /// Mounted focusable elements and key handlers, and those in the tree in pre-order, which is
  /// the order Tab moves focus in. `focusClips[i]` is the clip above `focusOrder[i]`, or -1, and
  /// `focusKeys[i]` the nearest key handler at or above it, or -1. `keyParents[i]` is the nearest
  /// key handler above `keyOrder[i]`, or -1, and `keyNeedsFocus[i]` whether it belongs to a
  /// focusable element — is inside one, or wraps one with nothing but single-child elements in
  /// between, as `.focusable().onKeyPress` does. A press walks up from the focused element
  /// through these indices, not through `UIElement.parent`.
  private var focusables: [ObjectIdentifier : FocusableElement] = [:]
  private var keyHandlers: [ObjectIdentifier : KeyPressElement] = [:]
  private var focusOrder: [FocusableElement] = []
  private var focusClips: [Int] = []
  /// False for a focusable under `.allowsHitTesting(false)`: Tab reaches it, a click does not.
  private var focusClickable: [Bool] = []
  private var focusKeys: [Int] = []
  private var keyOrder: [KeyPressElement] = []
  private var keyParents: [Int] = []
  private var keyNeedsFocus: [Bool] = []

  /// The element key presses go to first. See `dispatchKeys(_:)`.
  public private(set) var focused: FocusableElement? = nil

  /// Popovers and modal presentations on screen, bottom first: roots of their own, laid out
  /// after the app's tree and collected after it, so they draw and hit above everything, outside
  /// every clip. Empty almost always, and then they cost nothing. See `present(_:parent:)`.
  var overlays: [OverlayLayer] = []

  /// Overlay roots for owner-thread automation inspection, in presentation order.
  package var automationOverlays: [UIElement] { self.overlays }

  /// Where the topmost modal overlay starts in `focusOrder`, `keyOrder`, `scrollOrder` and
  /// `dropOrder`: what is before it is under the modal, and gets no clicks, keys, scrolls or
  /// drops. 0 while no modal is up. Set by `rebuildTreeOrder`.
  private var modalFocusStart = 0
  private var modalKeyStart = 0
  private var modalScrollStart = 0
  private var modalDropStart = 0

  /// The `.sheet`, `.alert` and other presentation modifiers mounted in this tree, so a
  /// presentation going away can dismiss the ones shown from inside it.
  var presentations: [PresentationElement] = []

  /// How many modal presentations in windows of their own block this tree: while any does,
  /// nothing in it is hovered, pressed, tapped, focused, scrolled or offered keys. See
  /// `blockInput()`.
  public private(set) var inputBlocks = 0
  /// A pointer nowhere, which what is hovered is updated to while input is blocked.
  private lazy var parkedInput: Input = {
    let input = Input()
    input.apply(.pointerExited)
    return input
  }()

  /// Mounted drop destinations, and those in the tree in pre-order with the clip above each,
  /// which is where a drag looks for its target. See `routeDrop`.
  private var dropTargets: [ObjectIdentifier : DropDestinationBase] = [:]
  private var dropOrder: [DropDestinationBase] = []
  private var dropClips: [Int] = []

  /// What an Escape press cancels besides a drag and drop: a dock drag, which is its own. Set
  /// for as long as it lasts.
  weak var escapeTarget: (any EscapeCancellable)?

  /// The drag in progress, if any. See `beginDrag`.
  private(set) var drag: DragSession? = nil
  /// The element whose drawing follows the pointer during the drag, found in `collect` by
  /// identity, which is cheaper than reading the session's weak reference per element.
  private var ghostID: ObjectIdentifier? = nil

  /// Drives every running animation, once per frame from `update`.
  public let animator = Animator()

  public private(set) var pending: Invalidation = .all

  /// The animation of the latest animated change that invalidated layout since the last pass,
  /// and the `withAnimation` groups those changes belong to, held open until the pass has
  /// started its slides. See `UIElement.place(_:at:in:)`.
  private var layoutAnimation: UIAnimation? = nil
  private var layoutGroups: [AnimationGroup] = []
  public private(set) var hitGrid = HittableGrid2D(position: .zero, size: SIMD2<Int>(10, 10), cellSize: 50)

  /// The pointer's shape: what is under it asks for, or what the element it pressed does. The
  /// view shows it as a cursor.
  public var pointerStyle: PointerStyle { self.hitGrid.pointerStyle }

  /// Set when an element under the pointer changes its pointer style: re-resolved at the end of
  /// the frame, without a hit test.
  var pointerStyleStale = false

  /// How many times anything invalidated the hit grid: a re-hover waits for a frame in which
  /// this does not move, so it runs once content has come to rest rather than every frame of
  /// an animation.
  private var hitInvalidations: UInt32 = 0
  /// How many times the hit grid was rebuilt. For tests.
  private(set) var hitGridRebuilds = 0
  /// How many layout passes ran. For tests.
  private(set) var layoutPasses = 0
  #if MG_PROFILER
  /// The tree order was rebuilt since a recording last got the element tree.
  private var profilerTreeStale = false
  #endif
  private var lastSize: float2 = .zero
  private var afterLayoutWork: [() -> Void] = []

  public var needsRender: Bool { self.pending.contains(.render) }

  /// Nothing to draw, nothing animating, nothing left for the next frame: until input or a write
  /// arrives, frames would find nothing to do. A window pauses its frames then.
  public var isIdle: Bool {
    !self.frameRequested && !self.needsRender && self.animator.isIdle && self.afterLayoutWork.isEmpty && !self.hasDueWake
      && !self.hitGrid.hasContinuousCanvasMotion
  }

  /// A wake whose time has come: the next frame has work.
  private var hasDueWake: Bool {
    guard !self.wakes.isEmpty, let next = self.nextWakeTime else { return false }
    return next <= self.clock()
  }

  // MARK: - Wakes

  private struct Wake {
    var time: Double
    weak var target: (any WakeTarget)?
  }

  private var wakes: [Wake] = []

  /// Runs `target.wake` in the first frame at or after `time`, on this context's clock. One wake
  /// per target: asking again moves it. Unlike an animation, a wake does not keep frames coming
  /// until then: an idle window pauses, and its renderer arms a timer for the earliest wake.
  public func requestWake(at time: Double, for target: any WakeTarget) {
    if let index = self.wakes.firstIndex(where: { $0.target === target }) {
      self.wakes[index].time = time
    } else {
      self.wakes.append(Wake(time: time, target: target))
    }
  }

  public func cancelWake(for target: any WakeTarget) {
    self.wakes.removeAll { $0.target === target || $0.target == nil }
  }

  /// The earliest wake asked for, if any.
  public var nextWakeTime: Double? {
    var earliest: Double? = nil
    for wake in self.wakes where wake.target != nil {
      earliest = min(earliest ?? wake.time, wake.time)
    }
    return earliest
  }

  /// Runs the wakes that are due, each once.
  private func fireWakes(_ now: Double) {
    guard self.wakes.contains(where: { $0.time <= now }) else { return }
    var due: [any WakeTarget] = []
    self.wakes.removeAll { wake in
      guard let target = wake.target else { return true }
      if wake.time <= now {
        due.append(target)
        return true
      }
      return false
    }
    for target in due {
      target.wake(self, now: now)
    }
  }

  /// Whether the window is the one receiving keys, as of the last frame.
  public private(set) var isWindowKey = true

  // MARK: - Text input

  /// The focused element's text for input methods, or `.inactive`.
  func textInputSnapshot() -> TextInputSnapshot {
    guard let focused = self.focused, focused.mounted, let client = focused.textInputClient else { return .inactive }
    return client.textInputSnapshot()
  }

  /// The time animations start and advance by. Tests swap it for a fake clock so frames can be
  /// stepped deterministically; `update` reads it once per frame when no `time` is passed.
  public var clock: () -> Double = CACurrentMediaTime

  /// The renderer the last `update` ran for: lets a control change how frames are drawn, such as
  /// `Graphics2D.sceneData.debug`.
  public private(set) weak var graphics: Graphics2D?

  /// The window this tree is in, with its per-window storage. Set by `RootViewRenderer`; nil in
  /// a tree hosted any other way, such as a test harness.
  public var scene: WindowScene?

  public init() {}

  /// The look this window draws with: every draw reads it from the renderer, which `render`
  /// hands it to first. Set by `setTheme`.
  public private(set) var theme: Theme = Theme.current

  /// Bumped by every `setTheme`, so an element that applied a theme can tell it is stale.
  public private(set) var themeGeneration = 0

  /// Draws with `theme` from the next frame. Colours are resolved when drawn, so for them this
  /// is only a render; elements that keep more of a theme (`ThemeObserving`) are told. A theme
  /// with other type lays the tree out again.
  public func setTheme(_ theme: Theme) {
    guard theme !== self.theme else { return }
    let relayout = theme.typography != self.theme.typography
    self.theme = theme
    self.themeGeneration += 1
    ThreadState.current.theme = theme
    self.invalidate(relayout ? .layout : .render)
    // Walks a copy: an observer may mount or unmount others.
    let observers = self.themeObservers
    for entry in observers {
      guard let element = entry.element, let observer = element as? ThemeObserving else { continue }
      observer.themeDidChange(self.theme(for: element), self)
    }
  }

  /// The theme `element` draws with: its nearest `ThemeScopeElement`'s, or the window's. Walks
  /// up only while a scope is mounted; for mounting and theme changes, not per frame.
  public func theme(for element: UIElement) -> Theme {
    guard self.themeScopeCount > 0, let scope = element.nearestAncestor(ThemeScopeElement.self) else {
      return self.theme
    }
    return scope.resolve()
  }

  func addThemeScope(_ scope: ThemeScopeElement) {
    self.themeScopeCount += 1
    self.addThemeObserver(scope)
  }

  func removeThemeScope(_ scope: ThemeScopeElement) {
    self.themeScopeCount -= 1
    self.removeThemeObserver(scope)
  }

  /// Tells the theme observers inside `scope` that it draws with another theme now.
  func themeChanged(inside scope: ThemeScopeElement) {
    let observers = self.themeObservers
    for entry in observers {
      guard let element = entry.element, element !== scope, let observer = element as? ThemeObserving else { continue }
      var current = element.parent
      while let ancestor = current, ancestor !== scope { current = ancestor.parent }
      if current === scope {
        observer.themeDidChange(self.theme(for: element), self)
      }
    }
  }

  /// Where the window's title bar is over the tree: see `TitleBarInsets`. Set by
  /// `setTitleBar`.
  public private(set) var titleBar = TitleBarInsets.zero

  /// The empty parts of the title bar's row, as the last layout left them: where a press drags
  /// the window. What `onTitleBarDragRegions` was last told.
  public private(set) var titleBarDragRegions: [float4] = []

  /// Told when `titleBarDragRegions` changes, after a layout: what the window's view reads a
  /// press against.
  public var onTitleBarDragRegions: (([float4]) -> Void)?

  /// Lays the tree out under a title bar where `insets` says, from the next frame. Once per
  /// window resize or full-screen change at most.
  public func setTitleBar(_ insets: TitleBarInsets) {
    guard insets != self.titleBar else { return }
    self.titleBar = insets
    self.invalidate(.layout)
  }

  private struct ThemeObserver {
    weak var element: UIElement?
  }
  /// The mounted elements `setTheme` tells. Touched only on mount, unmount and a theme change.
  private var themeObservers: [ThemeObserver] = []

  /// Tells `element` of every theme change while it is mounted: call on mount.
  public func addThemeObserver(_ element: UIElement & ThemeObserving) {
    self.themeObservers.append(ThemeObserver(element: element))
  }

  /// Call on unmount.
  public func removeThemeObserver(_ element: UIElement & ThemeObserving) {
    self.themeObservers.removeAll { $0.element == nil || $0.element === element }
  }

  // MARK: - Invalidation

  /// `animation` is for discrete changes that move other elements: inserting, removing or
  /// reordering children, or a new text or alignment. Elements the next layout pass moves within
  /// their container then slide to their new place with it. Writes from a running animation never
  /// pass one — they already move a little every frame.
  public func invalidate(_ kinds: Invalidation = .render, animation: UIAnimation?) -> Void {
    if let animation, kinds.contains(.layout) {
      self.layoutAnimation = animation
      if let group = UITransaction.group, !self.layoutGroups.contains(where: { $0 === group }) {
        self.animator.hold(group)
        self.layoutGroups.append(group)
      }
    }
    self.invalidate(kinds)
  }

  /// `element` changed what it measures — its size, or how it sizes what is inside — and
  /// nothing else did: the next pass sizes it and its containers again, and skips every other
  /// subtree that is offered what it was last time. Prefer it to `invalidate(.layout)`, which
  /// sizes the whole window again, wherever the change is that element's own.
  public func invalidateLayout(of element: UIElement, animation: UIAnimation? = nil) -> Void {
    Profiler.redraw(element: element.profilerID, type: type(of: element), flags: .layout)
    element.markNeedsLayout()
    if let animation {
      self.layoutAnimation = animation
      if let group = UITransaction.group, !self.layoutGroups.contains(where: { $0 === group }) {
        self.animator.hold(group)
        self.layoutGroups.append(group)
      }
    }
    self.addPending([.layout, .hitGrid, .render])
  }

  /// For an element that changes what is inside it while it is being sized (the parts a narrow
  /// window drops, decided from the width it is offered), before it sizes its children: the sizes
  /// measured so far in this pass, through `measure`, are measured again where asked. Mark what
  /// changed with `invalidateLayout(of:)` too. Costs the re-measures, in this pass only.
  public func discardMeasurementsOfThisPass() {
    LayoutPass.generation &+= 1
  }

  public func invalidate(_ kinds: Invalidation = .render) -> Void {
    if kinds.contains(.layout) {
      // Not said what changed: everything is sized again (`UIElement.layoutSize`).
      ThreadState.current.layoutEpoch &+= 1
    }
    self.addPending(kinds)
  }

  private func addPending(_ kinds: Invalidation) -> Void {
    var kinds = kinds
    // Not `.treeOrder`: layout moves things but never reorders them, and an animated size would
    // otherwise re-walk the whole tree every frame. What changes the order — mounting, and
    // replacing, inserting or removing children — says so itself.
    if kinds.contains(.layout) {
      kinds.formUnion([.hitGrid, .render])
    }
    if kinds.contains(.treeOrder) {
      // The grid stores views in hit order, so a new order means a new grid.
      kinds.formUnion([.hitGrid, .render])
    }
    if kinds.contains(.hitGrid) {
      self.hitInvalidations &+= 1
    }
    self.pending.formUnion(kinds)
  }

  // MARK: - Layout verification

  /// `METALGRAPHICS_LAYOUT_VERIFY=1`: after each layout pass, lays the tree out again with
  /// nothing skipped and fails when any element's size or placement differs — the check that
  /// incremental layout (`UIElement.layoutSize`) skipped only what could not have changed.
  /// Doubles the cost of a pass; for tests and debugging.
  package nonisolated(unsafe) static var verifiesLayout = ProcessInfo.processInfo.environment["METALGRAPHICS_LAYOUT_VERIFY"] == "1"
  /// How many elements a verification found laid out differently: what tests read.
  package nonisolated(unsafe) static var layoutVerifyFailures = 0

  private func layoutSnapshot(_ root: UIElement) -> [ObjectIdentifier: (UIElement, float2, float2?, float2)] {
    var snapshot: [ObjectIdentifier: (UIElement, float2, float2?, float2)] = [:]
    func visit(_ element: UIElement) {
      snapshot[ObjectIdentifier(element)] = (element, element.getSize(), element.placement, element.positionedOrigin)
      element.forEachChild(visit)
    }
    visit(root)
    for overlay in self.overlays { visit(overlay) }
    return snapshot
  }

  private func verifyIncrementalLayout(root: UIElement, size: float2) {
    let incremental = self.layoutSnapshot(root)
    let thread = ThreadState.current
    // Not counted: the counters say what the app's own passes cost, verified or not.
    let counters = (thread.layoutSizings, thread.layoutSkips, thread.positionRuns, thread.positionSkips, thread.textShapings)
    defer {
      (thread.layoutSizings, thread.layoutSkips, thread.positionRuns, thread.positionSkips, thread.textShapings) = counters
    }
    thread.layoutEpoch &+= 1
    LayoutPass.generation &+= 1
    thread.positionMarkEpoch &+= 1
    thread.layoutSizingPhase = true
    _ = root.layoutSize(ProposedSize(size))
    thread.layoutSizingPhase = false
    root.layoutPosition(.init())
    for overlay in self.overlays {
      _ = overlay.layoutSize(ProposedSize(size))
      overlay.calcPosition(.zero)
    }
    let full = self.layoutSnapshot(root)
    for (id, entry) in full {
      guard let before = incremental[id] else { continue }
      let sizeOK = simd_length(before.1 - entry.1) < 0.01
      let placementOK = before.2 == nil || entry.2 == nil || simd_length(before.2! - entry.2!) < 0.01
      // Where it ended up in the window: what a skipped position walk would leave stale. NaN
      // (never positioned through `layoutPosition`) compares as unknown.
      let originDelta = simd_length(before.3 - entry.3)
      let originOK = !(originDelta >= 0.01)
      if !sizeOK || !placementOK || !originOK {
        Self.layoutVerifyFailures += 1
        print("layout verify: \(type(of: entry.0)) was \(before.1) at \(String(describing: before.2)) (window \(before.3)), a full pass gives \(entry.1) at \(String(describing: entry.2)) (window \(entry.3))")
      }
    }
  }

  // MARK: - Registration

  public func registerRenderableView(_ view: UIRenderableElement) -> Void {
    self.renderableViews[ObjectIdentifier(view)] = view
    self.invalidate(.treeOrder)
  }

  public func unregisterRenderableView(_ view: UIRenderableElement) -> Void {
    self.renderableViews.removeValue(forKey: ObjectIdentifier(view))
    self.invalidate(.treeOrder)
  }

  public func registerHittableView(_ view: any Hittable) -> Void {
    self.hittableViews[ObjectIdentifier(view)] = view
    self.invalidate(.treeOrder)
  }

  public func unregisterHittableView(_ view: any Hittable) -> Void {
    self.hittableViews.removeValue(forKey: ObjectIdentifier(view))
    self.hitGrid.removeCanvas(view)
    self.invalidate(.treeOrder)
  }

  func registerScrollView(_ view: ScrollView) -> Void {
    self.scrollViews[ObjectIdentifier(view)] = view
    self.invalidate(.treeOrder)
  }

  func unregisterScrollView(_ view: ScrollView) -> Void {
    self.scrollViews.removeValue(forKey: ObjectIdentifier(view))
    self.invalidate(.treeOrder)
  }

  func registerFocusable(_ view: FocusableElement) -> Void {
    self.focusables[ObjectIdentifier(view)] = view
    self.invalidate(.treeOrder)
  }

  // Focus goes silently, as a hover does in `HittableGrid2D`: calling into a component
  // mid-teardown is what that guards against.
  func unregisterFocusable(_ view: FocusableElement) -> Void {
    self.focusables.removeValue(forKey: ObjectIdentifier(view))
    if self.focused === view {
      self.focused = nil
    }
    self.invalidate(.treeOrder)
  }

  func registerDropTarget(_ view: DropDestinationBase) -> Void {
    self.dropTargets[ObjectIdentifier(view)] = view
    self.invalidate(.treeOrder)
  }

  func unregisterDropTarget(_ view: DropDestinationBase) -> Void {
    self.dropTargets.removeValue(forKey: ObjectIdentifier(view))
    if self.drag?.target === view {
      self.drag?.target = nil
    }
    self.invalidate(.treeOrder)
  }

  func registerKeyHandler(_ view: KeyPressElement) -> Void {
    self.keyHandlers[ObjectIdentifier(view)] = view
    self.invalidate(.treeOrder)
  }

  func unregisterKeyHandler(_ view: KeyPressElement) -> Void {
    self.keyHandlers.removeValue(forKey: ObjectIdentifier(view))
    self.invalidate(.treeOrder)
  }

  func registerPresentation(_ presentation: PresentationElement) -> Void {
    self.presentations.append(presentation)
  }

  func unregisterPresentation(_ presentation: PresentationElement) -> Void {
    self.presentations.removeAll { $0 === presentation }
  }

  // MARK: - Overlays

  /// The window's size, as the last `update` was given it.
  var windowSize: float2 { self.lastSize }

  /// Shows `layer` above everything: mounted in `parent` — a popover's anchor, so what is inside
  /// finds what is around it — or in nothing. Focus is cleared, and given back when it goes.
  func present(_ layer: OverlayLayer, parent: UIElement?) -> Void {
    if layer.isModal, self.drag != nil {
      self.cancelDrag()
    }
    layer.context = self
    layer.restoreFocus = self.focused
    self.overlays.append(layer)
    self.focus(nil)
    layer.handleMount(self, in: parent)
    self.invalidate([.layout, .treeOrder])
    layer.animateIn(self)
  }

  /// Blocks input to this tree until `unblockInput()`: a modal presentation shows in a window of
  /// its own, over this one's. What is hovered is left at the end of this frame; a press begun
  /// before still ends.
  public func blockInput() -> Void {
    self.inputBlocks += 1
    self.invalidate(.render)
  }

  public func unblockInput() -> Void {
    guard self.inputBlocks > 0 else { return }
    self.inputBlocks -= 1
    // What is under the pointer, once the frame comes that has one.
    self.invalidate(.hitGrid)
  }

  /// The topmost modal overlay that is not on its way out, if any.
  private var topModal: OverlayLayer? {
    self.overlays.last { $0.isModal && !$0.isDismissing }
  }

  // MARK: - Frame

  /// Hit-tests, advances animations, then lays out. Run before `render(root:_:)` each frame.
  ///
  /// Hit-testing comes first so state changes its handlers make are laid out before this frame
  /// renders; the other way round, an element mounted by `onTap` would be drawn once before it
  /// had a position. Animations advance in between, so one a handler just started is laid out
  /// at its first step in the same frame.
  public func update(
    root: Frame, size: float2, input: Input, graphics: Graphics2D, time: Double? = nil
  ) -> Void {
    self.frameRequested = false
    let time = time ?? self.clock()
    let hitInvalidationsAtStart = self.hitInvalidations
    self.isWindowKey = input.isWindowKey
    if self.graphics !== graphics { self.graphics = graphics }
    graphics.size = size
    if size != self.lastSize {
      self.lastSize = size
      self.invalidate(.layout)
    }

    let blocked = self.inputBlocks > 0
    var canvasBlocked: Bool { blocked || self.topModal != nil }
    // A first event may need the previous layout before this frame lays out the tree again.
    var gridPredatesLayout = false
    func prepareInputGrid() {
      if self.pending.contains(.treeOrder) { self.rebuildTreeOrder(root) }
      if self.pending.contains(.hitGrid) {
        self.rebuildHitGrid(graphics)
        gridPredatesLayout = gridPredatesLayout || self.pending.contains(.layout)
      }
    }

    if (input.scrollDelta != .zero || input.magnification != 0), !blocked {
      // Scrolling under a popover would leave it pointing at nothing. Not a sheet's: it stays,
      // and the scroll goes nowhere.
      for overlay in self.overlays.reversed() where !overlay.isDismissing {
        guard overlay.dismissesOnOutsideScroll, !overlay.contains(input.mousePosition) else { break }
        overlay.requestDismiss()
      }
      prepareInputGrid()
      if self.hitGrid.canvasTarget(at: input)?.handleScroll(input) != true, input.scrollDelta != .zero {
        self.routeScroll(input)
      }
    }

    // `mouseDown`/`mouseUp` too: a click whose down and up both land between two frames is no
    // longer pressed by the time this runs, and would otherwise be missed.
    let pointerEvent = input.mouseMoved || input.leftMousePressed || input.mouseDown || input.mouseUp
    let middleEvent = input.middleMouseDown || input.middleMousePressed || input.middleMouseUp
    if middleEvent {
      prepareInputGrid()
      self.hitGrid.handleMiddleDrag(input, blocked: blocked)
    }
    if pointerEvent { Profiler.begin("hitTest") }
    if pointerEvent, blocked {
      // Under a presentation's window: nothing new is hovered, pressed or tapped, and a press
      // begun before it opened still ends — the click that opened it, released.
      self.hitGrid.updateHover(self.parkedInput)
      if !input.leftMouseDown, !input.mouseDown {
        self.hitGrid.handlePointer(input, time: time, canvasBlocked: true)
      }
      self.pointerStyleStale = false
    } else if pointerEvent {
      prepareInputGrid()
      // Before the tap handlers, so one that reads `focused` sees what this click focused.
      if input.leftMouseDown, !self.focusables.isEmpty {
        self.routeFocus(input)
      }
      self.hitGrid.updateHover(input)
      self.hitGrid.handlePointer(input, time: time, canvasBlocked: canvasBlocked)
      self.pointerStyleStale = false
    }
    if pointerEvent { Profiler.end("hitTest") }

    // After the click, so a click and the typing after it that land in one frame go together.
    if !input.keyPresses.isEmpty, !blocked {
      // Escape cancels a drag, and still goes on to whatever handles it.
      if self.drag != nil || self.escapeTarget != nil,
         input.keyPresses.contains(where: { $0.key == .escape && $0.phase == .down }) {
        if self.drag != nil { self.cancelDrag() }
        if let target = self.escapeTarget {
          self.escapeTarget = nil
          target.cancelOnEscape()
        }
      }
      if self.pending.contains(.treeOrder) {
        self.rebuildTreeOrder(root)
      }
      self.dispatchKeys(input)
    }
    if !input.externalDragEvents.isEmpty || !input.pastedItems.isEmpty {
      self.routeExternal(input, root: root, blocked: blocked)
    }
    // What input methods sent outside a key: to the focused text.
    if !input.textInputs.isEmpty, !blocked, let client = self.focused?.textInputClient {
      client.applyTextInput(input.textInputs, revision: input.textInputRevision)
    }
    self.hitGrid.updateCanvasMotion(input, time: time, blocked: canvasBlocked, allowsKeys: self.focused == nil)

    Profiler.begin("animations")
    self.animator.tick(time, self)
    Profiler.end("animations")
    if !self.wakes.isEmpty {
      self.fireWakes(time)
    }
    if !self.animator.isIdle {
      // A delayed animation writes nothing yet, but the frame after it must still be drawn.
      self.invalidate(.render)
    }

    if self.pending.contains(.layout) {
      self.layoutPasses &+= 1
      self.isLayingOut = true
      defer { self.isLayingOut = false }
      Profiler.begin("layout")
      root.size = size
      // A new pass: sizes measured in the last one may be stale.
      LayoutPass.generation &+= 1
      let thread = ThreadState.current
      #if MG_PROFILER
      let sizingsBefore = thread.layoutSizings
      let skipsBefore = thread.layoutSkips
      #endif
      thread.titleBar = self.titleBar
      thread.titleBarDragRegions.removeAll(keepingCapacity: true)
      thread.positionMarkEpoch &+= 1
      thread.layoutSizingPhase = true
      _ = root.layoutSize(ProposedSize(size))
      thread.layoutSizingPhase = false
      if let animation = self.layoutAnimation {
        LayoutPass.current = LayoutPass(context: self, animation: animation, group: self.layoutGroups.last)
      }
      // Subtrees nothing was sized in, put where they were, are not positioned again
      // (`UIElement.layoutPosition`). Not in an animated pass, where every move slides.
      thread.positionSkipping = UIElement.skipsLayout && self.layoutAnimation == nil
      root.layoutPosition(.init())
      LayoutPass.current = nil
      if thread.titleBarDragRegions != self.titleBarDragRegions {
        self.titleBarDragRegions = thread.titleBarDragRegions
        self.onTitleBarDragRegions?(self.titleBarDragRegions)
      }
      // After the tree: a popover is placed by its anchor, which that pass just placed. Always
      // positioned, since the anchor is outside it; what is inside may be skipped.
      for overlay in self.overlays {
        _ = overlay.layoutSize(ProposedSize(size))
        overlay.calcPosition(.zero)
      }
      // At its ideal size, wherever the pointer is: it is moved there by its effect.
      if let preview = self.drag?.preview {
        _ = preview.layoutSize(.unspecified)
        preview.calcPosition(.zero)
      }
      thread.positionSkipping = false
      if Self.verifiesLayout, self.layoutAnimation == nil {
        self.verifyIncrementalLayout(root: root, size: size)
      }
      self.layoutAnimation = nil
      if !self.layoutGroups.isEmpty {
        // After the slides joined the group, so an animation-free pass cannot end it early.
        self.layoutGroups.forEach { self.animator.release($0) }
        self.layoutGroups.removeAll()
      }
      assert(TextScope.depth == 0, "a TextStyleElement left its style pushed")
      // `.hitGrid` stays pending: `invalidate(.layout)` added it — unless the pointer rebuilt
      // the grid earlier in this frame, from the layout this pass replaced.
      self.pending.remove(.layout)
      if gridPredatesLayout {
        self.invalidate(.hitGrid)
      }
      Profiler.end("layout")
      #if MG_PROFILER
      // The thread's counters run on; this frame's share is the difference.
      Profiler.counter("layout.sized", thread.layoutSizings &- sizingsBefore)
      Profiler.counter("layout.skipped", thread.layoutSkips &- skipsBefore)
      #endif
    }

    // Last, so what it changes is laid out on the next frame rather than inside this one.
    if !self.afterLayoutWork.isEmpty {
      let work = self.afterLayoutWork
      self.afterLayoutWork.removeAll(keepingCapacity: true)
      work.forEach { $0() }
    }

    // Content moved under a pointer that did not — a layout change, a scroll — and has come to
    // rest: hover what is under the pointer now. Once, when nothing will move it further: this
    // frame moved nothing, or it ran the last step of the animations and no scroll arrived. An
    // animation or a scroll's momentum costs no hit test per frame; the hover catches up when
    // it ends.
    let atRest = self.hitInvalidations == hitInvalidationsAtStart
      || (self.animator.isIdle && input.scrollDelta == .zero)
    if blocked {
      // Just blocked: what the pointer was over is left. Once, then nothing is hovered.
      if self.hitGrid.isHovering {
        self.hitGrid.updateHover(self.parkedInput)
      }
    } else if !pointerEvent, input.isPointerInView, self.pending.contains(.hitGrid), atRest {
      if self.pending.contains(.treeOrder) {
        self.rebuildTreeOrder(root)
      }
      self.rebuildHitGrid(graphics)
      self.hitGrid.updateHover(input)
      self.pointerStyleStale = false
    }
    if self.pointerStyleStale {
      self.pointerStyleStale = false
      self.hitGrid.resolvePointerStyle()
    }
    if !self.frameObservers.isEmpty {
      self.frameObservers.removeAll { $0.observer == nil }
      for entry in self.frameObservers { entry.observer?.frameDidUpdate(input, self) }
    }
  }

  // MARK: Frame observers

  private var frameRequested = false

  /// Keeps the window's frames coming for one more frame, drawn: for content driven from
  /// outside the tree every frame (an immediate region in `.continuous` mode, or animating).
  public func requestFrame() {
    self.frameRequested = true
    self.invalidate(.render)
  }

  private struct FrameObserverEntry {
    weak var observer: (any UIFrameObserver)?
  }
  private var frameObservers: [FrameObserverEntry] = []

  /// Calls `observer` at the end of every frame's update, with the frame's input, while it is
  /// registered: an embedded immediate region (`ImmediateRegion`), which decides there whether
  /// it needs drawing. Held weakly.
  public func addFrameObserver(_ observer: any UIFrameObserver) {
    self.frameObservers.removeAll { $0.observer == nil || $0.observer === observer }
    self.frameObservers.append(FrameObserverEntry(observer: observer))
  }

  public func removeFrameObserver(_ observer: any UIFrameObserver) {
    self.frameObservers.removeAll { $0.observer == nil || $0.observer === observer }
  }

  /// True during the layout block of `update`. Something mounted then — a lazy stack's row —
  /// must not change the tree it is in until `afterLayout`, or the layout it asks for is lost.
  public internal(set) var isLayingOut = false

  /// Work that reads the layout and may change state, such as `.onGeometryChange`'s action. It
  /// runs at the end of this frame's `update`.
  public func afterLayout(_ work: @escaping () -> Void) -> Void {
    self.afterLayoutWork.append(work)
  }

  /// Whether `render` skips what draws wholly outside its clip (`paintBounds`). Off only to
  /// check that skipping changes no pixel.
  nonisolated(unsafe) package static var cullsOutsideClips = true
  /// How many elements the last `render` skipped as drawing outside their clip.
  package private(set) var paintsCulled = 0

  /// Whether paint-order element `index`, which says it draws inside its `paintBounds`, misses
  /// `visible` once the effects above it apply. Something casting a shadow or blurred reaches past
  /// its bounds, so the caller keeps it.
  @inline(__always)
  private func paintsOutside(_ index: Int, _ visible: ClipRect) -> Bool {
    guard let bounds = self.paintOrder[index].paintBounds else { return false }
    var min = bounds.min
    var max = bounds.max
    let effect = self.paintEffects[index]
    if effect >= 0 {
      let state = self.effectResolved[effect]
      let a = state.apply(to: min)
      let b = state.apply(to: max)
      min = simd_min(a, b)
      max = simd_max(a, b)
    }
    return max.x <= visible.min.x || max.y <= visible.min.y || min.x >= visible.max.x || min.y >= visible.max.y
  }

  /// Draws every registered renderable in paint order, each with the effects above it, skipping
  /// those that say they draw where nothing shows: outside their clip, or the window.
  public func render(root: UIElement, _ renderer: Graphics2D) -> Void {
    renderer.theme = self.theme
    if self.pending.contains(.treeOrder) {
      self.rebuildTreeOrder(root)
    }
    renderer.profiler.set(.elements, self.paintOrder.count)
    if Profiler.isRecording { Profiler.counter("elements", self.paintOrder.count) }

    if !self.effectOrder.isEmpty {
      self.resolveEffects()
    }
    let hasShadows = !self.shadowOrder.isEmpty
    if hasShadows {
      self.resolveShadows()
    }
    let hasBlurs = !self.blurOrder.isEmpty
    if hasBlurs {
      self.resolveBlurs()
    }
    // The shadows `renderer` draws with, as an index into `shadowOrder`, or -1 for none, and
    // the clip they were set for.
    var shadow = -1
    var shadowClip = -1
    // The blur `renderer` draws with, as an index into `blurOrder`, or -1 for none.
    var blur = -1
    let hasForegrounds = !self.foregroundOrder.isEmpty
    // The scope whose theme `renderer` draws with, as an index into `themeOrder`, or -1 for the
    // window's. Shadows resolve their colour as they are set, so a swap sets them again.
    var theme = -1
    let hasThemes = !self.themeOrder.isEmpty
    let culls = Self.cullsOutsideClips
    let window = ClipRect(min: .zero, max: renderer.size)
    var culled = 0
    Profiler.begin("paintOrder")
    if self.clipOrder.isEmpty {
      for index in self.paintOrder.indices {
        if culls, !(hasShadows && self.paintShadows[index] >= 0), !(hasBlurs && self.paintBlurs[index] >= 0),
           self.paintsOutside(index, window) {
          culled += 1
          continue
        }
        if hasThemes, self.paintThemes[index] != theme {
          theme = self.paintThemes[index]
          renderer.theme = theme < 0 ? self.theme : self.themeOrder[theme].theme
          if shadow >= 0 { shadow = -2 }
        }
        if hasShadows, self.paintShadows[index] != shadow {
          shadow = self.paintShadows[index]
          self.setShadows(shadow, clip: -1, renderer)
        }
        if hasBlurs, self.paintBlurs[index] != blur {
          blur = self.paintBlurs[index]
          renderer.setBlur(blur < 0 ? 0 : self.blurResolved[blur])
        }
        if hasForegrounds {
          self.setForeground(self.paintForegrounds[index], renderer)
        }
        let effect = self.paintEffects[index]
        self.paintOrder[index].render(renderer, effect < 0 ? .identity : self.effectResolved[effect])
      }
    } else {
      self.resolveClips(withEffects: true)
      for index in self.clipGPU.indices {
        self.clipGPU[index] = -1
      }
      for index in self.paintOrder.indices {
        let clip = self.paintClips[index]
        // Nothing under an empty clip can show.
        if clip >= 0, self.clipResolved[clip].isEmpty { continue }
        if culls, !(hasShadows && self.paintShadows[index] >= 0), !(hasBlurs && self.paintBlurs[index] >= 0),
           self.paintsOutside(index, clip < 0 ? window : self.clipResolved[clip]) {
          culled += 1
          continue
        }
        if clip < 0 {
          renderer.resetClip()
        } else {
          renderer.setClip(self.gpuClip(clip, renderer))
        }
        if hasThemes, self.paintThemes[index] != theme {
          theme = self.paintThemes[index]
          renderer.theme = theme < 0 ? self.theme : self.themeOrder[theme].theme
          if shadow >= 0 { shadow = -2 }
        }
        if hasShadows, self.paintShadows[index] != shadow || (shadow >= 0 && clip != shadowClip) {
          shadow = self.paintShadows[index]
          shadowClip = clip
          self.setShadows(shadow, clip: clip, renderer)
        }
        if hasBlurs, self.paintBlurs[index] != blur {
          blur = self.paintBlurs[index]
          renderer.setBlur(blur < 0 ? 0 : self.blurResolved[blur])
        }
        if hasForegrounds {
          self.setForeground(self.paintForegrounds[index], renderer)
        }
        let effect = self.paintEffects[index]
        self.paintOrder[index].render(renderer, effect < 0 ? .identity : self.effectResolved[effect])
      }
      renderer.resetClip()
    }
    Profiler.end("paintOrder")
    self.paintsCulled = culled
    if let drag = self.drag, self.ghostID != nil, drag.ghostEnd > drag.ghostStart,
       drag.ghostEnd <= self.paintOrder.count {
      // The dragged element once more, lifted to the pointer: above everything, outside every
      // clip, and without the shadows and blurs around it.
      if shadow >= 0 {
        renderer.resetShadows()
        shadow = -1
      }
      if blur >= 0 {
        renderer.setBlur(0)
        blur = -1
      }
      renderer.resetClip()
      let lift = EffectState(opacity: DragSession.ghostOpacity, scale: 1, translate: drag.pointer - drag.start)
      for index in drag.ghostStart ..< drag.ghostEnd {
        if hasThemes, self.paintThemes[index] != theme {
          theme = self.paintThemes[index]
          renderer.theme = theme < 0 ? self.theme : self.themeOrder[theme].theme
        }
        if hasForegrounds {
          self.setForeground(self.paintForegrounds[index], renderer)
        }
        let effect = self.paintEffects[index]
        self.paintOrder[index].render(renderer, lift.composed(with: effect < 0 ? .identity : self.effectResolved[effect]))
      }
    }
    if shadow >= 0 {
      renderer.resetShadows()
    }
    if blur >= 0 {
      renderer.setBlur(0)
    }
    renderer.textForeground = nil
    renderer.theme = self.theme
    // A layout still pending — asked for by `afterLayout` work after this frame's pass — is laid
    // out and drawn next frame: until then there is still something to draw, and the window
    // must not go idle.
    if !self.pending.contains(.layout) {
      self.pending.remove(.render)
    }
    #if MG_PROFILER
    // The tree was rebuilt: a recording gets the new one (and a profiler attached later asks).
    if self.profilerTreeStale {
      self.profilerTreeStale = false
      if ProfilerRecorder.shared.sendsTrees {
        ProfilerRecorder.shared.emitTree(.init(window: renderer.profilerWindow, time: mach_absolute_time(), nodes: self.profilerTreeNodes(root: root)))
      }
    }
    #endif
  }

  private func setForeground(_ foreground: Int, _ renderer: Graphics2D) -> Void {
    renderer.textForeground = foreground < 0 ? nil : self.foregroundOrder[foreground].displayedForeground
  }

  // Parents come first in `blurOrder`, so each one's parent is already resolved. Gaussians in a
  // row add their variances.
  private func resolveBlurs() -> Void {
    for index in self.blurOrder.indices {
      let effect = self.blurEffects[index]
      let own = self.blurOrder[index].resolved(effect < 0 ? .identity : self.effectResolved[effect])
      let parent = self.blurParents[index]
      let above = parent < 0 ? 0 : self.blurResolved[parent]
      self.blurResolved[index] = (own * own + above * above).squareRoot()
    }
  }

  private func resolveShadows() -> Void {
    for index in self.shadowOrder.indices {
      let effect = self.shadowEffects[index]
      self.shadowResolved[index] = self.shadowOrder[index].resolved(effect < 0 ? .identity : self.effectResolved[effect])
    }
  }

  /// Hands `renderer` shadow `shadow` and every shadow above it, outermost first, or none for -1,
  /// for shapes drawn under clip `clip`.
  private func setShadows(_ shadow: Int, clip: Int, _ renderer: Graphics2D) -> Void {
    renderer.resetShadows()
    if shadow >= 0 {
      self.pushShadows(shadow, clip: clip, renderer)
    }
  }

  // Recurses once per shadow above, so only as deep as shadows are nested.
  private func pushShadows(_ shadow: Int, clip: Int, _ renderer: Graphics2D) -> Void {
    let parent = self.shadowParents[shadow]
    if parent >= 0 {
      self.pushShadows(parent, clip: clip, renderer)
    }
    var state = self.shadowResolved[shadow]
    let outer = self.shadowClips[shadow]
    if clip != outer {
      state.clip = self.shadowClip(outer: outer, inner: clip, state, renderer)
    }
    renderer.addShadow(state)
  }

  /// The clip a shadow's copies are drawn under when clip `inner` lies between the shadow and
  /// the shape: cut, like the shadow, only by `outer`, the clip above the shadow; and shaped by
  /// `inner`'s rounded rect, moved with the shadow and blurred with it — or, unblurred, cut by it.
  /// Only the innermost clip shapes it; clips between that and `outer` do not.
  private func shadowClip(outer: Int, inner: Int, _ shadow: ShadowState, _ renderer: Graphics2D) -> Int32 {
    let own = self.clipOwnRects[inner]
    let rect = ClipRect(min: own.min + shadow.offset, max: own.max + shadow.offset)
    let roundedAbove = outer < 0 ? -1 : self.clipRounded[outer]
    let chained: Int32 = roundedAbove < 0 ? 0 : self.gpuClip(roundedAbove, renderer)
    var bounds = outer < 0 ? Self.everywhere : self.clipResolved[outer]
    if shadow.sigma <= 0 {
      bounds = bounds.intersection(rect)
    }
    return renderer.addClip(bounds: bounds, rect: rect, radii: self.clipRadii[inner], rounded: chained, blur: shadow.sigma)
  }

  private static let everywhere = ClipRect(
    min: float2(repeating: -.greatestFiniteMagnitude), max: float2(repeating: .greatestFiniteMagnitude)
  )

  // Parents come first in `effectOrder`, so each one's parent is already resolved.
  private func resolveEffects() -> Void {
    for index in self.effectOrder.indices {
      let local = self.effectOrder[index].localEffect
      let parent = self.effectParents[index]
      self.effectResolved[index] = parent < 0 ? local : self.effectResolved[parent].composed(with: local)
    }
  }

  /// Resolves every clip onto its parent's, parents first. Drawing sees clips moved by the
  /// effects above them; hit-testing, like layout, sees them where they were laid out.
  private func resolveClips(withEffects: Bool) -> Void {
    for index in self.clipOrder.indices {
      let element = self.clipOrder[index]
      let parent = self.clipParents[index]
      let roundedAbove = parent < 0 ? -1 : self.clipRounded[parent]
      guard var rect = element.clipRect else {
        self.clipResolved[index] = ClipRect(min: .zero, max: .zero)
        self.clipOwnRects[index] = ClipRect(min: .zero, max: .zero)
        self.clipRadii[index] = .zero
        self.clipRounded[index] = roundedAbove
        continue
      }
      var radii = element.clipCornerRadii
      let effect = self.clipEffects[index]
      if withEffects, effect >= 0 {
        let state = self.effectResolved[effect]
        rect = ClipRect(min: state.apply(to: rect.min), max: state.apply(to: rect.max))
        radii *= state.scale
      }
      self.clipOwnRects[index] = rect
      self.clipRadii[index] = radii
      self.clipRounded[index] = radii != .zero ? index : roundedAbove
      self.clipResolved[index] = parent < 0 ? rect : self.clipResolved[parent].intersection(rect)
    }
  }

  /// Clip `clip`'s index in the renderer's clip table, added the first time something is drawn
  /// under it this frame — after the rounded clip above it, which it chains to. Recurses once
  /// per rounded clip above, so only as deep as rounded clips are nested.
  private func gpuClip(_ clip: Int, _ renderer: Graphics2D) -> Int32 {
    let cached = self.clipGPU[clip]
    if cached >= 0 { return cached }
    let parent = self.clipParents[clip]
    let roundedAbove = parent < 0 ? -1 : self.clipRounded[parent]
    let chained: Int32 = roundedAbove < 0 ? 0 : self.gpuClip(roundedAbove, renderer)
    let index = renderer.addClip(
      bounds: self.clipResolved[clip], rect: self.clipOwnRects[clip], radii: self.clipRadii[clip], rounded: chained
    )
    self.clipGPU[clip] = index
    return index
  }

  // MARK: - Scrolling

  /// Hands the wheel to the innermost scroll view under the pointer, and what it cannot use —
  /// past its end, or along an axis it does not scroll — on to the scroll views around it.
  private func routeScroll(_ input: Input) -> Void {
    guard !self.scrollOrder.isEmpty else { return }
    self.resolveClips(withEffects: false)
    let point = input.mousePosition
    var remaining = input.scrollDelta
    // Pre-order, so walking it backwards meets a scroll view before the ones it is inside.
    for index in self.scrollOrder.indices.reversed() where index >= self.modalScrollStart {
      let view = self.scrollOrder[index]
      guard view.mounted, ClipRect(position: view.position, size: view.size).contains(point) else { continue }
      let clip = self.scrollClips[index]
      if clip >= 0, !self.clipResolved[clip].contains(point) { continue }
      remaining = view.scroll(by: remaining, self)
      if remaining == .zero { break }
    }
  }

  // MARK: - Focus and keys

  /// Moves focus to `element`, or away, calling `onFocusChange` on what loses it and then on
  /// what gains it. Invalidates nothing: focus draws nothing by itself, and the state a handler
  /// writes invalidates what it has to.
  public func focus(_ element: FocusableElement?) -> Void {
    let old = self.focused
    guard old !== element else { return }
    // Nothing under a modal presentation takes focus. O(depth), only while one is up.
    if let element, let modal = self.topModal, !self.isAbove(element, modal) { return }
    self.focused = element
    self.hitGrid.clearCanvasFocus()
    old?.onFocusChange?(false)
    // A handler of the old one may already have moved focus elsewhere.
    if let element, self.focused === element {
      element.onFocusChange?(true)
    }
  }

  /// Focuses the innermost focusable element under a click, or none when it hits none.
  private func routeFocus(_ input: Input) -> Void {
    self.resolveClips(withEffects: false)
    let point = input.mousePosition
    // Pre-order, so walking it backwards meets an element before the ones it is inside.
    for index in self.focusOrder.indices.reversed() where index >= self.modalFocusStart {
      let element = self.focusOrder[index]
      guard self.focusClickable[index], element.mounted, element.isFocusable,
            ClipRect(position: element.position, size: element.size).contains(point)
      else { continue }
      let clip = self.focusClips[index]
      if clip >= 0, !self.clipResolved[clip].contains(point) { continue }
      self.focus(element)
      return
    }
    self.focus(nil)
  }

  /// Offers each press to the key handlers around the focused element, innermost first, until
  /// one handles it. With nothing focused, it goes to the handlers that belong to no focusable
  /// element (see `keyNeedsFocus`), last in the tree first. Tab and Shift-Tab that nobody handles move focus.
  private func dispatchKeys(_ input: Input) -> Void {
    for press in input.keyPresses {
      if input.isWindowKey, self.topModal == nil,
         self.hitGrid.handleCanvasKey(press, allowsKeys: self.focused == nil) { continue }
      if self.offer(press) == .handled { continue }
      if press.key == .tab, press.phase != .up {
        self.moveFocus(backwards: press.modifiers.contains(.shift))
      }
    }
  }

  private func offer(_ press: KeyPress) -> KeyPress.Result {
    // Linear, but only once per key event.
    let focusIndex = self.focused.flatMap { focused in self.focusOrder.firstIndex { $0 === focused } }
    if self.focused != nil, focusIndex == nil { return .ignored }
    if let index = focusIndex, index >= self.modalFocusStart {
      // A modal's own handlers are collected with no handler above them, so this never walks out
      // of it into what is underneath.
      var handler = self.focusKeys[index]
      while handler >= 0 {
        let element = self.keyOrder[handler]
        if element.mounted, element.handle(press) == .handled { return .handled }
        handler = self.keyParents[handler]
      }
    } else {
      for index in self.keyOrder.indices.reversed() where index >= self.modalKeyStart && !self.keyNeedsFocus[index] {
        let element = self.keyOrder[index]
        if element.mounted, element.handle(press) == .handled { return .handled }
      }
    }
    return .ignored
  }

  /// The next focusable element in tree order after the focused one, wrapping round; the first,
  /// or with `backwards` the last, when nothing is focused.
  private func moveFocus(backwards: Bool) -> Void {
    // Only among what is in the topmost modal, when one is up: focus stays in it.
    let lower = self.modalFocusStart
    let count = self.focusOrder.count - lower
    guard count > 0 else { return }
    let start = self.focused.flatMap { focused in self.focusOrder[lower...].firstIndex { $0 === focused } }
    let step = backwards ? count - 1 : 1
    var index = start.map { $0 - lower } ?? (backwards ? 0 : count - 1)
    for _ in 0..<count {
      index = (index + step) % count
      let element = self.focusOrder[lower + index]
      if element.mounted, element.isFocusable {
        self.focus(element)
        return
      }
    }
  }

  // MARK: - Hit grid

  /// The grid covers the window in cells of a fixed size, so a new window size means a new
  /// cell count.
  public func resizeHitGrid(for windowSize: float2) -> Void {
    let newGridSize = SIMD2<Int>(floor(windowSize / self.hitGrid.cellSize)) &+ 1
    guard newGridSize.x > 0, newGridSize.y > 0, newGridSize != self.hitGrid.cellCount else {
      return
    }

    // Resized, not replaced: what the pointer is hovering and pressing carries over.
    self.hitGrid.resize(newGridSize)
    self.invalidate(.hitGrid)
  }

  // Mapped topmost first, so every cell's list comes out in hit order without a sort.
  private func rebuildHitGrid(_ renderer: Graphics2D) -> Void {
    self.hitGrid.reset()
    if !self.clipOrder.isEmpty {
      self.resolveClips(withEffects: false)
    }
    for index in self.hitOrder.indices {
      let clip = self.hitClips[index]
      self.hitGrid.add(self.hitOrder[index], parent: self.hitParents[index], clip: clip < 0 ? nil : self.clipResolved[clip])
    }
    for index in self.hitOrder.indices.reversed() {
      self.hitGrid.mapViewToGrid(index, renderer)
    }
    self.hitGridRebuilds &+= 1

    self.pending.remove(.hitGrid)
  }

  // MARK: - Drag and drop

  /// True while something is being dragged.
  public var isDragging: Bool { self.drag != nil }

  /// Starts a drag of `payload` by `owner`, which alone may move, end or cancel it, from the
  /// pointer at `start`. `ghost` is drawn again under the pointer, or `preview` is, mounted for
  /// the drag. A nil payload is dropped nowhere: a list reordering its own rows.
  func beginDrag(
    owner: UIElement, payload: Any?, ghost: UIElement?, preview: UIElement?, from start: float2,
    textStyle: TextEnvironment = TextEnvironment()
  ) -> Void {
    // A drag from outside the app wins until it ends.
    if self.drag?.isExternal == true { return }
    if self.drag != nil {
      self.cancelDrag()
    }
    let drag = DragSession(owner: owner, payload: payload, start: start)
    self.drag = drag
    if let ghost {
      self.ghostID = ObjectIdentifier(ghost)
      // Once per drag, so `collect` finds where it sits in the paint order.
      self.invalidate(.treeOrder)
    }
    if var preview {
      // Laid out apart from the tree, so styled as its texts would be where it was dragged from.
      if textStyle != TextEnvironment() {
        let content = preview
        preview = TextStyleElement(overrides: textStyle) { content }
      }
      let layer = DragPreviewLayer(preview)
      layer.pointer = start
      drag.preview = layer
      layer.handleMount(self, in: nil)
      self.invalidate([.layout, .treeOrder])
    }
  }

  /// Moves `owner`'s drag to `point`, and with it what is drawn under the pointer and the
  /// destination it would drop on. Redraws only.
  func dragMoved(_ owner: UIElement, to point: float2) -> Void {
    guard let drag = self.drag, drag.owner === owner, drag.pointer != point else { return }
    drag.pointer = point
    drag.preview?.pointer = point
    self.routeDrop(drag)
    self.invalidate(.render)
  }

  /// Ends `owner`'s drag at `point`, dropping the payload on the destination there that takes
  /// it. Returns what the destination's action returned, or false when nothing took it.
  @discardableResult
  func endDrag(_ owner: UIElement, at point: float2) -> Bool {
    guard let drag = self.drag, drag.owner === owner else { return false }
    drag.pointer = point
    self.routeDrop(drag)
    let target = drag.target
    self.finishDrag(drag)
    guard let target, target.mounted, let payload = drag.payload else { return false }
    return target.perform(payload, at: point - target.position)
  }

  /// Ends the drag without dropping anything: Escape, or its owner going away.
  func cancelDrag() -> Void {
    guard let drag = self.drag else { return }
    self.finishDrag(drag)
  }

  private func finishDrag(_ drag: DragSession) -> Void {
    self.drag = nil
    self.ghostID = nil
    if let target = drag.target {
      drag.target = nil
      target.setTargeted(false)
    }
    if let preview = drag.preview {
      drag.preview = nil
      preview.handleUnmount(self)
      self.invalidate(.treeOrder)
    }
    self.invalidate(.render)
  }

  /// Runs what came in from outside the app since the last frame: drags and drops of files and
  /// images as a drag of their own, and pasted items to the focused text. Costs nothing when
  /// there are none.
  private func routeExternal(_ input: Input, root: UIElement, blocked: Bool) -> Void {
    if !input.externalDragEvents.isEmpty {
      if self.pending.contains(.treeOrder) { self.rebuildTreeOrder(root) }
      for event in input.externalDragEvents {
        switch event {
        case .drag(let point, let items):
          self.externalDrag(at: point, items)
        case .ended:
          if let drag = self.drag, drag.isExternal { self.finishDrag(drag) }
        case .drop(let point, let items):
          self.externalDrag(at: point, items)
          guard let drag = self.drag, drag.isExternal else { break }
          let target = drag.target
          self.finishDrag(drag)
          if let target, target.mounted, let payload = drag.payload {
            _ = target.perform(payload, at: point - target.position)
          }
        }
      }
    }
    if !input.pastedItems.isEmpty, !blocked,
       let receiver = self.focused?.textInputClient as? any ExternalPasteReceiving {
      for items in input.pastedItems { _ = receiver.receivePaste(items) }
    }
  }

  /// Starts or moves the external drag, cancelling an in-app one.
  private func externalDrag(at point: float2, _ items: [ExternalItem]) -> Void {
    let drag: DragSession
    if let current = self.drag, current.isExternal {
      drag = current
    } else {
      if self.drag != nil { self.cancelDrag() }
      drag = DragSession(owner: nil, payload: ExternalPayload(items: items), start: point)
      self.drag = drag
    }
    guard drag.pointer != point || drag.target == nil else { return }
    drag.pointer = point
    self.routeDrop(drag)
    self.invalidate(.render)
  }

  /// Finds the innermost destination under the pointer that takes the payload, and tells the
  /// old and new ones when that changes. O(destinations), and only while dragging.
  private func routeDrop(_ drag: DragSession) -> Void {
    var found: DropDestinationBase? = nil
    if let payload = drag.payload, !self.dropOrder.isEmpty {
      self.resolveClips(withEffects: false)
      let point = drag.pointer
      // Pre-order, so walking it backwards meets a destination before the ones it is inside.
      for index in self.dropOrder.indices.reversed() where index >= self.modalDropStart {
        let target = self.dropOrder[index]
        guard target.mounted, ClipRect(position: target.position, size: target.size).contains(point) else { continue }
        let clip = self.dropClips[index]
        if clip >= 0, !self.clipResolved[clip].contains(point) { continue }
        guard target.accepts(payload) else { continue }
        found = target
        break
      }
    }
    guard found !== drag.target else { return }
    let old = drag.target
    drag.target = found
    old?.setTargeted(false)
    found?.setTargeted(true)
  }

  // MARK: - Tree order

  /// The roles `collect` tests, as bits of `UIElement.roleBits`.
  private enum RoleBits {
    static let renderable: UInt16 = 1 << 0
    static let hittable: UInt16 = 1 << 1
    static let scrollView: UInt16 = 1 << 2
    static let keyPress: UInt16 = 1 << 3
    static let dropDestination: UInt16 = 1 << 4
    static let focusable: UInt16 = 1 << 5
    static let shadow: UInt16 = 1 << 6
    static let blur: UInt16 = 1 << 7
    static let themeScope: UInt16 = 1 << 8
    static let textStyle: UInt16 = 1 << 9
    static let singleChild: UInt16 = 1 << 10
    static let computed: UInt16 = 1 << 15
  }

  private static func roleBits(of element: UIElement) -> UInt16 {
    var bits = RoleBits.computed
    if element is UIRenderableElement { bits |= RoleBits.renderable }
    if element is any Hittable { bits |= RoleBits.hittable }
    if element is ScrollView { bits |= RoleBits.scrollView }
    if element is KeyPressElement { bits |= RoleBits.keyPress }
    if element is DropDestinationBase { bits |= RoleBits.dropDestination }
    if element is FocusableElement { bits |= RoleBits.focusable }
    if element is ShadowElement { bits |= RoleBits.shadow }
    if element is BlurElement { bits |= RoleBits.blur }
    if element is ThemeScopeElement { bits |= RoleBits.themeScope }
    if element is TextStyleElement { bits |= RoleBits.textStyle }
    if element is SingleChildElement { bits |= RoleBits.singleChild }
    return bits
  }

  private static func refill<T>(_ array: inout [T], _ value: T, _ count: Int) {
    array.removeAll(keepingCapacity: true)
    array.append(contentsOf: repeatElement(value, count: count))
  }

  private func rebuildTreeOrder(_ root: UIElement) -> Void {
    #if MG_PROFILER
    self.profilerTreeStale = true
    #endif
    self.paintOrder.removeAll(keepingCapacity: true)
    self.paintEffects.removeAll(keepingCapacity: true)
    self.paintShadows.removeAll(keepingCapacity: true)
    self.shadowOrder.removeAll(keepingCapacity: true)
    self.shadowParents.removeAll(keepingCapacity: true)
    self.shadowEffects.removeAll(keepingCapacity: true)
    self.shadowClips.removeAll(keepingCapacity: true)
    self.blurOrder.removeAll(keepingCapacity: true)
    self.blurParents.removeAll(keepingCapacity: true)
    self.blurEffects.removeAll(keepingCapacity: true)
    self.paintBlurs.removeAll(keepingCapacity: true)
    self.foregroundOrder.removeAll(keepingCapacity: true)
    self.paintForegrounds.removeAll(keepingCapacity: true)
    for scope in self.themeOrder { scope.collectIndex = -1 }
    self.themeOrder.removeAll(keepingCapacity: true)
    self.paintThemes.removeAll(keepingCapacity: true)
    self.hitOrder.removeAll(keepingCapacity: true)
    self.effectOrder.removeAll(keepingCapacity: true)
    self.effectParents.removeAll(keepingCapacity: true)
    self.clipOrder.removeAll(keepingCapacity: true)
    self.clipParents.removeAll(keepingCapacity: true)
    self.clipEffects.removeAll(keepingCapacity: true)
    self.paintClips.removeAll(keepingCapacity: true)
    self.hitClips.removeAll(keepingCapacity: true)
    self.hitParents.removeAll(keepingCapacity: true)
    self.focusClickable.removeAll(keepingCapacity: true)
    self.scrollOrder.removeAll(keepingCapacity: true)
    self.scrollClips.removeAll(keepingCapacity: true)
    self.focusOrder.removeAll(keepingCapacity: true)
    self.focusClips.removeAll(keepingCapacity: true)
    self.focusKeys.removeAll(keepingCapacity: true)
    self.keyOrder.removeAll(keepingCapacity: true)
    self.keyParents.removeAll(keepingCapacity: true)
    self.keyNeedsFocus.removeAll(keepingCapacity: true)
    self.dropOrder.removeAll(keepingCapacity: true)
    self.dropClips.removeAll(keepingCapacity: true)
    if let drag = self.drag {
      drag.ghostStart = 0
      drag.ghostEnd = 0
    }
    self.modalFocusStart = 0
    self.modalKeyStart = 0
    self.modalScrollStart = 0
    self.modalDropStart = 0
    self.collect(root, effect: -1, clip: -1, shadow: -1, blur: -1, foreground: -1, theme: -1, key: -1, hit: -1, spine: -1, inFocusable: false, leaving: false, noHit: false)
    for overlay in self.overlays {
      // Everything collected before a modal is under it. The last one wins; popovers above it
      // stay live.
      if overlay.isModal, !overlay.isLeaving {
        self.modalFocusStart = self.focusOrder.count
        self.modalKeyStart = self.keyOrder.count
        self.modalScrollStart = self.scrollOrder.count
        self.modalDropStart = self.dropOrder.count
      }
      // Drawn with the theme of the scope it was shown from: it is mounted in its anchor.
      let theme = self.themeScopeCount > 0 ? overlay.nearestAncestor(ThemeScopeElement.self)?.collectIndex ?? -1 : -1
      self.collect(overlay, effect: -1, clip: -1, shadow: -1, blur: -1, foreground: -1, theme: theme, key: -1, hit: -1, spine: -1, inFocusable: false, leaving: false, noHit: false)
    }
    // Last, so it draws over the popovers too; as if leaving, so it is drawn and never hit.
    if let preview = self.drag?.preview {
      self.collect(preview, effect: -1, clip: -1, shadow: -1, blur: -1, foreground: -1, theme: -1, key: -1, hit: -1, spine: -1, inFocusable: false, leaving: true, noHit: false)
    }
    // Reused: these were rebuilt with `Array(repeating:)` on every rebuild. `clipOwnRects` fills
    // on its own, so it does not share a buffer with `clipResolved` and copy on its first write.
    let clipCount = self.clipOrder.count
    Self.refill(&self.effectResolved, .identity, self.effectOrder.count)
    Self.refill(&self.shadowResolved, ShadowState(color: .zero, sigma: 0, offset: .zero), self.shadowOrder.count)
    Self.refill(&self.blurResolved, 0, self.blurOrder.count)
    Self.refill(&self.clipResolved, ClipRect(min: .zero, max: .zero), clipCount)
    Self.refill(&self.clipOwnRects, ClipRect(min: .zero, max: .zero), clipCount)
    Self.refill(&self.clipRadii, .zero, clipCount)
    Self.refill(&self.clipRounded, -1, clipCount)
    Self.refill(&self.clipGPU, -1, clipCount)

    // Hidden, on its way out, or under a modal: it loses focus. Not here, which may be inside
    // `render`, where a handler's invalidation would be dropped with the finished render's: at the
    // end of `update`.
    if let focused = self.focused, !self.isFocusable(focused) {
      self.afterLayout { [weak self, weak focused] in
        guard let self, let focused, self.focused === focused, !self.isFocusable(focused) else { return }
        self.focus(nil)
      }
    }

    self.pending.remove(.treeOrder)
  }

  /// Whether `element` is in the tree order, and not under a modal.
  private func isFocusable(_ element: FocusableElement) -> Bool {
    guard let index = self.focusOrder.firstIndex(where: { $0 === element }) else { return false }
    return index >= self.modalFocusStart
  }

  /// Whether `element` is in `modal`, or in an overlay above it.
  private func isAbove(_ element: UIElement, _ modal: OverlayLayer) -> Bool {
    guard let layer = element.nearestAncestor(OverlayLayer.self),
          let index = self.overlays.firstIndex(where: { $0 === layer }),
          let modalIndex = self.overlays.firstIndex(where: { $0 === modal })
    else { return false }
    return index >= modalIndex
  }

  // Filtered through the registries rather than `mounted`, so only elements that chose to
  // register themselves are drawn and hit-tested.
  //
  // `effect` is the nearest effect above, as an index into `effectOrder`, and `clip` the
  // nearest clip, into `clipOrder`, `shadow` the nearest shadow, into `shadowOrder`, and `blur`
  // the nearest blur, into `blurOrder`, and `key` the nearest key handler, into `keyOrder`.
  // `spine` is the outermost key handler this element is reached from through single-child
  // elements only, or -1, and `inFocusable` is true under a focusable element. `leaving` is true under a child playing its
  // removal transition: still drawn, but no longer hit, focused or offered keys.
  private func collect(
    _ element: UIElement, effect: Int, clip: Int, shadow: Int, blur: Int, foreground: Int, theme: Int, key: Int, hit: Int,
    spine: Int, inFocusable: Bool, leaving: Bool, noHit: Bool
  ) -> Void {
    // Still laid out, but nothing under it is drawn, hit or scrolled.
    guard !element.isHidden else { return }
    let isGhost = self.ghostID == ObjectIdentifier(element)
    if isGhost {
      self.drag?.ghostStart = self.paintOrder.count
    }
    defer {
      if isGhost {
        self.drag?.ghostEnd = self.paintOrder.count
      }
    }
    var effect = effect
    var clip = clip
    var shadow = shadow
    var blur = blur
    var foreground = foreground
    var theme = theme
    var key = key
    var hit = hit
    var spine = spine
    var inFocusable = inFocusable
    let leaving = leaving || element.isLeaving
    // `.allowsHitTesting(false)`: drawn, but the pointer passes through to what is under it.
    let noHit = noHit || !element.allowsHitTesting

    // Not exclusive with drawing: a sliding `Background` draws itself with its own slide.
    if element.hasEffect {
      self.effectParents.append(effect)
      effect = self.effectOrder.count
      self.effectOrder.append(element)
    }
    // Which roles it plays: found by casting the first time, then read from the bits.
    var roles = element.roleBits
    if roles & RoleBits.computed == 0 {
      roles = Self.roleBits(of: element)
      element.roleBits = roles
    }
    if roles & RoleBits.renderable != 0,
       self.renderableViews[ObjectIdentifier(element)] != nil {
      self.paintOrder.append(unsafeDowncast(element, to: UIRenderableElement.self))
      self.paintEffects.append(effect)
      self.paintShadows.append(shadow)
      self.paintBlurs.append(blur)
      self.paintForegrounds.append(foreground)
      self.paintThemes.append(theme)
      self.paintClips.append(clip)
    }
    if !leaving, !noHit, roles & RoleBits.hittable != 0, let hittable = element as? any Hittable,
       self.hittableViews[ObjectIdentifier(hittable)] != nil {
      self.hitParents.append(Int32(hit))
      hit = self.hitOrder.count
      self.hitOrder.append(hittable)
      self.hitClips.append(clip)
    }
    if !leaving, !noHit, roles & RoleBits.scrollView != 0,
       self.scrollViews[ObjectIdentifier(element)] != nil {
      self.scrollOrder.append(unsafeDowncast(element, to: ScrollView.self))
      self.scrollClips.append(clip)
    }
    // Before the focusable check: `.focusable().onKeyPress` puts the handler around the element.
    if !leaving, roles & RoleBits.keyPress != 0,
       self.keyHandlers[ObjectIdentifier(element)] != nil {
      let handler = unsafeDowncast(element, to: KeyPressElement.self)
      self.keyParents.append(key)
      self.keyNeedsFocus.append(inFocusable)
      key = self.keyOrder.count
      if spine < 0 {
        spine = key
      }
      self.keyOrder.append(handler)
    }
    if !leaving, !noHit, roles & RoleBits.dropDestination != 0, !self.dropTargets.isEmpty,
       self.dropTargets[ObjectIdentifier(element)] != nil {
      self.dropOrder.append(unsafeDowncast(element, to: DropDestinationBase.self))
      self.dropClips.append(clip)
    }
    if !leaving, roles & RoleBits.focusable != 0,
       self.focusables[ObjectIdentifier(element)] != nil {
      let focusable = unsafeDowncast(element, to: FocusableElement.self)
      self.focusOrder.append(focusable)
      self.focusClips.append(clip)
      // Still reached with Tab, but a click passes through it.
      self.focusClickable.append(!noHit)
      self.focusKeys.append(key)
      // The handlers wrapped round it are its own, from the outermost on its spine down. They
      // are consecutive: nothing else sits between them in pre-order.
      if spine >= 0 {
        for handler in spine...key {
          self.keyNeedsFocus[handler] = true
        }
      }
      inFocusable = true
    }
    // After the element itself, like a clip: it shadows what is under it.
    if roles & RoleBits.shadow != 0 {
      self.shadowParents.append(shadow)
      self.shadowEffects.append(effect)
      self.shadowClips.append(clip)
      shadow = self.shadowOrder.count
      self.shadowOrder.append(unsafeDowncast(element, to: ShadowElement.self))
    }
    // After the element itself, like a shadow: it blurs what is under it.
    if roles & RoleBits.blur != 0 {
      self.blurParents.append(blur)
      self.blurEffects.append(effect)
      blur = self.blurOrder.count
      self.blurOrder.append(unsafeDowncast(element, to: BlurElement.self))
    }
    if roles & RoleBits.themeScope != 0, self.themeScopeCount > 0, element.mounted {
      let scope = unsafeDowncast(element, to: ThemeScopeElement.self)
      theme = self.themeOrder.count
      scope.collectIndex = theme
      self.themeOrder.append(scope)
    }
    if roles & RoleBits.textStyle != 0 {
      let style = unsafeDowncast(element, to: TextStyleElement.self)
      if style.displayedForeground != nil {
        foreground = self.foregroundOrder.count
        self.foregroundOrder.append(style)
      }
    }
    // After the element itself: a clip keeps in what is under it, not the element.
    if element.clipRect != nil {
      self.clipParents.append(clip)
      self.clipEffects.append(effect)
      clip = self.clipOrder.count
      self.clipOrder.append(element)
    }
    // A container ends the spine: a handler around a stack is not any one focusable's.
    if roles & RoleBits.singleChild == 0 {
      spine = -1
    }
    element.forEachChildInPaintOrder {
      self.collect(
        $0, effect: effect, clip: clip, shadow: shadow, blur: blur, foreground: foreground, theme: theme, key: key, hit: hit,
        spine: spine, inFocusable: inFocusable, leaving: leaving, noHit: noHit
      )
    }
  }
}
