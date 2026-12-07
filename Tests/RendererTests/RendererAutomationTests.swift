import Foundation
import Metal
import MetalGraphicsLib
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import Renderer
import XCTest

final class RendererAutomationTests: XCTestCase {
  func testPatchRollsBackEarlierOperationsAndPreservesRedoOnFailure() throws {
    let document = SceneDocument()
    document.add(.sphere)
    let added = document.snapshot
    document.undo()
    let initial = document.capture
    let id = try XCTUnwrap(initial.state.selection)
    let operations: [AutomationValue] = [
      ["op": "transform", "id": .string(id.uuidString), "position": [2, 3, 4]],
      ["op": "light", "direction": [0, 0, 0]],
      ["op": "shadows", "enabled": false]
    ]
    XCTAssertThrowsError(try document.applyPatch(operations, documentID: initial.documentID, expectedRevision: initial.revision)) {
      XCTAssertEqual(($0 as? AutomationError)?.code, "invalid_arguments")
    }
    XCTAssertEqual(document.snapshot, initial.state)
    XCTAssertEqual(document.capture.revision, initial.revision)
    document.undo()
    XCTAssertEqual(document.snapshot, initial.state)
    document.redo()
    XCTAssertEqual(document.snapshot, added)
  }

  func testMixedPatchCommitsAsOneUndoAndRejectsStaleCaptures() throws {
    let document = SceneDocument()
    let initial = document.capture
    let id = try XCTUnwrap(initial.state.scene.objects.first?.id)
    let other = try XCTUnwrap(initial.state.scene.objects.dropFirst().first?.id)
    let newID = UUID()
    let inspected = try RendererAutomation.perform("select", arguments: [
      "ids": [.string(other.uuidString), .string(id.uuidString), .string(other.uuidString)]
    ], document: document)
    XCTAssertEqual(inspected["selectedIDs"], [.string(other.uuidString), .string(id.uuidString)])
    XCTAssertEqual(inspected["selection"], .string(id.uuidString))
    XCTAssertEqual(inspected["revision"], 0)
    let selected = document.snapshot
    let arguments: AutomationValue = [
      "documentID": .string(initial.documentID.uuidString),
      "expectedRevision": 0,
      "operations": [
        ["op": "add", "id": .string(newID.uuidString), "shape": "sphere"],
        ["op": "transform", "id": .string(newID.uuidString), "name": "Patched sphere"],
        ["op": "delete", "id": .string(id.uuidString)],
        ["op": "light", "direction": [1, 2, 3]],
        ["op": "shadows", "enabled": false]
      ]
    ]
    let result = try RendererAutomation.perform("applyPatch", arguments: arguments, document: document)
    let applied = document.capture
    XCTAssertEqual(result["documentID"], .string(initial.documentID.uuidString))
    XCTAssertEqual(result["revision"], 1)
    XCTAssertEqual(applied.state.selectedIDs, [other])
    XCTAssertEqual(applied.state.scene.objects.first { $0.id == newID }?.name, "Patched sphere")
    XCTAssertEqual(applied.state.scene.lightDirection, [1, 2, 3])
    XCTAssertFalse(applied.state.scene.shadowsEnabled)
    XCTAssertThrowsError(try RendererAutomation.perform("applyPatch", arguments: arguments, document: document)) {
      XCTAssertEqual(($0 as? AutomationError)?.code, "scene_conflict")
    }
    document.undo()
    XCTAssertEqual(document.snapshot, selected)
    XCTAssertEqual(document.capture.revision, 2)
    document.redo()
    XCTAssertEqual(document.snapshot, applied.state)
    XCTAssertEqual(document.capture.revision, 3)
    document.replace(with: initial.state.scene)
    XCTAssertNotEqual(document.capture.documentID, initial.documentID)
    XCTAssertEqual(document.capture.revision, 0)
    XCTAssertThrowsError(try RendererAutomation.perform("applyPatch", arguments: arguments, document: document)) {
      XCTAssertEqual(($0 as? AutomationError)?.code, "scene_conflict")
    }
  }

