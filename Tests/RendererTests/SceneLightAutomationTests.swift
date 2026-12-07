import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering
@testable import Renderer
import XCTest

final class SceneLightAutomationTests: XCTestCase {
  func testObjectMaterialFieldsAreValidated() throws {
    var object = SceneObject(shape: .cube)
    try RendererAutomation.update(&object, arguments: [
      "baseColor": [0.1, 0.2, 0.3], "roughness": 0.25, "metallic": 1, "emission": [1, 0, 0.5], "emissionStrength": 7,
    ])
    XCTAssertEqual(object.color, [0.1, 0.2, 0.3])
    XCTAssertEqual(object.material.roughness, 0.25)
    XCTAssertEqual(object.material.metallic, 1)
    XCTAssertEqual(object.material.emission, [1, 0, 0.5])
    XCTAssertEqual(object.material.emissionStrength, 7)
    for bad: AutomationValue in [["roughness": 2], ["metallic": -0.1], ["emissionStrength": 101], ["emission": [0, 2, 0]],
                                 ["baseColor": [0, 0, 1.5]], ["roughness": "x"]] {
      var copy = object
      XCTAssertThrowsError(try RendererAutomation.update(&copy, arguments: bad)) {
        XCTAssertEqual(($0 as? AutomationError)?.code, "invalid_arguments")
      }
    }
    let value = RendererAutomation.objectValue(object)
    XCTAssertEqual(value["material"]["roughness"], 0.25)
    XCTAssertEqual(value["color"], value["material"]["baseColor"])
  }

  func testMakeAndUpdateLight() throws {
    XCTAssertThrowsError(try RendererAutomation.makeLight(arguments: ["name": "x"]))
    XCTAssertThrowsError(try RendererAutomation.makeLight(arguments: ["kind": "area"]))
    var light = try RendererAutomation.makeLight(arguments: [
      "kind": "spot", "name": "Key", "position": [1, 2, 3], "direction": [0, -1, 0], "intensity": 50,
      "range": 12, "spotAngle": 40, "castsShadows": false, "color": [1, 0.5, 0.25],
    ])
    XCTAssertEqual(light.kind, .spot)
    XCTAssertEqual(light.name, "Key")
    XCTAssertEqual(light.position, [1, 2, 3])
    XCTAssertEqual(light.spotAngle, 40)
    XCTAssertFalse(light.castsShadows)
    try RendererAutomation.updateLight(&light, arguments: ["kind": "point", "intensity": 5])
    XCTAssertEqual(light.kind, .point)
    XCTAssertEqual(light.intensity, 5)
    for bad: AutomationValue in [["intensity": 20000], ["range": 0], ["spotAngle": 90], ["direction": [0, 0, 0]],
                                 ["color": [2, 0, 0]], ["castsShadows": "yes"], ["name": ""], ["kind": "x"]] {
      var copy = light
      XCTAssertThrowsError(try RendererAutomation.updateLight(&copy, arguments: bad), "\(bad)")
    }
    let value = RendererAutomation.lightValue(light)
    XCTAssertEqual(value["kind"], "point")
    XCTAssertEqual(value["intensity"], 5)
  }

  func testLightCommandsAndInspect() throws {
    let document = SceneDocument()
    let added = try RendererAutomation.perform("addLight", arguments: ["kind": "point", "position": [0, 2, 0]], document: document)
    let lights = try XCTUnwrap(added["lights"].array)
    XCTAssertEqual(lights.count, 2)
    XCTAssertNotNil(added["lightDirection"].array)
    let id = try XCTUnwrap(lights[1]["id"].string)
    let updated = try RendererAutomation.perform("updateLight", arguments: ["id": .string(id), "intensity": 99], document: document)
    XCTAssertEqual(updated["lights"].array?[1]["intensity"], 99)
    XCTAssertThrowsError(try RendererAutomation.perform("updateLight", arguments: ["id": .string(UUID().uuidString)], document: document)) {
      XCTAssertEqual(($0 as? AutomationError)?.code, "light_not_found")
    }
    XCTAssertThrowsError(try RendererAutomation.perform("updateLight", arguments: ["id": .string(id), "intensity": -1], document: document))
    XCTAssertEqual(document.snapshot.scene.lights[1].intensity, 99)
    let removed = try RendererAutomation.perform("removeLight", arguments: ["id": .string(id)], document: document)
    XCTAssertEqual(removed["lights"].array?.count, 1)
    XCTAssertThrowsError(try RendererAutomation.perform("removeLight", arguments: ["id": .string(id)], document: document))
  }

