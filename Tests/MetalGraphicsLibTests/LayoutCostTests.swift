@testable import MetalGraphicsLib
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
