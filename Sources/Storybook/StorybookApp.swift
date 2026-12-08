import MetalGraphicsAutomation
import MetalGraphicsLib

/// A gallery of the design-system components. Run it with `swift run Storybook`.
@main
enum StorybookApp {
  @MainActor static func main() {
    if AutomationHost.runHeadlessIfRequested(scenes: StorybookScenes.all, configure: { app in
      StorybookScenes.resetForTesting()
      app.manageDocking(StorybookDock.space)
    }, commands: StorybookAutomation.commands, menus: { main, _ in StorybookCommands.install(in: main) }) { return }
    RetainedApplication.run(scenes: StorybookScenes.all) {
      DockWindows.manage(StorybookDock.space)
      AutomationHost.enableLiveIfRequested(commands: StorybookAutomation.commands)
    } menus: { main, _ in
      StorybookCommands.install(in: main)
    }
  }
}
