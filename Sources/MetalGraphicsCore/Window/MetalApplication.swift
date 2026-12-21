import AppKit
import os

/// How a run starts: whether it opens windows and whether it is a regular app.
///
///     RetainedApplication.run(scenes: scenes, launch: isHeadless ? .headless : .standard) { … } menus: { bar in … }
public struct AppLaunch: Sendable, Equatable {
  /// Restores the windows the last run left open (when the user keeps windows on quitting), or
  /// opens the first group scene (else the first scene that is not `.settings`).
  public var opensWindows: Bool
  /// An accessory app: no Dock icon, no menu bar, and it never takes the focus from the user's
  /// frontmost app.
  public var isAccessory: Bool

  public init(opensWindows: Bool = true, isAccessory: Bool = false) {
    self.opensWindows = opensWindows
    self.isAccessory = isAccessory
  }

  /// Windows restored or opened; a regular app that comes to the front.
  public static let standard = AppLaunch()
  /// No window at launch (one opens later, or when the Dock icon is clicked); a regular app.
  public static let none = AppLaunch(opensWindows: false)
  /// No window, no Dock icon, no menu bar, never the focus: a run driven by something else.
  public static let headless = AppLaunch(opensWindows: false, isAccessory: true)
  /// Windows, but as an accessory that never takes the focus: the benchmarks' quiet runs.
  public static let background = AppLaunch(isAccessory: true)
}

