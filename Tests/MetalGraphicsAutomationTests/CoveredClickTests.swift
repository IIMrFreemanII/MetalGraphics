import AppKit
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import MetalGraphicsAutomation
import MetalGraphicsAutomationProtocol
import XCTest

/// A click by label lands on what it names, or fails and names what is on top of it. The window is
/// 320 × 240: a list of buttons, and a bar over its foot that takes presses of its own.
@MainActor
final class CoveredClickTests: XCTestCase {
  private final class Hits: @unchecked Sendable {
    var record = 0, ruler = 0, row = 0
    var scroll: ScrollView?
    var field: TextField?
  }

  /// `above` and `below` are what the list holds around "Record", 40 points high; the bar takes the last `bar`
  /// points of the window.
  private func scene(_ hits: Hits, above: Float, below: Float, bar: Float) -> RetainedScene {
    RetainedScene("Covered", id: "covered", defaultSize: CGSize(width: 320, height: 240)) { _ in Self.tree(hits, above: above, below: below, bar: bar) }
  }

  private nonisolated static func tree(_ hits: Hits, above: Float, below: Float, bar: Float) -> UIElement {
    let scroll = ScrollView {
      VStack(spacing: 0) {
        Rectangle(.clear).frame(width: 320, height: above)
        Button(action: { hits.record += 1 }) { Text("Record").frame(width: 200, height: 40) }.buttonStyle(.plain)
        Rectangle(.clear).frame(width: 320, height: below)
      }
    }
    hits.scroll = scroll
    return ZStack(alignment: .bottom) {
      scroll
      Text("Ruler").frame(width: 320, height: bar).onTapGesture { hits.ruler += 1 }
    }
  }

  private func open(_ scene: RetainedScene) throws -> (app: HeadlessApp, backend: HeadlessAutomation) {
    let app = HeadlessApp(scenes: [scene], pixelsPerPoint: 1)
    _ = try XCTUnwrap(app.launch())
    app.settle()
    return (app, HeadlessAutomation(app: app))
  }

  private func failure(_ backend: HeadlessAutomation, _ request: AutomationValue) async -> AutomationError? {
    do { _ = try await backend.execute(request); return nil } catch { return error as? AutomationError }
  }

  func testAClickOnACoveredMiddleLandsOnThePartThatShows() async throws {
    let hits = Hits()
    // The button is at 170 to 210, the bar from 180: ten points of it show.
    let (app, backend) = try open(scene(hits, above: 170, below: 0, bar: 60))
    defer { app.close() }
    let result = try await backend.execute(["op": "act", "action": "click", "label": "Record"])
    XCTAssertEqual(hits.record, 1)
    XCTAssertEqual(hits.ruler, 0)
    let y = try XCTUnwrap(result["at"].array?.last?.number)
    XCTAssertTrue((170...180).contains(y), "\(result)")
    XCTAssertEqual(result["scrolled"], AutomationValue.null)
  }

