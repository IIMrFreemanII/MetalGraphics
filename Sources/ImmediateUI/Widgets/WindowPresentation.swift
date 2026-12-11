import MetalGraphicsCore
import QuartzCore
import simd

/// A presentation of an immediate window shown in a window of its own: a popover past the
/// window's edge, a sheet, an alert, a floating panel. Its window runs on the presenter's thread
/// (`WindowHandle(childOf:)`) with an `ImmediateContent` of its own, whose frame is the content
/// closure given when it opened. The two wake each other through the thread: the presenter's
/// frames invalidate the child when something changed, the child's input invalidates the
/// presenter. A window event (its close button, a click outside, losing the keyboard) or Escape
/// asks the presenter to dismiss: `onDismiss` runs in its next frame.
extension ImmediateContext {
  /// Shows `content` in a window of its own while `isPresented`, as the retained
  /// `.presentationWindow(_:)` does: `kind` picks the window (a `.popover` points from the widget
  /// recorded just before, and may leave the window's bounds; the others float over it, an
  /// `.attached` style makes a sheet); all but a popover block this window's input while shown.
  /// `content` is evaluated only when the window opens (an autoclosure, so a frame that does not
  /// open one makes no closure) and then runs every frame of that window; read app state through
  /// references (a model), as a retained presentation's closure does. Outside a
  /// window (a test harness), it shows in this window instead, as a sheet or popover overlay.
  ///
  ///     ui.presentInWindow("Inspector", kind: .sheet, isPresented: model.showInspector,
  ///                        onDismiss: { model.showInspector = false }, content: { ui in inspector(ui, model) })
  public func presentInWindow(
    _ label: ImText, kind: PresentationKind, isPresented: Bool, style: PresentationWindowStyle = .floating,
    title: @autoclosure () -> String = "", onDismiss: () -> Void, content: @autoclosure () -> @Sendable (ImmediateContext) -> Void
  ) {
    let id = self.id(label)
    self.flushMemoBatch()
    let anchor = self.nodes.count - 1
    guard let link = self.presenter else {
      // No window to open one from: show it here.
      if kind == .popover {
        self.popover(label, isPresented: isPresented, onDismiss: onDismiss) { content()(self) }
      } else {
        self.sheet(label, isPresented: isPresented, onDismiss: onDismiss) { content()(self) }
      }
      return
    }
    let open = self.windows.firstIndex { $0.id == id }
    guard isPresented else {
      if let open {
        self.windows[open].close()
        self.windows.remove(at: open)
      }
      return
    }
    if let open {
      let window = self.windows[open]
      window.lastFrame = self.frame
      if window.dismissRequested {
        window.dismissRequested = false
        onDismiss()
        self.wantsFrame = true
      }
      window.anchorNode = Int32(anchor)
      return
    }
    let window = PresentedImmediateWindow(
      id: id, kind: kind, style: style, title: title(), parent: link, body: content(), presenter: self
    )
    window.anchorNode = Int32(anchor)
    window.lastFrame = self.frame
    self.windows.append(window)
    // Opened once this frame is laid out, so a popover knows where its anchor is.
    window.pendingOpen = true
    self.wantsFrame = true
  }

