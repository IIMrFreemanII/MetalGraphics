import AppKit
import MetalGraphicsLib

/// An app as automation launches it headless: its scenes, what it sets up before the first
/// window (fresh models, docking), its registered commands and its own menu items. Each app
/// describes itself once (`static var automation`); `AutomationHost.runHeadlessIfRequested`
/// serves it over the socket and the in-process smoke driver serves it in a test, the same way.
public struct AutomationApp {
  public var scenes: [RetainedScene]
  /// Runs before the first window opens, every launch: what a new process starts from.
  public var configure: @MainActor (HeadlessApp) -> Void
  public var commands: [String: AutomationHost.Command]
  /// The app's own menu items, added to the standard menu bar (main menu, File menu).
  public var menus: @MainActor (NSMenu, NSMenu) -> Void

  public init(
    scenes: [RetainedScene], configure: @escaping @MainActor (HeadlessApp) -> Void = { _ in },
    commands: [String: AutomationHost.Command] = [:],
    menus: @escaping @MainActor (NSMenu, NSMenu) -> Void = { _, _ in }
  ) {
    self.scenes = scenes
    self.configure = configure
    self.commands = commands
    self.menus = menus
  }
}
