import MetalGraphicsCore
import Foundation
import simd

/// Widget state the interaction pool keeps per interactive id across frames.
@usableFromInline
struct InteractState: BitwiseCopyable {
  /// Where it was last frame, and the clip it was hit inside: what this frame's input hits.
  @usableFromInline var rect = float4.zero
  @usableFromInline var clip = float4.zero
  /// Hover and press transitions, 0...1, eased by the built-in widgets.
  @usableFromInline var hover: Float = 0
  @usableFromInline var press: Float = 0
  /// Where the left button went down (the content's coordinates), how many clicks in a row that
  /// was, and whether the pointer has moved far enough since for it to be a drag.
  @usableFromInline var pressPoint = float2.zero
  @usableFromInline var pressCount: Int32 = 0
  @usableFromInline var dragging = false
  /// The right button went down on it and has not come up.
  @usableFromInline var rightHeld = false
  @inlinable init() {}
}

/// One immediate-mode window's frame state: what the app's closure records widgets into, every
/// frame. Its widgets (`vstack`, `text`, `button`, ...) append nodes to flat columns and return at
/// once; after the closure, the frame is laid out in four linear scans and drawn.
///
///     { ui in
///       ui.vstack(.padding(16).spacing(8)) {
///         ui.text("Frame \(stats.frame)", role: .headline)
///         if ui.button("Reset") { stats.reset() }
///       }
///     }
///
/// Belongs to its window's thread; nothing in a frame locks, allocates in steady state, or
/// retains per node. See `docs/ImmediateMode.md`.
public final class ImmediateContext {
  // MARK: Frame data
  //
  // `@exclusivity(unchecked)`: the properties a frame touches per node (columns, pools, scratch
  // stacks, what widgets read per frame) skip Swift's runtime exclusivity check, which was a
  // quarter to two fifths of recording and drawing (docs/HotSpotsPlan.md, H5). Safe because:
  // - a context belongs to its window's thread, so no two threads ever access it at once;
  // - their types (`Column`, `Nodes`, `Pool`, plain values) have no mutating method that takes a
  //   closure or reaches back into the context, so no access can overlap another: Swift begins an
  //   `inout` access only after its arguments are evaluated, so `self.nodes.x.append(self.f())`
  //   is sequential even when `f` mutates `nodes`.
  // A new mutating method on these types that runs a caller's closure breaks the second point.
  // Debug builds do not check them either; the attribute applies only to accesses compiled in
  // this module.

