import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib

/// The editor's automation commands: what the menu and keys do, through the same `IDE`,
/// `OpenFiles` and `BuildController` calls, plus `editor.inspect` and the state a relaunch keeps.
/// Nothing runs unless a command is called.
///
/// Undo and Redo (Edit menu) are the focused text view's own; there is no command for them.
enum EditorAutomation {
  @MainActor static var commands: [String: AutomationHost.Command] {
    [
      "editor.inspect": { _ in await inspect() },
      "editor.openFolder": { try await openFolder($0) },
      "editor.closeFolder": { _ in
        IDE.closeFolder()
        return await inspect()
      },
      "editor.openFile": { try await openFile($0) },
      "editor.selectTab": { try await selectTab($0) },
      "editor.save": { try await save($0) },
      "editor.saveAll": { _ in
        await OpenFiles.shared.saveAllAndWait()
        return await inspect()
      },
      "editor.closeTab": { try await closeTab($0) },
      "editor.build": { _ in BuildController.shared.start(.build); return await inspect() },
      "editor.run": { a in BuildController.shared.start(.run(product: a["product"].string)); return await inspect() },
      "editor.test": { _ in BuildController.shared.start(.test); return await inspect() },
      "editor.stop": { _ in BuildController.shared.stop(); return await inspect() },
      "state.save": { try await saveState($0) },
      "state.restore": { try await restoreState($0) },
    ]
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }

  // MARK: - Inspect

  /// The open folder, the tabs in the order of their paths, the active file, and the build. The
  /// active file and caret are the mounted panel's, so it lets the windows settle first.
  @MainActor static func inspect() async -> AutomationValue {
    await AutomationHost.settle()
    let layout = IDE.space.layout
    let workspace = WorkspaceModel.shared
    var tabs: [(id: String, path: String, title: String, edited: Bool, selected: Bool)] = []
    for (id, info) in layout.panels where info.kind == IDE.fileKind {
      tabs.append((id, IDE.path(of: info), info.title, info.isEdited, layout.tabs(holding: id)?.selected == id))
    }
    tabs.sort { $0.path < $1.path }
    var active = workspace.activeFile
    if !tabs.contains(where: { $0.path == active }) { active = tabs.first { $0.selected }?.path ?? "" }
    var cursor: AutomationValue = .null
    if !active.isEmpty, let caret = await OpenFiles.shared.perform(path: active, { $0.caret?().map { [$0.line, $0.column] } }),
       let caret {
      cursor = ["line": .number(Double(caret[0])), "column": .number(Double(caret[1]))]
    }
    return [
      "folder": .string(workspace.rootPath),
      "scanned": .bool(workspace.root != nil),
      "activeFile": active.isEmpty ? .null : .string(active),
      "cursor": cursor,
      "dirty": .bool(tabs.contains { $0.edited }),
      "tabs": .array(tabs.map { tab in
        ["id": .string(tab.id), "path": .string(tab.path), "title": .string(tab.title),
         "dirty": .bool(tab.edited), "selected": .bool(tab.selected), "active": .bool(tab.path == active)]
      }),
      "build": ["state": .string(BuildModel.shared.state.rawValue), "summary": .string(BuildModel.shared.summary)],
    ]
  }

  // MARK: - Commands

