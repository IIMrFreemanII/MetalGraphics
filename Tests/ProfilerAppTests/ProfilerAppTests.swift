import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The Profiler's window, run in memory: its real scene, driven by label.
@MainActor
final class ProfilerAppTests: XCTestCase {
  private var app: HeadlessApp!
  private var window: HeadlessWindow!

  override func setUp() {
    super.setUp()
    ProfilerSession.shared.reset()
    app = HeadlessApp(scenes: [ProfilerApp.scene])
    window = app.launch()
    let headless = app!
    AutomationHost.settleForTesting = { _ = headless.settle(maxFrames: 120) }
    app.settle()
  }

  override func tearDown() {
    AutomationHost.settleForTesting = nil
    app.close()
    app = nil
    ProfilerSession.shared.reset()
    super.tearDown()
  }

  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let result = try await XCTUnwrap(ProfilerApp.automationCommands[name], name)(arguments)
    app.settle()
    return result
  }

  func testStartsEmptyWithWhatToDoFirst() throws {
    XCTAssertTrue(window.shows("Attach to a profiling build, launch one, or open a capture"))
    XCTAssertTrue(window.shows("Open Capture…"))
    XCTAssertTrue(window.shows("Frames"))
    XCTAssertTrue(window.shows("Click a zone in the timeline"))
    XCTAssertTrue(window.shows("Record"))
    XCTAssertTrue(window.shows("0 dropped"))
  }

  func testASyntheticCaptureFillsTheWindowAndTheTabsAndFollowSwitchWork() async throws {
    _ = try await run("profiler.synthetic")
    XCTAssertFalse(window.shows("Open Capture…"))
    XCTAssertTrue(window.shownTexts.contains { $0.contains("240 frames") }, "\(window.shownTexts)")
    _ = try await run("profiler.selectFrames", ["frame": 120])
    _ = try await run("profiler.selectZone", ["name": "layout"])
    XCTAssertTrue(window.shows("layout"))
    XCTAssertTrue(window.shows("update › layout"))
    try window.tap("Stats")
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .stats)
    try window.tap("Paused")
    XCTAssertFalse(ProfilerSession.shared.follow)
    try window.tap("Live")
    XCTAssertTrue(ProfilerSession.shared.follow)
  }

  func testTheAppGoesIdleWhenNothingChanges() async throws {
    _ = try await run("profiler.synthetic")
    _ = try await run("profiler.selectFrames", ["frame": 100])
    app.settle()
    XCTAssertTrue(app.isIdle)
    // Time passing with no input and no data draws nothing.
    app.step(frames: 30)
    XCTAssertTrue(app.isIdle)
  }

  func testTheAttachSheetOpensFromTheEmptyState() throws {
    try window.tap("Attach…")
    app.settle()
    XCTAssertTrue(ProfilerSession.shared.attachSheetOpen)
    XCTAssertTrue(window.shows("Attach to an App"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Build & Launch"))
    try window.tap("Cancel")
    app.settle()
    XCTAssertFalse(ProfilerSession.shared.attachSheetOpen)
  }
}
