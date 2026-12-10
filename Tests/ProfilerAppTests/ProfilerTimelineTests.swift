import Foundation
import MetalGraphicsAutomation
import MetalGraphicsCore
import ProfilerModel
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The timeline in the app, by pointer: a click selects a zone, a drag and the sideways wheel pan,
/// ⌥ and the wheel zoom about the pointer, and the lanes show only with their data.
final class ProfilerTimelineTests: ProfilerWindowTestCase {
  private let track = "Window Editor"

  private func loadAndPick(_ frame: Int = 120) async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": .number(Double(frame))])
  }

  /// The widest top-level zone in view on the window's track: its position in the track's
  /// columns, its index in the thread and its middle in milliseconds.
  private func widestTopZone() throws -> (position: Int, index: Int, thread: UInt32, name: String, middle: Double) {
    let data = try XCTUnwrap(session.timelineTracks().first { $0.name == track }, "\(session.timelineTracks().map(\.name))")
    let z = data.zones
    var best = -1
    for i in z.start.indices where z.depth[i] == 0 {
      let visible = min(z.end[i], session.visibleEnd) - max(z.start[i], session.visibleStart)
      if best < 0 || visible > min(z.end[best], session.visibleEnd) - max(z.start[best], session.visibleStart) { best = i }
    }
    XCTAssertGreaterThanOrEqual(best, 0)
    let middle = (max(z.start[best], session.visibleStart) + min(z.end[best], session.visibleEnd)) / 2
    return (best, data.indices[best], data.thread, z.names[Int(z.name[best])], middle)
  }

  /// A click on a zone selects it, and the inspector shows it.
  func testClickingAZoneSelectsIt() async throws {
    try await loadAndPick()
    let bounds = try XCTUnwrap(item(track), "\(itemLabels())").bounds
    let zone = try widestTopZone()
    // Row 0 is the top 18 points.
    window.click(at: float2(x(ofMilliseconds: zone.middle, in: bounds), bounds.y + 9))
    app.settle()
    XCTAssertEqual(session.selectedZone, ZoneRef(thread: zone.thread, index: zone.index))
    XCTAssertEqual(inspect["selectedZone"]["name"].string, zone.name)
    XCTAssertTrue(window.shows(zone.name), "\(window.shownTexts)")
    XCTAssertFalse(window.shows("Click a zone in the timeline"), "the inspector left its empty state")
    // The selection is drawn on the track: the selected column is that zone.
    let data = try XCTUnwrap(session.timelineTracks().first { $0.name == track })
    XCTAssertEqual(data.selected, zone.position)
  }

  /// A click where there is no zone leaves the selection alone.
  func testClickingBelowTheZonesSelectsNothing() async throws {
    try await loadAndPick()
    try await run("profiler.selectZone", ["name": "layout"])
    let selected = session.selectedZone
    XCTAssertNotNil(selected)
    let bounds = try XCTUnwrap(item(track)).bounds
    // In the track's header column, left of the zones.
    window.click(at: float2(bounds.x - 40, bounds.y + 9))
    app.settle()
    XCTAssertEqual(session.selectedZone, selected)
  }

  /// A drag pans the window by the distance in time: the content follows the pointer.
  func testADragPansTheTimeline() async throws {
    try await loadAndPick()
    let bounds = try XCTUnwrap(item(track)).bounds
    let start = session.visibleStart, end = session.visibleEnd
    let perPoint = (end - start) / Double(bounds.z)
    let y = bounds.y + bounds.w - 2
    window.drag(from: float2(bounds.x + 300, y), to: float2(bounds.x + 200, y), steps: 5)
    app.settle()
    XCTAssertEqual(session.visibleStart, start + 100 * perPoint, accuracy: perPoint * 2, "dragging left shows later times")
    XCTAssertEqual(session.visibleEnd - session.visibleStart, end - start, accuracy: 1e-9, "a pan keeps the span")
    XCTAssertEqual(inspect["visible"]["start"].double ?? 0, session.visibleStart, accuracy: 1e-6)
  }

  /// The sideways wheel pans too; the plain vertical wheel scrolls the tracks instead.
  func testTheSidewaysWheelPans() async throws {
    try await loadAndPick()
    let bounds = try XCTUnwrap(item(track)).bounds
    let start = session.visibleStart, end = session.visibleEnd
    let perPoint = (end - start) / Double(bounds.z)
    window.scroll(by: float2(30, 0), at: float2(bounds.x + 200, bounds.y + 9))
    app.settle()
    XCTAssertEqual(session.visibleStart, start - 30 * perPoint, accuracy: perPoint, "content moving right shows earlier times")
    let panned = session.visibleStart
    window.scroll(by: float2(0, 30), at: float2(bounds.x + 200, bounds.y + 9))
    app.settle()
    XCTAssertEqual(session.visibleStart, panned, "the vertical wheel does not pan")
    XCTAssertEqual(session.visibleEnd - session.visibleStart, end - start, accuracy: 1e-9)
  }

  /// ⌥ and the wheel zoom in about the pointer: the time under it stays where it is.
  func testOptionAndTheWheelZoomAboutThePointer() async throws {
    try await loadAndPick()
    let bounds = try XCTUnwrap(item(track)).bounds
    let start = session.visibleStart, end = session.visibleEnd
    let px = bounds.x + bounds.z * 0.3
    let under = start + Double(px - bounds.x) / Double(bounds.z) * (end - start)
    window.input.keysPressed.insert(.leftAlt)
    window.scroll(by: float2(0, 50), at: float2(px, bounds.y + 9))
    window.input.keysPressed.remove(.leftAlt)
    app.settle()
    let span = session.visibleEnd - session.visibleStart
    XCTAssertEqual(span, (end - start) / exp(0.5), accuracy: (end - start) * 1e-3, "zoomed in by e^0.5")
    let after = session.visibleStart + Double(px - bounds.x) / Double(bounds.z) * span
    XCTAssertEqual(after, under, accuracy: (end - start) * 1e-3, "the time under the pointer stays put")
  }

  /// After a pan, picking another frame fits the timeline on that frame again.
  func testPickingAnotherFrameRefitsTheTimeline() async throws {
    try await loadAndPick(100)
    let bounds = try XCTUnwrap(item(track)).bounds
    let y = bounds.y + bounds.w - 2
    window.drag(from: float2(bounds.x + 300, y), to: float2(bounds.x + 100, y), steps: 5)
    app.settle()
    window.click(at: try stripPoint(column: 5))
    app.settle()
    let picked = try XCTUnwrap(session.selectedFrame)
    let frame = session.withLock { session.capture.frames[picked] }
    XCTAssertLessThanOrEqual(session.visibleStart, session.ms(frame.start))
    XCTAssertGreaterThanOrEqual(session.visibleEnd, session.ms(frame.end))
    XCTAssertLessThan(session.visibleStart, session.ms(frame.end), "the frame is in view")
  }

  /// The synthetic capture has GPU passes, samples and both counters: every lane shows.
  func testEveryLaneShowsWithItsData() async throws {
    try await loadAndPick()
    let labels = itemLabels()
    for lane in [track, "GPU", "Samples", "Allocations", "Dirty cells"] {
      XCTAssertTrue(labels.contains(lane), "\(lane) in \(labels)")
    }
  }

  /// A recording with no GPU passes, no sampler and no allocation hook shows only its threads.
  func testARecordingWithoutThemHasNoGPUSampleOrCounterLanes() throws {
    try startRecording()
    emitFrames(20)
    XCTAssertTrue(waitFor(5) { self.frameCount >= 10 })
    try session.stop()
    session.selectFrame(5)
    app.settle()
    let labels = itemLabels()
    XCTAssertTrue(labels.contains("Fake window"), "\(labels)")
    for lane in ["GPU", "Samples", "Allocations", "Dirty cells"] {
      XCTAssertFalse(labels.contains(lane), "\(lane) in \(labels)")
    }
  }
}