  @exclusivity(unchecked) @usableFromInline var nodes = Nodes()
  /// The open containers, innermost last.
  @exclusivity(unchecked) @usableFromInline var stack = Column<Int32>(capacity: 64)
  /// The id seeds, innermost last: a widget's id is its key hashed under the top one.
  @exclusivity(unchecked) @usableFromInline var idStack = Column<UInt64>(capacity: 64)
  @usableFromInline let arena: UnsafeMutablePointer<TextArena>
  /// Last frame's text bytes, kept one frame beside `previousNodes` (the two arenas' contents
  /// swap at the start of a frame), so captured subtrees can read last frame's labels.
  let previousArena: UnsafeMutablePointer<TextArena>
  /// The themes this frame's nodes draw in, by `Nodes.themeIndex`: slot 0 is the window's, a
  /// `colorScheme` or `theme` scope adds its own (at most `maxThemes`, deduplicated by identity).
  /// A fixed array reused every frame.
  @exclusivity(unchecked) @usableFromInline var scopedThemes: ContiguousArray<Theme> = []
  /// The slot of the theme the recording is inside of.
  @exclusivity(unchecked) @usableFromInline var currentThemeIndex: Int8 = 0
  /// Where the capture groups of this frame and the last one are, and the outlines asked for.
  var captures = Column<CaptureEntry>(capacity: 8)
  var lastCaptures = Column<CaptureEntry>(capacity: 8)
  var outlineRequests = Column<UInt64>(capacity: 4)
  /// Between `beginFrame` and `endFrame`: "last frame" is `previousNodes`; after, it is `nodes`.
  var isRecording = false
  /// While drawing: the theme slot `graphics.theme` is set to.
  @exclusivity(unchecked) var drawThemeIndex: Int8 = 0
  @exclusivity(unchecked) @usableFromInline var interactions = Pool<InteractState>(initial: InteractState())
  @exclusivity(unchecked) @usableFromInline var scrolls = Pool<ScrollState>(initial: ScrollState())
  @exclusivity(unchecked) @usableFromInline var animations = Pool<AnimationState>(initial: AnimationState())
  @exclusivity(unchecked) @usableFromInline var toggles = Pool<Bool>(initial: false)
  /// `play` and `keyframes` by id: the trigger last seen, when the play started, how it stands.
  var plays = Pool<PlayState>(initial: PlayState())
  /// `slidingStack`: one slot per child (by node id) with where it was laid out and drawn, and this
  /// frame's stacks (node index, and the animation each was given), consumed after layout.
  var slides = Pool<SlideSlot>(initial: SlideSlot())
  var slideStacks = Column<Int32>(capacity: 4)
  /// The open sliding stack a node is being appended to (-1 for none) and the id seed it was opened
  /// under: its direct children without an id of their own take the seed of their `ui.id` scope.
  @exclusivity(unchecked) @usableFromInline var slideParent: Int32 = -1
  @exclusivity(unchecked) @usableFromInline var slideSeed: UInt64 = 0
  var slideAnimations: [UIAnimation] = []
  @exclusivity(unchecked) @usableFromInline var fields = Pool<FieldState>(initial: FieldState())
  /// The pickers' state: a menu picker's open flag and highlight, a colour panel's hue,
  /// saturation and brightness, a calendar's shown month.
  var pickers = Pool<PickerState>(initial: PickerState())
  var colorStates = Pool<ColorState>(initial: ColorState())
  var calendars = Pool<CalendarState>(initial: CalendarState())
  /// What the date widgets keep that is not plain values (a month's grid, formatted titles), by id.
  let dateCache = DateCache()
  /// The font role of a calendar's month title, registered on first use.
  var calendarTitleRole: TextRole?
  /// `geometry` containers by id: where each was laid out last frame, and the size it handed out.
  @exclusivity(unchecked) @usableFromInline var geometries = Pool<GeometryState>(initial: GeometryState())
  /// Charts and gauges by id; each slot's `ChartEngine` / `ChartGaugeRenderer` at the same index.
  @usableFromInline var chartSlots = Pool<ChartSlot>(initial: ChartSlot())
  @usableFromInline var chartEngines: [ChartEngine] = []
  var chartTargets: [ImmediateChartTarget?] = []
  /// The profiling widgets' engines, at their chart slot (`Widgets/Profiling.swift`).
  var profilingEngines: [ProfilingEngine?] = []
  @usableFromInline var gaugeRenderers: [ChartGaugeRenderer] = []
  /// This frame's `geometry` nodes, to compare at the end of the frame.
  @usableFromInline var geometryNodes = Column<Int32>(capacity: 8)
  /// The focused text field's state for input methods, as this frame left it.
  var textInput = TextInputSnapshot.inactive
  /// The earliest time (frame clock) a widget asked to be woken at while idle: a caret's blink.
  var nextWake: Double?
  let textCache = TextCache()
  /// Reused by drawing and hit-testing: clips open during the scan, overlay roots.
  @exclusivity(unchecked) var scratchClips = Column<float4>(capacity: 16)
  @exclusivity(unchecked) var scratchClipEnds = Column<Int32>(capacity: 16)
  /// Beside `scratchClips`: each clip's index in the renderer's clip table, and the one of the
  /// innermost rounded clip at or above it (0 for none), which a clip inside it chains to.
  @exclusivity(unchecked) var scratchClipGPU = Column<Int32>(capacity: 16)
  @exclusivity(unchecked) var scratchClipRounded = Column<Int32>(capacity: 16)
  /// Per clip on the draw stack: the scroll bar to draw as the scan leaves it (top left and size,
  /// in the renderer's centred space) and its colour, clear for a clip that is not a scroll view.
  @exclusivity(unchecked) var scratchClipBar = Column<float4>(capacity: 16)
  @exclusivity(unchecked) var scratchClipBarColor = Column<float4>(capacity: 16)
  @exclusivity(unchecked) var scratchOverlays = Column<Int32>(capacity: 8)
  /// The x spans the title bar's strip is blocked over this frame (`titleBarDragRegions`).
  var scratchTitleSpans = Column<float2>(capacity: 8)
  /// The empty parts of the title bar's strip as last worked out, window points from the top left:
  /// a press there drags a translucent window. Empty with no title bar over the content.
  package internal(set) var titleBarDragRegions: [float4] = []
  /// Where a translucent window's title bar lies over the content (zero in any other window):
  /// what a widget along the window's top keeps clear of. Set by the window before each frame.
  public internal(set) var titleBar = TitleBarInsets.zero
  /// The bar a widget drew in the title bar's row this frame (`windowToolbar`): the window
  /// centres the traffic lights in it. Zero for none.
  package var titleBarRow: Float = 0
  @exclusivity(unchecked) var scratchEffects = Column<EffectFrame>(capacity: 8)
  /// Whether `computeReach` ran for this frame's nodes: `render` skips off-screen subtrees only
  /// then (a caller that lays out and draws by hand draws everything).
  @exclusivity(unchecked) var reachIsValid = false
  /// Whether `render` skips subtrees that miss the clip. Tests turn it off to compare.
  @exclusivity(unchecked) var cullsOffscreen = true
  /// How many nodes the last `render` skipped by culling.
  @exclusivity(unchecked) var culledNodes = 0
  /// Last frame's columns, kept one frame so a subtree removed with a transition can be copied
  /// out, and a memoised one copied in (`ui.memo`).
  @exclusivity(unchecked) @usableFromInline var previousNodes = Nodes()
  /// `ui.memo`s by id: where each one's nodes were last frame and the key they were recorded for.
  @exclusivity(unchecked) @usableFromInline var memos = Pool<MemoState>(initial: MemoState())
  /// This frame's memos that layout may keep sizes in, in record order (their ranges never overlap).
  @exclusivity(unchecked) var memoRuns = Column<MemoRun>(capacity: 16)
  /// What every memo call of the frame reads: this frame's input, whether a memo is open.
  @exclusivity(unchecked) var memoFrame = MemoFrame()
  /// Whether `ui.memo` copies at all. Tests turn it off to compare.
  var memoEnabled: Bool {
    get { self.memoFrame.enabled }
    set { self.memoFrame.enabled = newValue }
  }
  /// Whether adjacent memo copies are made as one (`flushMemoBatch`). Tests turn it off to compare.
  var memoBatching: Bool {
    get { self.memoFrame.batching }
    set { self.memoFrame.batching = newValue }
  }
  /// The memo copies not made yet: a range of last frame's nodes and side rows that adjacent
  /// memos extend, the open container it goes under, and the memos in it. Flushed before anything
  /// else reads or appends to this frame's node columns.
  @exclusivity(unchecked) @usableFromInline var memoBatchPending = false
  @exclusivity(unchecked) var memoBatch = MemoState()
  @exclusivity(unchecked) var memoBatchParent: Int32 = 0
  @exclusivity(unchecked) var memoBatchSlots = Column<Int32>(capacity: 16)
  /// How many batches were copied (a flush is one copy per column), since the context was made.
  var memoFlushes = 0
  /// How many memo closures ran, how many ranges were copied, and how many copies layout kept
  /// last frame's sizes and places for, since the context was made.
  var memoRecords = 0
  var memoCopies = 0
  var memoReuses = 0
  /// Removed subtrees still playing their removal: drawn, never hit, never laid out.
  var ghostNodes = Nodes()
  var ghosts = Column<Ghost>(capacity: 8)
  @exclusivity(unchecked) @usableFromInline var transitions = Pool<TransitionSlot>(initial: TransitionSlot())
  /// Animated icons: a pool by id whose slot indexes a player, made when an icon first appears.
  var glyphSlots = Pool<Int32>(initial: 0)
  var glyphPlayers: [AnimatedGlyphPlayer] = []
  /// Canvases: each one's rows last frame (first, count), and where each row was drawn.
  var canvasRanges = Pool<SIMD2<Int32>>(initial: SIMD2<Int32>(0, 0))
  var canvasHits = Column<CanvasHit>(capacity: 64)
  var paths: [VectorPath] = []
  /// Navigation stacks, and the frames whose pool entries covered pages keep.
  @usableFromInline var navigations = Pool<NavigationSlot>(initial: NavigationSlot())
  var pinnedFrames = Column<PinnedFrame>(capacity: 4)
  /// The window this context draws in, to open presentations' windows from; nil in a harness.
  var presenter: PresenterLink?
  /// Presentations open in windows of their own.
  var windows: [PresentedImmediateWindow] = []
  var strokePaths: [VectorPath] = []
  var pathNames: [String: Int32] = [:]
  @exclusivity(unchecked) var fonts = FontTable()
  /// Rich text: the layout slot each rich text node (by id) was measured at last, the runs handed
  /// to a shaping on a cache miss, and the paints handed to a draw. All reused, never rebuilt.
  var richSlots = IDTable(capacity: 16)
  var richInputs: [TextRunInput] = []
  @exclusivity(unchecked) var richPaintScratch: [TextRunPaint] = []
  /// Every image and theme icon drawn so far, loaded once: what an image node's slot points at.
  @exclusivity(unchecked) @usableFromInline var images = ImageTable()

