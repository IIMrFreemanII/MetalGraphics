import AppKit
import UniformTypeIdentifiers
import MetalGraphicsAutomationProtocol

/// AppKit is inspected and driven directly: no Accessibility permission, screen scraping,
/// AppleScript, or synthetic global pointer events are needed.
@MainActor enum NativeAutomation {
  static func execute(_ request: AutomationValue) throws -> AutomationValue {
    switch request["action"].string {
    case "menus":
      // Without refresh, the app's items as the user would see them on opening their menus:
      // dynamic sections built, enabled state, check marks and live titles validated; AppKit's
      // own (Writing Tools, Start Dictation) as they are, so the list doesn't vary with the
      // Mac's settings. With it, every menu as opening it would read.
      let refresh = request["refresh"].bool == true
      if !refresh { NSApp.mainMenu?.update() }
      return ["items": .array(menuItems(NSApp.mainMenu, separators: request["separators"].bool == true, refresh: refresh))]
    case "menu":
      let path: [String]
      if let parts = request["path"].array { path = parts.compactMap(\.string) }
      else if let string = request["path"].string { path = string.components(separatedBy: " > ") }
      else { throw AutomationError("invalid_menu", "menu needs path as an array of menu titles") }
      guard !path.isEmpty else { throw AutomationError("invalid_menu", "Menu path is empty") }
      var menu = NSApp.mainMenu
      var selected: NSMenuItem?
      for title in path {
        menu?.update()
        menu?.prepareAppItems()
        let matches = menu?.items.filter { $0.title == title } ?? []
        guard matches.count == 1, let item = matches.first else { throw AutomationError("menu_not_found", "Menu path is absent or ambiguous at \(title)") }
        selected = item; menu = item.submenu
      }
      guard let item = selected, item.isEnabled, !item.isHidden, !item.isSeparatorItem, let action = item.action else {
        throw AutomationError("menu_disabled", "\(path.joined(separator: " > ")) is disabled now, or opens a submenu: it cannot be chosen")
      }
      // Native handlers may enter a modal loop. Return before invoking them so a subsequent
      // request can enumerate and dismiss that dialog through the modal run loop.
      enqueue { _ = NSApp.sendAction(action, to: item.target, from: item) }
      return ["ok": true, "queued": true]
    case "dialogs": return ["dialogs": .array(dialogWindows().map(describe))]
    case "dialog": return try chooseDialog(request)
    default: throw AutomationError("unsupported_native_action", "Native action must be menus, menu, dialogs or dialog")
    }
  }

  /// The enabled menu-bar item whose shortcut is `key` with exactly `modifiers`, and its path,
  /// found the way AppKit finds a key equivalent: menus validated first, a capital letter
  /// implying shift. Nil when no enabled item has it, as a real key press then goes on to the
  /// window.
  static func menuItem(forKey key: Character, modifiers: NSEvent.ModifierFlags) -> (item: NSMenuItem, path: [String])? {
    let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
    let wanted = (normalized(String(key)), modifiers.intersection(relevant))
    func search(_ menu: NSMenu?, _ path: [String]) -> (NSMenuItem, [String])? {
      guard let menu else { return nil }
      // As opening it would: a delegate may retitle its items (Show Chat, Hide Chat) or
      // rebuild them (a dynamic section's ⌘1–⌘9).
      menu.prepareAsOpening()
      for item in menu.items where !item.isSeparatorItem && !item.isHidden {
        let current = path + [item.title]
        if let submenu = item.submenu {
          if let found = search(submenu, current) { return found }
          continue
        }
        guard !item.keyEquivalent.isEmpty, item.isEnabled, item.action != nil else { continue }
        var mask = item.keyEquivalentModifierMask.intersection(relevant)
        let equivalent = item.keyEquivalent
        if equivalent.count == 1, let letter = equivalent.first, letter.isUppercase { mask.insert(.shift) }
        if normalized(equivalent) == wanted.0 && mask == wanted.1 { return (item, current) }
      }
      return nil
    }
    // No application object (a test that never made one): no menu bar, so the key goes on.
    return search(NSApp?.mainMenu, []).map { (item: $0.0, path: $0.1) }
  }

  /// The menu item an `act` request's key would run: a `key` action with command or control,
  /// not opted out with `menu: false`, matching an enabled item's shortcut.
  static func shortcut(for request: AutomationValue) throws -> (item: NSMenuItem, path: [String])? {
    guard request["action"].string == "key", request["menu"].bool != false else { return nil }
    let modifiers = try AutomationInspector.modifiers(request["modifiers"])
    guard !modifiers.intersection([.command, .control]).isEmpty else { return nil }
    let key = try AutomationInspector.key(request["key"])
    guard let found = menuItem(forKey: key.character, modifiers: modifiers) else { return nil }
    if let menus = AutomationInspector.refusal(request)?.menus,
       let word = menus.first(where: { word in found.path.contains { $0.lowercased().contains(word) } }) {
      throw AutomationError("refused_target", "That key chooses \(found.path.joined(separator: " › ")), which the agent may not use (\(word)).",
                            details: ["menu": .array(found.path.map(AutomationValue.string))])
    }
    return found
  }

