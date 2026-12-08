@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import ReactiveUI
import simd
import XCTest

// What layout costs, counted rather than timed: how often text is shaped, how many layout passes
// a scroll runs, and the prefix sums a lazy stack places its rows by. The SwiftUI benchmarks
// (`docs/Benchmarks.md`) found each of these doing work that changed nothing;
// `docs/LayoutPerformancePlan.md` says what each test holds the library to.

/// A row as a list of components builds it: the component makes its body on first mount.
@Component
final class CostRow : SingleChildElement {
  let index: Int

  init(index: Int) {
    self.index = index
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 8) {
      Text("Row \(self.index)").frame(width: 80, alignment: .leading)
      Text("detail of row \(self.index)")
    }
    .frame(height: 22)
  }
}

@MainActor
final class LayoutCostTests: XCTestCase {
  private var shapings: Int { ThreadState.current.textShapings }

  // MARK: - Text

  func testAProposalWithRoomForTheIdealLayoutShapesNothing() {
    let text = Text("A short label")
    let ideal = text.sizeThatFits(.unspecified)
    let before = self.shapings
    // A stack's share, the width it settles on, a frame wider than the text: all fit.
    for width: Float in [ideal.x, ideal.x + 0.5, 300, 1000, .infinity] {
      XCTAssertEqual(text.sizeThatFits(ProposedSize(width: width, height: nil)), ideal)
      XCTAssertEqual(text.sizeThatFits(ProposedSize(width: width, height: 500)), ideal)
    }
    XCTAssertEqual(self.shapings, before, "a width at or above the ideal one reuses the ideal layout")
  }

  func testATextInAStackIsShapedOnceAcrossLayoutPasses() {
    let h = UIHarness(size: float2(400, 100)) {
      HStack(spacing: 8) {
        Text("Title").frame(width: 120, alignment: .leading)
        Text("A flexible detail")
        Text("and another")
      }
    }
    h.settle()
    let before = self.shapings
    for _ in 0..<10 {
      h.context.invalidate(.layout)
      h.step()
    }
    XCTAssertEqual(self.shapings, before, "a relayout that changes nothing shapes nothing")
  }

  func testAWrappingTextIsShapedOncePerNewWidth() {
    let text = Text("A sentence long enough to wrap onto several lines at narrow widths")
    _ = text.sizeThatFits(ProposedSize(width: 120, height: nil))
    let before = self.shapings
    _ = text.sizeThatFits(ProposedSize(width: 120, height: nil))
    XCTAssertEqual(self.shapings, before, "the same width again is remembered")
    let narrow = text.sizeThatFits(ProposedSize(width: 90, height: nil))
    XCTAssertEqual(self.shapings, before + 1)
    XCTAssertGreaterThan(narrow.y, 0)
  }

  // MARK: - Scrolling

