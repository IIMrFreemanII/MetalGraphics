import simd

open class UIElement {
  // `@exclusivity(unchecked)`: the properties a layout or render pass reads or writes per element
  // (here, and on `UIContext`, `ThreadState`, `Text`, `Frame`, `SingleChildElement` and
  // `StackElement`) skip Swift's runtime exclusivity check, which was a third of a full layout
  // and a fifth of drawing (docs/HotSpotsPlan.md, H5). Safe because:
  // - a tree, its context and its thread state belong to the window's thread (docs/Threading.md);
  // - they hold plain values, arrays and references, and no mutating method run on one of them
  //   runs a closure that touches the same property: the closures run over `Text.shaped` and
  //   `UIContext.paintGroups` only read their argument;
  // - Swift begins an `inout` access only after evaluating the arguments.
  // A new hot property can join if the same holds. The attribute covers only accesses compiled in
  // the declaring module, which is why `Graphics2D` offers `halfSize` and `currentTextForeground`.
  @exclusivity(unchecked) public var mounted = false

  /// True while this element plays its removal transition. Its parent still holds and lays it
  /// out, but it no longer counts as one of the parent's children, and nothing under it can be
  /// hit.
  @exclusivity(unchecked) public internal(set) var isLeaving = false

  /// Where the container that lays this element out last put it, relative to the container's
  /// own position. Nil until then, and again once unmounted. See `place(_:at:in:)`.
  @exclusivity(unchecked) internal var placement: float2? = nil

  /// How far this element is drawn from where layout put it, while it slides there. Visual
  /// only, like an effect: layout and hit-testing already see it in its new place.
  internal var slideOffset: float2 = .zero

  /// The element that mounted this one: its container, or a popover's anchor. Set on mount and
  /// cleared on unmount. Read only when something mounts or on input, never per frame — it is how
  /// a navigation link or destination finds the stack it is in.
  internal var parent: UIElement? {
    if let container = self.container { return container }
    return (self as? OverlayLayer)?.mountedFrom
  }

  /// The container that mounted this one. Not `weak`: a weakly referenced object gets a side
  /// table, and every retain and release of it then takes the slow path, which made ARC a third
  /// of a layout walk. A mounted element's container is mounted too, and holds it, so it always
  /// outlives this reference, which unmounting clears. An overlay's anchor, which does not hold
  /// it, is the one `weak` exception (`OverlayLayer.mountedFrom`).
  @exclusivity(unchecked) private unowned(unsafe) var container: UIElement? = nil

  /// True while this element's own `mount`/`onMount` run, before its children mount. Content
  /// set then (a component building its body) is mounted with the element and laid out by
  /// whoever mounted it, so it asks for no layout pass of its own: a row scrolling into view
  /// would otherwise lay the whole window out again.
  internal var isMounting = false

  /// Which roles this element plays in the tree order, found once by `UIContext.collect` (the
  /// first time it meets the element) so later rebuilds test a bit instead of casting. An
  /// element's class never changes, so the bits never go stale.
  @exclusivity(unchecked) internal var roleBits: UInt16 = 0

  public init() {}
  
  /// The element's own mount behaviour. Built-in elements override this to register themselves
  /// with the context; `@Component` generates it, which is why a component must not write one (F7).
  ///
  /// To run your own code on mount, override `onMount(_:)` instead.
  open func mount(_ context: UIContext) -> Void {}
  
  /// Called just after this element mounts, before its children do.
  ///
  /// The hook to override in your own elements and components. Unlike `mount(_:)` it is never
  /// generated and never owned by the macro, so overriding it can never collide with `@Component`.
  open func onMount(_ context: UIContext) -> Void {}
  
  // Mounts this element, then its children. The one mount flow for every element kind;
  // containers only differ in what `forEachChild` visits.
  internal final func handleMount(_ context: UIContext, in parent: UIElement?) -> Void {
    guard !self.mounted else { return }
    // Sized afresh where it lands: what it committed or measured before it was unmounted may
    // not hold.
    self.needsLayout = true
    self.measureCache.forgetLaterPasses()
    if let layer = self as? OverlayLayer {
      layer.mountedFrom = parent
    } else {
      self.container = parent
    }
    self.mounted = true
    self.isMounting = true
    self.mount(context)
    self.onMount(context)
    self.isMounting = false

    self.forEachChild { $0.handleMount(context, in: self) }
  }

