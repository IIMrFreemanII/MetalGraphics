import XCTest
@testable import ImmediateUI
@testable import MetalGraphicsCore

/// `chatTranscript`: lazy rows, pinned to the bottom, Jump to latest, sent to a row.
@MainActor
final class ImmediateChatTranscriptTests: XCTestCase {
  final class Rows: @unchecked Sendable {
    var heights: [Float]
    var recorded = Set<Int>()
    init(_ count: Int) { self.heights = (0..<count).map { Float(30 + ($0 * 37) % 90) } }
  }

  private func harness(_ rows: Rows) -> ImmediateHarness {
    ImmediateHarness(size: float2(400, 300)) { ui in
      ui.vstack(.fill()) {
        ui.chatTranscript("chat", count: rows.heights.count) { i in
          rows.recorded.insert(i)
          ui.rect(.fill, .frame(height: rows.heights[i]).help("row \(i)"))
        }
      }
    }
  }

  func testItStartsAtTheBottomAndStaysThereAsTheLastRowGrows() throws {
    let rows = Rows(500)
    let h = harness(rows)
    h.step(frames: 6)
    XCTAssertTrue(h.context.chatTranscriptIsPinned("chat"))
    let last = try XCTUnwrap(h.rect("row 499"))
    XCTAssertLessThanOrEqual(last.y + last.w, 300, "the last row is in view")
    XCTAssertLessThan(rows.recorded.count, 60, "only rows near the view are recorded")
    rows.recorded.removeAll()
    for height in stride(from: Float(150), through: 450, by: 100) {
      rows.heights[499] = height
      h.content.invalidateRender()
      h.step()
      let grown = try XCTUnwrap(h.rect("row 499"))
      XCTAssertEqual(grown.w, height, accuracy: 0.5)
      XCTAssertLessThanOrEqual(grown.y + grown.w, 300.5, "kept at the bottom in the frame it grew, at \(height)")
    }
    XCTAssertNil(h.context.node(labelled: "Jump to latest"))
  }

  func testScrollingUpUnpinsAndJumpToLatestPinsAgain() throws {
    let rows = Rows(200)
    let h = harness(rows)
    h.step(frames: 6)
    h.scroll(by: float2(0, 400), at: float2(200, 150))
    h.step(frames: 3)
    XCTAssertFalse(h.context.chatTranscriptIsPinned("chat"))
    XCTAssertNotNil(h.context.node(labelled: "Jump to latest"))
    h.tap("Jump to latest")
    h.step(frames: 4)
    XCTAssertTrue(h.context.chatTranscriptIsPinned("chat"))
    XCTAssertNotNil(h.rect("row 199"))
  }

  func testItReachesARowNeverRecorded() throws {
    let rows = Rows(2000)
    let h = harness(rows)
    h.step(frames: 4)
    XCTAssertFalse(rows.recorded.contains(700))
    h.context.chatTranscriptScroll("chat", toRow: 700)
    h.step(frames: 8)
    XCTAssertTrue(rows.recorded.contains(700))
    let row = try XCTUnwrap(h.rect("row 700"))
    XCTAssertEqual(row.y, 0, accuracy: 1, "its top at the view's top")
    XCTAssertFalse(h.context.chatTranscriptIsPinned("chat"))
  }

  func testAtRestItAsksForNoFrames() {
    let rows = Rows(300)
    let h = harness(rows)
    h.step(frames: 10)
    XCTAssertTrue(h.isIdle)
  }
}
