import Foundation
import MetalGraphicsAutomation
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// Goldens of the Profiler's panels in light and dark (`RECORD_SNAPSHOTS=1` records them), over a
/// fixed synthetic capture at 1240×840. Each is cut to its panel, so a change in one redraws only
/// its own. The header's are in `ProfilerHeaderTests`.
final class ProfilerGoldenTests: ProfilerWindowTestCase {
  private let folder = "ProfilerGoldenTests"

  override func setUp() {
    super.setUp()
    window.resize(to: float2(1240, 840))
    app.settle()
  }

  /// A seeded capture with a frame, a range and a zone selected.
  private func loadCapture() async throws {
    try await run("profiler.synthetic", ["seed": 7])
    try await run("profiler.selectFrames", ["frame": 120])
    try await run("profiler.selectFrames", ["from": 100, "to": 130])
    try await run("profiler.selectZone", ["name": "layout", "frame": 120])
  }

  private func shoot(_ name: String, file: StaticString = #filePath, line: UInt = #line, _ element: () throws -> UIElement) rethrows {
    for (theme, appearance) in [(Theme.light, "light"), (Theme.dark, "dark")] {
      window.context.setTheme(theme)
      app.settle()
      assertGolden(window.snapshot(of: try element()), named: "\(name)-\(appearance)", folder: folder, file: file, line: line)
    }
    window.context.setTheme(.light)
    app.settle()
  }

  /// The group holding the tabs (the dock panel group under the timeline).
  private func tabsGroup() throws -> UIElement {
    let id = try XCTUnwrap(ProfilerDock.panel(.flame, in: ProfilerDock.space.layout))
    return try XCTUnwrap(window.all(DockTabsView.self).first { $0.panels.contains(id) && $0.mounted })
  }

  func testTheFrameStrip() async throws {
    try await loadCapture()
    try shoot("frames") { try XCTUnwrap(window.first(FramesView.self)) }
  }

  func testTheTimeline() async throws {
    try await loadCapture()
    try shoot("timeline") { try XCTUnwrap(window.first(TimelineView.self)) }
  }

  func testTheZoneInspector() async throws {
    try await loadCapture()
    try shoot("inspector") { try XCTUnwrap(window.first(ZoneInspector.self)) }
  }

  func testTheFlameGraph() async throws {
    try await loadCapture()
    try await run("profiler.tab", ["tab": "flame"])
    try shoot("flame-zones") { try tabsGroup() }
    try await run("profiler.flameSource", ["source": "samples"])
    try shoot("flame-samples") { try tabsGroup() }
  }

  func testStats() async throws {
    try await loadCapture()
    try await run("profiler.tab", ["tab": "stats"])
    try shoot("stats") { try tabsGroup() }
  }

  func testRedraws() async throws {
    try await loadCapture()
    try await run("profiler.tab", ["tab": "redraws"])
    let element = try XCTUnwrap(session.redrawModel().rows.dropFirst(3).first?.element)
    try await run("profiler.selectElement", ["element": .number(Double(element))])
    try shoot("redraws") { try tabsGroup() }
  }

  func testAllocations() async throws {
    try await loadCapture()
    try await run("profiler.tab", ["tab": "allocations"])
    try shoot("allocations") { try tabsGroup() }
  }

  func testCompare() async throws {
    try await run("profiler.synthetic", ["seed": 9, "baseline": true])
    try await loadCapture()
    try await run("profiler.tab", ["tab": "compare"])
    try shoot("compare") { try tabsGroup() }
  }

  func testTheEmptyWindow() throws {
    try shoot("empty") { window.root }
  }

  func testTheAttachSheet() throws {
    try window.tap("Attach…")
    app.settle()
    for (theme, appearance) in [(Theme.light, "light"), (Theme.dark, "dark")] {
      window.context.setTheme(theme)
      let sheet = app.presentation(over: window)
      sheet?.context.setTheme(theme)
      app.settle()
      let image = sheet?.snapshot() ?? window.snapshot()
      assertGolden(image, named: "attach-sheet-\(appearance)", folder: folder)
    }
  }
}
