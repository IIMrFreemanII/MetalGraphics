import ImmediateUI
import MetalGraphicsCore

/// The Storybook window's frame: the sidebar of stories beside the toolbar and the dock of the
/// canvas and the addon panels (Controls, Actions, Source, Inspector, Interactions). Runs under
/// `Store.state`'s lock, on the window's thread, every frame the window is woken.
enum Root {
  static func frame(_ ui: ImmediateContext, _ s: inout StorybookState) {
    // The Inspector asks for its snapshot by drawing: it is taken while it was drawn last frame
    // (or while a panel is in a window of its own, which this window's frames do not see).
    s.snapshotWanted = s.inspectorWanted
    s.hasDetached = StoryDock.hasDetached
    if !s.hasDetached { s.inspectorWanted = false }
    ui.zstack(.fill().alignment(.topLeading)) {
      ui.splitView("main", sidebarWidth: 240, sidebar: {
        Sidebar.frame(ui, &s)
      }, detail: {
        Toolbar.frame(ui, &s)
        // The dock's room: an empty area under the toolbar. The dock is laid over it, at a fixed
        // size read back from it, because a dock's own groups have fixed sizes and would
        // otherwise hold the detail pane open at the window's width.
        s.dockRoom = ui.lastRect(StoryDock.roomID)
        ui.geometry(StoryDock.roomID, .fill()) { _ in }
      })
      StoryDock.frame(ui, &s)
    }
  }
}
