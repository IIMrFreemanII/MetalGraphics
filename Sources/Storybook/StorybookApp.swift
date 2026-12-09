import MetalGraphicsAutomation
import MetalGraphicsLib

/// A gallery of the design-system components. Run it with `swift run Storybook`.
@main
enum StorybookApp {
  /// The app as automation launches it headless: a session, or a smoke check in a test.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: StorybookScenes.all, configure: { app in
      StorybookScenes.resetForTesting()
      app.manageDocking(StorybookDock.space)
    }, commands: StorybookAutomation.commands, menus: { main, _ in StorybookCommands.install(in: main) })
  }

  @MainActor static func main() {
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: StorybookScenes.all) {
      DockWindows.manage(StorybookDock.space)
      AutomationHost.enableLiveIfRequested(commands: StorybookAutomation.commands)
    } menus: { main, _ in
      StorybookCommands.install(in: main)
    }
  }
}
