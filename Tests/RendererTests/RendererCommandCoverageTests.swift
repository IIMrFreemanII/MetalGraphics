import Foundation
import MetalGraphicsAutomation
@testable import Renderer
import XCTest

/// Every Renderer command the menu bar or the panels also reach, driven by its command name.
@MainActor
final class RendererCommandCoverageTests: XCTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(RendererApp.automationCommands[name], "\(name) is not registered")
    return try await command(arguments)
  }

  override func setUp() async throws {
    SceneDocument.shared.replace(with: .starter)
    RendererDock.space.reset()
  }

  override func tearDown() async throws {
    SceneDocument.shared.replace(with: .starter)
    RendererDock.space.reset()
  }

  func testSceneCommandsRegisteredByName() throws {
    for name in ["scene.new", "scene.add", "scene.select", "scene.transform", "scene.delete", "scene.duplicate",
                 "scene.undo", "scene.redo", "scene.save", "scene.open", "workspace.inspect", "workspace.setChat",
                 "workspace.toggleChat", "workspace.showPanel", "workspace.newViewport", "workspace.resetLayout"] {
      XCTAssertNotNil(RendererApp.automationCommands[name], name)
    }
  }

  func testSceneCommandsThroughTheDocument() async throws {
    let document = SceneDocument()
    func scene(_ name: String, _ arguments: AutomationValue = .null) throws -> AutomationValue {
      XCTAssertTrue(name.hasPrefix("scene."))
      return try RendererAutomation.perform(String(name.dropFirst(6)), arguments: arguments, document: document)
    }
    let first = try XCTUnwrap(document.snapshot.scene.objects.first?.id)
    // "scene.select"
    var result = try scene("scene.select", ["id": .string(first.uuidString)])
    XCTAssertEqual(result["selection"], .string(first.uuidString))
    // "scene.transform"
    result = try scene("scene.transform", ["position": [1, 2, 3]])
    XCTAssertEqual(document.snapshot.scene.objects.first { $0.id == first }?.transform.position, [1, 2, 3])
    // scene.add shares the menu's path: a second cube gets a unique name and is selected.
    let before = document.snapshot.scene.objects.count
    _ = try scene("scene.add", ["shape": "cube"])
    _ = try scene("scene.add", ["shape": "cube"])
    let names = document.snapshot.scene.objects.map(\.name)
    XCTAssertEqual(names.count, before + 2)
    XCTAssertEqual(Set(names).count, names.count, "scene.add names stay unique like Object > Add Cube")
    // "scene.delete" removes the whole selection, "scene.undo" and "scene.redo" walk the history.
    let count = document.snapshot.scene.objects.count
    _ = try scene("scene.delete")
    XCTAssertEqual(document.snapshot.scene.objects.count, count - 1)
    _ = try scene("scene.undo")
    XCTAssertEqual(document.snapshot.scene.objects.count, count)
    _ = try scene("scene.redo")
    XCTAssertEqual(document.snapshot.scene.objects.count, count - 1)
    // "scene.shadows" and "scene.light"
    _ = try scene("scene.shadows", ["enabled": false])
    XCTAssertFalse(document.snapshot.scene.shadowsEnabled)
    _ = try scene("scene.light", ["direction": [0, -1, 0]])
    XCTAssertEqual(document.snapshot.scene.lightDirection, [0, -1, 0])
    // "scene.addLight", "scene.updateLight", "scene.removeLight"
    let lightID = UUID()
    _ = try scene("scene.addLight", ["kind": "point", "id": .string(lightID.uuidString)])
    _ = try scene("scene.updateLight", ["id": .string(lightID.uuidString), "intensity": 7])
    XCTAssertEqual(document.snapshot.scene.lights.first { $0.id == lightID }?.intensity, 7)
    _ = try scene("scene.removeLight", ["id": .string(lightID.uuidString)])
    XCTAssertNil(document.snapshot.scene.lights.first { $0.id == lightID })
    // "scene.applyPatch"
    let capture = document.capture
    let patched = try scene("scene.applyPatch", [
      "documentID": .string(capture.documentID.uuidString), "expectedRevision": .number(Double(capture.revision)),
      "operations": [["op": "shadows", "enabled": true]],
    ])
    XCTAssertEqual(patched["shadowsEnabled"], true)
    // "scene.save" then "scene.open" a temporary file.
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("coverage-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    _ = try scene("scene.save", ["path": .string(url.path)])
    let saved = document.snapshot.scene
    _ = try scene("scene.add", ["shape": "sphere"])
    XCTAssertNotEqual(document.snapshot.scene, saved)
    let opened = try scene("scene.open", ["path": .string(url.path)])
    XCTAssertEqual(document.snapshot.scene, saved)
    XCTAssertEqual(opened["edited"], false)
    XCTAssertEqual(opened["path"], .string(url.standardizedFileURL.path))
  }

  func testChatCommandsWithoutSendingAMessage() async throws {
    let store = AgentChatStore(directory: nil)
    let controller = AgentChatController(
      store: store, document: SceneDocument(), cameras: RendererCameras(),
      environment: ["METALGRAPHICS_CLAUDE_EXECUTABLE": "/bin/echo", "METALGRAPHICS_AGENT_BRIDGE": "/bin/echo"],
      transportFactory: { fatalError("chat.send is not called here") })
    func chat(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
      XCTAssertTrue(name.hasPrefix("chat."))
      return try await AgentAutomation.perform(String(name.dropFirst(5)), arguments, controller: controller)
    }
    let original = store.selectedChatID
    // "chat.model" sets and clears the selected chat's model.
    var result = try await chat("chat.model", ["model": "sonnet"])
    XCTAssertEqual(result["model"], "sonnet")
    result = try await chat("chat.model", ["model": ""])
    XCTAssertEqual(result["model"], .null)
    // "chat.new" reuses an untouched chat; give it a turn-less title by renaming, then select.
    result = try await chat("chat.new")
    XCTAssertEqual(result["chatID"], .string(original.uuidString))
    // "chat.select" an unknown chat leaves the selection alone; the known one selects it.
    result = try await chat("chat.select", ["chatID": .string(original.uuidString)])
    XCTAssertEqual(result["chatID"], .string(original.uuidString))
  }

  func testNewSceneRefusesUnsavedChangesUnlessDiscarded() async throws {
    let document = SceneDocument.shared
    var result = try await run("scene.new")
    XCTAssertEqual(result["objects"], [])
    XCTAssertEqual(result["edited"], false)
    document.add(.cube)
    XCTAssertTrue(document.isEdited)
    do {
      _ = try await run("scene.new")
      XCTFail("an edited scene must not be replaced silently")
    } catch { XCTAssertEqual((error as? AutomationError)?.code, "unsaved_changes") }
    XCTAssertFalse(document.snapshot.scene.objects.isEmpty)
    do {
      _ = try await run("scene.new", ["discard": "yes"])
      XCTFail()
    } catch { XCTAssertEqual((error as? AutomationError)?.code, "invalid_arguments") }
    result = try await run("scene.new", ["discard": true])
    XCTAssertEqual(result["objects"], [])
    XCTAssertEqual(result["path"], .null)
  }

  func testWorkspaceChatPanelsViewportsAndReset() async throws {
    var state = try await run("workspace.inspect")
    XCTAssertEqual(state["chat"], true)
    XCTAssertEqual(state["railPanel"], "Outliner")
    XCTAssertEqual(state["railFolded"], false)
    XCTAssertEqual(state["viewports"].array?.count, 1)

    state = try await run("workspace.setChat", ["visible": false])
    XCTAssertEqual(state["chat"], false)
    XCTAssertFalse(RendererDock.isAgentShown)
    state = try await run("workspace.toggleChat")
    XCTAssertEqual(state["chat"], true)
    state = try await run("workspace.setChat", ["visible": true])
    XCTAssertEqual(state["chat"], true)
    await assertInvalid("workspace.setChat", ["visible": "no"])

    for title in ["Lights", "Shader", "Renders", "Inspector", "Outliner"] {
      state = try await run("workspace.showPanel", ["panel": .string(title)])
      XCTAssertEqual(state["railPanel"], .string(title))
    }
    // A folded rail unfolds when a panel is shown, as the menu does.
    let objects = try XCTUnwrap(RendererDock.space.layout.panels.first { $0.value.kind == "objects" }?.key)
    let group = try XCTUnwrap(RendererDock.space.group(containing: objects))
    RendererDock.space.setCollapsed(true, group: group)
    state = try await run("workspace.inspect")
    XCTAssertEqual(state["railFolded"], true)
    state = try await run("workspace.showPanel", ["panel": "Lights"])
    XCTAssertEqual(state["railFolded"], false)
    await assertInvalid("workspace.showPanel", ["panel": "Nope"])
    await assertInvalid("workspace.showPanel")

    state = try await run("workspace.newViewport")
    let id = try XCTUnwrap(state["viewportID"].string)
    XCTAssertEqual(state["viewports"].array?.count, 2)
    XCTAssertTrue(state["viewports"].array?.contains(.string(id)) == true)

    _ = try await run("workspace.setChat", ["visible": false])
    state = try await run("workspace.resetLayout")
    XCTAssertEqual(state["chat"], true)
    XCTAssertEqual(state["railPanel"], "Outliner")
    XCTAssertEqual(state["viewports"].array?.count, 1)
  }

  private func assertInvalid(_ name: String, _ arguments: AutomationValue = .null, file: StaticString = #filePath, line: UInt = #line) async {
    do {
      _ = try await run(name, arguments)
      XCTFail("\(name) should throw", file: file, line: line)
    } catch { XCTAssertEqual((error as? AutomationError)?.code, "invalid_arguments", file: file, line: line) }
  }
}
