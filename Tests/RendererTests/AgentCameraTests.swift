import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import Renderer
import XCTest

@MainActor
final class AgentCameraTests: XCTestCase {
  private let viewport = "camera-test"

  private func registry(camera: OrbitCamera = .init()) -> (RendererCameras, UUID) {
    let cameras = RendererCameras()
    let token = UUID()
    cameras.register(id: viewport, token: token, camera: camera) { _, _ in .null }
    return (cameras, token)
  }

  private func apply(_ operations: [AutomationValue], to document: SceneDocument,
                     camera: AutomationValue? = nil, group: UUID? = nil) throws -> SceneDocument.Capture {
    let before = document.capture
    return try document.applyPatch(operations, documentID: before.documentID, expectedRevision: before.revision,
                                   group: group, camera: camera)
  }

  func testMixedPatchIsAtomicForInvalidOperationsAndCameraConflicts() throws {
    let (cameras, _) = registry()
    let document = SceneDocument(cameras: cameras)
    let before = document.capture
    let initial = cameras.contextSnapshot
    let invalid: [[AutomationValue]] = [
      [["op": "shadows", "enabled": false], ["op": "camera", "pitch": 2]],
      [["op": "camera", "distance": 30], ["op": "shadows", "enabled": "false"]],
      [["op": "shadows", "enabled": false], ["op": "camera", "frame": "scene", "target": [0, 0, 0]]],
      [["op": "shadows", "enabled": false], ["op": "camera", "position": [0, 0, 0]]],
      [["op": "shadows", "enabled": false], ["op": "camera"]],
    ]
    for operations in invalid {
      XCTAssertThrowsError(try apply(operations, to: document, camera: initial))
      XCTAssertEqual(document.capture.revision, before.revision)
      XCTAssertEqual(document.snapshot.scene, before.state.scene)
      XCTAssertEqual(cameras.contextSnapshot, initial)
    }
    XCTAssertThrowsError(try apply([["op": "camera", "distance": 4]], to: document))
    cameras.updateContext(id: viewport, camera: OrbitCamera(distance: 14))
    XCTAssertThrowsError(try apply([["op": "camera", "distance": 4], ["op": "shadows", "enabled": false]],
                                   to: document, camera: initial)) {
      XCTAssertEqual(($0 as? AutomationError)?.code, "camera_conflict")
    }
    XCTAssertEqual(document.snapshot.scene, before.state.scene)
    XCTAssertEqual(cameras.contextSnapshot["distance"], 14)
  }

  func testCameraOnlyPatchIsUndoableWithoutMarkingSceneEdited() throws {
    let (cameras, token) = registry()
    let document = SceneDocument(cameras: cameras)
    let before = document.capture
    let initial = cameras.contextSnapshot
    cameras.activate(id: viewport, token: token)
    cameras.updateContext(id: viewport, camera: OrbitCamera(), token: token)
    XCTAssertEqual(cameras.contextSnapshot, initial)

    let result = try apply([["op": "camera", "distance": 4], ["op": "camera", "yaw": 1]],
                           to: document, camera: initial)
    XCTAssertEqual(result.revision, before.revision + 1)
    XCTAssertFalse(result.isEdited)
    XCTAssertEqual(result.camera, cameras.contextSnapshot)
    XCTAssertEqual(result.camera?["cameraRevision"], 1)
    XCTAssertEqual(result.camera?["distance"], 4)
    XCTAssertEqual(result.camera?["yaw"], 1)
    XCTAssertEqual(result.state.scene, before.state.scene)
    let noop = try apply([["op": "camera", "distance": 4]], to: document, camera: result.camera)
    XCTAssertEqual(noop.revision, result.revision)
    XCTAssertEqual(noop.camera, result.camera)
    XCTAssertTrue(document.canUndo(documentID: result.documentID, expectedRevision: result.revision))
    XCTAssertTrue(document.undo(documentID: result.documentID, expectedRevision: result.revision))
    XCTAssertEqual(cameras.camera(id: viewport), OrbitCamera())
    XCTAssertFalse(document.isEdited)
    document.redo()
    XCTAssertEqual(cameras.contextSnapshot["distance"], 4)
    XCTAssertEqual(cameras.contextSnapshot["cameraRevision"], 3)
    XCTAssertFalse(document.isEdited)
  }

