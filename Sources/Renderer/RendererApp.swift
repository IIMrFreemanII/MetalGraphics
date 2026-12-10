import MetalGraphicsAutomation
import AppKit
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsLib
import MetalGraphicsRendering
import UniformTypeIdentifiers

@main
enum RendererApp {
  /// The window's smallest comfortable size. `RetainedScene` has no minimum yet: documentation only.
  static let minimumSize = CGSize(width: 1100, height: 680)

  static let scene = RetainedScene(
    "Renderer", id: "renderer", kind: .single, defaultSize: CGSize(width: 1360, height: 810), chrome: .translucent
  ) { _ in
    VStack(spacing: 0) {
      RendererTitleBar()
      DockArea(RendererDock.space, host: "main")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onKeyPress(phases: [.down]) { RendererKeys.handleInWindow($0) }
  }

  @MainActor static func main() {
    // Started by Claude Code as the chat's tool server: relay, never start the UI.
    if CommandLine.arguments.contains(AgentToolBridge.commandLineFlag) {
      AgentToolBridge.run()
      return
    }
    // Windows count their frames, for the app graph's frame stats (the chat agent reads them):
    // two clock reads and a few additions per frame. Before any window opens.
    AutomationFrameStats.isRecording = true
    // What the app prints, for the agent's app_logs; still shown in the terminal.
    AgentLogCapture.shared.start()
    // A running chat turn is stopped, and every chat saved, when the app quits.
    let termination = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { AgentChatController.shared.shutDown() }
    }
    defer { NotificationCenter.default.removeObserver(termination); AgentChatController.shared.shutDown() }
    if AutomationHost.runHeadlessIfRequested(automation) { return }
    RetainedApplication.run(
      scenes: [scene], shouldClose: { _ in RendererFiles.confirmReplacement() },
      shouldQuit: { RendererFiles.confirmReplacement() }
    ) {
      DockWindows.manage(RendererDock.space)
      AutomationHost.enableLiveIfRequested(commands: automationCommands)
      // The agent link: the Agent app drives this Renderer's tools and panel hooks (debug builds).
      let link = AgentChatController.shared.session.link
      AgentPanelLink.serve(RendererPanelHost(store: .shared, controller: { AgentChatController.shared }), on: link)
      RendererActions.shared.forward = { text, mode, references in link.forward(text: text, mode: mode, references: references) }
      link.openAgentApp = { AgentAppOpener.open(app: "Renderer", sourceRoot: sourceRoot) }
      AgentComposerInbox.shared.onInsert.set { MainActor.assumeIsolated { if !link.attached, link.isServing { _ = link.openAgentApp?() } } }
      link.serveIfEnabled(app: "Renderer")
    } menus: { installMenus($0, $1) }
  }

  /// The package root: `METALGRAPHICS_SOURCE_ROOT`, else this file's place in the tree. Debug builds
  /// only; nil in Release or when the sources are not there.
  static var sourceRoot: URL? {
    #if DEBUG
    func valid(_ url: URL) -> URL? {
      FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) ? url : nil
    }
    if let root = ProcessInfo.processInfo.environment["METALGRAPHICS_SOURCE_ROOT"], !root.isEmpty {
      return valid(URL(fileURLWithPath: root, isDirectory: true))
    }
    // This file is Sources/Renderer/RendererApp.swift.
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    return valid(url)
    #else
    return nil
    #endif
  }

  /// The app as automation launches it headless: a session, or a smoke check in a test.
  @MainActor static var automation: AutomationApp {
    AutomationApp(scenes: [scene], configure: { app in
      resetForTesting()
      app.manageDocking(RendererDock.space)
    }, commands: automationCommands, menus: installMenus)
  }

  /// What a new process starts from: the starter scene, the default dock layout and the Move
  /// tool. Cameras and viewport options belong to mounted viewports and start afresh with them.
  @MainActor static func resetForTesting() {
    SceneDocument.shared.replace(with: .starter)
    RendererDock.space.reset()
    RendererTools.shared.setTool(.move)
  }

  /// The menu bar's own items, live and in headless sessions.
  @MainActor static func installMenus(_ main: NSMenu, _ file: NSMenu) {
    RendererFiles.install(in: main, file: file)
  }

  @MainActor static var automationCommands: [String: AutomationHost.Command] {
    RendererAutomation.commands.merging(AgentAutomation.commands) { _, new in new }.merging(RendererActions.commands) { _, new in new }
      .merging(RendererState.commands) { _, new in new }
      .merging(RendererWorkspace.commands) { _, new in new }
      .merging(RendererGraph.commands) { _, new in new }
  }
}

