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
  private var discovery: URL!

  override func setUp() {
    super.setUp()
    ProfilerSession.shared.reset()
    // An empty folder to discover in, so a profiling build running on this machine is not offered.
    discovery = FileManager.default.temporaryDirectory.appendingPathComponent("profiler-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: discovery, withIntermediateDirectories: true)
    ProfilerSession.shared.discoveryDirectory = discovery
    ProfilerDock.space.resetLayout()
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
    try? FileManager.default.removeItem(at: discovery)
    ProfilerDock.space.resetLayout()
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

  /// The sheet's controls follow the session: picking an app, a configuration and the sampler
  /// shows the choice, not only the command line under them.
  func testTheLaunchControlsShowWhatWasPicked() throws {
    try window.tap("Attach…")
    app.settle()
    try window.tap("Editor")
    app.settle()
    try window.tap("Demo")
    app.settle()
    try window.tap("Release")
    app.settle()
    try window.tap("Stack sampler")
    app.settle()
    let s = ProfilerSession.shared
    XCTAssertEqual(s.launchApp, "Demo")
    XCTAssertEqual(s.launchConfiguration, "release")
    XCTAssertFalse(s.launchSampler)
    let selections = window.all(Picker.self).map(\.selection)
    XCTAssertTrue(selections.contains(AnyHashable("Demo")), "\(selections)")
    XCTAssertTrue(selections.contains(AnyHashable("release")), "\(selections)")
    XCTAssertFalse(selections.contains(AnyHashable("Editor")), "\(selections)")
    XCTAssertTrue(window.shows("Demo"), "\(window.shownTexts)")
    XCTAssertFalse(window.shows("Editor"), "\(window.shownTexts)")
    XCTAssertEqual(window.all(Toggle.self).map(\.isOn), [false])
    XCTAssertTrue(window.shows(Launcher.commandLine(app: "Demo", configuration: "release")))
  }

  /// With no profiling build running there is nothing to attach to: Attach is disabled and
  /// building is the prominent action.
  func testAttachIsDisabledWithNothingRunning() throws {
    try window.tap("Attach…")
    app.settle()
    let buttons = window.all(Button.self)
    let attach = try XCTUnwrap(buttons.first { $0.title?.text == "Attach" })
    let launch = try XCTUnwrap(buttons.first { $0.title?.text == "Build & Launch" })
    XCTAssertTrue(attach.isDisabled)
    XCTAssertEqual(launch.style, .borderedProminent)
  }

  private func group(of kind: String) throws -> DockTabsView {
    let id = try XCTUnwrap(ProfilerDock.space.layout.panels.first { $0.value.kind == kind }?.key)
    return try XCTUnwrap(window.all(DockTabsView.self).first { $0.panels.contains(id) && $0.mounted })
  }

  /// The sash over the tabs and the one beside the inspector resize them, by pointer.
  func testTheSashesResizeTheTabsAndTheInspector() throws {
    let before = ProfilerDock.panelSizes
    XCTAssertEqual(before.details, ProfilerDock.defaultDetails, accuracy: 1e-4)
    XCTAssertEqual(before.inspector, ProfilerDock.defaultInspector, accuracy: 1e-4)

    let details = try group(of: ProfilerDock.detailsKind).rect
    let over = float2((details.min.x + details.max.x) * 0.5, details.min.y - DockMetrics.gap * 0.5)
    window.drag(from: over, to: over - float2(0, 60), steps: 3)
    app.settle()
    XCTAssertGreaterThan(ProfilerDock.panelSizes.details, before.details + 0.05)

    let inspector = try group(of: ProfilerDock.inspectorKind).rect
    let beside = float2(inspector.min.x - DockMetrics.gap * 0.5, (inspector.min.y + inspector.max.y) * 0.5)
    window.drag(from: beside, to: beside - float2(80, 0), steps: 3)
    app.settle()
    XCTAssertGreaterThan(ProfilerDock.panelSizes.inspector, before.inspector + 0.05)
    // The tabs and the inspector still show their content.
    XCTAssertTrue(window.shows("Flame graph"))
    XCTAssertTrue(window.shows("Click a zone in the timeline"))
  }

  /// `profiler.panels` sets the same sizes, `profiler.inspect` reports them, and
  /// `profiler.resetLayout` puts the defaults back.
  func testThePanelSizesThroughCommands() async throws {
    let set = try await run("profiler.panels", ["details": 0.6, "inspector": 0.3])
    XCTAssertEqual(set["panels"]["details"].number ?? 0, 0.6, accuracy: 1e-4)
    XCTAssertEqual(set["panels"]["inspector"].number ?? 0, 0.3, accuracy: 1e-4)
    let inspector = try group(of: ProfilerDock.inspectorKind).rect
    XCTAssertEqual(inspector.max.x - inspector.min.x, window.size.x * 0.3, accuracy: 12)

    let partial = try await run("profiler.panels", ["inspector": 0.2])
    XCTAssertEqual(partial["panels"]["details"].number ?? 0, 0.6, accuracy: 1e-4)
    XCTAssertEqual(partial["panels"]["inspector"].number ?? 0, 0.2, accuracy: 1e-4)

    do {
      _ = try await run("profiler.panels", ["details": 0.95])
      XCTFail("a share past 0.9 is refused")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_argument")
    }
    do {
      _ = try await run("profiler.panels", [:])
      XCTFail("no size is refused")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "invalid_argument")
    }

    let reset = try await run("profiler.resetLayout")
    XCTAssertEqual(reset["panels"]["details"].number ?? 0, Double(ProfilerDock.defaultDetails), accuracy: 1e-4)
    XCTAssertEqual(reset["panels"]["inspector"].number ?? 0, Double(ProfilerDock.defaultInspector), accuracy: 1e-4)
  }
}