  /// The nearest element above this one, through `parent`, that is a `T`. O(depth); for use on
  /// mount or on input, not per frame.
  public final func nearestAncestor<T: AnyObject>(_ type: T.Type) -> T? {
    var current = self.parent
    while let element = current {
      if let match = element as? T { return match }
      current = element.parent
    }
    return nil
  }
  
  /// The element's own unmount behaviour. The mirror of `mount(_:)`, and macro-owned in the same
  /// way. To run your own code on unmount, override `onUnmount(_:)` instead.
  open func unmount(_ context: UIContext) -> Void {}

  /// Called just before this element unmounts, before its children do.
  open func onUnmount(_ context: UIContext) -> Void {}

  /// A `@Model` property this element subscribed to with `token` changed. `@Component`
  /// generates it for a component whose body reads a `@Bindable` model; see `ModelObservers`.
  open func __modelDidChange(_ token: Int, _ animated: Bool) -> Void {}

  internal final func handleUnmount(_ context: UIContext) -> Void {
    guard self.mounted else { return }
    self.mounted = false
    self.onUnmount(context)
    self.unmount(context)

    self.forEachChild { $0.handleUnmount(context) }

    // An unmounted element is never animated. Snapping here, rather than letting the animator
    // notice on its next tick, is what lets it hold elements without retaining them.
    context.animator.finishAll(self, context)
    // A child that was leaving would otherwise come back on remount, stuck in its removal state.
    self.dropLeaving()
    self.placement = nil
    self.container = nil
    (self as? OverlayLayer)?.mountedFrom = nil
  }

  /// Forgets children that were playing a removal transition. They are already unmounted.
  internal func dropLeaving() -> Void {}

  /// The `TransitionElement` that transitions this element in and out, if any: this element, or
  /// the first one found walking down through single-child wrappers that draw nothing
  /// themselves. A drawing element or a container ends the walk, since a transition below it
  /// would only move part of what is inserted.
  var transitionOnSpine: TransitionElement? {
    var current: UIElement = self
    while true {
      if let transition = current as? TransitionElement { return transition }
      guard let single = current as? SingleChildElement, !(current is UIRenderableElement),
            let child = single.child
      else { return nil }
      current = child
    }
  }

  // Visits the current children. Leaves have none; containers override this.
  internal func forEachChild(_ body: (UIElement) -> Void) -> Void {}

  /// `forEachChild` for the package's test support (`MetalGraphicsTesting`), which walks trees
  /// from outside the module.
  package final func visitChildren(_ body: (UIElement) -> Void) { self.forEachChild(body) }

  // Visits the current children back to front: what `UIContext` draws and hit-tests them in.
  // The order they are in, unless `.zIndex` says otherwise.
  internal func forEachChildInPaintOrder(_ body: (UIElement) -> Void) -> Void {
    self.forEachChild(body)
  }

  // Applies content at construction time, before the element is mounted.
  internal func applyContent(_ elements: [UIElement]) -> Void {
    assertionFailure("\(type(of: self)) does not accept content")
  }

  open func debugHierarchy(_ offset: String) -> Void {
    print(offset + "\(self)".split(separator: ".").last!)
  }
  
  // MARK: - Layout
  //
  // Layout is SwiftUI's: a parent proposes a size, the child answers with the size it takes,
  // and the parent places it. It happens in two passes over the tree:
  //
  // - `calcSize` commits: it is called once per element per pass, with the proposal the parent
  //   settled on, and stores what the element needs to be placed and drawn.
  // - `calcPosition` then places the element and its children at the sizes committed.
  //
  // To settle on a proposal, a parent may first `measure` a child at others, which commits
  // nothing. Stacks measure each child at its smallest and largest to share space by
  // flexibility.
  //
  // Text styles reach the texts through `TextScope.current`, pushed around a subtree's layout
  // calls. Anything that sizes or places a subtree outside its ancestors' calls must capture the
  // scope where the subtree belongs and lay it out under it, as `ScrollView.positionContent` does.