enum RendererDock {
  /// The rail's icon colour: the panels' tiles are quiet until selected.
  private static func rail(_ icon: ThemeIcon) -> @Sendable (String) -> (ThemeIcon, float4)? {
    { _ in (icon, .secondaryLabel) }
  }

  static let space = DockSpace(name: "renderer.v2", kinds: [
    DockPanelKind("objects", title: "Outliner", background: .windowBackground, tabStyle: .rail,
                  tabIcon: rail(.layers)) { _ in ObjectPanel() },
    DockPanelKind("inspector", title: "Inspector", background: .windowBackground, tabStyle: .rail,
                  tabIcon: rail(.inspector)) { _ in InspectorPanel() },
    DockPanelKind("lights", title: "Lights", background: .windowBackground, tabStyle: .rail,
                  tabIcon: rail(.sun)) { _ in LightsPanel() },
    DockPanelKind("shader", title: "Shader", background: .windowBackground, tabStyle: .rail,
                  tabIcon: rail(.document)) { _ in ShaderPanel() },
    DockPanelKind("render", title: "Renders", background: .windowBackground, tabStyle: .rail,
                  tabIcon: rail(.photo)) { _ in RendersPanel() },
    DockPanelKind("view", title: "Viewport", tabStyle: .document, showsBar: false) { panel in
      ViewportPanel(automationID: panel.id, storage: panel.storage)
    },
  ]) {
    var layout = DockLayout()
    let rail = ["objects": "Outliner", "inspector": "Inspector", "lights": "Lights", "shader": "Shader", "render": "Renders"]
    let railIDs = ["objects", "inspector", "lights", "shader", "render"].map { kind in
      layout.addPanel(kind: kind, title: rail[kind]!)
    }
    let view = layout.addPanel(kind: "view", title: "Viewport")
    // The chat is the Agent app's (`swift run Agent`), over the agent link: no panel here.
    layout.hosts = [DockHost(id: "main", root: .row([
      .group(railIDs, selected: railIDs[0]), .group([view]),
    ], fractions: [0.235, 0.765]))]
    return layout
  }

  /// Selects the panel of `kind`, unfolding its rail group if it was folded; or opens one
  /// floating when there is none.
  static func show(kind: String, title: String) {
    if let panel = space.layout.panels.first(where: { $0.value.kind == kind }) {
      space.select(panel: panel.key)
      if let group = space.group(containing: panel.key), space.isCollapsed(group: group) {
        space.setCollapsed(false, group: group)
      }
      return
    }
    space.open(kind: kind, in: "main", at: DockRect(x: 420, y: 120, width: 520, height: 460))
  }

  /// The rail panels, as the Workspace menu's Show items name them.
  static let railPanels: [(kind: String, title: String)] = [
    ("objects", "Outliner"), ("inspector", "Inspector"), ("lights", "Lights"), ("shader", "Shader"), ("render", "Renders"),
  ]

