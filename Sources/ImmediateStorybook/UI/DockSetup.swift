import ImmediateUI
import MetalGraphicsCore

/// The Storybook's dock: the canvas over the addon panels, as tabs, in one `dockArea`. Panels
/// drag, split, tab, float and tear out into windows of their own (`dockWindows`); a torn-out
/// window runs the panel's same frame function, under the same `Store.state` lock. The layout is
/// kept in storage, written when it differs from what was last written.
enum StoryDock {
  /// The panels, in tab order after the canvas.
  static let ids = ["canvas", "controls", "actions", "source", "inspector", "interactions"]
  static let titles = ["Canvas", "Controls", "Actions", "Source", "Inspector", "Interactions"]
  static let host = "main"
  static let dockID: ImText = "storybook.dock"

  /// The canvas over the five addon panels as tabs (Controls shown), two thirds to one. The same
  /// value every time, so a layout is told from the default by comparing.
  static func defaultLayout() -> DockLayout { Self.standard }

  private static let standard: DockLayout = {
    var layout = DockLayout()
    for (id, title) in zip(ids, titles) { _ = layout.addPanel(kind: "storybook", title: title, id: id) }
    layout.hosts = [
      DockHost(id: host, root: .column([
        .tabs(DockTabs(id: "storybook.canvas", panels: ["canvas"], selected: "canvas")),
        .tabs(DockTabs(id: "storybook.panels", panels: Array(ids.dropFirst()), selected: "controls")),
      ], fractions: [0.66, 0.34])),
    ]
    return layout
  }()

  /// Whether `layout` is one this app can show: its panels are the app's, each placed once, and
  /// the canvas is among them (it cannot be closed, so a layout without it is not one this app
  /// saved). Other panels may be closed: the Panels menu brings them back.
  static func isValid(_ layout: DockLayout) -> Bool {
    guard layout.host(host) != nil, layout.panels["canvas"] != nil, Set(layout.panels.keys).isSubset(of: ids) else { return false }
    return layout.panels.keys.allSatisfy { layout.host(containing: $0) != nil }
  }

  /// A tab's info: only the unclosable flag, the title and icon come from the layout.
  static func info(_ id: String) -> ImmediateContext.DockTabInfo {
    ImmediateContext.DockTabInfo(.empty, closable: id != "canvas")
  }

  /// Puts a closed panel back where the default layout has it: a tab of the addon group, or, when
  /// that group is gone, a group of its own along the bottom. Then shows it.
  static func show(_ id: String, in layout: inout DockLayout) {
    guard let index = ids.firstIndex(of: id) else { return }
    if layout.panels[id] == nil || layout.host(containing: id) == nil {
      _ = layout.addPanel(kind: "storybook", title: titles[index], id: id)
      if layout.node("storybook.panels") != nil {
        _ = layout.place(.group([id]), at: .node("storybook.panels", .center))
      } else {
        _ = layout.place(.group([id]), at: .hostEdge(host, .bottom))
      }
    }
    layout.select(panel: id)
  }

  /// The dock of the main window, and the windows its torn-out panels are in.
  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    s.dockRoom = ui.lastRect(dockID)
    let changed = ui.dockArea(dockID, layout: &Store.dock.layout, host: host, .fill(), panel: { id in
      panel(ui, id, &s, inMain: true)
    }, panelInfo: info)
    if changed { ui.requestFrame() }
    let layout = Store.dock.layout
    if layout != s.savedDock {
      s.savedDock = layout
      Persistence.setDock(layout)
    }
    // The panels in windows of their own are woken with this frame, as any presented window is.
    ui.dockWindows(Store.dock, home: host, panel: { ui, id in
      Store.state.withLock { panel(ui, id, &$0, inMain: false) }
    }, panelInfo: { info($0) })
  }

  /// Whether a panel is in a window of its own.
  static var hasDetached: Bool { Store.dock.layout.hosts.contains { $0.isDetached } }

  /// One panel's frame: what the dock calls for a shown panel, in whichever window it is.
  static func panel(_ ui: ImmediateContext, _ id: String, _ s: inout StorybookState, inMain: Bool) {
    switch id {
    case "canvas": Canvas.frame(ui, &s, inMain: inMain)
    case "controls": ControlsPanel.frame(ui, &s)
    case "actions": ActionsPanel.frame(ui, &s)
    case "source": SourcePanel.frame(ui, &s)
    case "inspector": InspectorPanel.frame(ui, &s)
    case "interactions": InteractionsPanel.frame(ui, &s)
    default: break
    }
  }

  /// Shows panel `id`, whichever group it is in, putting it back first if it was closed (the
  /// Panels menu's and `storybook.showPanel`'s way).
  static func show(_ id: String) {
    show(id, in: &Store.dock.layout)
  }

  /// Back to the default layout (Panels > Reset Layout, `storybook.resetLayout`).
  static func resetLayout() {
    Store.dock.layout = defaultLayout()
  }

  /// The panels the layout places, in `ids` order (`storybook.inspect`'s `panels`).
  static func openPanels() -> [String] {
    let layout = Store.dock.layout
    return ids.filter { layout.host(containing: $0) != nil }
  }
}
