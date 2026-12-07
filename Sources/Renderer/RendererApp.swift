import MetalGraphicsAutomation
import AppKit
import MetalGraphicsLib
import MetalGraphicsRendering
import UniformTypeIdentifiers

@main
enum RendererApp {
  static let scene = RetainedScene(
    "Renderer", id: "renderer", kind: .single, defaultSize: CGSize(width: 1360, height: 810)
  ) { _ in
    DockArea(RendererDock.space, host: "main")
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @MainActor static func main() {
    // Started by Claude Code as the chat's tool server: relay, never start the UI.
    if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
      AgentToolBridge.run()
      return
    }
    // A running chat turn is stopped, and every chat saved, when the app quits.
    let termination = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { AgentChatController.shared.shutDown() }
    }
    defer { NotificationCenter.default.removeObserver(termination); AgentChatController.shared.shutDown() }
    if AutomationHost.runHeadlessIfRequested(scenes: [scene], configure: { app in
      SceneDocument.shared.replace(with: .starter)
      RendererDock.space.reset()
      app.manageDocking(RendererDock.space)
    }, commands: automationCommands) { return }
    RetainedApplication.run(
      scenes: [scene], shouldClose: { _ in RendererFiles.confirmReplacement() },
      shouldQuit: { RendererFiles.confirmReplacement() }
    ) {
      DockWindows.manage(RendererDock.space)
      AutomationHost.enableLiveIfRequested(commands: automationCommands)
    } menus: { main, file in
      RendererFiles.install(in: main, file: file)
    }
  }

  @MainActor static var automationCommands: [String: AutomationHost.Command] {
    RendererAutomation.commands.merging(AgentAutomation.commands) { _, new in new }
  }
}

enum RendererDock {
  static let space = DockSpace(name: "renderer", kinds: [
    DockPanelKind("objects", title: "Scene") { _ in ObjectPanel() },
    DockPanelKind("view", title: "Viewport", tabStyle: .document) { panel in ViewportPanel(automationID: panel.id) },
    DockPanelKind("inspector", title: "Inspector", background: .groupedBackground) { _ in InspectorPanel() },
    DockPanelKind("agent", title: "Chat", background: .groupedBackground) { _ in ChatPanel() },
    DockPanelKind("shader", title: "Shader") { _ in ShaderPanel() },
    DockPanelKind("render", title: "Render", background: .groupedBackground) { _ in RenderPanel() },
  ]) {
    var layout = DockLayout()
    let objects = layout.addPanel(kind: "objects", title: "Scene")
    let view = layout.addPanel(kind: "view", title: "Viewport")
    let inspector = layout.addPanel(kind: "inspector", title: "Inspector")
    let agent = layout.addPanel(kind: "agent", title: "Chat")
    layout.hosts = [DockHost(id: "main", root: .row([
      .group([objects]), .group([view]), .group([inspector, agent]),
    ], fractions: [0.18, 0.56, 0.26]))]
    return layout
  }

  /// Selects the panel of `kind`, or opens one floating.
  static func show(kind: String, title: String) {
    if let panel = space.layout.panels.first(where: { $0.value.kind == kind }) {
      space.select(panel: panel.key)
      return
    }
    space.open(kind: kind, in: "main", at: DockRect(x: 420, y: 120, width: 520, height: 460))
  }

  static func showAgent() {
    if let panel = space.layout.panels.first(where: { $0.value.kind == "agent" }) {
      space.select(panel: panel.key)
      return
    }
    space.open(kind: "agent", in: "main", at: DockRect(x: 660, y: 180, width: 380, height: 420))
  }
}

@MainActor enum RendererFiles {
  private static let document = SceneDocument.shared
  /// Folders the user opened or saved a scene in this session.
  private static var chosenFolders: [URL] = []

