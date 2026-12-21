import Foundation

/// A window declaration shared by the app's host and its headless tests: its title, id, size,
/// chrome, and the content each window opened from it draws.
///
///     static let demos = AppScene("Demos", id: "main") { scene in Demos(scene: scene) }
///     // A test:       HeadlessApp(scenes: [AppScenes.demos]).launch()
///
/// `AppScene` (the retained UI's name for it) takes a root element; an immediate-mode
/// window's takes a frame closure (`ImmediateScene`).
public struct AppScene: Sendable {
  public enum Kind: Sendable {
    /// A request opens a new window.
    case group
    /// A request brings the existing window to the front or opens one.
    case single
    /// The app's settings: one window, opened by the app menu's Settings… (⌘,), titled with the
    /// scene's title, not resizable unless `withResizable(true)` says so, closed with ⌘W. Never
    /// the window a launch opens, and never restored at the next launch, as the system's
    /// settings windows.
    case settings
  }

  /// A new window's size when nothing says otherwise.
  public static let standardSize = CGSize(width: 900, height: 600)

  public let title: String
  public let id: String
  public let kind: Kind
  /// Points.
  public let defaultSize: CGSize
  /// What the window's frame looks like: see `WindowChrome`.
  public let chrome: WindowChrome
  /// Makes what each window opened from this scene draws, on the window's thread.
  public let makeContent: @Sendable (WindowScene) -> any WindowContent
  /// The smallest content size a user can resize the window to (`NSWindow.contentMinSize`);
  /// nil for AppKit's. `withMinimumSize(_:)` sets it.
  public private(set) var minimumSize: CGSize?
  /// Whether the user can resize the window: true unless the scene is `.settings`.
  /// `withResizable(_:)` sets it.
  public private(set) var isResizable: Bool

  public init(
    _ title: String, id: String, kind: Kind = .group, defaultSize: CGSize = AppScene.standardSize,
    chrome: WindowChrome = .standard, content: @escaping @Sendable (WindowScene) -> any WindowContent
  ) {
    self.title = title
    self.id = id
    self.kind = kind
    self.defaultSize = defaultSize
    self.chrome = chrome
    self.makeContent = content
    self.isResizable = kind != .settings
  }

  /// The same scene with windows of `size`.
  public func withDefaultSize(_ size: CGSize) -> AppScene {
    var scene = AppScene(self.title, id: self.id, kind: self.kind, defaultSize: size, chrome: self.chrome, content: self.makeContent)
    scene.minimumSize = self.minimumSize
    scene.isResizable = self.isResizable
    return scene
  }

  /// The same scene with windows the user can't make smaller than `size` (content points).
  ///
  ///     RetainedScene("Studio", id: "main", defaultSize: CGSize(width: 1440, height: 900)) { _ in Studio() }
  ///       .withMinimumSize(CGSize(width: 1000, height: 640))
  public func withMinimumSize(_ size: CGSize?) -> AppScene {
    var scene = self
    scene.minimumSize = size
    return scene
  }

  /// The same scene with windows the user can, or can't, resize.
  public func withResizable(_ resizable: Bool) -> AppScene {
    var scene = self
    scene.isResizable = resizable
    return scene
  }

  /// `size`, made no smaller than `minimumSize`: what a user resizing a window of this scene
  /// gets.
  public func clamped(_ size: CGSize) -> CGSize {
    guard let minimum = self.minimumSize else { return size }
    return CGSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height))
  }
}

/// What a window's frame looks like.
public enum WindowChrome: Sendable {
  /// An opaque window, drawn on the theme's `windowBackground`, with the system's title bar.
  case standard
  /// A frosted window: the desktop shows through, blurred by the system, wherever the tree
  /// draws nothing or something translucent — the theme's sidebar, bars and dock gaps — under a
  /// transparent title bar. What text sits on stays opaque. A headless window draws it opaque,
  /// on `windowBackground`, so snapshots do not depend on the desktop.
  case translucent
  /// A see-through window that draws only what the tree draws: no blur, no title bar handling,
  /// nothing behind it. For an overlay over the desktop (a borderless, click-through panel the
  /// app makes, with `isOpaque = false` and a clear background). A headless window draws it on
  /// `windowBackground`, as it does a standard one.
  case transparent

  /// Whether the frames are drawn over whatever is behind the window (translucent, transparent).
  public var isSeeThrough: Bool { self != .standard }
}

/// One open window, passed to what builds its content and available through `context.scene`.
public final class WindowScene {
  /// The id of the scene declaration this window was opened from: "main", "shared".
  public let sceneID: String
  /// This window, among others opened from the same declaration.
  public let id = UUID()
  /// Values this window keeps for itself across hot reloads and relaunches.
  public let storage: UISceneStorage
  /// What the main thread holds of this window: how the tree tells it which window it is in.
  /// Nil in a tree hosted without one, such as a test harness.
  public let handle: WindowHandle?

