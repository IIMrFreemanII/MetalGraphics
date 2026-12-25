@testable import MetalGraphicsLib
import MetalGraphicsTesting
import XCTest

/// Titles in colours of their own, what a click on one does, and washed rows.
@MainActor final class TableMarkTests: XCTestCase {
  private struct Row: Identifiable { let id: Int }

  func testTitlesAndRows() throws {
    var tapped: [String] = []
    let h = UIHarness(size: float2(300, 120)) {
      Table(items: (0..<4).map(Row.init)) {
        TableColumn("Number", value: \Row.id) { Text("\($0.id)") }.width(100)
        TableColumn("Heat") { _ in Text("0.5") }.headerColor(.accent).onHeaderTap { tapped.append("Heat") }
      }.shaded { $0.id % 2 == 1 }
    }
    let title = try XCTUnwrap(h.all(Text.self).first { $0.text == "Heat" })
    h.click(at: title.position + 4)
    XCTAssertEqual(tapped, ["Heat"])
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "Number" })
    h.click(at: h.all(Text.self).first { $0.text == "Number" }!.position + 4)
    XCTAssertEqual(tapped, ["Heat"])
    XCTAssertTrue(h.all(Text.self).contains { $0.text == "Number ▲" })
    XCTAssertNotNil(h.settle())
    // Beside the words, in the second row and in the third.
    let rows = [1, 2].map { i in h.all(Text.self).filter { $0.text == "0.5" }[i].position.y + 4 }
    XCTAssertNotEqual(h.pixel(at: float2(290, rows[0])), h.pixel(at: float2(290, rows[1])))
  }
}