  func testNoOpPatchPreservesRevisionSelectionAndHistory() throws {
    let document = SceneDocument()
    let initial = document.capture
    let tempID = AutomationValue.string(UUID().uuidString)
    let operations: [AutomationValue] = [
      ["op": "shadows", "enabled": .bool(initial.state.scene.shadowsEnabled)],
      ["op": "add", "shape": "cube", "id": tempID],
      ["op": "delete", "id": tempID]
    ]
    try document.applyPatch(operations, documentID: initial.documentID, expectedRevision: initial.revision)
    document.undo()
    XCTAssertEqual(document.snapshot, initial.state)
    XCTAssertEqual(document.capture.revision, initial.revision)
  }

  func testPatchRequiresExplicitValidIDsAndRejectsUnknownFields() throws {
    let document = SceneDocument()
    let initial = document.capture
    let id = AutomationValue.string(try XCTUnwrap(initial.state.selection).uuidString)
    let operations: [[AutomationValue]] = [
      [],
      Array(repeating: ["op": "shadows", "enabled": false], count: 257),
      [["op": "move", "id": id]],
      [["op": "delete"]],
      [["op": "add", "shape": "sphere", "id": id]],
      [["op": "transform", "id": id, "extra": true]],
      [["op": "transform", "id": id, "position": [.number(.infinity), 0, 0]]]
    ]
    for patch in operations {
      XCTAssertThrowsError(try document.applyPatch(patch, documentID: initial.documentID, expectedRevision: initial.revision))
      XCTAssertEqual(document.snapshot, initial.state)
      XCTAssertEqual(document.capture.revision, initial.revision)
    }
  }

  func testInvalidEditsAreAtomicAndGroupedTransformsUndoTogether() throws {
    let document = SceneDocument()
    let initial = document.snapshot
    XCTAssertThrowsError(try RendererAutomation.perform("transform", arguments: ["position": [2, 3, 4], "scale": [1, 0, 1]], document: document))
    XCTAssertEqual(document.snapshot, initial)
    XCTAssertThrowsError(try RendererAutomation.perform("transform", arguments: ["color": [1.1, 0, 0]], document: document))
    XCTAssertEqual(document.snapshot, initial)
    let group = UUID().uuidString
    for x in 1...3 {
      _ = try RendererAutomation.perform("transform", arguments: ["group": .string(group), "position": [.number(Double(x)), 2, 3]], document: document)
    }
    XCTAssertEqual(document.snapshot.selectedObject?.transform.position, SIMD3(3, 2, 3))
    _ = try RendererAutomation.perform("undo", arguments: [:], document: document)
    XCTAssertEqual(document.snapshot, initial)
    _ = try RendererAutomation.perform("redo", arguments: [:], document: document)
    XCTAssertEqual(document.snapshot.selectedObject?.transform.position, SIMD3(3, 2, 3))
  }

