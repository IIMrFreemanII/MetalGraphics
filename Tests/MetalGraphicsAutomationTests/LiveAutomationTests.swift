import AppKit
import MetalGraphicsLib
@testable import MetalGraphicsAutomation
import XCTest

@MainActor final class LiveAutomationTests: XCTestCase {
  /// `inProcess` makes a live backend of its own on its first call; the app's commands that
  /// settle outside its requests must not start waiting on the windows because of it.
  func testInProcessBackendDoesNotMakeLaterSettlesWait() async throws {
    _ = NSApplication.shared
    let content = RetainedWindowContent(sceneID: "automation-in-process") { _ in Text("In process") }
    let window = NSWindow(contentRect: NSRect(x: 20, y: 20, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content.view
    window.orderFront(nil)
    final class Count: @unchecked Sendable { var value = 0 }
    let settled = Count()
    AutomationHost.settleForTesting = { settled.value += 1 }
    defer { AutomationHost.settleForTesting = nil; content.close(); window.close() }
    XCTAssertFalse(AutomationHost.settlesLive)
    let listed = await AutomationHost.inProcess(["op": "windows"])
    XCTAssertTrue(listed["windows"].array?.contains { $0["scene"].string == "automation-in-process" } == true, "\(listed)")
    XCTAssertFalse(AutomationHost.settlesLive, "The in-process backend serves only its own requests.")
    await AutomationHost.settle()
    XCTAssertEqual(settled.value, 1, "Outside an in-process request, settle is what it was before one.")
    // Its requests still wait on the windows as a live session's do.
    let idle = await AutomationHost.inProcess(["op": "wait", "until": ["idle": true, "timeout": 2]])
    XCTAssertEqual(idle["satisfied"], true, "\(idle)")
  }

  func testLiveWindowInputCaptureAndStableIdentity() async throws {
    _ = NSApplication.shared
    let content = RetainedWindowContent(sceneID: "automation-live-test") { _ in
      let field = TextField("Name", text: "", prompt: "Name")
      field.onTextChange = { [weak field] text in
        if let field, let context = field.context { field.setText(text, context) }
      }
      return VStack(spacing: 12) { field; Text("Live capture") }
    }
    let window = NSWindow(contentRect: NSRect(x: 20, y: 20, width: 320, height: 200), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Automation test"
    window.contentView = content.view
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); content.close(); window.close() }
    let backend = LiveAutomation()
    let discovered = try await backend.execute(["op": "windows"])
    let row = try XCTUnwrap(discovered["windows"].array?.first { $0["scene"].string == "automation-live-test" })
    let id = try XCTUnwrap(row["id"].string)
    let typed = try await backend.execute(["op": "act", "window": .string(id), "action": "type", "label": "Name", "text": "First"])
    XCTAssertEqual(typed["completion"], "input")
    _ = try await backend.execute(["op": "assert", "window": .string(id), "label": "Name", "expected": ["value": "First", "focused": true]])
    _ = try await backend.execute(["op": "act", "window": .string(id), "action": "key", "key": "a", "modifiers": ["command"]])
    _ = try await backend.execute(["op": "act", "window": .string(id), "action": "type", "text": "Replacement", "wait": "gpu"])
    _ = try await backend.execute(["op": "assert", "window": .string(id), "label": "Name", "expected": ["value": "Replacement"]])
    let inspect = try await backend.execute(["op": "inspect", "window": .string(id), "type": "TextField"])
    let element = try XCTUnwrap(inspect["elements"].array?.first?["id"].string)
    let capture = try await backend.execute(["op": "capture", "window": .string(id)])
    XCTAssertEqual(capture["completion"], "gpu")
    XCTAssertGreaterThanOrEqual(capture["revision"].number ?? 0, typed["revision"].number ?? 0)
    XCTAssertGreaterThanOrEqual(capture["width"].number ?? 0, 320)
    XCTAssertNotNil(Data(base64Encoded: try XCTUnwrap(capture["image"].string)))
    let again = try await backend.execute(["op": "inspect", "window": .string(id), "type": "TextField"])
    XCTAssertEqual(again["elements"].array?.first?["id"].string, element)
    _ = try await backend.execute(["op": "window", "window": .string(id), "action": "resize", "size": [400, 240]])
    let resized = try await backend.execute(["op": "capture", "window": .string(id)])
    XCTAssertGreaterThan(resized["width"].number ?? 0, capture["width"].number ?? 0)
    content.close()
    do {
      _ = try await backend.execute(["op": "inspect", "window": .string(id)])
      XCTFail("Closed window must fail")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "window_not_found") }
  }

