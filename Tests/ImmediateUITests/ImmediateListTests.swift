import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

@MainActor
final class ImmediateListTests: XCTestCase {
  func testAListRecordsOnlyTheRowsInView() {
    final class Seen: @unchecked Sendable { var rows: Set<Int> = [] }
    let seen = Seen()
    let h = ImmediateHarness(size: float2(300, 220)) { ui in
      seen.rows.removeAll()
      ui.list("rows", count: 100_000, rowHeight: 22) { i in
        seen.rows.insert(i)
        ui.text("Row \(i)")
      }
    }
    h.step()
    // 220 points of 22-point rows: 10 in view, 2 more below for overscan.
    XCTAssertLessThan(seen.rows.count, 20)
    XCTAssertTrue(seen.rows.contains(0))
    XCTAssertFalse(seen.rows.contains(50))
    XCTAssertLessThan(h.context.stats.nodes, 60, "a list of 100 000 records a few dozen nodes")
    // Each row is 22 high, its text centred down it.
    let row3 = h.rect("Row 3")!
    XCTAssertEqual(row3.y + row3.w * 0.5, 3 * 22 + 11, accuracy: 0.01)
  }

  func testAListScrollsToFarRowsAndKeepsItsHeight() {
    let h = ImmediateHarness(size: float2(300, 220)) { ui in
      ui.list("rows", count: 1000, rowHeight: 22, padding: 16) { i in
        ui.text("Row \(i)")
      }
    }
    h.context.setScrollOffset("rows", float2(0, 22 * 500 + 16))
    h.step()
    h.step()
    let row500 = h.rect("Row 500")!
    XCTAssertEqual(row500.y + row500.w * 0.5, 11, accuracy: 0.5)
    XCTAssertNil(h.context.node(labelled: "Row 0"))
    // Content: 1000 rows and the padding above and below; scrolled to the end, the last row
    // sits at the bottom inside the padding.
    h.context.setScrollOffset("rows", float2(0, 1_000_000))
    h.step()
    h.step()
    let last = h.rect("Row 999")!
    XCTAssertEqual(last.y + last.w * 0.5, 220 - 16 - 11, accuracy: 0.5)
  }

  func testGridWrapsCellsIntoRows() {
    let h = ImmediateHarness(size: float2(300, 300)) { ui in
      ui.grid(count: 7, columns: 3, spacing: 4) { i in
        ui.box(.frame(width: 20, height: 10).help("cell \(i)"))
      }
    }
    XCTAssertEqual(h.rect("cell 0"), float4(0, 0, 20, 10))
    XCTAssertEqual(h.rect("cell 2"), float4(48, 0, 20, 10))
    XCTAssertEqual(h.rect("cell 3"), float4(0, 14, 20, 10))
    XCTAssertEqual(h.rect("cell 6"), float4(0, 28, 20, 10))
  }

  func testRepeatingRunsBackAndForthAndKeepsDrawing() {
    final class Box: @unchecked Sendable { var value: Float = -1 }
    let box = Box()
    let h = ImmediateHarness { ui in
      box.value = ui.repeating(period: 1, curve: .linear)
    }
    XCTAssertFalse(h.isIdle, "something repeating keeps the window drawing")
    // The harness's clock starts at 1/60 s; after 0.5 s more it is about half way.
    for _ in 0..<30 { h.step() }
    XCTAssertEqual(box.value, 31.0 / 60.0, accuracy: 0.02)
    for _ in 0..<60 { h.step() }
    XCTAssertEqual(box.value, 1 - 31.0 / 60.0, accuracy: 0.02, "on its way back")
  }

  func testAnimatedEasesToANewTargetThenSettles() {
    final class Box: @unchecked Sendable { var target: Float = 0; var value: Float = -1 }
    let box = Box()
    let h = ImmediateHarness { ui in
      box.value = ui.animated("x", to: box.target, duration: 0.5, curve: .linear)
    }
    XCTAssertEqual(box.value, 0)
    h.step(frames: 3)
    XCTAssertTrue(h.isIdle)
    box.target = 100
    h.context.requestFrame()
    h.step()
    h.step(frames: 15)
    XCTAssertGreaterThan(box.value, 30)
    XCTAssertLessThan(box.value, 70)
    XCTAssertFalse(h.isIdle)
    h.step(frames: 40)
    XCTAssertEqual(box.value, 100)
    h.step()
    XCTAssertTrue(h.isIdle)
  }
}
