import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import AppKit
import EditorCore
import MetalGraphicsLib

/// The Swift editor: `swift run Editor [folder]`. See docs/Editor.md.
@main
enum EditorApp {
  /// The app as automation launches it headless: a session, or a smoke check in a test.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: EditorScenes.all, configure: { app in
      EditorScenes.resetForTesting()
      IDE.ensureOutlinePanel()
      app.manageDocking(IDE.space)
    }, commands: EditorAutomation.commands,
       menus: installMenus)
  }

  /// The File menu's own items, live and in headless sessions. IDERoot handles ⌘O and the other
  /// editor shortcuts in the focused window.
  @MainActor static func installMenus(_ main: NSMenu, _ file: NSMenu) {
    file.addCommand("Open Folder…") { IDE.chooseFolder() }
    file.addCommand("Close Folder", key: "w", modifiers: [.command, .control]) { IDE.closeFolder() }
  }

  /// Keeps the agent link's session and hosts alive.
  @MainActor static var agent: AgentCommandApp?

  @MainActor static func main() {
    AgentCommandApp.runToolBridgeIfRequested()
    AgentCommandApp.prepare(chatsFolder: "EditorChats")
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": false])
    RetainedApplication.run(scenes: EditorScenes.all) {
      IDE.ensureOutlinePanel()
      DockWindows.manage(IDE.space)
      AutomationHost.enableLiveIfRequested(commands: EditorAutomation.commands)
      // The agent link: the Agent app drives this editor through its commands (debug builds).
      agent = AgentCommandApp.serve(
        app: "Editor", toolServer: "editor",
        about: "a Swift code editor (editor.* commands open folders and files, save, build, run and test).",
        commands: { EditorAutomation.commands }, sourceRoot: AgentCommandApp.sourceRoot())
      IDE.openFolderAtLaunch(arguments: ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_MODE"] == nil ? CommandLine.arguments : [CommandLine.arguments[0]], environment: ProcessInfo.processInfo.environment)
      // Warm up the language server lookup before the first Swift file opens.
      DispatchQueue.global(qos: .utility).async { _ = SourceKitLSP.locate() }
      NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
        LanguageClient.shared.shutdown()
      }
    } menus: { installMenus($0, $1) }
  }
}