  /// Opens a viewport floating over the main host. Returns its id (also its automation viewport id).
  @discardableResult
  static func newViewport() -> String? {
    space.open(kind: "view", in: "main", at: DockRect(x: 64, y: 64, width: 560, height: 400))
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
      if confirmReplacement() { newScene() }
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
    for (kind, title) in RendererDock.railPanels {
      workspace.addCommand("Show " + title) { RendererDock.show(kind: kind, title: title) }
    }
    workspace.addItem(.separator())
    workspace.addCommand("New Viewport") { RendererDock.newViewport() }
    workspace.addCommand("Reset Panel Layout") { RendererDock.space.reset() }
    let scene = main.addSubmenu("Object")
    for shape in SceneShape.allCases {
      scene.addCommand("Add " + shape.rawValue.capitalized) { document.add(shape) }
    }
    scene.addItem(.separator())
    scene.addCommand("Duplicate Selection", key: "d") { document.duplicate() }
    scene.addCommand("Delete Selection", key: "\u{8}", modifiers: [.command]) { document.delete() }
    scene.addItem(.separator())
    RendererActions.install(in: scene)
  }

  /// File > New Scene, once any unsaved changes are settled: an empty scene, no file, no history.
  static func newScene() { document.replace(with: RenderScene()) }

  private static func history(redo: Bool) {
    if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
      if redo { text.undoManager?.redo() } else { text.undoManager?.undo() }
    } else if redo { document.redo() } else { document.undo() }
  }

  /// Runs `body` on the main thread, where AppKit panels and alerts belong: at once when already
  /// there, else as soon as the main thread is free. The title row calls from its window's thread.
  nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(body) }
    else { DispatchQueue.main.async { MainActor.assumeIsolated(body) } }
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

  static func open() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = false
    guard let url = AutomationFileDialogs.runModal(panel)?.first else { return }
    open(url)
  }

  /// Opens the scene at `url`, after asking about unsaved changes.
  static func open(_ url: URL) {
    noteChosen(url)
    guard confirmReplacement() else { return }
    do { try document.open(url); RecentScenes.push(url) } catch { show(error) }
  }

  @discardableResult static func save(as newLocation: Bool = false) -> Bool {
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
    do { try document.save(to: url); RecentScenes.push(url); return true }
    catch { show(error); return false }
  }

  /// Reloads the scene from its file, after confirming that the changes are dropped.
  static func revert() {
    guard let url = document.url, document.isEdited else { return }
    let alert = NSAlert()
    alert.messageText = "Revert to the saved version of \(url.lastPathComponent)?"
    alert.informativeText = "Your changes since the last save are discarded."
    alert.addButton(withTitle: "Revert")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    do { try document.open(url) } catch { show(error) }
  }

  /// Asks for a new name for the scene's file: Save As for a scene that has none.
  static func promptRename() {
    guard let url = document.url else { save(as: true); return }
    let alert = NSAlert()
    alert.messageText = "Rename Scene"
    alert.informativeText = "The file is renamed in its folder."
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = url.deletingPathExtension().lastPathComponent
    alert.accessoryView = field
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    do { try renameFile(to: field.stringValue) } catch { show(error) }
  }

  /// Moves the scene's file to `name` + ".json" in the same folder and points the document at
  /// it. A taken or empty name, or a failed move, throws and changes nothing.
  @discardableResult
  nonisolated static func renameFile(to name: String, of document: SceneDocument = .shared) throws -> URL {
    guard let url = document.url else { throw RenameError("The scene has no file yet: save it first.") }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":") else {
      throw RenameError("Enter a file name without slashes or colons.")
    }
    let target = url.deletingLastPathComponent().appendingPathComponent(trimmed).appendingPathExtension("json")
    if target.standardizedFileURL == url.standardizedFileURL { return url }
    guard !FileManager.default.fileExists(atPath: target.path) else {
      throw RenameError("A file named \(target.lastPathComponent) already exists in that folder.")
    }
    try FileManager.default.moveItem(at: url, to: target)
    document.setFileURL(target)
    RecentScenes.push(target)
    return target
  }

  struct RenameError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }

  private static func show(_ error: Error) { NSAlert(error: error).runModal() }
}
