import MetalGraphicsAutomation
import MetalGraphicsLib

/// The Storybook written with the immediate-mode UI. Run it with `swift run ImmediateStorybook`.
@main
enum ImmediateStorybookApp {
  @MainActor static func main() {
    if AutomationHost.runHeadlessIfRequested(scenes: Scenes.all, configure: { _ in
      Scenes.resetForTesting()
    }, commands: StorybookAutomation.commands, menus: { main, _ in StoryCommands.install(in: main) }) { return }
    RetainedApplication.run(scenes: Scenes.all) {
      AutomationHost.enableLiveIfRequested(commands: StorybookAutomation.commands)
    } menus: { main, _ in
      StoryCommands.install(in: main)
    }
  }
}
