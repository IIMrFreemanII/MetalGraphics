import MetalKit

/// Hosts a retained UI tree in an AppKit view and runs its renderer on a dedicated window thread.
/// Keep the host for as long as its view is displayed. Assign `view` to an `NSWindow`'s
/// `contentView`, or embed it in another view. Call `close()` when you discard the content.
///
///     let content = RetainedWindowContent(sceneID: "main") { _ in Text("Hello") }
///     window.contentView = content.view
@MainActor public final class RetainedWindowContent {
  public let view: RetainedLayerView
  public var handle: WindowHandle { self.view.handle }

  /// `root` builds the element tree on the window thread. Pass the previous scene storage
  /// through `restoring`; `persist` receives updated storage on that same thread.
  public init(
    sceneID: String, chrome: WindowChrome = .standard, restoring: String = "",
    persist: (@Sendable (String) -> Void)? = nil, root: @escaping @Sendable (WindowScene) -> UIElement
  ) {
    AppearanceObserver.startIfNeeded()
    let handle = WindowHandle(name: "Window \(sceneID)")
    let view = RetainedLayerView(handle: handle, chrome: chrome)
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
      sceneID: sceneID, root: root, restoring: restoring, persist: persist, layer: layer,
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

  /// Unregisters the window and asks its thread to unmount the tree and stop.
  /// It is safe to close a host more than once.
  public func close() {
    WindowRegistry.remove(self.handle)
    self.handle.close()
  }
}

extension WindowHandle {
  /// Makes the window's scene, its storage and its renderer, on its thread, and builds its tree:
  /// what every window does, with a view (`RetainedWindowContent`) or without (`HeadlessApp`).
  func start(
    sceneID: String, root: @escaping @Sendable (WindowScene) -> UIElement,
    restoring: String, persist: (@Sendable (String) -> Void)?,
    layer: CAMetalLayer?, showPointerStyle: @escaping @Sendable (PointerStyle) -> Void,
    showTextInput: @escaping @Sendable (TextInputSnapshot) -> Void = { _ in },
    clock: (@Sendable () -> Double)? = nil
  ) {
    nonisolated(unsafe) let layer = layer
    self.start { [self] in
      let scene = WindowScene(sceneID: sceneID, storage: UISceneStorage(restoring: restoring, persist: persist), handle: self)
      let renderer = RootViewRenderer(
        scene: scene, layer: layer, root: root, showPointerStyle: showPointerStyle, showTextInput: showTextInput
      )
      // A fake one, from before the tree is built: what it starts animates on it too.
      if let clock {
        renderer.clock = clock
        renderer.uiContext.clock = clock
      }
      return renderer
    }
  }
}
