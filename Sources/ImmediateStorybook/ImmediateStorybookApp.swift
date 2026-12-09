import MetalGraphicsAutomation
import MetalGraphicsLib

/// The Storybook written with the immediate-mode UI. Run it with `swift run ImmediateStorybook`.
@main
enum ImmediateStorybookApp {
  /// The app as automation launches it headless: a session, or a smoke check in a test.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: Scenes.all, configure: { _ in
      Scenes.resetForTesting()
    }, commands: StorybookAutomation.commands, menus: { main, _ in StoryCommands.install(in: main) })
  }

  @MainActor static func main() {
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: Scenes.all) {
      AutomationHost.enableLiveIfRequested(commands: StorybookAutomation.commands)
    } menus: { main, _ in
      StoryCommands.install(in: main)
    }
  }
}
