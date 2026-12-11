@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// The retained-mode hot-spot fixes of `docs/HotSpotsPlan.md` (H2.1, H6.1, H6.3): same results
/// as before, less work to get there.
@MainActor
final class HotSpotRetainedTests: XCTestCase {
  private struct Row: Identifiable { let id: Int }

  private func column(_ count: Int) -> UIElement {
    let stack = VStack()
    stack.applyContent((0..<count).map { Text("row \($0)") })
    return stack
  }

  // MARK: - H2.1: Text.paintBounds

  func testTextPaintBoundsIsItsFrameGrownByTheFirstBaselineAndTwo() throws {
    var heights: [Float] = []
    // Each width lays the text out afresh: the stored values follow the layout.
    for width: Float in [200, 90, 40] {
      let wide = Text("A line of text that wraps over several lines when it is narrow")
      let empty = Text("")
      let h = UIHarness(size: float2(300, 300)) {
        VStack(alignment: .leading) {
          wide.frame(width: width)
          empty
        }
      }
      h.settle()
      for text in [wide, empty] {
        let baseline = text.guideValue(VerticalAlignment.firstTextBaseline.key, .unspecified, text.size) ?? 0
        let overhang = baseline + 2
        let bounds = try XCTUnwrap(text.paintBounds)
        XCTAssertEqual(bounds.min, text.position - overhang)
        XCTAssertEqual(bounds.max, text.position + text.size + overhang)
      }
      heights.append(wide.size.y)
    }
    XCTAssertLessThan(heights[0], heights[1])
    XCTAssertLessThan(heights[1], heights[2])
  }

  // MARK: - H6.1: role bits

  func testTreeOrderRebuildAfterTheRoleBitsAreCachedChangesNothing() {
    var taps = 0
    var keys = 0
    let button = Button(action: { taps += 1 }) { Text("Go") }
    let h = UIHarness(size: float2(300, 300)) {
      VStack(alignment: .leading, spacing: 6) {
        button
        Rectangle(.red).frame(width: 40, height: 20).shadow(radius: 6, y: 3)
        Rectangle(.blue).frame(width: 40, height: 20).blur(radius: 2)
        Text("Colored").foregroundColor(.red)
        ScrollView(.vertical) {
          self.column(30)
        }.frame(width: 120, height: 80)
        Rectangle(.green).frame(width: 30, height: 30).focusable().onKeyPress(.space, action: { keys += 1; return .handled })
      }
    }
    h.settle()
    let first = h.targetPixels()
    // Again: every element now has its bits.
    for _ in 0..<3 {
      h.context.invalidate(.treeOrder)
      h.step()
      h.step()
    }
    XCTAssertEqual(h.targetPixels(), first, "paint order unchanged by a rebuild")
    h.click(on: h.first(HittableView.self)!)
    XCTAssertEqual(taps, 1, "still hit")
    let scrollView = h.all(ScrollView.self).first!
    h.scroll(by: float2(0, -30), at: scrollView.position + scrollView.size * 0.5)
    h.press(.tab)
    h.press(.space)
    XCTAssertEqual(keys, 1, "focus and key order unchanged")
    XCTAssertGreaterThan(scrollView.offset.y, 0, "still scrolls")
  }

  func testTheScrollIndicatorFadesAfterScrollingStopsWithoutRestartingEveryTick() throws {
    let h = UIHarness(size: float2(200, 200)) {
      ScrollView(.vertical) {
        self.column(60)
      }
    }
    h.settle()
    let indicator = try XCTUnwrap(h.first(ScrollViewIndicator.self))
    XCTAssertEqual(indicator.opacity, 0)
    for _ in 0..<20 {
      h.scroll(by: float2(0, -10), at: float2(100, 100))
    }
    XCTAssertEqual(indicator.opacity, 1, accuracy: 0.001, "shown while scrolling")
    // The hold counts from the last scroll, not the first.
    h.advance(0.5)
    XCTAssertEqual(indicator.opacity, 1, accuracy: 0.001, "still held")
    h.scroll(by: float2(0, -10), at: float2(100, 100))
    h.advance(0.6)
    XCTAssertEqual(indicator.opacity, 1, accuracy: 0.001, "the hold was extended by the last scroll")
    h.advance(0.5)
    XCTAssertLessThan(indicator.opacity, 1, "fading")
    h.advance(0.6)
    XCTAssertEqual(indicator.opacity, 0, accuracy: 0.001, "faded after scrolling stopped")
    // And it comes back.
    h.scroll(by: float2(0, -10), at: float2(100, 100))
    XCTAssertEqual(indicator.opacity, 1, accuracy: 0.001)
  }

