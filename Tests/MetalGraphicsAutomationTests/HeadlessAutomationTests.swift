import AppKit
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import MetalGraphicsAutomation
import XCTest

private final class Fixture: @unchecked Sendable {
  var clicks = 0
  var field: TextField?
  func scene() -> RetainedScene {
    RetainedScene("Fixture", id: "main", defaultSize: CGSize(width: 320, height: 240)) { [self] _ in
      let field = TextField("Name", text: "", prompt: "Name")
      self.field = field
      field.onTextChange = { [weak field] text in
        if let field, let context = field.context { field.setText(text, context) }
      }
      return VStack(spacing: 12) {
        Button("Count") { self.clicks += 1 }
        Button("Duplicate") {}
        Button("Duplicate") {}
        field
        Text("Capture me")
      }
    }
  }
}

private final class DragFixture: @unchecked Sendable {
  var slider: Slider?
  var values: [Double] = []

  func scene() -> RetainedScene {
    RetainedScene("Drag", id: "drag", defaultSize: CGSize(width: 320, height: 120)) { [self] _ in
      let slider = Slider(value: 0.0)
      self.slider = slider
      slider.onValueChange = { [weak self, weak slider] value in
        self?.values.append(value)
        if let slider, let context = slider.context { slider.setValue(value, context) }
      }
      return slider
    }
  }
}

/// A label that counts double clicks, and one that counts single ones.
private final class DoubleClickFixture: @unchecked Sendable {
  var doubles = 0
  var singles = 0
  func scene() -> RetainedScene {
    RetainedScene("Clicks", id: "clicks", defaultSize: CGSize(width: 320, height: 120)) { [self] _ in
      VStack(spacing: 12) {
        Text("Twice").frame(width: 120, height: 32).onTapGesture(count: 2) { self.doubles += 1 }
        Text("Once").frame(width: 120, height: 32).onTapGesture { self.singles += 1 }
      }
    }
  }
}

/// Rows that each have a "Delete": two plain rows and a list row.
private final class RowsFixture: @unchecked Sendable {
  var deleted: [String] = []
  func scene() -> RetainedScene {
    RetainedScene("Rows", id: "rows", defaultSize: CGSize(width: 320, height: 240)) { [self] _ in
      VStack(spacing: 8) {
        HStack(spacing: 8) { Text("Milk"); Button("Delete") { self.deleted.append("Milk") } }
        HStack(spacing: 8) { Text("Eggs"); Button("Delete") { self.deleted.append("Eggs") } }
        ListRow("Bread", selected: false, height: 28, spacing: 8, content: { Button("Delete") { self.deleted.append("Bread") } })
      }
    }
  }
}

@MainActor final class HeadlessAutomationTests: XCTestCase {
  func testApplicationRevisionIsNotOverwrittenByTransportMetadata() throws {
    let app = HeadlessApp(scenes: [Fixture().scene()])
    defer { app.close() }
    app.launch()
    let backend = HeadlessAutomation(app: app)
    let result = backend.completeCommand(["revision": 42, "documentID": "scene"])
    XCTAssertEqual(result["revision"], 42)
    XCTAssertEqual(result["automationRevision"], 1)
    XCTAssertEqual(result["documentID"], "scene")
  }

  func testDragDefersDrawingButPreservesEveryInputAndFinalPixels() async throws {
    func run(automated: Bool, settleFrames: Int = 120) async throws -> (values: [Double], pixels: Data, renders: Int) {
      let fixture = DragFixture()
      let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
      defer { app.close() }
      let window = try XCTUnwrap(app.launch())
      app.settle()
      let track = try XCTUnwrap(window.first(SliderTrack.self))
      let bounds = HeadlessRect(origin: track.position, size: track.size)
      let from = bounds.origin + float2(12, bounds.size.y / 2)
      let to = bounds.origin + float2(bounds.size.x - 12, bounds.size.y / 2)
      let renders = window.renders
      if automated {
        let backend = HeadlessAutomation(app: app)
        let result = try await backend.execute([
          "op": "act", "action": "drag", "steps": 24, "wait": "gpu",
          "settleFrames": .number(Double(settleFrames)),
          "point": [.number(Double(from.x)), .number(Double(from.y))],
          "to": [.number(Double(to.x)), .number(Double(to.y))],
        ])
        XCTAssertEqual(result["completion"], "gpu")
        XCTAssertEqual(result["settled"], .bool(settleFrames > 0))
      } else {
        window.drag(from: from, to: to, steps: 24)
        app.settle()
      }
      XCTAssertTrue(app.isIdle)
      return (fixture.values, window.snapshot().dataProvider!.data! as Data, window.renders - renders)
    }

    let eager = try await run(automated: false)
    let deferred = try await run(automated: true)
    XCTAssertGreaterThan(eager.values.count, 20, "Exercise many distinct drag updates")
    XCTAssertEqual(deferred.values, eager.values, "No intermediate handler delivery may be skipped")
    XCTAssertEqual(deferred.pixels, eager.pixels, "GPU completion must show the identical final state")
    XCTAssertLessThan(deferred.renders, eager.renders / 2)
    XCTAssertGreaterThan(deferred.renders, 0, "The final state must actually render")
    let captureOnly = try await run(automated: true, settleFrames: 0)
    XCTAssertEqual(captureOnly.values, eager.values)
    XCTAssertEqual(captureOnly.pixels, eager.pixels, "GPU completion flushes paint even with settling disabled")
    XCTAssertEqual(captureOnly.renders, 1)
  }

