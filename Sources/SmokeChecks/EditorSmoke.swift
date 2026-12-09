import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The Editor's welcome screen, menu bar, and a folder's files and tabs by command.
public enum EditorSmoke {
  public static let suite = SmokeSuite("Editor", width: 1360, height: 810, scenarios: SmokePaths.scenarios("Editor")) { _ in
    Scenario("welcome shows Open Folder…") { Expect(.shown("Open Folder…")) }

    Check("menu bar has its commands") { s in
      let paths = Set((try await s.native("menus")["items"].array ?? []).map { item in
        (item["path"].array ?? []).compactMap(\.string).joined(separator: " > ")
      })
      try expect(paths.contains("File > Open Folder…"), "no File > Open Folder… menu item")
    }

    Scenario("capture") { Capture("welcome") }

    folderAndTabs
    closeFolder
  }

  static var closeFolder: SmokeCheck {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-close-" + UUID().uuidString, isDirectory: true)
    return Scenario("Close Folder by its key and by command") {
      Custom("a folder with a file") { _ in
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "hello\n".write(to: folder.appendingPathComponent("Notes.md"), atomically: true, encoding: .utf8)
      }
      Run.editor.openFolder(path: .string(folder.path))
      Run.editor.openFile(path: "Notes.md").expect { $0.tabs.count == 1 }
      Press("⌃⌘W").ran("File › Close Folder")
      Run.editor.inspect().expect {
        $0.folder == ""
        $0.tabs.count == 0
      }
      Expect(.shown("No Folder"))
      Expect(.shown("Open Folder…"))
      Run.editor.openFolder(path: .string(folder.path))
      Run.editor.closeFolder().expect { $0.folder == "" }
    }
  }

  static var folderAndTabs: SmokeCheck {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-editor-" + UUID().uuidString, isDirectory: true)
    return Scenario("folder, files and tabs by command") {
      Custom("a folder with two files") { _ in
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "hello\n".write(to: folder.appendingPathComponent("Notes.md"), atomically: true, encoding: .utf8)
        try "print(1)\n".write(to: folder.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
      }
      // /var and /private/var are one folder: compare by its unique name.
      Run.editor.openFolder(path: .string(folder.path)).expect { $0.folder.contains(.string(folder.lastPathComponent)) }
      Run.editor.openFile(path: "Notes.md")
      Run.editor.openFile(path: "main.swift", line: 1, column: 3).expect {
        $0.tabs.count == 2
        $0.activeFile.contains("main.swift")
      }
      Run.editor.selectTab(path: "Notes.md").expect { $0.activeFile.contains("Notes.md") }
      Run.editor.save()
      Run.editor.saveAll()
      Run.editor.inspect().expect { $0.dirty == false }
      Run.editor.closeTab(path: "Notes.md").expect { $0.tabs.count == 1 }
    }
  }
}
