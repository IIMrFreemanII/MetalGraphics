import Foundation
import MetalGraphicsAutomation
import simd
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The dock layout beyond `ProfilerAppTests`: it survives a relaunch (groups, the tab in front,
/// sizes, a tab in a window of its own), and tabs dropped by pointer on the inspector's and the
/// timeline's markers.
final class ProfilerLayoutTests: ProfilerWindowTestCase {
  private func panel(_ tab: BottomTab) throws -> String {
    try XCTUnwrap(ProfilerDock.panel(tab, in: ProfilerDock.space.layout))
  }

  /// The mounted group holding a panel of `kind`.
  private func group(of kind: String) throws -> DockTabsView {
    let id = try XCTUnwrap(ProfilerDock.space.layout.panels.first { $0.value.kind == kind }?.key)
    return try XCTUnwrap(window.all(DockTabsView.self).first { $0.panels.contains(id) && $0.mounted }, kind)
  }

  /// A drop marker on the group of `kind`: its middle, or `zone`'s side of it.
  private func marker(_ zone: DockZone, onGroupOf kind: String) throws -> float2 {
    let rect = try group(of: kind).rect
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

  /// Presses `tab`'s tab, lifts it, then drags it to `target` (worked out once it is lifted).
  private func dragTab(_ tab: BottomTab, to target: () throws -> float2) throws {
    let id = try panel(tab)
    let item = try XCTUnwrap(window.all(DockTabItem.self).first { $0.panel == id && $0.mounted })
    let start = item.position + float2(10, item.size.y * 0.5)
    window.mouseDown(at: start)
    window.mouseDrag(to: start + float2(0, -24))
    window.mouseDrag(to: start + float2(0, -48))
    app.settle()
    let point = try target()
    let from = start + float2(0, -48)
    for step in 1 ... 4 { window.mouseDrag(to: from + (point - from) * Float(step) / 4) }
    window.mouseUp(at: point)
    app.settle()
  }

  /// The groups as `profiler.inspect` lists them, in a form that ignores host ids.
  private func groups() -> [[String]] {
    (inspect["tabGroups"].array ?? []).map { group in
      (group["tabs"].array ?? []).compactMap(\.string) + ["front:" + (group["front"].string ?? "")]
    }.sorted { $0.joined() < $1.joined() }
  }

  /// Quits and relaunches in memory as a new process would start: the default layout, then the
  /// saved one restored over it, and the session afresh.
  private func relaunch() {
    app.relaunch {
      let saved = UIStorage.defaults.data(forKey: "Dock.profiler")
      ProfilerDock.space.resetLayout()
      ProfilerSession.shared.reset()
      if let saved { DockSpace.restoreAll(from: ["Dock.profiler": saved]) }
      app.manageDocking(ProfilerDock.space)
    }
    window = app.windows.first { $0.sceneID == ProfilerApp.scene.id } ?? app.windows.first
    app.settle()
  }

  /// Tabs moved beside each other, one into the inspector's group and one out into a window, and
  /// the sashes moved: all of it comes back after a relaunch, and the session's tab is the one
  /// in front.
  func testTheLayoutSurvivesARelaunch() async throws {
    try await run("profiler.moveTab", ["tab": "stats", "to": "flame", "zone": "right"])
    try await run("profiler.moveTab", ["tab": "compare", "to": "inspector"])
    try await run("profiler.moveTab", ["tab": "allocations", "window": true])
    try await run("profiler.tab", ["tab": "redraws"])
    let before = groups()
    let windows = app.windows.count
    XCTAssertEqual(before.count, 4, "\(before)")

    relaunch()
    XCTAssertEqual(groups(), before)
    XCTAssertEqual(app.windows.count, windows, "the tab's own window opens again")
    XCTAssertEqual(session.bottomTab, ProfilerDock.frontTab)
    for tab in BottomTab.allCases { XCTAssertNotNil(ProfilerDock.space.layout.tabs(holding: try panel(tab)), tab.rawValue) }
  }

  /// The default sizes moved by `profiler.panels` come back after a relaunch.
  func testThePanelSizesSurviveARelaunch() async throws {
    try await run("profiler.panels", ["details": 0.6, "inspector": 0.35])
    relaunch()
    let panels = inspect["panels"]
    XCTAssertEqual(panels["details"].double ?? 0, 0.6, accuracy: 0.01)
    XCTAssertEqual(panels["inspector"].double ?? 0, 0.35, accuracy: 0.01)
  }

  /// A tab dropped on the inspector's middle joins its group; one dropped on the timeline's
  /// bottom edge docks under it.
  func testTabsDroppedOnTheInspectorAndTheTimeline() throws {
    try dragTab(.compare) { try marker(.center, onGroupOf: ProfilerDock.inspectorKind) }
    let layout = ProfilerDock.space.layout
    let inspector = try XCTUnwrap(layout.panels.first { $0.value.kind == ProfilerDock.inspectorKind }?.key)
    XCTAssertEqual(layout.tabs(holding: try panel(.compare))?.id, layout.tabs(holding: inspector)?.id, "compare joined the inspector")
    XCTAssertEqual(session.bottomTab, .compare)

    try dragTab(.stats) { try marker(.bottom, onGroupOf: ProfilerDock.timelineKind) }
    let after = ProfilerDock.space.layout
    let timeline = try XCTUnwrap(after.panels.first { $0.value.kind == ProfilerDock.timelineKind }?.key)
    XCTAssertEqual(after.tabs(holding: try panel(.stats))?.panels, [try panel(.stats)], "a group of its own")
    XCTAssertNotEqual(after.tabs(holding: try panel(.stats))?.id, after.tabs(holding: timeline)?.id)
    XCTAssertGreaterThan(
      try group(of: BottomTab.stats.rawValue).rect.min.y, try group(of: ProfilerDock.timelineKind).rect.min.y, "under the timeline")
    XCTAssertNil(inspect["panels"].object, "the sizes are null once the default arrangement is gone")
  }
}
