import AppKit
import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// What a test's frame closure writes for the test to read.
private final class Box: @unchecked Sendable {
  var last = Interaction(slot: 0, hovered: false, pressed: false, clicked: false)
  var clicks = 0
  var doubles = 0
  var secondaries = 0
  var drags = 0
  var ends = 0
  var translation = float2.zero
  var inScope = 0
  var outside = 0
  var saves = 0
  var width: Float = 300
}

/// Gestures on any control, keys scoped to focus, and menu shortcuts that fire while the menu
/// is closed.
@MainActor
final class ImmediateInputTests: XCTestCase {
  private func pressableHarness(_ box: Box) -> ImmediateHarness {
    ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading).fill()) {
        let i = ui.pressable("Pad", .frame(width: 200, height: 100)) { ui.text("Pad") }
        box.last = i
        if i.clicked { box.clicks += 1 }
        if i.doubleClicked { box.doubles += 1 }
        if i.secondaryClicked { box.secondaries += 1 }
        if i.dragging { box.drags += 1 }
        if i.dragEnded { box.ends += 1 }
        if i.dragging { box.translation = i.dragTranslation }
      }
    }
  }

  /// A press with the pointer at `point`: the left button down for a frame.
  private func down(_ h: ImmediateHarness, at point: float2, count: Int = 1) {
    h.input.mousePosition = point
    h.input.prevMousePosition = point
    h.input.isPointerInView = true
    h.input.leftMousePressed = true
    h.input.leftMouseDown = true
    h.input.clickCount = count
    h.step()
  }

  private func up(_ h: ImmediateHarness, at point: float2) {
    h.input.mousePosition = point
    h.input.prevMousePosition = point
    h.input.leftMousePressed = false
    h.input.leftMouseUp = true
    h.step()
  }

  func testPressableIsAButtonItemAndClicks() throws {
    let box = Box()
    let h = pressableHarness(box)
    let node = try XCTUnwrap(h.context.node(labelled: "Pad"))
    XCTAssertEqual(node.role, .button)
    h.tap("Pad")
    XCTAssertEqual(box.clicks, 1)
    XCTAssertEqual(box.doubles, 0)
    XCTAssertEqual(box.last.clickCount, 1)
    h.step()
    XCTAssertEqual(box.last.clickCount, 0, "the count is only for the frame of the click")
  }

  func testDoubleClick() throws {
    let box = Box()
    let h = pressableHarness(box)
    let p = try XCTUnwrap(h.context.node(labelled: "Pad")).center
    down(h, at: p)
    up(h, at: p)
    XCTAssertEqual(box.clicks, 1)
    XCTAssertEqual(box.doubles, 0)
    down(h, at: p, count: 2)
    up(h, at: p)
    XCTAssertEqual(box.clicks, 2)
    XCTAssertEqual(box.doubles, 1)
  }

  func testRightClick() throws {
    let box = Box()
    let h = pressableHarness(box)
    let p = try XCTUnwrap(h.context.node(labelled: "Pad")).center
    h.rightClick(at: p)
    XCTAssertEqual(box.secondaries, 1)
    XCTAssertEqual(box.clicks, 0, "a right click is not a click")
    // Pressed on it, released elsewhere: not a click on it.
    h.input.rightMousePressed = true
    h.input.rightMouseDown = true
    h.input.mousePosition = p
    h.step()
    h.input.rightMousePressed = false
    h.input.rightMouseUp = true
    h.input.mousePosition = float2(300, 230)
    h.step()
    XCTAssertEqual(box.secondaries, 1)
  }

  func testAShortMoveIsAClickAndALongOneADragNotAClick() throws {
    let box = Box()
    let h = pressableHarness(box)
    let p = try XCTUnwrap(h.context.node(labelled: "Pad")).center
    // 2 points: under the threshold.
    down(h, at: p)
    h.move(to: p + float2(2, 0))
    XCTAssertFalse(box.last.dragging)
    up(h, at: p + float2(2, 0))
    XCTAssertEqual(box.clicks, 1)
    XCTAssertEqual(box.drags, 0)
    XCTAssertEqual(box.ends, 0)

    // 10 points: a drag, with its translation, ended by the release, and no click.
    down(h, at: p)
    h.move(to: p + float2(10, 0))
    XCTAssertTrue(box.last.dragging)
    XCTAssertEqual(box.last.dragTranslation.x, 10, accuracy: 0.001)
    h.move(to: p + float2(20, 5))
    XCTAssertEqual(box.last.dragTranslation.x, 20, accuracy: 0.001)
    XCTAssertEqual(box.last.dragTranslation.y, 5, accuracy: 0.001)
    XCTAssertEqual(box.ends, 0)
    up(h, at: p + float2(20, 5))
    XCTAssertEqual(box.ends, 1)
    XCTAssertEqual(box.clicks, 1, "a press that became a drag is not also a click")
    // Idle again afterwards.
    h.step()
    XCTAssertFalse(box.last.dragging)
    XCTAssertEqual(box.last.dragTranslation, .zero)
  }

  func testButtonDragsAreNotClicks() throws {
    let box = Box()
    let h = ImmediateHarness { ui in
      ui.vstack(.alignment(.topLeading)) {
        if ui.button("Go", .frame(width: 120, height: 40)) { box.clicks += 1 }
      }
    }
    let p = try XCTUnwrap(h.context.node(labelled: "Go")).center
    down(h, at: p)
    h.move(to: p + float2(8, 0))
    up(h, at: p + float2(8, 0))
    XCTAssertEqual(box.clicks, 0)
    h.click(at: p)
    XCTAssertEqual(box.clicks, 1)
  }

  // MARK: Scoped keys

  private func scopedHarness(_ box: Box, textOnlyScope: Bool = false) -> ImmediateHarness {
    ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading).spacing(8)) {
        ui.keyScope("editor") {
          ui.vstack {
            if textOnlyScope { ui.text("No focusable here") } else { _ = ui.button("In") }
          }
          if ui.takeKey("x") { box.inScope += 1 }
        }
        _ = ui.button("Out")
        if ui.takeKey("x") { box.outside += 1 }
      }
    }
  }

  func testKeyScopeSeesKeysWhenFocusIsInside() {
    let box = Box()
    let h = scopedHarness(box)
    h.tap("In")
    h.step()
    h.press("x")
    XCTAssertEqual(box.inScope, 1)
    XCTAssertEqual(box.outside, 0, "the scope took it")
  }

  func testKeyScopeIgnoresKeysWhenFocusIsOutside() {
    let box = Box()
    let h = scopedHarness(box)
    h.tap("Out")
    h.step()
    h.press("x")
    XCTAssertEqual(box.inScope, 0)
    XCTAssertEqual(box.outside, 1, "outside any scope, takeKey stays window-wide")
  }

  func testKeyScopeWithNothingFocused() {
    // A focusable widget inside: it is the scope's to take focus, so with none focused the scope
    // does not take the press.
    let box = Box()
    let h = scopedHarness(box)
    h.step()
    h.press("x")
    XCTAssertEqual(box.inScope, 0)
    XCTAssertEqual(box.outside, 1)
    // No focusable widget inside: the scope has the keys when nothing is focused.
    let other = Box()
    let h2 = scopedHarness(other, textOnlyScope: true)
    h2.step()
    h2.press("x")
    XCTAssertEqual(other.inScope, 1)
    XCTAssertEqual(other.outside, 0)
    // But not when focus is elsewhere.
    h2.tap("Out")
    h2.step()
    h2.press("x")
    XCTAssertEqual(other.inScope, 1)
    XCTAssertEqual(other.outside, 1)
  }

  // MARK: Shortcuts

  private func menuHarness(_ box: Box) -> ImmediateHarness {
    ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading)) {
        ui.menu("File") {
          if ui.menuItem("Save", shortcut: Shortcut("s", .command)) { box.saves += 1 }
          ui.menuDivider()
          if ui.menuItem("Close", shortcut: Shortcut("w", [.command, .shift])) { box.clicks += 1 }
        }
      }
    }
  }

  func testShortcutFiresWithItsMenuClosedAndRecordsNothing() {
    let box = Box()
    let h = menuHarness(box)
    let plain = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading)) { _ = ui.button("File") }
    }
    XCTAssertEqual(h.context.stats.nodes, plain.context.stats.nodes, "a closed menu is its button, nothing more")
    XCTAssertNil(h.context.node(labelled: "Save"))
    h.press("s", modifiers: .command)
    XCTAssertEqual(box.saves, 1)
    XCTAssertEqual(box.clicks, 0)
    h.press("w", modifiers: [.command, .shift])
    XCTAssertEqual(box.clicks, 1)
    // Without its modifiers the key is not the shortcut.
    h.press("s")
    h.press("s", modifiers: .option)
    XCTAssertEqual(box.saves, 1)
    XCTAssertEqual(h.context.stats.nodes, plain.context.stats.nodes)
  }

  func testMenuItemDrawsItsShortcutAndFiresOpenToo() {
    let box = Box()
    let h = menuHarness(box)
    h.tap("File")
    XCTAssertNotNil(h.context.node(labelled: "Save"))
    var texts: [String] = []
    for i in 0..<h.context.nodes.count where h.context.nodes.kind[i] == .text {
      texts.append(h.context.string(h.context.nodes.texts[h.context.nodes.payload[i]].text))
    }
    XCTAssertTrue(texts.contains("\u{2318}S"), "the shortcut drawn as text: \(texts)")
    XCTAssertTrue(texts.contains("\u{21E7}\u{2318}W"))
    h.press("s", modifiers: .command)
    XCTAssertEqual(box.saves, 1)
    h.step()
    XCTAssertNil(h.context.node(labelled: "Save"), "choosing by key closes the menu")
  }

  func testShortcutInsideAScopeNeedsTheScopesFocus() {
    let box = Box()
    let h = ImmediateHarness(size: float2(320, 240)) { ui in
      ui.vstack(.alignment(.topLeading).spacing(8)) {
        ui.keyScope("panel") {
          _ = ui.button("Inside")
          if ui.shortcut(Shortcut("k", .command)) { box.inScope += 1 }
        }
        _ = ui.button("Elsewhere")
      }
    }
    h.tap("Elsewhere")
    h.step()
    h.press("k", modifiers: .command)
    XCTAssertEqual(box.inScope, 0)
    h.tap("Inside")
    h.step()
    h.press("k", modifiers: .command)
    XCTAssertEqual(box.inScope, 1)
  }

  // MARK: Allocation

  func testGesturesScopesShortcutsAndGeometryAllocateNothing() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let box = Box()
    let h = ImmediateHarness(size: float2(480, 480), mode: .continuous) { ui in
      ui.vstack(.alignment(.topLeading).spacing(4)) {
        ui.menu("File") {
          if ui.menuItem("Save", shortcut: Shortcut("s", .command)) { box.saves += 1 }
          ui.menuDivider()
          if ui.menuItem("Quit", shortcut: Shortcut("q", .command)) { box.saves += 1 }
        }
        ui.keyScope("editor") {
          ui.vstack {
            for i in 0..<10 {
              ui.id(index: i) {
                let r = ui.pressable("Row \(i)", .padding(2)) { ui.text("Row \(i)"); ui.animatedIcon(.chevronRight) }
                if r.doubleClicked || r.secondaryClicked || r.dragEnded { box.clicks += 1 }
              }
            }
          }
          if ui.shortcut(Shortcut("k", .command)) { box.inScope += 1 }
        }
        ui.geometry("chart", .frame(height: 40)) { size in
          ui.text("\(size.x)")
          _ = ui.lastRect("Row 3")
        }
        ui.firstThatFits(.horizontal, count: 2, .frame(width: box.width)) { i in
          if i == 0 { ui.hstack { ui.text("A wide layout of things"); _ = ui.button("Go") } } else { _ = ui.button("Go ") }
        }
      }
    }
    h.step(frames: 60)
    guard let count = AllocationCounter.measure({
      for _ in 0..<20 { h.update() }
    }) else { throw XCTSkip("no malloc hook") }
    XCTAssertEqual(count, 0)
  }

  override func tearDown() {
    ThemeStore.shared.appearanceOverride = nil
  }
}