  /// A menu item's run: started when its handler is entered, finished when it returned. A
  /// handler that opens a modal loop stays started and unfinished until the modal ends.
  @MainActor final class Invocation {
    fileprivate(set) var started = false
    fileprivate(set) var finished = false
  }

  /// Runs a menu item as choosing it would, after this request returns: its handler may open a
  /// modal loop that a later request has to see.
  @discardableResult
  static func invoke(_ item: NSMenuItem) -> Invocation {
    let run = Invocation()
    guard let action = item.action else { run.started = true; run.finished = true; return run }
    enqueue {
      run.started = true
      _ = NSApp.sendAction(action, to: item.target, from: item)
      run.finished = true
    }
    return run
  }

  /// The shortcut's modifiers by the names `act` takes, shift included for a capital letter.
  private static func modifierNames(_ item: NSMenuItem) -> AutomationValue {
    guard !item.keyEquivalent.isEmpty else { return .array([]) }
    var mask = item.keyEquivalentModifierMask
    if item.keyEquivalent.count == 1, item.keyEquivalent.first?.isUppercase == true { mask.insert(.shift) }
    let names: [(NSEvent.ModifierFlags, String)] = [(.control, "control"), (.option, "option"), (.shift, "shift"), (.command, "command")]
    return .array(names.filter { mask.contains($0.0) }.map { .string($0.1) })
  }

  /// Lowercased, with backspace and delete as one key, as the keyboard has one.
  private static func normalized(_ key: String) -> String {
    key == "\u{8}" ? "\u{7F}" : key.lowercased()
  }