  func testSessionsRestoreAndIsolateDefaults() async throws {
    let original = UIStorage.defaults
    let key = "AutomationTests.\(UUID().uuidString)"
    let first = HeadlessApp(scenes: [Fixture().scene()], pixelsPerPoint: 1)
    first.launch()
    UIStorage.defaults.set("private", forKey: key)
    XCTAssertNil(original.string(forKey: key))
    let backend = HeadlessAutomation(app: first)
    _ = try await backend.execute(["op": "close"])
    XCTAssertTrue(UIStorage.defaults === original)
    let second = HeadlessApp(scenes: [Fixture().scene()], pixelsPerPoint: 1)
    defer { second.close() }
    XCTAssertNil(UIStorage.defaults.string(forKey: key))
    XCTAssertEqual(second.now, 0)
  }

  func testWindowLifecycleRequiresUnambiguousIdentity() async throws {
    let app = HeadlessApp(scenes: [Fixture().scene()], pixelsPerPoint: 1)
    defer { app.close() }
    let first = try XCTUnwrap(app.launch())
    let backend = HeadlessAutomation(app: app)
    let opened = try await backend.execute(["op": "window", "action": "open", "scene": "main"])
    let id = try XCTUnwrap(opened["window"].string)
    XCTAssertEqual(app.windows.count, 2)
    do { _ = try await backend.execute(["op": "inspect", "window": "main"]); XCTFail("Ambiguous scene accepted") }
    catch let error as AutomationError { XCTAssertEqual(error.code, "ambiguous_window") }
    _ = try await backend.execute(["op": "window", "action": "resize", "window": .string(id), "size": [400, 300]])
    XCTAssertEqual(app.windows.last?.size, float2(400, 300))
    _ = try await backend.execute(["op": "window", "action": "close", "window": .string(id)])
    XCTAssertEqual(app.windows.count, 1)
    XCTAssertTrue(app.windows[0] === first)
    do { _ = try await backend.execute(["op": "inspect", "window": .string(id)]); XCTFail("Closed window accepted") }
    catch let error as AutomationError { XCTAssertEqual(error.code, "window_not_found") }
  }

