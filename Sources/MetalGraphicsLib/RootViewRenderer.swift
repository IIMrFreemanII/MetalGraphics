import MetalKit

/// One window's renderer: owns the retained tree built by `root` and runs its frames, on the
/// window's own `WindowThread`. The AppKit host builds one renderer per window on that thread.
///
/// Frames come from a display link on the thread's run loop, with the view's drawable. A window
/// with nothing to draw — nothing invalidated, nothing animating — pauses it, and anything posted
/// to the thread (an input event, a shared model's write, a resize) resumes it: an idle window
/// costs nothing, not even a wakeup per display refresh.
open class RootViewRenderer: ViewRenderer, CAMetalDisplayLinkDelegate {
  package private(set) var automationRevision: UInt64 = 0
  /// Frame times for automation's `perf`: only in an app launched for automation; nil, each
  /// frame pays one check.
  package let automationStats: AutomationFrameStats? = AutomationFrameStats.isRecording ? AutomationFrameStats() : nil
  /// Testing only: windows keep drawing while hidden (covered, minimised, off screen), as if
  /// visible. The benchmarks set it to run with their windows out of sight (`Benchmarks/`). Set
  /// before any window opens; off, a hidden window stops drawing, as it should.
  package nonisolated(unsafe) static var drawsWhenOccluded = false
  public let root = Frame(float2())
  public let scene: WindowScene
  private let makeRoot: @Sendable (WindowScene) -> UIElement
  /// The view's layer. Released on the main thread when the window closes.
  private var layer: CAMetalLayer?
  private var displayLink: CAMetalDisplayLink?
  /// The view's scale, as its last resize sent it: what a layer attached later is sized with.
  private var scale: Float = 0
  private weak var handle: WindowHandle?
  /// Where the handle's events are swapped out to at the start of a frame; reused.
  private var events: [InputEvent] = []
  private var isOccluded = false
  /// The cursor the frame last asked for, and who shows it: the view, on the main thread.
  private var pointerStyle = PointerStyle.default
  private let showPointerStyle: @Sendable (PointerStyle) -> Void
  /// The focused text as input methods last heard of it, and who hears: the view, on the main
  /// thread.
  private var textInput = TextInputSnapshot.inactive
  private let showTextInput: @Sendable (TextInputSnapshot) -> Void
  /// Resumes the paused frames when the earliest wake is due.
  private var wakeTimer: CFRunLoopTimer?
  /// Swaps the window's theme when the appearance changes.
  private var themeSubscriber: ThemeSubscriber?

  public init(
    scene: WindowScene, layer: CAMetalLayer?,
    root: @escaping @Sendable (WindowScene) -> UIElement,
    showPointerStyle: @escaping @Sendable (PointerStyle) -> Void,
    showTextInput: @escaping @Sendable (TextInputSnapshot) -> Void = { _ in }
  ) {
    self.scene = scene
    self.layer = layer
    self.makeRoot = root
    self.showPointerStyle = showPointerStyle
    self.showTextInput = showTextInput
    super.init()
  }

  /// Builds the tree and starts the frames. On the window's thread, once. Without a layer, as
  /// in a headless window, nothing drives the frames: whoever made it calls `runFrame`.
  func start(handle: WindowHandle) {
    self.handle = handle
    let graphics = Graphics2D()
    graphics.profiler.label = "\(self.scene.sceneID) \(self.scene.id.uuidString.prefix(4))"
    self.graphics2D = graphics
    self.uiContext.scene = self.scene
    self.uiContext.setTheme(ThemeStore.shared.theme)
    self.uiContext.onTitleBarDragRegions = { [weak handle] regions in handle?.setTitleBarDragRegions(regions) }
    self.themeSubscriber = ThemeSubscriber(context: self.uiContext)
    self.root.mounted = true
    self.scene.storage.holdsChanges = true
    self.root.setChild(self.makeRoot(self.scene), self.uiContext)
    self.scene.storage.holdsChanges = false
    self.resizeRenderGrid(for: self.windowSize)

    if let layer = self.layer {
      self.startDisplayLink(layer)
    }
    // Every window on the thread resumes when work arrives: the root's handle holds them all.
    let root = handle.root
    root.surfaces.append(self)
    if handle.parent == nil {
      handle.executor.didDrain = { [weak root] in root?.resumeSurfaces() }
    }
    self.start()
  }

  private func startDisplayLink(_ layer: CAMetalLayer) {
    let link = CAMetalDisplayLink(metalLayer: layer)
    // As MTKView drew: 60 frames a second.
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
    link.delegate = self
    link.add(to: .current, forMode: .common)
    self.displayLink = link
  }

