import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering
@testable import Renderer
import XCTest

final class SceneDocumentTests: XCTestCase {
  func testMultiSelectionDuplicateAndDeleteRestoreOrderedSelection() throws {
    let document = SceneDocument()
    let initial = document.capture
    let first = try XCTUnwrap(initial.state.scene.objects.first?.id)
    let second = try XCTUnwrap(initial.state.scene.objects.dropFirst().first?.id)
    document.select(second, extending: true)
    document.select(nil, extending: true)
    XCTAssertEqual(document.snapshot.selectedIDs, [first, second])
    XCTAssertEqual(document.snapshot.selection, second)
    document.select(first, extending: true)
    XCTAssertEqual(document.snapshot.selectedIDs, [second])
    try document.select(ids: [second, first, second])
    XCTAssertEqual(document.snapshot.selectedIDs, [second, first])
    XCTAssertThrowsError(try document.select(ids: [second, UUID()]))
    XCTAssertEqual(document.snapshot.selectedIDs, [second, first])
    XCTAssertEqual(document.capture.revision, initial.revision)

    let selected = document.snapshot
    document.duplicate()
    let duplicated = document.snapshot
    XCTAssertEqual(duplicated.scene.objects.count, selected.scene.objects.count + 2)
    XCTAssertEqual(duplicated.selectedIDs, Array(duplicated.scene.objects.suffix(2).map(\.id)))
    document.undo()
    XCTAssertEqual(document.snapshot, selected)
    document.redo()
    XCTAssertEqual(document.snapshot, duplicated)

    document.delete()
    XCTAssertEqual(document.snapshot.scene, selected.scene)
    XCTAssertEqual(document.snapshot.selectedIDs.count, 1)
    document.undo()
    XCTAssertEqual(document.snapshot, duplicated)
  }

  func testGroupedEditAndSelectionHistory() throws {
    let document = SceneDocument()
    let start = document.snapshot
    let object = try XCTUnwrap(start.selection)
    let drag = UUID()
    for x in 0..<12 {
      document.editObject(object, group: drag) { $0.transform.position.x = Float(x) }
    }
    XCTAssertTrue(document.isEdited)
    let moved = document.snapshot
    document.undo()
    XCTAssertEqual(document.snapshot, start)
    XCTAssertFalse(document.isEdited)
    document.redo()
    XCTAssertEqual(document.snapshot, moved)

    document.duplicate()
    let copy = try XCTUnwrap(document.snapshot.selectedObject)
    XCTAssertNotEqual(copy.id, object)
    document.editObject(copy.id) { $0.name = "Copper" }
    document.delete()
    XCTAssertNotEqual(document.snapshot.selection, copy.id)
    document.undo()
    XCTAssertEqual(document.snapshot.selectedObject?.name, "Copper")
    XCTAssertEqual(document.snapshot.selection, copy.id)
  }

  func testSaveReopenAndFailedOpenLeaveHistoryConsistent() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let document = SceneDocument()
    document.add(.sphere)
    let added = try XCTUnwrap(document.snapshot.selection)
    document.editObject(added) { $0.name = "New sphere" }
    document.edit {
      $0.scene.lightDirection = [0.7, 0.4, 0.9]
      $0.scene.shadowsEnabled = false
    }
    let saved = document.snapshot
    try document.save(to: url)
    XCTAssertFalse(document.isEdited)
    XCTAssertEqual(document.url, url)
    document.delete()
    XCTAssertTrue(document.isEdited)
    XCTAssertThrowsError(try document.open(url.appendingPathExtension("missing")))
    XCTAssertTrue(document.isEdited)
    document.undo()
    XCTAssertFalse(document.isEdited)
    XCTAssertEqual(document.snapshot, saved)
    document.replace(with: RenderScene())
    try document.open(url)
    XCTAssertEqual(document.snapshot.scene, saved.scene)
    document.undo()
    XCTAssertEqual(document.snapshot.scene, saved.scene)
  }

  func testConcurrentPanelWritesRetainEveryObject() {
    let document = SceneDocument(scene: RenderScene())
    DispatchQueue.concurrentPerform(iterations: 30) { _ in document.add(.cube) }
    let snapshot = document.snapshot
    XCTAssertEqual(Set(snapshot.scene.objects.map(\.id)).count, 30)
    XCTAssertEqual(Set(snapshot.scene.objects.map(\.name)).count, 30)
    XCTAssertNotNil(snapshot.selectedObject)
  }
}