  // MARK: What a frame reads

  /// The window's size in points.
  @exclusivity(unchecked) public internal(set) var size = float2.zero
  /// The theme the window draws with, following the system's appearance.
  public internal(set) var theme: Theme = ThemeStore.shared.theme
  /// Seconds since the window started drawing, and since the last frame.
  public internal(set) var time: Double = 0
  public internal(set) var deltaTime: Float = 0
  /// This frame's input: the pointer, buttons, keys, scrolling. Read by the built-in widgets.
  @exclusivity(unchecked) public private(set) var input = Input()
  /// The frame's number, from 1.
  @exclusivity(unchecked) public internal(set) var frame: UInt32 = 0
  /// Where the content's top left is in the window, in points: zero for a window's whole
  /// content, the region's position for one embedded in a retained tree (`ImmediateRegion`).
  @exclusivity(unchecked) public var origin = float2.zero
  /// Whether the pointer may reach the content: false while something over an embedded region
  /// (a retained popover) has it. A window's content has it whenever it is in the view.
  public var pointerAllowed = true
  /// Whether key presses reach the content: an embedded region has them after a press inside it.
  public var keysAllowed = true
  /// A modal presentation of this window is open in a window of its own: no pointer or keys here.
  @usableFromInline var blockedByWindow = false

