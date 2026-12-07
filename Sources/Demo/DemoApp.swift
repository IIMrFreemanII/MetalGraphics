import AppKit
import MetalGraphicsAutomation
import MetalGraphicsLib

@main
enum DemoApp {
  @MainActor static func main() {
    if AutomationHost.runHeadlessIfRequested(scenes: AppScenes.all, configure: { app in
      AppScenes.resetForTesting()
      app.manageDocking(Workspace.space)
    }, menus: installMenus) { return }
    RetainedApplication.run(scenes: AppScenes.all) {
      DockWindows.manage(Workspace.space)
      AutomationHost.enableLiveIfRequested()
    } menus: { installMenus($0, $1) }
  }

  /// The menu bar's own items, live and in headless sessions.
  @MainActor static func installMenus(_ main: NSMenu, _ file: NSMenu) {
    file.addCommand("Open Shared State Window", key: "k", modifiers: [.command, .shift]) {
      Windows.open(id: SharedStateWindow.id)
    }
    file.addCommand("Open Workspace Window", key: "d", modifiers: [.command, .shift]) {
      Windows.open(id: Workspace.windowID)
    }
  }
}