  /// Where the chat agent may open and save scenes: the document's folder and the ones chosen.
  static var allowedFolders: [URL] {
    var folders = chosenFolders
    if let folder = document.url?.deletingLastPathComponent() { folders.append(folder) }
    var seen: Set<String> = []
    return folders.filter { seen.insert($0.standardizedFileURL.path).inserted }
  }

  static func noteChosen(_ url: URL) {
    let folder = url.deletingLastPathComponent()
    if !chosenFolders.contains(folder) { chosenFolders.append(folder) }
  }

  static func install(in main: NSMenu, file: NSMenu) {
    file.addCommand("New Scene", key: "n") {
      if confirmReplacement() { document.replace(with: RenderScene()) }
    }
    file.addCommand("Open Scene…", key: "o") { open() }
    file.addCommand("Save Scene", key: "s") { _ = save() }
    file.addCommand("Save Scene As…", key: "s", modifiers: [.command, .shift]) { _ = save(as: true) }
    if let edit = main.item(withTitle: "Edit")?.submenu {
      // Native panels retain their own text undo manager.
      for title in ["Undo", "Redo"] {
        if let item = edit.item(withTitle: title) { edit.removeItem(item) }
      }
      edit.addCommand("Undo", key: "z") { history(redo: false) }
      edit.addCommand("Redo", key: "z", modifiers: [.command, .shift]) { history(redo: true) }
      for title in ["Redo", "Undo"] {
        if let item = edit.item(withTitle: title) { edit.removeItem(item); edit.insertItem(item, at: 0) }
      }
    }
    let workspace = main.addSubmenu("Workspace")
    workspace.addCommand("Chat") { RendererDock.showAgent() }
    workspace.addCommand("Shader") { RendererDock.show(kind: "shader", title: "Shader") }
    workspace.addCommand("New Viewport") {
      RendererDock.space.open(kind: "view", in: "main", at: DockRect(x: 64, y: 64, width: 560, height: 400))
    }
    workspace.addCommand("Reset Panel Layout") { RendererDock.space.reset() }
    let scene = main.addSubmenu("Object")
    for shape in SceneShape.allCases {
      scene.addCommand("Add " + shape.rawValue.capitalized) { document.add(shape) }
    }
    scene.addItem(.separator())
    scene.addCommand("Duplicate Selection", key: "d") { document.duplicate() }
    scene.addCommand("Delete Selection", key: "\u{8}", modifiers: [.command]) { document.delete() }
  }

  private static func history(redo: Bool) {
    if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
      if redo { text.undoManager?.redo() } else { text.undoManager?.undo() }
    } else if redo { document.redo() } else { document.undo() }
  }

  static func confirmReplacement() -> Bool {
    guard document.isEdited else { return true }
    let alert = NSAlert()
    alert.messageText = "Save changes to \(document.url?.lastPathComponent ?? "Untitled Scene")?"
    alert.informativeText = "Closing without saving discards your changes."
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Discard")
    switch alert.runModal() {
    case .alertFirstButtonReturn: return save()
    case .alertThirdButtonReturn: return true
    default: return false
    }
  }

  private static func open() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = false
    guard let url = AutomationFileDialogs.runModal(panel)?.first else { return }
    noteChosen(url)
    guard confirmReplacement() else { return }
    do { try document.open(url) } catch { show(error) }
  }

  @discardableResult private static func save(as newLocation: Bool = false) -> Bool {
    var url = document.url
    if newLocation || url == nil {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.json]
      panel.nameFieldStringValue = url?.lastPathComponent ?? "Untitled Scene.json"
      panel.directoryURL = url?.deletingLastPathComponent()
      guard let selectedURL = AutomationFileDialogs.runModal(panel) else { return false }
      noteChosen(selectedURL)
      url = selectedURL
    }
    guard let url else { return false }
    do { try document.save(to: url); return true }
    catch { show(error); return false }
  }

  private static func show(_ error: Error) { NSAlert(error: error).runModal() }
}
