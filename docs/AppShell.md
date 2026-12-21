# The app shell

What an app on MetalGraphics gets around its windows: `RetainedApplication.run` (the core's
`MetalApplication`), its scenes (`AppScene`, `RetainedScene`), the menu bar (`AppMenuBar`), the
window titles (`Windows.setTitle`) and the lifecycle hooks, so an app needs no `NSApplicationDelegate`
or SwiftUI `App` of its own. Everything here is AppKit on the main thread, built once or read when a
menu opens: none of it costs a frame.

```swift
@main
enum StudioApp {
  @MainActor static func main() {
    RetainedApplication.run(
      scenes: [Scenes.main, Scenes.models, Scenes.settings],
      launch: CommandLine.arguments.contains("--headless") ? .headless : .standard,
      terminatesAfterLastWindowClosed: !CommandLine.arguments.contains("--headless"),
      willFinishLaunching: { UserDefaults.standard.set(false, forKey: "NSAutomaticDashSubstitutionEnabled") },
      didFinishLaunching: { LocalServer.shared.start() },
      willTerminate: { Session.save() }
    ) {
      Bridges.install()                      // setup: before the menu bar and the first window
    } menus: { bar in
      StudioMenus.install(in: bar)
    }
  }
}
```

## The run, in order

`run(scenes:launch:terminatesAfterLastWindowClosed:shouldClose:shouldQuit:willFinishLaunching:didFinishLaunching:willTerminate:openURLs:setup:menus:)`
never returns. It runs:

1. the activation policy: an accessory app when `launch.isAccessory`, else a regular one;
2. `setup`: the app's models, automation (`AutomationHost.enableLiveIfRequested`), the agent link;
3. the menu bar: the standard one, then `menus` fills it;
4. `willFinishLaunching` (`applicationWillFinishLaunching`), before any window;
5. the windows, when `launch.opensWindows`: those the last run left open (when the user keeps
   windows on quitting), else the first `.group` scene, else the first scene that isn't
   `.settings`; then the app comes to the front, unless it is an accessory;
6. `didFinishLaunching`, with the windows open;
7. `openURLs`, when given, for what the system asks the app to open (Finder, `open`). AppKit also
   hands a delegate that has it the files named on the command line, so the library claims it only
   when the app passes `openURLs`;
8. on quitting: `shouldQuit` (skipped when no window is open), the windows saved, `willTerminate`.

`shouldClose(sceneID)` may keep a window open (unsaved changes). `terminatesAfterLastWindowClosed`
(true by default) says whether closing the last window quits.

**`launch: AppLaunch`**, chosen at run time:

| Value | Windows at launch | App |
|---|---|---|
| `.standard` | restored, or the first scene's | regular: Dock icon, menu bar, comes to the front |
| `.none` | none (a click on the Dock icon opens the first scene) | regular |
| `.headless` | none | accessory: no Dock icon, no menu bar, never takes the focus |
| `.background` | restored, or the first scene's | accessory (the benchmarks' quiet runs) |

`AppLaunch(opensWindows:isAccessory:)` makes any mix.

The earlier form, `run(scenes:shouldClose:shouldQuit:setup:menus: (NSMenu, NSMenu) -> Void)`,
still works and is built on this one: what the app adds to the main menu lands between Edit and
View, what it adds to File before Close Window, as before. It takes none of the options above.

## Scenes

`AppScene(_:id:kind:defaultSize:chrome:content:)` (retained: `RetainedScene(…root:)`, immediate:
`AppScene(_:id:mode:frame:)`), with `kind`:

- `.group`: each request opens a new window (File ▸ New Window opens the first group).
- `.single`: a request brings the open window to the front, or opens it.
- `.settings`: the app's settings. The app menu gets Settings… (⌘,) after About, which opens or
  brings it forward. One window, titled with the scene's title ("Settings"), centred when it first
  opens, closable (⌘W, File ▸ Close Window), not resizable unless the scene says so. It is never
  the window a launch opens and never restored at the next launch, as the system's settings
  windows are not.

Options, as copies of the scene: `withMinimumSize(_:)` (`NSWindow.contentMinSize`: the user can't
make the window smaller; a default size below it grows to it; `window resize` through automation
and `HeadlessWindow.resize(to:)` stop there too), `withResizable(_:)`, `withDefaultSize(_:)`.

## Titles

`Windows.setTitle(_:edited:for:)` sets the title and the edited state (the dot in the close button,
"Edited" in the Window menu) of every open window of a scene, and of those opened from it later.
Call it from any thread: on the main thread it applies at once, elsewhere when the main thread gets
to it (in a `HeadlessApp`, with its next step). `Windows.title(for:)` reads what was set. The
Window menu's entry follows the title, as AppKit keeps it. A `HeadlessWindow` shows it as `title`
and `isEdited`.

## The menu bar

