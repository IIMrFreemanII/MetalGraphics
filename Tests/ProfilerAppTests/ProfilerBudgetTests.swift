import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The Profiler with a large capture (50,000 frames, about seven minutes at 120 Hz): opening it,
/// a range of 10,000 frames, every tab, a click on the strip and a zone, each within a budget of
/// wall time (the step and the frames it causes). Release builds only, run serially, as the
/// immediate budgets are:
///
///     swift test -c release -Xswiftc -enable-testing --filter ProfilerBudgetTests
///
/// `PRINT_BUDGETS=1` prints what each step took. The budgets are about five times what an M-series
/// machine took on 2026-12-10 (opening 180 ms, a tab 19 ms, a click 3 ms).
final class ProfilerBudgetTests: ProfilerWindowTestCase {
  override func setUpWithError() throws {
    #if DEBUG
    throw XCTSkip("Budgets hold for release builds: swift test -c release -Xswiftc -enable-testing --filter ProfilerBudgetTests")
    #endif
  }

  private var timings: [(String, Double)] = []

  /// Runs `body` and the frames it causes, failing past `budget` seconds.
  private func step(_ name: String, budget: Double, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) rethrows {
    let start = ProcessInfo.processInfo.systemUptime
    try body()
    app.settle()
    let took = ProcessInfo.processInfo.systemUptime - start
    timings.append((name, took))
    XCTAssertLessThan(took, budget, String(format: "%@ took %.0f ms (budget %.0f ms)", name, took * 1000, budget * 1000), file: file, line: line)
  }

  override func tearDown() {
    if ProcessInfo.processInfo.environment["PRINT_BUDGETS"] == "1" {
      for (name, took) in timings { print(String(format: "BUDGET %-28@ %8.1f ms", name, took * 1000)) }
    }
    super.tearDown()
  }

  func testALargeCaptureStaysResponsive() throws {
    try step("open 50k frames", budget: 1.0) { session.loadSynthetic(frames: 50_000, seed: 3) }
    XCTAssertEqual(frameCount, 50_000)
    try step("range of 10k frames", budget: 0.1) { session.selectRange(20_000..<30_000) }
    for tab in BottomTab.allCases {
      try step("tab \(tab.rawValue)", budget: 0.1) { session.setTab(tab) }
    }
    try step("samples flame graph", budget: 0.05) {
      session.setTab(.flame)
      session.setFlameSource(.samples)
    }
    try step("click a frame", budget: 0.05) { window.click(at: try stripPoint(column: 20)) }
    try step("select a zone", budget: 0.1) { _ = session.selectZone(named: "layout") }
    try step("zone inspector over the range", budget: 0.05) { _ = session.inspectorModel() }
    try step("wheel through frames", budget: 0.05) {
      for _ in 0..<10 { window.scroll(by: float2(0, -70), at: try stripPoint(column: 20)) }
    }
  }
}

/// The Profiler's own frames, recorded in process with `ProfileCapture` while it switches tabs on
/// a large capture: the layout pass stays within budget. Zones exist only in profiling builds:
///
///     python3 Tools/test.py --profiler ProfilerAppTests
final class ProfilerSelfProfileTests: ProfilerWindowTestCase {
  func testSwitchingTabsOnALargeCaptureLaysOutWithinBudget() throws {
    #if !MG_PROFILER
    throw XCTSkip("Zones are recorded only in a build made with MG_PROFILER=1 (Tools/test.py --profiler).")
    #else
    session.loadSynthetic(frames: 20_000, seed: 3)
    session.selectRange(5_000..<15_000)
    app.settle()
    let capture = ProfileCapture.record {
      for _ in 0..<3 {
        for tab in BottomTab.allCases {
          session.setTab(tab)
          app.settle()
        }
      }
    }
    let layout = try XCTUnwrap(capture.zoneStat("layout"), "the window's frames record their layout")
    XCTAssertGreaterThan(layout.count, 10)
    // A debug build's layout of a tab rebuilt over a 10k-frame range.
    XCTAssertLessThan(layout.p95Ms, 50, "layout p95 \(layout.p95Ms) ms")
    #endif
  }
}