  /// A submenu's panel lies beside the menu, whose scroll view does not cut it.
  func testAnItemOfASubmenuIsClickedByItsLabel() async throws {
    let hits = Hits()
    let (app, backend) = try open(RetainedScene("Menu", id: "menu", defaultSize: CGSize(width: 640, height: 320)) { _ in
      VStack(alignment: .leading) {
        Menu("Add") {
          MenuItem("Cube") {}
          Submenu("Effect") { MenuItem("Smoke") { hits.record += 1 } }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    })
    defer { app.close() }
    for label in ["Add", "Effect"] {
      _ = try await backend.execute(["op": "act", "action": "click", "label": .string(label)])
      app.settle()
    }
    let window = try XCTUnwrap(app.windows.first)
    XCTAssertTrue(try window.element(text: "Smoke").isShown)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Smoke"])
    XCTAssertEqual(hits.record, 1)
  }

  /// By coordinates a click goes where a person's would: to what is on top there, and to that alone.
  func testAClickAtAPointGoesOnlyToWhatIsOnTop() async throws {
    let hits = Hits()
    let (app, backend) = try open(scene(hits, above: 170, below: 0, bar: 60))
    defer { app.close() }
    _ = try await backend.execute(["op": "act", "action": "click", "point": [160, 195]])
    XCTAssertEqual(hits.ruler, 1)
    XCTAssertEqual(hits.record, 0)
  }

  func testACoveredTargetIsScrolledIntoView() async throws {
    let hits = Hits()
    // At 190 to 230, all under the bar, with room to scroll.
    let (app, backend) = try open(scene(hits, above: 190, below: 300, bar: 60))
    defer { app.close() }
    let result = try await backend.execute(["op": "act", "action": "click", "label": "Record"])
    XCTAssertEqual(hits.record, 1)
    XCTAssertEqual(hits.ruler, 0)
    XCTAssertEqual(result["scrolled"], true)
    XCTAssertGreaterThan(try XCTUnwrap(hits.scroll).offset.y, 0)
  }

  func testAWhollyCoveredTargetFailsAndNamesTheCover() async throws {
    let hits = Hits()
    // Under the bar, and the list ends there: ten points of scrolling do not free it.
    let (app, backend) = try open(scene(hits, above: 200, below: 10, bar: 60))
    defer { app.close() }
    for action in ["click", "mouseDown"] {
      let failure = await failure(backend, ["op": "act", "action": .string(action), "label": "Record"])
      let error = try XCTUnwrap(failure, action)
      XCTAssertEqual(error.code, "element_covered")
      XCTAssertTrue(error.message.contains("Record") && error.message.contains("Ruler"), error.message)
      XCTAssertEqual(error.details["by"]["label"], "Ruler")
    }
    let drag = await failure(backend, ["op": "act", "action": "drag", "label": "Record", "to": [10, 10]])
    XCTAssertEqual(drag?.code, "element_covered")
    XCTAssertEqual(hits.record, 0)
    XCTAssertEqual(hits.ruler, 0)
    // The list is where it was.
    XCTAssertEqual(try XCTUnwrap(hits.scroll).offset.y, 0)
    // A click by coordinates goes where it is told.
    _ = try await backend.execute(["op": "act", "action": "click", "point": [160, 220]])
    XCTAssertEqual(hits.ruler, 1)
  }

  func testWhatTakesNoPressesDoesNotCover() async throws {
    let hits = Hits()
    let scene = RetainedScene("Shown", id: "shown", defaultSize: CGSize(width: 320, height: 240)) { _ in
      ZStack {
        // A click on a text goes to the row around it, and passes through what only draws or follows the pointer.
        Text("Milk").frame(width: 200, height: 40).onTapGesture { hits.row += 1 }
        Rectangle(.clear).frame(width: 320, height: 240).onHover { _, _ in }
        Text("Shade").frame(width: 320, height: 240).onTapGesture { hits.ruler += 1 }.allowsHitTesting(false)
      }
    }
    let (app, backend) = try open(scene)
    defer { app.close() }
    let result = try await backend.execute(["op": "act", "action": "click", "label": "Milk"])
    XCTAssertEqual(hits.row, 1)
    XCTAssertEqual(result["at"], AutomationValue.null)
    XCTAssertEqual(hits.ruler, 0)
  }

  func testATextGoesToItsRowsPressAreaAndNotToABarOverIt() async throws {
    let hits = Hits()
    let scene = RetainedScene("Rows", id: "rows", defaultSize: CGSize(width: 320, height: 240)) { _ in
      ZStack(alignment: .bottom) {
        VStack(spacing: 0) {
          // Its presses are taken by a clear layer over the whole row.
          ZStack { Text("Milk"); Rectangle(.clear).frame(width: 320, height: 40).onTapGesture { hits.row += 1 } }
          Rectangle(.clear).frame(width: 320, height: 160)
          Text("Eggs").frame(width: 320, height: 40)
        }
        Text("Ruler").frame(width: 320, height: 60).onTapGesture { hits.ruler += 1 }
      }
    }
    let (app, backend) = try open(scene)
    defer { app.close() }
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Milk"])
    XCTAssertEqual(hits.row, 1)
    let error = await failure(backend, ["op": "act", "action": "click", "label": "Eggs"])
    XCTAssertEqual(error?.code, "element_covered")
    XCTAssertEqual(hits.ruler, 0)
  }

  /// An open menu lies over the window: only what opened it may be pressed through it, to close it.
  func testAnOpenPopoverCoversWhatIsUnderIt() async throws {
    let hits = Hits()
    let scene = RetainedScene("Menus", id: "menus", defaultSize: CGSize(width: 320, height: 240)) { _ in
      VStack(spacing: 20) {
        Button("Add") { hits.record += 1 }
        Menu("Sort") { MenuItem("By Name") { hits.row += 1 } }
      }
    }
    let (app, backend) = try open(scene)
    defer { app.close() }
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Sort"])
    let open = try await backend.execute(["op": "inspect", "label": "By Name", "visible": true])
    XCTAssertGreaterThan(open["total"].number ?? 0, 0)
    let error = await failure(backend, ["op": "act", "action": "click", "label": "Add"])
    XCTAssertEqual(error?.code, "element_covered", error?.message ?? "")
    XCTAssertEqual(hits.record, 0)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "By Name"])
    XCTAssertEqual(hits.row, 1)
    _ = try await backend.execute(["op": "act", "action": "click", "label": "Add"])
    XCTAssertEqual(hits.record, 1)
  }

