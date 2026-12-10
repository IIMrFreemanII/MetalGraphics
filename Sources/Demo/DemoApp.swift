import AppKit
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib

@main
enum DemoApp {
  /// Keeps the agent link's session and hosts alive.
  @MainActor static var agent: AgentCommandApp?

  @MainActor static func main() {
    AgentCommandApp.runToolBridgeIfRequested()
    AgentCommandApp.prepare(chatsFolder: "DemoChats")
    FrameStatsModel.install()
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: AppScenes.all) {
      DockWindows.manage(Workspace.space)
      AutomationHost.enableLiveIfRequested(commands: DemoAutomation.commands)
      // The agent link: the Agent app drives this demo through its commands (debug builds).
      agent = AgentCommandApp.serve(
        app: "Demo", toolServer: "demo",
        about: "the demo app of the UI library (demo.* commands select pages and open windows).",
        commands: { DemoAutomation.commands }, sourceRoot: AgentCommandApp.sourceRoot())
    } menus: { installMenus($0, $1) }
  }

  /// The app as automation launches it headless: a session, or a smoke check in a test.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: AppScenes.all, configure: { app in
      AppScenes.resetForTesting()
      app.manageDocking(Workspace.space)
    }, commands: DemoAutomation.commands, menus: installMenus)
  }

  /// The menu bar's own items, live and in headless sessions.
  @MainActor static func installMenus(_ main: NSMenu, _ file: NSMenu) {
    file.addCommand("Open Shared State Window", key: "k", modifiers: [.command, .shift]) {
      openWindow(scene: SharedStateWindow.id)
    }
    file.addCommand("Open Workspace Window", key: "d", modifiers: [.command, .shift]) {
      openWindow(scene: Workspace.windowID)
    }
  }

  /// Opens the window of a scene: what File ▸ Open Shared State Window and Open Workspace Window
  /// do, what File ▸ New Window does for the Demos scene, and what `demo.openWindow` calls.
  @MainActor static func openWindow(scene id: String) {
    Windows.open(id: id)
  }
}
