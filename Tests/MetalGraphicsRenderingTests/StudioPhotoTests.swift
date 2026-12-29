import XCTest
import simd
@testable import MetalGraphicsRendering

final class StudioPhotoTests: XCTestCase {
  private let size = SIMD2<Float>(1600, 900)
  /// Looks along -z from the origin and circles a point 5 m ahead.
  private let camera = OrbitCamera(target: [0, 0, -5], distance: 5, yaw: 0, pitch: 0)

  func testTheLensIsThatOfAFullFrameCamera() {
    // 45° up and down on 20.25 mm of film: a lens of 24.44 mm, 12.2 mm wide at f/2.
    XCTAssertEqual(camera.lensRadius(fStop: 2, viewportSize: size), 0.02444 / 4, accuracy: 0.00001)
    XCTAssertEqual(camera.lensRadius(fStop: 4, viewportSize: size), 0.02444 / 8, accuracy: 0.00001)
    // The whole height of the film for a square picture, and its longer side for one that stands.
    XCTAssertEqual(camera.lensRadius(fStop: 2, viewportSize: [500, 500]), 0.012 / tan(.pi / 8) / 4, accuracy: 0.00001)
    XCTAssertEqual(camera.lensRadius(fStop: 2, viewportSize: [900, 1600]), 0.018 / tan(.pi / 8) / 4, accuracy: 0.00001)
    XCTAssertEqual(camera.lensRadius(fStop: 2, viewportSize: [1500, 1000]), camera.lensRadius(fStop: 2, viewportSize: [500, 500]), accuracy: 1e-7)
  }

  func testDepthIsAlongTheWayTheCameraLooks() {
    XCTAssertEqual(camera.depth(of: [3, -1, -5]), 5, accuracy: 1e-5)
    XCTAssertEqual(camera.depth(of: [0, 0, 2]), -2, accuracy: 1e-5)
  }

  func testAFocusIsFoundAndGoesWithWhatWasFound() {
    var scene = RenderScene()
    var ball = SceneObject(shape: .sphere), box = SceneObject(shape: .cube)
    ball.transform.position = [0, 0, -3]
    box.transform.position = [2, 0, -8]
    scene.objects = [ball, box]
    func distance(_ focus: LensFocus, in other: RenderScene? = nil, from now: OrbitCamera? = nil) -> Float? {
      camera.find(focus, viewportSize: size, in: scene).distance(for: now ?? camera, in: other ?? scene)
    }
    XCTAssertNil(distance(.target))
    XCTAssertEqual(distance(.distance(1.5)), 1.5)
    XCTAssertEqual(try XCTUnwrap(distance(.point([1, 1, -4]))), 4, accuracy: 1e-5)
    XCTAssertNil(distance(.point([0, 0, 4])), "behind the camera")
    // The front of the ball in the middle of the picture, and of the box where the way to its middle meets it.
    XCTAssertEqual(try XCTUnwrap(distance(.middle)), 2.5, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(distance(.object(ball.id))), 2.5, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(distance(.object(box.id))), 7.5, accuracy: 1e-4)
    XCTAssertNil(distance(.object(UUID())))
    // They move, and it goes with them.
    var later = scene
    later.objects[0].transform.position = [0.5, 0, -4]
    later.objects[1].transform.position = [2, 0, -6]
    XCTAssertEqual(try XCTUnwrap(distance(.middle, in: later)), 3.5, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(distance(.object(box.id), in: later)), 5.5, accuracy: 1e-4)
    // The camera drives past something that stands there: what was in the middle stays as far away, what was named is sharp wherever it is.
    let near = OrbitCamera(target: [0, 0, -6], distance: 5, yaw: 0, pitch: 0)
    XCTAssertEqual(try XCTUnwrap(distance(.middle, from: near)), 2.5, accuracy: 1e-4)
    XCTAssertEqual(try XCTUnwrap(distance(.object(ball.id), from: near)), 1.5, accuracy: 1e-4)
    // Nothing is there, or it is not shown.
    scene.objects = [box]
    XCTAssertNil(distance(.middle))
    XCTAssertNil(camera.find(.middle, viewportSize: size, in: later, hiding: [ball.id]).distance(for: camera, in: later))
  }

  func testSettingsAreWorkedOutForAPicture() {
    var settings = StudioSettings()
    settings.aperture = 0.5
    XCTAssertEqual(settings.photo, StudioPhoto())
    XCTAssertEqual(settings.seen(by: camera, viewportSize: size, in: RenderScene(), focus: camera.find(.target, viewportSize: size, in: RenderScene())), settings)
    settings.photo = .usual
    settings.photo.focus = .distance(2)
    let seen = settings.seen(by: camera, viewportSize: size, in: RenderScene(), focus: camera.find(settings.photo.focus, viewportSize: size, in: RenderScene()))
    XCTAssertEqual(seen.aperture, 0.02444 / 8, accuracy: 0.00001, "the f-number counts, not the radius")
    XCTAssertNil(seen.photo.fStop)
    XCTAssertEqual(seen.photo.focus, .distance(2))
    XCTAssertEqual(seen.photo.glare, 0.04)
  }

  func testATableOfColoursIsKeptAndOldSettingsReadAsBefore() throws {
    var photo = StudioPhoto()
    let empty = try JSONEncoder().encode(photo)
    XCTAssertEqual(String(decoding: empty, as: UTF8.self), "{}")
    XCTAssertEqual(try JSONDecoder().decode(StudioPhoto.self, from: empty).tableStrength, 1)
    (photo.table, photo.tableStrength) = ("/looks/warm.cube", 0.25)
    XCTAssertEqual(try JSONDecoder().decode(StudioPhoto.self, from: JSONEncoder().encode(photo)), photo)
    XCTAssertNil(photo.problem)
    photo.tableStrength = 2
    XCTAssertNotNil(photo.problem)
    XCTAssertNil(StudioPhoto.usual.table)
    XCTAssertNil(StudioPhoto.worn.table)
  }
}
