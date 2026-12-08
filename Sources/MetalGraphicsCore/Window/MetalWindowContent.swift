import MetalKit

/// A window's content view and the thread that draws it, for an AppKit host: install `view` as
/// an `NSWindow`'s content view and keep this while the window is open. `content` makes what the
/// window draws, on the window's thread: the retained UI's tree (`RetainedWindowContent` wraps
/// this for it), an immediate-mode frame.
@MainActor public final class MetalWindowContent {
  public let view: MetalWindowView
  public var handle: WindowHandle { self.view.handle }

  /// `restoring` is the window's scene storage from last time; `persist` hears it whenever it
  /// changes, on the window's thread.
  public init(
    sceneID: String, chrome: WindowChrome = .standard, restoring: String = "",
    persist: (@Sendable (String) -> Void)? = nil,
    content: @escaping @Sendable (WindowScene) -> any WindowContent
  ) {
    AppearanceObserver.startIfNeeded()
    let handle = WindowHandle(name: "Window \(sceneID)")
    let view = MetalWindowView(handle: handle, chrome: chrome)
    self.view = view
    WindowRegistry.add(handle, view: view)

    nonisolated(unsafe) let layer = view.metalLayer
    // On the window's thread; the cursor is the main thread's.
    let showPointerStyle: @Sendable (PointerStyle) -> Void = { [weak view] style in
      DispatchQueue.main.async { MainActor.assumeIsolated { view?.pointerStyle = style } }
    }
    // The input method's answers come from the view, on the main thread, from what this sends.
    let showTextInput: @Sendable (TextInputSnapshot) -> Void = { [weak view] snapshot in
      DispatchQueue.main.async { MainActor.assumeIsolated { view?.textInputChanged(snapshot) } }
    }
    handle.start(
      sceneID: sceneID, content: content, restoring: restoring, persist: persist, layer: layer,
      showPointerStyle: showPointerStyle, showTextInput: showTextInput
    )
    if chrome == .translucent {
      handle.post { $0.setBackground(.clear) }
    }
#if DEBUG
    HotReload.startIfNeeded()
#endif
  }

  isolated deinit {
    self.close()
  }

  public func close() {
    WindowRegistry.remove(self.handle)
    self.handle.close()
  }
}

extension WindowHandle {
  /// Makes the window's scene, its storage and its renderer, on its thread, and mounts the
  /// content `content` makes for it. `clock`, a fake one, from before the content is mounted:
  /// what it starts animates on it too.
  package func start(
    sceneID: String, content: @escaping @Sendable (WindowScene) -> any WindowContent,
    restoring: String, persist: (@Sendable (String) -> Void)?,
    layer: CAMetalLayer?, showPointerStyle: @escaping @Sendable (PointerStyle) -> Void,
    showTextInput: @escaping @Sendable (TextInputSnapshot) -> Void = { _ in },
    clock: (@Sendable () -> Double)? = nil
  ) {
    nonisolated(unsafe) let layer = layer
    self.start { [self] in
      let scene = WindowScene(sceneID: sceneID, storage: UISceneStorage(restoring: restoring, persist: persist), handle: self)
      let renderer = RootViewRenderer(
        scene: scene, layer: layer, content: content, showPointerStyle: showPointerStyle, showTextInput: showTextInput
      )
      if let clock {
        renderer.clock = clock
        renderer.content.clock = clock
      }
      return renderer
    }
  }
}
