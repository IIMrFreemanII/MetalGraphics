import MetalKit

/// One window's renderer: owns the window's `WindowContent` and runs its frames, on the window's
/// own `WindowThread`. The AppKit host builds one renderer per window on that thread.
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
  public let scene: WindowScene
  /// What the window draws: the retained tree, an immediate frame. Made with the renderer.
  public let content: any WindowContent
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
  /// The drag the view would hand to AppKit, as it last heard: compared by sequence only.
  private var dragExportSequence = 0

  public init(
    scene: WindowScene, layer: CAMetalLayer?,
    content: @Sendable (WindowScene) -> any WindowContent,
    showPointerStyle: @escaping @Sendable (PointerStyle) -> Void,
    showTextInput: @escaping @Sendable (TextInputSnapshot) -> Void = { _ in }
  ) {
    self.scene = scene
    self.layer = layer
    self.content = content(scene)
    self.showPointerStyle = showPointerStyle
    self.showTextInput = showTextInput
    self.profilerWindow = Profiler.newWindow(title: scene.sceneID)
    super.init()
  }

  /// This window's id in profiler recordings.
  package let profilerWindow: UInt32

  /// Sends the window's element tree to a recording in progress. On the window's thread. Does
  /// nothing unless built with `MG_PROFILER=1` and recording.
  package func emitProfilerTree() {
    #if MG_PROFILER
    guard ProfilerRecorder.shared.sendsTrees else { return }
    ProfilerRecorder.shared.emitTree(
      .init(window: self.profilerWindow, time: mach_absolute_time(), nodes: self.content.profilerTree()))
    #endif
  }

  /// Mounts the content and starts the frames. On the window's thread, once. Without a layer, as
  /// in a headless window, nothing drives the frames: whoever made it calls `runFrame`.
  package func start(handle: WindowHandle) {
    self.handle = handle
    let graphics = Graphics2D()
    graphics.profiler.label = "\(self.scene.sceneID) \(self.scene.id.uuidString.prefix(4))"
    graphics.profilerWindow = self.profilerWindow
    self.graphics2D = graphics
    self.content.mount(in: self, handle: handle)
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
  package func attach(layer: CAMetalLayer) {
    guard self.displayLink == nil, self.graphics2D != nil else { return }
    self.layer = layer
    if self.scale > 0 {
      self.setDrawableSize(layer)
    }
    self.startDisplayLink(layer)
    self.resume()
  }

  // New code only runs in content built again; it reopens what it stored in the scene.
  override open func hotReload() {
    self.rebuild()
  }

  /// Builds the content again, which reads the scene's storage afresh.
  public func rebuild() {
    self.content.rebuild()
    self.resume()
  }

  /// Draws on `color` where the tree draws nothing: clear lets the desktop through a
  /// translucent window (`WindowChrome.translucent`).
  package func setBackground(_ color: float4) {
    self.graphics2D?.background = color
    self.content.invalidateRender()
    self.resume()
  }

  /// The content runs under a title bar where `insets` says: see `TitleBarInsets`.
  package func setTitleBar(_ insets: TitleBarInsets) {
    self.content.setTitleBar(insets)
    self.resume()
  }

  override open func resize(to size: float2) {
    super.resize(to: size)
    self.content.resize(to: size)
  }

  /// The view is `size` points, `scale` pixels each.
  package func resize(to size: float2, scale: Float) {
    self.resize(to: size)
    // Moving between displays can change only the backing scale. The retained tree needs a
    // render for its pixel-sized resources even when layout in points stays the same.
    if self.scale != scale { self.content.invalidateRender() }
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
  package func setOccluded(_ occluded: Bool) {
    let occluded = occluded && !Self.drawsWhenOccluded
    self.isOccluded = occluded
    if occluded {
      self.displayLink?.isPaused = true
    } else {
      self.resume()
    }
  }

  package func resume() {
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
    guard let next = self.content.nextWakeTime, self.displayLink != nil else { return }
    let delay = max(next - self.content.clock(), 0)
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
    !self.content.isIdle || self.handle?.hasEvents == true
  }

  /// The window closed. Unmounting the tree unsubscribes it from shared models and frees the
  /// context's registries; the frames stop, and the layer goes back to the main thread.
  package func teardown() {
    if let timer = self.wakeTimer {
      CFRunLoopTimerInvalidate(timer)
      self.wakeTimer = nil
    }
    self.displayLink?.invalidate()
    self.displayLink = nil
    if let root = self.handle?.root {
      root.surfaces.removeAll { $0 === self }
    }
    self.content.unmount()
    self.graphics2D?.nativeViews.removeAll(handle: self.handle)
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
      self.content.render(graphics)
    }
    self.content.invalidateRender()
    self.resume()
    let pixels = graphics.readPixels(target)
    return (pixels.width, pixels.height, pixels.bgra, scale)
  }

  /// One frame, drawn into the view's drawable; paused once there is nothing left to do.
  package func frame(drawable: CAMetalDrawable?) {
    guard self.runFrame(draw: { graphics, body in
      graphics.context(in: FrameTarget(drawable: drawable)) { _ in body() }
    }) else { return }

    if self.content.isIdle, self.graphics2D?.needsDamageFrames != true, self.handle?.hasEvents != true {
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
  package func runFrame(counted: Bool = true, draw: (Graphics2D, () -> Void) -> Void) -> Bool {
    // Nothing is laid out before the view's size arrives: at no size, a scroll view would
    // clamp its offset to content it cannot show, and keep it once the window has its size.
    guard let graphics = self.graphics2D, self.windowSize.x > 0, self.windowSize.y > 0 else {
      return false
    }
    let frameStart = self.automationStats == nil || !counted ? 0 : mach_absolute_time()
    if counted { Profiler.frameBegin(window: self.profilerWindow) }
    self.updateTime()
    self.handle?.takeEvents(into: &self.events)
    for event in self.events {
      self.input.apply(event)
    }
    self.events.removeAll(keepingCapacity: true)

    let profiler = graphics.profiler
    let updateStart = profiler.start()
    Profiler.begin("update")
    self.content.update(size: self.windowSize, input: self.input, graphics: graphics)
    Profiler.end("update")
    profiler.add(.update, since: updateStart)
    // The cursor is the main thread's: sent only when it changes.
    let pointerStyle = self.content.pointerStyle
    if pointerStyle != self.pointerStyle {
      self.pointerStyle = pointerStyle
      self.showPointerStyle(self.pointerStyle)
    }
    // So is the input method: sent only when the focused text, its selection or caret changed.
    var textInput = self.content.textInputSnapshot()
    textInput.appliedSequence = self.input.textInputSequence
    if textInput != self.textInput {
      self.textInput = textInput
      self.showTextInput(textInput)
    }
    // And a drag that would leave the view: one integer compared per frame, the items posted
    // when a drag starts or ends.
    let export = self.content.dragExport
    if export.sequence != self.dragExportSequence, let handle = self.handle {
      self.dragExportSequence = export.sequence
      let items = export.items
      MainQueue.post { MainActor.assumeIsolated { WindowRegistry.view(for: handle)?.dragExport = items } }
    }

    // Nothing changed since the last frame, so there is nothing new to present: the layer keeps
    // showing the last drawable. A running animation keeps `needsRender` set every frame.
    //
    // The input's per-frame state (clicks, deltas, keys) is reset at the end of every frame,
    // drawn or not, or a click would still read as pressed on every frame after it.
    //
    // The redrawn-area tint (`showDamage`) fades over a few frames after the last change, so
    // those frames are presented even though nothing changed.
    let drawn = self.content.needsRender || graphics.needsDamageFrames
    if drawn {
      graphics.time = self.time
      Profiler.begin("render")
      draw(graphics) {
        let renderStart = profiler.start()
        self.content.render(graphics)
        profiler.add(.uiRender, since: renderStart)
        // The native views it drew move, the ones it did not are hidden. Here, not after
        // `draw`: a frame that settles for automation never runs this body.
        graphics.nativeViews.commit(handle: self.handle)
      }
      Profiler.end("render")
    }
    self.input.endFrame()
    self.automationRevision &+= 1
    if counted {
      Profiler.frameEnd(window: self.profilerWindow, drawn: drawn, waking: drawn && self.waking)
      #if MG_PROFILER
      // The `waking` flag is cleared below only while automation counts frames.
      if drawn, self.automationStats == nil { self.waking = false }
      #endif
    }
    if counted, let stats = self.automationStats {
      stats.add(since: frameStart, drawn: drawn, waking: drawn && self.waking)
      if drawn { self.waking = false }
    }
    return true
  }
}
