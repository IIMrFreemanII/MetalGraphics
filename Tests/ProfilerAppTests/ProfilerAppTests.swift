import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import simd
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
    app.manageDocking(ProfilerDock.space)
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
    XCTAssertTrue(window.shows("Not attached"))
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
    _ = try await run("profiler.follow", ["on": false])
    XCTAssertFalse(ProfilerSession.shared.follow)
    _ = try await run("profiler.follow", ["on": true])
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
    let before = try XCTUnwrap(ProfilerDock.panelSizes)
    XCTAssertEqual(before.details, ProfilerDock.defaultDetails, accuracy: 1e-4)
    XCTAssertEqual(before.inspector, ProfilerDock.defaultInspector, accuracy: 1e-4)

    let details = try group(of: BottomTab.flame.rawValue).rect
    let over = float2((details.min.x + details.max.x) * 0.5, details.min.y - DockMetrics.gap * 0.5)
    window.drag(from: over, to: over - float2(0, 60), steps: 3)
    app.settle()
    XCTAssertGreaterThan(ProfilerDock.panelSizes?.details ?? 0, before.details + 0.05)

    let inspector = try group(of: ProfilerDock.inspectorKind).rect
    let beside = float2(inspector.min.x - DockMetrics.gap * 0.5, (inspector.min.y + inspector.max.y) * 0.5)
    window.drag(from: beside, to: beside - float2(80, 0), steps: 3)
    app.settle()
    XCTAssertGreaterThan(ProfilerDock.panelSizes?.inspector ?? 0, before.inspector + 0.05)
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

  // MARK: Draggable tabs

  private func panel(_ tab: BottomTab) throws -> String {
    try XCTUnwrap(ProfilerDock.panel(tab, in: ProfilerDock.space.layout))
  }

  private func tabItem(_ tab: BottomTab) throws -> DockTabItem {
    let id = try panel(tab)
    return try XCTUnwrap(window.all(DockTabItem.self).first { $0.panel == id && $0.mounted })
  }

  /// A drop marker on the group showing `tab`: its middle, or `zone`'s side of it.
  private func marker(_ zone: DockZone, onGroupOf tab: BottomTab) throws -> float2 {
    let rect = try group(of: tab.rawValue).rect
    let c = (rect.min + rect.max) * 0.5
    let spacing = min(DockMetrics.markerSpacing, max((simd_reduce_min(rect.max - rect.min) - DockMetrics.markerSize) * 0.5, 0))
    return switch zone {
    case .center: c
    case .left: c - float2(spacing, 0)
    case .right: c + float2(spacing, 0)
    case .top: c - float2(0, spacing)
    case .bottom: c + float2(0, spacing)
    }
  }

  /// Presses `tab`'s tab and drags it to `target`, worked out once it is picked up (the layout
  /// under the pointer can change as it lifts), a few frames, and lets go there.
  private func dragTab(_ tab: BottomTab, to target: () throws -> float2) throws {
    let item = try tabItem(tab)
    let start = item.position + float2(10, item.size.y * 0.5)
    window.mouseDown(at: start)
    window.mouseDrag(to: start + float2(0, -24))
    window.mouseDrag(to: start + float2(0, -48))
    app.settle()
    let point = try target()
    let from = start + float2(0, -48)
    for step in 1 ... 4 {
      window.mouseDrag(to: from + (point - from) * Float(step) / 4)
    }
    window.mouseUp(at: point)
    app.settle()
  }

  /// Every tab is a dock panel in one group under the timeline, with a tab bar; clicking a tab
  /// brings it forward and makes it the session's tab.
  func testTheTabsAreDockPanelsInOneGroup() throws {
    let tabs = try BottomTab.allCases.map(panel)
    let flame = try group(of: BottomTab.flame.rawValue)
    XCTAssertEqual(flame.panels, tabs)
    for tab in BottomTab.allCases {
      XCTAssertTrue(window.shows(tab.title), tab.title)
    }
    try window.tap("Allocations")
    app.settle()
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .allocations)
    XCTAssertEqual(ProfilerDock.space.layout.tabs(holding: try panel(.allocations))?.shown, try panel(.allocations))
    // None can be closed.
    ProfilerDock.space.close(panel: try panel(.stats))
    XCTAssertNotNil(ProfilerDock.space.layout.tabs(holding: try panel(.stats)))
  }

  /// Dragging a tab along the group reorders it; dropping it on the group's right marker shows it
  /// beside the others, and it becomes the session's tab.
  func testATabDraggedToAnEdgeShowsBesideTheOthers() throws {
    try dragTab(.stats) { try marker(.right, onGroupOf: .flame) }
    let layout = ProfilerDock.space.layout
    let stats = try panel(.stats), flame = try panel(.flame)
    XCTAssertEqual(layout.tabs(holding: stats)?.panels, [stats])
    XCTAssertNotEqual(layout.tabs(holding: flame)?.id, layout.tabs(holding: stats)?.id)
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .stats)
    XCTAssertEqual(ProfilerDock.shownTabs(in: layout), [.flame, .stats])
    // Both show their content at once, side by side.
    XCTAssertGreaterThan(try group(of: BottomTab.stats.rawValue).rect.min.x, try group(of: BottomTab.flame.rawValue).rect.min.x)
    XCTAssertTrue(window.shows("Source"), "the flame graph's toolbar: \(window.shownTexts)")
    XCTAssertTrue(window.shows("No zones in these frames"), "the empty stats table: \(window.shownTexts)")
    // The sizes still read: the tabs are one side of the column.
    XCTAssertNotNil(ProfilerDock.panelSizes)

    // Back into the first group, by its middle.
    try dragTab(.stats) { try marker(.center, onGroupOf: .flame) }
    XCTAssertEqual(ProfilerDock.space.layout.tabs(holding: stats)?.panels.count, BottomTab.allCases.count)
  }

  /// `profiler.moveTab` does what a drop does: beside another tab, into the inspector's group,
  /// or out into a window of its own. `profiler.inspect` lists the groups.
  func testMovingTabsThroughCommands() async throws {
    let start = try await run("profiler.inspect")
    XCTAssertEqual(start["tabGroups"].array?.count, 1)
    XCTAssertEqual(start["tabGroups"].array?.first?["tabs"].array?.compactMap(\.string), BottomTab.allCases.map(\.rawValue))

    let beside = try await run("profiler.moveTab", ["tab": "redraws", "to": "flame", "zone": "right"])
    XCTAssertEqual(beside["tab"].string, "redraws")
    XCTAssertEqual(beside["tabGroups"].array?.count, 2)
    XCTAssertTrue(window.shows("No redraws recorded"), "\(window.shownTexts)")
    XCTAssertTrue(window.shows("Source"), "the flame graph beside it: \(window.shownTexts)")

    let inspector = try await run("profiler.moveTab", ["tab": "compare", "to": "inspector"])
    let groups = inspector["tabGroups"].array ?? []
    XCTAssertTrue(groups.contains { $0["tabs"].array?.compactMap(\.string) == ["inspector", "compare"] }, "\(groups)")
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .compare)

    let windows = app.windows.count
    let out = try await run("profiler.moveTab", ["tab": "allocations", "window": true])
    XCTAssertEqual(app.windows.count, windows + 1, "a window of its own opens")
    let host = out["tabGroups"].array?.first { $0["tabs"].array?.compactMap(\.string) == ["allocations"] }?["host"].string
    XCTAssertNotEqual(host, ProfilerDock.host)

    for bad: AutomationValue in [["tab": "nope", "to": "flame"], ["tab": "stats"], ["tab": "stats", "to": "flame", "zone": "middle"], ["tab": "stats", "to": "sidebar"]] {
      do {
        _ = try await run("profiler.moveTab", bad)
        XCTFail("refused: \(bad)")
      } catch let error as AutomationError {
        XCTAssertEqual(error.code, "invalid_argument", "\(bad)")
      }
    }

    // Put back: one group, no window of its own.
    let reset = try await run("profiler.resetLayout")
    XCTAssertEqual(reset["tabGroups"].array?.count, 1)
    XCTAssertEqual(app.windows.count, windows)
  }

  /// Once a tab is docked right of the inspector the layout is no longer the default's shape:
  /// `profiler.panels` says so, and the sizes read null until the layout is reset.
  func testThePanelSizesNeedTheDefaultArrangement() async throws {
    let moved = try await run("profiler.moveTab", ["tab": "stats", "to": "inspector", "zone": "right"])
    XCTAssertEqual(moved["panels"], .null)
    do {
      _ = try await run("profiler.panels", ["details": 0.5])
      XCTFail("refused once rearranged")
    } catch let error as AutomationError {
      XCTAssertEqual(error.code, "layout_changed")
    }
    _ = try await run("profiler.resetLayout")
    let set = try await run("profiler.panels", ["details": 0.5])
    XCTAssertEqual(set["panels"]["details"].number ?? 0, 0.5, accuracy: 1e-4)
  }

  /// In a short timeline panel the frames header stays at the panel's top, whole, and the lanes
  /// take what is left (they scroll): nothing is centred out of the panel.
  func testAShortTimelinePanelKeepsTheFramesHeaderInside() async throws {
    _ = try await run("profiler.synthetic")
    _ = try await run("profiler.panels", ["details": 0.9])
    let group = try self.group(of: ProfilerDock.timelineKind)
    let top = group.positionedOrigin.y, bottom = top + group.getSize().y
    let title = try XCTUnwrap(window.find(text: "Frames").first { $0.isShown }?.frame, "\(window.shownTexts)")
    XCTAssertGreaterThanOrEqual(title.origin.y, top, "the Frames title starts inside the panel")
    XCTAssertLessThanOrEqual(title.max.y, bottom)
    let frames = try XCTUnwrap(window.first(FramesView.self))
    XCTAssertEqual(frames.positionedOrigin.y, top, accuracy: 0.5, "the frames sit at the panel's top")
    var clip = frames.parent
    while let element = clip, !(element is ClipElement), element !== group { clip = element.parent }
    XCTAssertTrue(clip is ClipElement, "the panel clips what does not fit")
  }

  /// The tab in front is the dock's, so it survives a reset of the session (a relaunch).
  func testTheSessionStartsWithTheTabTheDockShows() async throws {
    _ = try await run("profiler.tab", ["tab": "redraws"])
    XCTAssertEqual(ProfilerDock.space.layout.tabs(holding: try panel(.redraws))?.shown, try panel(.redraws))
    ProfilerSession.shared.reset()
    XCTAssertEqual(ProfilerSession.shared.bottomTab, .redraws)
  }
}