  /// Draws into `layer` from now on: a view made after the renderer, as a presentation's window
  /// is, once the main thread has made it.
  func attach(layer: CAMetalLayer) {
    guard self.displayLink == nil, self.graphics2D != nil else { return }
    self.layer = layer
    if self.scale > 0 {
      self.setDrawableSize(layer)
    }
    self.startDisplayLink(layer)
    self.resume()
  }

  // New code only runs in a fresh tree; the root reopens what it stored in the scene.
  override open func hotReload() {
    self.rebuild()
  }

  /// Replaces the tree with a new one from `root`, which reads the scene's storage afresh.
  public func rebuild() {
    self.root.setChild(self.makeRoot(self.scene), self.uiContext)
    self.resume()
  }

  /// Draws on `color` where the tree draws nothing: clear lets the desktop through a
  /// translucent window (`WindowChrome.translucent`).
  func setBackground(_ color: float4) {
    self.graphics2D?.background = color
    self.uiContext.invalidate(.render)
    self.resume()
  }

  /// The content runs under a title bar where `insets` says: see `TitleBarInsets`.
  func setTitleBar(_ insets: TitleBarInsets) {
    self.uiContext.setTitleBar(insets)
    self.resume()
  }

  /// The view is `size` points, `scale` pixels each.
  func resize(to size: float2, scale: Float) {
    self.resize(to: size)
    // Moving between displays can change only the backing scale. The retained tree needs a
    // render for its pixel-sized resources even when layout in points stays the same.
    if self.scale != scale { self.uiContext.invalidate(.render) }
    self.scale = scale
    if let layer = self.layer {
      self.setDrawableSize(layer)
    }
    self.resume()
  }