  private static func enqueue(_ work: @escaping @MainActor @Sendable () -> Void) {
    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { work() } }
  }

  /// Every item of `menu` and its submenus, in order. Each menu's app items are prepared
  /// first (`NSMenu.prepareAppItems`: dynamic sections built, commands and standard items
  /// validated). With `refresh`, each menu is read as opening it would: its delegate rebuilds
  /// or retitles it (SwiftUI's commands, a dynamic submenu), then its items are validated, so `enabled`, `checked` and the titles are what the
  /// user would see (and AppKit adds what it adds on opening, Start Dictation). With
  /// `separators`, a separator is listed too, in its place: `separator: true`, an empty title, and
  /// its menu's path then "".
  private static func menuItems(_ menu: NSMenu?, path: [String] = [], separators: Bool = false, refresh: Bool = false) -> [AutomationValue] {
    guard let menu else { return [] }
    if refresh { menu.prepareAsOpening() } else { menu.prepareAppItems() }
    var values: [AutomationValue] = []
    for item in menu.items {
      if item.isSeparatorItem {
        // Where a dynamic section's items go is not one of the menu's lines.
        if separators, !item.isDynamicSectionAnchor {
          values.append(["separator": true, "title": "", "path": .array((path + [""]).map(AutomationValue.string)), "hidden": .bool(item.isHidden)])
        }
        continue
      }
      let current = path + [item.title]
      values.append(["title": .string(item.title), "path": .array(current.map(AutomationValue.string)), "enabled": .bool(item.isEnabled), "hidden": .bool(item.isHidden), "checked": .bool(item.state == .on), "key": .string(item.keyEquivalent), "modifiers": modifierNames(item), "submenu": .bool(item.submenu != nil)])
      values += menuItems(item.submenu, path: current, separators: separators, refresh: refresh)
    }
    return values
  }

  private static func dialogWindows() -> [NSWindow] {
    var result: [NSWindow] = []
    var ids = Set<ObjectIdentifier>()
    func append(_ window: NSWindow) {
      if ids.insert(ObjectIdentifier(window)).inserted { result.append(window) }
    }
    if let modal = NSApp.modalWindow { append(modal) }
    for window in NSApp.windows {
      if window is NSSavePanel, window.isVisible { append(window) }
      if let sheet = window.attachedSheet { append(sheet) }
      // An NSAlert's window has no public back-reference to its alert. Its native controls
      // still expose the button titles, labels and actions needed to inspect and answer it.
      if window.isVisible, String(describing: type(of: window)).contains("Alert") { append(window) }
    }
    return result
  }

  private static func allViews(_ view: NSView?) -> [NSView] {
    guard let view else { return [] }
    return [view] + view.subviews.flatMap { allViews($0) }
  }

  private static func describe(_ window: NSWindow) -> AutomationValue {
    var object: [String: AutomationValue] = [
      "id": .string("native-\(window.windowNumber)"), "title": .string(window.title),
      "modal": .bool(NSApp.modalWindow === window), "sheet": .bool(window.sheetParent != nil),
    ]
    let views = allViews(window.contentView)
    object["buttons"] = .array(views.compactMap { view in
      guard let button = view as? NSButton, !button.title.isEmpty else { return nil }
      return ["title": .string(button.title), "enabled": .bool(button.isEnabled), "key": .string(button.keyEquivalent)]
    })
    object["text"] = .array(views.compactMap { view in
      guard let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty else { return nil }
      return .string(label.stringValue)
    })
    if let panel = window as? NSSavePanel {
      object["kind"] = .string(panel is NSOpenPanel ? "open" : "save")
      object["directory"] = panel.directoryURL.map { .string($0.path) } ?? .null
      object["name"] = .string(panel.nameFieldStringValue)
      object["canChooseURL"] = .bool(AutomationFileDialogs.canChooseURL(panel))
      object["url"] = panel.url.map { .string($0.path) } ?? .null
      if let panel = panel as? NSOpenPanel {
        object["allowsMultipleSelection"] = .bool(panel.allowsMultipleSelection)
        object["canChooseFiles"] = .bool(panel.canChooseFiles)
        object["canChooseDirectories"] = .bool(panel.canChooseDirectories)
      }
    } else { object["kind"] = "alert" }
    return .object(object)
  }

  private static func chooseDialog(_ request: AutomationValue) throws -> AutomationValue {
    let windows = dialogWindows()
    let window: NSWindow
    if let id = request["dialog"].string {
      guard let found = windows.first(where: { "native-\($0.windowNumber)" == id }) else { throw AutomationError("dialog_not_found", "No native dialog with id \(id)") }
      window = found
    } else {
      guard windows.count == 1, let only = windows.first else { throw AutomationError("dialog_required", "Specify the native dialog id from dialogs") }
      window = only
    }
    let choice = request["response"].string ?? request["choice"].string ?? request["button"].string ?? "accept"
    if let panel = window as? NSSavePanel {
      var selectedURL = panel.url
      if let value = request["url"].string ?? request["path"].string {
        let url = value.hasPrefix("file:") ? URL(string: value) : URL(fileURLWithPath: value)
        guard let url, url.isFileURL else { throw AutomationError("invalid_url", "Dialog selection must be a file URL or path") }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if let open = panel as? NSOpenPanel {
          guard exists else { throw AutomationError("file_not_found", "Open panel selection does not exist") }
          guard isDirectory.boolValue ? open.canChooseDirectories : open.canChooseFiles else { throw AutomationError("invalid_selection", "This panel does not accept the selected file type") }
        }
        if panel.delegate?.responds(to: NSSelectorFromString("panel:validateURL:error:")) == true {
          throw AutomationError("unsupported_validation", "This panel supplies custom URL validation; accept it through the native UI")
        }
        if panel.delegate?.panel?(panel, shouldEnable: url) == false {
          throw AutomationError("invalid_selection", "This panel's delegate disabled the selected URL")
        }
        if !isDirectory.boolValue, !panel.allowedContentTypes.isEmpty, !panel.allowsOtherFileTypes {
          let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
          guard let type, panel.allowedContentTypes.contains(where: { type.conforms(to: $0) }) else {
            throw AutomationError("invalid_selection", "Selected URL does not match this panel's allowed content types")
          }
        }
        if !(panel is NSOpenPanel) {
          var parentIsDirectory: ObjCBool = false
          guard !isDirectory.boolValue, FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &parentIsDirectory), parentIsDirectory.boolValue else {
            throw AutomationError("invalid_selection", "Save destination must be a file in an existing directory")
          }
        }
        selectedURL = url
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = url.lastPathComponent
      }
      switch choice {
      case "accept", "ok":
        guard let selectedURL else { throw AutomationError("invalid_selection", "Provide a file URL or path to accept") }
        guard AutomationFileDialogs.canChooseURL(panel) else {
          throw AutomationError("unsupported_dialog", "This file panel does not expose URL completion. Present it through AutomationFileDialogs.begin to support direct URL selection; inspection and cancellation remain available.")
        }
        enqueue { AutomationFileDialogs.accept(panel, url: selectedURL) }
      case "cancel":
        enqueue { panel.cancel(nil) }
      default: throw AutomationError("invalid_choice", "A file dialog choice must be accept or cancel")
      }
    } else {
      let buttons = allViews(window.contentView).compactMap { $0 as? NSButton }.filter { $0.isEnabled && !$0.isHidden }
      let button: NSButton?
      switch choice {
      case "accept", "ok": button = buttons.first { $0.keyEquivalent == "\r" } ?? buttons.first
      case "cancel": button = buttons.first { $0.keyEquivalent == "\u{1b}" || $0.title.lowercased() == "cancel" }
      default: button = buttons.first { $0.title == choice }
      }
      guard let button else { throw AutomationError("button_not_found", "No enabled dialog button matching \(choice)") }
      enqueue { button.performClick(nil) }
    }
    return ["ok": true, "queued": true, "dialog": .string("native-\(window.windowNumber)")]
  }
}
