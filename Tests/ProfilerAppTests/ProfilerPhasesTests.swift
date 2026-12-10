import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// CPU time by phase in the Profiler: the Stats tab's Phases view, Compare by phase, and their
/// commands (`profiler.phases`, `profiler.statsView`, `profiler.compareBy`).
final class ProfilerPhasesTests: ProfilerWindowTestCase {
  func testPhasesCommandReadsTheSamplesByPhase() async throws {
    try await run("profiler.synthetic")
    let result = try await run("profiler.phases")
    let rows = try XCTUnwrap(result["rows"].array)
    XCTAssertEqual(rows.compactMap { $0["phase"].string }, FramePhase.allCases.map(\.rawValue))
    XCTAssertGreaterThan(result["running"].number ?? 0, 100)
    let shares = rows.compactMap { $0["share"].number }.reduce(0, +)
    XCTAssertEqual(shares, 1, accuracy: 0.01, "the shares add up")
    func samples(_ phase: FramePhase) -> Double { rows.first { $0["phase"].string == phase.rawValue }?["samples"].number ?? 0 }
    // The synthetic capture's stacks name Core Text in one stack of ten: text, whatever the zone.
    XCTAssertGreaterThan(samples(.text), 0)
    XCTAssertGreaterThan(samples(.layout), 0)
    XCTAssertGreaterThan(samples(.drawing), 0)

    // A range narrows it.
    let narrow = try await run("profiler.phases", ["from": 10, "to": 19])
    XCTAssertEqual(narrow["frames"].number, 10)
    XCTAssertLessThan(narrow["running"].number ?? 0, result["running"].number ?? 0)

    do {
      _ = try await run("profiler.phases", ["baseline": true])
      XCTFail("no baseline yet")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "no_baseline")
    }
  }

  func testTheStatsTabSwitchesToPhasesByPointerAndByCommand() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.tab", ["tab": "stats"])
    XCTAssertEqual(inspect["statsView"].string, "zones")
    XCTAssertTrue(window.shows("Zone"), "the zones table's header")

    try window.tap("Phases")
    app.settle()
    XCTAssertEqual(session.statsView, .phases)
    XCTAssertEqual(inspect["statsView"].string, "phases")
    XCTAssertTrue(window.shows("ms / frame"), "the phases table: \(window.shownTexts.prefix(40))")
    XCTAssertTrue(window.shows("build drawing"))
    XCTAssertTrue(window.shownTexts.contains { $0.contains("running samples") }, "the note says what was counted")

    try await run("profiler.statsView", ["view": "zones"])
    XCTAssertEqual(session.statsView, .zones)
    XCTAssertFalse(window.shows("ms / frame"))
    do {
      _ = try await run("profiler.statsView", ["view": "flames"])
      XCTFail("an unknown view")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_argument")
    }
  }

  func testCompareByPhaseMatchesCapturesWithNoZonesInCommon() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.useAsBaseline")
    try await run("profiler.tab", ["tab": "compare"])
    let rows = try await run("profiler.compare", ["by": "phases"])["rows"].array ?? []
    XCTAssertFalse(rows.isEmpty)
    XCTAssertTrue(rows.allSatisfy { abs($0["deltaPercent"].number ?? 1) < 0.001 }, "a capture against itself: \(rows)")

    try window.tap("By phase")
    app.settle()
    XCTAssertEqual(session.compareBy, .phases)
    XCTAssertTrue(window.shows("A ms/frame"), "the phase table: \(window.shownTexts.prefix(40))")
    XCTAssertTrue(window.shows("layout"))
    try await run("profiler.compareBy", ["by": "zones"])
    XCTAssertEqual(inspect["compareBy"].string, "zones")
    XCTAssertTrue(window.shows("A mean"))

    let baseline = try await run("profiler.phases", ["baseline": true])
    XCTAssertGreaterThan(baseline["running"].number ?? 0, 0)
  }

  func testTheViewsSurviveARelaunch() async throws {
    try await run("profiler.synthetic")
    try await run("profiler.statsView", ["view": "phases"])
    try await run("profiler.compareBy", ["by": "phases"])
    let saved = try await run("state.save")
    XCTAssertEqual(saved["statsView"].string, "phases")
    session.reset()
    XCTAssertEqual(session.statsView, .zones)
    try await run("state.restore", saved)
    XCTAssertEqual(session.statsView, .phases)
    XCTAssertEqual(session.compareBy, .phases)
  }
}
