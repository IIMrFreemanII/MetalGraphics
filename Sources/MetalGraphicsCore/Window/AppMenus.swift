import AppKit
import Carbon.HIToolbox

/// A menu item an app's closure returns for a dynamic submenu or section
/// (`NSMenu.addDynamicSubmenu(_:items:)`, `addDynamicSection(items:)`): plain data, built into
/// `NSMenuItem`s each time the menu opens, so tests and automation can read it.
public struct AppMenuItem {
  public var title: String
  /// The key equivalent: "n", "1", "" for none.
  public var key: String
  public var modifiers: NSEvent.ModifierFlags
  /// An item with no action and no children is shown disabled whatever this says.
  public var enabled: Bool
  /// Shows a check mark.
  public var checked: Bool
  /// A submenu's items, when not empty.
  public var children: [AppMenuItem]
  public var isSeparator: Bool
  public var action: (@MainActor () -> Void)?

  public init(
    _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, enabled: Bool = true,
    checked: Bool = false, children: [AppMenuItem] = [], action: (@MainActor () -> Void)? = nil
  ) {
    self.title = title
    self.key = key
    self.modifiers = modifiers
    self.enabled = enabled
    self.checked = checked
    self.children = children
    self.isSeparator = false
    self.action = action
  }

  /// A separator line.
  public static var separator: AppMenuItem {
    var item = AppMenuItem("")
    item.isSeparator = true
    return item
  }

  /// The `NSMenuItem` this describes, with a submenu of its children.
  @MainActor public func makeMenuItem() -> NSMenuItem {
    if self.isSeparator { return .separator() }
    if !self.children.isEmpty {
      let item = NSMenuItem(title: self.title, action: nil, keyEquivalent: "")
      let submenu = NSMenu(title: self.title)
      for child in self.children { submenu.addItem(child.makeMenuItem()) }
      item.submenu = submenu
      item.state = self.checked ? .on : .off
      return item
    }
    let enabled = self.enabled && self.action != nil
    let checked = self.checked
    let action = self.action ?? {}
    return CommandMenuItem(
      self.title, key: self.key, modifiers: self.modifiers, enabled: { enabled }, checked: { checked }, title: nil,
      command: action)
  }
}

/// A menu item that owns its command for as long as it is in the menu, and reads its enabled
/// state, check mark and title from the app when the menu is validated: when it opens, when a
/// key equivalent is looked for, when automation lists it.
@MainActor final class CommandMenuItem: NSMenuItem, NSMenuItemValidation {
  private let command: @MainActor () -> Void
  private let isEnabledNow: (@MainActor () -> Bool)?
  private let isCheckedNow: (@MainActor () -> Bool)?
  private let titleNow: (@MainActor () -> String)?