  /// The pointer in the content's own coordinates.
  @inlinable public var pointer: float2 { self.input.mousePosition - self.origin }

  /// Whether the pointer is over the content and may reach it.
  @inlinable public var pointerInside: Bool {
    let p = self.pointer
    return self.pointerAllowed && !self.blockedByWindow && self.input.isPointerInView && p.x >= 0 && p.y >= 0 && p.x < self.size.x && p.y < self.size.y
  }

  // MARK: Interaction

  /// The interactive id under the pointer, from last frame's layout: what the pointer hits now.
  @exclusivity(unchecked) @usableFromInline var hoverID: UInt64 = 0
  /// The id the left button went down on, until it comes up.
  @exclusivity(unchecked) @usableFromInline var activeID: UInt64 = 0
  /// The id keyboard input goes to.
  @exclusivity(unchecked) @usableFromInline var focusID: UInt64 = 0
  /// The native views `nativeView` has shown, by handle: kept for the context's life, so a
  /// node's payload (a handle) means the same view in every frame.
  @usableFromInline var nativeHosts: [NativeViewHost] = []
  @usableFromInline var nativeHostIndex: [ObjectIdentifier: Int32] = [:]
  /// Set by a widget that needs another frame: an animation still running, a click whose result
  /// shows next frame.
  @exclusivity(unchecked) @usableFromInline var wantsFrame = false
  /// This frame's focusable ids, in record order: the Tab order. Last frame's, for a memo's copy.
  @exclusivity(unchecked) @usableFromInline var focusOrder = Column<UInt64>(capacity: 32)
  var lastFocusOrder = Column<UInt64>(capacity: 32)
  /// Which of this frame's key presses a widget has taken, by index (the first 64).
  @exclusivity(unchecked) @usableFromInline var takenKeys: UInt64 = 0
  /// The open `keyScope`s, innermost last (at most 8 deep), and for each whether a focusable
  /// widget has been recorded in it yet this frame.
  @exclusivity(unchecked) @usableFromInline var keyScopes = Column<UInt64>(capacity: 8)
  @exclusivity(unchecked) @usableFromInline var keyScopeHasFocusable = Column<Bool>(capacity: 8)
  /// The scopes the focused widget was recorded in, this frame and last: what scoped keys read.
  @usableFromInline var focusedScopes = Column<UInt64>(capacity: 8)
  @usableFromInline var lastFocusedScopes = Column<UInt64>(capacity: 8)
  /// The scopes that held any focusable widget, this frame and last.
  @usableFromInline var focusableScopes = Column<UInt64>(capacity: 8)
  @usableFromInline var lastFocusableScopes = Column<UInt64>(capacity: 8)
  /// While a closed menu's items are being walked for their shortcuts: nothing is recorded.
  @usableFromInline var menuClosedPass = false
  /// The node index `resolveHover` found, -1 for none: valid until the columns are reset.
  @exclusivity(unchecked) var hoverIndex = -1
  /// The overlay root the pointer is over (last frame's layout), 0 for none.
  @exclusivity(unchecked) @usableFromInline var hoverOverlayID: UInt64 = 0
  /// Set by a menu item chosen this frame: its menu closes.
  var menuChosen = false
  /// The hovered widget's `.help`, and since when it has been hovered: its tooltip.
  var tooltipText: String?
  var hoverStart: Double = 0
  private(set) var lastHoverID: UInt64 = 0
  /// The pointer shape the hovered widget asks for.
  @usableFromInline var pointerStyle: PointerStyle = .default

