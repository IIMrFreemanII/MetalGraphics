import AppKit
import Carbon.HIToolbox

/// A menu item owns its command for as long as it is in the menu.
@MainActor private final class CommandMenuItem: NSMenuItem {
  private let command: @MainActor () -> Void

  package init(_ title: String, key: String, modifiers: NSEvent.ModifierFlags, command: @escaping @MainActor () -> Void) {
    self.command = command
    super.init(title: title, action: #selector(performCommand(_:)), keyEquivalent: key)
    self.keyEquivalentModifierMask = modifiers
    self.target = self
  }

  @available(*, unavailable)
  required package init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func performCommand(_ sender: Any?) { self.command() }
}

extension NSMenu {
  /// Adds an item that runs `action`, with an optional key equivalent: how an app fills the main
  /// and File menus `RetainedApplication.run(scenes:setup:menus:)` hands it.
  @MainActor public func addCommand(
    _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
    action: @escaping @MainActor () -> Void
  ) {
    self.addItem(CommandMenuItem(title, key: key, modifiers: modifiers, command: action))
  }

  /// Adds a submenu titled `title` and returns it.
  @MainActor public func addSubmenu(_ title: String) -> NSMenu {
    let menu = NSMenu(title: title)
    let item = self.addItem(withTitle: title, action: nil, keyEquivalent: "")
    item.submenu = menu
    return menu
  }
}

@MainActor package enum AppMenus {
  package static func install(scenes: [AppScene], customize: @MainActor (NSMenu, NSMenu) -> Void) {
    let main = NSMenu()
    let name = ProcessInfo.processInfo.processName
    let app = main.addSubmenu(name)
    app.addItem(withTitle: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    NSApp.servicesMenu = app.addSubmenu("Services")
    app.addItem(.separator())
    app.addItem(withTitle: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
      .keyEquivalentModifierMask = [.command, .option]
    app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    let file = main.addSubmenu("File")
    if let group = scenes.first(where: { $0.kind == .group }) {
      file.addCommand("New Window", key: "n") { Windows.open(id: group.id) }
    }

    let edit = main.addSubmenu("Edit")
    edit.addItem(withTitle: "Undo", action: #selector(MetalWindowView.undo(_:)), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: #selector(MetalWindowView.redo(_:)), keyEquivalent: "z")
      .keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

    customize(main, file)
    if file.numberOfItems > 0 { file.addItem(.separator()) }
    file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    let view = main.addSubmenu("View")
    view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
      .keyEquivalentModifierMask = [.command, .control]
    let window = main.addSubmenu("Window")
    window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    window.addItem(.separator())
    window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
    NSApp.windowsMenu = window
    NSApp.mainMenu = main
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
