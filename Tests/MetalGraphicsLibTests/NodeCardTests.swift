@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// `NodeCardMetrics` against what `NodeCardDrawing` and `NodeCard` draw.
@MainActor
final class NodeCardTests: XCTestCase {
  private let content = NodeCardContent(
    title: "KSampler", hue: .indigo,
    inputs: [NodeSocket("model", hue: .purple), NodeSocket("positive", hue: .orange, linked: false)],
    outputs: [NodeSocket("latent", hue: .pink)],
    widgets: [NodeWidget("seed", "4821"), NodeWidget("steps", "20")])

  func testSizeFollowsTheRows() {
    let size = NodeCardMetrics.size(of: self.content)
    XCTAssertEqual(size.x, NodeCardMetrics.width)
    let expected = NodeCardMetrics.headerHeight + 2 * NodeCardMetrics.rowHeight + 2 * NodeCardMetrics.widgetHeight + NodeCardMetrics.padding
    XCTAssertEqual(size.y, expected)
    var wide = self.content
    wide.width = 300
    XCTAssertEqual(NodeCardMetrics.size(of: wide).x, 300)
  }

  func testSocketsSitOnTheEdgesInRowsOfRowHeight() {
    let size = NodeCardMetrics.size(of: self.content)
    let a = NodeCardMetrics.inputSocket(0, of: self.content)
    let b = NodeCardMetrics.inputSocket(1, of: self.content)
    let out = NodeCardMetrics.outputSocket(0, of: self.content)
    XCTAssertEqual(a.x, 0)
    XCTAssertEqual(out.x, size.x)
    XCTAssertEqual(b.y - a.y, NodeCardMetrics.rowHeight)
    XCTAssertEqual(out.y, a.y, "the first output shares the first row")
    for p in [a, b, out] {
      XCTAssertGreaterThan(p.y, NodeCardMetrics.headerHeight)
      XCTAssertLessThan(p.y, size.y - NodeCardMetrics.padding, "above the widgets")
    }
  }

  func testTheElementIsTheMetricsSizeAndDrawsItsSocketsWhereTheMetricsSay() {
    let h = UIHarness(size: float2(400, 300)) {
      NodeCard(self.content).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    let card = h.first(NodeCard.self)!
    XCTAssertEqual(card.getSize(), NodeCardMetrics.size(of: self.content))
    let origin = card.position
    let background = h.pixel(at: origin + float2(150, NodeCardMetrics.headerHeight + 12))
    // A linked input's dot is filled in its hue, over the card's edge.
    let filled = h.pixel(at: origin + NodeCardMetrics.inputSocket(0, of: self.content))
    XCTAssertNotEqual(filled, background)
    // An unlinked one is a ring: its centre is the card's own colour.
    let ringCentre = h.pixel(at: origin + NodeCardMetrics.inputSocket(1, of: self.content))
    XCTAssertEqual(Float(ringCentre.x), Float(background.x), accuracy: 6)
    XCTAssertEqual(Float(ringCentre.y), Float(background.y), accuracy: 6)
    // Outputs are always filled.
    let output = h.pixel(at: origin + NodeCardMetrics.outputSocket(0, of: self.content))
    XCTAssertNotEqual(output, background)
  }

  func testLongTextTruncatesToTheWidth() {
    var long = self.content
    long.title = String(repeating: "A very long node title ", count: 10)
    long.status = "a long status text that cannot fit"
    long.inputs[0].name = String(repeating: "socket", count: 20)
    long.widgets[0].value = String(repeating: "value", count: 30)
    let layout = NodeCardLayout(long)
    XCTAssertTrue(layout.title.isTruncated)
    XCTAssertLessThanOrEqual(layout.title.size.x, long.width)
    XCTAssertLessThanOrEqual(layout.inputNames[0].size.x + layout.outputNames[0].size.x, long.width - 26)
    XCTAssertLessThanOrEqual(layout.valueWidths[0], NodeCardMetrics.valueMaxWidth)
  }

  func testSetContentInvalidatesLayoutOnlyWhenTheSizeChanges() {
    let h = UIHarness(size: float2(400, 300)) {
      NodeCard(self.content).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    h.settle()
    let card = h.first(NodeCard.self)!
    var selected = self.content
    selected.isSelected = true
    card.setContent(selected, h.context)
    h.settle()
    XCTAssertTrue(card.content.isSelected)
    var taller = selected
    taller.widgets.append(NodeWidget("cfg", "7"))
    card.setContent(taller, h.context)
    h.settle()
    XCTAssertEqual(card.getSize().y, NodeCardMetrics.size(of: taller).y)
  }
}