/// Owns the scene windows of an AppKit app: the library's executables and apps built on it
/// (`RetainedApplication.run(scenes:setup:menus:)`). Each window keeps its own renderer and scene
/// storage, including windows opened from the same group declaration.
@MainActor
public final class MetalApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private struct SavedWindow: Codable {
    let sceneID: String
    let frame: String
    let storage: String
    let minimized: Bool
  }

  private struct HostedWindow {
    let sceneID: String
    let window: NSWindow
    let content: MetalWindowContent
    // A retained handler writes on the renderer thread. Quitting snapshots the value on main.
    let storage: OSAllocatedUnfairLock<String>

    @MainActor var saved: SavedWindow {
      SavedWindow(sceneID: sceneID, frame: window.frameDescriptor,
                  storage: storage.withLock { $0 }, minimized: window.isMiniaturized)
    }
  }

  private let scenes: [AppScene]
  private let defaults: UserDefaults
  private let shouldClose: @MainActor (String) -> Bool
  private let shouldQuit: @MainActor () -> Bool
  private let launch: AppLaunch
  private let terminatesAfterLastWindowClosed: Bool
  private let hooks: Hooks
  private let sessionKey = "MetalGraphics.SceneWindows"
  /// Least recently active first, so restoring in this order brings the last key window forward.
  private var hosted: [HostedWindow] = []
  /// The running app's, for automation to save its windows with `state save`.
  package private(set) static weak var current: MetalApplication?
  /// Launches as an accessory app that never activates itself: no Dock icon, no menu bar, and
  /// the user's frontmost app keeps the focus. For the benchmarks' quiet runs (`Benchmarks/`).
  package nonisolated(unsafe) static var launchesInBackground = false

  /// What the app runs at each step of its life, besides `setup`.
  package struct Hooks {
    var willFinishLaunching: (@MainActor () -> Void)?
    var didFinishLaunching: (@MainActor () -> Void)?
    var willTerminate: (@MainActor () -> Void)?
    var openURLs: (@MainActor ([URL]) -> Void)?

    package init(
      willFinishLaunching: (@MainActor () -> Void)? = nil, didFinishLaunching: (@MainActor () -> Void)? = nil,
      willTerminate: (@MainActor () -> Void)? = nil, openURLs: (@MainActor ([URL]) -> Void)? = nil
    ) {
      self.willFinishLaunching = willFinishLaunching
      self.didFinishLaunching = didFinishLaunching
      self.willTerminate = willTerminate
      self.openURLs = openURLs
    }
  }

  package init(scenes: [AppScene], defaults: UserDefaults = .standard,
       launch: AppLaunch = .standard, terminatesAfterLastWindowClosed: Bool = true,
       shouldClose: @escaping @MainActor (String) -> Bool = { _ in true },
       shouldQuit: @escaping @MainActor () -> Bool = { true },
       hooks: Hooks = Hooks()) {
    self.scenes = scenes
    self.defaults = defaults
    self.shouldClose = shouldClose
    self.shouldQuit = shouldQuit
    self.launch = launch
    self.terminatesAfterLastWindowClosed = terminatesAfterLastWindowClosed
    self.hooks = hooks
    super.init()
  }

  /// Runs the app and never returns. In order:
  ///
  /// 1. the activation policy (`launch.isAccessory`: accessory, else regular);
  /// 2. `setup`, before anything else of the app's: models, automation, the agent link;
  /// 3. the menu bar: the standard one, then `menus` fills it (`AppMenuBar`);
  /// 4. `willFinishLaunching` (`applicationWillFinishLaunching`), before any window;
  /// 5. the windows (`launch.opensWindows`: restored, or the first scene's), and the app comes
  ///    to the front unless it is an accessory;
  /// 6. `didFinishLaunching`, with the windows open;
  /// 7. `openURLs`, for files and URLs the system asks the app to open (Finder, `open`), when
  ///    given: AppKit then also hands it files named on the command line;
  /// 8. on quitting: `shouldQuit` (unless no window is open), the windows saved, then
  ///    `willTerminate` (`applicationWillTerminate`).
  ///
  /// `terminatesAfterLastWindowClosed`: whether closing the last window quits (true by
  /// default; a `.headless` run that may open a window and close it again passes false, so it
  /// keeps running until it exits itself). docs/AppShell.md.
  /// `shouldClose(sceneID)` may keep a window open (unsaved changes).
  public static func run(
    scenes: [AppScene],
    launch: AppLaunch = .standard,
    terminatesAfterLastWindowClosed: Bool = true,
    shouldClose: @escaping @MainActor (String) -> Bool = { _ in true },
    shouldQuit: @escaping @MainActor () -> Bool = { true },
    willFinishLaunching: (@MainActor () -> Void)? = nil,
    didFinishLaunching: (@MainActor () -> Void)? = nil,
    willTerminate: (@MainActor () -> Void)? = nil,
    openURLs: (@MainActor ([URL]) -> Void)? = nil,
    setup: @MainActor () -> Void,
    menus: @MainActor (AppMenuBar) -> Void
  ) {
    ProfilerSetup.install()
    let app = NSApplication.shared
    var launch = launch
    if Self.launchesInBackground { launch.isAccessory = true }
    app.setActivationPolicy(launch.isAccessory ? .accessory : .regular)
    let hooks = Hooks(
      willFinishLaunching: willFinishLaunching, didFinishLaunching: didFinishLaunching,
      willTerminate: willTerminate, openURLs: openURLs)
    let delegate = MetalApplication(
      scenes: scenes, defaults: UIStorage.defaults, launch: launch,
      terminatesAfterLastWindowClosed: terminatesAfterLastWindowClosed,
      shouldClose: shouldClose, shouldQuit: shouldQuit, hooks: hooks)
    app.delegate = delegate
    current = delegate
    setup()
    delegate.installHandlers()
    AppMenus.install(scenes: scenes, customize: menus)
    withExtendedLifetime(delegate) { app.run() }
  }

  /// The earlier form: `menus` adds the app's items to the main menu (its menus land between
  /// Edit and View) and the File menu (before Close Window). The same as `run(scenes:…menus:)`
  /// with an `AppMenuBar`, which also hands over Edit, View, Window and Help.
  public static func run(
    scenes: [AppScene],
    shouldClose: @escaping @MainActor (String) -> Bool = { _ in true },
    shouldQuit: @escaping @MainActor () -> Bool = { true },
    setup: @MainActor () -> Void,
    menus: @MainActor (NSMenu, NSMenu) -> Void
  ) {
    self.run(scenes: scenes, shouldClose: shouldClose, shouldQuit: shouldQuit, setup: setup) { (bar: AppMenuBar) in
      bar.customize(legacy: menus)
    }
  }

  /// Routes `openWindow(id:)` and `Windows.setTitle` to this app's windows.
  package func installHandlers() {
    Windows.setOpener { [weak self] id in self?.open(id: id) }
    Windows.setTitleHandler { [weak self] sceneID, title in self?.apply(title, toScene: sceneID) }
  }

  public func applicationWillFinishLaunching(_ notification: Notification) {
    self.hooks.willFinishLaunching?()
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    if self.launch.opensWindows { self.restoreWindows() }
    if !self.launch.isAccessory { NSApplication.shared.activate() }
    self.hooks.didFinishLaunching?()
  }

  public func applicationWillTerminate(_ notification: Notification) {
    self.hooks.willTerminate?()
  }

  /// Only with `openURLs`: AppKit sends files on the command line to a delegate that has it.
  public func application(_ application: NSApplication, open urls: [URL]) {
    self.hooks.openURLs?(urls)
  }

  override public func responds(to selector: Selector!) -> Bool {
    if selector == NSSelectorFromString("application:openURLs:") { return self.hooks.openURLs != nil }
    return super.responds(to: selector)
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    self.terminatesAfterLastWindowClosed
  }

  private var initialScene: AppScene? {
    self.scenes.first(where: { $0.kind == .group }) ?? self.scenes.first(where: { $0.kind != .settings })
  }

  package func restoreWindows() {
    if self.keepsWindows, let data = self.defaults.data(forKey: self.sessionKey),
       let records = try? PropertyListDecoder().decode([SavedWindow].self, from: data) {
      for record in records {
        if let scene = self.scenes.first(where: { $0.id == record.sceneID }), scene.kind != .settings {
          self.open(scene, restoring: record)
        }
      }
    }
    if self.hosted.isEmpty, let scene = self.initialScene { self.open(scene, restoring: nil) }
  }

  /// A requested group's ID creates a fresh window. A single scene brings its window forward.
  @discardableResult
  package func open(id: String) -> NSWindow? {
    guard let scene = self.scenes.first(where: { $0.id == id }) else { return nil }
    return self.open(scene, restoring: nil)
  }

  @discardableResult
  private func open(_ scene: AppScene, restoring saved: SavedWindow?) -> NSWindow {
    if scene.kind != .group, let existing = self.hosted.first(where: { $0.sceneID == scene.id }) {
      self.show(existing.window)
      return existing.window
    }

    var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
    if scene.isResizable { style.insert(.resizable) }
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: scene.clamped(scene.defaultSize)),
      styleMask: style, backing: .buffered, defer: false
    )
    let title = Windows.title(for: scene.id)
    window.title = title?.title ?? scene.title
    window.isDocumentEdited = title?.edited ?? false
    if let minimum = scene.minimumSize { window.contentMinSize = minimum }
    window.isReleasedWhenClosed = false
    window.isRestorable = false // Scene windows are restored from our archive, one entry per instance.
    window.tabbingMode = .disallowed
    let storage = OSAllocatedUnfairLock(initialState: saved?.storage ?? "")
    let content = MetalWindowContent(
      sceneID: scene.id, chrome: scene.chrome, restoring: saved?.storage ?? "",
      persist: { encoded in storage.withLock { $0 = encoded } }, content: scene.makeContent
    )
    window.contentView = content.view
    if let saved {
      window.setFrame(from: saved.frame)
      let content = window.contentRect(forFrameRect: window.frame).size
      if scene.clamped(content) != content { window.setContentSize(scene.clamped(content)) }
    } else if scene.kind != .settings, let previous = self.hosted.last?.window {
      window.cascadeTopLeft(from: NSPoint(x: previous.frame.minX + 22, y: previous.frame.maxY - 22))
    } else {
      window.center()
    }

    self.hosted.append(HostedWindow(sceneID: scene.id, window: window, content: content, storage: storage))
    window.delegate = self
    self.show(window)
    if saved?.minimized == true { window.miniaturize(nil) }
    return window
  }

  private func show(_ window: NSWindow) {
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }

  /// Gives every open window of the scene `sceneID` the title the app set.
  package func apply(_ title: WindowTitle, toScene sceneID: String) {
    for entry in self.hosted where entry.sceneID == sceneID {
      entry.window.title = title.title
      entry.window.isDocumentEdited = title.edited
    }
  }

  /// The open windows of a scene, least recently active first.
  package func windows(ofScene sceneID: String) -> [NSWindow] {
    self.hosted.filter { $0.sceneID == sceneID }.map(\.window)
  }

  public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if flag { return true }
    if let existing = self.hosted.last {
      self.show(existing.window)
    } else if let scene = self.initialScene {
      self.open(scene, restoring: nil)
    }
    return false
  }

  public func windowDidBecomeKey(_ notification: Notification) {
    guard let window = notification.object as? NSWindow,
          let index = self.hosted.firstIndex(where: { $0.window === window }) else { return }
    let entry = self.hosted.remove(at: index)
    self.hosted.append(entry)
  }

  public func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let entry = self.hosted.first(where: { $0.window === sender }) else { return true }
    return self.shouldClose(entry.sceneID)
  }

  public func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow,
          let index = self.hosted.firstIndex(where: { $0.window === window }) else { return }
    self.hosted.remove(at: index).content.close()
  }

  /// macOS stores the inverse of “Close windows when quitting an application” under this key.
  private var keepsWindows: Bool {
    self.defaults.bool(forKey: "NSQuitAlwaysKeepsWindows")
  }

  package func saveWindows() {
    guard self.keepsWindows else {
      self.defaults.removeObject(forKey: self.sessionKey)
      return
    }
    // A settings window is not part of the session, as the system's are not.
    let settings = Set(self.scenes.filter { $0.kind == .settings }.map(\.id))
    if let data = try? PropertyListEncoder().encode(self.hosted.filter { !settings.contains($0.sceneID) }.map(\.saved)) {
      self.defaults.set(data, forKey: self.sessionKey)
    }
  }

  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // Closing the final window has already run its close check.
    guard self.hosted.isEmpty || self.shouldQuit() else { return .terminateCancel }
    // Capture the windows while they are still open, before AppKit starts tearing them down.
    self.saveWindows()
    return .terminateNow
  }
}
