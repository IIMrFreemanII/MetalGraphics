@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// Round 2 of the retained-mode hot-spot fixes of `docs/HotSpotsPlan.md`: deferred scroll
/// positioning (H6.2), skipping whole subtrees that draw outside what shows (H2.2), and splicing
/// a lazy stack's rows into the tree order (H6.4). Same results as before, less work to get there.
@MainActor
final class HotSpotRetainedRound2Tests: XCTestCase {
  private struct Row: Identifiable { let id: Int }

  private var verifiedRender = false
  private var verifiedTree = false

  override func setUp() {
    super.setUp()
    self.verifiedRender = UIContext.verifiesRender
    self.verifiedTree = UIContext.verifiesTree
    UIContext.verifiesRender = true
    UIContext.verifiesTree = true
  }

  override func tearDown() {
    UIContext.verifiesRender = self.verifiedRender
    UIContext.verifiesTree = self.verifiedTree
    UIContext.skipsPaintSubtrees = true
    UIContext.splicesTreeOrder = true
    super.tearDown()
  }

  // MARK: - H6.2: deferred scroll positioning

  /// 500 rows of 20 points in a 200 point scroll view, each tagged with its id.
  private func taggedList(_ proxy: ScrollViewProxy) -> UIHarness {
    UIHarness(size: float2(200, 200)) {
      ScrollViewReader(proxy: proxy) { _ in
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, items: (0..<500).map(Row.init)) { row in
            Rectangle(.red).frame(width: 100, height: 20).id(row.id)
          }
        }
      }
    }
  }

  private func tagged(_ h: UIHarness, _ id: Int) -> IDElement? {
    h.all(IDElement.self).first { $0.id == AnyHashable(id) && $0.mounted }
  }

  func testSeveralScrollWritesInOneTickPositionTheContentOnce() throws {
    let proxy = ScrollViewProxy()
    let h = self.taggedList(proxy)
    h.settle()
    let scroll = try XCTUnwrap(h.first(ScrollView.self))
    let positionings = scroll.contentPositionings

    // A driver's writes outside the frame: stored, nothing positioned yet.
    scroll.scrollTo(offset: float2(0, 100), h.context)
    scroll.scrollTo(offset: float2(0, 200), h.context)
    scroll.scrollTo(offset: float2(0, 300), h.context)
    XCTAssertEqual(scroll.offset.y, 300)
    XCTAssertEqual(scroll.contentPositionings, positionings, "a write positions nothing")
    h.step()
    XCTAssertEqual(scroll.contentPositionings, positionings + 1, "three writes, one positioning, in the frame")
    let row15 = try XCTUnwrap(self.tagged(h, 15))
    XCTAssertEqual(row15.position.y, scroll.position.y, accuracy: 0.01, "row 15 is at the top")

    // A read right after a write sees the new positions once it flushes.
    scroll.scrollTo(offset: float2(0, 400), h.context)
    h.context.flushScrollPositions()
    let row20 = try XCTUnwrap(self.tagged(h, 20))
    XCTAssertEqual(row20.position.y, scroll.position.y, accuracy: 0.01, "row 20 at the top, read before any frame")
    XCTAssertEqual(scroll.contentPositionings, positionings + 2)

    // Scrolling to an element positions at once: its frame is right on the next read.
    proxy.scrollTo(30, anchor: .top)
    let row30 = try XCTUnwrap(self.tagged(h, 30))
    XCTAssertEqual(row30.position.y, scroll.position.y, accuracy: 0.01, "row 30 at the top right after scrollTo(id)")
    XCTAssertEqual(scroll.offset.y, 600, accuracy: 0.01)
    h.settle()
    XCTAssertEqual(row30.position.y, scroll.position.y, accuracy: 0.01, "and stays there")
  }

  func testTheWheelStillScrollsHitsAndReHoversOnceAtRest() throws {
    var taps: [Int] = []
    let h = UIHarness(size: float2(200, 200)) {
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, items: (0..<200).map(Row.init)) { row in
          Rectangle(.red).frame(width: 100, height: 20).onTap { _ in taps.append(row.id) }
        }
      }
    }
    h.settle()
    let scroll = try XCTUnwrap(h.first(ScrollView.self))
    h.move(to: float2(50, 10))
    h.settle()
    let rebuilds = h.context.hitGridRebuilds
    for _ in 0..<10 {
      h.scroll(by: float2(0, -20), at: float2(50, 10))
    }
    XCTAssertEqual(scroll.offset.y, 200, accuracy: 0.01)
    XCTAssertLessThanOrEqual(h.context.hitGridRebuilds - rebuilds, 10, "at most one grid per wheel event, none per frame")
    h.settle()
    h.click(at: float2(50, 10))
    XCTAssertEqual(taps, [10], "the row scrolled under the pointer is hit")
  }

  // MARK: - H2.2: skipping whole subtrees

  /// 500 rows of four labels in a scroll view, every row built.
  private func stressRows() -> UIHarness {
    UIHarness(size: float2(300, 240)) {
      ScrollView(.vertical) {
        VList(alignment: .leading, spacing: 0, items: (0..<500).map(Row.init)) { row in
          HStack(spacing: 0) {
            Text("r\(row.id) a").frame(width: 60, alignment: .leading)
            Text("r\(row.id) b").frame(width: 60, alignment: .leading)
            Text("r\(row.id) c").frame(width: 60, alignment: .leading)
            Text("r\(row.id) d").frame(width: 60, alignment: .leading)
          }
          .frame(height: 20)
        }
      }
    }
  }

  func testAListScrolledToTheMiddleWalksOnlyTheRowsInViewAndDrawsTheSame() throws {
    let failures = UIContext.renderVerifyFailures
    let h = self.stressRows()
    h.settle()
    let scroll = try XCTUnwrap(h.first(ScrollView.self))
    scroll.scrollTo(offset: float2(0, 5000), h.context)
    h.settle()
    h.context.invalidate(.render)
    h.step()
    // 12 rows show in 240 points: about 48 labels, and the scroll indicator.
    XCTAssertGreaterThan(h.context.paintsCulled, 1900, "the other rows are not drawn")
    XCTAssertLessThan(h.context.paintsWalked, 120, "the rows outside are skipped whole, not walked")
    XCTAssertGreaterThan(h.context.paintGroupsSkipped, 0)
    let skipped = h.targetPixels()

    UIContext.skipsPaintSubtrees = false
    h.context.invalidate(.render)
    h.step(0)
    XCTAssertGreaterThan(h.context.paintsWalked, 1900, "walked one by one")
    XCTAssertEqual(h.targetPixels(), skipped, "skipping changed what is drawn")
    UIContext.skipsPaintSubtrees = true

    // A frame that moves nothing refreshes no bounds.
    h.context.invalidate(.render)
    h.step(0)
    XCTAssertEqual(h.context.paintGroupsRefreshed, 0, "nothing moved: no bounds recomputed")
    // Scrolling recomputes the content's, and still skips.
    h.scroll(by: float2(0, -60), at: float2(150, 120))
    h.settle()
    XCTAssertLessThan(h.context.paintsWalked, 120)
    XCTAssertEqual(UIContext.renderVerifyFailures, failures, "every frame drew what a walk without skipping draws")
  }

  /// s2's shape: a bar whose width changes every frame above a scroll view of 500 rows of eight
  /// labels. The stack around the bar is laid out again in place each frame; that must not
  /// recompute the bounds of every row (it did: all 507 groups, 4,000 `paintBounds` a frame).
  func testAContainerLaidOutAgainInPlaceRefreshesOnlyThePathToWhatChanged() throws {
    let failures = UIContext.renderVerifyFailures
    let bar = Frame(width: 0, height: 8) { Rectangle(.red) }
    let h = UIHarness(size: float2(960, 712)) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Redraw")
        bar
        ScrollView {
          VList(alignment: .leading, spacing: 2, items: (0..<500).map(Row.init)) { row in
            HStack(spacing: 0) {
              Text("R\(row.id) C0").frame(width: 100, alignment: .leading)
              Text("R\(row.id) C1").frame(width: 100, alignment: .leading)
              Text("R\(row.id) C2").frame(width: 100, alignment: .leading)
              Text("R\(row.id) C3").frame(width: 100, alignment: .leading)
              Text("R\(row.id) C4").frame(width: 100, alignment: .leading)
              Text("R\(row.id) C5").frame(width: 100, alignment: .leading)
              Text("R\(row.id) C6").frame(width: 100, alignment: .leading)
              Text("R\(row.id) C7").frame(width: 100, alignment: .leading)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .padding(16)
    }
    h.settle()
    for i in 1...4 {
      bar.width = Float(i * 10)
      h.context.invalidateLayout(of: bar)
      h.step()
      // The layout check lays the whole tree out again each pass, and with it every group.
      if !UIContext.verifiesLayout {
        XCTAssertLessThan(h.context.paintGroupsRefreshed, 10, "frame \(i): only the path to the bar is recomputed")
      }
      XCTAssertGreaterThan(h.context.paintGroupsSkipped, 400, "frame \(i): the rows below the window are skipped whole")
    }
    XCTAssertEqual(UIContext.renderVerifyFailures, failures, "every frame drew what a walk without skipping draws")
  }

  func testSubtreesWithShadowsEffectsOrUnboundedDrawingAreNotSkipped() throws {
    let failures = UIContext.renderVerifyFailures
    let h = UIHarness(size: float2(300, 240)) {
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          ForEachRows(0..<60) { row in
            HStack(spacing: 0) {
              Text("row \(row)").frame(width: 80, alignment: .leading)
              Rectangle(.blue).frame(width: 30, height: 10)
            }.frame(height: 20)
          }
          // A shadow reaches past its bounds; an offset moves what is inside.
          HStack {
            Rectangle(.red).frame(width: 40, height: 20)
            Rectangle(.red).frame(width: 40, height: 20)
          }.shadow(radius: 8, y: 4)
          HStack {
            Rectangle(.green).frame(width: 40, height: 20)
            Text("moved")
          }.offset(x: 0, y: -30)
        }
      }
    }
    h.settle()
    let scroll = try XCTUnwrap(h.first(ScrollView.self))
    for target: Float in [0, 300, 900, 1200, 600] {
      scroll.scrollTo(offset: float2(0, target), h.context)
      h.settle()
      h.context.invalidate(.render)
      h.step(0)
    }
    XCTAssertEqual(UIContext.renderVerifyFailures, failures, "skipping drew exactly what culling one by one does")
  }

  // MARK: - H6.4: splicing a lazy stack's rows

  func testRowsInsertedAndRemovedInAScrolledListAreSplicedAndStayLive() throws {
    let failures = UIContext.treeVerifyFailures
    var taps: [Int] = []
    let list = LazyVStack(alignment: .leading, items: (0..<300).map(Row.init)) { row in
      HStack(spacing: 4) {
        Text("row \(row.id)").frame(width: 80, alignment: .leading)
        Button("Tap \(row.id)") { taps.append(row.id) }
      }.frame(height: 24)
    }
    var after = 0
    let h = UIHarness(size: float2(300, 320)) {
      VStack(alignment: .leading, spacing: 0) {
        ScrollView(.vertical) { list }.frame(height: 240)
        // After the list in every order: moved by each splice.
        Button("After") { after += 1 }
        HStack { Text("one"); Text("two") }
      }
    }
    h.settle()
    let scroll = try XCTUnwrap(h.first(ScrollView.self))
    scroll.scrollTo(offset: float2(0, 2400), h.context)
    h.settle()
    let rebuilds = h.context.treeRebuilds
    let splices = h.context.treeSplices

    // Scrolling mounts and unmounts rows: spliced, not rebuilt.
    for _ in 0..<6 {
      h.scroll(by: float2(0, -30), at: float2(100, 100))
    }
    h.settle()
    XCTAssertGreaterThan(h.context.treeSplices, splices, "rows coming into view are spliced in")
    XCTAssertEqual(h.context.treeRebuilds, rebuilds, "and the whole order is not rebuilt")

    // Inserted and removed in view.
    let first = Int(scroll.offset.y / 24)
    list.insertRow(Row(id: 1000), at: first + 1, h.context)
    list.insertRow(Row(id: 1001), at: first + 3, h.context)
    h.settle()
    list.removeRow(list.items[first + 2], at: first + 2, h.context)
    h.settle()
    XCTAssertEqual(h.context.treeRebuilds, rebuilds, "inserts and removes in view are spliced too")
    XCTAssertEqual(UIContext.treeVerifyFailures, failures, "every splice left what a whole rebuild gives")

    // The new rows are hit, and so is what comes after the list.
    let inserted = try XCTUnwrap(h.all(Text.self).first { $0.mounted && $0.text == "Tap 1001" })
    h.click(at: inserted.position + inserted.size * 0.5)
    XCTAssertEqual(taps, [1001])
    let afterButton = try XCTUnwrap(h.all(Text.self).first { $0.text == "After" })
    h.click(at: afterButton.position + afterButton.size * 0.5)
    XCTAssertEqual(after, 1)
  }

  func testRowsWithFocusablesFallBackToARebuildAndTabReachesTheNewRows() throws {
    let failures = UIContext.treeVerifyFailures
    var focused: [Int] = []
    let list = LazyVStack(alignment: .leading, items: (0..<100).map(Row.init)) { row in
      Rectangle(.red).frame(width: 100, height: 20)
        .focusable()
        .onFocusChange { if $0 { focused.append(row.id) } }
    }
    let h = UIHarness(size: float2(200, 200)) { ScrollView(.vertical) { list } }
    h.settle()
    let scroll = try XCTUnwrap(h.first(ScrollView.self))
    scroll.scrollTo(offset: float2(0, 1000), h.context)
    h.settle()
    let rebuilds = h.context.treeRebuilds
    list.insertRow(Row(id: 500), at: 50, h.context)
    h.settle()
    XCTAssertGreaterThan(h.context.treeRebuilds, rebuilds, "focusable rows are collected with the whole order")
    // Clicked: focused.
    let rows = h.all(FocusableElement.self).filter(\.mounted).sorted { $0.position.y < $1.position.y }
    let inserted = try XCTUnwrap(rows.first { abs($0.position.y - (scroll.position.y + 50 * 20 - 1000)) < 0.5 })
    h.click(at: inserted.position + float2(10, 10))
    XCTAssertEqual(focused.last, 500)
    // Tab: the row after it.
    h.press(.tab)
    XCTAssertEqual(focused.last, 50)
    XCTAssertEqual(UIContext.treeVerifyFailures, failures)
  }
}

/// Rows of a plain `VStack`, for a test that needs no list.
@MainActor
private func ForEachRows(_ range: Range<Int>, _ row: (Int) -> UIElement) -> UIElement {
  let stack = VStack(alignment: .leading, spacing: 0)
  stack.applyContent(range.map(row))
  return stack
}