  /// An app in the background has no key window, so its trees are not key: a right click on a
  /// canvas opens nothing for a real event. Automation acts as a click would, on the key window.
  func testActingOnAWindowThatIsNotKeyActsAsOnTheKeyWindow() async throws {
    _ = NSApplication.shared
    final class Targets: @unchecked Sendable { var list: [NodeGraphMenuTarget] = [] }
    let targets = Targets()
    let content = RetainedWindowContent(sceneID: "automation-not-key") { _ in
      let graph = NodeGraph("Canvas", nodes: [NodeGraphNode("a", at: SIMD2(40, 40), NodeCardContent(title: "Card"))], links: [])
      graph.menu = { target, _ in
        targets.list.append(target)
        return [MenuItem("Add Node…") {}]
      }
      return graph.frame(width: 480, height: 320)
    }
    let window = NSWindow(contentRect: NSRect(x: 20, y: 20, width: 480, height: 320), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content.view
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); content.close(); window.close() }
    // As when the app is not active: the tree heard its window resign key.
    content.view.windowDidResignKey()
    let backend = LiveAutomation()
    let windows = try await backend.execute(["op": "windows"])
    let id = try XCTUnwrap(windows["windows"].array?.first { $0["scene"].string == "automation-not-key" }?["id"].string)
    _ = try await backend.execute(["op": "act", "window": .string(id), "action": "click", "button": "right", "point": [400, 260]])
    XCTAssertEqual(targets.list, [.canvas], "the canvas's menu opened for the right click")
    let items = try await backend.execute(["op": "inspect", "window": .string(id), "type": "MenuItem"])
    XCTAssertEqual(items["total"], 1)
  }

  func testManagedSaveModalReturnsChosenURL() throws {
    _ = NSApplication.shared
    let panel = NSSavePanel()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("automation-save-" + UUID().uuidString + ".txt")
    var answered = false
    let acceptance = Timer(timeInterval: 0.01, repeats: true) { _ in
      MainActor.assumeIsolated {
        guard !answered, NSApp.modalWindow === panel else { return }
        do {
          _ = try NativeAutomation.execute(["action": "dialog", "dialog": .string("native-\(panel.windowNumber)"), "response": "accept", "path": .string(url.path)])
          answered = true
        } catch { XCTFail("\(error)"); panel.cancel(nil) }
      }
    }
    let timeout = Timer(timeInterval: 3, repeats: false) { _ in MainActor.assumeIsolated { panel.cancel(nil) } }
    RunLoop.main.add(acceptance, forMode: .common)
    RunLoop.main.add(timeout, forMode: .common)
    defer { acceptance.invalidate(); timeout.invalidate() }
    let result = AutomationFileDialogs.runModal(panel)
    XCTAssertTrue(answered)
    XCTAssertEqual(result?.standardizedFileURL, url.standardizedFileURL)
  }

  func testNativeFilePanelChoosesURL() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 30, y: 30, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("automation-" + UUID().uuidString + ".txt")
    try Data("fixture".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url); window.close() }
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    let finished = expectation(description: "Open panel accepted")
    AutomationFileDialogs.begin(panel, for: window) { urls in
      XCTAssertEqual(urls?.first?.standardizedFileURL, url.standardizedFileURL)
      finished.fulfill()
    }
    let backend = LiveAutomation()
    let dialogs = try await backend.execute(["op": "native", "action": "dialogs"])
    let dialog = try XCTUnwrap(dialogs["dialogs"].array?.first)
    XCTAssertEqual(dialog["kind"], "open")
    _ = try await backend.execute(["op": "native", "action": "dialog", "dialog": dialog["id"], "response": "accept", "path": .string(url.path)])
    await fulfillment(of: [finished], timeout: 4)
    if window.attachedSheet != nil { panel.cancel(nil) }
  }

  func testAShortcutKeyRunsItsEnabledMenuItemAndOtherwiseReachesTheWindow() async throws {
    _ = NSApplication.shared
    let seen = KeySink()
    let content = RetainedWindowContent(sceneID: "automation-shortcut-test") { _ in
      Text("Shortcuts").onKeyPress(phases: [.down]) { press in
        seen.keys.append(String(press.key.character))
        return .handled
      }
    }
    let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content.view
    window.makeKeyAndOrderFront(nil)
    let previous = NSApp.mainMenu
    let target = ShortcutFixture()
    let bar = NSMenu(title: "Main")
    let file = NSMenu(title: "File")
    let run = NSMenuItem(title: "Run", action: #selector(ShortcutFixture.run(_:)), keyEquivalent: "k")
    let shifted = NSMenuItem(title: "Run All", action: #selector(ShortcutFixture.runAll(_:)), keyEquivalent: "K")
    let off = NSMenuItem(title: "Off", action: #selector(ShortcutFixture.off(_:)), keyEquivalent: "j")
    for item in [run, shifted, off] { item.target = target; file.addItem(item) }
    let holder = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
    holder.submenu = file
    bar.addItem(holder)
    NSApp.mainMenu = bar
    defer { NSApp.mainMenu = previous; window.orderOut(nil); content.close(); window.close() }
    let backend = LiveAutomation()
    let windows = try await backend.execute(["op": "windows"])
    let id = try XCTUnwrap(windows["windows"].array?.first { $0["scene"].string == "automation-shortcut-test" }?["id"])

    let ran = expectation(description: "⌘K ran File > Run")
    target.ran = { ran.fulfill() }
    let result = try await backend.execute(["op": "act", "window": id, "action": "key", "key": "k", "modifiers": ["command"]])
    XCTAssertEqual(result["menu"], ["File", "Run"])
    await fulfillment(of: [ran], timeout: 3)
    // A capital key equivalent means shift.
    let all = try await backend.execute(["op": "act", "window": id, "action": "key", "key": "k", "modifiers": ["command", "shift"]])
    XCTAssertEqual(all["menu"], ["File", "Run All"])
    // A disabled item lets the key through to the window, as AppKit does; so does menu: false.
    let passed = try await backend.execute(["op": "act", "window": id, "action": "key", "key": "j", "modifiers": ["command"]])
    XCTAssertEqual(passed["menu"], .null)
    _ = try await backend.execute(["op": "act", "window": id, "action": "key", "key": "k", "modifiers": ["command"], "menu": false])
    XCTAssertEqual(seen.keys, ["j", "k"])
    XCTAssertEqual(target.runs, 1)
  }

  func testNativeMenuOpensAndCancelsSheet() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 30, y: 30, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    let previous = NSApp.mainMenu
    let target = NativeMenuFixture(window: window)
    let menu = NSMenu(title: "Test")
    let item = NSMenuItem(title: "Test Alert", action: #selector(NativeMenuFixture.showAlert(_:)), keyEquivalent: "")
    item.target = target
    menu.addItem(item)
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = previous; window.close() }
    let backend = LiveAutomation()
    let appeared = expectation(description: "Native menu handler ran")
    target.appeared = { appeared.fulfill() }
    let queued = try await backend.execute(["op": "native", "action": "menu", "path": ["Test Alert"]])
    XCTAssertEqual(queued["queued"], true)
    await fulfillment(of: [appeared], timeout: 3)
    let dialogs = try await backend.execute(["op": "native", "action": "dialogs"])
    let dialog = try XCTUnwrap(dialogs["dialogs"].array?.first)
    XCTAssertEqual(dialog["kind"], "alert")
    let dismissed = expectation(description: "Alert was cancelled")
    target.dismissed = { dismissed.fulfill() }
    _ = try await backend.execute(["op": "native", "action": "dialog", "dialog": dialog["id"], "response": "cancel"])
    await fulfillment(of: [dismissed], timeout: 3)
  }
}

@MainActor private final class NativeMenuFixture: NSObject {
  let window: NSWindow
  var appeared: (() -> Void)?
  var dismissed: (() -> Void)?
  init(window: NSWindow) { self.window = window }
  @objc func showAlert(_ sender: Any?) {
    let alert = NSAlert()
    alert.messageText = "Automation alert"
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { [self] _ in dismissed?() }
    appeared?()
  }
}

@MainActor private final class ShortcutFixture: NSObject, NSMenuItemValidation {
  var ran: (() -> Void)?
  var runs = 0
  @objc func run(_ sender: Any?) { runs += 1; ran?() }
  @objc func runAll(_ sender: Any?) {}
  @objc func off(_ sender: Any?) {}
  func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(off(_:)) }
}

private final class KeySink: @unchecked Sendable {
  var keys: [String] = []
}