  /// The size this element takes when offered `proposal`. Commits nothing, so it may be called
  /// any number of times; implementations measure their children with `measure`, never
  /// `calcSize`.
  ///
  /// Must depend only on the element's properties and its children, never on what the last
  /// `calcSize` stored: answers are reused for the rest of the layout pass, and in later passes
  /// while nothing in the element is marked (see `measure`).
  open func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    .zero
  }

  /// `sizeThatFits`, remembered for the rest of the layout pass, and for later passes of the
  /// same layout epoch while nothing in this element changed: it was not marked
  /// (`invalidateLayout(of:)` on it or inside it), mounted again, sized (`calcSize`, which may
  /// store what `sizeThatFits` reads, as a lazy stack's row lengths) or re-measured by force
  /// (`relayoutSize`, on it or inside it). So a stack laid out again because one child changed
  /// measures its other children, and theirs, in one lookup each, not again down their whole
  /// subtrees (`MeasureReuseTests`). Only inside a pass's sizing: a measure outside one (a
  /// presented window fitting its content) starts afresh.
  public final func measure(_ proposal: ProposedSize) -> float2 {
    let generation = LayoutPass.generation
    if let size = self.measureCache.lookup(proposal, generation) {
      return size
    }
    // Not measured at it in this pass: perhaps in an earlier one, still holding.
    let thread = ThreadState.current
    let reuse: UInt32? = UIElement.skipsLayout && thread.layoutSizingPhase && thread.layoutForced == 0 && !self.needsLayout
      ? thread.layoutEpoch : nil
    if reuse != nil, let size = self.measureCache.lookup(proposal, generation, reuseEpoch: reuse) {
      return size
    }
    thread.measurings &+= 1
    let size = self.sizeThatFits(proposal)
    self.measureCache.store(proposal, size, generation, reuseEpoch: reuse)
    return size
  }

  /// Forgets what `measure` keeps past this pass for this element and every container above it.
  /// O(depth).
  internal final func forgetMeasuresUpward() {
    var current: UIElement? = self
    while let element = current {
      element.measureCache.forgetLaterPasses()
      current = element.parent
    }
  }

  // Unchecked: only this element touches it, on its window's thread, never across a call that could
  // reach it again.
  @exclusivity(unchecked) private var measureCache = MeasureCache()

  /// Sizes this element for `proposal`, commits the result, and returns it. Called once per
  /// layout pass, by the parent, with the proposal it settled on — through `layoutSize`, which
  /// skips it when nothing in this element's subtree changed since.
  open func calcSize(_ proposal: ProposedSize) -> float2 {
    .zero
  }

  // MARK: - Incremental layout
  //
  // A layout pass sizes only what changed. `layoutSize` skips an element's `calcSize` when the
  // element is clean (`needsLayout` false), was last sized in the current layout epoch, and is
  // offered the proposal it was last sized for: what it committed then still holds. A change to
  // one element (`UIContext.invalidateLayout(of:)`) marks it and its containers; any other
  // layout invalidation starts a new epoch, so the next pass sizes everything, as before.

  /// Set when this element or something inside it changed what its size or its children's
  /// sizes come to; cleared once it is sized.
  @exclusivity(unchecked) internal var needsLayout = true
  /// The layout epoch, proposal and size of this element's last `calcSize`.
  @exclusivity(unchecked) private var sizedEpoch: UInt32 = .max
  @exclusivity(unchecked) private var sizedProposal = ProposedSize.unspecified
  @exclusivity(unchecked) private var sizedSize = float2()

  /// Off (`METALGRAPHICS_LAYOUT_SKIP=0`), every pass sizes everything: to compare against.
  package nonisolated(unsafe) static var skipsLayout = ProcessInfo.processInfo.environment["METALGRAPHICS_LAYOUT_SKIP"] != "0"

  /// `calcSize`, or the size it committed last time when nothing it depends on changed since.
  /// What containers size their children with.
  public final func layoutSize(_ proposal: ProposedSize) -> float2 {
    let thread = ThreadState.current
    let epoch = thread.layoutEpoch
    // The committed size as well: a direct `calcSize` since (a forced re-measure) moved it.
    if UIElement.skipsLayout, thread.layoutForced == 0, !self.needsLayout, self.sizedEpoch == epoch, self.sizedProposal == proposal, self.getSize() == self.sizedSize {
      thread.layoutSkips &+= 1
      return self.sizedSize
    }
    thread.layoutSizings &+= 1
    // Before sizing, so what is sized inside finds this element already marked and stops.
    self.markNeedsPosition(thread)
    let size = self.calcSize(proposal)
    // What it measured before may rest on what this sizing changed (a lazy stack's lengths).
    self.measureCache.forgetLaterPasses()
    self.sizedEpoch = epoch
    self.sizedProposal = proposal
    self.sizedSize = size
    self.needsLayout = false
    return size
  }

  /// `layoutSize`, never skipped: for a re-measure outside a pass after a change that marked
  /// nothing (content that grew by itself).
  /// The whole subtree is sized, as `calcSize` would, since what changed inside marked nothing.
  public final func relayoutSize(_ proposal: ProposedSize) -> float2 {
    let thread = ThreadState.current
    thread.layoutForced += 1
    defer { thread.layoutForced -= 1 }
    // Something inside changed without marking anything: what its containers measured of it
    // may not hold.
    self.forgetMeasuresUpward()
    return self.layoutSize(proposal)
  }

  /// Sizes this element again for the proposal its container last offered it, from inside its
  /// own `calcPosition`: for what it learns only once positioned (whether it touches the window's
  /// top) that changes how it lays out what is inside. True when its size came out as before, so
  /// its container's layout still holds; false when it never was sized, or its size moved.
  internal final func resizeInPlace() -> Bool {
    guard self.sizedEpoch != .max else { return false }
    let before = self.sizedSize
    return self.relayoutSize(self.sizedProposal) == before
  }

  /// Marks this element and every container up to the root to be sized again on the next pass.
  /// O(depth), integer flags only.
  internal final func markNeedsLayout() {
    var current: UIElement? = self
    while let element = current {
      element.needsLayout = true
      element.needsPosition = true
      element.measureCache.forgetLaterPasses()
      current = element.parent
    }
  }

  // MARK: Incremental positioning
  //
  // A pass positions only what may have moved. `layoutPosition` skips an element's
  // `calcPosition` when nothing in its subtree was sized since it was last positioned
  // (`needsPosition` false) and it is put where it was: everything under it then lands where it
  // did. Sizing an element marks it and its containers (`markNeedsPosition`). An element whose
  // `calcPosition` reads more than its origin and its subtree's sizes (`positionsEveryPass`)
  // marks itself again each time it is positioned, so its containers never skip it; so does one
  // that records title-bar drag regions.

  /// Set when this element or something inside it was sized, or asked to be, since it was last
  /// positioned; cleared as it is positioned.
  @exclusivity(unchecked) internal var needsPosition = true
  /// The thread's `positionMarkEpoch` when this element was last marked inside a pass's sizing.
  @exclusivity(unchecked) private var positionMarkEpoch: UInt32 = .max
  /// Where this element was last positioned, through `layoutPosition`; NaN until then.
  @exclusivity(unchecked) internal private(set) var positionedOrigin = float2(.nan, .nan)
  /// Set by an element whose `calcPosition` reads more than its origin and the sizes in its
  /// subtree, such as the scroll viewport (lazy stacks), or records something each pass: it is
  /// positioned in every pass, and so are its containers. One that records title-bar drag
  /// regions (`TitleBarInsets.addDragRegion`) needs not set it; that is noticed.
  @exclusivity(unchecked) public var positionsEveryPass = false

  /// Marks this element and its containers to be positioned in the next pass. O(depth), or
  /// O(1) inside a pass's sizing, where it stops at a container this sizing already marked:
  /// containers are sized before what is inside them, so that container's own containers are
  /// marked too.
  internal final func markNeedsPosition(_ thread: ThreadState) {
    let sizing = thread.layoutSizingPhase
    let epoch = thread.positionMarkEpoch
    var current: UIElement? = self
    while let element = current {
      if sizing {
        if element.positionMarkEpoch == epoch && element.needsPosition { return }
        element.positionMarkEpoch = epoch
      }
      element.needsPosition = true
      current = element.parent
    }
  }

  /// `calcPosition`, or nothing when this element is put where it was and nothing inside it was
  /// sized since: what containers position their children with. Skips only inside a layout pass
  /// (outside one, positioning is forced: content scrolled, a field re-placing its text).
  public final func layoutPosition(_ position: float2) {
    let thread = ThreadState.current
    if thread.positionSkipping, !self.needsPosition, self.positionedOrigin == position {
      thread.positionSkips &+= 1
      return
    }
    if thread.layoutSizingPhase {
      // Positioned while sizing: marks made so far no longer prove their containers are marked.
      thread.positionMarkEpoch &+= 1
    }
    thread.positionRuns &+= 1
    self.needsPosition = false
    // Moved: everything under it draws somewhere else, positioned again or not, and `UIContext`
    // recomputes the whole subtree's paint bounds (H2.2). Positioned where it was (a container
    // laid out again around a child that changed size): what moved under it is positioned on
    // its own and stamps itself, so only the path to it is marked, and the refresh recomputes
    // its own entries and the stamped groups, not every group under it.
    let moved = self.positionedOrigin != position
    self.positionedOrigin = position
    self.markPaintBoundsMoved(thread.positionMarkEpoch, subtree: moved)
    let dragRegions = thread.titleBarDragRegions.count
    self.calcPosition(position)
    // One that recorded title-bar drag regions (it or something inside), which are collected
    // afresh each pass, is positioned in every pass like one that says so.
    if self.positionsEveryPass || thread.titleBarDragRegions.count != dragRegions {
      self.markNeedsPosition(thread)
    }
  }

  // MARK: Paint bounds marks
  //
  // `UIContext.render` skips a subtree that draws wholly outside what shows (H2.2), from the
  // union of the subtree's paint bounds. Those unions are recomputed only for subtrees in which
  // something was positioned since: positioning stamps the element (`paintBoundsSelfStamp`) and
  // it and its containers (`paintBoundsStamp`) with the thread's `positionMarkEpoch`, which
  // `UIContext` moves on after each recompute. A stamp later than the context's last recompute
  // means "look again". The walk up stops at a container already stamped with the same epoch,
  // so positioning a whole subtree costs O(1) per element plus one walk to the root.

  /// The epoch this element or something under it was last positioned in.
  @exclusivity(unchecked) internal var paintBoundsStamp: UInt32 = 0
  /// The epoch this element itself was last positioned in: everything under it may have moved
  /// with it, positioned or not.
  @exclusivity(unchecked) internal var paintBoundsSelfStamp: UInt32 = 0

  /// Stamps this element as positioned in `epoch`, and its containers as holding something that
  /// was. O(1) once a container is stamped. Through `container` only: an overlay's anchor does
  /// not draw it.
  internal final func markPaintBoundsMoved(_ epoch: UInt32, subtree: Bool = true) {
    if subtree { self.paintBoundsSelfStamp = epoch }
    var current: UIElement? = self
    while let element = current, element.paintBoundsStamp != epoch {
      element.paintBoundsStamp = epoch
      current = element.container
    }
  }

  /// Whether `ancestor` holds this element, through containers (not an overlay's anchor). O(depth);
  /// for the registrations of rows a lazy stack mounts, not per frame.
  internal final func isContained(in ancestor: UIElement) -> Bool {
    var current = self.container
    while let element = current {
      if element === ancestor { return true }
      current = element.container
    }
    return false
  }

  /// The axis of the stack this element is directly in, set by the stack as it lays it out: 0
  /// horizontal, 1 vertical, nil outside one. A `Spacer` grows and a `Divider` runs by it.
  @exclusivity(unchecked) internal var stackAxis: Int? = nil

  /// Set by `.hidden()`: laid out as usual, but neither drawn nor hit, nor anything under it.
  @exclusivity(unchecked) public internal(set) var isHidden = false
  /// False after `.allowsHitTesting(false)`: drawn, but the pointer passes through it and
  /// everything in it to what is underneath.
  public internal(set) var allowsHitTesting = true

  // MARK: - Layout values

  /// What layout modifiers that wrap nothing set on this element: its priority, z-index,
  /// alignment guides and grid cell options. Nil until one is set, which is almost always, so
  /// an element that sets none pays one pointer for them all.
  @exclusivity(unchecked) private var traits: LayoutTraits? = nil

  private var ensuredTraits: LayoutTraits {
    if let traits = self.traits { return traits }
    let traits = LayoutTraits()
    self.traits = traits
    return traits
  }

  /// Set by `.alignmentGuide(_:computeValue:)`, latest last; nil when never set.
  internal var ownGuides: [(key: AlignmentKey, compute: (ViewDimensions) -> Float)]? {
    get { self.traits?.guides }
    set { self.ensuredTraits.guides = newValue }
  }

  /// Where `key`'s guide lies in this element, from its top left along the guide's axis, when
  /// it is offered `proposal` and takes `size`: what the element or its content defines, else
  /// the guide's default.
  public final func alignmentValue(_ key: AlignmentKey, _ proposal: ProposedSize, _ size: float2) -> Float {
    // Nothing overrides a fraction guide until some element has an explicit one.
    if key.isFraction && !AlignmentKey.anyExplicit {
      return key.defaultValue(size)
    }
    return self.guideValue(key, proposal, size) ?? key.defaultValue(size)
  }

  /// The guide this element defines for `key` when offered `proposal` and sized `size`, or nil
  /// for the default. Its own explicit guide here; a text adds its baselines, and wrappers and
  /// containers pass on what their content defines, moved to where they put it.
  open func guideValue(_ key: AlignmentKey, _ proposal: ProposedSize, _ size: float2) -> Float? {
    self.explicitGuide(key, size)
  }

  final func explicitGuide(_ key: AlignmentKey, _ size: float2) -> Float? {
    guard let guides = self.ownGuides else { return nil }
    for guide in guides.reversed() where guide.key == key {
      return guide.compute(ViewDimensions(size))
    }
    return nil
  }

  /// Where `child`, offered `proposal` and sized `childSize`, goes within a box of `size` so
  /// that its `alignment` guides meet the box's own: `(size - childSize) * alignment` unless a
  /// guide is not a plain fraction, or the child defines one. Negative when the child is larger.
  final func alignedOffset(
    _ child: UIElement, _ alignment: Alignment, in size: float2, _ proposal: ProposedSize, _ childSize: float2
  ) -> float2 {
    var offset = float2()
    for axis in 0..<2 {
      let key = alignment.key(axis)
      offset[axis] = key.defaultValue(size) - child.alignmentValue(key, proposal, childSize)
    }
    return offset
  }

  final func addGuide(_ key: AlignmentKey, _ compute: @escaping (ViewDimensions) -> Float) {
    AlignmentKey.anyExplicit = true
    if self.ownGuides == nil {
      self.ownGuides = []
    }
    self.ownGuides!.append((key, compute))
  }

  /// Set by `.zIndex(_:)`; nil when never set. See `zIndex`.
  internal var ownZIndex: Float? {
    get { self.traits?.zIndex }
    set { self.ensuredTraits.zIndex = newValue }
  }

  /// Where this element is drawn among its siblings: higher in front. Siblings with the same
  /// index keep their order. 0 by default; read through the wrappers around the element that set
  /// it, like `layoutPriority`.
  public var zIndex: Float {
    var current: UIElement = self
    while true {
      if let index = current.ownZIndex { return index }
      guard let single = current as? SingleChildElement, let child = single.child else { return 0 }
      current = child
    }
  }

  /// Set by `.tag(_:)`; nil when never set. See `tagValue`.
  internal var ownTag: AnyHashable? {
    get { self.traits?.tag }
    set { self.ensuredTraits.tag = newValue }
  }

  /// What a `Picker` option selects: the value `.tag(_:)` gave it, read through the wrappers
  /// around the element that set it, like `layoutPriority`. Nil when none did.
  public var tagValue: AnyHashable? {
    var current: UIElement = self
    while true {
      if let tag = current.ownTag { return tag }
      guard let single = current as? SingleChildElement, let child = single.child else { return nil }
      current = child
    }
  }

  /// Set by `.layoutPriority(_:)`; nil when never set. See `layoutPriority`.
  internal var ownLayoutPriority: Float? {
    get { self.traits?.layoutPriority }
    set { self.ensuredTraits.layoutPriority = newValue }
  }

  /// Set by the `.gridCell…` modifiers; nil when none was. See `gridCell`.
  internal var ownGridCell: GridCellOptions? {
    get { self.traits?.gridCell }
    set { self.ensuredTraits.gridCell = newValue }
  }

  /// How a `Grid` lays this element out as a cell, read through the wrappers around the
  /// element that set it; nil when nothing did.
  var gridCell: GridCellOptions? {
    var current: UIElement = self
    while true {
      if let cell = current.ownGridCell { return cell }
      guard let single = current as? SingleChildElement, let child = single.child else { return nil }
      current = child
    }
  }

  /// How early a stack gives this element its share of space: children of higher priority are
  /// sized first, and those of lower priority get only their smallest size until then. 0 by
  /// default.
  ///
  /// Read through the wrappers a modifier chain puts around the element that set it, as in
  /// SwiftUI, where `.layoutPriority(1).padding()` still gives the padded element priority 1.
  public var layoutPriority: Float {
    var current: UIElement = self
    while true {
      if let priority = current.ownLayoutPriority { return priority }
      guard let single = current as? SingleChildElement, let child = single.child else { return 0 }
      current = child
    }
  }

  open func getSize() -> float2 {
    return .init()
  }
  
  open func calcPosition(_ position: float2) -> Void {}

  /// Positions `child` at `origin`, recording where that is relative to `containerOrigin`.
  ///
  /// Containers that stack or align their children position them through this. In a layout pass
  /// caused by an animated change, a child whose place within its container moved slides there
  /// from where it was drawn, instead of jumping. Placements are relative so that a container
  /// that moves slides as one, rather than every element under it sliding on its own.
  public final func place(_ child: UIElement, at origin: float2, in containerOrigin: float2) -> Void {
    let placement = origin - containerOrigin
    if let pass = LayoutPass.current, let old = child.placement, old != placement {
      child.startSlide(by: old - placement, pass)
    }
    child.placement = placement
    child.layoutPosition(origin)
  }

  private func startSlide(by delta: float2, _ pass: LayoutPass) -> Void {
    let context = pass.context
    let from = self.slideOffset + delta
    if self.slideOffset == .zero {
      // Not an effect node yet: the next render has to collect it as one.
      context.invalidate(.treeOrder)
    }
    self.slideOffset = from
    context.animator.run(
      self, .slide, from: from.packed, to: float2.zero.packed, pass.animation, context,
      restart: true, group: pass.group,
      apply: { element, value, context in
        element.slideOffset = float2(packed: value)
        context.invalidate()
      },
      completion: nil
    )
  }

  /// This element's own contribution to how it and everything under it is drawn: its slide.
  /// `EffectElement` adds its opacity, scale and offset.
  var localEffect: EffectState {
    EffectState(opacity: 1, scale: 1, translate: self.slideOffset)
  }

  /// Whether `UIContext` has to resolve an effect for this element this frame.
  var hasEffect: Bool { self.slideOffset != .zero }

  /// The rect everything under this element is kept inside, drawn and hit alike, or nil when it
  /// clips nothing. In layout coordinates: `UIContext` moves it with the effects above.
  var clipRect: ClipRect? { nil }

  /// How far `clipRect`'s corners are rounded, in `UIShape.radii`'s order. Drawing keeps inside
  /// the rounded rect; hit-testing, cheaper, inside `clipRect`.
  var clipCornerRadii: float4 { .zero }
}

/// The animated layout pass under way, if any. Set by `UIContext.update` only around the
/// positioning of a pass that an animated change caused, which is what `place` checks.
struct LayoutPass {
  static var current: LayoutPass? {
    get { ThreadState.current.layoutPass }
    set { ThreadState.current.layoutPass = newValue }
  }

  /// Which layout pass is under way, or last ran, on this thread. What `measure` remembers is
  /// valid for one generation only.
  static var generation: UInt32 {
    @inline(__always) get { LayoutGenerationSlot.value }
    set { LayoutGenerationSlot.value = newValue }
  }

  unowned let context: UIContext
  let animation: UIAnimation
  let group: AnimationGroup?
}

/// The layout values of one element that modifiers set in place. See `UIElement.traits`.
final class LayoutTraits {
  var tag: AnyHashable? = nil
  var layoutPriority: Float? = nil
  var zIndex: Float? = nil
  var guides: [(key: AlignmentKey, compute: (ViewDimensions) -> Float)]? = nil
  var gridCell: GridCellOptions? = nil
}