  // MARK: Results

  /// A hash of everything drawn this frame: when it equals last frame's, nothing needs drawing.
  private(set) var frameHash: UInt64 = 0
  private var lastFrameHash: UInt64 = 1
  private var themeChanged = true
  /// Strokes every node's rect after the frame is drawn, tinted by kind: a layout debugging aid
  /// (`LayoutOutline` in the retained UI). Starts on when `METALGRAPHICS_LAYOUT_OUTLINE=1`.
  public var debugOutline: Bool = ProcessInfo.processInfo.environment["METALGRAPHICS_LAYOUT_OUTLINE"] == "1" {
    didSet { if self.debugOutline != oldValue { self.themeChanged = true } }
  }
  /// Ids recorded twice in one frame (debug builds): two widgets sharing state by mistake.
  private(set) var duplicateIDs: [UInt64] = []
  #if DEBUG
  private var seenIDs = IDTable(capacity: 256)
  #endif

  public init() {
    self.arena = .allocate(capacity: 1)
    self.arena.initialize(to: TextArena())
    self.previousArena = .allocate(capacity: 1)
    self.previousArena.initialize(to: TextArena())
    self.scopedThemes.reserveCapacity(Self.maxThemes)
    self.scopedThemes.append(self.theme)
    self.fonts.resolve(self.theme)
  }

  deinit {
    for case let target? in self.chartTargets { ChartRegistry.shared.unregister(target) }
    self.nodes.deallocate()
    self.stack.deallocate()
    self.idStack.deallocate()
    self.arena.pointee.bytes.deallocate()
    self.arena.deinitialize(count: 1)
    self.arena.deallocate()
    self.previousArena.pointee.bytes.deallocate()
    self.previousArena.deinitialize(count: 1)
    self.previousArena.deallocate()
    self.captures.deallocate()
    self.lastCaptures.deallocate()
    self.outlineRequests.deallocate()
    self.interactions.deallocate()
    self.scrolls.deallocate()
    self.animations.deallocate()
    self.toggles.deallocate()
    self.plays.deallocate()
    self.slides.deallocate()
    self.slideStacks.deallocate()
    self.fields.deallocate()
    self.pickers.deallocate()
    self.colorStates.deallocate()
    self.calendars.deallocate()
    self.geometries.deallocate()
    self.chartSlots.deallocate()
    self.geometryNodes.deallocate()
    self.keyScopes.deallocate()
    self.keyScopeHasFocusable.deallocate()
    self.focusedScopes.deallocate()
    self.lastFocusedScopes.deallocate()
    self.focusableScopes.deallocate()
    self.lastFocusableScopes.deallocate()
    self.scratchClips.deallocate()
    self.scratchClipEnds.deallocate()
    self.scratchClipGPU.deallocate()
    self.scratchClipRounded.deallocate()
    self.scratchClipBar.deallocate()
    self.scratchClipBarColor.deallocate()
    self.scratchOverlays.deallocate()
    self.scratchTitleSpans.deallocate()
    self.scratchEffects.deallocate()
    self.previousNodes.deallocate()
    self.ghostNodes.deallocate()
    self.richSlots.deallocate()
    self.ghosts.deallocate()
    self.transitions.deallocate()
    self.glyphSlots.deallocate()
    self.canvasRanges.deallocate()
    self.canvasHits.deallocate()
    self.navigations.deallocate()
    self.pinnedFrames.deallocate()
    self.focusOrder.deallocate()
    self.lastFocusOrder.deallocate()
    self.memos.deallocate()
    self.memoRuns.deallocate()
    self.memoBatchSlots.deallocate()
    #if DEBUG
    self.seenIDs.deallocate()
    #endif
  }