`menus` gets an `AppMenuBar` after the standard menus are built:

| Menu | Standard items (`AppMenuBar.StandardItem`) |
|---|---|
| `app` (the process's name) | `.about`, `.settings` (with a `.settings` scene), `.services`, `.hide`, `.hideOthers`, `.showAll`, `.quit` |
| `file` | `.newWindow` (with a `.group` scene), `.closeWindow` |
| `edit` | `.undo`, `.redo`, `.cut`, `.copy`, `.paste`, `.selectAll` |
| `view` | `.enterFullScreen` |
| the app's own, `addMenu(_:)` | in call order, between View and Window |
| `window` (`NSApp.windowsMenu`) | `.minimize`, `.zoom`, `.bringAllToFront`, then AppKit's list of windows |
| `help` (`NSApp.helpMenu`) | none: the system puts its search field there |

`bar.item(.paste)` is the standard item wherever it is now (nil when the bar has none, or the app
removed it), `bar.index(of: .paste)` its index in its menu, to insert before or after it, retitle
it or replace it. `bar.main` is the menu bar itself.

```swift
static func install(in bar: AppMenuBar) {
  // Per-document undo instead of the responder chain's.
  if let undo = bar.index(of: .undo) {
    bar.edit.removeItem(at: undo)
    bar.edit.insertCommand("Undo", key: "z", enabled: { model.canUndo },
                           title: { model.canUndo ? "Undo \(model.undoName)" : "Undo" }, at: undo) { model.undo() }
  }
  bar.edit.insertCommand("Reply with Selection", key: "l", enabled: { model.chat != nil },
                         at: bar.index(of: .paste)! + 1) { model.reply() }
  bar.view.addCommand("Show Minimap", checked: { settings.showMinimap }) { settings.showMinimap.toggle() }

  let graph = bar.addMenu("Graph")
  graph.addDynamicSubmenu("Add to Workflow") {
    model.fittingNodes.map { node in AppMenuItem(node.title) { model.add(node) } }
  }

  // The open documents, ⌘1–⌘9, inline before the window list.
  bar.window.addItem(.separator())
  bar.window.addDynamicSection {
    model.openItems.prefix(9).enumerated().map { i, item in
      AppMenuItem(item.title, key: String(i + 1), checked: item == model.front) { model.show(item) }
    }
  }
}
```

**Live state.** `NSMenu.addCommand(_:key:modifiers:enabled:checked:title:action:)` and
`insertCommand(…at:action:)` return the item. `enabled`, `checked` and `title` are closures read
when the menu is validated (`NSMenuItemValidation`): when it opens, when one of its key equivalents
is pressed, when automation lists it. They are not stored, so the item follows the model with no
observation. A disabled item does nothing when chosen, and its key equivalent goes on to the window.

**Dynamic items.** `addDynamicSubmenu(_:items:)` adds a submenu whose items the closure returns,
built again each time it opens. `addDynamicSection(items:)` and `insertDynamicSection(at:items:)`
put such a run inline in an existing menu. The menu's delegate becomes the library's
(`NSMenuDelegate.menuNeedsUpdate`), which passes on to the delegate the menu had. The closure runs
when the menu opens and when AppKit looks for a key equivalent in it (each ⌘ key press), so keep it
cheap: a few dozen plain values. `AppMenuItem` is plain data: `title`, `key`, `modifiers`,
`enabled`, `checked`, `children` (a submenu), `isSeparator` (`.separator`), `action`;
`makeMenuItem()` builds it.

**Automation.** `native menus` lists the app's items as the user would see them on opening their
menu: dynamic submenus and sections built (and any menu delegate of the app's own updated),
`enabled`, `checked` and live titles validated, and the standard items validated against the key
window's responders (with no key window, Undo, Cut and Close Window are disabled). AppKit's own items (Writing Tools, Start Dictation)
are listed as they are, unpopulated and unvalidated, so the list doesn't change with the Mac's
settings. `native menu` with a path prepares each menu on the way the same way, and refuses an
item that is disabled now (`menu_disabled`). An `act` key with ⌘ or ⌃ finds the item it would choose the same way. A headless
session builds the same menu bar: `AutomationApp(scenes:configure:commands:menus:)` takes the
`AppMenuBar` closure, the same one as `run`'s (docs/Automation.md).

## Tests

`Tests/MetalGraphicsLibTests/RetainedApplicationTests.swift` (menus, live state, dynamic items,
settings, titles, minimum size, launch and hooks), `HeadlessAutomationTests`'
`testNativeMenusShowLiveStateAndDynamicItemsAndRefuseADisabledItem` (what `native` sees). Menus are
tested on `NSMenu` with no running app: `prepareAsOpening()` (package) does what opening one does.
`HeadlessApp` knows `.settings` (never launched, one window) and `minimumSize`, and takes
`Windows.setTitle`.