  private func setDrawableSize(_ layer: CAMetalLayer) {
    // Off the main thread a layer's changes need a transaction of their own.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.drawableSize = CGSize(
      width: CGFloat(self.windowSize.x * self.scale), height: CGFloat(self.windowSize.y * self.scale)
    )
    CATransaction.commit()
  }

  /// A hidden window (minimized, fully covered, on another Space) stops drawing. Invalidations
  /// made meanwhile — a shared model written from another window — stay pending, and its first
  /// frame back draws them.
  func setOccluded(_ occluded: Bool) {
    let occluded = occluded && !Self.drawsWhenOccluded
    self.isOccluded = occluded
    if occluded {
      self.displayLink?.isPaused = true
    } else {
      self.resume()
    }
  }

  func resume() {
    guard !self.isOccluded else { return }
    if self.displayLink?.isPaused == true { self.waking = true }
    self.displayLink?.isPaused = false
  }

  /// Set when the paused frames resume, until a frame is drawn: that frame waits for a GPU
  /// that has clocked down while idle, and `perf` reports it apart from the steady frames.
  private var waking = false

  /// Arms a timer on this thread's run loop that resumes the frames when the context's earliest
  /// wake is due, replacing any armed before. A caret blinks this way at two frames a second,
  /// with nothing running in between.
  private func armWakeTimer() {
    if let timer = self.wakeTimer {
      CFRunLoopTimerInvalidate(timer)
      self.wakeTimer = nil
    }
    guard let next = self.uiContext.nextWakeTime, self.displayLink != nil else { return }
    let delay = max(next - self.uiContext.clock(), 0)
    nonisolated(unsafe) let renderer = self
    let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0) { _ in
      renderer.wakeTimer = nil
      renderer.resume()
    }
    self.wakeTimer = timer
    CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
  }

  /// Whether its frames are paused, idle or hidden.
  package var isPaused: Bool {
    self.displayLink?.isPaused ?? false
  }

  /// Whether a frame would find something to do.
  package var hasWork: Bool {
    !self.uiContext.isIdle || self.handle?.hasEvents == true
  }

  /// The window closed. Unmounting the tree unsubscribes it from shared models and frees the
  /// context's registries; the frames stop, and the layer goes back to the main thread.
  func teardown() {
    if let timer = self.wakeTimer {
      CFRunLoopTimerInvalidate(timer)
      self.wakeTimer = nil
    }
    self.displayLink?.invalidate()
    self.displayLink = nil
    if let root = self.handle?.root {
      root.surfaces.removeAll { $0 === self }
    }
    self.root.handleUnmount(self.uiContext)
    self.themeSubscriber?.stop()
    self.themeSubscriber = nil
    self.graphics2D = nil
    nonisolated(unsafe) let layer = self.layer
    self.layer = nil
    DispatchQueue.main.async { _ = layer }
  }

  public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    self.frame(drawable: update.drawable)
  }

  /// Processes queued input through the normal frame pipeline on the owning thread.
  /// Each automation transition gets its own frame, even while the window is occluded.
  /// The display link will present the changed state on its next available drawable.
  @discardableResult
  package func automationFrame() -> Bool {
    guard self.hasWork else { return self.windowSize.x > 0 && self.windowSize.y > 0 }
    // Keep the render invalidation pending for the real drawable. Updating input and layout
    // does not require reconstructing GPU draw data, nor consume a presentation. Nor is it
    // counted in `perf`'s frames: it draws nothing, and the display link's next frame does.
    let ran = self.runFrame(counted: false) { _, _ in }
    self.resume()
    return ran
  }

  /// Replays the current paint list into an on-demand target at the window's backing scale.
  /// Does not resize or lay out the live tree, and leaves the next display frame invalidated.
  package func automationPixels() -> (width: Int, height: Int, bgra: [UInt8], scale: Float)? {
    guard let graphics = self.graphics2D, self.windowSize.x > 0, self.windowSize.y > 0 else { return nil }
    let scale = max(self.scale, 1)
    guard self.windowSize.x * scale <= 16384, self.windowSize.y * scale <= 16384,
      self.windowSize.x * self.windowSize.y * scale * scale <= 64_000_000 else { return nil }
    let target = Graphics2D.makeOffscreenTarget(size: self.windowSize, pixelsPerPoint: scale)
    graphics.time = self.time
    graphics.render(into: target, pixelsPerPoint: scale) { _ in
      self.uiContext.render(root: self.root, graphics)
    }
    self.uiContext.invalidate(.render)
    self.resume()
    let pixels = graphics.readPixels(target)
    return (pixels.width, pixels.height, pixels.bgra, scale)
  }

  /// One frame, drawn into the view's drawable; paused once there is nothing left to do.
  func frame(drawable: CAMetalDrawable?) {
    guard self.runFrame(draw: { graphics, body in
      graphics.context(in: FrameTarget(drawable: drawable)) { _ in body() }
    }) else { return }

    if self.uiContext.isIdle, self.graphics2D?.needsDamageFrames != true, self.handle?.hasEvents != true {
      self.displayLink?.isPaused = true
      self.armWakeTimer()
    }
    // Another window on the thread whose tree this frame changed — a presentation and its
    // presenter — may be paused with nothing posted to wake it.
    if let root = self.handle?.root, root.surfaces.count > 1 {
      root.wakeSurfaces(except: self)
    }
  }

  /// One frame: the input that arrived since the last, update, then — if anything changed —
  /// `draw`, which runs the body it is given inside a frame of `Graphics2D`: into the view's
  /// drawable, or an offscreen texture in a headless window. Returns false when the window has
  /// no size yet, and nothing ran.
  @discardableResult
  func runFrame(counted: Bool = true, draw: (Graphics2D, () -> Void) -> Void) -> Bool {
    // Nothing is laid out before the view's size arrives: at no size, a scroll view would
    // clamp its offset to content it cannot show, and keep it once the window has its size.
    guard let graphics = self.graphics2D, self.windowSize.x > 0, self.windowSize.y > 0 else {
      return false
    }
    let frameStart = self.automationStats == nil || !counted ? 0 : mach_absolute_time()
    self.updateTime()
    self.handle?.takeEvents(into: &self.events)
    for event in self.events {
      self.input.apply(event)
    }
    self.events.removeAll(keepingCapacity: true)

    let profiler = graphics.profiler
    let updateStart = profiler.start()
    self.uiContext.update(root: self.root, size: self.windowSize, input: self.input, graphics: graphics)
    profiler.add(.update, since: updateStart)
    // The cursor is the main thread's: sent only when it changes.
    if self.uiContext.pointerStyle != self.pointerStyle {
      self.pointerStyle = self.uiContext.pointerStyle
      self.showPointerStyle(self.pointerStyle)
    }
    // So is the input method: sent only when the focused text, its selection or caret changed.
    var textInput = self.uiContext.textInputSnapshot()
    textInput.appliedSequence = self.input.textInputSequence
    if textInput != self.textInput {
      self.textInput = textInput
      self.showTextInput(textInput)
    }

    // Nothing changed since the last frame, so there is nothing new to present: the layer keeps
    // showing the last drawable. A running animation keeps `needsRender` set every frame.
    //
    // The input's per-frame state (clicks, deltas, keys) is reset at the end of every frame,
    // drawn or not, or a click would still read as pressed on every frame after it.
    //
    // The redrawn-area tint (`showDamage`) fades over a few frames after the last change, so
    // those frames are presented even though nothing changed.
    let drawn = self.uiContext.needsRender || graphics.needsDamageFrames
    if drawn {
      graphics.time = self.time
      draw(graphics) {
        let renderStart = profiler.start()
        self.uiContext.render(root: self.root, graphics)
        profiler.add(.uiRender, since: renderStart)
      }
    }
    self.input.endFrame()
    self.automationRevision &+= 1
    if counted, let stats = self.automationStats {
      stats.add(since: frameStart, drawn: drawn, waking: drawn && self.waking)
      if drawn { self.waking = false }
    }
    return true
  }
}
