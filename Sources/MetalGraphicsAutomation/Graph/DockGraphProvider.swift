import AppGraph
import Foundation
import MetalGraphicsLib

/// The app graph's dock: each host (a window's dock area, or a detached one) and its panels,
/// which tab each group shows, and the window each host is shown in. Reads only the dock
/// model; nothing runs on a window's thread.
@MainActor public final class DockGraphProvider: AppGraphProvider {
  public let key: String
  private let spaces: [DockSpace]
  private var windows: [ObjectIdentifier: String] = [:]

  public init(spaces: [DockSpace], key: String = "dock") {
    self.spaces = spaces
    self.key = key
  }

  public func stamp() async -> AppGraphStamp? {
    var stamp = AppGraphStamp()
    windows = Dictionary(AutomationGraphWindow.all().map { (ObjectIdentifier($0.handle), $0.id) }, uniquingKeysWith: { a, _ in a })
    for space in spaces {
      stamp.add(space.generation)
      for area in space.shownAreas().sorted(by: { $0.host < $1.host }) {
        stamp.add(area.host)
        stamp.add(area.window.flatMap { windows[ObjectIdentifier($0)] } ?? "")
      }
    }
    return stamp
  }

  public func contribute(into builder: inout AppGraphBuilder) async {
    var shownTitles: [String] = []
    for space in spaces {
      let layout = space.layout
      var shownIn: [String: String] = [:]
      for area in space.shownAreas() {
        if let window = area.window.flatMap({ windows[ObjectIdentifier($0)] }) { shownIn[area.host] = window }
      }
      for host in layout.hosts {
        let hostID = "mg://dockhost/" + host.id
        builder.node(hostID, kind: "dockhost", label: layout.title(ofHost: host.id), group: "dock:" + space.name, attributes: [
          ("detached", host.isDetached ? "true" : ""), ("floating", host.floating.isEmpty ? "" : "\(host.floating.count)"),
          ("shown", shownIn[host.id] == nil ? "false" : "true"),
        ])
        if let window = shownIn[host.id] { builder.edge(hostID, "mg://window/" + window, "shown_in") }
        let panels = (host.root?.panels ?? []) + host.floating.flatMap(\.node.panels)
        for panel in panels {
          guard let info = layout.panels[panel] else { continue }
          let tabs = layout.tabs(holding: panel)
          let selected = tabs?.shown == panel
          let id = "mg://panel/" + panel
          builder.node(id, kind: "panel", label: info.title, group: "panel:" + panel, attributes: [
            ("type", info.kind), ("selected", selected ? "true" : "false"),
            ("collapsed", tabs?.collapsed == true ? "true" : ""), ("edited", info.isEdited ? "true" : ""),
            ("badge", info.badge > 0 ? "\(info.badge)" : ""),
            ("floating", host.floating.contains { $0.node.panels.contains(panel) } ? "true" : ""),
          ])
          builder.edge(id, hostID, "in")
          if selected && tabs?.collapsed != true && shownIn[host.id] != nil { shownTitles.append(info.title) }
        }
      }
    }
    if !shownTitles.isEmpty { builder.summary("panels shown: " + shownTitles.joined(separator: ", ")) }
  }
}