  /// Only the last of the places it is scrolled to is clear: the foot of the list, under a bar that takes the top.
  func testEveryPlaceItIsScrolledToIsTried() async throws {
    let hits = Hits()
    let scene = RetainedScene("Top", id: "top", defaultSize: CGSize(width: 320, height: 240)) { _ in
      let scroll = ScrollView {
        VStack(spacing: 0) {
          Rectangle(.clear).frame(width: 320, height: 400)
          Button(action: { hits.record += 1 }) { Text("Record").frame(width: 200, height: 40) }.buttonStyle(.plain)
          Rectangle(.clear).frame(width: 320, height: 400)
        }
      }
      hits.scroll = scroll
      return ZStack(alignment: .top) {
        scroll
        Text("Ruler").frame(width: 320, height: 190).onTapGesture { hits.ruler += 1 }
      }
    }
    let (app, backend) = try open(scene)
    defer { app.close() }
    _ = try await backend.execute(["op": "act", "action": "scroll", "point": [160, 220], "delta": [0, -300]])
    let before = try XCTUnwrap(hits.scroll).offset.y
    XCTAssertTrue((250...400).contains(before), "\(before)")
    let result = try await backend.execute(["op": "act", "action": "click", "label": "Record"])
    XCTAssertEqual(hits.record, 1)
    XCTAssertEqual(hits.ruler, 0)
    XCTAssertEqual(result["scrolled"], true)
  }

  func testATextUnderALayerOverTheWholeWindowIsCovered() async throws {
    let hits = Hits()
    let scene = RetainedScene("Layer", id: "layer", defaultSize: CGSize(width: 320, height: 240)) { _ in
      ZStack {
        Text("Milk")
        Rectangle(.clear).frame(width: 320, height: 240).onTapGesture { hits.ruler += 1 }
      }
    }
    let (app, backend) = try open(scene)
    defer { app.close() }
    let error = await failure(backend, ["op": "act", "action": "click", "label": "Milk"])
    XCTAssertEqual(error?.code, "element_covered")
    XCTAssertEqual(hits.ruler, 0)
  }

  func testInALiveWindowToo() async throws {
    _ = NSApplication.shared
    let hits = Hits()
    let content = RetainedWindowContent(sceneID: "covered-live") { _ in Self.tree(hits, above: 190, below: 300, bar: 60) }
    let window = NSWindow(contentRect: NSRect(x: 20, y: 20, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content.view
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); content.close(); window.close() }
    let backend = LiveAutomation()
    let windows = try await backend.execute(["op": "windows"])
    let id = try XCTUnwrap(windows["windows"].array?.first { $0["scene"].string == "covered-live" }?["id"].string)
    let result = try await backend.execute(["op": "act", "window": .string(id), "action": "click", "label": "Record"])
    XCTAssertEqual(result["scrolled"], true, "\(result)")
    XCTAssertEqual(hits.record, 1)
    XCTAssertEqual(hits.ruler, 0)
  }

  func testTypingIntoACoveredFieldFails() async throws {
    let hits = Hits()
    let scene = RetainedScene("Field", id: "field", defaultSize: CGSize(width: 320, height: 240)) { _ in
      let field = TextField("Name", text: "", prompt: "Name")
      hits.field = field
      return ZStack {
        field
        Text("Notice").frame(width: 320, height: 240).onTapGesture { hits.ruler += 1 }
      }
    }
    let (app, backend) = try open(scene)
    defer { app.close() }
    let error = await failure(backend, ["op": "act", "action": "type", "label": "Name", "text": "Ada"])
    XCTAssertEqual(error?.code, "element_covered")
    XCTAssertEqual(hits.ruler, 0)
    XCTAssertEqual(hits.field?.text, "")
  }
}
