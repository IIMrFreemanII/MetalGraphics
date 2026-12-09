import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

@MainActor
final class ImmediateLayoutTests: XCTestCase {
  private func rects(_ h: ImmediateHarness, _ labels: [String]) -> [float4] {
    labels.map { h.rect($0) ?? float4(repeating: -1) }
  }

  func testVStackStacksFixedChildrenAndCentresThem() {
    let h = ImmediateHarness(size: float2(200, 200)) { ui in
      ui.vstack(.spacing(10)) {
        ui.box(.frame(width: 40, height: 20).help("a"))
        ui.box(.frame(width: 80, height: 30).help("b"))
      }
    }
    // The stack is 80 × 60, at the root's top left; children centred across it.
    XCTAssertEqual(h.rect("a"), float4(20, 0, 40, 20))
    XCTAssertEqual(h.rect("b"), float4(0, 30, 80, 30))
  }

  func testHStackSpacerPushesApart() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.hstack(.frame(maxWidth: .infinity)) {
        ui.box(.frame(width: 30, height: 10).help("left"))
        ui.spacer()
        ui.box(.frame(width: 50, height: 10).help("right"))
      }
    }
    XCTAssertEqual(h.rect("left"), float4(0, 0, 30, 10))
    XCTAssertEqual(h.rect("right"), float4(150, 0, 50, 10))
  }

  func testGrowersShareRoomEquallyUpToTheirMax() {
    let h = ImmediateHarness(size: float2(300, 100)) { ui in
      ui.hstack(.frame(width: 300).spacing(0)) {
        ui.box(.frame(maxWidth: .infinity).frame(height: 10).help("a"))
        ui.box(.frame(maxWidth: 50).frame(maxWidth: .infinity).frame(height: 10).help("b"))
        ui.box(.frame(maxWidth: .infinity).frame(height: 10).help("c"))
      }
    }
    XCTAssertEqual(h.rect("a")!.z, 100, accuracy: 0.01)
    XCTAssertEqual(h.rect("b")!.z, 100, accuracy: 0.01)
    XCTAssertEqual(h.rect("c")!.z, 100, accuracy: 0.01)
  }

  func testPaddingInsetsChildren() {
    let h = ImmediateHarness(size: float2(200, 200)) { ui in
      ui.vstack(.padding(16).help("outer")) {
        ui.box(.frame(width: 10, height: 10).help("inner"))
      }
    }
    XCTAssertEqual(h.rect("outer"), float4(0, 0, 42, 42))
    XCTAssertEqual(h.rect("inner"), float4(16, 16, 10, 10))
  }

  func testTextMeasuresAndWrapsAtItsWidth() {
    let h = ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.frame(width: 400, alignment: .topLeading)) {
        ui.text("Hello")
        ui.text("A longer line of text that has to wrap inside a narrow column of eighty points", .frame(width: 80))
      }
    }
    let hello = h.rect("Hello")!
    XCTAssertGreaterThan(hello.z, 20)
    XCTAssertGreaterThan(hello.w, 8)
    let wrapped = h.rect("A longer line of text that has to wrap inside a narrow column of eighty points")!
    XCTAssertEqual(wrapped.z, 80)
    XCTAssertGreaterThan(wrapped.w, hello.w * 3, "wrapped onto several lines")
  }

  func testScrollClipsAndScrollsItsContent() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.scroll("list") {
        ui.vstack {
          for i in 0..<20 {
            ui.id(index: i) { ui.box(.frame(width: 200, height: 20).help("row \(i)")) }
          }
        }
      }
    }
    XCTAssertEqual(h.rect("row 0"), float4(0, 0, 200, 20))
    XCTAssertNil(h.context.node(labelled: "row 10"), "row 10 is below the fold")
    h.scroll(by: float2(0, -60), at: float2(100, 50))
    h.step()
    XCTAssertEqual(h.rect("row 3")!.y, 0, accuracy: 0.01)
    XCTAssertEqual(h.context.scrollOffset("list").y, 60, accuracy: 0.01)
    // Clamped to the content: 20 rows of 20 in a 100 high view scroll at most 300.
    h.scroll(by: float2(0, -10_000), at: float2(100, 50))
    h.step()
    XCTAssertEqual(h.context.scrollOffset("list").y, 300, accuracy: 0.01)
  }

  /// The wheel moves the innermost scroll view under the pointer, and what it cannot use goes
  /// on to the one around it, as the retained ScrollView does.
  func testWheelGoesToTheInnermostScrollViewThenTheOneAroundIt() {
    let h = ImmediateHarness(size: float2(200, 200)) { ui in
      ui.scroll("outer") {
        ui.vstack {
          ui.scroll("inner", .frame(width: 200, height: 100)) {
            ui.vstack {
              for i in 0..<10 { ui.id(index: i) { ui.box(.frame(width: 200, height: 20)) } }
            }
          }
          ui.box(.frame(width: 200, height: 300))
        }
      }
    }
    // Inner: 200 of content in 100, so 100 to scroll; outer: 400 in 200, so 200.
    h.scroll(by: float2(0, -60), at: float2(100, 50))
    h.step()
    XCTAssertEqual(h.context.scrollOffset("inner").y, 60, accuracy: 0.01)
    XCTAssertEqual(h.context.scrollOffset("outer").y, 0, accuracy: 0.01, "the inner one used it all")
    h.scroll(by: float2(0, -100), at: float2(100, 50))
    h.step()
    XCTAssertEqual(h.context.scrollOffset("inner").y, 100, accuracy: 0.01)
    XCTAssertEqual(h.context.scrollOffset("outer").y, 60, accuracy: 0.01, "the rest went to the outer one")
    // Below the inner one, only the outer one is under the pointer.
    h.scroll(by: float2(0, 30), at: float2(100, 150))
    h.step()
    XCTAssertEqual(h.context.scrollOffset("outer").y, 30, accuracy: 0.01)
    XCTAssertEqual(h.context.scrollOffset("inner").y, 100, accuracy: 0.01)
  }

  /// Scrolling shows the scroll bar over the content at its edge; it holds still, drawing no
  /// frames, then fades out and the window goes idle, as the retained ScrollView's does.
  func testScrollBarShowsWhileScrollingThenFadesOut() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.zstack(.fill().background(.windowBackground)) {
        ui.scroll("list") {
          ui.vstack { ui.box(.frame(width: 200, height: 400)) }
        }
      }
    }
    h.step()
    // Where the bar runs: 5 wide, 2 in from the right; 60 of 300 down puts it near the top.
    let point = float2(200 - 2 - 2.5, 28)
    let background = h.pixel(at: point)
    h.scroll(by: float2(0, -60), at: float2(100, 50))
    XCTAssertNotEqual(h.pixel(at: point), background, "the bar shows")
    XCTAssertEqual(h.pixel(at: float2(195.5, 90)), background, "only where the bar is, a fifth of the way down")
    // Holding still: no frames drawn until it starts to fade.
    let renders = h.renders
    for _ in 0..<6 { h.step(0.1) }
    XCTAssertEqual(h.renders, renders, "nothing drawn while the bar holds")
    XCTAssertNotNil(h.context.nextWake, "a wake waits for the fade")
    for _ in 0..<40 { h.step(1.0 / 60) }
    XCTAssertGreaterThan(h.renders, renders, "the fade draws")
    XCTAssertEqual(h.pixel(at: point), background, "faded out")
    h.step()
    XCTAssertTrue(h.isIdle, "idle once it has faded")
    XCTAssertNil(h.context.nextWake)
  }

  /// A horizontal scroll view passes the vertical part of the wheel to the vertical one around it.
  func testHorizontalScrollPassesTheVerticalWheelOn() {
    let h = ImmediateHarness(size: float2(200, 100)) { ui in
      ui.scroll("page") {
        ui.vstack {
          ui.scroll("strip", axis: .horizontal, .frame(width: 200, height: 40)) {
            ui.hstack { ui.box(.frame(width: 600, height: 40)) }
          }
          ui.box(.frame(width: 200, height: 300))
        }
      }
    }
    h.scroll(by: float2(-50, -40), at: float2(100, 20))
    h.step()
    XCTAssertEqual(h.context.scrollOffset("strip").x, 50, accuracy: 0.01)
    XCTAssertEqual(h.context.scrollOffset("page").y, 40, accuracy: 0.01)
  }

  /// A modal sheet keeps the wheel from the scroll view under it.
  func testSheetKeepsTheWheelFromWhatIsUnderIt() {
    let h = ImmediateHarness(size: float2(300, 200)) { ui in
      ui.scroll("list") {
        ui.vstack { ui.box(.frame(width: 300, height: 1000)) }
      }
      ui.sheet("sheet", isPresented: true, onDismiss: {}) { ui.text("Sheet") }
    }
    h.step()
    h.scroll(by: float2(0, -80), at: float2(10, 10))
    h.step()
    XCTAssertEqual(h.context.scrollOffset("list").y, 0, accuracy: 0.01)
  }

  func testButtonClicksOnceAndAutomationFindsIt() {
    final class Counter: @unchecked Sendable { var clicks = 0 }
    let counter = Counter()
    let h = ImmediateHarness { ui in
      ui.vstack(.padding(20)) {
        if ui.button("Increment") { counter.clicks += 1 }
        ui.text("Clicks: \(counter.clicks)")
      }
    }
    XCTAssertNotNil(h.context.node(labelled: "Clicks: 0"))
    let button = h.context.node(labelled: "Increment")!
    XCTAssertEqual(button.role, .button)
    h.tap("Increment")
    XCTAssertEqual(counter.clicks, 1)
    h.step()
    XCTAssertNotNil(h.context.node(labelled: "Clicks: 1"))
    XCTAssertEqual(counter.clicks, 1, "one click, one true")
  }

  func testIdlesWhenNothingHappens() {
    let h = ImmediateHarness { ui in
      ui.text("Still")
    }
    h.step(frames: 3)
    XCTAssertTrue(h.isIdle)
    let renders = h.renders
    h.step(frames: 5)
    XCTAssertEqual(h.renders, renders, "an unchanged frame is not drawn again")
  }

  func testContinuousNeverIdles() {
    let h = ImmediateHarness(mode: .continuous) { ui in
      ui.text("Frame \(ui.frame)")
    }
    h.step(frames: 3)
    XCTAssertFalse(h.isIdle)
    XCTAssertNotNil(h.context.node(labelled: "Frame \(h.context.frame)"))
  }

  func testInterpolationWritesNumbersWithoutAString() {
    let h = ImmediateHarness { ui in
      ui.text("i=\(42) n=\(-7) f=\(3.14159, precision: 3) z=\(0) b=\(true)")
    }
    XCTAssertNotNil(h.context.node(labelled: "i=42 n=-7 f=3.142 z=0 b=true"))
  }

  func testWidgetsInALoopGetTheirOwnIds() {
    let h = ImmediateHarness { ui in
      ui.vstack {
        for i in 0..<3 {
          ui.id(index: i) { _ = ui.button("Same") }
        }
      }
    }
    XCTAssertTrue(h.context.duplicates.isEmpty)
    _ = h
  }
}
