import MetalKit

/// A retained window for an AppKit host: `MetalWindowContent` drawing the element tree `root`
/// builds, on the window's thread. Install `view` as an `NSWindow`'s content view and keep this
/// while the window is open; see `docs/Threading.md`.
@MainActor public final class RetainedWindowContent {
  private let window: MetalWindowContent
  public var view: MetalWindowView { self.window.view }
  public var handle: WindowHandle { self.window.handle }

  /// `root` builds the element tree on the window thread. Pass the previous scene storage
  /// through `restoring`; `persist` receives updated storage on that same thread.
  public init(
    sceneID: String, chrome: WindowChrome = .standard, restoring: String = "",
    persist: (@Sendable (String) -> Void)? = nil, root: @escaping @Sendable (WindowScene) -> UIElement
  ) {
    self.window = MetalWindowContent(
      sceneID: sceneID, chrome: chrome, restoring: restoring, persist: persist,
      content: { scene in RetainedContent(scene: scene, root: root) }
    )
  }

  public func close() {
    self.window.close()
  }
}

extension WindowHandle {
  /// Starts the window with the element tree `root` builds: see `start(sceneID:content:...)`.
  func start(
    sceneID: String, root: @escaping @Sendable (WindowScene) -> UIElement,
    restoring: String, persist: (@Sendable (String) -> Void)?,
    layer: CAMetalLayer?, showPointerStyle: @escaping @Sendable (PointerStyle) -> Void,
    showTextInput: @escaping @Sendable (TextInputSnapshot) -> Void = { _ in },
    clock: (@Sendable () -> Double)? = nil
  ) {
    self.start(
      sceneID: sceneID, content: { scene in RetainedContent(scene: scene, root: root) },
      restoring: restoring, persist: persist, layer: layer, showPointerStyle: showPointerStyle,
      showTextInput: showTextInput, clock: clock
    )
  }
}