  /// A role for `font`, to set text in a font the theme has no role for. Register once and keep it.
  public func font(_ font: TextFont) -> TextRole {
    self.fonts.role(for: font)
  }

  // MARK: Frame lifecycle

  /// Starts a frame of `size` points: resets the columns and the arena, opens the root.
  package func beginFrame(size: float2, input: Input, theme: Theme, time: Double, deltaTime: Float) {
    self.frame &+= 1
    self.size = size
    self.titleBarRow = 0
    self.input = input
    // Another view in the window took the keyboard: nothing here keeps focus.
    if input.lostKeyFocus { self.focusID = 0 }
    self.blockedByWindow = !self.windows.isEmpty && self.isBlockedByWindow
    // Last frame's layout is still in the columns: what the pointer hits now.
    self.resolveHover()
    if self.hoverID != self.lastHoverID {
      self.lastHoverID = self.hoverID
      self.hoverStart = time
      self.tooltipText = self.hoverTooltip()
    }
    self.time = time
    self.deltaTime = deltaTime
    // On last frame's layout too, with this frame's time for the scroll bars it shows.
    self.routeWheel()
    if theme !== self.theme {
      self.theme = theme
      self.fonts.resolve(theme)
      self.themeChanged = true
    }
    // Keep last frame's columns for one frame: a transition's removed subtree is copied from them.
    swap(&self.nodes, &self.previousNodes)
    swap(&self.arena.pointee, &self.previousArena.pointee)
    self.nodes.removeAll()
    self.reachIsValid = false
    swap(&self.captures, &self.lastCaptures)
    self.captures.removeAll()
    self.outlineRequests.removeAll()
    self.isRecording = true
    self.scopedThemes.removeAll(keepingCapacity: true)
    self.scopedThemes.append(theme)
    self.currentThemeIndex = 0
    self.stack.removeAll()
    self.idStack.removeAll()
    self.idStack.append(0x9E37_79B9_7F4A_7C15)
    self.arena.pointee.bytes.removeAll()
    TextArena.makeCurrent(self.arena)
    self.wantsFrame = false
    swap(&self.focusOrder, &self.lastFocusOrder)
    self.focusOrder.removeAll()
    self.memoRuns.removeAll()
    self.memoBatchPending = false
    self.memoBatchSlots.removeAll()
    var memo = self.memoFrame
    memo.depth = 0
    memo.frame = self.frame
    memo.keys = !input.keyPresses.isEmpty || !input.keysDown.isEmpty || !input.textInputs.isEmpty || input.characters != nil
    memo.hoverIndex = Int32(clamping: self.hoverIndex)
    memo.pointerInside = self.pointerInside
    memo.pointer = self.pointer
    memo.windowSerial = theme.serial
    self.memoFrame = memo
    self.takenKeys = 0
    self.keyScopes.removeAll()
    self.keyScopeHasFocusable.removeAll()
    swap(&self.focusedScopes, &self.lastFocusedScopes)
    swap(&self.focusableScopes, &self.lastFocusableScopes)
    self.focusedScopes.removeAll()
    self.focusableScopes.removeAll()
    self.geometryNodes.removeAll()
    self.textInput = .inactive
    self.nextWake = nil
    #if DEBUG
    if !self.duplicateIDs.isEmpty { self.duplicateIDs.removeAll() }
    #endif

    var spec = LayoutSpec()
    spec.x.mode = .fixed
    spec.x.value = size.x
    spec.y.mode = .fixed
    spec.y.value = size.y
    spec.align = float2(0, 0)
    let root = self.nodes.append(kind: .root, parent: -1, id: 1, spec: spec, flags: .clips)
    self.stack.append(root)
  }

