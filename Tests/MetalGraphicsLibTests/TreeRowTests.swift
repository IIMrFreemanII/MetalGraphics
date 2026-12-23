@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// `TreeRow` and the arrow of an `EditableListRow`: what each click reports, and when the eye shows.
@MainActor
final class TreeRowTests: XCTestCase {
  private func harness(_ row: UIElement) -> UIHarness {
    let h = UIHarness(size: float2(300, 80)) {
      row.frame(width: 300).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    return h
  }
  private func target(_ verb: String, _ h: UIHarness) -> TreeRowTarget? { h.all(TreeRowTarget.self).first { $0.verb == verb } }

  func testTheArrowTheEyeAndTheRowReportTheirOwnClicks() throws {
    var calls: [String] = []
    let row = TreeRow("Forearm", detail: "5", depth: 1, expanded: false, visibility: .shown)
    row.onActivate = { _ in calls.append("row") }
    row.onToggle = { _ in calls.append("arrow") }
    row.onEye = { _ in calls.append("eye") }
    let h = self.harness(row)
    h.click(on: try XCTUnwrap(self.target("Open", h)))
    h.click(on: try XCTUnwrap(self.target("Hide", h)))
    h.click(at: float2(150, 12))
    XCTAssertEqual(calls, ["arrow", "eye", "row"])
    XCTAssertEqual(row.isExpanded, false, "the caller opens it")
    row.setExpanded(true, h.context)
    row.setVisibility(.hidden, h.context)
    h.settle()
    XCTAssertEqual(h.all(TreeRowTarget.self).map(\.automationLabel), ["Close Forearm", "Show Forearm"])
  }

  func testLevelsLineUpWithAndWithoutAnArrow() throws {
    func x(_ depth: Int, _ expanded: Bool?) throws -> Float {
      let h = self.harness(TreeRow("Ulna", depth: depth, expanded: expanded))
      return try XCTUnwrap(h.all(Text.self).first { $0.text == "Ulna" }).position.x
    }
    XCTAssertEqual(try x(0, nil), try x(0, true), accuracy: 0.01)
    XCTAssertEqual(try x(2, nil) - x(0, nil), 2 * TreeRowMetrics.levelIndent, accuracy: 0.01)
  }

  func testTheEyeShowsWhileHoveredAndStaysOnceSomethingIsHidden() throws {
    let row = TreeRow("Hand", detail: "16", expanded: false, visibility: .shown)
    let h = self.harness(row)
    let eye = try XCTUnwrap(h.first(TreeRowEye.self))
    XCTAssertEqual(eye.opacity, 0)
    h.move(to: float2(120, 12))
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(eye.opacity, 1)
    h.move(to: eye.child.map { _ in float2(280, 12) }!)
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(eye.opacity, 1, "the pointer on the eye is still on the row")
    h.move(to: float2(120, 70))
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(eye.opacity, 0)
    for state in [TreeRowVisibility.hidden, .partial] {
      row.setVisibility(state, h.context)
      XCTAssertNotNil(h.settle())
      XCTAssertEqual(eye.opacity, 1)
    }
    row.setVisibility(.shown, h.context)
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(eye.opacity, 0)
    let renders = h.renders
    h.step(frames: 30)
    XCTAssertEqual(h.renders, renders, "nothing draws at rest")
  }

  func testAnUnchangedValueInvalidatesNothing() {
    let row = TreeRow("Hand", detail: "16", expanded: true, selected: true, visibility: .partial, accessibilityLabel: "Left arm, Hand")
    let h = self.harness(row)
    row.setLabel("Hand", h.context)
    row.setDetail("16", h.context)
    row.setExpanded(true, h.context)
    row.setSelected(true, h.context)
    row.setVisibility(.partial, h.context)
    XCTAssertTrue(h.isIdle)
    XCTAssertEqual(row.automationLabel, "Left arm, Hand")
    XCTAssertTrue(row.automationSelected)
  }

  func testAnEditableRowGetsAnArrowThatCanComeAndGo() throws {
    var toggled = 0, activated = 0
    let row = EditableListRow("Android", badge: "A", badgeColor: .hue(.orange), arrowColumn: true, expanded: nil)
    row.onToggle = { _ in toggled += 1 }
    row.onActivate = { _ in activated += 1 }
    let h = self.harness(row)
    let label = try XCTUnwrap(h.all(Text.self).first { $0.text == "Android" }).position.x
    XCTAssertNil(self.target("Open", h))
    row.setExpanded(false, h.context)
    h.settle()
    h.click(on: try XCTUnwrap(self.target("Open", h)))
    XCTAssertEqual([toggled, activated], [1, 0])
    XCTAssertEqual(try XCTUnwrap(h.all(Text.self).first { $0.text == "Android" }).position.x, label, accuracy: 0.01)
    row.beginEditing()
    h.settle()
    XCTAssertTrue(row.isEditing)
  }

  func testATreeOfManyRowsBuildsOnlyThoseInView() {
    struct Item: Identifiable { let id: Int }
    var built = 0
    let h = UIHarness(size: float2(300, 400)) {
      ScrollView {
        LazyVStack(alignment: .leading, items: (0..<500).map(Item.init)) { item in
          built += 1
          return TreeRow("Part \(item.id)", depth: 1, visibility: .shown)
        }
      }
    }
    h.settle()
    XCTAssertGreaterThan(built, 15)
    XCTAssertLessThan(built, 60)
  }

  func testAReaderScrollsToARowThatIsNotBuilt() throws {
    struct Item: Identifiable { let id: String }
    let proxy = ScrollViewProxy()
    let h = UIHarness(size: float2(300, 400)) {
      ScrollViewReader(proxy: proxy) { _ in
        ScrollView {
          LazyVStack(alignment: .leading, items: (0..<500).map { Item(id: "Part \($0)") }) { TreeRow($0.id, depth: 1) }
            .padding(8)
        }
      }
    }
    h.settle()
    for (id, y) in [("Part 400", Float(400 - 24)), ("Part 395", 400 - 24 * 6), ("Part 3", 0)] {
      proxy.scrollTo(id)
      h.settle()
      let row = try XCTUnwrap(h.all(TreeRow.self).first { $0.label == id }, id)
      let text = try XCTUnwrap(h.all(Text.self).first { $0.text == id })
      XCTAssertEqual(text.position.y + text.getSize().y / 2, y + 12, accuracy: 1, id)
      XCTAssertFalse(row.isSelected)
    }
    let offset = try XCTUnwrap(h.first(ScrollView.self)).offset
    proxy.scrollTo("Part 900")
    h.settle()
    XCTAssertEqual(h.first(ScrollView.self)?.offset, offset, "no such row")
  }
}
