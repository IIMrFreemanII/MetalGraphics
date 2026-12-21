import AppKit
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import Synchronization
import XCTest

@MainActor
final class RetainedApplicationTests: XCTestCase {
  private enum Page: String { case first, second }

  func testDocumentMayCancelClosingAndQuitting() throws {
    let app = NSApplication.shared
    let scene = RetainedScene("Document", id: "document") { _ in Text("Document") }
    var closeIDs: [String] = []
    var quitChecks = 0
    let session = RetainedApplication(scenes: [scene], shouldClose: {
      closeIDs.append($0)
      return false
    }, shouldQuit: {
      quitChecks += 1
      return false
    })
    let window = try XCTUnwrap(session.open(id: scene.id))
    window.performClose(nil)
    XCTAssertTrue(window.isVisible)
    XCTAssertEqual(closeIDs, [scene.id])
    XCTAssertEqual(session.applicationShouldTerminate(app), .terminateCancel)
    window.close()
    XCTAssertEqual(session.applicationShouldTerminate(app), .terminateNow)
    XCTAssertEqual(quitChecks, 1)
  }

  func testTranslucentWindowPlacesBackdropBehindMetalContent() async throws {
    _ = NSApplication.shared
    let scene = RetainedScene("Backdrop", id: "test", chrome: .translucent) { _ in Text("Visible") }
    let session = RetainedApplication(scenes: [scene])
    let window = try XCTUnwrap(session.open(id: scene.id))
    defer { window.close() }

    // Let AppKit finish installing the content view and its title bar.
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    let content = try XCTUnwrap(window.contentView as? RetainedLayerView)
    let siblings = try XCTUnwrap(content.superview).subviews
    let backdrop = try XCTUnwrap(siblings.firstIndex { $0 is NSVisualEffectView })
    let metal = try XCTUnwrap(siblings.firstIndex(of: content))
    XCTAssertLessThan(backdrop, metal)
  }

  func testTransparentWindowDrawsOverTheDesktopWithoutABackdrop() async throws {
    _ = NSApplication.shared
    let content = RetainedWindowContent(sceneID: "overlay", chrome: .transparent) { _ in Text("Over") }
    defer { content.close() }
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.contentView = content.view
    defer { panel.close() }
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    XCTAssertFalse(content.view.metalLayer.isOpaque)
    XCTAssertEqual(content.view.metalLayer.backgroundColor?.alpha, 0)
    let siblings = content.view.superview?.subviews ?? []
    XCTAssertFalse(siblings.contains { $0 is NSVisualEffectView }, "no blur behind an overlay")
    XCTAssertTrue(panel.styleMask.contains(.borderless) && !panel.styleMask.contains(.titled), "its frame is left as the app made it")
    XCTAssertTrue(WindowChrome.transparent.isSeeThrough && WindowChrome.translucent.isSeeThrough && !WindowChrome.standard.isSeeThrough)
  }

  func testNewWindowMenuRoutesToGroupScene() throws {
    let app = NSApplication.shared
    let originalMenus = (app.mainMenu, app.servicesMenu, app.windowsMenu)
    var opened: String?
    let originalOpener = Windows.setOpener { opened = $0 }
    defer {
      Windows.setOpener(originalOpener)
      (app.mainMenu, app.servicesMenu, app.windowsMenu) = originalMenus
    }

    let single = RetainedScene("Utility", id: "utility", kind: .single) { _ in Text("Utility") }
    let group = RetainedScene("Demos", id: "main") { _ in Text("Demos") }
    AppMenus.install(scenes: [single, group]) { _, _ in }
    let file = try XCTUnwrap(app.mainMenu?.item(withTitle: "File")?.submenu)
    let newWindow = try XCTUnwrap(file.item(withTitle: "New Window"))
    XCTAssertEqual(newWindow.keyEquivalent, "n")
    file.performActionForItem(at: file.index(of: newWindow))
    XCTAssertEqual(opened, group.id)

    AppMenus.install(scenes: [single]) { _, _ in }
    XCTAssertNil(app.mainMenu?.item(withTitle: "File")?.submenu?.item(withTitle: "New Window"))
  }