  /// Ends the frame: closes the root, lays out, resolves what the pointer hovers for next frame,
  /// and hashes what will be drawn.
  package func endFrame() {
    precondition(self.stack.count == 1, "ImmediateUI: \(self.stack.count - 1) container(s) left open at the end of the frame")
    self.flushMemoBatch()
    self.recordTooltip()
    self.nodes.end[0] = Int32(self.nodes.count)
    self.isRecording = false
    Profiler.begin("layout")
    self.layout()
    Profiler.end("layout")
    self.applySlides()
    Profiler.begin("interaction")
    self.resolveInteraction()
    self.resolveFocus()
    Profiler.end("interaction")
    self.resolveGeometry()
    self.updateGhosts()
    Profiler.begin("reach")
    self.computeReach()
    Profiler.end("reach")
    Profiler.begin("hash")
    self.frameHash = self.hashFrame()
    Profiler.end("hash")
    self.flushWindows()
    if self.frame % 60 == 0 {
      self.interactions.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.scrolls.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.animations.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.toggles.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.plays.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.slides.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.fields.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.geometries.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.chartSlots.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.transitions.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.glyphSlots.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.pickers.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.colorStates.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.calendars.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.dateCache.evict(before: self.frame &- 2)
      self.canvasRanges.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.navigations.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.memos.evict(before: self.frame &- 2, pinned: self.pinnedFrames)
      self.textCache.evict(now: self.frame)
    }
    #if DEBUG
    if self.frame % 600 == 0 {
      self.seenIDs.deallocate()
      self.seenIDs = IDTable(capacity: 256)
    }
    #endif
  }

  /// Whether this frame draws something other than the last one did.
  package var needsRender: Bool { self.frameHash != self.lastFrameHash || self.themeChanged }

  /// Marks the frame as drawn.
  package func didRender() {
    self.lastFrameHash = self.frameHash
    self.themeChanged = false
  }

  /// Whether a widget asked for another frame (an animation, a click's result) or a wake.
  public var wantsMoreFrames: Bool { self.wantsFrame || self.nextWake != nil }

  /// Draws everything again next frame, changed or not.
  func invalidateRender() {
    self.themeChanged = true
  }

  // MARK: Recording

  /// The id of `key` under the current seed.
  @inlinable
  func id(_ key: ImText) -> UInt64 {
    let ids = self.idStack
    return IDHash.hash(self.arena.pointee.buffer(key), seed: ids.base[ids.count - 1])
  }

  @inlinable
  func id(_ key: UInt64) -> UInt64 {
    let ids = self.idStack
    return IDHash.hash(key, seed: ids.base[ids.count - 1])
  }

  /// Records `body` under `key`, so widgets with the same labels in a loop get ids of their own:
  /// `ForEach(rows) { row in ui.id(row.id) { … } }`.
  @inlinable
  public func id<Key: Hashable>(_ key: Key, _ body: () -> Void) {
    self.pushID(UInt64(truncatingIfNeeded: key.hashValue))
    body()
    self.idStack.count -= 1
  }

  /// Records `body` under the loop index `index`: cheaper than hashing a key.
  @inlinable
  public func id(index: Int, _ body: () -> Void) {
    self.pushID(UInt64(bitPattern: Int64(index)))
    body()
    self.idStack.count -= 1
  }

  /// Opens the id scope of `key` under the current seed: one read of the stack, one write.
  @inlinable
  func pushID(_ key: UInt64) {
    var ids = self.idStack
    ids.append(IDHash.hash(key, seed: ids.base[ids.count - 1]))
    self.idStack = ids
  }

  @inlinable
  var current: Int32 {
    let s = self.stack
    return s.base[s.count - 1]
  }

