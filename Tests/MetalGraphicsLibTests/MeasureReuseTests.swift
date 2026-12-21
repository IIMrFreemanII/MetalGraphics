@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// A stack measures each child at its smallest, its largest and its share before it sizes it,
/// and a stack in a stack is asked at a few proposals of its own, each bringing its children a
/// few more. What a pass costs when one child of a chat's column changed (its transcript),
/// beside a composer of nested rows nothing touched: `measure` keeps an unchanged element's
/// answers from pass to pass, and holds more than four proposals in one.
@MainActor
final class MeasureReuseTests: XCTestCase {
  private func accessory(_ title: String) -> UIElement {
    HStack(spacing: 4) {
      Image(icon: .chevronDown).frame(width: 10, height: 10)
      Button(title) {}.buttonStyle(.borderless)
    }
    .help(title)
  }

  /// A chat's column as an app builds it: a header, the content (the transcript's place, which
  /// takes what is left) and a composer whose bar is a row of rows.
  private func column(_ content: UIElement) -> (UIElement, ChatComposer) {
    let accessories: [UIElement] = [
      Button(action: {}) { Image(icon: .chevronDown).frame(width: 12, height: 12) }.buttonStyle(.borderless).help("Attach"),
      self.accessory("Ask"), self.accessory("High"),
      HStack(spacing: 5) { Image(icon: .chevronDown).frame(width: 14, height: 14); Text("12%") }.help("Context"),
    ]
    let composer = ChatComposer(editor: Text("Message"), accessories: accessories)
    let column = VStack(spacing: 0) {
      HStack { Text("Chat"); Spacer(); Button("New") {}.buttonStyle(.bordered) }
      Divider()
      ZStack(alignment: .top) { content }.frame(maxWidth: .infinity, maxHeight: .infinity)
      composer.padding(12)
    }
    return (column, composer)
  }

  private func verifying(_ body: () throws -> Void) rethrows {
    let was = UIContext.verifiesLayout
    let failures = UIContext.layoutVerifyFailures
    UIContext.verifiesLayout = true
    defer { UIContext.verifiesLayout = was }
    try body()
    XCTAssertEqual(UIContext.layoutVerifyFailures, failures, "each incremental pass agrees with a full one")
  }

  func testAColumnChangingInsideMeasuresItsComposerOnce() throws {
    let content = Frame(height: 100) { Text("Rows") }
    let (column, _) = self.column(content)
    let h = UIHarness(size: float2(720, 600)) { column }
    XCTAssertNotNil(h.settle())
    let state = ThreadState.current
    func measured(_ height: Float) -> Int {
      let before = state.measurings
      content.setHeight(height, h.context)
      h.step()
      return state.measurings - before
    }
    // The first pass after the window's first ones measures the composer at what its column
    // offers it; those answers last.
    let first = measured(120)
    var counts: [Int] = []
    for i in 1...4 { counts.append(measured(Float(120 + 10 * i))) }
    print("MeasureReuseTests: measured \(first), then \(counts) a pass")
    // The content's own chain only: its frame, the frames around it, its text. Before, every
    // pass measured the composer's rows at every proposal again: 1,704 measures (1,256 with
    // more than four proposals a pass remembered).
    XCTAssertGreaterThan(first, 200, "the first pass measures the composer")
    for count in counts { XCTAssertLessThanOrEqual(count, 16, "an unchanged composer is not measured again") }

    // Off (as `METALGRAPHICS_LAYOUT_SKIP=0` turns it, with skipping), every pass measures it all.
    UIElement.skipsLayout = false
    defer { UIElement.skipsLayout = true }
    XCTAssertGreaterThan(measured(200), 200)
  }

