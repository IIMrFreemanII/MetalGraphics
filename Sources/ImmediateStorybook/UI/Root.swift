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
    if !StoryDock.hasDetached { s.inspectorWanted = false }
    ui.splitView("main", sidebarWidth: 240, .fill(), sidebar: {
      Sidebar.frame(ui, &s)
    }, detail: {
      Toolbar.frame(ui, &s)
      StoryDock.frame(ui, &s)
    })
  }
}
