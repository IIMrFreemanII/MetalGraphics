import MetalKit
import Synchronization

/// The retained UI as a window's content: the element tree `root` builds, under a `Frame` the
/// size of the window, run by a `UIContext`. What `RetainedScene` and `RetainedWindowContent`
/// put in a window.
public final class RetainedContent: WindowContent {
  public let scene: WindowScene
  /// The tree's root, the size of the window.
  public let root = Frame(float2())
  public let context = UIContext()
  private let makeRoot: @Sendable (WindowScene) -> UIElement
  /// Swaps the window's theme when the appearance changes.
  private var themeSubscriber: ThemeSubscriber?

  public init(scene: WindowScene, root: @escaping @Sendable (WindowScene) -> UIElement) {
    self.scene = scene
    self.makeRoot = root
  }

  public func mount(in renderer: RootViewRenderer, handle: WindowHandle) {
    Self.installHostHooks()
    self.context.scene = self.scene
    self.context.setTheme(ThemeStore.shared.theme)
    self.context.onTitleBarDragRegions = { [weak handle] regions in handle?.setTitleBarDragRegions(regions) }
    self.themeSubscriber = ThemeSubscriber(context: self.context)
    self.root.mounted = true
    self.scene.storage.holdsChanges = true
    self.root.setChild(self.makeRoot(self.scene), self.context)
    self.scene.storage.holdsChanges = false
  }

  public func unmount() {
    self.root.handleUnmount(self.context)
    self.themeSubscriber?.stop()
    self.themeSubscriber = nil
  }

  /// Replaces the tree with a new one from `root`, which reads the scene's storage afresh.
  public func rebuild() {
    self.root.setChild(self.makeRoot(self.scene), self.context)
  }

  public func resize(to size: float2) {
    self.context.resizeHitGrid(for: size)
  }

  public func setTitleBar(_ insets: TitleBarInsets) {
    self.context.setTitleBar(insets)
  }

  public func update(size: float2, input: Input, graphics: Graphics2D) {
    self.context.update(root: self.root, size: size, input: input, graphics: graphics)
  }

  public var needsRender: Bool { self.context.needsRender }

  public func render(_ graphics: Graphics2D) {
    self.context.render(root: self.root, graphics)
  }

  public func invalidateRender() {
    self.context.invalidate(.render)
  }

  public var isIdle: Bool { self.context.isIdle }
  public var nextWakeTime: Double? { self.context.nextWakeTime }
  public var clock: () -> Double {
    get { self.context.clock }
    set { self.context.clock = newValue }
  }
  public var pointerStyle: PointerStyle { self.context.pointerStyle }
  public var dragExport: DragExportState { self.context.dragExport }
  public func textInputSnapshot() -> TextInputSnapshot { self.context.textInputSnapshot() }

  /// The mounted element tree, for the profiler's tree view.
  public func profilerTree() -> [ProfilerChunk.TreeNode] {
    self.context.profilerTreeNodes(root: self.root)
  }

  private static let hooksInstalled = Atomic<Bool>(false)

  /// What the window host asks of the retained UI, installed with its first window: dock windows
  /// follow a drag from another window's press, and dock panels save last as the app quits.
  private static func installHostHooks() {
    guard !hooksInstalled.exchange(true, ordering: .relaxed) else { return }
    let install: @MainActor @Sendable () -> Void = {
      MetalWindowView.dockDrag = (dragged: { DockWindows.dragged() }, released: { DockWindows.released() })
      WindowRegistry.addTerminationHook("dock") { DockSpace.saveAllNow() }
    }
    if Thread.isMainThread {
      MainActor.assumeIsolated { install() }
    } else {
      DispatchQueue.main.async { MainActor.assumeIsolated { install() } }
    }
  }
}

extension RootViewRenderer {
  /// The window's retained content. Only for a window that shows the retained UI.
  public var retainedContent: RetainedContent {
    unsafeDowncast(self.content, to: RetainedContent.self)
  }

  /// The window's `UIContext`. Only for a window that shows the retained UI.
  public var uiContext: UIContext { self.retainedContent.context }

  /// The window's root element, the size of the window. Only for a window that shows the
  /// retained UI.
  public var root: Frame { self.retainedContent.root }

  /// A renderer for the element tree `root` builds.
  public convenience init(
    scene: WindowScene, layer: CAMetalLayer?,
    root: @escaping @Sendable (WindowScene) -> UIElement,
    showPointerStyle: @escaping @Sendable (PointerStyle) -> Void,
    showTextInput: @escaping @Sendable (TextInputSnapshot) -> Void = { _ in }
  ) {
    self.init(
      scene: scene, layer: layer, content: { scene in RetainedContent(scene: scene, root: root) },
      showPointerStyle: showPointerStyle, showTextInput: showTextInput
    )
  }
}

/// The retained UI's names for the window host's types.
public typealias RetainedScene = AppScene
public typealias RetainedApplication = MetalApplication
public typealias RetainedLayerView = MetalWindowView

extension AppScene {
  /// A scene whose windows show the element tree `root` builds.
  public init(
    _ title: String, id: String, kind: Kind = .group, defaultSize: CGSize = AppScene.standardSize,
    chrome: WindowChrome = .standard, root: @escaping @Sendable (WindowScene) -> UIElement
  ) {
    self.init(
      title, id: id, kind: kind, defaultSize: defaultSize, chrome: chrome,
      content: { scene in RetainedContent(scene: scene, root: root) }
    )
  }
}

extension RetainedContent : PresentedWindowReceiver {
  /// A presentation's window tells its tree what happened to it.
  public func presentedWindowEvent(_ event: PresentedWindowEvent) {
    (self.root.child as? WindowPresentation)?.windowEvent(event)
  }
}