  func testPatchLightOpsAndMaterialFields() throws {
    let document = SceneDocument()
    let initial = document.capture
    let object = try XCTUnwrap(initial.state.selection)
    let lightID = UUID()
    let patch: [AutomationValue] = [
      ["op": "transform", "id": .string(object.uuidString), "roughness": 0.1, "metallic": 0.9, "emission": [1, 1, 0],
       "emissionStrength": 4],
      ["op": "add", "shape": "sphere", "metallic": 1, "baseColor": [1, 0, 0]],
      ["op": "addLight", "id": .string(lightID.uuidString), "kind": "spot", "position": [0, 5, 0], "spotAngle": 20],
      ["op": "updateLight", "id": .string(lightID.uuidString), "intensity": 77],
    ]
    let result = try document.applyPatch(patch, documentID: initial.documentID, expectedRevision: initial.revision)
    let scene = result.state.scene
    XCTAssertEqual(scene.objects[0].material.roughness, 0.1)
    XCTAssertEqual(scene.objects[0].material.emissionStrength, 4)
    XCTAssertEqual(scene.objects.last?.material.metallic, 1)
    XCTAssertEqual(scene.lights.last?.id, lightID)
    XCTAssertEqual(scene.lights.last?.intensity, 77)
    XCTAssertEqual(scene.lights.last?.direction, [0, -1, 0])

    let next = document.capture
    _ = try document.applyPatch([["op": "removeLight", "id": .string(lightID.uuidString)]],
                                documentID: next.documentID, expectedRevision: next.revision)
    XCTAssertEqual(document.snapshot.scene.lights.count, 1)

    // The ninth light is refused and the patch rolls back.
    let full = document.capture
    let nine: [AutomationValue] = (0..<8).map { _ in ["op": "addLight", "kind": "point"] }
    XCTAssertThrowsError(try document.applyPatch(nine, documentID: full.documentID, expectedRevision: full.revision)) {
      let error = $0 as? AutomationError
      XCTAssertEqual(error?.code, "invalid_arguments")
      XCTAssertTrue(error?.message.contains("at most 8 lights") ?? false)
    }
    XCTAssertEqual(document.snapshot.scene.lights.count, 1)
    XCTAssertThrowsError(try document.applyPatch([["op": "bogus"]], documentID: full.documentID, expectedRevision: full.revision)) {
      XCTAssertTrue(($0 as? AutomationError)?.message.contains("addLight") ?? false)
    }
    XCTAssertThrowsError(try document.applyPatch([["op": "addLight", "kind": "point", "bogus": 1]],
                                                 documentID: full.documentID, expectedRevision: full.revision))
  }

  func testDocumentLightEditsUndoAndLimit() {
    let document = SceneDocument()
    let start = document.snapshot
    document.addLight(.point)
    document.addLight(.point)
    document.addLight(.spot)
    let names = document.snapshot.scene.lights.map(\.name)
    XCTAssertEqual(names, ["Sun", "Point Light", "Point Light 2", "Spot Light"])
    XCTAssertEqual(document.snapshot.scene.lights[3].direction, [0, -1, 0])
    let id = document.snapshot.scene.lights[1].id
    let drag = UUID()
    for value in 1...10 { document.editLight(id, group: drag) { $0.intensity = Float(value) } }
    XCTAssertEqual(document.snapshot.scene.lights[1].intensity, 10)
    document.undo()
    XCTAssertEqual(document.snapshot.scene.lights[1].intensity, 20)
    document.removeLight(id)
    XCTAssertEqual(document.snapshot.scene.lights.count, 3)
    document.undo()
    XCTAssertEqual(document.snapshot.scene.lights.count, 4)
    for _ in 0..<10 { document.addLight(.directional) }
    XCTAssertEqual(document.snapshot.scene.lights.count, RenderScene.maxLights)
    XCTAssertNotEqual(document.snapshot, start)
  }
}