  // MARK: - H6.3: LazyStack index

  private func assertLengthsMatchAFullRebuild(
    _ list: LazyVStack<Row>, _ h: UIHarness, file: StaticString = #filePath, line: UInt = #line
  ) {
    h.settle()
    let incremental = list.lengthAt
    let positions = h.all(Rectangle.self).map(\.position)
    let items = list.items
    list.setItems(items, h.context)
    h.settle()
    XCTAssertEqual(list.lengthAt.count, items.count, file: file, line: line)
    XCTAssertEqual(incremental.map { $0.bitPattern }, list.lengthAt.map { $0.bitPattern }, "lengthAt", file: file, line: line)
    // The window of built rows may differ by a row or two; those built in both are placed alike.
    let again = h.all(Rectangle.self).map(\.position)
    let common = min(positions.count, again.count)
    XCTAssertGreaterThan(common, 10, file: file, line: line)
    XCTAssertEqual(Array(again.prefix(common)), Array(positions.prefix(common)), "row positions", file: file, line: line)
  }

  func testLazyStackLengthsFollowInsertRemoveAndMove() {
    let list = LazyVStack(spacing: 2, items: (0..<40).map(Row.init)) { row in
      Rectangle(.red).frame(width: 10, height: row.id % 3 == 0 ? 30 : 10)
    }
    let h = UIHarness(size: float2(200, 200)) { ScrollView(.vertical) { list } }
    h.settle()
    assertLengthsMatchAFullRebuild(list, h)

    list.insertRow(Row(id: 100), at: 2, h.context)
    list.insertRow(Row(id: 101), at: 0, h.context)
    list.insertRow(Row(id: 102), at: list.items.count, h.context)
    h.step()
    assertLengthsMatchAFullRebuild(list, h)

    list.items.firstIndex { $0.id == 5 }.map { list.removeRow(Row(id: 5), at: $0, h.context) }
    list.removeRow(Row(id: 101), at: 0, h.context)
    h.step()
    assertLengthsMatchAFullRebuild(list, h)

    // Moves: down, up, several at once, to the ends.
    var ids = list.items.map(\.id)
    ids.insert(ids.remove(at: 1), at: 6)
    list.moveRow(from: 1, to: 6, h.context)
    h.step()
    XCTAssertEqual(list.items.map(\.id), ids, "moved")
    assertLengthsMatchAFullRebuild(list, h)
    list.moveRow(from: 7, to: 0, h.context)
    list.moveRows(fromOffsets: [2, 3], toOffset: 10, h.context)
    list.moveRow(from: 0, to: list.items.count - 1, h.context)
    h.step()
    assertLengthsMatchAFullRebuild(list, h)

    // Same order as moving the array.
    var expected = list.items.map(\.id)
    list.moveRows(fromOffsets: [4], toOffset: 1, h.context)
    expected.moveElements(fromOffsets: [4], toOffset: 1)
    XCTAssertEqual(list.items.map(\.id), expected)
    h.step()
    assertLengthsMatchAFullRebuild(list, h)
  }

  func testMovingRowsKeepsTheirElementsAndPlacesThemInOrder() {
    let list = LazyVStack(items: (0..<10).map(Row.init)) { row in
      Rectangle(.red).frame(width: 10, height: 10 + Float(row.id))
    }
    let h = UIHarness(size: float2(200, 400)) { ScrollView(.vertical) { list } }
    h.settle()
    let before = h.all(Rectangle.self)
    list.moveRow(from: 0, to: 9, h.context)
    h.settle()
    let after = h.all(Rectangle.self).sorted { $0.position.y < $1.position.y }
    XCTAssertEqual(after.count, before.count)
    XCTAssertTrue(after.last === before.first, "the moved row is the same element, now last")
    var y = after[0].position.y
    for rect in after {
      XCTAssertEqual(rect.position.y, y, accuracy: 0.01)
      y += rect.size.y
    }
  }
}