  /// File > Open Folder…, and ⌘O: the same `IDE.openFolder`, without the picker.
  @MainActor static func openFolder(_ a: AutomationValue) async throws -> AutomationValue {
    guard let path = a["path"].string, path.hasPrefix("/") else { throw invalid("editor.openFolder needs an absolute path.") }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
      throw AutomationError("folder_not_found", "No folder at \(path).")
    }
    IDE.openFolder(path)
    return await inspect()
  }

  /// Opens (or picks) the tab of a file, as the navigator and Quick Open do. Optional `line` and
  /// `column` (from 1) put the caret there, as a problem from the list does.
  @MainActor static func openFile(_ a: AutomationValue) async throws -> AutomationValue {
    let path = try filePath(a, mustBeOpen: false)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
      throw AutomationError("file_not_found", "No file at \(path).")
    }
    if let line = a["line"].number {
      IDE.openFile(path, line: Int(line), column: Int(a["column"].number ?? 1))
    } else {
      IDE.openFile(path)
    }
    return await inspect()
  }

  @MainActor static func selectTab(_ a: AutomationValue) async throws -> AutomationValue {
    let path = try filePath(a, mustBeOpen: true)
    IDE.selectFile(path)
    return await inspect()
  }

  /// ⌘S on a tab (the active one without `path`).
  @MainActor static func save(_ a: AutomationValue) async throws -> AutomationValue {
    let path = try filePath(a, mustBeOpen: true, defaultingToActive: true)
    guard let saved = await OpenFiles.shared.perform(path: path, { $0.saveAction?() ?? false }) else {
      throw AutomationError("file_not_shown", "\(path) has a tab, but no window shows it yet.")
    }
    guard saved else { throw AutomationError("save_failed", "Could not save \(path).") }
    return await inspect()
  }

  /// Closing a tab by its x. An unsaved one needs `save: true` or `discard: true`, which are the
  /// alert's Save and Don't Save.
  @MainActor static func closeTab(_ a: AutomationValue) async throws -> AutomationValue {
    let path = try filePath(a, mustBeOpen: true, defaultingToActive: true)
    let dirty = IDE.space.layout.panels.values.contains { $0.kind == IDE.fileKind && IDE.path(of: $0) == path && $0.isEdited }
    if dirty {
      if a["save"].bool == true {
        let saved = await OpenFiles.shared.perform(path: path, { $0.saveAction?() ?? false }) ?? false
        guard saved else { throw AutomationError("save_failed", "Could not save \(path).") }
      } else if a["discard"].bool == true {
        _ = await OpenFiles.shared.perform(path: path, { $0.discardAction?() })
      } else {
        throw AutomationError("unsaved_changes", "\(path) has unsaved changes: pass save or discard.")
      }
    }
    IDE.space.update { layout in
      if let id = IDE.panel(showing: path, in: layout) { layout.close(panel: id) }
    }
    return await inspect()
  }

  /// An absolute path, or one relative to the open folder, from `path`; for a tab, it must be open
  /// (the active one when asked and `path` is absent).
  @MainActor static func filePath(_ a: AutomationValue, mustBeOpen: Bool, defaultingToActive: Bool = false) throws -> String {
    var raw = a["path"].string
    if raw == nil, defaultingToActive {
      let active = WorkspaceModel.shared.activeFile
      guard !active.isEmpty else { throw AutomationError("file_not_open", "No file is open.") }
      raw = active
    }
    guard let raw, !raw.isEmpty else { throw invalid("path is required.") }
    let root = WorkspaceModel.shared.rootPath
    let absolute = raw.hasPrefix("/") ? raw : (root.isEmpty ? "" : root + "/" + raw)
    guard !absolute.isEmpty else { throw invalid("A relative path needs an open folder; pass an absolute one.") }
    let path = URL(fileURLWithPath: absolute).standardizedFileURL.path
    if mustBeOpen {
      let layout = IDE.space.layout
      guard IDE.panel(showing: path, in: layout) != nil else { throw AutomationError("file_not_open", "\(path) is not open in a tab.") }
    }
    return path
  }

  // MARK: - State

  /// The folder, the tabs (in the layout's order) and the active one. Unsaved text and the
  /// carets are not kept; the dock layout is the library's.
  @MainActor static func saveState(_ a: AutomationValue) async throws -> AutomationValue {
    guard let folder = a["directory"].string, folder.hasPrefix("/") else {
      throw invalid("state.save needs an absolute directory.")
    }
    let state = await inspect()
    return ["folder": state["folder"], "files": .array((state["tabs"].array ?? []).map { $0["path"] }),
            "activeFile": state["activeFile"]]
  }

  @MainActor static func restoreState(_ a: AutomationValue) async throws -> AutomationValue {
    // A state with no folder closes the one open since.
    if a["folder"].string?.isEmpty == true { IDE.closeFolder() }
    if let folder = a["folder"].string, !folder.isEmpty {
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue,
         WorkspaceModel.shared.rootPath != folder {
        IDE.openFolder(folder)
      }
    }
    for case let path? in (a["files"].array ?? []).map(\.string) where FileManager.default.fileExists(atPath: path) {
      IDE.openFile(path)
    }
    if let active = a["activeFile"].string { IDE.selectFile(active) }
    return await inspect()
  }
}
