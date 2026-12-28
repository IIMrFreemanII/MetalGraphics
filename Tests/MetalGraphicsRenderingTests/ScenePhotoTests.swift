import MetalGraphicsGeometry
import simd
import XCTest
@testable import MetalGraphicsRendering

/// A scene's photograph and what stands in for its things: how both are saved, and what a film shows when.
final class ScenePhotoTests: XCTestCase {
  private func picture(_ width: Int = 4, _ height: Int = 2) throws -> SceneImage {
    var bytes = [UInt8]()
    for i in 0..<width * height { bytes += [UInt8(i * 20), 40, 200, 255] }
    return try SceneImage(file: XCTUnwrap(SceneImage.png(width: width, height: height, grey: false, bytes: bytes)), as: .color)
  }
  private func text(_ file: URL) throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }

  func testAPhotographIsSavedWithTheScene() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter
    try scene.save(to: file)
    let before = try Data(contentsOf: file)
    XCTAssertFalse(try text(file).contains("standsIn"))

    var world = StudioWorld()
    world.photo = ScenePhoto(image: try picture())
    XCTAssertNotEqual(world, StudioWorld())
    scene.world = world
    try scene.save(to: file)
    XCTAssertTrue(try text(file).contains("\"version\" : 16"))
    let loaded = try RenderScene.load(from: file)
    XCTAssertEqual(loaded, scene)
    XCTAssertEqual(loaded.world?.photo?.image.file, world.photo?.image.file)

    world.photo = ScenePhoto(image: try picture(), tone: .agx, focalLength: 26, facing: 212, sun: .init(height: 31, azimuth: 240), film: .init(path: "/films/road.mov", rate: 30, count: 90, start: 1))
    let line = ScenePhoto.Marks.Line(from: [0.1, 0.9], to: [0.4, 0.5])
    world.photo?.marks = .init(x: [line], horizon: .init(from: [0, 0.4], to: [1, 0.41]), length: .init(line, metres: 3.5, isUpright: true), origin: [0.5, 0.8], height: 1.7, keepsFocalLength: true)
    scene.world = world
    scene.objects[0].standsIn = true
    try scene.save(to: file)
    XCTAssertEqual(try RenderScene.load(from: file), scene)
    // A new sky and a picture leave it.
    try world.make(.studio(StudioSky(.window)))
    world.show(nil)
    XCTAssertEqual(world.photo, scene.world?.photo)

    // One thing that stands in is enough: an app from before would make a thing like all others of it.
    scene.world = nil
    try scene.save(to: file)
    XCTAssertTrue(try text(file).contains("\"version\" : 16"))
    XCTAssertEqual(try RenderScene.load(from: file).objects.map(\.standsIn), [true] + Array(repeating: false, count: scene.objects.count - 1))
    scene.objects[0].standsIn = false
    try scene.save(to: file)
    XCTAssertEqual(try Data(contentsOf: file), before)
  }

  func testWrongNumbersAreRefused() throws {
    let image = try picture()
    XCTAssertNil(ScenePhoto(image: image).problem)
    let wrong = [
      ScenePhoto(image: image, focalLength: 0), .init(image: image, facing: .nan), .init(image: image, sun: .init(height: 91, azimuth: 0)), .init(image: image, film: .init(path: "", rate: 30, count: 2)),
      .init(image: image, film: .init(path: "a.mov", rate: 0, count: 2)), .init(image: image, film: .init(path: "a.mov", rate: 30, count: 0)), .init(image: image, film: .init(path: "a.mov", rate: 30, count: 2, start: -1)),
      .init(image: try SceneImage(file: XCTUnwrap(image.file), as: .data)), .init(image: image, marks: .init(horizon: .init(from: [0, 0.5], to: [0, 0.5]))),
      .init(image: image, marks: .init(x: .init(repeating: .init(from: .zero, to: .one), count: 17))), .init(image: image, marks: .init(length: .init(.init(from: .zero, to: .one), metres: 0))), .init(image: image, marks: .init(height: -1)),
    ]
    for photo in wrong {
      XCTAssertNotNil(photo.problem)
      var scene = RenderScene.starter
      scene.world = StudioWorld()
      scene.world?.photo = photo
      XCTAssertThrowsError(try scene.validate()) { XCTAssertTrue($0.localizedDescription.contains("photograph"), $0.localizedDescription) }
    }
  }

  /// At 120 steps a second every picture of a film comes in its turn, whatever the film's rate, and none twice as long as another.
  func testAFilmShowsItsPicturesInTheirTurn() {
    let film = ScenePhoto.Film(path: "a.mov", rate: 30, count: 90, start: 1)
    XCTAssertEqual([0, 1 / 120.0, 3 / 120.0, 4 / 120.0, 1, 100].map(film.picture), [30, 30, 30, 31, 60, 89])
    XCTAssertEqual(film.picture(at: -5), 0)
    for rate in [24, 30000.0 / 1001] {
      let film = ScenePhoto.Film(path: "a.mov", rate: rate, count: 1000)
      XCTAssertEqual((0..<240).map { film.picture(at: Double($0) / rate) }, Array(0..<240))
    }
  }

  func testPartsAndCopiesStandInWithWhatTheyBelongTo() throws {
    var scene = RenderScene.starter, on = SceneObject(shape: .plane)
    scene.objects[0].standsIn = true
    var places = CopyPlaces()
    for x in 1...2 { places.add([Float(x), 0, 0], simd_quatf(angle: 0, axis: [0, 1, 0]), size: 1) }
    on.copies = [ObjectCopies(of: scene.objects[0].id, places: places)]
    scene.objects.append(on)
    let (all, owners) = scene.withCopies()
    let copy = try XCTUnwrap(all.objects.last)
    XCTAssertEqual(owners[copy.id], on.id)
    XCTAssertTrue(copy.standsIn)
    XCTAssertFalse(try XCTUnwrap(all.objects.first { $0.id == on.id }).standsIn)
  }
}