  init(
    _ title: String, key: String, modifiers: NSEvent.ModifierFlags, enabled: (@MainActor () -> Bool)?,
    checked: (@MainActor () -> Bool)?, title titleNow: (@MainActor () -> String)?,
    command: @escaping @MainActor () -> Void
  ) {
    self.command = command
    self.isEnabledNow = enabled
    self.isCheckedNow = checked
    self.titleNow = titleNow
    super.init(title: titleNow?() ?? title, action: #selector(performCommand(_:)), keyEquivalent: key)
    self.keyEquivalentModifierMask = modifiers
    self.target = self
    if let checked { self.state = checked() ? .on : .off }
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func performCommand(_ sender: Any?) {
    // A key equivalent validates first; a direct `performAction` (a test, automation) may not.
    guard self.isEnabledNow?() ?? true else { return }
    self.command()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if let titleNow {
      let title = titleNow()
      if title != self.title { self.title = title }
    }
    if let isCheckedNow { self.state = isCheckedNow() ? .on : .off }
    return self.isEnabledNow?() ?? true
  }

  /// Validates now: `NSMenu.update()` skips items it validated since the last event.
  func revalidate() {
    let enabled = self.validateMenuItem(self)
    if self.menu?.autoenablesItems ?? true { self.isEnabled = enabled }
  }
}

/// Where a dynamic section's items go: a hidden separator, after which they are rebuilt each
/// time the menu opens. It keeps the menu's refresher (a menu holds its delegate weakly).
@MainActor final class DynamicSectionAnchor: NSMenuItem {
  let items: @MainActor () -> [AppMenuItem]
  let refresher: MenuRefresher
  var built: [NSMenuItem] = []

  init(items: @escaping @MainActor () -> [AppMenuItem], refresher: MenuRefresher) {
    self.items = items
    self.refresher = refresher
    super.init(title: "", action: nil, keyEquivalent: "")
    self.isHidden = true
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // A separator, so menus and automation skip it, whatever the menu does with hidden items.
  override var isSeparatorItem: Bool { true }

  func rebuild(in menu: NSMenu) {
    for item in self.built where menu.index(of: item) >= 0 { menu.removeItem(item) }
    self.built = self.items().map { $0.makeMenuItem() }
    var index = menu.index(of: self) + 1
    for item in self.built {
      menu.insertItem(item, at: index)
      index += 1
    }
  }
}

/// A menu's delegate that rebuilds its dynamic sections when it is about to open
/// (`menuNeedsUpdate`), and passes everything to the delegate the menu had before.
@MainActor final class MenuRefresher: NSObject, NSMenuDelegate {
  weak var previous: (any NSMenuDelegate)?

  static func installed(on menu: NSMenu) -> MenuRefresher {
    if let refresher = menu.delegate as? MenuRefresher { return refresher }
    let refresher = MenuRefresher()
    refresher.previous = menu.delegate
    menu.delegate = refresher
    return refresher
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    self.previous?.menuNeedsUpdate?(menu)
    for case let anchor as DynamicSectionAnchor in menu.items { anchor.rebuild(in: menu) }
  }

  override func responds(to selector: Selector!) -> Bool {
    super.responds(to: selector) || (self.previous?.responds(to: selector) ?? false)
  }

  override func forwardingTarget(for selector: Selector!) -> Any? {
    if let previous, previous.responds(to: selector) { return previous }
    return super.forwardingTarget(for: selector)
  }
}

extension NSMenuItem {
  /// Where a dynamic section's items go: a hidden separator that is not one of the menu's lines.
  @MainActor package var isDynamicSectionAnchor: Bool { self is DynamicSectionAnchor }
}

extension NSMenu {
  /// Adds an item that runs `action`, with an optional key equivalent, and returns it.
  ///
  /// `enabled`, `checked` and `title`, when given, are read each time the menu is validated —
  /// when it opens, when its key equivalent is pressed, when automation lists it — not stored:
  ///
  ///     bar.edit.addCommand("Undo", key: "z",
  ///                         enabled: { model.undo.canUndo },
  ///                         title: { model.undo.canUndo ? "Undo \(model.undo.undoActionName)" : "Undo" }) {
  ///       model.undo.undo()
  ///     }
  ///     bar.view.addCommand("Show Minimap", checked: { settings.showMinimap }) { settings.showMinimap.toggle() }
  ///
  /// A disabled item does nothing when chosen and lets its key equivalent go on to the window.
  @discardableResult
  @MainActor public func addCommand(
    _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
    enabled: (@MainActor () -> Bool)? = nil, checked: (@MainActor () -> Bool)? = nil,
    title liveTitle: (@MainActor () -> String)? = nil,
    action: @escaping @MainActor () -> Void
  ) -> NSMenuItem {
    self.insertCommand(
      title, key: key, modifiers: modifiers, enabled: enabled, checked: checked, title: liveTitle,
      at: self.numberOfItems, action: action)
  }

  /// `addCommand`, inserted at `index`: before or after a standard item
  /// (`AppMenuBar.index(of:)`), or where one was removed.
  @discardableResult
  @MainActor public func insertCommand(
    _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
    enabled: (@MainActor () -> Bool)? = nil, checked: (@MainActor () -> Bool)? = nil,
    title liveTitle: (@MainActor () -> String)? = nil,
    at index: Int, action: @escaping @MainActor () -> Void
  ) -> NSMenuItem {
    let item = CommandMenuItem(
      title, key: key, modifiers: modifiers, enabled: enabled, checked: checked, title: liveTitle, command: action)
    self.insertItem(item, at: index)
    return item
  }

  /// Adds a submenu titled `title` and returns it.
  @discardableResult
  @MainActor public func addSubmenu(_ title: String) -> NSMenu {
    let menu = NSMenu(title: title)
    let item = self.addItem(withTitle: title, action: nil, keyEquivalent: "")
    item.submenu = menu
    return menu
  }

  /// Adds a submenu whose items `items` returns, built again each time it opens (Add to
  /// Workflow, Align: what fits the selection), and returns it.
  @discardableResult
  @MainActor public func addDynamicSubmenu(_ title: String, items: @escaping @MainActor () -> [AppMenuItem]) -> NSMenu {
    let submenu = self.addSubmenu(title)
    submenu.addDynamicSection(items: items)
    return submenu
  }

  /// Adds a run of items `items` returns, inline at the end of this menu, built again each
  /// time the menu opens or its key equivalents are looked for: the open documents with ⌘1–⌘9
  /// in a Window menu.
  @MainActor public func addDynamicSection(items: @escaping @MainActor () -> [AppMenuItem]) {
    self.insertDynamicSection(at: self.numberOfItems, items: items)
  }

  /// `addDynamicSection`, inserted at `index`.
  ///
  /// The menu's delegate becomes the library's, which passes on to the one it had; an app that
  /// sets its own delegate afterwards stops the sections' updates.
  @MainActor public func insertDynamicSection(at index: Int, items: @escaping @MainActor () -> [AppMenuItem]) {
    let anchor = DynamicSectionAnchor(items: items, refresher: MenuRefresher.installed(on: self))
    self.insertItem(anchor, at: index)
    anchor.rebuild(in: self)
  }

  /// Gets the menu ready as opening it would: its delegate's update (dynamic sections rebuilt,
  /// titles changed), then validation (enabled, check marks, live titles).
  @MainActor package func prepareAsOpening() {
    self.delegate?.menuNeedsUpdate?(self)
    self.update()
    self.validateAppItems()
  }

  /// What `prepareAsOpening` does for the app's and the library's items only, leaving AppKit's
  /// own as they are: the app's delegates' updates (the library's dynamic sections, an app's
  /// retitling), its commands and the standard items validated. AppKit's system submenus
  /// (Writing Tools) stay unpopulated and its items (Start Dictation) unvalidated, so a listing
  /// of the menu bar doesn't change with the Mac's settings.
  @MainActor package func prepareAppItems() {
    if let delegate = self.delegate, !Bundle(for: type(of: delegate)).bundlePath.hasPrefix("/System/") {
      delegate.menuNeedsUpdate?(self)
    }
    self.validateAppItems()
  }

  /// The app's commands and the standard items validated now: `NSMenu.update()` skips items it
  /// validated since the last event.
  @MainActor private func validateAppItems() {
    for item in self.items {
      if let command = item as? CommandMenuItem {
        command.revalidate()
      } else if self.autoenablesItems, let action = item.action,
                item.identifier?.rawValue.hasPrefix(AppMenuBar.StandardItem.identifierPrefix) == true {
        // As AppKit validates it: the first responder that takes the action (Undo with no key
        // window: none, so disabled), then that responder's own validation.
        let target = item.target ?? NSApp?.target(forAction: action, to: nil, from: item)
        if let validating = target as? NSMenuItemValidation {
          item.isEnabled = validating.validateMenuItem(item)
        } else if let validating = target as? NSUserInterfaceValidations {
          item.isEnabled = validating.validateUserInterfaceItem(item)
        } else {
          item.isEnabled = target != nil
        }
      }
    }
  }
}

/// The standard menu bar, handed to the app's `menus` closure after it is built
/// (`RetainedApplication.run(scenes:…setup:menus:)`): every standard menu, its standard items
/// findable to insert before or after, retitle or remove, and menus of the app's own.
///
///     menus: { bar in
///       if let undo = bar.index(of: .undo) {           // the app's own undo, per document
///         bar.edit.removeItem(at: undo)
///         bar.edit.insertCommand("Undo", key: "z", enabled: { model.canUndo }, at: undo) { model.undo() }
///       }
///       bar.edit.insertCommand("Delete", key: "\u{8}", modifiers: [], at: bar.index(of: .paste)! + 1) { model.delete() }
///       let generate = bar.addMenu("Generate")          // between View and Window
///       generate.addCommand("Queue", key: "\r") { model.queue() }
///       bar.window.addDynamicSection { model.openItems.map { AppMenuItem($0.title) { model.show($0) } } }
///     }
///
/// The menus, in order: the app menu (About, Settings… when a scene is `.settings`, Services,
/// Hide, Hide Others, Show All, Quit), File (New Window when a scene is a `.group`, Close
/// Window), Edit (Undo, Redo, Cut, Copy, Paste, Select All), View (Enter Full Screen), the app's
/// own (`addMenu`, in call order), Window (Minimize, Zoom, Bring All to Front, then AppKit's list
/// of windows) and Help (`NSApp.helpMenu`: the system's search field).
@MainActor public final class AppMenuBar {
  /// The standard items, by what they do.
  public enum StandardItem: String, CaseIterable, Sendable {
    case about, settings, services, hide, hideOthers, showAll, quit
    case newWindow, closeWindow
    case undo, redo, cut, copy, paste, selectAll
    case enterFullScreen
    case minimize, zoom, bringAllToFront

    static let identifierPrefix = "MetalGraphics.menu."
    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(Self.identifierPrefix + self.rawValue) }
  }

  /// The menu bar itself (`NSApp.mainMenu`): one item per menu.
  public let main: NSMenu
  /// The app menu, titled with the process's name.
  public let app: NSMenu
  public let file: NSMenu
  public let edit: NSMenu
  public let view: NSMenu
  public let window: NSMenu
  public let help: NSMenu

  init(main: NSMenu, app: NSMenu, file: NSMenu, edit: NSMenu, view: NSMenu, window: NSMenu, help: NSMenu) {
    self.main = main
    self.app = app
    self.file = file
    self.edit = edit
    self.view = view
    self.window = window
    self.help = help
  }

  /// The standard item, wherever it is now; nil when this menu bar has none (Settings… with no
  /// `.settings` scene, New Window with no `.group`) or the app removed it.
  public func item(_ standard: StandardItem) -> NSMenuItem? {
    for menu in [self.app, self.file, self.edit, self.view, self.window, self.help] {
      if let item = menu.items.first(where: { $0.identifier == standard.identifier }) { return item }
    }
    return nil
  }

  /// The standard item's index in its menu (`item(_:)`'s `menu`), to insert before or after it.
  public func index(of standard: StandardItem) -> Int? {
    guard let item = self.item(standard), let menu = item.menu else { return nil }
    return menu.index(of: item)
  }

  /// Adds a menu of the app's own between View and Window, after those added before, and
  /// returns it.
  @discardableResult
  public func addMenu(_ title: String) -> NSMenu {
    let menu = NSMenu(title: title)
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.submenu = menu
    let window = self.main.items.firstIndex { $0.submenu === self.window } ?? self.main.numberOfItems
    self.main.insertItem(item, at: window)
    return menu
  }

  /// The old form's menus, `(main, File)`: items the app adds to File come before Close Window,
  /// menus it adds to the bar between Edit and View, as before.
  func customize(legacy: @MainActor (NSMenu, NSMenu) -> Void) {
    var close: NSMenuItem?
    if let index = self.index(of: .closeWindow) {
      close = self.file.item(at: index)
      self.file.removeItem(at: index)
      if index > 0, self.file.item(at: index - 1)?.isSeparatorItem == true { self.file.removeItem(at: index - 1) }
    }
    let before = Set(self.main.items.map(ObjectIdentifier.init))
    legacy(self.main, self.file)
    if let close {
      if self.file.numberOfItems > 0 { self.file.addItem(.separator()) }
      self.file.addItem(close)
    }
    let added = self.main.items.filter { !before.contains(ObjectIdentifier($0)) }
    guard let viewItem = self.main.items.first(where: { $0.submenu === self.view }) else { return }
    for item in added {
      self.main.removeItem(item)
      self.main.insertItem(item, at: self.main.index(of: viewItem))
    }
  }
}

@MainActor package enum AppMenus {
  /// The old form: the app fills the main and File menus.
  package static func install(scenes: [AppScene], customize: @MainActor (NSMenu, NSMenu) -> Void) {
    self.install(scenes: scenes) { (bar: AppMenuBar) in bar.customize(legacy: customize) }
  }

  @discardableResult
  package static func install(scenes: [AppScene], customize: @MainActor (AppMenuBar) -> Void) -> AppMenuBar {
    let bar = self.build(scenes: scenes)
    customize(bar)
    NSApp.mainMenu = bar.main
    NSApp.servicesMenu = bar.item(.services)?.submenu
    NSApp.windowsMenu = bar.window
    NSApp.helpMenu = bar.help
    return bar
  }

  /// The standard menu bar, not installed.
  package static func build(scenes: [AppScene]) -> AppMenuBar {
    func add(_ menu: NSMenu, _ standard: AppMenuBar.StandardItem, _ title: String, _ action: Selector?, _ key: String = "",
             _ modifiers: NSEvent.ModifierFlags = .command) {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      item.identifier = standard.identifier
    }
    func tag(_ item: NSMenuItem?, _ standard: AppMenuBar.StandardItem) { item?.identifier = standard.identifier }

    let main = NSMenu()
    let name = ProcessInfo.processInfo.processName
    let app = main.addSubmenu(name)
    add(app, .about, "About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
    app.addItem(.separator())
    if let settings = scenes.first(where: { $0.kind == .settings }) {
      tag(app.addCommand("Settings…", key: ",") { Windows.open(id: settings.id) }, .settings)
      app.addItem(.separator())
    }
    _ = app.addSubmenu("Services")
    tag(app.items.last, .services)
    app.addItem(.separator())
    add(app, .hide, "Hide \(name)", #selector(NSApplication.hide(_:)), "h")
    add(app, .hideOthers, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
    add(app, .showAll, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
    app.addItem(.separator())
    add(app, .quit, "Quit \(name)", #selector(NSApplication.terminate(_:)), "q")

    let file = main.addSubmenu("File")
    if let group = scenes.first(where: { $0.kind == .group }) {
      tag(file.addCommand("New Window", key: "n") { Windows.open(id: group.id) }, .newWindow)
    }
    if file.numberOfItems > 0 { file.addItem(.separator()) }
    add(file, .closeWindow, "Close Window", #selector(NSWindow.performClose(_:)), "w")

    let edit = main.addSubmenu("Edit")
    add(edit, .undo, "Undo", #selector(MetalWindowView.undo(_:)), "z")
    add(edit, .redo, "Redo", #selector(MetalWindowView.redo(_:)), "z", [.command, .shift])
    edit.addItem(.separator())
    add(edit, .cut, "Cut", #selector(NSText.cut(_:)), "x")
    add(edit, .copy, "Copy", #selector(NSText.copy(_:)), "c")
    add(edit, .paste, "Paste", #selector(NSText.paste(_:)), "v")
    add(edit, .selectAll, "Select All", #selector(NSText.selectAll(_:)), "a")

    let view = main.addSubmenu("View")
    add(view, .enterFullScreen, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

    let window = main.addSubmenu("Window")
    add(window, .minimize, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
    add(window, .zoom, "Zoom", #selector(NSWindow.performZoom(_:)))
    window.addItem(.separator())
    add(window, .bringAllToFront, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))

    let help = main.addSubmenu("Help")
    return AppMenuBar(main: main, app: app, file: file, edit: edit, view: view, window: window, help: help)
  }
}

// The Edit menu uses the responder chain, including the native field editor in an AppKit panel.
// A retained view forwards the same shortcuts its text fields and editor already handle.
package extension MetalWindowView {
  @objc package func cut(_ sender: Any?) { self.editCommand("x", code: kVK_ANSI_X) }
  @objc package func copy(_ sender: Any?) { self.editCommand("c", code: kVK_ANSI_C) }
  @objc package func paste(_ sender: Any?) { self.editCommand("v", code: kVK_ANSI_V) }
  @objc package func undo(_ sender: Any?) { self.editCommand("z", code: kVK_ANSI_Z) }
  @objc package func redo(_ sender: Any?) { self.editCommand("z", code: kVK_ANSI_Z, modifiers: [.command, .shift]) }
  public override func selectAll(_ sender: Any?) { self.editCommand("a", code: kVK_ANSI_A) }

  /// Edit ▸ Delete (`delete:`, an app's own Edit menu; AppKit's text has it): focused text loses
  /// its selection, as AppKit's does, and nothing else; anything else focused (a node graph's
  /// selection) gets the Delete key.
  @objc package func delete(_ sender: Any?) {
    if self.textInput.isActive {
      guard self.textInput.selection.length > 0 else { return }
      self.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
      return
    }
    self.editCommand("\u{7F}", code: kVK_Delete, modifiers: [])
  }

  private func editCommand(_ letter: String, code: Int, modifiers: NSEvent.ModifierFlags = .command) {
    if let event = NSApp.currentEvent, event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == letter,
       event.modifierFlags.intersection([.command, .shift, .option, .control]) == modifiers {
      self.keyDown(with: event)
      return
    }
    // Pasting files or an image from the menu reaches the focused element as items, as ⌘V does.
    if letter == "v", let items = MetalWindowView.pastedItems() {
      self.send(.pasteItems(items))
      return
    }
    // A menu click has no keyboard event. Give the retained control a complete press,
    // then restore the keyboard's actual modifiers.
    let key = InputEvent.Key(
      keyCode: UInt16(code), characters: letter, charactersIgnoringModifiers: letter,
      modifiers: modifiers, pasteboard: letter == "v" ? NSPasteboard.general.string(forType: .string) : nil
    )
    self.send(.keyDown(key))
    self.send(.keyUp(key))
    self.send(.flagsChanged(keyCode: UInt16(kVK_Command), flags: NSEvent.modifierFlags))
  }
}
