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
