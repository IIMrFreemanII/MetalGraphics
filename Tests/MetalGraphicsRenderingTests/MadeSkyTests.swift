import MetalGraphicsEffects
@testable import MetalGraphicsRendering
import XCTest
import simd

final class MadeSkyTests: XCTestCase {
  /// The light from the side that `yaw` and `pitch` name, out of a picture.
  private func light(_ image: SceneImage, yaw: Float, pitch: Float) -> SIMD3<Float> {
    let degree = Float.pi / 180, y = yaw * degree, p = pitch * degree
    let d = SIMD3(sin(y) * cos(p), sin(p), cos(y) * cos(p))
    let column = (atan2(d.z, d.x) / (2 * .pi) + 0.5) * Float(image.width), row = acos(d.y) / .pi * Float(image.height)
    let at = min(Int(row), image.height - 1) * image.width + min(Int(column), image.width - 1)
    return image.pixels.withUnsafeBytes { raw in
      let n = raw.bindMemory(to: Float16.self)
      return SIMD3(Float(n[4 * at]), Float(n[4 * at + 1]), Float(n[4 * at + 2]))
    }
  }
  private func sky(_ boxes: [StudioSky.Box]) throws -> SceneImage {
    try MadeSky.studio(StudioSky(boxes: boxes, top: .zero, level: .zero, ground: .zero)).picture()
  }

  func testABoxGivesItsLightInTheMiddleAndHalfAtItsEdge() throws {
    let image = try sky([.init(yaw: 90, pitch: 0, width: 40, height: 40, soft: 8, intensity: 8)])
    XCTAssertEqual(image.width, 1024)
    XCTAssertEqual(image.height, 512)
    XCTAssertEqual(light(image, yaw: 90, pitch: 0).x, 8, accuracy: 0.01)
    XCTAssertEqual(light(image, yaw: 110, pitch: 0).x, 4, accuracy: 0.4)
    XCTAssertEqual(light(image, yaw: 90, pitch: 20).x, 4, accuracy: 0.4)
    XCTAssertEqual(light(image, yaw: 125, pitch: 0).x, 0)
    XCTAssertEqual(light(image, yaw: -90, pitch: 0).x, 0)
  }

  func testARoundBoxHasNoCornersAndADarkCardLiesOverABox() throws {
    let square = try sky([.init(yaw: 0, pitch: 0, width: 40, height: 40, soft: 0, intensity: 8)])
    let round = try sky([.init(yaw: 0, pitch: 0, width: 40, height: 40, soft: 0, round: true, intensity: 8)])
    XCTAssertEqual(light(square, yaw: 17, pitch: 16).x, 8, accuracy: 0.01)
    XCTAssertEqual(light(round, yaw: 17, pitch: 16).x, 0)
    XCTAssertEqual(light(round, yaw: 17, pitch: 0).x, 8, accuracy: 0.01)
    let barred = try sky([.init(yaw: 0, pitch: 0, width: 40, height: 40, soft: 0, intensity: 8),
                          .init(yaw: 0, pitch: 0, width: 6, height: 40, soft: 0, intensity: 0)])
    XCTAssertEqual(light(barred, yaw: 0, pitch: 0).x, 0)
    XCTAssertEqual(light(barred, yaw: 10, pitch: 0).x, 8, accuracy: 0.01)
  }

  func testAMadeWorldIsSavedAsItsNumbersAndOldScenesAsBefore() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter
    scene.world = StudioWorld(strength: 2)
    try scene.save(to: file)
    let old = try Data(contentsOf: file)
    XCTAssertTrue(String(decoding: old, as: UTF8.self).contains("\"version\" : 3"))
    XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("made"))
    try RenderScene.load(from: file).save(to: file)
    XCTAssertEqual(try Data(contentsOf: file), old)

    let clock = ContinuousClock(), start = clock.now
    for kind in StudioSky.Kind.allCases { _ = try MadeSky.studio(StudioSky(kind)).picture() }
    print("Four studios in \(clock.now - start)")
    try scene.world?.make(.studio(StudioSky(.window)))
    scene.world?.backdrop = .init(bottom: [0.1, 0.2, 0.3], top: [0.4, 0.5, 0.6], strength: 2)
    scene.lights[0].giveSize()
    try scene.save(to: file)
    let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    XCTAssertTrue(text.contains("\"version\" : 12"))
    XCTAssertFalse(text.contains("pixels"))
    let loaded = try RenderScene.load(from: file)
    XCTAssertEqual(loaded, scene)
    XCTAssertEqual(loaded.world?.image?.pixels, scene.world?.image?.pixels)
    XCTAssertEqual(loaded.lights[0].angle, SceneLight.sunAngle)

    try scene.world?.make(.day(.init(height: 12, heading: 80, haze: 4)))
    try scene.save(to: file)
    XCTAssertEqual(try RenderScene.load(from: file), scene)
    try scene.world?.make(.studio(StudioSky(.window)))

    // A file's picture takes the made sky away.
    var world = try XCTUnwrap(loaded.world)
    world.show(nil)
    XCTAssertNil(world.made)
    XCTAssertEqual(world.backdrop, scene.world?.backdrop)

    try Data(text.replacingOccurrences(of: "\"width\" : 46", with: "\"width\" : 400").utf8).write(to: file)
    XCTAssertThrowsError(try RenderScene.load(from: file)) { error in
      XCTAssertTrue(error.localizedDescription.contains("width must be in 0.5...170"), error.localizedDescription)
    }
  }

  func testMistIsSavedWithTheScene() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter, world = StudioWorld()
    world.mist = .init(distance: 60, color: [1, 0.9, 0.8])
    scene.world = world
    XCTAssertNotEqual(world, StudioWorld())
    XCTAssertEqual(try XCTUnwrap(world.mist).density, 0.05, accuracy: 1e-6)
    XCTAssertEqual(try XCTUnwrap(world.mist).fade, 9, accuracy: 1e-5)
    try scene.save(to: file)
    let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    XCTAssertTrue(text.contains("\"version\" : 12"))
    XCTAssertEqual(try RenderScene.load(from: file), scene)
    // A new sky and a picture leave it.
    try world.make(.studio(StudioSky(.window)))
    world.show(nil)
    XCTAssertEqual(world.mist, scene.world?.mist)

    try Data(text.replacingOccurrences(of: "\"distance\" : 60", with: "\"distance\" : 0").utf8).write(to: file)
    XCTAssertThrowsError(try RenderScene.load(from: file)) { error in
      XCTAssertTrue(error.localizedDescription.contains("distance must be in 0.1...1000000"), error.localizedDescription)
    }
    for wrong in [StudioWorld.Mist(base: .nan), .init(height: 0), .init(color: [2, 0, 0]), .init(drops: 0)] { XCTAssertNotNil(wrong.problem) }
  }

  func testALampSizeAloneKeepsTheOldVersion() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter
    scene.lights[0].giveSize()
    try scene.save(to: file)
    XCTAssertTrue(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("\"version\" : 2"))
    XCTAssertEqual(try RenderScene.load(from: file), scene)
    scene.lights[0].angle = 91
    XCTAssertThrowsError(try scene.save(to: file))
  }
}
