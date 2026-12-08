import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib

/// `workspace.*` automation commands: the Workspace menu's own paths (`RendererDock`), plus a
/// read of the dock. They run on the main actor, as the menu does.
enum RendererWorkspace {
  @MainActor static var commands: [String: AutomationHost.Command] {
    [
      "workspace.inspect": { _ in inspect() },
      "workspace.setChat": { try setChat($0) },
      "workspace.toggleChat": { _ in RendererDock.toggleAgent(); return inspect() },
      "workspace.showPanel": { try showPanel($0) },
      "workspace.newViewport": { _ in try newViewport() },
      "workspace.resetLayout": { _ in RendererDock.space.reset(); return inspect() },
    ]
  }

  @MainActor static func setChat(_ a: AutomationValue) throws -> AutomationValue {
    guard let visible = a["visible"].bool else { throw RendererAutomation.invalid("visible must be a boolean.") }
    RendererDock.setAgent(visible: visible)
    return inspect()
  }

  /// `panel`: a menu title, "Outliner", "Inspector", "Lights", "Shader" or "Renders".
  @MainActor static func showPanel(_ a: AutomationValue) throws -> AutomationValue {
    let titles = RendererDock.railPanels.map(\.title)
    guard let name = a["panel"].string, let entry = RendererDock.railPanels.first(where: { $0.title == name }) else {
      throw RendererAutomation.invalid("panel must be one of \(titles.joined(separator: ", ")).")
    }
    RendererDock.show(kind: entry.kind, title: entry.title)
    return inspect()
  }

  @MainActor static func newViewport() throws -> AutomationValue {
    guard let id = RendererDock.newViewport() else {
      throw AutomationError("no_host", "The dock has no main host to open a viewport in.")
    }
    var result = inspect().object ?? [:]
    result["viewportID"] = .string(id)
    return .object(result)
  }

  /// `railPanel`: the title of the rail's shown panel; `railFolded`: its group is folded to the
  /// icon column; `chat`: whether Chat is open; `viewports`: ids of viewport panels in the
  /// dock (a floating one is mounted with its own camera id once drawn: see `scene.inspect`).
  @MainActor static func inspect() -> AutomationValue {
    let space = RendererDock.space
    let layout = space.layout
    var shown: String?
    var folded = false
    if let key = layout.panels.first(where: { $0.value.kind == "objects" })?.key,
       let tabs = layout.tabs(holding: key) {
      folded = space.isCollapsed(group: tabs.id)
      shown = tabs.selected.flatMap { layout.panels[$0]?.title }
    }
    let panels = layout.panels.values.map(\.title)
    let viewports = layout.panels.filter { $0.value.kind == "view" }.map(\.key).sorted()
    return ["chat": .bool(RendererDock.isAgentShown), "railPanel": shown.map { .string($0) } ?? .null,
            "railFolded": .bool(folded), "panels": .array(panels.sorted().map { .string($0) }),
            "viewports": .array(viewports.map { .string($0) })]
  }
}
