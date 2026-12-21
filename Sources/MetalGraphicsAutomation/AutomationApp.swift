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
  /// The app's own menu items, added to the standard menu bar (main menu, File menu): the
  /// earlier form. `menuBar`, when set, is used instead.
  public var menus: @MainActor (NSMenu, NSMenu) -> Void
  /// The app's menus, filled into the standard menu bar: the same closure as
  /// `RetainedApplication.run(scenes:…menus:)`'s with an `AppMenuBar`.
  public var menuBar: (@MainActor (AppMenuBar) -> Void)?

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

  /// An app whose menus fill an `AppMenuBar`, as its `RetainedApplication.run` does.
  public init(
    scenes: [RetainedScene], configure: @escaping @MainActor (HeadlessApp) -> Void = { _ in },
    commands: [String: AutomationHost.Command] = [:],
    menus: @escaping @MainActor (AppMenuBar) -> Void
  ) {
    self.init(scenes: scenes, configure: configure, commands: commands)
    self.menuBar = menus
  }

  /// Installs the app's menu bar.
  @MainActor func installMenus() {
    if let menuBar {
      AppMenus.install(scenes: self.scenes, customize: menuBar)
    } else {
      AppMenus.install(scenes: self.scenes, customize: self.menus)
    }
  }
}
