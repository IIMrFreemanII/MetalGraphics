import Foundation
import ProfilerModel
import XCTest

@_spi(Testing) @testable import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Profiler

/// The bottom dock's tabs in the Profiler's window, run in memory on a synthetic capture: what
/// each shows, what a click does, and the commands that read the same data.
@MainActor
final class DockTabsTests: XCTestCase {
  private var app: HeadlessApp!
  private var window: HeadlessWindow!

  override func setUp() {
    super.setUp()
    ProfilerDock.space.resetLayout()
    ProfilerSession.shared.reset()
    app = HeadlessApp(scenes: [ProfilerApp.scene])
    window = app.launch()
    let headless = app!
    AutomationHost.settleForTesting = { _ = headless.settle(maxFrames: 120) }
    AutomationHost.serveInProcess(app, commands: ProfilerApp.automationCommands)
    app.settle()
  }

  override func tearDown() {
    AutomationHost.stopServingInProcess()
    AutomationHost.settleForTesting = nil
    app.close()
    app = nil
    ProfilerDock.space.resetLayout()
    ProfilerSession.shared.reset()
    super.tearDown()
  }

  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let result = try await XCTUnwrap(ProfilerApp.automationCommands[name], name)(arguments)
    app.settle()
    return result
  }

  /// A tool through `agent.call`, as Claude Code calls it: the text it returns.
  private func tool(_ name: String, _ arguments: AutomationValue = [:]) async throws -> String {
    let result = try await run("agent.call", ["tool": .string(name), "arguments": arguments])
    return (result["content"].array ?? []).compactMap { $0["text"].string }.joined(separator: "\n")
  }

  func testTheFlameGraphShowsTheZonesOfTheSelectedFrames() async throws {
    _ = try await run("profiler.synthetic")
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .flame)
    XCTAssertTrue(window.shows("Source"), "\(window.shownTexts)")
    XCTAssertTrue(window.shownTexts.contains { $0.hasPrefix("240 frames") }, "\(window.shownTexts)")
    let found = try await tool("ui_inspect", ["label": "Flame graph"])
    XCTAssertTrue(found.contains("Flame graph"), found)

    let flame = try await run("profiler.flame")
    let rows = try XCTUnwrap(flame["rows"].array)
    XCTAssertGreaterThan(rows.count, 5)
    XCTAssertEqual(rows[0]["name"].string, "frame")
    XCTAssertEqual(rows[0]["depth"].number, 0)

    let samples = try await run("profiler.flame", ["source": "samples"])
    XCTAssertEqual(samples["rows"].array?.first?["name"].string, "all samples")

    // A focus shows one subtree; Reset clears it.
    _ = try await run("profiler.flameFocus", ["path": ["update"]])
    XCTAssertEqual(ProfilerSession.shared.flameFocus, ["update"])
    let model = ProfilerSession.shared.flameModel()
    XCTAssertEqual(model.rows.first?.name, "update")
    XCTAssertEqual(model.nodes.x0.first, 0)
    XCTAssertEqual(model.nodes.x1.first ?? 0, 1, accuracy: 0.0001)
    try window.tap("Reset")
    app.settle()
    XCTAssertNil(ProfilerSession.shared.flameFocus)
  }

  func testTheFlameGraphSourceFollowsTheCommandAndThePicker() async throws {
    _ = try await run("profiler.synthetic")
    _ = try await run("profiler.flameSource", ["source": "samples"])
    XCTAssertEqual(ProfilerSession.shared.flameSource, .samples)
    XCTAssertTrue(ProfilerSession.shared.flameModel().isSamples)
    try window.tap("Zones")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.flameSource, .zones)
    do {
      _ = try await ProfilerApp.automationCommands["profiler.flameSource"]!(["source": "nope"])
      XCTFail("a bad source is refused")
    } catch {}
  }

  func testStatsListsTheZonesAndClickingARowSelectsTheZone() async throws {
    _ = try await run("profiler.synthetic")
    try window.tap("Stats")
    app.settle()
    XCTAssertTrue(window.shows("layout"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Zone"))
    try window.tap("layout")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.selectedZoneName, "layout")
  }

  func testStatsSortsByAHeader() async throws {
    _ = try await run("profiler.synthetic")
    try window.tap("Stats")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.statsSort, "total")
    try window.tap("Count")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.statsSort, "count")
  }

  func testRedrawsListsTheTreeAndShowsWhyTheSelectedElementRedrew() async throws {
    _ = try await run("profiler.synthetic")
    try window.tap("Redraws")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .redraws)
    // The tree is longer than the dock is tall: TextEditor is listed, below the fold.
    XCTAssertFalse(window.find(text: "TextEditor").isEmpty, "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Toolbar"))
    XCTAssertTrue(window.shows("Select an element to see what invalidated it"))
    try window.tap("Toolbar")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.selectedElement, 104)
    XCTAssertTrue(window.shows("theme"), "the cause of its redraws: \(window.shownTexts)")
    XCTAssertTrue(window.shows("Why it redrew"))
    _ = try await run("profiler.selectElement", ["element": 102])
    XCTAssertTrue(window.shows("text"), "the cause of its redraws: \(window.shownTexts)")

    let summary = try await run("profiler.redraws")
    XCTAssertGreaterThanOrEqual(summary["elements"].array?.count ?? 0, 4)
    let trail = try await run("profiler.redraws", ["element": 102])
    XCTAssertEqual(trail["trail"].array?.first?["cause"].string, "text")
    _ = try await run("profiler.selectElement", ["element": 101])
    XCTAssertEqual(ProfilerSession.shared.selectedElement, 101)
  }

  func testTheRedrawsMetricSwitchesWhatTheRowsCount() async throws {
    _ = try await run("profiler.synthetic")
    try window.tap("Redraws")
    app.settle()
    try window.tap("Layout")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.redrawMetric, .layout)
    let model = ProfilerSession.shared.redrawModel()
    XCTAssertGreaterThan(model.peak, 0)
    XCTAssertEqual(model.rows.first { $0.element == 104 }?.value(.layout), 0)
  }

  func testAllocationsChartsTheCounters() async throws {
    _ = try await run("profiler.synthetic")
    try window.tap("Allocations")
    app.settle()
    XCTAssertTrue(window.shows("Allocations per frame"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Bytes per frame"))
    XCTAssertTrue(window.shownTexts.contains { $0.hasPrefix("Allocations: mean") }, "\(window.shownTexts)")
    let found = try await tool("ui_inspect", ["labelContains": "per frame", "limit": 20])
    XCTAssertTrue(found.contains("Allocations per frame"), found)
  }

  func testAllocationsWithoutCountersSaysHowToRecordThem() async throws {
    try window.tap("Allocations")
    app.settle()
    XCTAssertTrue(window.shows("Record with allocations on (Record ▸ options) to count them."), "\(window.shownTexts)")
  }

  func testCompareOffersABaselineAndThenComparesAgainstIt() async throws {
    _ = try await run("profiler.synthetic")
    try window.tap("Compare")
    app.settle()
    XCTAssertTrue(window.shows("Open Baseline…"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Use This Capture as Baseline"))
    do {
      _ = try await ProfilerApp.automationCommands["profiler.compare"]!(.null)
      XCTFail("without a baseline there is nothing to compare")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "no_baseline")
    }

    _ = try await run("profiler.synthetic", ["baseline": true, "seed": 2])
    XCTAssertTrue(window.shows("Swap"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Only ±5%"))
    XCTAssertFalse(window.shows("Open Baseline…"))
    let compare = try await run("profiler.compare")
    XCTAssertGreaterThan(compare["rows"].array?.count ?? 0, 0)
    XCTAssertEqual(compare["a"].string, "Synthetic baseline")

    try window.tap("Swap")
    app.settle()
    XCTAssertTrue(ProfilerSession.shared.compareSwapped)
    let swapped = try await run("profiler.compare")
    XCTAssertEqual(swapped["a"].string, "Synthetic")
    try window.tap("Only ±5%")
    app.settle()
    XCTAssertTrue(ProfilerSession.shared.compareOnlyChanged)
  }

  func testTheCaptureOnScreenBecomesTheBaseline() async throws {
    _ = try await run("profiler.synthetic")
    _ = try await run("profiler.useAsBaseline")
    XCTAssertNotNil(ProfilerSession.shared.baseline)
    let compare = try await run("profiler.compare")
    // The same capture against itself: nothing moved.
    for row in compare["rows"].array ?? [] { XCTAssertEqual(row["deltaPercent"].number ?? 1, 0, accuracy: 0.0001) }
  }

  func testTheDockHasNoChatTab() async throws {
    // The chat is the Agent app's: the dock holds the capture's panels only.
    _ = try await run("profiler.synthetic")
    XCTAssertEqual(BottomTab.allCases.map(\.title), ["Flame graph", "Stats", "Redraws", "Allocations", "Compare"])
    XCTAssertFalse(window.shows("Claude"), "\(window.shownTexts)")
  }

  func testTheLegendShowsEveryPhaseNameInFull() async throws {
    _ = try await run("profiler.synthetic")
    for name in ["update", "uiRender", "gridMapping", "gridBuffers", "upload", "encode", "gpuWait"] {
      XCTAssertTrue(window.shows(name), "\(name) in \(window.shownTexts)")
    }
  }

  func testTheAppStillGoesIdleOnEveryTab() async throws {
    _ = try await run("profiler.synthetic")
    for tab in BottomTab.allCases {
      _ = try await run("profiler.tab", ["tab": .string(tab.rawValue)])
      app.settle()
      XCTAssertTrue(app.isIdle, "\(tab) is idle")
    }
  }
}