  func testGroupedMixedEditsAreOneUndoAndManualCameraMoveBlocksAllRestoration() throws {
    let (cameras, _) = registry()
    let document = SceneDocument(cameras: cameras)
    let original = document.snapshot.scene
    let group = UUID()
    let initial = cameras.contextSnapshot
    let first = try apply([["op": "camera", "distance": 4], ["op": "shadows", "enabled": false]],
                          to: document, camera: initial, group: group)
    let second = try apply([["op": "camera", "pitch": 0.8]], to: document, camera: first.camera, group: group)
    let third = try apply([["op": "light", "direction": [1, 0, 0]]], to: document, group: group)
    let modified = document.snapshot.scene
    XCTAssertTrue(document.undo(documentID: third.documentID, expectedRevision: third.revision))
    XCTAssertEqual(cameras.camera(id: viewport), OrbitCamera())
    XCTAssertEqual(document.snapshot.scene, original)
    document.redo()
    XCTAssertEqual(cameras.contextSnapshot["pitch"], second.camera?["pitch"])
    XCTAssertEqual(document.snapshot.scene, modified)

    let current = document.capture
    cameras.updateContext(id: viewport, camera: OrbitCamera(distance: 99))
    XCTAssertFalse(document.canUndo(documentID: current.documentID, expectedRevision: current.revision))
    XCTAssertFalse(document.undo(documentID: current.documentID, expectedRevision: current.revision))
    XCTAssertEqual(document.snapshot.scene, modified)
    XCTAssertEqual(cameras.contextSnapshot["distance"], 99)
  }

  func testStackedCameraUndoAndRedoRefreshEachExpectedGeneration() throws {
    let (cameras, _) = registry()
    let document = SceneDocument(cameras: cameras)
    try apply([["op": "camera", "distance": 4]], to: document, camera: cameras.contextSnapshot)
    try apply([["op": "shadows", "enabled": false]], to: document)
    try apply([["op": "camera", "distance": 10]], to: document, camera: cameras.contextSnapshot)
    document.undo()
    document.undo()
    document.undo()
    XCTAssertEqual(cameras.camera(id: viewport), OrbitCamera())
    XCTAssertTrue(document.snapshot.scene.shadowsEnabled)

    document.redo()
    document.redo()
    document.redo()
    XCTAssertEqual(cameras.contextSnapshot["distance"], 10)
    XCTAssertFalse(document.snapshot.scene.shadowsEnabled)
  }

  func testReplacingViewportInvalidatesCapturedRegistration() throws {
    let (cameras, token) = registry()
    let initial = cameras.contextSnapshot
    cameras.register(id: viewport, token: token) { _, _ in .null }
    XCTAssertEqual(cameras.contextSnapshot, initial)
    cameras.remove(id: viewport, token: token)
    cameras.register(id: viewport, token: token) { _, _ in .null }
    XCTAssertNotEqual(cameras.contextSnapshot["registrationID"], initial["registrationID"])
    XCTAssertFalse(cameras.isCurrent(initial))
    XCTAssertThrowsError(try cameras.compareAndSet(expected: initial, camera: OrbitCamera(distance: 20))) {
      XCTAssertEqual(($0 as? AutomationError)?.code, "camera_conflict")
    }
  }

  func testFramingUsesCandidateObjectsAndFrozenSelection() throws {
    let (cameras, _) = registry()
    let document = SceneDocument(cameras: cameras)
    let original = document.snapshot.scene
    let cube = original.objects[0].id
    let sphere = original.objects[1].id
    document.select(sphere)
    var frozen = try XCTUnwrap(cameras.contextSnapshot.object)
    frozen["selectedIDs"] = [.string(cube.uuidString)]
    let result = try apply([
      ["op": "camera", "frame": "selection"],
      ["op": "transform", "id": .string(cube.uuidString), "position": [8, 4, 2], "rotation": [30, 45, 60]],
    ], to: document, camera: .object(frozen))
    XCTAssertEqual(result.camera?["target"], [8, 4, 2])
    XCTAssertEqual(result.camera?["yaw"], frozen["yaw"])
    XCTAssertEqual(result.camera?["pitch"], frozen["pitch"])

    let framedScene = try apply([["op": "camera", "frame": "scene"]], to: document, camera: result.camera)
    let targetX = try XCTUnwrap(framedScene.camera?["target"].array?.first?.number)
    XCTAssertGreaterThan(targetX, 1)
    XCTAssertLessThan(targetX, 8)

    let framedSphere = try apply([["op": "camera", "id": .string(sphere.uuidString)]], to: document,
                                 camera: framedScene.camera)
    XCTAssertEqual(framedSphere.camera?["target"], RendererAutomation.value(original.objects[1].transform.position))
  }
}
