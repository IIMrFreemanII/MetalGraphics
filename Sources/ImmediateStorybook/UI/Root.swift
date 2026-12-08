import ImmediateUI
import MetalGraphicsCore

/// The Storybook window's frame: the sidebar of stories beside the toolbar, the canvas and the
/// addon panel (Controls or Actions) under it. Runs under `Store.state`'s lock, on the window's
/// thread, every frame the window is woken.
enum Root {
  static let panelHeight: Float = 240

  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    ui.splitView("main", sidebarWidth: 240, sidebar: {
      Sidebar.frame(ui, &s)
    }, detail: {
      Toolbar.frame(ui, &s)
      Canvas.frame(ui, &s)
      ui.divider()
      panel(ui, &s)
    })
  }

  /// The bottom panel: Controls or Actions, as the tabs say.
  private static func panel(_ ui: ImmediateContext, _ s: inout StorybookState) {
    let theme = ui.theme
    ui.vstack(.frame(maxWidth: .infinity).frame(height: panelHeight).alignment(.topLeading)) {
      ui.hstack(.frame(maxWidth: .infinity).padding(horizontal: theme.spacing.md, vertical: theme.spacing.xs).alignment(.leading)) {
        ui.id("panel") {
          var tab = Int(s.panel)
          if ui.segmented(.empty, selection: &tab, count: 3, .frame(width: 270).help("Panel"), title: { $0 == 0 ? "Controls" : $0 == 1 ? "Actions" : "Source" }) {
            s.panel = UInt8(tab)
          }
        }
      }
      ui.divider()
      switch s.panel {
      case 0: ControlsPanel.frame(ui, &s)
      case 1: ActionsPanel.frame(ui, &s)
      default: SourcePanel.frame(ui, &s)
      }
    }
  }
}
