@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import ReactiveUI
import simd
import XCTest
import MetalGraphicsTesting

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

  /// A window of 200 eagerly built rows under `top`: what a change of children must not size.
  private func rowsUnder(_ top: UIElement) -> (UIHarness, VList<CostIndex>) {
    let list = VList(alignment: .leading, spacing: 2, items: (0..<200).map(CostIndex.init)) { row in
      HStack(spacing: 4) {
        Text("Label \(row.id)").frame(width: 80, alignment: .leading)
        Text("value \(row.id)")
      }
    }
    let h = UIHarness(size: float2(400, 600)) {
      VStack(alignment: .leading, spacing: 4) {
        top
        ScrollView(.vertical) { list }
      }
    }
    h.settle()
    return (h, list)
  }

  func testReplacingChildrenSizesTheirContainersOnly() {
    let slot = HStack(spacing: 4) { Text("first") }
    let (h, _) = self.rowsUnder(slot)
    for step in 0..<8 {
      let before = self.sizings
      slot.replaceChildren((0...step % 3).map { Text("item \(step).\($0)") }, h.context)
      h.step()
      // The new texts, the slot, the stack around it and the root; the 200 rows are skipped.
      XCTAssertLessThan(self.sizings - before, 12, "replace \(step)")
    }
    self.verifying {
      for step in 0..<4 {
        slot.replaceChildren((0...step).map { Text(String(repeating: "wide ", count: $0 + 1)) }, h.context)
        h.step()
      }
    }
  }

  func testSettingAChildSizesItsContainersOnly() {
    let slot = Padding(Inset(all: 4)) { Text("first") }
    let (h, _) = self.rowsUnder(slot)
    for step in 0..<8 {
      let before = self.sizings
      slot.setChild(Text(String(repeating: "x", count: step + 1)).frame(height: Float(10 + step)), h.context)
      h.step()
      // The new frame and text, the padding, the stack around it and the root.
      XCTAssertLessThan(self.sizings - before, 12, "set \(step)")
    }
    self.verifying {
      for step in 0..<4 {
        slot.setChild(Text("child \(step)").frame(width: Float(40 * (step + 1)), height: 20), h.context)
        h.step()
      }
    }
  }

  func testInsertingIntoAnEagerListSizesTheNewRowAndItsContainersOnly() {
    let (h, list) = self.rowsUnder(Text("Title"))
    for step in 0..<6 {
      let before = self.sizings
      list.insertRow(CostIndex(id: 10_000 + step), at: 3, h.context)
      h.step()
      // The new row (its stack, frame and texts), the list, the scroll view and what is above;
      // the 200 rows already there are offered what they were and skipped.
      XCTAssertLessThan(self.sizings - before, 20, "insert \(step)")
      let removing = self.sizings
      list.removeRow(CostIndex(id: 10_000 + step), at: 3, h.context)
      h.step()
      XCTAssertLessThan(self.sizings - removing, 20, "remove \(step)")
    }
    self.verifying {
      for step in 0..<4 {
        list.insertRow(CostIndex(id: 20_000 + step), at: step * 3, h.context)
        h.step()
      }
      list.removeRow(CostIndex(id: 20_000), at: 0, h.context)
      h.step()
    }
  }

  // MARK: - Drawing

  /// s2's stress rows: eight labels a row, most of the rows below the scroll view's clip.
  private func stressRows(_ count: Int) -> UIHarness {
    UIHarness(size: float2(400, 300)) {
      ScrollView(.vertical) {
        VList(alignment: .leading, spacing: 2, items: (0..<count).map(CostIndex.init)) { row in
          HStack(spacing: 0) {
            Text("r\(row.id) a").frame(width: 50, alignment: .leading)
            Text("r\(row.id) b").frame(width: 50, alignment: .leading)
            Text("r\(row.id) c").frame(width: 50, alignment: .leading)
            Text("r\(row.id) d").frame(width: 50, alignment: .leading)
            Text("r\(row.id) e").frame(width: 50, alignment: .leading)
            Text("r\(row.id) f").frame(width: 50, alignment: .leading)
            Text("r\(row.id) g").frame(width: 50, alignment: .leading)
            Text("r\(row.id) h").frame(width: 50, alignment: .leading)
          }
        }
      }
    }
  }

  func testRowsOutsideTheScrollClipAreNotDrawn() {
    let h = self.stressRows(500)
    h.settle()
    h.context.invalidate(.render)
    h.step()
    // About 15 rows of 20 points show in 300; the other 485 rows' 3880 texts are skipped.
    XCTAssertGreaterThan(h.context.paintsCulled, 3700)
    h.scroll(by: float2(0, -4000), at: float2(200, 150))
    h.settle()
    h.context.invalidate(.render)
    h.step()
    XCTAssertGreaterThan(h.context.paintsCulled, 3700, "rows above the clip are skipped too")
  }

  /// Renders `h`'s current frame with and without culling and checks they match.
  private func assertCullingChangesNoPixel(_ h: UIHarness, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
    defer { UIContext.cullsOutsideClips = true }
    UIContext.cullsOutsideClips = false
    h.context.invalidate(.render)
    h.step(0)
    let full = h.targetPixels()
    XCTAssertEqual(h.context.paintsCulled, 0, file: file, line: line)
    UIContext.cullsOutsideClips = true
    h.context.invalidate(.render)
    h.step(0)
    XCTAssertGreaterThan(h.context.paintsCulled, 0, "\(label): nothing was skipped", file: file, line: line)
    XCTAssertTrue(h.targetPixels() == full, "\(label): culling changed what is drawn", file: file, line: line)
  }

  func testCullingChangesNoPixel() {
    let h = UIHarness(size: float2(300, 240)) {
      VStack(alignment: .leading, spacing: 6) {
        // Overhanging glyphs at a clip's edge: big italic text, half scrolled out.
        ScrollView(.vertical) {
          VList(alignment: .leading, spacing: 0, items: (0..<40).map(CostIndex.init)) { row in
            HStack(spacing: 6) {
              Rectangle(.red).frame(width: 10, height: 10)
              Text("Jjgy \(row.id) ƒ").font(.system(size: 26)).italic()
              Text("detail").background(.blue, in: .rect(cornerRadius: 6))
            }
            .offset(x: 3, y: 5)
          }
        }
        .frame(height: 110)
        .cornerRadius(12)
        // A shadow reaches past its element, so it is drawn even when the element is clipped.
        ScrollView(.vertical) {
          VList(alignment: .leading, spacing: 4, items: (0..<30).map(CostIndex.init)) { row in
            Text("shadowed \(row.id)").shadow(radius: 6, y: 4)
          }
        }
        .frame(height: 80)
      }
      .padding(8)
    }
    h.settle()
    self.assertCullingChangesNoPixel(h, "at the top")
    for (step, delta) in [Float(-37), -211, -13, -400].enumerated() {
      h.scroll(by: float2(0, delta), at: float2(150, 60))
      h.scroll(by: float2(0, delta / 2), at: float2(150, 180))
      h.settle()
      self.assertCullingChangesNoPixel(h, "scroll \(step)")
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
