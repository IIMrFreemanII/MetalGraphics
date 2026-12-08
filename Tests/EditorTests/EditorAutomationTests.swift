@testable import Editor
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import MetalGraphicsAutomation
import XCTest

/// The editor's automation commands, called as the host calls them, over the headless app.
final class EditorAutomationTests: EditorAppTestCase {
  override func setUp() {
    super.setUp()
    // As the headless host does after a command: the windows take in the change first.
    AutomationHost.settleForTesting = { [unowned self] in _ = self.app.settle(maxFrames: 120) }
  }

  override func tearDown() {
    AutomationHost.settleForTesting = nil
    super.tearDown()
  }

  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(EditorAutomation.commands[name], name)
    let result = try await command(arguments)
    self.app.step()
    return result
  }

  private func code(_ name: String, _ arguments: AutomationValue) async -> String? {
    do { _ = try await self.run(name, arguments) } catch { return (error as? AutomationError)?.code }
    return nil
  }

  func testEveryCommandIsRegistered() {
    let names = Set(EditorAutomation.commands.keys)
    for name in ["editor.inspect", "editor.openFolder", "editor.openFile", "editor.selectTab", "editor.save",
                 "editor.saveAll", "editor.closeTab", "editor.build", "editor.run", "editor.test", "editor.stop",
                 "state.save", "state.restore"] {
      XCTAssertTrue(names.contains(name), name)
    }
  }

  func testOpenFolderAndFilesAndTabs() async throws {
    var state = try await self.run("editor.inspect")
    XCTAssertEqual(state["folder"], "")
    XCTAssertEqual(state["tabs"].array?.count, 0)

    state = try await self.run("editor.openFolder", ["path": .string(self.root.path)])
    XCTAssertEqual(state["folder"], .string(self.root.path))
    state = try await self.run("editor.inspect")
    XCTAssertEqual(state["scanned"], true)

    state = try await self.run("editor.openFile", ["path": "Sources/App/Greeter.swift", "line": 2, "column": 3])
    XCTAssertEqual(state["tabs"].array?.count, 1)
    XCTAssertEqual(state["activeFile"], .string(self.path("Sources/App/Greeter.swift")))
    XCTAssertEqual(state["cursor"]["line"], 2)
    XCTAssertEqual(state["cursor"]["column"], 3)

    state = try await self.run("editor.openFile", ["path": .string(self.path("Sources/App/main.swift"))])
    XCTAssertEqual(state["activeFile"], .string(self.path("Sources/App/main.swift")))
    state = try await self.run("editor.selectTab", ["path": "Sources/App/Greeter.swift"])
    XCTAssertEqual(state["activeFile"], .string(self.path("Sources/App/Greeter.swift")))
    XCTAssertEqual(state["tabs"].array?.filter { $0["selected"] == true }.count, 1)

    let missingFile = await self.code("editor.openFile", ["path": "Nope.swift"])
    XCTAssertEqual(missingFile, "file_not_found")
    let missingFolder = await self.code("editor.openFolder", ["path": "/nonexistent-folder"])
    XCTAssertEqual(missingFolder, "folder_not_found")
    let relative = await self.code("editor.openFolder", ["path": "relative"])
    XCTAssertEqual(relative, "invalid_argument")
    let notOpen = await self.code("editor.selectTab", ["path": "README.md"])
    XCTAssertEqual(notOpen, "file_not_open")
  }

  func testSaveAndCloseTab() async throws {
    _ = try await self.run("editor.openFolder", ["path": .string(self.root.path)])
    _ = try await self.run("editor.openFile", ["path": "Sources/App/Greeter.swift"])
    self.window.type("// edited\n")
    var state = try await self.run("editor.inspect")
    XCTAssertEqual(state["dirty"], true)
    XCTAssertEqual(state["tabs"].array?.first?["dirty"], true)

    let unsaved = await self.code("editor.closeTab", ["path": "Sources/App/Greeter.swift"])
    XCTAssertEqual(unsaved, "unsaved_changes")

    state = try await self.run("editor.save")
    XCTAssertEqual(state["dirty"], false)
    XCTAssertTrue(self.contents("Sources/App/Greeter.swift").hasPrefix("// edited\n"))

    self.window.type("// again\n")
    _ = try await self.run("editor.saveAll")
    XCTAssertTrue(self.contents("Sources/App/Greeter.swift").hasPrefix("// edited\n// again\n"), "editor.saveAll wrote the file")

    self.window.type("// dropped\n")
    state = try await self.run("editor.closeTab", ["discard": true])
    XCTAssertEqual(state["tabs"].array?.count, 0)
    XCTAssertFalse(self.contents("Sources/App/Greeter.swift").contains("dropped"))

    _ = try await self.run("editor.openFile", ["path": "README.md"])
    self.window.type("x")
    state = try await self.run("editor.closeTab", ["save": true])
    XCTAssertEqual(state["tabs"].array?.count, 0)
    XCTAssertTrue(self.contents("README.md").hasPrefix("x"))
    let none = await self.code("editor.save", .null)
    XCTAssertEqual(none, "file_not_open")
  }

  func testBuildCommandsStartTheBuild() async throws {
    _ = try await self.run("editor.openFolder", ["path": .string(self.root.path)])
    _ = try await self.run("editor.build")
    XCTAssertEqual(self.builds.started.count, 1)
    _ = try await self.run("editor.test")
    XCTAssertEqual(self.builds.started.count, 2)
    _ = try await self.run("editor.stop")
  }

  func testStateRoundTrip() async throws {
    _ = try await self.run("editor.openFolder", ["path": .string(self.root.path)])
    _ = try await self.run("editor.openFile", ["path": "Sources/App/Greeter.swift"])
    _ = try await self.run("editor.openFile", ["path": "Sources/App/main.swift"])
    _ = try await self.run("editor.selectTab", ["path": "Sources/App/Greeter.swift"])
    let saved = try await self.run("state.save", ["directory": "/tmp"])
    XCTAssertEqual(saved["files"].array?.count, 2)
    XCTAssertEqual(saved["activeFile"], .string(self.path("Sources/App/Greeter.swift")))
    let relative = await self.code("state.save", ["directory": "tmp"])
    XCTAssertEqual(relative, "invalid_argument")

    _ = try await self.run("editor.closeTab", ["path": "Sources/App/Greeter.swift"])
    _ = try await self.run("editor.closeTab", ["path": "Sources/App/main.swift"])
    var state = try await self.run("editor.inspect")
    XCTAssertEqual(state["tabs"].array?.count, 0)

    state = try await self.run("state.restore", saved)
    XCTAssertEqual(state["folder"], .string(self.root.path))
    XCTAssertEqual(state["tabs"].array?.count, 2)
    XCTAssertEqual(state["activeFile"], .string(self.path("Sources/App/Greeter.swift")))
  }
}
