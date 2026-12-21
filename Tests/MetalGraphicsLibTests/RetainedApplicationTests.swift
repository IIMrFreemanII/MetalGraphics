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
