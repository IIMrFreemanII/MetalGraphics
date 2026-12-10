import Foundation
import MetalGraphicsLib
import Synchronization

/// The Profiler window's panels in a dock: the frames and timeline over the tabs, the zone
/// inspector beside both. A sash between each pair resizes them (drag it; the layout is written
/// once, on release, and saved with the dock layout).
///
/// Each tab under the timeline (Flame graph, Stats, Redraws, Allocations, Compare) is a panel of
/// its own: drag its tab to reorder it, drop it on an edge to show it beside another, or out of
/// the window into one of its own. The timeline and the inspector draw their own headers, so they
/// have no tab bar; no panel can be closed. Which tab is in front is the session's `bottomTab`,
/// kept in step both ways (`show`, `layoutChanged`).
enum ProfilerDock {
  static let host = "main"
  static let timelineKind = "timeline"
  static let inspectorKind = "inspector"
  /// By default the tabs take this share of the height, and the inspector of the width.
  static let defaultDetails: Float = 0.4
  static let defaultInspector: Float = 0.26
  /// The shares `profiler.panels` accepts.
  static let sizes: ClosedRange<Float> = 0.1...0.9

  static let space: DockSpace = {
    let tabs = BottomTab.allCases.map { tab in
      DockPanelKind(tab.rawValue, title: tab.title, closable: false) { _ in BottomDock.content(for: tab) }
    }
    let space = DockSpace(name: "profiler", kinds: tabs + [
      DockPanelKind(timelineKind, title: "Timeline", showsBar: false, closable: false) { _ in
        // The frames at the top at their own height, the lanes (which scroll) under them in what
        // is left, at least one lane tall; in a panel shorter than that, the bottom is cut, never
        // the frames header.
        VStack(spacing: 0) {
          FramesView()
          Rectangle(.separator).frame(height: 0.5)
          TimelineView().frame(minHeight: TimelineView.laneHeight, maxHeight: .infinity).frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
      },
      DockPanelKind(inspectorKind, title: "Zone", showsBar: false, closable: false) { _ in ZoneInspector() },
    ]) {
      var layout = DockLayout()
      let timeline = layout.addPanel(kind: timelineKind, title: "Timeline")
      let tabs = BottomTab.allCases.map { layout.addPanel(kind: $0.rawValue, title: $0.title) }
      let inspector = layout.addPanel(kind: inspectorKind, title: "Zone")
      layout.hosts = [DockHost(id: host, root: .row([
        .column([.group([timeline]), .group(tabs)], fractions: [1 - defaultDetails, defaultDetails]),
        .group([inspector]),
      ], fractions: [1 - defaultInspector, defaultInspector]))]
      return layout
    }
    let start = Placement(space.layout)
    placement.withLock { $0 = start }
    space.onChange { layoutChanged($0) }
    return space
  }()

  // MARK: The tab in front

  /// Where the tabs were when the layout last changed: each one's group, and those in front.
  private struct Placement: Equatable {
    var groups: [BottomTab: String] = [:]
    var shown: Set<BottomTab> = []

    init() {}

    init(_ layout: DockLayout) {
      for tab in BottomTab.allCases {
        guard let panel = ProfilerDock.panel(tab, in: layout), let group = layout.tabs(holding: panel) else { continue }
        self.groups[tab] = group.id
        if group.shown == panel { self.shown.insert(tab) }
      }
    }
  }

  private static let placement = Mutex(Placement())

  /// The panel showing `tab`.
  static func panel(_ tab: BottomTab, in layout: DockLayout) -> String? {
    layout.panels.first { $0.value.kind == tab.rawValue }?.key
  }

  /// The tabs in front of their groups, in any window.
  static func shownTabs(in layout: DockLayout) -> Set<BottomTab> {
    Set(BottomTab.allCases.filter { tab in
      guard let panel = panel(tab, in: layout) else { return false }
      return layout.tabs(holding: panel)?.shown == panel
    })
  }

  /// The tab the session starts with: the first in front.
  static var frontTab: BottomTab {
    let shown = shownTabs(in: space.layout)
    return BottomTab.allCases.first(where: shown.contains) ?? .flame
  }

  /// Brings `tab` to the front of its group: what clicking its tab does.
  static func show(_ tab: BottomTab) {
    guard let panel = panel(tab, in: space.layout) else { return }
    space.select(panel: panel)
  }

  /// After any change to the layout, the session's tab follows the user: a tab dropped into
  /// another group (the one dragged) becomes it, else a tab that came to the front (clicked).
  /// When the session's tab went behind another and neither happened, the first one in front does.
  private static func layoutChanged(_ layout: DockLayout) {
    let now = Placement(layout)
    let before = placement.withLock { previous in
      defer { previous = now }
      return previous
    }
    let session = ProfilerSession.shared
    let moved = BottomTab.allCases.first { now.shown.contains($0) && before.groups[$0] != nil && now.groups[$0] != before.groups[$0] }
    let raised = BottomTab.allCases.first { now.shown.contains($0) && !before.shown.contains($0) }
    if let tab = moved ?? raised {
      session.noteTab(tab)
    } else if !now.shown.contains(session.bottomTab), let tab = BottomTab.allCases.first(where: now.shown.contains) {
      session.noteTab(tab)
    }
  }

  // MARK: Panel sizes

  /// The row (the inspector's width) and the column in it (the tabs' height), as the default
  /// layout makes them; nil once the panels are moved so the layout no longer has that shape.
  private static func splits() -> (row: DockSplit, column: DockSplit)? {
    guard case .split(let row)? = space.layout.host(host)?.root, row.children.count == 2,
          case .split(let column) = row.children[0], column.children.count == 2 else { return nil }
    return (row, column)
  }

  /// The tabs' share of the height and the inspector's share of the width; nil once the panels
  /// are moved out of the default arrangement.
  static var panelSizes: (details: Float, inspector: Float)? {
    guard let (row, column) = splits() else { return nil }
    return (column.fractions[1], row.fractions[1])
  }

  /// Gives the tabs `details` of the height and the inspector `inspector` of the width, each
  /// left alone when nil: what dragging the sashes does. False once the panels are moved out of
  /// the default arrangement.
  @discardableResult
  static func setPanelSizes(details: Float?, inspector: Float?) -> Bool {
    guard let (row, column) = splits() else { return false }
    if let details { space.setFractions([1 - details, details], of: column.id) }
    if let inspector { space.setFractions([1 - inspector, inspector], of: row.id) }
    return true
  }
}
