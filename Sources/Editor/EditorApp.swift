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
       menus: { _, file in file.addCommand("Open Folder…") { IDE.chooseFolder() } })
  }

  @MainActor static func main() {
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": false])
    RetainedApplication.run(scenes: EditorScenes.all) {
      IDE.ensureOutlinePanel()
      DockWindows.manage(IDE.space)
      AutomationHost.enableLiveIfRequested(commands: EditorAutomation.commands)
      IDE.openFolderAtLaunch(arguments: ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_MODE"] == nil ? CommandLine.arguments : [CommandLine.arguments[0]], environment: ProcessInfo.processInfo.environment)
      // Warm up the language server lookup before the first Swift file opens.
      DispatchQueue.global(qos: .utility).async { _ = SourceKitLSP.locate() }
      NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
        LanguageClient.shared.shutdown()
      }
    } menus: { _, file in
      // IDERoot handles ⌘O and the other editor shortcuts in the focused window.
      file.addCommand("Open Folder…") { IDE.chooseFolder() }
    }
  }
}