  /// After layout: opens the windows asked for this frame and moves popovers whose anchor moved.
  func flushWindows() {
    guard !self.windows.isEmpty else { return }
    // A presentation not recorded this frame is gone, as a removed retained presentation is.
    var k = 0
    while k < self.windows.count {
      if self.windows[k].lastFrame != self.frame {
        self.windows[k].close()
        self.windows.remove(at: k)
      } else {
        k += 1
      }
    }
    // A frame that ran may have changed what the windows show (state they share with this one:
    // drawn here or not, from a click, a command or a timer): wake them, so each frame of the
    // child that follows shows it. Not for a frame that only moved the pointer and drew nothing
    // new, which is most of the frames of a window nobody else reads. A frame never runs idle.
    let input = self.input
    let pointerOnly = input.mouseDelta != .zero && !input.leftMouseDown && !input.leftMouseUp && !input.leftMousePressed
      && !input.rightMouseDown && !input.rightMouseUp && input.scrollDelta == .zero && input.keyPresses.isEmpty
      && input.textInputs.isEmpty && input.keysDown.isEmpty
    let changed = self.needsRender || !pointerOnly
    for window in self.windows {
      if changed, window.isOpen { window.child.invalidateRender() }
      let a = Int(window.anchorNode)
      var anchor: ClipRect?
      if window.kind == .popover, a >= 0, a < self.nodes.count {
        let r = self.nodes.rect[a]
        anchor = ClipRect(position: float2(r.x, r.y) + self.origin, size: float2(r.z, r.w))
      }
      if window.pendingOpen {
        window.pendingOpen = false
        window.open(anchor: anchor)
      } else if let anchor {
        window.move(anchor: anchor)
      }
    }
  }

  /// Whether a modal window presented from here is open: this window takes no input meanwhile.
  var isBlockedByWindow: Bool { self.windows.contains { $0.blocksPresenter && $0.isOpen } }
}

/// What a context needs of its window to open others from it.
struct PresenterLink {
  unowned let content: ImmediateContent
  let handle: WindowHandle
  let storage: UISceneStorage
}

/// One open presentation window: its handle, its content, what it asked of the presenter.
final class PresentedImmediateWindow {
  let id: UInt64
  let kind: PresentationKind
  let style: PresentationWindowStyle
  let title: String
  let parent: PresenterLink
  let child: PresentedImmediateContent
  let blocksPresenter: Bool
  var handle: WindowHandle?
  var anchorNode: Int32 = -1
  var pendingOpen = false
  var dismissRequested = false
  /// The presenter's frame that last recorded it.
  var lastFrame: UInt32 = 0
  private var lastAnchor: ClipRect?
  private var lastSize: float2?

  var isOpen: Bool { self.handle != nil }

  init(
    id: UInt64, kind: PresentationKind, style: PresentationWindowStyle, title: String, parent: PresenterLink,
    body: @escaping @Sendable (ImmediateContext) -> Void, presenter: ImmediateContext
  ) {
    self.id = id
    self.kind = kind
    self.style = style
    self.title = title
    self.parent = parent
    self.blocksPresenter = kind != .popover && style.blocksPresenter
    self.child = PresentedImmediateContent(body: body)
    self.child.window = self
  }

  func open(anchor: ClipRect?) {
    let handle = WindowHandle(childOf: self.parent.handle, name: "Presentation")
    self.handle = handle
    self.lastAnchor = anchor
    nonisolated(unsafe) let child = self.child
    nonisolated(unsafe) let storage = self.parent.storage
    child.clock = self.parent.content.clock
    handle.start {
      let scene = WindowScene(sceneID: "presentation", storage: storage, handle: handle)
      return RootViewRenderer(
        scene: scene, layer: nil, content: { _ in child },
        showPointerStyle: { style in
          MainQueue.post { MainActor.assumeIsolated { PresentedWindows.host.showPointerStyle(handle, style) } }
        },
        showTextInput: { snapshot in
          MainQueue.post { MainActor.assumeIsolated { PresentedWindows.host.showTextInput(handle, snapshot) } }
        }
      )
    }
    let ideal = self.child.idealSize ?? Self.defaultSize(self.kind)
    self.lastSize = ideal
    let request = PresentedWindowRequest(
      handle: handle, parent: self.parent.handle, kind: self.kind, style: self.style, idealSize: ideal,
      anchor: anchor, background: Self.background(self.kind), title: self.title,
      cornerRadius: Theme.current.radii.lg
    )
    MainQueue.post { MainActor.assumeIsolated { PresentedWindows.host.open(request) } }
  }

  func move(anchor: ClipRect) {
    guard self.kind == .popover, anchor != self.lastAnchor, let handle = self.handle else { return }
    self.lastAnchor = anchor
    MainQueue.post { MainActor.assumeIsolated { PresentedWindows.host.move(handle, anchor: anchor) } }
  }

