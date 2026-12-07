import Foundation

/// A window declaration shared by the app's host and its headless tests.
///
///     static let demos = RetainedScene("Demos", id: "main") { scene in Demos(scene: scene) }
///     // A test:       HeadlessApp(scenes: [AppScenes.demos]).launch()
public struct RetainedScene: Sendable {
  public enum Kind: Sendable {
    /// A request opens a new window.
    case group
    /// A request brings the existing window to the front or opens one.
    case single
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
  public let root: @Sendable (WindowScene) -> UIElement

  public init(
    _ title: String, id: String, kind: Kind = .group, defaultSize: CGSize = RetainedScene.standardSize,
    chrome: WindowChrome = .standard, root: @escaping @Sendable (WindowScene) -> UIElement
  ) {
    self.title = title
    self.id = id
    self.kind = kind
    self.defaultSize = defaultSize
    self.chrome = chrome
    self.root = root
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
}

/// One open window, passed into the root builder and available through `context.scene`.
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

/// Routes requests from retained controls to the app's window host.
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
}

/// How retained code reaches the main thread: the main queue in the app, `HeadlessApp`'s own
/// mailbox while one runs, so what a handler asks of the main thread is stepped with the rest.
enum MainQueue {
  nonisolated(unsafe) static var post: @Sendable (@escaping @Sendable () -> Void) -> Void = { work in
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
/// what it finds back to the window (`ThreadState.current.executor`, captured beforehand) or
/// write it to a `@Model`. In a `HeadlessApp` it runs with the app's next step.
public func performOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
  MainQueue.post {
    MainActor.assumeIsolated { work() }
  }
}