  func testScrollingAListOfComponentsRunsNoLayoutPass() {
    let h = UIHarness(size: float2(300, 300)) {
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, items: (0..<100_000).map(CostIndex.init)) { item in
          CostRow(index: item.id)
        }
      }
    }
    h.settle()
    // Rows come into view and are built, mounted and sized as the content moves; the rows all
    // measure as estimated, so nothing asks for a layout pass.
    for _ in 0..<5 { h.scroll(by: float2(0, -20), at: float2(150, 150)) }
    h.settle()
    let passes = h.context.layoutPasses
    let shaped = self.shapings
    for _ in 0..<60 {
      h.scroll(by: float2(0, -20), at: float2(150, 150))
    }
    XCTAssertEqual(h.context.layoutPasses, passes, "a scroll moves content; it lays nothing out")
    XCTAssertLessThan(self.shapings - shaped, 60 * 4, "only rows coming into view are shaped")
    XCTAssertGreaterThan(self.shapings - shaped, 0, "rows did come into view")
  }

  // MARK: - Incremental layout

  private var sizings: Int { ThreadState.current.layoutSizings }

  /// Runs `body` with layout verification on: after each pass a full one must agree.
  private func verifying(_ body: () -> Void) {
    let was = UIContext.verifiesLayout
    let failures = UIContext.layoutVerifyFailures
    UIContext.verifiesLayout = true
    defer { UIContext.verifiesLayout = was }
    body()
    XCTAssertEqual(UIContext.layoutVerifyFailures, failures, "an incremental pass laid something out unlike a full one")
  }

  func testChangingOneBarsWidthSizesItsContainersOnly() {
    let bar = Rectangle(.red).frame(width: 10, height: 8)
    let h = UIHarness(size: float2(400, 400)) {
      VStack(alignment: .leading, spacing: 4) {
        bar
        ScrollView(.vertical) {
          VList(alignment: .leading, spacing: 2, items: (0..<200).map(CostIndex.init)) { row in
            HStack(spacing: 4) {
              Text("Label \(row.id)").frame(width: 80, alignment: .leading)
              Text("value \(row.id)")
            }
          }
        }
      }
    }
    h.settle()
    for width in stride(from: Float(20), through: 300, by: 20) {
      let before = self.sizings
      bar.setWidth(width, h.context)
      h.step()
      // The bar, its rectangle, the stack around it and the window's root; the scroll view
      // and its 200 rows are offered what they were and skipped.
      XCTAssertLessThan(self.sizings - before, 12, "width \(width)")
      XCTAssertEqual(bar.getSize().x, width)
    }
    self.verifying {
      for width in stride(from: Float(300), through: 20, by: -40) {
        bar.setWidth(width, h.context)
        h.step()
      }
    }
  }

  private var positionings: Int { ThreadState.current.positionRuns }

  func testChangingOneBarsWidthPositionsItsRowOnly() {
    // As in the s2 benchmark: static rows, one of which animates a bar in a fixed slot.
    let bar = Rectangle(.red).frame(width: 10, height: 6)
    let grower = Rectangle(.blue).frame(width: 10, height: 4)
    let h = UIHarness(size: float2(400, 2000)) {
      VStack(alignment: .leading, spacing: 2) {
        grower
        VList(alignment: .leading, spacing: 2, items: (0..<300).map(CostIndex.init)) { row in
          HStack(spacing: 4) {
            Text("Row \(row.id)").frame(width: 80, alignment: .leading)
            if row.id == 150 {
              bar.frame(width: 200, height: 6, alignment: .leading)
            } else {
              Rectangle(.green).frame(width: 40, height: 6)
            }
          }
        }
      }
    }
    h.settle()
    for width in stride(from: Float(20), through: 200, by: 20) {
      let before = self.positionings
      bar.setWidth(width, h.context)
      h.step()
      // The root, the stack, row 150 and what is inside it; the other 299 rows stay put.
      XCTAssertLessThan(self.positionings - before, 20, "width \(width)")
    }
    // Taller at the top: every row below moves, so each is positioned again.
    self.verifying {
      for height in stride(from: Float(8), through: 40, by: 8) {
        grower.setHeight(height, h.context)
        h.step()
        bar.setWidth(height * 3, h.context)
        h.step()
      }
    }
  }

  func testInsertingIntoALazyListSizesTheNewRowOnly() {
    let list = LazyVStack(alignment: .leading, items: (0..<1000).map(CostIndex.init)) { item in
      CostRow(index: item.id)
    }
    let h = UIHarness(size: float2(300, 300)) {
      ScrollView(.vertical) { list }
    }
    h.settle()
    for step in 0..<10 {
      let before = self.sizings
      list.insertRow(CostIndex(id: 10_000 + step), at: 3, h.context)
      h.step()
      // The new row (a component, its stack, frames and texts) and the containers above it.
      XCTAssertLessThan(self.sizings - before, 20, "insert \(step)")
      list.removeRow(CostIndex(id: 10_000 + step), at: 3, h.context)
      h.step()
    }
    self.verifying {
      for step in 0..<5 {
        list.insertRow(CostIndex(id: 20_000 + step), at: step * 2, h.context)
        h.step()
      }
      list.removeRow(CostIndex(id: 20_000), at: 0, h.context)
      h.step()
    }
  }

  func testRowsPlacedByPrefixSumsMatchAWalk() {
    var sums = PrefixSums()
    var values = (0..<257).map { _ in Double.random(in: 0...40) }
    sums.reset(count: values.count) { values[$0] }
    for _ in 0..<500 {
      let index = Int.random(in: 0..<values.count)
      let delta = Double.random(in: -10...10)
      values[index] += delta
      sums.add(delta, at: index)
      let probe = Int.random(in: 0...values.count)
      let walked = values[..<probe].reduce(0, +)
      XCTAssertEqual(sums.sum(before: probe), walked, accuracy: 1e-6)
    }
  }

  func testALazyStackPlacesRowsOfMixedLengthsWhereTheyAre() {
    struct Row: Identifiable { let id: Int }
    let h = UIHarness(size: float2(200, 200)) {
      ScrollView(.vertical) {
        LazyVStack(spacing: 2, items: (0..<50).map(Row.init)) { row in
          Rectangle(.red).frame(width: 10, height: row.id % 3 == 0 ? 30 : 10)
        }
      }
    }
    h.settle()
    let rects = h.all(Rectangle.self).sorted { $0.position.y < $1.position.y }
    XCTAssertGreaterThan(rects.count, 5)
    var expected: Float = rects[0].position.y
    for (index, rect) in rects.enumerated() {
      XCTAssertEqual(rect.position.y, expected, accuracy: 0.01, "row \(index)")
      expected += (index % 3 == 0 ? 30 : 10) + 2
    }
  }
}

/// An item that is only an index.
struct CostIndex : Identifiable {
  let id: Int
}
