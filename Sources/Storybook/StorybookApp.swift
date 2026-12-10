import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib

/// A gallery of the design-system components. Run it with `swift run Storybook`.
@main
enum StorybookApp {
  @MainActor static func main() {
    // Started by Claude Code as the chat's tool server: relay, never start the UI.
    if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
      AgentToolBridge.run()
      exit(0)
    }
    // The agent's chats live in their own folder; before anything reads the shared store.
    AgentChatStore.appFolder = "StorybookChats"
    // What the app prints, for the agent's app_logs; still shown in the terminal.
    AgentLogCapture.shared.start()
    // Windows count their frames, for the agent's perf and the graph's frame stats: two clock
    // reads and a few additions per frame. Before any window opens.
    AutomationFrameStats.isRecording = true
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: StorybookScenes.all) {
      DockWindows.manage(StorybookDock.space)
      AutomationHost.enableLiveIfRequested(commands: automationCommands)
      // After a relaunch the agent comes back to the story and the chat it was working in.
      Task { @MainActor in await StorybookAgent.shared.resumeIfRelaunched() }
      // The agent link: the Agent app drives this Storybook's tools and panel hooks (debug builds).
      let link = StorybookAgent.shared.session.link
      AgentPanelLink.serve(StorybookPanelHost.shared, on: link)
      StorybookAgent.shared.actions.forward = { text, mode, references in link.forward(text: text, mode: mode, references: references) }
      link.onInlineUpdate = { StorybookInlineEdit.shared.remoteUpdate($0) }
      link.openAgentApp = { AgentAppOpener.open(app: "Storybook", sourceRoot: StorybookAgent.sourceRoot) }
      AgentComposerInbox.shared.onInsert.set { MainActor.assumeIsolated { if !link.attached, link.isServing { _ = link.openAgentApp?() } } }
      link.serveIfEnabled(app: "Storybook")
    } menus: { main, _ in
      StorybookCommands.install(in: main)
    }
  }

  /// The app as automation launches it headless: a session, or a smoke check in a test.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: StorybookScenes.all, configure: { app in
      StorybookScenes.resetForTesting()
      app.manageDocking(StorybookDock.space)
      StorybookCanvas.headlessApp = app
    }, commands: automationCommands, menus: { main, _ in StorybookCommands.install(in: main) })
  }

  /// The app's commands and the agent's (`chat.*`, `agent.*`, `graph.*`).
  @MainActor static var automationCommands: [String: AutomationHost.Command] {
    StorybookAutomation.commands.merging(StorybookAgent.commands) { mine, _ in mine }
  }
}