  /// Appends a node under the open container, with `style`'s sizing and paint, and `defaults`
  /// for what the style leaves unset.
  @inlinable @discardableResult
  func append(
    _ kind: NodeKind, _ style: Style, id: UInt64 = 0, spacing: Float = 0, align: float2 = float2(0.5, 0.5),
    flags: NodeFlags = [], payload: Int32 = -1, interact: Int32 = -1, meta: Int32 = -1
  ) -> Int32 {
    if self.memoBatchPending { self.flushMemoBatch() }
    var spec = style.spec
    spec.spacing = style.spacing.isNaN ? spacing : style.spacing
    spec.align = float2(style.align.x.isNaN ? align.x : style.align.x, style.align.y.isNaN ? align.y : style.align.y)
    var paint: Int32 = -1
    if style.hasPaint || style.flags.contains(.capsule) || (style.flags.contains(.clips) && style.paint.radii != .zero) {
      var boxPaint = style.paint
      if boxPaint.opacity < 1 {
        boxPaint.fill.w *= boxPaint.opacity
        boxPaint.stroke.w *= boxPaint.opacity
      }
      paint = self.nodes.paints.append(boxPaint)
    }
    var meta = meta
    if meta < 0, !style.help.isEmpty {
      var m = NodeMeta(label: style.help, role: .group)
      m.tooltip = true
      meta = self.nodes.metas.append(m)
    }
    let effect: Int32 = style.hasEffect ? self.nodes.effects.append(style.effect) : -1
    let parent = self.current
    var nodeFlags = style.flags.union(flags)
    // Not hit: inherited down the subtree as it is recorded, so widgets and `resolveHover` check one flag.
    if self.nodes.flags[parent].contains(.noHit) { nodeFlags.insert(.noHit) }
    var id = id
    if parent == self.slideParent, id == 0 {
      let seed = self.idStack[self.idStack.count - 1]
      if seed != self.slideSeed { id = seed }
    }
    let index = self.nodes.append(
      kind: kind, parent: parent, id: id, spec: spec, flags: nodeFlags,
      paint: paint, payload: payload, interact: interact, meta: meta, effect: effect, themeIndex: self.currentThemeIndex
    )
    #if DEBUG
    if id != 0 { self.noteID(id) }
    #endif
    return index
  }

  /// Opens a container: what is recorded until `close()` is inside it.
  @inlinable @discardableResult
  func open(
    _ kind: NodeKind, _ style: Style, id: UInt64 = 0, spacing: Float = 0, align: float2 = float2(0.5, 0.5),
    flags: NodeFlags = [], payload: Int32 = -1, interact: Int32 = -1, meta: Int32 = -1
  ) -> Int32 {
    let index = self.append(kind, style, id: id, spacing: spacing, align: align, flags: flags, payload: payload, interact: interact, meta: meta)
    self.stack.append(index)
    return index
  }

  /// Closes the innermost open container.
  @inlinable
  func close() {
    if self.memoBatchPending { self.flushMemoBatch() }
    let s = self.stack
    self.nodes.close(at: s.base[s.count - 1])
    self.stack.count -= 1
  }

  #if DEBUG
  @usableFromInline
  func noteID(_ id: UInt64) {
    if self.seenIDs.find(id) == Int32(bitPattern: self.frame) {
      self.duplicateIDs.append(id)
    } else {
      self.seenIDs.insert(id, Int32(bitPattern: self.frame))
    }
  }
  #endif

  /// Keeps the window drawing next frame: for something that changes by itself.
  @inlinable
  public func requestFrame() {
    self.wantsFrame = true
  }

  // MARK: Text

  /// Appends a text node.
  @inlinable @discardableResult
  func appendText(_ text: ImText, role: TextRole, color: float4, lineLimit: Int32, style: Style, meta: Int32 = -1) -> Int32 {
    let hash = IDHash.hash(self.arena.pointee.buffer(text), seed: 0x51)
    let payload = self.nodes.texts.append(TextPayload(text: text, hash: hash, role: role, color: color, lineLimit: lineLimit))
    return self.append(.text, style, align: float2(0, 0.5), payload: payload, meta: meta)
  }

  /// The string of `text`, for automation and tests: allocates.
  func string(_ text: ImText) -> String {
    self.arena.pointee.string(text)
  }
}
