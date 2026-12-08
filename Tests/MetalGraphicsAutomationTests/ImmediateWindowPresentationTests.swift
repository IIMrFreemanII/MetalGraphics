import AppKit
@testable import ImmediateUI
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import XCTest

/// An immediate window presenting in windows of their own, in a headless app: the child window
/// opens over its presenter, runs its content, wakes the presenter on input, asks to dismiss on
/// its close button and Escape, blocks the presenter while modal, and closes with the binding.
private final class Model: @unchecked Sendable {
  var showSheet = false
  var showPopover = false
  var sheetClicks = 0
  var underClicks = 0
  var dismissed = 0

  func scene() -> AppScene {
    AppScene("Presenter", id: "presenter", defaultSize: CGSize(width: 400, height: 300), mode: .onDemand) { [self] ui in
      ui.vstack(.padding(16).spacing(8).fill().alignment(.topLeading)) {
        if ui.button("Under") { self.underClicks += 1 }
        if ui.button("Open sheet") { self.showSheet = true }
        ui.presentInWindow("Sheet", kind: .sheet, isPresented: self.showSheet, style: .floating, title: "Sheet",
                           onDismiss: { self.showSheet = false; self.dismissed += 1 }, content: { [self] ui in
          ui.vstack(.padding(20).spacing(8)) {
            ui.text("Sheet body \(self.sheetClicks)")
            if ui.button("Press") { self.sheetClicks += 1 }
          }
        })
        if ui.button("Info") { self.showPopover.toggle() }
        ui.presentInWindow("Info", kind: .popover, isPresented: self.showPopover,
                           onDismiss: { self.showPopover = false }, content: { ui in
          ui.text("Popover body", .padding(12))
        })
      }
    }
  }
}

private final class DockModel: @unchecked Sendable {
  let store: DockStore = {
    var layout = DockLayout()
    layout.hosts = [DockHost(id: "main", root: .tabs(DockTabs(id: "t", panels: ["scene", "assets"], selected: "scene")))]
    layout.panels = ["scene": DockPanelInfo(kind: "p", title: "Scene"), "assets": DockPanelInfo(kind: "p", title: "Assets")]
    return DockStore(layout)
  }()

  var underClicks = 0

  func scene() -> AppScene {
    AppScene("Docks", id: "docks", defaultSize: CGSize(width: 400, height: 300), mode: .onDemand) { [self] ui in
      ui.vstack(.fill().alignment(.topLeading)) {
        if ui.button("Under") { self.underClicks += 1 }
        _ = ui.dockArea("dock", layout: &self.store.layout, host: "main", .fill()) { id in ui.text(ImText("content of \(id)")) }
      }
      ui.dockWindows(self.store, home: "main", panel: { ui, id in ui.text(ImText("content of \(id)")) })
    }
  }
}

/// State the presenter's frame changes with nothing of its own drawn differently, and a window
/// it presents that shows it.
private final class SharedModel: @unchecked Sendable {
  var value = 0
  var bump = false

  func scene() -> AppScene {
    AppScene("Shared", id: "shared", defaultSize: CGSize(width: 400, height: 300), mode: .onDemand) { [self] ui in
      if self.bump { self.bump = false; self.value += 1 }
      ui.vstack(.padding(16).fill().alignment(.topLeading)) { ui.text("Parent") }
      ui.presentInWindow("Child", kind: .sheet, isPresented: true, style: PresentationWindowStyle.floating.nonModal(),
                         onDismiss: {}, content: { [self] ui in ui.text("Value \(self.value)", .padding(20)) })
    }
  }
}

@MainActor
final class ImmediateWindowPresentationTests: XCTestCase {
  private var app: HeadlessApp?

  override func tearDown() {
    self.app?.close()
    self.app = nil
    super.tearDown()
  }

  private func items(_ window: HeadlessWindow) -> [AutomationItem] {
    (window.renderer.content as? AutomationItemSource)?.automationItems() ?? []
  }

  private func tap(_ window: HeadlessWindow, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
    guard let item = self.items(window).first(where: { $0.label == label }) else {
      XCTFail("no \(label) in \(window.sceneID): \(self.items(window).compactMap(\.label))", file: file, line: line)
      return
    }
    window.click(at: item.center)
  }

  private func launch(_ model: Model) -> (HeadlessApp, HeadlessWindow) {
    let app = HeadlessApp(scenes: [model.scene()])
    self.app = app
    let main = app.launch()!
    XCTAssertNotNil(app.settle())
    return (app, main)
  }

  func testASheetOpensInItsOwnWindowAndRunsItsContent() throws {
    let model = Model()
    let (app, main) = self.launch(model)
    self.tap(main, "Open sheet")
    XCTAssertNotNil(app.settle())
    let sheet = try XCTUnwrap(app.presentation(over: main), "a window over the presenter")
    XCTAssertEqual(app.windows.count, 2)
    XCTAssertTrue(self.items(sheet).contains { $0.label == "Sheet body 0" })
    // Its own input, through its own window; the presenter sees the state it changed.
    self.tap(sheet, "Press")
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(model.sheetClicks, 1)
    XCTAssertTrue(self.items(sheet).contains { $0.label == "Sheet body 1" }, "the sheet redrew")
  }

