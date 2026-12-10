import AppKit
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib

/// `swift run Profiler [capture.mgtrace]`: attaches to a running profiling build (or builds and
/// launches one, or opens a saved capture), records live, and shows a frame strip, a timeline per
/// thread and the selected zone. docs/ProfilerPlan.md.
@main
enum ProfilerApp {
  @MainActor static func main() {
    // Started by Claude Code as the chat's tool server: relay, never start the UI.
    if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
      AgentToolBridge.run()
      exit(0)
    }
    // The agent's chats live in their own folder; before anything reads the shared store.
    AgentChatStore.appFolder = "ProfilerChats"
    // What the app prints, for the agent's app_logs; still shown in the terminal.
    AgentLogCapture.shared.start()
    // Windows count their frames, for the agent's perf and the graph's frame stats.
    AutomationFrameStats.isRecording = true
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: [scene]) {
      // A tab dragged out of the window becomes a window of its own.
      DockWindows.manage(ProfilerDock.space)
      AutomationHost.enableLiveIfRequested(commands: automationCommands)
      // The agent link: the Agent app (`swift run Agent`) holds the chat and drives the Profiler's
      // tools and panel hooks through it (debug builds).
      let link = ProfilerAgent.shared.session.link
      AgentPanelLink.serve(ProfilerPanelHost.shared, on: link)
      link.serveIfEnabled(app: "Profiler")
      start()
    } menus: { _, _ in }
  }

  static let scene = RetainedScene(
    "Profiler", id: "profiler", kind: .single, defaultSize: CGSize(width: 1240, height: 840), chrome: .translucent
  ) { _ in
    ProfilerRoot()
  }

  /// A capture named on the command line opens at launch.
  @MainActor static func start() {
    if let path = CommandLine.arguments.dropFirst().first(where: { $0.hasSuffix(".mgtrace") }) {
      do {
        try ProfilerSession.shared.open(URL(fileURLWithPath: path))
      } catch {
        ProfilerSession.shared.setNotice("Could not open \(path): \(error)")
      }
    }
  }

  /// The app as automation launches it headless: each launch starts from an empty session.
  @MainActor static var automation: AutomationApp {
    AutomationApp(
      scenes: [scene], configure: { app in
        ProfilerSession.shared.reset()
        ProfilerAgent.headlessApp = app
        app.manageDocking(ProfilerDock.space)
      }, commands: automationCommands)
  }

  /// `profiler.*`, `state.*`, `chat.*`, `agent.*` and `graph.*`.
  @MainActor static var automationCommands: [String: AutomationHost.Command] {
    ProfilerAutomation.commands.merging(ProfilerAgent.commands) { mine, _ in mine }
  }
}