  func testStableIDsRealClickAndStaleDetection() async throws {
    let fixture = Fixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    app.settle()
    let backend = HeadlessAutomation(app: app)
    let query: AutomationValue = ["op": "inspect", "type": "Button", "label": "Count"]
    let first = try await backend.execute(query)
    let id = try XCTUnwrap(first["elements"].array?.first?["id"].string)
    let again = try await backend.execute(query)
    XCTAssertEqual(again["elements"].array?.first?["id"].string, id)
    _ = try await backend.execute(["op": "act", "action": "click", "element": .string(id)])
    XCTAssertEqual(fixture.clicks, 1)
    window.perform { window.root.setChild(Text("Replacement"), window.context) }
    app.step()
    do {
      _ = try await backend.execute(["op": "act", "action": "click", "element": .string(id)])
      XCTFail("Removed ID must be rejected")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "stale_element") }
  }

  func testClickCountMakesADoubleClick() async throws {
    let fixture = DoubleClickFixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Twice"])
    XCTAssertEqual(fixture.doubles, 0, "one click is no double click")
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Twice", "count": 2])
    XCTAssertEqual(fixture.doubles, 1)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Once", "count": 1])
    XCTAssertEqual(fixture.singles, 1)
    do {
      _ = try await backend.execute(["op": "act", "action": "click", "label": "Twice", "count": 4])
      XCTFail("expected invalid_argument")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_argument") }
  }

  func testTrackpadGesturesAreRealInput() async throws {
    let scene = RetainedScene("Trackpad", id: "trackpad", defaultSize: CGSize(width: 200, height: 160)) { _ in
      ScrollView(.vertical) { Rectangle(.black).frame(width: 100, height: 800) }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    let scroller = try XCTUnwrap(app.launch()?.first(ScrollView.self))
    let backend = HeadlessAutomation(app: app)
    // Content follows the fingers: up, and the rows below come in.
    _ = try await backend.execute(["op": "act", "action": "swipe", "point": [100, 80], "delta": [0, -60], "steps": 3])
    XCTAssertEqual(scroller.offset.y, 60, accuracy: 0.01)
    let refused: [AutomationValue] = [["amount": .null], ["amount": 40]]
    for arguments in refused {
      do {
        _ = try await backend.execute(["op": "act", "action": "pinch", "point": [100, 80], "amount": arguments["amount"]])
        XCTFail("an amount is needed")
      } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_argument") }
    }
    _ = try await backend.execute(["op": "act", "action": "pinch", "point": [100, 80], "amount": 0.5])
    _ = try await backend.execute(["op": "act", "action": "smartZoom", "point": [100, 80]])
    XCTAssertEqual(scroller.offset.y, 60, accuracy: 0.01)
  }

  func testAmbiguousLabelsAndBatchStopsAtFailure() async throws {
    let fixture = Fixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    let result = try await backend.execute(["op": "batch", "actions": [
      ["op": "act", "action": "click", "label": "Count"],
      ["op": "act", "action": "click", "label": "Duplicate"],
      ["op": "act", "action": "click", "label": "Count"],
    ]])
    XCTAssertEqual(result["completed"], false)
    XCTAssertEqual(result["failedIndex"], 1)
    XCTAssertEqual(result["error"]["code"], "ambiguous_element")
    XCTAssertEqual(result["error"]["details"].array?.count, 2)
    XCTAssertEqual(fixture.clicks, 1)
  }

  func testWithinPicksTheOneBesideALabelWhereEveryRowHasOne() async throws {
    let fixture = RowsFixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    do {
      _ = try await backend.execute(["op": "act", "action": "click", "label": "Delete"])
      XCTFail("expected ambiguous_element")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "ambiguous_element")
      XCTAssertTrue(error.message.contains("within"), "the error says how to pick one: \(error.message)")
    }
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Delete", "within": "Eggs"])
    XCTAssertEqual(fixture.deleted, ["Eggs"])
    // A list row named "Bread" is around its own button.
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Delete", "within": "Bread"])
    XCTAssertEqual(fixture.deleted, ["Eggs", "Bread"])
    let milk = try await backend.execute(["op": "inspect", "label": "Delete", "within": "Milk", "type": "Button"])
    XCTAssertEqual(milk["total"], 1)
    let asserted = try await backend.execute(["op": "assert", "label": "Delete", "within": "Milk", "expected": ["enabled": true]])
    XCTAssertEqual(asserted["passed"], true)
    do {
      _ = try await backend.execute(["op": "act", "action": "click", "label": "Delete", "within": "Butter"])
      XCTFail("expected element_not_found")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "element_not_found")
    }
  }

  func testAnIconIsLabelledByItsTooltipAndWinsOverTheSameText() async throws {
    let fixture = Fixture()
    let scene = RetainedScene("Icons", id: "icons", defaultSize: CGSize(width: 320, height: 120)) { _ in
      VStack(spacing: 12) {
        Text("Layers")
        Image(icon: .layers).onTapGesture { fixture.clicks += 1 }.help("Layers")
        // Content with text of its own keeps that text: the tooltip is no second label.
        Button("Save") {}.help("Save the scene")
      }
    }
    let app = HeadlessApp(scenes: [scene], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Layers"])
    XCTAssertEqual(fixture.clicks, 1)
    let saved = try await backend.execute(["op": "inspect", "label": "Save the scene"])
    XCTAssertEqual(saved["total"], 0)
  }

  /// ⇧ and ⌥ type what they do on a US keyboard, as a real key press does; ⌘ and plain keys
  /// type the key.
  func testAKeyTypesWhatItsModifiersMake() async throws {
    XCTAssertEqual(HeadlessWindow.typedCharacters(for: "1", modifiers: .option), "\u{A1}")
    XCTAssertEqual(HeadlessWindow.typedCharacters(for: "1", modifiers: .shift), "!")
    XCTAssertEqual(HeadlessWindow.typedCharacters(for: "a", modifiers: .shift), "A")
    XCTAssertEqual(HeadlessWindow.typedCharacters(for: "a", modifiers: [.command, .shift]), "A")
    XCTAssertEqual(HeadlessWindow.typedCharacters(for: "e", modifiers: .option), "\u{B4}", "a dead key types its accent")
    XCTAssertEqual(HeadlessWindow.typedCharacters(for: "a", modifiers: .command), "a")
    XCTAssertEqual(HeadlessWindow.typedCharacters(for: .upArrow, modifiers: .option), String(KeyEquivalent.upArrow.character))

    let fixture = Fixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Name"])
    _ = try await backend.execute(["op": "act", "action": "key", "key": "1", "modifiers": ["option"]])
    _ = try await backend.execute(["op": "act", "action": "key", "key": "1", "modifiers": ["shift"]])
    XCTAssertEqual(fixture.field?.text, "\u{A1}!")
  }

  /// A segment and a list row say whether they are selected, and `changes` says when that
  /// changes; a slider captioned beside it is named by its accessibility label.
  func testSelectedStateAndAccessibilityLabels() async throws {
    let scene = RetainedScene("Picker", id: "picker", defaultSize: CGSize(width: 320, height: 160)) { _ in
      let picker = Picker("", selection: "a", onSelectionChange: { _ in }) {
        Text("Apples").tag("a")
        Text("Pears").tag("b")
      }.pickerStyle(.segmented)
      picker.onSelectionChange = { [unowned picker] tag in
        if let context = picker.context, let value = tag.base as? String { picker.setSelection(value, context) }
      }
      return VStack(spacing: 12) {
        picker
        HStack(spacing: 8) {
          Text("Volume")
          Slider("", value: 0.5).accessibilityLabel("Volume level")
        }
      }
    }
    let app = HeadlessApp(scenes: [scene], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    let pears = try await backend.execute(["op": "inspect", "label": "Pears", "type": "HittableView"])
    XCTAssertEqual(pears["elements"].array?.first?["selected"], false)
    let before = backend.snapshots()
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Pears"])
    let changes = before.changes(to: backend.snapshots())
    let changed = changes["changed"].array ?? []
    XCTAssertTrue(changed.contains { $0["label"] == "Pears" && $0["changed"]["selected"] == ["from": false, "to": true] }, "\(changes)")
    XCTAssertTrue(changed.contains { $0["label"] == "Apples" && $0["selected"] == false }, "\(changes)")
    let slider = try await backend.execute(["op": "inspect", "label": "Volume level"])
    XCTAssertEqual(slider["elements"].array?.first?["type"], "Slider")
    let audit = try await backend.execute(["op": "audit", "kinds": ["unlabeled"]])
    XCTAssertEqual(audit["total"], 0)
  }

  func testAShortcutKeyRunsItsMenuItemAndWaitsForIt() async throws {
    _ = NSApplication.shared
    let fixture = Fixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let previous = NSApp.mainMenu
    defer { NSApp.mainMenu = previous }
    let bar = NSMenu(title: "Main")
    let file = NSMenu(title: "File")
    file.addCommand("Count", key: "k") { fixture.clicks += 10 }
    file.addItem(.separator())
    file.addCommand("Reset") { fixture.clicks = 0 }
    let holder = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
    holder.submenu = file
    bar.addItem(holder)
    NSApp.mainMenu = bar
    let backend = HeadlessAutomation(app: app)

    let result = try await backend.execute(["op": "act", "action": "key", "key": "k", "modifiers": ["command"]])
    XCTAssertEqual(result["menu"], ["File", "Count"])
    XCTAssertEqual(result["completed"], true, "the request returns after the item ran")
    XCTAssertEqual(result["modal"], false)
    XCTAssertEqual(fixture.clicks, 10)
    // No item has ⌘J, and menu: false skips the menu bar: both reach the window.
    let passed = try await backend.execute(["op": "act", "action": "key", "key": "j", "modifiers": ["command"]])
    XCTAssertEqual(passed["menu"], .null)
    _ = try await backend.execute(["op": "act", "action": "key", "key": "k", "modifiers": ["command"], "menu": false])
    XCTAssertEqual(fixture.clicks, 10)
    let menus = try await backend.execute(["op": "native", "action": "menus"])
    let count = try XCTUnwrap(menus["items"].array?.first { $0["title"] == "Count" })
    XCTAssertEqual(count["modifiers"], ["command"])
    XCTAssertEqual(menus["items"].array?.map(\.["path"]), [["File"], ["File", "Count"], ["File", "Reset"]],
                   "separators are left out unless asked for")
    let withSeparators = try await backend.execute(["op": "native", "action": "menus", "separators": true])
    let listed = try XCTUnwrap(withSeparators["items"].array)
    XCTAssertEqual(listed.map(\.["path"]), [["File"], ["File", "Count"], ["File", ""], ["File", "Reset"]])
    XCTAssertEqual(listed[2]["separator"], true, "a separator in its place, under its menu's path")
    XCTAssertEqual(listed[1]["separator"], .null)
    // With refresh, a menu its delegate fills when it opens is listed as it would open, not as it was last built.
    let retitler = Retitler()
    file.delegate = retitler
    retitler.title = "Reset All"
    let reread = try await backend.execute(["op": "native", "action": "menus", "refresh": true])
    XCTAssertEqual(reread["items"].array?.last?["path"], ["File", "Reset All"])
  }

  /// Retitles a menu's last item when the menu is about to open, as SwiftUI's commands do.
  private final class Retitler: NSObject, NSMenuDelegate {
    var title = ""
    func menuNeedsUpdate(_ menu: NSMenu) { menu.items.last?.title = title }
  }

  func testNativeMenusShowLiveStateAndDynamicItemsAndRefuseADisabledItem() async throws {
    _ = NSApplication.shared
    let fixture = Fixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let original = (NSApp.mainMenu, NSApp.servicesMenu, NSApp.windowsMenu, NSApp.helpMenu)
    defer { (NSApp.mainMenu, NSApp.servicesMenu, NSApp.windowsMenu, NSApp.helpMenu) = original }
    var canQueue = false
    var minimap = true
    var documents = ["Draft"]
    AppMenus.install(scenes: [fixture.scene()]) { (bar: AppMenuBar) in
      let generate = bar.addMenu("Generate")
      generate.addCommand("Queue", key: "k", enabled: { canQueue }, title: { canQueue ? "Queue Draft" : "Queue" }) {
        fixture.clicks += 1
      }
      bar.view.addCommand("Show Minimap", checked: { minimap }) { minimap.toggle() }
      bar.window.addDynamicSection {
        documents.enumerated().map { i, title in AppMenuItem(title, key: String(i + 1)) { fixture.clicks += 100 } }
      }
    }
    let backend = HeadlessAutomation(app: app)
    func menus() async throws -> [String: AutomationValue] {
      let items = try await backend.execute(["op": "native", "action": "menus"])["items"].array ?? []
      return Dictionary(items.map { ($0["title"].string ?? "", $0) }, uniquingKeysWith: { first, _ in first })
    }

    var listed = try await menus()
    let queue = try XCTUnwrap(listed["Queue"])
    XCTAssertEqual(queue["enabled"], false)
    XCTAssertEqual(queue["path"], ["Generate", "Queue"])
    XCTAssertEqual(listed["Show Minimap"]?["checked"], true)
    XCTAssertEqual(listed["Draft"]?["key"], "1")
    // A dynamic section's anchor is not one of the menu's lines.
    let lines = try await backend.execute(["op": "native", "action": "menus", "separators": true])["items"].array ?? []
    let window = lines.filter { $0["path"].array?.first == "Window" }
    XCTAssertFalse(window.contains { $0["separator"] == true && $0["hidden"] == true }, "\(window)")
    let refreshed = try await backend.execute(["op": "native", "action": "menus", "refresh": true])["items"].array ?? []
    XCTAssertEqual(refreshed.first { $0["title"] == "Queue" }?["enabled"], false)
    do {
      _ = try await backend.execute(["op": "native", "action": "menu", "path": ["Generate", "Queue"]])
      XCTFail("a disabled item is refused")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "menu_disabled")
    }
    // ⌘K with the item disabled goes on to the window.
    let passed = try await backend.execute(["op": "act", "action": "key", "key": "k", "modifiers": ["command"]])
    XCTAssertEqual(passed["menu"], .null)

    canQueue = true
    minimap = false
    documents = ["Draft", "Notes"]
    listed = try await menus()
    XCTAssertEqual(listed["Queue Draft"]?["enabled"], true)
    XCTAssertEqual(listed["Show Minimap"]?["checked"], false)
    XCTAssertEqual(listed["Notes"]?["key"], "2")
    let chosen = try await backend.execute(["op": "native", "action": "menu", "path": "Generate > Queue Draft"])
    XCTAssertEqual(chosen["queued"], true)
    let deadline = Date().addingTimeInterval(5)
    while fixture.clicks == 0, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    XCTAssertEqual(fixture.clicks, 1)
    let shortcut = try await backend.execute(["op": "act", "action": "key", "key": "2", "modifiers": ["command"]])
    XCTAssertEqual(shortcut["menu"], ["Window", "Notes"], "a dynamic section's key equivalent")
    XCTAssertEqual(fixture.clicks, 101)
  }

  nonisolated private static func notes() -> TextEditor {
    let editor = TextEditor(document: TextDocument(""))
    editor.label = "Notes"
    return editor
  }

  private nonisolated static func named(_ name: String) -> UIElement {
    let row = ListRow("Twist", selected: false, height: 24, spacing: 8, content: { EmptyElement() })
    row.setAccessibilityLabel(name)
    return row
  }

  func testWrappersResolveToTheInnermostAndATypeNarrowsFirst() async throws {
    let fixture = Fixture()
    let scene = RetainedScene("Wrapped", id: "wrapped", defaultSize: CGSize(width: 320, height: 240)) { _ in
      VStack(spacing: 12) {
        // A row made tappable, then given a menu: two wrappers, one label.
        Text("Row").onTapGesture { fixture.clicks += 1 }.contextMenu { MenuItem("Delete") {} }
        // A list row inside a tappable wrapper: the wrapper is preferred, unless the type is named.
        ListRow("Item", selected: false, height: 24, spacing: 8, content: { EmptyElement() }).onTapGesture {}
        Self.named("Twist 2")
        Self.notes().frame(width: 200, height: 60)
      }
    }
    let app = HeadlessApp(scenes: [scene], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Row"])
    XCTAssertEqual(fixture.clicks, 1)
    // Resolves (no element_not_found): the type is applied before the wrapper is preferred.
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Item", "type": "ListRow"])
    // A row is called what it says it is.
    let row = try await backend.execute(["op": "inspect", "label": "Twist 2", "type": "ListRow"])
    XCTAssertEqual(row["elements"].array?.count, 1)
    // A text editor is named by its label.
    let editor = try await backend.execute(["op": "inspect", "label": "Notes"])
    XCTAssertEqual(editor["elements"].array?.first?["type"], "TextEditor")
  }

  func testTypingAndAssertionsUseRetainedState() async throws {
    let fixture = Fixture()
    let app = HeadlessApp(scenes: [fixture.scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    _ = try await backend.execute(["op": "act", "action": "type", "label": "Name", "text": "Ada"])
    XCTAssertEqual(fixture.field?.text, "Ada")
    let assertion = try await backend.execute(["op": "assert", "label": "Name", "expected": ["value": "Ada", "focused": true]])
    XCTAssertEqual(assertion["passed"], true)
  }

  func testClockAdvancesOnlyByExplicitOperationsAndCropIsSmaller() async throws {
    let app = HeadlessApp(scenes: [Fixture().scene()], pixelsPerPoint: 2)
    defer { app.close() }
    app.launch(); app.settle()
    let backend = HeadlessAutomation(app: app)
    let before = app.now
    _ = try await backend.execute(["op": "inspect", "limit": 2])
    _ = try await backend.execute(["op": "windows"])
    XCTAssertEqual(app.now, before)
    _ = try await backend.execute(["op": "step", "frames": 3, "dt": 0.25])
    XCTAssertEqual(app.now, before + 0.75, accuracy: 0.000001)
    let full = try await backend.execute(["op": "capture"])
    let crop = try await backend.execute(["op": "capture", "label": "Capture me"])
    XCTAssertEqual(full["width"], 640)
    XCTAssertEqual(full["height"], 480)
    XCTAssertLessThan(try XCTUnwrap(crop["width"].number), 640)
    XCTAssertLessThan(try XCTUnwrap(crop["height"].number), 480)
    let png = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(crop["image"].string)))
    XCTAssertEqual(Array(png.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
  }

  func testInvalidStepCannotAdvanceClock() async throws {
    let app = HeadlessApp(scenes: [Fixture().scene()], pixelsPerPoint: 1)
    defer { app.close() }
    app.launch()
    let backend = HeadlessAutomation(app: app)
    let before = app.now
    do { _ = try await backend.execute(["op": "step", "frames": -1]); XCTFail("Invalid frames accepted") }
    catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_argument") }
    XCTAssertEqual(app.now, before)
  }
}
