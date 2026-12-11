@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import simd
import XCTest

/// `Graphics2D.endFrame`: shapes filed in draw order instead of sorted per cell, hashes made
/// where shapes are appended, and shape buffers copied from the first shape that changed.
@MainActor
final class RendererFilingTests: XCTestCase {
  private let size = float2(240, 200)

  private func makeGraphics() -> (Graphics2D, MTLTexture) {
    let graphics = Graphics2D()
    graphics.size = self.size
    return (graphics, Graphics2D.makeOffscreenTarget(size: self.size, pixelsPerPoint: 2))
  }

  /// Overlapping shapes of every filed type, texts with underlines wrapped over lines (their
  /// glyphs and underlines share a depth), shadows and a clip.
  private func drawBusyFrame(_ graphics: Graphics2D) {
    graphics.draw(square: Square(position: float2(0, 0), size: float2(200, 140), rotation: 0, color: float4(0.9, 0.9, 0.95, 1)))
    graphics.draw(circle: Circle2D(position: float2(20, 10), radius: 40, color: float4(1, 0, 0, 0.5)))
    graphics.draw(line: Line(start: float2(-100, -60), end: float2(100, 60), color: float4(0, 0, 1, 1), thickness: 4))
    graphics.draw(roundedRect: float2(-60, -40), size: float2(120, 80), radii: float4(repeating: 12), color: float4(0, 0.6, 0.2, 0.6))
    graphics.draw(stroke: float2(-90, 40), to: float2(90, -50), width: 6, color: float4(0.8, 0.3, 0, 1))
    let underlined = TextRunInput(
      string: "Underlined words that wrap over several lines in a narrow box",
      style: TextRunStyle(font: TextStyle(fontSize: 14).textFont, underline: true, strikethrough: false)
    )
    let layout = layoutText(runs: [underlined], paragraph: TextParagraph(), maxSize: float2(90, 200), keepsFirstLine: false)
    graphics.draw(textLayout: layout, at: float2(-50, -70), color: .black)
    graphics.addShadow(ShadowState(color: float4(0, 0, 0, 0.5), sigma: 3, offset: float2(2, 3)))
    _ = graphics.draw(text: "Shadowed text", at: float2(-100, 20), style: TextStyle(fontSize: 18))
    graphics.draw(roundedRect: float2(0, 0), size: float2(60, 50), radii: float4(repeating: 6), color: float4(0.2, 0.2, 0.9, 1))
    graphics.resetShadows()
    graphics.setClip(min: float2(-80, -80), max: float2(40, 40))
    _ = graphics.draw(text: "Clipped under the glass", at: float2(-110, -20), style: TextStyle(fontSize: 16))
    graphics.resetClip()
    graphics.draw(glass: float2(-30, -30), size: float2(100, 70), radii: float4(repeating: 10), material: graphics.theme[.popover], sigma: 6, opacity: 1)
    _ = graphics.draw(text: "Above the glass", at: float2(-20, -10), style: TextStyle(fontSize: 14))
    graphics.draw(circle: Circle2D(position: float2(60, 30), radius: 25, color: float4(1, 1, 0, 0.7)))
  }

  func testCellsHoldWhatTheDepthSortGave() {
    let (graphics, target) = self.makeGraphics()
    graphics.render(into: target, pixelsPerPoint: 2) { _ in self.drawBusyFrame(graphics) }
    XCTAssertTrue(graphics.drawLogNamesEveryShapeOnce)

    let grid = graphics.grid
    var types = Set<Int32>()
    var crowded = 0
    var equalDepths = 0
    for cell in grid.shapesPerCell.prefix(grid.cells.count) {
      let expected = GraphicsGrid2D.sortedByDepth(cell)
      XCTAssertEqual(cell.map { [Int($0.shape.shapeType), Int($0.shape.index)] }, expected.map { [Int($0.shape.shapeType), Int($0.shape.index)] })
      XCTAssertEqual(cell.map(\.shape.depth), expected.map(\.shape.depth))
      XCTAssertEqual(cell.map(\.shape.depth), cell.map(\.shape.depth).sorted(by: >), "topmost first")
      for filed in cell { types.insert(filed.shape.shapeType) }
      if cell.count >= 6 { crowded += 1 }
      equalDepths += zip(cell, cell.dropFirst()).filter { $0.shape.depth == $1.shape.depth }.count
    }
    XCTAssertGreaterThanOrEqual(types.count, 5, "shapes of several types overlapped")
    XCTAssertGreaterThan(crowded, 0)
    XCTAssertGreaterThan(equalDepths, 0, "a text's glyphs and underlines share a depth")
  }

  func testStoredHashesMatchFreshOnes() {
    let (graphics, target) = self.makeGraphics()
    graphics.render(into: target, pixelsPerPoint: 2) { _ in self.drawBusyFrame(graphics) }
    XCTAssertGreaterThan(graphics.glyphCount, 0)
    XCTAssertTrue(graphics.storedHashesMatch)
  }

  /// Only the last text changes: the shapes before it are not copied again, and the frame is the
  /// one a full upload draws.
  func testUploadStartsAtTheFirstChangedGlyph() {
    func draw(_ graphics: Graphics2D, last: String) {
      for row in 0 ..< 6 {
        _ = graphics.draw(text: "Static row \(row)", at: float2(-100, Float(row) * 24 - 90), style: TextStyle(fontSize: 14))
      }
      _ = graphics.draw(text: last, at: float2(-100, 70), style: TextStyle(fontSize: 14))
    }
    let (graphics, target) = self.makeGraphics()
    graphics.render(into: target, pixelsPerPoint: 2) { _ in draw(graphics, last: "Last: one") }
    XCTAssertEqual(graphics.uploadStarts.glyphs, 0, "the first frame copies everything")
    let firstFrameGlyphs = graphics.glyphCount

    // Identical: nothing to copy.
    graphics.render(into: target, pixelsPerPoint: 2) { _ in draw(graphics, last: "Last: one") }
    XCTAssertEqual(graphics.uploadStarts.glyphs, graphics.glyphCount)

    graphics.render(into: target, pixelsPerPoint: 2) { _ in draw(graphics, last: "Last: two") }
    let start = graphics.uploadStarts.glyphs
    let staticGlyphs = firstFrameGlyphs - "Last: one".filter { !$0.isWhitespace }.count
    XCTAssertGreaterThanOrEqual(start, staticGlyphs, "the static rows are not copied")
    XCTAssertLessThan(start, graphics.glyphCount, "something changed")
    let partial = graphics.readPixels(target).bgra

    let (fresh, freshTarget) = self.makeGraphics()
    fresh.render(into: freshTarget, pixelsPerPoint: 2) { _ in draw(fresh, last: "Last: two") }
    XCTAssertTrue(partial == fresh.readPixels(freshTarget).bgra, "a partial copy draws what a full one does")

    // A longer frame grows the buffer, which holds nothing of the last: everything is copied.
    graphics.render(into: target, pixelsPerPoint: 2) { _ in
      draw(graphics, last: "Last: two")
      for i in 0 ..< 40 { _ = graphics.draw(text: "More \(i)", at: float2(20, Float(i) * 4 - 90), style: TextStyle(fontSize: 10)) }
    }
    XCTAssertEqual(graphics.uploadStarts.glyphs, 0)
  }
}
