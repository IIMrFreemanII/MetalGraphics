@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// A lazy stack that builds rows while it is positioned — the rows a scroll view's viewport
/// turns out to show — learns their lengths inside the layout pass. When they are not what it
/// estimated, the stack's length and everything placed by it (what follows it, the scroll
/// offset of a transcript that follows the bottom) must be laid out again before the frame is
/// drawn, not left at the estimate.
@MainActor
final class LazyStackRelayoutTests: XCTestCase {
  struct Row: Identifiable { let id: Int }

  /// Rows 0–29 are 10 tall and the rest 60: the rows built before the viewport is known set an
  /// estimate the rows it shows then do not keep to.
  private static func height(_ id: Int) -> Float { id < 30 ? 10 : 60 }

  func testWhatFollowsALazyStackIsPlacedByTheRowsItMeasuredInThePass() {
    let stack = LazyVStack(alignment: .leading, items: (0..<60).map(Row.init)) { row in
      Rectangle(.accent).frame(width: 20, height: Self.height(row.id))
    }
    let footer = Rectangle(.accent)
    let h = UIHarness(size: float2(200, 400)) {
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          stack
          footer.frame(width: 20, height: 10)
        }
      }
    }
    // The first frame: rows 0–25 are built while the stack is sized, rows up to 40 or so while it
    // is positioned in the 400-point viewport, and those measure 60, not 10.
    XCTAssertGreaterThan(stack.built.upperBound, 30, "rows past the estimate's were built in the pass")
    let length = stack.rowStart(stack.items.count)
    XCTAssertEqual(stack.getSize().y, length, accuracy: 0.01, "the stack is as long as its rows, as measured in that pass")
    // The rows, end to end from the first, and the footer after them.
    let rows = h.all(Rectangle.self).filter { $0 !== footer }.sorted { $0.position.y < $1.position.y }
    XCTAssertEqual(footer.position.y - rows[0].position.y, length, accuracy: 0.01, "the footer follows the rows measured")
    var expected = rows[0].position.y
    for (index, rect) in rows.enumerated() {
      XCTAssertEqual(rect.position.y, expected, accuracy: 0.01, "row \(index)")
      expected += Self.height(index)
    }
    // And it settled in that frame: nothing is left to lay out or draw.
    let passes = h.context.layoutPasses
    XCTAssertEqual(h.settle(), 0, "the frame that measured the rows laid them out")
    h.step(frames: 5)
    XCTAssertEqual(h.context.layoutPasses, passes, "an idle window lays nothing out")
    XCTAssertTrue(h.isIdle)
  }

  func testATranscriptFollowingTheBottomShowsItsLastRowAtTheBottom() throws {
    var made: [Int: Rectangle] = [:]
    let transcript = ChatTranscript(items: (0..<120).map(Row.init)) { row in
      let rect = Rectangle(.fill)
      made[row.id] = rect
      // The last rows, which the first frame's viewport shows, are far taller than the first.
      return rect.frame(height: row.id < 90 ? 20 : 140)
    }
    let h = UIHarness(size: float2(400, 300)) { transcript }
    XCTAssertTrue(transcript.isPinnedToBottom)
    let last = try XCTUnwrap(made[119])
    XCTAssertTrue(last.mounted)
    // The last row's bottom sits at the view's bottom, above the content inset: the offset was
    // taken from the stack's length as measured, not as estimated before its rows were built.
    let view = transcript.scrollView
    let bottom = last.position.y + last.size.y
    XCTAssertEqual(bottom, view.position.y + view.size.y - ChatTranscriptMetrics.contentInset, accuracy: 0.5)
    XCTAssertEqual(transcript.offset, transcript.scrollableHeight, accuracy: 0.5)
    XCTAssertNotNil(h.settle())
    XCTAssertEqual(last.position.y + last.size.y, view.position.y + view.size.y - ChatTranscriptMetrics.contentInset, accuracy: 0.5)
  }

  func testScrollingToRowsUnlikeTheEstimateLaysThemOutInItsFrameAndIdles() {
    // Every row a new length: each pass that builds rows learns lengths unlike the estimate.
    let stack = LazyVStack(alignment: .leading, items: (0..<5000).map(Row.init)) { row in
      Rectangle(.accent).frame(width: 20, height: Float(8 + (row.id * 7919) % 97))
    }
    let h = UIHarness(size: float2(200, 300)) {
      ScrollView(.vertical) { stack }
    }
    XCTAssertNotNil(h.settle())
    for _ in 0..<20 {
      h.scroll(by: float2(0, -400), at: float2(100, 150))
      // Laid out by what it measured within the frame of the scroll.
      XCTAssertEqual(stack.getSize().y, stack.rowStart(stack.items.count), accuracy: 0.01)
      XCTAssertNotNil(h.settle())
    }
    let passes = h.context.layoutPasses
    h.step(frames: 5)
    XCTAssertEqual(h.context.layoutPasses, passes)
  }
}