  func testGroupAndSingleWindowRestoration() throws {
    let app = NSApplication.shared
    let suite = "RetainedApplicationTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.set(true, forKey: "NSQuitAlwaysKeepsWindows")
    let previousStorage = UIStorage.defaults
    UIStorage.defaults = defaults
    defer {
      UIStorage.defaults = previousStorage
      defaults.removePersistentDomain(forName: suite)
    }

    let group = RetainedScene("Group \(suite)", id: "main") { _ in Text("Group") }
    let single = RetainedScene("Single \(suite)", id: "utility", kind: .single) { _ in Text("Utility") }
    let scenes = [group, single]
    let session = RetainedApplication(scenes: scenes, defaults: defaults)
    let first = try XCTUnwrap(session.open(id: group.id))
    let second = try XCTUnwrap(session.open(id: group.id))
    let utility = try XCTUnwrap(session.open(id: single.id))
    XCTAssertFalse(first === second)
    XCTAssertTrue(utility === session.open(id: single.id))
    XCTAssertNil(session.open(id: "unknown"))

    try self.withRenderer(in: first) { $0.scene.storage.set(Page.first, for: "page") }
    try self.withRenderer(in: second) { $0.scene.storage.set(Page.second, for: "page") }
    utility.close()
    session.saveWindows()
    first.close()
    second.close()

    let restored = RetainedApplication(scenes: scenes, defaults: defaults)
    restored.restoreWindows()
    let windows = app.windows.filter { $0.isVisible && $0.title == group.title }
    defer { for window in windows { window.close() } }
    XCTAssertEqual(windows.count, 2)
    XCTAssertFalse(app.windows.contains { $0.isVisible && $0.title == single.title })

    let values = Mutex<[String]>([])
    for window in windows {
      try self.withRenderer(in: window) { renderer in
        values.withLock { $0.append(renderer.scene.storage.encoded) }
      }
    }
    XCTAssertEqual(values.withLock { $0.sorted() }, [#"{"page":"first"}"#, #"{"page":"second"}"#])
  }

  // MARK: - The app shell: menus, settings, titles, launch, hooks

  /// Installs a menu bar for the test and puts back the app's menus after it.
  private func installMenus(_ scenes: [AppScene], _ customize: @MainActor (AppMenuBar) -> Void) -> AppMenuBar {
    let app = NSApplication.shared
    let original = (app.mainMenu, app.servicesMenu, app.windowsMenu, app.helpMenu)
    addTeardownBlock { @MainActor in (app.mainMenu, app.servicesMenu, app.windowsMenu, app.helpMenu) = original }
    return AppMenus.install(scenes: scenes, customize: customize)
  }

  func testMenuBarHandsOverEveryStandardMenuAndPlacesTheAppsOwnBeforeWindow() throws {
    let main = RetainedScene("Main", id: "main") { _ in Text("Main") }
    let settings = RetainedScene("Settings", id: "settings", kind: .settings) { _ in Text("Settings") }
    var opened: [String] = []
    let originalOpener = Windows.setOpener { opened.append($0) }
    defer { Windows.setOpener(originalOpener) }

    let bar = self.installMenus([main, settings]) { bar in
      bar.addMenu("Generate")
      bar.addMenu("Graph")
    }
    let app = NSApplication.shared
    XCTAssertTrue(app.mainMenu === bar.main)
    XCTAssertEqual(bar.main.items.map(\.title).dropFirst(), ["File", "Edit", "View", "Generate", "Graph", "Window", "Help"])
    XCTAssertTrue(app.helpMenu === bar.help && app.windowsMenu === bar.window)
    XCTAssertTrue(app.servicesMenu === bar.item(.services)?.submenu)
    for standard in AppMenuBar.StandardItem.allCases {
      XCTAssertNotNil(bar.item(standard), "\(standard)")
    }
    // Settings… sits as macOS places it: after About, before Services.
    let appTitles = bar.app.items.map { $0.isSeparatorItem ? "-" : $0.title }
    XCTAssertEqual(Array(appTitles.prefix(5)), ["About \(ProcessInfo.processInfo.processName)", "-", "Settings…", "-", "Services"])
    let settingsItem = try XCTUnwrap(bar.item(.settings))
    XCTAssertEqual(settingsItem.keyEquivalent, ",")
    bar.app.performActionForItem(at: try XCTUnwrap(bar.index(of: .settings)))
    XCTAssertEqual(opened, ["settings"])
    XCTAssertEqual(bar.edit.item(at: try XCTUnwrap(bar.index(of: .paste)))?.title, "Paste")
    XCTAssertEqual(bar.item(.undo)?.menu, bar.edit)

    // No settings scene, no Settings…; no group, no New Window.
    let single = RetainedScene("Utility", id: "utility", kind: .single) { _ in Text("Utility") }
    let plain = self.installMenus([single]) { _ in }
    XCTAssertNil(plain.item(.settings))
    XCTAssertNil(plain.item(.newWindow))
    XCTAssertEqual(plain.file.items.map(\.title), ["Close Window"])
  }

  func testTheAppReplacesAndInsertsAroundStandardItems() throws {
    let main = RetainedScene("Main", id: "main") { _ in Text("Main") }
    var log: [String] = []
    let bar = self.installMenus([main]) { bar in
      let undo = bar.index(of: .undo)!
      bar.edit.removeItem(at: undo)
      bar.edit.insertCommand("Undo", key: "z", at: undo) { log.append("undo") }
      bar.edit.insertCommand("Delete", key: "\u{8}", modifiers: [], at: bar.index(of: .paste)! + 1) { log.append("delete") }
      let new = bar.index(of: .newWindow)!
      bar.file.removeItem(at: new)
      bar.file.insertCommand("New Workflow", key: "n", at: new) { log.append("new") }
    }
    XCTAssertEqual(bar.edit.items.map(\.title).filter { !$0.isEmpty }, ["Undo", "Redo", "Cut", "Copy", "Paste", "Delete", "Select All"])
    XCTAssertNil(bar.item(.undo), "the app's own Undo replaced the standard one")
    XCTAssertEqual(bar.file.items.first?.title, "New Workflow")
    bar.edit.performActionForItem(at: 0)
    bar.file.performActionForItem(at: 0)
    XCTAssertEqual(log, ["undo", "new"])
  }

  func testTheEarlierMenusFormKeepsItsPlaces() throws {
    let main = RetainedScene("Main", id: "main") { _ in Text("Main") }
    let app = NSApplication.shared
    let original = (app.mainMenu, app.servicesMenu, app.windowsMenu, app.helpMenu)
    defer { (app.mainMenu, app.servicesMenu, app.windowsMenu, app.helpMenu) = original }
    AppMenus.install(scenes: [main]) { main, file in
      file.addCommand("Open…", key: "o") {}
      _ = main.addSubmenu("Stories")
    }
    let bar = try XCTUnwrap(app.mainMenu)
    XCTAssertEqual(bar.items.map(\.title).dropFirst(), ["File", "Edit", "Stories", "View", "Window", "Help"])
    let file = try XCTUnwrap(bar.item(withTitle: "File")?.submenu)
    XCTAssertEqual(file.items.map { $0.isSeparatorItem ? "-" : $0.title }, ["New Window", "Open…", "-", "Close Window"])
  }

  func testACommandReadsItsStateWhenTheMenuIsValidated() throws {
    _ = NSApplication.shared  // a menu item's action goes through it
    var canUndo = false
    var minimap = true
    var undone = 0
    let menu = NSMenu(title: "Edit")
    let undo = menu.addCommand(
      "Undo", key: "z", enabled: { canUndo }, title: { canUndo ? "Undo Move" : "Undo" }
    ) { undone += 1 }
    let toggle = menu.addCommand("Show Minimap", checked: { minimap }) { minimap.toggle() }
    menu.prepareAsOpening()
    XCTAssertFalse(undo.isEnabled)
    XCTAssertEqual(undo.title, "Undo")
    XCTAssertEqual(toggle.state, .on)
    // Chosen while disabled (automation, a test), it does nothing.
    menu.performActionForItem(at: 0)
    XCTAssertEqual(undone, 0)

    canUndo = true
    menu.performActionForItem(at: 1)
    menu.prepareAsOpening()
    XCTAssertTrue(undo.isEnabled)
    XCTAssertEqual(undo.title, "Undo Move")
    XCTAssertEqual(toggle.state, .off)
    menu.performActionForItem(at: 0)
    XCTAssertEqual(undone, 1)
  }

  func testDynamicSubmenusAndSectionsAreBuiltEachTimeTheyOpen() throws {
    _ = NSApplication.shared
    var documents = ["One", "Two"]
    var front = "Two"
    var shown: [String] = []
    let window = NSMenu(title: "Window")
    window.addCommand("Minimize", key: "m") {}
    window.addDynamicSection {
      documents.enumerated().map { i, title in
        AppMenuItem(title, key: String(i + 1), checked: title == front) { shown.append(title) }
      } + (documents.isEmpty ? [] : [.separator])
    }
    window.addCommand("Bring All to Front") {}
    let align = window.addDynamicSubmenu("Align") {
      [AppMenuItem("Left", enabled: !documents.isEmpty) {}, AppMenuItem("Nested", children: [AppMenuItem("Deep") {}])]
    }

    func titles(_ menu: NSMenu) -> [String] {
      menu.prepareAsOpening()
      return menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : $0.title }
    }
    XCTAssertEqual(titles(window), ["Minimize", "One", "Two", "-", "Bring All to Front", "Align"])
    let two = try XCTUnwrap(window.item(withTitle: "Two"))
    XCTAssertEqual(two.keyEquivalent, "2")
    XCTAssertEqual(two.state, .on)
    window.performActionForItem(at: window.index(of: two))
    XCTAssertEqual(shown, ["Two"])

    documents = ["One", "Two", "Three"]
    front = "One"
    XCTAssertEqual(titles(window), ["Minimize", "One", "Two", "Three", "-", "Bring All to Front", "Align"])
    XCTAssertEqual(window.item(withTitle: "One")?.state, .on)
    XCTAssertEqual(titles(align), ["Left", "Nested"])
    XCTAssertEqual(align.item(withTitle: "Nested")?.submenu?.items.map(\.title), ["Deep"])
    XCTAssertTrue(align.item(withTitle: "Left")?.isEnabled == true)

    documents = []
    XCTAssertEqual(titles(window), ["Minimize", "Bring All to Front", "Align"])
    _ = titles(align)
    XCTAssertFalse(align.item(withTitle: "Left")?.isEnabled == true)
  }

  func testADynamicSectionKeepsTheMenusOwnDelegate() throws {
    final class Delegate: NSObject, NSMenuDelegate {
      var updates = 0
      func menuNeedsUpdate(_ menu: NSMenu) { self.updates += 1 }
    }
    let delegate = Delegate()
    let menu = NSMenu(title: "View")
    menu.delegate = delegate
    menu.addDynamicSection { [AppMenuItem("Live") {}] }
    menu.prepareAsOpening()
    XCTAssertEqual(delegate.updates, 1)
    XCTAssertEqual(menu.items.filter { !$0.isHidden }.map(\.title), ["Live"])
  }

  func testTheSettingsSceneIsOneFixedWindowNeverRestored() throws {
    _ = NSApplication.shared
    let suite = "RetainedApplicationTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.set(true, forKey: "NSQuitAlwaysKeepsWindows")
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = RetainedScene("Settings \(suite)", id: "settings", kind: .settings, defaultSize: CGSize(width: 480, height: 320)) { _ in
      Text("Settings")
    }
    let main = RetainedScene("Main \(suite)", id: "main") { _ in Text("Main") }
    let session = RetainedApplication(scenes: [settings, main], defaults: defaults)
    let window = try XCTUnwrap(session.open(id: "settings"))
    XCTAssertTrue(window === session.open(id: "settings"), "one window")
    XCTAssertEqual(window.title, settings.title)
    XCTAssertFalse(window.styleMask.contains(.resizable))
    XCTAssertTrue(window.styleMask.contains(.closable))
    XCTAssertFalse(settings.isResizable)
    XCTAssertTrue(settings.withResizable(true).isResizable)
    session.saveWindows()
    window.close()

    let restored = RetainedApplication(scenes: [settings, main], defaults: defaults)
    restored.restoreWindows()
    let open = NSApplication.shared.windows.filter { $0.isVisible && $0.title.hasSuffix(suite) }
    defer { for window in open { window.close() } }
    XCTAssertEqual(open.map(\.title), [main.title], "not restored; the launch opens the main scene instead")

    // Only a settings scene: a launch opens nothing.
    let alone = RetainedApplication(scenes: [settings], defaults: try XCTUnwrap(UserDefaults(suiteName: suite + ".alone")))
    alone.restoreWindows()
    XCTAssertTrue(alone.windows(ofScene: "settings").isEmpty)
  }

  func testTheMinimumSizeHoldsForTheWindowAndAHeadlessResize() throws {
    _ = NSApplication.shared
    let scene = RetainedScene("Sized", id: "sized", defaultSize: CGSize(width: 900, height: 500)) { _ in Text("Sized") }
      .withMinimumSize(CGSize(width: 1000, height: 640))
    XCTAssertEqual(scene.withDefaultSize(CGSize(width: 10, height: 10)).minimumSize, CGSize(width: 1000, height: 640))
    let session = RetainedApplication(scenes: [scene])
    let window = try XCTUnwrap(session.open(id: scene.id))
    defer { window.close() }
    XCTAssertEqual(window.contentMinSize, CGSize(width: 1000, height: 640))
    XCTAssertEqual(window.contentRect(forFrameRect: window.frame).size, CGSize(width: 1000, height: 640), "a default size below it grows")

    let headless = HeadlessApp(scenes: [scene])
    defer { headless.close() }
    let opened = try XCTUnwrap(headless.launch())
    XCTAssertEqual(opened.size, float2(1000, 640))
    opened.resize(to: float2(400, 900))
    XCTAssertEqual(opened.size, float2(1000, 900))
  }

  func testATitleSetFromAnyThreadReachesEveryWindowOfItsScene() throws {
    _ = NSApplication.shared
    let main = RetainedScene("Main", id: "main") { _ in Text("Main") }
    let other = RetainedScene("Other", id: "other") { _ in Text("Other") }
    let session = RetainedApplication(scenes: [main, other])
    let previousOpener = Windows.setOpener(nil)
    let previousHandler = Windows.setTitleHandler(nil)
    let previousTitles = Windows.titles
    defer {
      Windows.setOpener(previousOpener)
      Windows.setTitleHandler(previousHandler)
      Windows.titles = previousTitles
    }
    session.installHandlers()
    let first = try XCTUnwrap(session.open(id: "main"))
    let unrelated = try XCTUnwrap(session.open(id: "other"))
    defer { first.close(); unrelated.close() }

    Windows.setTitle("Workflow", edited: true, for: "main")
    XCTAssertEqual(first.title, "Workflow")
    XCTAssertTrue(first.isDocumentEdited)
    XCTAssertEqual(unrelated.title, "Other")

    let done = expectation(description: "posted to main")
    DispatchQueue.global().async {
      Windows.setTitle("Saved", for: "main")
      DispatchQueue.main.async { done.fulfill() }
    }
    wait(for: [done], timeout: 5)
    XCTAssertEqual(first.title, "Saved")
    XCTAssertFalse(first.isDocumentEdited)
    XCTAssertEqual(Windows.title(for: "main"), WindowTitle(title: "Saved"))
    let later = try XCTUnwrap(session.open(id: "main"))
    defer { later.close() }
    XCTAssertEqual(later.title, "Saved", "a window opened later takes it too")
  }

  func testAHeadlessAppKnowsSettingsAndTitles() throws {
    let settings = RetainedScene("Settings", id: "settings", kind: .settings) { _ in Text("Settings") }
    let main = RetainedScene("Main", id: "main", kind: .single) { _ in Text("Main") }
    let app = HeadlessApp(scenes: [settings, main])
    defer { app.close() }
    XCTAssertEqual(app.launch()?.sceneID, "main", "the launch never opens settings")
    let first = app.open(id: "settings")
    XCTAssertTrue(first === app.open(id: "settings"))
    Windows.setTitle("Draft", edited: true, for: "main")
    let window = try XCTUnwrap(app.window("main"))
    XCTAssertEqual(window.title, "Draft")
    XCTAssertTrue(window.isEdited)
    app.close()
    XCTAssertNil(Windows.title(for: "main"), "the app's titles go with it")
  }

  func testLaunchOptionsAndHooksRunInOrder() throws {
    let app = NSApplication.shared
    let main = RetainedScene("Hooks", id: "hooks") { _ in Text("Hooks") }
    var log: [String] = []
    let session = RetainedApplication(
      scenes: [main], defaults: try XCTUnwrap(UserDefaults(suiteName: "RetainedApplicationTests.hooks.\(UUID().uuidString)")),
      launch: .headless, terminatesAfterLastWindowClosed: false,
      hooks: .init(
        willFinishLaunching: { log.append("will") },
        didFinishLaunching: { log.append("did \(app.windows.filter { $0.isVisible && $0.title == "Hooks" }.count)") },
        willTerminate: { log.append("terminate") }))
    session.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
    session.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    session.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    XCTAssertEqual(log, ["will", "did 0", "terminate"], "no window at a .headless launch")
    XCTAssertFalse(session.applicationShouldTerminateAfterLastWindowClosed(app))
    XCTAssertFalse(session.responds(to: NSSelectorFromString("application:openURLs:")), "no openURLs: AppKit keeps the command line to itself")

    var urls: [URL] = []
    let opener = RetainedApplication(scenes: [main], hooks: .init(openURLs: { urls += $0 }))
    XCTAssertTrue(opener.responds(to: NSSelectorFromString("application:openURLs:")))
    opener.application(app, open: [URL(fileURLWithPath: "/tmp/a.json")])
    XCTAssertEqual(urls.map(\.path), ["/tmp/a.json"])
    XCTAssertTrue(RetainedApplication(scenes: [main]).applicationShouldTerminateAfterLastWindowClosed(app))
    XCTAssertEqual(AppLaunch.headless, AppLaunch(opensWindows: false, isAccessory: true))
  }

  private func withRenderer(in window: NSWindow, _ work: @escaping @Sendable (RootViewRenderer) -> Void) throws {
    let handle = try XCTUnwrap((window.contentView as? RetainedLayerView)?.handle)
    let done = expectation(description: "Window thread")
    handle.post { renderer in
      work(renderer)
      done.fulfill()
    }
    wait(for: [done], timeout: 5)
  }
}
