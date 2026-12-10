import MetalGraphicsAgentUI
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

  /// Keeps the agent link's session and hosts alive.
  @MainActor static var agent: AgentCommandApp?

  @MainActor static func main() {
    AgentCommandApp.runToolBridgeIfRequested()
    AgentCommandApp.prepare(chatsFolder: "ImmediateStorybookChats")
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: Scenes.all) {
      AutomationHost.enableLiveIfRequested(commands: StorybookAutomation.commands)
      // The agent link: the Agent app drives this Storybook through its commands (debug builds).
      agent = AgentCommandApp.serve(
        app: "ImmediateStorybook", toolServer: "immediatestorybook",
        about: "the immediate-mode component gallery (storybook.* commands select stories, set args, switch panels).",
        commands: { StorybookAutomation.commands }, sourceRoot: AgentCommandApp.sourceRoot())
    } menus: { main, _ in
      StoryCommands.install(in: main)
    }
  }
}
