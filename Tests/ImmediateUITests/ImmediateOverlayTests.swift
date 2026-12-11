import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore
import MetalGraphicsTesting

@MainActor
final class ImmediateOverlayTests: XCTestCase {
  final class Model: @unchecked Sendable {
    var showing = false
    var sheet = false
    var alert = false
    var sort = 0
    var clicks = 0
    var copied = 0
    var query = ""
    var action: ImmediateContext.FindAction?
  }

  func testPopoverOpensBelowItsAnchorAndClosesOnAPressOutsideOrEscape() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.padding(20).alignment(.topLeading).fill()) {
        if ui.button("Info") { m.showing.toggle() }
        ui.popover("info", isPresented: m.showing, onDismiss: { m.showing = false }) { ui.text("Details") }
      }
    }
    h.tap("Info")
    h.step()
    XCTAssertTrue(m.showing)
    let button = h.rect("Info")!
    let details = h.rect("Details")!
    XCTAssertGreaterThan(details.y, button.y + button.w, "below the button")
    // A press inside keeps it.
    h.click(at: float2(details.x + 2, details.y + 2))
    h.step()
    XCTAssertTrue(m.showing)
    // A press outside closes it.
    h.click(at: float2(380, 280))
    h.step()
    XCTAssertFalse(m.showing)
    XCTAssertNil(h.context.node(labelled: "Details"))
    // The button opens it again; Escape closes it.
    h.tap("Info")
    h.step()
    XCTAssertTrue(m.showing)
    h.press(.escape)
    h.step()
    XCTAssertFalse(m.showing)
  }

  func testAMenuItemChosenRunsAndClosesTheMenu() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.padding(20).alignment(.topLeading).fill()) {
        ui.menu("Sort") {
          if ui.menuItem("Name", checked: m.sort == 0) { m.sort = 0 }
          if ui.menuItem("Date", checked: m.sort == 1) { m.sort = 1 }
          ui.menuDivider()
          if ui.menuItem("Size", checked: m.sort == 2, shortcut: "⌘3") { m.sort = 2 }
        }
      }
    }
    h.tap("Sort")
    h.step()
    let date = h.context.node(labelled: "Date")!
    XCTAssertEqual(date.role, .menuItem)
    h.tap("Date")
    h.step()
    XCTAssertEqual(m.sort, 1)
    XCTAssertNil(h.context.node(labelled: "Date"), "choosing closed the menu")
  }

  func testRightClickOpensAContextMenuAtThePointer() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.padding(20).alignment(.topLeading).fill()) {
        ui.box(.frame(width: 200, height: 60).background(.controlBackground).help("Target"))
        ui.contextMenu("target menu") {
          if ui.menuItem("Copy") { m.copied += 1 }
        }
      }
    }
    h.rightClick(at: float2(60, 40))
    h.step()
    let copy = h.rect("Copy")
    XCTAssertNotNil(copy)
    XCTAssertEqual(copy!.x, 60, accuracy: 40, "near the pointer")
    h.tap("Copy")
    h.step()
    XCTAssertEqual(m.copied, 1)
    XCTAssertNil(h.context.node(labelled: "Copy"))
  }

  func testAContextMenuLeavesTheRowsOwnClickAlone() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.padding(20).alignment(.topLeading).fill()) {
        let row = ui.listRow("Right-click me", .frame(width: 200))
        if row.clicked { m.clicks += 1 }
        ui.contextMenu("row menu") {
          if ui.menuItem("Copy") { m.copied += 1 }
        }
      }
    }
    h.step()
    let row = h.rect("Right-click me")!
    let middle = float2(row.x + row.z * 0.5, row.y + row.w * 0.5)
    h.click(at: middle)
    h.step()
    XCTAssertEqual(m.clicks, 1, "a left click still reports")
    XCTAssertNil(h.context.node(labelled: "Copy"), "and opens no menu")
    h.rightClick(at: middle)
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Copy"), "a right click opens it")
    XCTAssertEqual(m.clicks, 1, "without a click")
    h.tap("Copy")
    h.step()
    XCTAssertEqual(m.copied, 1)
  }

  func testASheetBlocksWhatIsUnderIt() {
    let m = Model()
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.padding(20).alignment(.topLeading).fill()) {
        if ui.button("Behind") { m.clicks += 1 }
        ui.sheet("sheet", isPresented: m.sheet, onDismiss: { m.sheet = false }) {
          ui.vstack(.spacing(8)) {
            ui.text("A sheet")
            if ui.button("Close") { m.sheet = false }
          }
        }
      }
    }
    let behind = h.context.node(labelled: "Behind")!
    m.sheet = true
    h.context.requestFrame()
    h.step()
    h.click(at: behind.center)
    XCTAssertEqual(m.clicks, 0, "the scrim takes the press")
    h.tap("Close")
    h.step()
    XCTAssertFalse(m.sheet)
    h.tap("Behind")
    XCTAssertEqual(m.clicks, 1)
  }

  func testAnAlertShowsItsMessageAndButtons() {
    let m = Model()
    m.alert = true
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.alert("Delete?", message: "This can't be undone.", isPresented: m.alert, onDismiss: { m.alert = false }) {
        if ui.button("Cancel") { m.alert = false }
        if ui.button("Delete") { m.clicks += 1; m.alert = false }
      }
    }
    XCTAssertNotNil(h.context.node(labelled: "This can't be undone."))
    h.tap("Delete")
    h.step()
    XCTAssertEqual(m.clicks, 1)
    XCTAssertFalse(m.alert)
  }

  func testATooltipShowsAfterThePointerRests() {
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.padding(20).alignment(.topLeading).fill()) {
        _ = ui.button("Run", .help("Build and run"))
      }
    }
    let run = h.context.node(labelled: "Build and run")!
    h.move(to: run.center)
    h.step()
    XCTAssertEqual(h.context.automationNodes().filter { $0.label == "Build and run" && $0.role == .text }.count, 0, "not yet")
    XCTAssertNotNil(h.content.nextWakeTime, "an idle window wakes to show it")
    h.step(frames: 40)
    XCTAssertEqual(h.context.automationNodes().filter { $0.label == "Build and run" && $0.role == .text }.count, 1)
  }

  func testFindBarReportsItsActions() {
    let m = Model()
    let h = ImmediateHarness(size: float2(500, 100)) { ui in
      if let action = ui.findBar(query: &m.query, matches: 3, current: 0) { m.action = action }
    }
    XCTAssertNotNil(h.context.node(labelled: "1 of 3"))
    h.tap("Next")
    XCTAssertEqual(m.action, .next)
    h.tap("Find")
    h.press(KeyEquivalent("x"), characters: "x")
    XCTAssertEqual(m.query, "x")
    h.press(.return, characters: "\r", modifiers: .shift)
    XCTAssertEqual(m.action, .previous)
    h.press(.escape)
    XCTAssertEqual(m.action, .close)
  }

  func testGoldenPopoverAndMenu() {
    let m = Model()
    m.showing = true
    for theme in [Theme.light, Theme.dark] {
      let h = ImmediateHarness(size: float2(360, 240), theme: theme) { ui in
        ui.zstack(.fill().background(.windowBackground).alignment(.topLeading)) {
          ui.vstack(.padding(20).alignment(.topLeading).spacing(12)) {
            _ = ui.button("Info")
            ui.popover("info", isPresented: m.showing, onDismiss: { m.showing = false }) {
              ui.vstack(.alignment(.leading).spacing(4)) {
                ui.text("Popover", role: .headline)
                ui.text("On popover glass.", color: .secondaryLabel)
              }
            }
          }
        }
      }
      h.step(frames: 2)
      assertSnapshot(h.snapshot(), named: "popover-\(theme.appearance == .dark ? "dark" : "light")", testCase: self)
    }
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
