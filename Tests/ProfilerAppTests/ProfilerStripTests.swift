import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The frame strip in the app, by pointer: what a click, a drag and the wheel on its bars do to the
/// selection, the range, the timeline and Follow. (`ImmediateProfilingWidgetTests` covers the widget
/// alone; these cover what the app does with its results.)
final class ProfilerStripTests: ProfilerWindowTestCase {
  /// A click on a bar selects that frame, and the timeline and the inspector follow it.
  func testClickingABarSelectsThatFrame() async throws {
    try await run("profiler.synthetic")
    let first = session.firstVisibleFrame
    window.click(at: try stripPoint(column: 3))
    app.settle()
    XCTAssertEqual(session.selectedFrame, first + 3)
    XCTAssertEqual(inspect["selectedFrame"].int, first + 3)
    XCTAssertNil(session.selectedZone, "a new frame clears the zone")
    // The timeline is fitted on the frame.
    let frame = session.withLock { session.capture.frames[first + 3] }
    let start = session.ms(frame.start), end = session.ms(frame.end)
    XCTAssertLessThanOrEqual(session.visibleStart, start)
    XCTAssertGreaterThanOrEqual(session.visibleEnd, end)
    XCTAssertLessThan(session.visibleEnd - session.visibleStart, (end - start) * 4, "fitted, not the whole capture")

    window.click(at: try stripPoint(column: 10))
    app.settle()
    XCTAssertEqual(session.selectedFrame, first + 10)
  }

  /// A drag across bars selects a range: the header and the tabs then summarise those frames.
  func testDraggingAcrossBarsSelectsARange() async throws {
    try await run("profiler.synthetic")
    let first = session.firstVisibleFrame
    window.drag(from: try stripPoint(column: 2), to: try stripPoint(column: 12))
    app.settle()
    XCTAssertEqual(session.frameRange, (first + 2)..<(first + 13))
    XCTAssertEqual(inspect["range"]["from"].int, first + 2)
    XCTAssertEqual(inspect["range"]["to"].int, first + 12)
    XCTAssertEqual(inspect["header"]["summaryOf"], "range")
    XCTAssertEqual(inspect["header"]["live"]["frames"].int, 11)
    let update = try XCTUnwrap(session.statsRows().first { $0.zone == "update" })
    XCTAssertEqual(update.count, 11, "the Stats tab counts only the range's frames")
    // The command counts what it is asked for: the whole capture unless given `from` and `to`.
    let zones = try await run("profiler.zones", ["from": .number(Double(first + 2)), "to": .number(Double(first + 12))])
    XCTAssertEqual(zones["zones"].array?.first { $0["name"] == "update" }?["count"].int, 11)
  }

  /// The wheel scrolls whole frames, and a click after it picks the bar under the pointer.
  func testTheWheelScrollsAndAClickStillPicksTheBarUnderThePointer() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 0])
    XCTAssertEqual(session.firstVisibleFrame, 0)
    // Content moving left by five bars: five frames later.
    window.scroll(by: float2(0, -35), at: try stripPoint(column: 4))
    app.settle()
    XCTAssertEqual(session.firstVisibleFrame, 5)
    window.click(at: try stripPoint(column: 0))
    app.settle()
    XCTAssertEqual(session.selectedFrame, 5)
    window.scroll(by: float2(14, 0), at: try stripPoint(column: 4))
    app.settle()
    XCTAssertEqual(session.firstVisibleFrame, 3)
  }

  /// The strip never scrolls past either end.
  func testTheWheelStopsAtTheEnds() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 0])
    window.scroll(by: float2(0, 700), at: try stripPoint(column: 4))
    app.settle()
    XCTAssertEqual(session.firstVisibleFrame, 0)
    window.scroll(by: float2(0, -7000), at: try stripPoint(column: 4))
    app.settle()
    XCTAssertEqual(session.firstVisibleFrame, max(frameCount - (try stripColumns()), 0))
  }

  /// Selecting a frame out of view (by command) scrolls the strip to show it.
  func testSelectingAFrameOutOfViewRevealsIt() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 0])
    XCTAssertEqual(session.firstVisibleFrame, 0)
    let columns = try stripColumns()
    let target = min(columns + 40, frameCount - 1)
    try await run("profiler.selectFrames", ["frame": .number(Double(target))])
    let first = session.firstVisibleFrame
    XCTAssertTrue((first..<(first + columns)).contains(target), "frame \(target) in \(first)..<\(first + columns)")
    // Selecting one already in view leaves the strip where it is.
    try await run("profiler.selectFrames", ["frame": .number(Double(first + 1))])
    XCTAssertEqual(session.firstVisibleFrame, first)
  }

  /// While recording with Follow on the strip shows the newest frames; a click or the wheel turns
  /// Follow off, and turning it back on jumps to the end again.
  func testFollowPinsTheNewestFramesUntilAClickOrTheWheel() throws {
    try startRecording()
    let columns = try stripColumns()
    let wanted = columns + 30
    emitFrames(wanted)
    XCTAssertTrue(waitFor(10) { self.frameCount >= wanted }, "\(frameCount) of \(wanted) frames")
    session.changed()
    app.settle()
    XCTAssertTrue(session.follow)
    XCTAssertEqual(session.firstVisibleFrame, frameCount - columns, "pinned to the newest")

    window.click(at: try stripPoint(column: 2))
    app.settle()
    XCTAssertFalse(session.follow, "a click picks a frame and stops following")
    XCTAssertEqual(session.selectedFrame, frameCount - columns + 2)

    session.setFollow(true)
    app.settle()
    XCTAssertEqual(session.firstVisibleFrame, frameCount - columns)
    window.scroll(by: float2(0, 70), at: try stripPoint(column: 2))
    app.settle()
    XCTAssertFalse(session.follow, "the wheel stops following")
    XCTAssertEqual(session.firstVisibleFrame, frameCount - columns - 10)

    session.setFollow(true)
    app.settle()
    XCTAssertEqual(session.firstVisibleFrame, frameCount - columns, "back at the end")
    XCTAssertEqual(session.selectedFrame, frameCount - 1, "following selects the newest drawn frame")
  }

  /// Not recording, a click leaves Follow as it was: it means something only while recording.
  func testAClickOnACaptureLeavesFollowAlone() async throws {
    try await run("profiler.synthetic")
    XCTAssertTrue(session.follow)
    window.click(at: try stripPoint(column: 1))
    app.settle()
    XCTAssertTrue(session.follow)
  }

  /// The frames header's statistics follow a capture opened at once, and after Stop: only a
  /// recording's stream of frames is throttled (to four updates a second).
  func testTheFramesHeaderShowsTheCapturesStatisticsAtOnce() async throws {
    XCTAssertTrue(window.shows("no frames"))
    try await run("profiler.synthetic")
    let expected = session.frameStatsText
    XCTAssertTrue(expected.hasPrefix("mean "), expected)
    XCTAssertTrue(window.shows(expected), "\(window.shownTexts)")
    // A range changes them at once too.
    try await run("profiler.selectFrames", ["from": 10, "to": 19])
    XCTAssertTrue(window.shows(session.frameStatsText), "\(window.shownTexts)")
  }

  func testTheFramesHeaderIsCurrentAfterStop() throws {
    try startRecording()
    emitFrames(30, interval: 0.001)
    XCTAssertTrue(waitFor(5) { self.frameCount >= 30 })
    try session.stop()
    app.settle()
    XCTAssertTrue(window.shows(session.frameStatsText), "\(session.frameStatsText) in \(window.shownTexts)")
  }
}
