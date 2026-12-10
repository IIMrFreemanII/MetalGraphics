import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The zone inspector beside the timeline: its empty state, the selected zone's numbers (checked
/// against the capture's own zone table), its statistics over the selection, its children (a click
/// selects one) and the redraws of its frame.
final class ZoneInspectorTests: ProfilerWindowTestCase {
  /// The inspector's millisecond format.
  private func ms(_ value: Double) -> String {
    value >= 100 ? String(format: "%.0f ms", value) : value >= 1 ? String(format: "%.2f ms", value) : String(format: "%.3f ms", value)
  }

  /// The selected zone as the capture holds it: duration, children and self time.
  private func selectedZoneFacts() throws -> (name: String, duration: Double, selfMs: Double, children: [String]) {
    let ref = try XCTUnwrap(session.selectedZone)
    return try session.withLock {
      let capture = session.capture
      let zones = try XCTUnwrap(capture.thread(id: ref.thread)).zones
      let i = ref.index
      let duration = capture.milliseconds(from: zones.start[i], to: zones.end[i])
      var childTotal = 0.0
      var children: [String] = []
      var k = i + 1
      while k < zones.count, zones.start[k] < zones.end[i] {
        if Int(zones.parent[k]) == i {
          childTotal += capture.milliseconds(from: zones.start[k], to: zones.end[k])
          children.append(capture.name(zones.name[k]))
        }
        k += 1
      }
      return (capture.name(zones.name[i]), duration, duration - childTotal, children)
    }
  }

  func testWithNoZoneItSaysWhatToDo() async throws {
    XCTAssertTrue(window.shows("Click a zone in the timeline"))
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 120])
    XCTAssertTrue(window.shows("Click a zone in the timeline"), "a new frame selects no zone")
    XCTAssertNil(session.inspectorModel())
  }

  /// The numbers are the zone's own, its self time is what its children leave, and the
  /// statistics and histogram cover every frame.
  func testTheSelectedZonesNumbersMatchTheCapture() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 120])
    try await run("profiler.selectZone", ["name": "layout"])
    let facts = try selectedZoneFacts()
    let model = try XCTUnwrap(session.inspectorModel())
    XCTAssertEqual(model.name, "layout")
    XCTAssertEqual(model.durationMs, facts.duration, accuracy: 1e-9)
    XCTAssertEqual(model.selfMs, facts.selfMs, accuracy: 1e-9)
    XCTAssertEqual(model.children.map(\.name), facts.children)
    XCTAssertFalse(facts.children.isEmpty, "layout has children in the synthetic capture")
    XCTAssertEqual(model.frame, 120)
    XCTAssertEqual(model.path, "update › layout")

    let stats = try XCTUnwrap(session.withLock { session.capture.zoneStats(nil) }.first { $0.name == "layout" })
    XCTAssertEqual(model.frameCount, frameCount)
    XCTAssertEqual(model.count, stats.count)
    XCTAssertEqual(model.meanMs, stats.meanMs, accuracy: 1e-9)
    XCTAssertEqual(model.p95Ms, stats.p95Ms, accuracy: 1e-9)
    XCTAssertEqual(model.maxMs, stats.maxMs, accuracy: 1e-9)
    XCTAssertEqual(model.histogram.count, 16)
    XCTAssertEqual(model.histogram.reduce(0, +), stats.count, "every occurrence is in a bar")

    // And the window shows them.
    for text in ["Duration", ms(facts.duration), "Self", ms(facts.selfMs), "#120", "Over \(frameCount) frames", "\(stats.count)",
                 ms(stats.meanMs), ms(stats.p95Ms), ms(stats.maxMs), "Children"] {
      XCTAssertTrue(window.shows(text), "\(text) in \(window.shownTexts)")
    }
    for child in facts.children { XCTAssertTrue(window.shows(child), child) }
    XCTAssertNoThrow(try helped("Durations of layout, 0 to \(ms(stats.maxMs))"), "the histogram says what it shows")
  }

  /// A range changes the statistics, not the zone.
  func testARangeChangesTheStatisticsButNotTheZone() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 120])
    try await run("profiler.selectZone", ["name": "layout"])
    let zone = session.selectedZone
    let before = try XCTUnwrap(session.inspectorModel())
    try await run("profiler.selectFrames", ["from": 100, "to": 110])
    // A range by command keeps the frame and the zone.
    XCTAssertEqual(session.selectedZone, zone)
    let after = try XCTUnwrap(session.inspectorModel())
    let stats = try XCTUnwrap(session.withLock { session.capture.zoneStats(100..<111) }.first { $0.name == "layout" })
    XCTAssertEqual(after.frameCount, 11)
    XCTAssertEqual(after.count, stats.count)
    XCTAssertEqual(after.durationMs, before.durationMs, "the zone's own numbers stay")
    XCTAssertTrue(window.shows("Over 11 frames"), "\(window.shownTexts)")
  }

  /// A click on a child selects it, and the inspector moves to it.
  func testClickingAChildSelectsIt() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 120])
    try await run("profiler.selectZone", ["name": "layout"])
    let parent = try XCTUnwrap(session.inspectorModel())
    let child = try XCTUnwrap(parent.children.first)
    try window.tap(child.name)
    app.settle()
    XCTAssertEqual(session.selectedZone, child.ref)
    let model = try XCTUnwrap(session.inspectorModel())
    XCTAssertEqual(model.name, child.name)
    XCTAssertEqual(model.durationMs, child.milliseconds, accuracy: 1e-9)
    XCTAssertTrue(model.path.hasSuffix("layout › \(child.name)"), model.path)
  }

  /// The redraws of the zone's frame are listed under it.
  func testTheFramesRedrawsAreListed() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.selectFrames", ["frame": 120])
    try await run("profiler.selectZone", ["name": "layout"])
    let model = try XCTUnwrap(session.inspectorModel())
    XCTAssertFalse(model.redraws.isEmpty, "the synthetic capture redraws every frame")
    XCTAssertTrue(window.shows("Redraws in this frame"))
    XCTAssertTrue(window.shows(try XCTUnwrap(model.redraws.first).title))
  }

  /// A selection that names no zone of the capture shows the empty state.
  func testAnUnknownZoneSelectionShowsTheEmptyState() async throws {
    try await run("profiler.synthetic")
    session.selectZone(ZoneRef(thread: 99, index: 0))
    app.settle()
    XCTAssertNil(session.inspectorModel())
    XCTAssertTrue(window.shows("Click a zone in the timeline"))
  }
}
