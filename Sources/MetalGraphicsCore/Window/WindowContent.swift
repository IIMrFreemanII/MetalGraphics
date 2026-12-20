import simd

/// What a window draws: the retained UI's element tree (`RetainedContent`), an immediate-mode
/// frame (`ImmediateContent`), or anything else that can run a frame.
///
/// The window's `RootViewRenderer` owns everything around it — the thread, the display link,
/// `Input`, `Graphics2D`, pacing and idling — and asks the content, every frame it runs, to
/// update and then, if it has something new to show, to render. Every member is called on the
/// window's thread.
public protocol WindowContent: AnyObject {
  /// Builds the content, once, when the window's renderer starts: `graphics2D` exists and
  /// `handle` is the window's.
  func mount(in renderer: RootViewRenderer, handle: WindowHandle)
  /// The window closed: let go of everything, unsubscribe from shared state.
  func unmount()
  /// Builds the content again from the code now loaded: after a hot reload, or when asked.
  func rebuild()

  /// The view is now `size` points.
  func resize(to size: float2)
  /// A translucent window's title bar, over the content: see `TitleBarInsets`.
  func setTitleBar(_ insets: TitleBarInsets)

  /// One frame's update: input, animation, layout. Runs every frame, drawn or not.
  func update(size: float2, input: Input, graphics: Graphics2D)
  /// Whether the last update changed what is on screen.
  var needsRender: Bool { get }
  /// Draws the content into `graphics`, inside the frame the renderer opened.
  func render(_ graphics: Graphics2D)
  /// Marks everything for drawing again: a new backing scale, a new background, new shaders.
  func invalidateRender()

  /// Whether a frame now would find nothing to do: the window's frames pause until something
  /// arrives or `nextWakeTime` comes.
  var isIdle: Bool { get }
  /// When, on `clock`, the content next needs a frame while idle (a caret's blink); nil for never.
  var nextWakeTime: Double? { get }
  /// The clock `nextWakeTime` is on, and animations run on: the wall clock, or a headless
  /// window's fake one, set before the content mounts.
  var clock: () -> Double { get set }

  /// The pointer's shape, as the last update left it.
  var pointerStyle: PointerStyle { get }
  /// The focused text, for input methods, as the last update left it.
  func textInputSnapshot() -> TextInputSnapshot
  /// The drag that would leave the view as an AppKit drag, as the last update left it. None by
  /// default.
  var dragExport: DragExportState { get }

  /// The content's element tree for the profiler's tree view (a build with `MG_PROFILER=1` asks
  /// for it while recording). Empty by default.
  func profilerTree() -> [ProfilerChunk.TreeNode]
}

extension WindowContent {
  public func profilerTree() -> [ProfilerChunk.TreeNode] { [] }
  public var dragExport: DragExportState { DragExportState() }
}