  public init(sceneID: String, storage: UISceneStorage = UISceneStorage(), handle: WindowHandle? = nil) {
    self.sceneID = sceneID
    self.storage = storage
    self.handle = handle
  }
}

/// Routes requests from the windows' content to the app's window host.
@MainActor public enum Windows {
  private static var opener: (@MainActor (String) -> Void)?

  /// Installs the app-wide handler for scene IDs requested by `openWindow(id:)`.
  /// An AppKit app can create or activate its own windows here. Returns the previous handler
  /// so a temporary host, such as `HeadlessApp`, can restore it.
  @discardableResult
  public static func setOpener(_ opener: (@MainActor (String) -> Void)?) -> (@MainActor (String) -> Void)? {
    defer { self.opener = opener }
    return self.opener
  }

  /// Asks the installed window host to open the scene with this ID.
  public static func open(id: String) {
    guard let opener else {
#if DEBUG
      print("Windows.open(id: \"\(id)\"): no window has appeared yet to open it from")
#endif
      return
    }
    opener(id)
  }

  // MARK: Titles

  /// The titles the app set (`setTitle(_:edited:for:)`), by scene id: what each window opened
  /// from the scene shows, now and later. A host (`HeadlessApp`) swaps them for its life.
  package static var titles: [String: WindowTitle] = [:]
  private static var titleHandler: (@MainActor (String, WindowTitle) -> Void)?

  /// Sets the title and the edited state (the dot in the close button, "Edited" in the Window
  /// menu) of every open window of the scene `sceneID`, and of the windows opened from it later,
  /// until the next call. From any thread: off the main thread, it is applied once the main
  /// thread gets to it (`MainQueue`); on it, at once.
  ///
  ///     Windows.setTitle(workflow.name, edited: workflow.isDirty, for: "main")
  nonisolated public static func setTitle(_ title: String, edited: Bool = false, for sceneID: String) {
    let value = WindowTitle(title: title, edited: edited)
    if Thread.isMainThread {
      MainActor.assumeIsolated { self.apply(value, for: sceneID) }
    } else {
      MainQueue.post { MainActor.assumeIsolated { self.apply(value, for: sceneID) } }
    }
  }

  /// What `setTitle(_:edited:for:)` last set for the scene, or nil: its windows show the
  /// scene's own title.
  public static func title(for sceneID: String) -> WindowTitle? { self.titles[sceneID] }

  private static func apply(_ value: WindowTitle, for sceneID: String) {
    self.titles[sceneID] = value
    self.titleHandler?(sceneID, value)
  }

  /// Installs what applies a title to a scene's open windows (the app's window host). Returns
  /// the previous handler so a temporary host can restore it.
  @discardableResult
  package static func setTitleHandler(
    _ handler: (@MainActor (String, WindowTitle) -> Void)?
  ) -> (@MainActor (String, WindowTitle) -> Void)? {
    defer { self.titleHandler = handler }
    return self.titleHandler
  }
}

/// A window's title and whether it shows unsaved changes: what `Windows.setTitle(_:edited:for:)`
/// sets.
public struct WindowTitle: Equatable, Sendable {
  public var title: String
  /// The document has unsaved changes: AppKit's `isDocumentEdited`.
  public var edited: Bool

  public init(title: String, edited: Bool = false) {
    self.title = title
    self.edited = edited
  }
}

/// How retained code reaches the main thread: the main queue in the app, `HeadlessApp`'s own
/// mailbox while one runs, so what a handler asks of the main thread is stepped with the rest.
package enum MainQueue {
  nonisolated(unsafe) static package var post: @Sendable (@escaping @Sendable () -> Void) -> Void = { work in
    DispatchQueue.main.async(execute: work)
  }
}

/// Opens a window of the scene declared with `id`, from any retained handler:
///
///     Button("Inspector") { openWindow(id: "inspector") }
///
/// Windows are opened on the main thread, and each window's handlers run on its own: the
/// window opens once the main thread gets to it, after the handler returns.
public func openWindow(id: String) {
  MainQueue.post {
    MainActor.assumeIsolated { Windows.open(id: id) }
  }
}

/// Runs `work` on the main thread, from any retained handler: AppKit panels (`NSOpenPanel`),
/// anything that must not run on a window's thread. It runs after the handler returns; post
/// what it finds back to the window (`CoreThreadState.current.executor`, captured beforehand) or
/// write it to a `@Model`. In a `HeadlessApp` it runs with the app's next step.
public func performOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
  MainQueue.post {
    MainActor.assumeIsolated { work() }
  }
}
