import Foundation
import MetalGraphicsRendering
import XCTest
import simd

final class SceneMaterialLightTests: XCTestCase {
  private func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
  }

  func testVersion1FileMigratesToMaterialAndSunLight() throws {
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let id = UUID()
    let json = """
    {"version":1,"shadowsEnabled":false,"lightDirection":[1,2,3],"objects":[
      {"id":"\(id.uuidString)","name":"Old","shape":"cube",
       "transform":{"position":[1,2,3],"rotation":[0,0,0],"scale":[1,1,1]},"color":[0.25,0.5,0.75]}]}
    """
    try Data(json.utf8).write(to: file)
    let scene = try RenderScene.load(from: file)
    XCTAssertEqual(scene.objects.count, 1)
    XCTAssertEqual(scene.objects[0].color, [0.25, 0.5, 0.75])
    XCTAssertEqual(scene.objects[0].material, SceneMaterial(baseColor: [0.25, 0.5, 0.75]))
    XCTAssertEqual(scene.lights.count, 1)
    XCTAssertEqual(scene.lights[0].kind, .directional)
    XCTAssertEqual(scene.lights[0].name, "Sun")
    XCTAssertEqual(scene.lights[0].direction, [1, 2, 3])
    XCTAssertEqual(scene.lightDirection, [1, 2, 3])
    XCTAssertFalse(scene.shadowsEnabled)

    // Saving upgrades the file to version 2.
    try scene.save(to: file)
    let written = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    XCTAssertEqual(written["version"] as? Int, 2)
    XCTAssertNil(written["lightDirection"])
    XCTAssertEqual(try RenderScene.load(from: file), scene)
  }

  func testVersion2RoundTripWithMaterialsAndThreeLights() throws {
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter
    scene.objects[0].material = SceneMaterial(baseColor: [0.9, 0.8, 0.1], roughness: 0.2, metallic: 1,
                                              emission: [1, 0.5, 0], emissionStrength: 12)
    scene.lights.append(SceneLight(kind: .point, name: "Lamp", position: [1, 2, 3], intensity: 40, range: 7))
    scene.lights.append(SceneLight(kind: .spot, direction: [0, -1, 0], position: [0, 4, 0], spotAngle: 45, castsShadows: false))
    XCTAssertEqual(scene.lights.count, 3)
    try scene.save(to: file)
    let loaded = try RenderScene.load(from: file)
    XCTAssertEqual(loaded, scene)
    XCTAssertEqual(loaded.lights.map(\.kind), [.directional, .point, .spot])
    XCTAssertEqual(loaded.objects[0].material.emissionStrength, 12)
  }

  func testStarterKeepsOneSunAndCompatibilityDirection() {
    let starter = RenderScene.starter
    XCTAssertEqual(starter.lights.count, 1)
    XCTAssertEqual(starter.lights[0].kind, .directional)
    XCTAssertEqual(starter.lights[0].intensity, 1)
    XCTAssertEqual(starter.lightDirection, [-0.8, 1.2, 0.7])
    var scene = RenderScene(objects: [], lights: [SceneLight(kind: .point)])
    XCTAssertEqual(scene.lightDirection, [-0.8, 1.2, 0.7])
    scene.lightDirection = [0, 1, 0]
    XCTAssertEqual(scene.lights.count, 2)
    XCTAssertEqual(scene.lights[1].name, "Sun")
    XCTAssertEqual(scene.lights[1].direction, [0, 1, 0])
  }

  func testValidationRejectsBadMaterialsAndLights() throws {
    let file = temporaryFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var rough = RenderScene.starter
    rough.objects[0].material.roughness = 2
    XCTAssertThrowsError(try rough.save(to: file))

    var many = RenderScene.starter
    many.lights = (0...RenderScene.maxLights).map { _ in SceneLight(kind: .point) }
    XCTAssertThrowsError(try many.save(to: file)) { XCTAssertTrue($0.localizedDescription.contains("256")) }

    var spot = RenderScene.starter
    spot.lights.append(SceneLight(kind: .spot, direction: .zero))
    XCTAssertThrowsError(try spot.save(to: file))

    var duplicate = RenderScene.starter
    duplicate.lights.append(duplicate.lights[0])
    XCTAssertThrowsError(try duplicate.save(to: file))

    var angle = RenderScene.starter
    angle.lights.append(SceneLight(kind: .spot, direction: [0, -1, 0], spotAngle: 90))
    XCTAssertThrowsError(try angle.save(to: file))

    var emission = RenderScene.starter
    emission.objects[0].material.emissionStrength = .nan
    XCTAssertThrowsError(try emission.save(to: file))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }
}