  func testCommandsSavePortableSceneAndRequireExplicitFilePaths() throws {
    let document = SceneDocument(scene: RenderScene())
    let added = try RendererAutomation.perform("add", arguments: ["shape": "sphere", "name": "Automation sphere", "color": [0.2, 0.4, 0.6]], document: document)
    XCTAssertEqual(added["objects"].array?.count, 1)
    _ = try RendererAutomation.perform("light", arguments: ["direction": [1, 2, 3]], document: document)
    _ = try RendererAutomation.perform("shadows", arguments: ["enabled": false], document: document)
    XCTAssertThrowsError(try RendererAutomation.perform("save", arguments: [:], document: document))
    XCTAssertThrowsError(try RendererAutomation.perform("save", arguments: ["path": "scene.json"], document: document))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("renderer-automation-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let saved = document.snapshot.scene
    _ = try RendererAutomation.perform("save", arguments: ["path": .string(url.path)], document: document)
    let data = try Data(contentsOf: url)
    let contents = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(contents["version"] as? Int, 2)
    _ = try RendererAutomation.perform("delete", arguments: [:], document: document)
    _ = try RendererAutomation.perform("open", arguments: ["path": .string(url.path)], document: document)
    XCTAssertEqual(document.snapshot.scene, saved)
    XCTAssertFalse(document.isEdited)
  }

  func testMalformedIdentifiersAndNonfiniteInputsRejectWithoutChanges() throws {
    let document = SceneDocument()
    let initial = document.snapshot
    let invalid: [(String, AutomationValue)] = [
      ("select", ["id": "missing"]), ("transform", ["group": "bad"]),
      ("transform", ["position": [.number(.infinity), 0, 0]]),
      ("transform", ["scale": [.number(Double(Float.leastNonzeroMagnitude)), 1, 1]]),
      ("light", ["direction": [0, 0, 0]]), ("shadows", ["enabled": "true"]),
      ("add", ["shape": "torus"]), ("add", ["shape": "cube", "color": [-1, 0, 0]])
    ]
    for (command, arguments) in invalid {
      XCTAssertThrowsError(try RendererAutomation.perform(command, arguments: arguments, document: document), command)
      XCTAssertEqual(document.snapshot, initial, command)
    }
  }
}

@MainActor final class RendererCameraAutomationTests: XCTestCase {
  func testCamerasStayPerViewportAndUnmountRemovesRegistrations() async throws {
    let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(gpu.supportsFamily(.metal4) && gpu.supportsRaytracingFromRender, "Needs the Metal 4 scene renderer")
    SceneDocument.shared.replace(with: .starter)
    let scene = RetainedScene("Cameras", id: "camera-test") { _ in
      HStack {
        ViewportPanel(automationID: "camera-left")
        ViewportPanel(automationID: "camera-right")
      }
    }
    let app = HeadlessApp(scenes: [scene])
    defer { app.close() }
    app.launch()
    _ = app.settle()
    let cameras = RendererCameras.shared
    let before = try await cameras.perform("inspect", arguments: ["viewportID": "camera-right"])
    let changed = try await cameras.perform("set", arguments: ["viewportID": "camera-left", "distance": 12, "target": [2, 3, 4]])
    XCTAssertEqual(changed["distance"], 12)
    let unchanged = try await cameras.perform("inspect", arguments: ["viewportID": "camera-right"])
    XCTAssertEqual(unchanged, before)
    do {
      _ = try await cameras.perform("orbit", arguments: ["delta": [1, 2]])
      XCTFail("Multiple viewports require an id")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "viewport_required") }
    do {
      _ = try await cameras.perform("set", arguments: ["viewportID": "camera-left", "distance": -1])
      XCTFail("Invalid camera distance must fail")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_arguments") }
    app.close()
    XCTAssertFalse(cameras.ids.contains("camera-left"))
    XCTAssertFalse(cameras.ids.contains("camera-right"))
  }
}

@MainActor final class RendererViewportCommandTests: XCTestCase {
  private func mount(_ id: String) throws -> (HeadlessApp, HeadlessWindow) {
    let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(gpu.supportsFamily(.metal4) && gpu.supportsRaytracingFromRender, "Needs the Metal 4 scene renderer")
    SceneDocument.shared.replace(with: .starter)
    let scene = RetainedScene("Viewport", id: "cmd-\(id)") { _ in ViewportPanel(automationID: id) }
    let app = HeadlessApp(scenes: [scene])
    app.launch()
    _ = app.settle()
    return (app, try XCTUnwrap(app.window("cmd-\(id)")))
  }

