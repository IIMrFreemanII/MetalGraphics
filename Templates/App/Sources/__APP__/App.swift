import AppKit
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib

/// `swift run __APP__`. One scene; automation (MCP, headless or live) and, in debug builds, the
/// agent link the library's Agent app drives it through.
@main
enum __APP__App {
  /// Keeps the agent link's session alive.
  @MainActor static var agent: AgentCommandApp?

  @MainActor static func main() {
    AgentCommandApp.runToolBridgeIfRequested()
    AgentCommandApp.prepare(chatsFolder: "__APP__Chats")
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(scenes: [scene]) {
      AutomationHost.enableLiveIfRequested(commands: __APP__Automation.commands)
      agent = AgentCommandApp.serve(
        app: "__APP__", toolServer: "__app__",
        about: "__APP__, a task list (__app__.* commands add, remove and inspect tasks).",
        commands: { __APP__Automation.commands }, sourceRoot: AgentCommandApp.sourceRoot())
    } menus: { _, _ in }
  }

  static let scene = RetainedScene("__APP__", id: "main", defaultSize: CGSize(width: 720, height: 520)) { _ in
    RootView(model: .shared)
  }

  /// The app as automation launches it headless: an MCP session, or a smoke check in a test.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: [scene], configure: { _ in AppModel.shared.reset() }, commands: __APP__Automation.commands)
  }
}