  /// The child's content changed size: a fitted window follows.
  func resize(to ideal: float2) {
    guard self.kind != .fullScreenCover, !(self.kind == .sheet && self.style.isResizable) else { return }
    guard ideal != self.lastSize, let handle = self.handle else { return }
    self.lastSize = ideal
    MainQueue.post { MainActor.assumeIsolated { PresentedWindows.host.resize(handle, to: ideal) } }
  }

  func close() {
    guard let handle = self.handle else { return }
    self.handle = nil
    MainQueue.post { MainActor.assumeIsolated { PresentedWindows.host.close(handle) } }
    handle.close()
  }

  /// The child asks to go: the presenter's next frame calls `onDismiss`.
  func requestDismiss() {
    self.dismissRequested = true
    self.parent.content.invalidateRender()
  }

  static func defaultSize(_ kind: PresentationKind) -> float2 {
    switch kind {
    case .popover: float2(240, 160)
    case .alert: float2(260, 140)
    case .confirmationDialog: float2(280, 160)
    default: float2(420, 300)
    }
  }

  /// What the window shows before its first frame: a popover's glass shows through.
  static func background(_ kind: PresentationKind) -> float4 {
    Theme.current.resolve(kind == .popover ? .clear : .windowBackground)
  }
}

/// The content of a presentation's window: an `ImmediateContent` running the presentation's
/// closure, which reports its window's events and Escape to the presenter and wakes it on input.
final class PresentedImmediateContent: WindowContent, PresentedWindowReceiver {
  weak var window: PresentedImmediateWindow?
  let inner: ImmediateContent

  init(body: @escaping @Sendable (ImmediateContext) -> Void) {
    self.inner = ImmediateContent(mode: .onDemand, frame: body)
  }

  var clock: () -> Double {
    get { self.inner.clock }
    set { self.inner.clock = newValue }
  }

  /// The size its content asks for, from its last frame: the root's first child's.
  var idealSize: float2? {
    let nodes = self.inner.context.nodes
    guard nodes.count > 1 else { return nil }
    let s = nodes.size[1]
    return s.x > 0 && s.y > 0 ? s : nil
  }

  func mount(in renderer: RootViewRenderer, handle: WindowHandle) { self.inner.mount(in: renderer, handle: handle) }
  func unmount() { self.inner.unmount() }
  func rebuild() { self.inner.rebuild() }
  func resize(to size: float2) { self.inner.resize(to: size) }
  func setTitleBar(_ insets: TitleBarInsets) { self.inner.setTitleBar(insets) }

  func update(size: float2, input: Input, graphics: Graphics2D) {
    let hadInput = !input.keyPresses.isEmpty || input.leftMouseUp || input.leftMouseDown || input.rightMouseUp
    self.inner.update(size: size, input: input, graphics: graphics)
    if self.inner.context.takeKey(.escape) { self.window?.requestDismiss() }
    if hadInput { self.window?.parent.content.invalidateRender() }
    if let ideal = self.idealSize { self.window?.resize(to: ideal) }
  }

  var needsRender: Bool { self.inner.needsRender }
  func render(_ graphics: Graphics2D) { self.inner.render(graphics) }
  func invalidateRender() { self.inner.invalidateRender() }
  var isIdle: Bool { self.inner.isIdle }
  var nextWakeTime: Double? { self.inner.nextWakeTime }
  var pointerStyle: PointerStyle { self.inner.pointerStyle }
  func textInputSnapshot() -> TextInputSnapshot { self.inner.textInputSnapshot() }

  func presentedWindowEvent(_ event: PresentedWindowEvent) {
    switch event {
    case .clickedOutside where self.window?.kind == .alert || self.window?.kind == .confirmationDialog:
      // An alert stays until answered.
      return
    case .clickedOutside where self.window?.kind == .fullScreenCover:
      return
    default:
      self.window?.requestDismiss()
    }
  }
}

extension PresentedImmediateContent: AutomationItemSource {
  func automationItems() -> [AutomationItem] { self.inner.automationItems() }
}
