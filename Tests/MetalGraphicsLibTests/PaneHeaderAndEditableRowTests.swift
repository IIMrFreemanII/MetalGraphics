@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// `PaneHeader` and `EditableListRow`: the rail panels' header row and a row that renames in place.
@MainActor
final class PaneHeaderAndEditableRowTests: XCTestCase {
  func testPaneHeaderIsOneRowOf36PointsWithAHairlineUnderIt() {
    let header = PaneHeader("Outliner", detail: "12")
    let h = UIHarness(size: float2(300, 120)) { header.frame(width: 300).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
    h.settle()
    XCTAssertEqual(header.getSize().x, 300)
    XCTAssertEqual(header.getSize().y, PaneHeaderMetrics.height + 0.5, accuracy: 0.01)
    let title = try! XCTUnwrap(h.all(Text.self).first { $0.text == "Outliner" })
    XCTAssertEqual(title.position.x, PaneHeaderMetrics.inset, accuracy: 0.5)
    let detail = try! XCTUnwrap(h.all(Text.self).first { $0.text == "12" })
    XCTAssertGreaterThan(detail.position.x, title.position.x + title.getSize().x)
  }

  func testPaneHeaderSettersSkipUnchangedValues() {
    let header = PaneHeader("Lights")
    let h = UIHarness(size: float2(300, 60)) { header }
    h.settle()
    header.setDetail("3", h.context)
    header.setTitle("Lamps", h.context)
    h.settle()
    XCTAssertEqual(header.detail, "3")
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "Lamps" })
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "3" })
    header.setDetail("3", h.context)
    header.setTitle("Lamps", h.context)
    XCTAssertTrue(h.isIdle, "an unchanged value invalidates nothing")
  }

  private func editable(_ onRename: @escaping (String) -> Void) -> (EditableListRow, UIHarness) {
    let row = EditableListRow("Key Light", badge: "L", badgeColor: .hue(.orange), selected: false)
    row.onRename = onRename
    let h = UIHarness(size: float2(300, 80)) { row.frame(width: 300).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
    h.settle()
    return (row, h)
  }

  func testAFlashedRowShowsAnAccentHighlightThatFadesAndThenGoesIdle() {
    let (row, h) = self.editable { _ in }
    let point = float2(200, 12)
    let before = h.pixel(at: point)
    row.flash(h.context)
    h.step(frames: 2)
    let lit = h.pixel(at: point)
    XCTAssertNotEqual(lit, before, "the accent highlight is drawn")
    XCTAssertNotNil(h.settle(), "the fade ends")
    XCTAssertEqual(h.pixel(at: point), before, "and leaves the row as it was")
    let renders = h.renders
    h.step(frames: 30)
    XCTAssertEqual(h.renders, renders, "nothing draws once it has faded")
  }

  func testReturnCommitsTheTypedTextOnce() {
    var renamed: [String] = []
    let (row, h) = self.editable { renamed.append($0) }
    row.beginEditing()
    h.settle()
    XCTAssertTrue(row.isEditing)
    XCTAssertNotNil(h.first(TextField.self))
    h.type("Fill")
    h.press(.return)
    h.settle()
    XCTAssertEqual(renamed, ["Fill"], "the label was all selected, so typing replaced it")
    XCTAssertFalse(row.isEditing)
    XCTAssertNil(h.first(TextField.self))
    XCTAssertEqual(row.label, "Key Light", "the caller sets the label")
  }

  func testEscapeCancelsAndRestoresTheLabel() {
    var renamed: [String] = []
    let (row, h) = self.editable { renamed.append($0) }
    row.beginEditing()
    h.settle()
    h.type("Nope")
    h.press(.escape)
    h.settle()
    XCTAssertEqual(renamed, [])
    XCTAssertFalse(row.isEditing)
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "Key Light" })
  }

  func testFocusLeavingCommits() {
    var renamed: [String] = []
    let (row, h) = self.editable { renamed.append($0) }
    row.beginEditing()
    h.settle()
    h.type("Rim")
    h.click(at: float2(150, 70))
    h.settle()
    XCTAssertEqual(renamed, ["Rim"])
    XCTAssertFalse(row.isEditing)
  }

  func testWrapRowShowsTheWrappedRowAndTheActivationStillReports() {
    var activated = 0
    var menuOpened = false
    let row = EditableListRow("Mesh", badge: "M", badgeColor: .hue(.blue))
    row.onActivate = { _ in activated += 1 }
    row.wrapRow { $0.contextMenu { MenuItem("Rename") { menuOpened = true } } }
    let h = UIHarness(size: float2(300, 80)) { row.frame(width: 300).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
    h.settle()
    h.click(at: float2(100, 13))
    XCTAssertEqual(activated, 1)
    h.rightClick(at: float2(100, 13))
    h.settle()
    let item = try! XCTUnwrap(h.overlayAll(Text.self).first { $0.text == "Rename" })
    h.click(at: item.position + float2(4, 4))
    XCTAssertTrue(menuOpened)
  }

  func testSettersUpdateTheRow() {
    let row = EditableListRow("A", badge: "L", badgeColor: .hue(.orange))
    let h = UIHarness(size: float2(300, 60)) { row }
    h.settle()
    row.setLabel("B", h.context)
    row.setDetail("Point", h.context)
    row.setSelected(true, h.context)
    row.setBadge(letter: "S", color: .hue(.green), h.context)
    h.settle()
    XCTAssertEqual(row.label, "B")
    let texts = h.all(Text.self).map(\.text)
    XCTAssertTrue(texts.contains("B") && texts.contains("Point") && texts.contains("S"))
  }
}