  func testAModalSheetBlocksThePresenter() throws {
    let model = Model()
    let (app, main) = self.launch(model)
    self.tap(main, "Open sheet")
    XCTAssertNotNil(app.settle())
    self.tap(main, "Under")
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(model.underClicks, 0, "the presenter takes no clicks while the sheet shows")
  }

  func testCloseButtonAndEscapeDismissThroughThePresenter() throws {
    let model = Model()
    let (app, main) = self.launch(model)
    self.tap(main, "Open sheet")
    XCTAssertNotNil(app.settle())
    let sheet = try XCTUnwrap(app.presentation(over: main))
    sheet.close()
    XCTAssertNotNil(app.settle())
    XCTAssertFalse(model.showSheet, "onDismiss ran in the presenter's frame")
    XCTAssertEqual(model.dismissed, 1)
    XCTAssertNil(app.presentation(over: main), "its window closed with the binding")
    XCTAssertEqual(app.windows.filter(\.isOpen).count, 1)

    self.tap(main, "Open sheet")
    XCTAssertNotNil(app.settle())
    let again = try XCTUnwrap(app.presentation(over: main))
    again.press(.escape)
    XCTAssertNotNil(app.settle())
    XCTAssertFalse(model.showSheet)
    XCTAssertEqual(model.dismissed, 2)
    // And the presenter takes clicks again.
    self.tap(main, "Under")
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(model.underClicks, 1)
  }

  func testAPopoverPointsFromItsAnchorAndGoesOnAClickOutside() throws {
    let model = Model()
    let (app, main) = self.launch(model)
    self.tap(main, "Info")
    XCTAssertNotNil(app.settle())
    let popover = try XCTUnwrap(app.presentation(over: main))
    XCTAssertTrue(self.items(popover).contains { $0.label == "Popover body" })
    let info = try XCTUnwrap(self.items(main).first { $0.label == "Info" })
    XCTAssertGreaterThan(popover.origin.y, main.origin.y + info.bounds.y, "below its anchor")
    // A click on the presenter goes to the popover as a click outside, which dismisses it, as
    // for a retained popover window; the presenter's next click lands.
    self.tap(main, "Under")
    XCTAssertNotNil(app.settle())
    XCTAssertFalse(model.showPopover, "a click outside dismissed it")
    XCTAssertNil(app.presentation(over: main))
    XCTAssertEqual(model.underClicks, 0)
    self.tap(main, "Under")
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(model.underClicks, 1)
  }

  /// A torn-out panel's detached host shows in a window of its own, running a dock area there;
  /// closing that window docks the panel back.
  func testATornOutPanelOpensInItsOwnWindowAndDocksBackOnClose() throws {
    let model = DockModel()
    let app = HeadlessApp(scenes: [model.scene()])
    self.app = app
    let main = app.launch()!
    XCTAssertNotNil(app.settle())
    main.perform {
      _ = model.store.layout.move(.panel("assets"), to: .newHost("main-window-1"))
      model.store.layout.normalize()
    }
    main.renderer.content.invalidateRender()
    XCTAssertNotNil(app.settle())
    let window = try XCTUnwrap(app.presentation(over: main), "the detached host got a window")
    XCTAssertTrue(self.items(window).contains { $0.label == "content of assets" }, "its panel shows there")
    XCTAssertFalse(self.items(main).contains { $0.label == "content of assets" })
    window.close()
    XCTAssertNotNil(app.settle())
    XCTAssertNil(app.presentation(over: main))
    XCTAssertEqual(model.store.layout.host(containing: "assets")?.id, "main", "docked back")
  }

  /// A torn-out panel is a floating window beside its parent, which takes input as before.
  func testATornOutPanelDoesNotBlockItsParent() throws {
    let model = DockModel()
    let app = HeadlessApp(scenes: [model.scene()])
    self.app = app
    let main = app.launch()!
    XCTAssertNotNil(app.settle())
    main.perform {
      _ = model.store.layout.move(.panel("assets"), to: .newHost("main-window-1"))
      model.store.layout.normalize()
    }
    main.renderer.content.invalidateRender()
    XCTAssertNotNil(app.settle())
    XCTAssertNotNil(app.presentation(over: main), "the panel is detached")
    self.tap(main, "Under")
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(model.underClicks, 1, "a click in the parent reaches its button while the panel floats")
  }

  /// A frame of the presenter that changed state its child shows wakes the child on the same
  /// wake, even when the presenter drew nothing new; and with nothing happening, both stay idle.
  func testAPresentersFrameWakesItsChildAndIdleStaysIdle() throws {
    let model = SharedModel()
    let app = HeadlessApp(scenes: [model.scene()])
    self.app = app
    let main = app.launch()!
    XCTAssertNotNil(app.settle())
    let child = try XCTUnwrap(app.presentation(over: main))
    XCTAssertTrue(self.items(child).contains { $0.label == "Value 0" })
    XCTAssertTrue(app.isIdle, "settled: no window has a frame to run")
    // A frame with nothing drawn differently: the window is only asked to run one.
    model.bump = true
    (main.renderer.content as? ImmediateContent)?.resize(to: main.size)
    XCTAssertNotNil(app.settle())
    XCTAssertEqual(model.value, 1)
    XCTAssertTrue(self.items(child).contains { $0.label == "Value 1" }, "the child shows what the parent's frame changed, with no input of its own")
    XCTAssertTrue(app.isIdle, "and both are idle again")
    XCTAssertEqual(app.settle(), 0, "no frame runs while nothing happens")
  }
}