  func testAChangeInsideAnUnchangedSiblingIsMeasuredAgain() throws {
    let content = Frame(height: 100) { Text("Rows") }
    let (column, composer) = self.column(content)
    let h = UIHarness(size: float2(720, 600)) { column }
    XCTAssertNotNil(h.settle())
    try self.verifying {
      content.setHeight(150, h.context)
      h.step()
      content.setHeight(160, h.context)
      h.step()
      let tall = composer.getSize().y
      // The composer's editor grows: marked, so its column measures it again.
      composer.setEditorHeight(80, h.context)
      h.step()
      XCTAssertEqual(composer.getSize().y, tall + 60, accuracy: 0.5)
      content.setHeight(170, h.context)
      h.step()
      XCTAssertEqual(composer.getSize().y, tall + 60, accuracy: 0.5)
      // A notice line above the editor: new children, measured afresh.
      composer.setNotice("Waiting for the model", h.context)
      h.step()
      XCTAssertGreaterThan(composer.getSize().y, tall + 60)
      content.setHeight(180, h.context)
      h.step()
    }
  }

  /// A lazy stack sizes rows as it is sized, and its length (what it measures at) moves with
  /// them: what it answered before it was sized does not stand in a later pass.
  func testALazyStackMeasuredAgainAfterItsRowsWereSized() throws {
    struct Row: Identifiable { let id: Int }
    let rows = (0..<40).map { Row(id: $0) }
    let lazy = LazyVStack(alignment: .leading, spacing: 4, items: rows) { row in
      Text("Row \(row.id): " + String(repeating: "a long line that wraps ", count: row.id % 4 + 1)).lineLimit(nil)
    }
    let header = Frame(height: 20) { Text("Header") }
    let h = UIHarness(size: float2(300, 400)) {
      VStack(spacing: 0) {
        header
        ScrollView(.vertical) { lazy }.frame(maxHeight: .infinity)
        HStack { Text("Footer"); Spacer(); Button("Go") {}.buttonStyle(.bordered) }
      }
    }
    XCTAssertNotNil(h.settle())
    try self.verifying {
      for height in [24, 28, 32] as [Float] {
        header.setHeight(height, h.context)
        h.step()
      }
      lazy.setItems(Array(rows.prefix(10)), h.context)
      h.step()
      header.setHeight(36, h.context)
      h.step()
    }
  }

  /// Nested stacks ask a child of theirs at more than four proposals in one pass: every one is
  /// remembered, so each is measured once.
  func testMoreThanFourProposalsInAPassAreEachMeasuredOnce() {
    var cache = MeasureCache()
    let proposals = (0..<12).map { ProposedSize(width: Float($0 * 10), height: $0 % 2 == 0 ? nil : 30) }
    for (i, p) in proposals.enumerated() { cache.store(p, float2(Float(i), 1), 7) }
    for (i, p) in proposals.enumerated() { XCTAssertEqual(cache.lookup(p, 7), float2(Float(i), 1)) }
    XCTAssertNil(cache.lookup(proposals[0], 8), "a new pass starts afresh")
    // Past the limit the oldest of the extra entries go first; the inline four stay.
    var full = MeasureCache()
    let many = (0..<(4 + Int(MeasureCache.limit) + 3)).map { ProposedSize(width: Float($0), height: nil) }
    for (i, p) in many.enumerated() { full.store(p, float2(Float(i), 0), 1) }
    XCTAssertEqual(full.lookup(many[0], 1), float2(0, 0))
    XCTAssertNil(full.lookup(many[4], 1))
    XCTAssertEqual(full.lookup(many.last!, 1), float2(Float(many.count - 1), 0))
    // Entries stored for later passes hold in them, until forgotten or in another epoch.
    var lasting = MeasureCache()
    lasting.store(proposals[0], float2(1, 1), 1, reuseEpoch: 5)
    XCTAssertEqual(lasting.lookup(proposals[0], 2, reuseEpoch: 5), float2(1, 1))
    XCTAssertNil(lasting.lookup(proposals[0], 2, reuseEpoch: 6))
    XCTAssertNil(lasting.lookup(proposals[0], 2), "not asked to reuse")
    lasting.store(proposals[1], float2(2, 2), 2, reuseEpoch: 5)
    XCTAssertEqual(lasting.lookup(proposals[0], 2), float2(1, 1), "kept into the new pass")
    lasting.forgetLaterPasses()
    XCTAssertNil(lasting.lookup(proposals[0], 3, reuseEpoch: 5))
  }
}
