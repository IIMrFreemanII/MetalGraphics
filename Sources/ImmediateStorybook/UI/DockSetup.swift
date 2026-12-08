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
  static let roomID: ImText = "storybook.dock.room"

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

  /// Whether `layout` is one this app can show: its panels are the app's, each placed once.
  static func isValid(_ layout: DockLayout) -> Bool {
    guard layout.host(host) != nil, Set(layout.panels.keys) == Set(ids) else { return false }
    return ids.allSatisfy { layout.host(containing: $0) != nil }
  }

  /// A panel closed with its tab comes back, in a group of its own along the bottom.
  static func ensurePanels(_ layout: inout DockLayout) {
    for (id, title) in zip(ids, titles) where layout.panels[id] == nil || layout.host(containing: id) == nil {
      _ = layout.addPanel(kind: "storybook", title: title, id: id)
      _ = layout.place(.group([id]), at: .hostEdge(host, .bottom))
    }
  }

  /// The dock of the main window, and the windows its torn-out panels are in.
  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    var style = Style.frame(width: 0, height: 0)
    if let room = s.dockRoom {
      style = Style.frame(width: room.z, height: room.w).offset(x: room.x, y: room.y)
      // The dock lays its groups out at the size it had last frame: another frame when that is
      // not the room's.
      if let have = ui.lastRect(dockID), abs(have.z - room.z) < 0.5, abs(have.w - room.w) < 0.5 {} else { ui.requestFrame() }
    } else {
      ui.requestFrame()
    }
    let changed = ui.dockArea(dockID, layout: &Store.dock.layout, host: host, style) { id in
      panel(ui, id, &s, inMain: true)
    }
    if changed {
      ensurePanels(&Store.dock.layout)
      ui.requestFrame()
    }
    let layout = Store.dock.layout
    if layout != s.savedDock {
      s.savedDock = layout
      Persistence.setDock(layout)
    }
    // The panels in windows of their own draw what this frame changed.
    if hasDetached { Store.wakeWindowsOfPanels() }
    ui.dockWindows(Store.dock, home: host, panel: { ui, id in
      Store.state.withLock { panel(ui, id, &$0, inMain: false) }
    })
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

  /// Shows panel `id`, whichever group it is in (a command's and a test's way of choosing a tab).
  static func show(_ id: String) {
    Store.dock.layout.select(panel: id)
  }
}