  func testStateSaveAndRestoreBringBackTheSceneSelectionAndCamera() async throws {
    let (app, _) = try mount("cmd-state")
    defer { app.close() }
    let document = SceneDocument.shared
    document.add(.sphere)
    let sphere = try XCTUnwrap(document.capture.state.selection)
    _ = try await RendererCameras.shared.perform("set", arguments: ["yaw": 1.25, "pitch": 0.5, "distance": 7])
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("renderer-state-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let saved = try await RendererState.save(["directory": .string(folder.path)])

    document.replace(with: .starter)
    _ = try await RendererCameras.shared.perform("set", arguments: ["yaw": 0, "pitch": 0, "distance": 3])
    let restored = try await RendererState.restore(saved)

    XCTAssertEqual(document.capture.state.scene.objects.count, 4)
    XCTAssertEqual(document.capture.state.selectedIDs, [sphere])
    XCTAssertEqual(restored["cameras"], 1)
    let camera = try await RendererCameras.shared.perform("inspect", arguments: .null)
    XCTAssertEqual(camera["yaw"].number ?? 0, 1.25, accuracy: 1e-5)
    XCTAssertEqual(camera["distance"].number ?? 0, 7, accuracy: 1e-5)
  }

  func testShadingProjectionAndOverlayCommands() async throws {
    let (app, _) = try mount("cmd-a")
    defer { app.close() }
    let cameras = RendererCameras.shared
    let shaded = try await cameras.perform("setShading", arguments: ["shading": "clay"])
    XCTAssertEqual(shaded["shading"], "clay")
    do {
      _ = try await cameras.perform("setShading", arguments: ["shading": "glossy"])
      XCTFail("An unknown shading must fail")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_arguments") }
    let projected = try await cameras.perform("setProjection", arguments: ["projection": "orthographic"])
    XCTAssertEqual(projected["projection"], "orthographic")
    let overlays = try await cameras.perform("setOverlays", arguments: ["grid": false, "hover": false])
    XCTAssertEqual(overlays["grid"], false)
    XCTAssertEqual(overlays["hover"], false)
    XCTAssertEqual(overlays["gizmos"], true)
    do {
      _ = try await cameras.perform("setOverlays", arguments: ["grid": "no"])
      XCTFail("A flag must be a boolean")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_arguments") }
    let inspected = RendererAutomation.inspect(SceneDocument.shared)
    let options = inspected["viewportOptions"]["cmd-a"]
    XCTAssertEqual(options["shading"], "clay")
    XCTAssertEqual(options["projection"], "orthographic")
    XCTAssertEqual(options["grid"], false)
    XCTAssertEqual(options["gizmos"], true)
    XCTAssertEqual(options["hover"], false)
  }

  func testSnapSetsTheAxisViewImmediately() async throws {
    let (app, _) = try mount("cmd-b")
    defer { app.close() }
    let cameras = RendererCameras.shared
    let top = try await cameras.perform("snap", arguments: ["axis": "+y"])
    XCTAssertEqual(try XCTUnwrap(top["pitch"].number), Double.pi / 2, accuracy: 1e-5)
    let side = try await cameras.perform("snap", arguments: ["axis": "-x"])
    XCTAssertEqual(try XCTUnwrap(side["yaw"].number), -Double.pi / 2, accuracy: 1e-5)
    XCTAssertEqual(try XCTUnwrap(side["pitch"].number), 0, accuracy: 1e-5)
    do {
      _ = try await cameras.perform("snap", arguments: ["axis": "up"])
      XCTFail("An unknown axis must fail")
    } catch let error as AutomationError { XCTAssertEqual(error.code, "invalid_arguments") }
  }

  func testCameraSetAcceptsHalfPiAndProjection() async throws {
    let (app, _) = try mount("cmd-c")
    defer { app.close() }
    let cameras = RendererCameras.shared
    let set = try await cameras.perform("set", arguments: ["pitch": .number(Double.pi / 2), "projection": "orthographic"])
    XCTAssertEqual(try XCTUnwrap(set["pitch"].number), Double.pi / 2, accuracy: 1e-5)
    XCTAssertEqual(set["projection"], "orthographic")
    do {
      _ = try await cameras.perform("set", arguments: ["pitch": 1.6])
      XCTFail("Pitch past ±π/2 must fail")
    } catch let error as AutomationError { XCTAssertTrue(error.message.contains("±π/2")) }
    let inspected = try await cameras.perform("inspect", arguments: .null)
    XCTAssertEqual(inspected["projection"], "orthographic")
  }

  func testRenameObjectCommandAndRenderShading() throws {
    let document = SceneDocument()
    let cube = try XCTUnwrap(document.snapshot.scene.objects.first)
    _ = try RendererAutomation.perform("renameObject", arguments: ["id": .string(cube.id.uuidString), "name": "Hero"], document: document)
    XCTAssertEqual(document.snapshot.scene.objects.first?.name, "Hero")
    XCTAssertThrowsError(try RendererAutomation.perform("renameObject", arguments: ["id": .string(cube.id.uuidString), "name": " "], document: document))
    XCTAssertThrowsError(try RendererAutomation.perform("renameObject", arguments: ["id": .string(UUID().uuidString), "name": "X"], document: document))
    XCTAssertEqual(AgentScenePreview.shading(from: ["shading": "clay"]), .clay)
    XCTAssertEqual(AgentScenePreview.shading(from: .null), .lit)
    XCTAssertEqual(AgentScenePreview.camera(from: ["projection": "orthographic"]).projection, .orthographic)
  }
}
