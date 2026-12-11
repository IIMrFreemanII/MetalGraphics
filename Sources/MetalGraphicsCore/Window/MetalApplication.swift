import AppKit
import os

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
  private let sessionKey = "MetalGraphics.SceneWindows"
  /// Least recently active first, so restoring in this order brings the last key window forward.
  private var hosted: [HostedWindow] = []
  /// The running app's, for automation to save its windows with `state save`.
  package private(set) static weak var current: MetalApplication?
  /// Launches as an accessory app that never activates itself: no Dock icon, no menu bar, and
  /// the user's frontmost app keeps the focus. For the benchmarks' quiet runs (`Benchmarks/`).
  package nonisolated(unsafe) static var launchesInBackground = false

  package init(scenes: [AppScene], defaults: UserDefaults = .standard,
       shouldClose: @escaping @MainActor (String) -> Bool = { _ in true },
       shouldQuit: @escaping @MainActor () -> Bool = { true }) {
    self.scenes = scenes
    self.defaults = defaults
    self.shouldClose = shouldClose
    self.shouldQuit = shouldQuit
    super.init()
  }

  /// Runs the app: opens (or restores) the scenes' windows, calls `setup` before the first one,
  /// installs the menu bar (`menus` adds the app's items to the main and File menus), and never
  /// returns.
  public static func run(
    scenes: [AppScene],
    shouldClose: @escaping @MainActor (String) -> Bool = { _ in true },
    shouldQuit: @escaping @MainActor () -> Bool = { true },
    setup: @MainActor () -> Void,
    menus: @MainActor (NSMenu, NSMenu) -> Void
  ) {
    ProfilerSetup.install()
    let app = NSApplication.shared
    app.setActivationPolicy(Self.launchesInBackground ? .accessory : .regular)
    let delegate = MetalApplication(scenes: scenes, defaults: UIStorage.defaults, shouldClose: shouldClose, shouldQuit: shouldQuit)
    app.delegate = delegate
    current = delegate
    setup()
    Windows.setOpener { [weak delegate] id in delegate?.open(id: id) }
    AppMenus.install(scenes: scenes, customize: menus)
    withExtendedLifetime(delegate) { app.run() }
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    self.restoreWindows()
    if !Self.launchesInBackground { NSApplication.shared.activate() }
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    true
  }

  private var initialScene: AppScene? {
    self.scenes.first(where: { $0.kind == .group }) ?? self.scenes.first
  }

  package func restoreWindows() {
    if self.keepsWindows, let data = self.defaults.data(forKey: self.sessionKey),
       let records = try? PropertyListDecoder().decode([SavedWindow].self, from: data) {
      for record in records {
        if let scene = self.scenes.first(where: { $0.id == record.sceneID }) {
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
    if scene.kind == .single, let existing = self.hosted.first(where: { $0.sceneID == scene.id }) {
      self.show(existing.window)
      return existing.window
    }

    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: scene.defaultSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    window.title = scene.title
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
    } else if let previous = self.hosted.last?.window {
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
    if let data = try? PropertyListEncoder().encode(self.hosted.map(\.saved)) {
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
