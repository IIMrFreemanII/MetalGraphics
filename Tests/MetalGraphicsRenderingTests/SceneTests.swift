import Foundation
import MetalGraphicsGeometry
import MetalGraphicsMachines
import MetalGraphicsPhysics
import MetalGraphicsRendering
import XCTest
import simd

final class SceneTests: XCTestCase {
  func testSaveRoundTripAndProtectExistingFileOnInvalidEdit() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter
    scene.objects[0].name = "Rotated cube"
    scene.objects[0].transform.rotation = [15, 30, 45]
    scene.lightDirection = [1, 2, 3]
    scene.shadowsEnabled = false
    try scene.save(to: file)
    XCTAssertEqual(try RenderScene.load(from: file), scene)
    var invalid = scene
    invalid.objects.append(scene.objects[0])
    XCTAssertThrowsError(try invalid.save(to: file))
    XCTAssertEqual(try RenderScene.load(from: file), scene)
    try Data(#"{"version":99}"#.utf8).write(to: file)
    XCTAssertThrowsError(try RenderScene.load(from: file)) { error in
      XCTAssertTrue(error.localizedDescription.contains("99"))
    }
  }

  func testTheMixOfItsSoundsIsSavedWithTheScene() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter
    try scene.save(to: file)
    XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("mix"), "as it was before")
    scene.mix[.exhaust].level = -6
    scene.mix[.wind].muted = true
    try scene.save(to: file)
    XCTAssertEqual(try RenderScene.load(from: file).mix, scene.mix)
    XCTAssertEqual(try RenderScene.load(from: file), scene)
  }

  /// How bodies are worked out is saved, and a scene that says nothing of it is saved as before.
  func testHowItsBodiesAreWorkedOutIsSavedWithTheScene() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    func saved(_ scene: RenderScene) throws -> [String: Any] {
      try scene.save(to: file)
      return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }
    var box = SceneObject(shape: .cube)
    box.physics = RigidSettings()
    var scene = RenderScene(objects: [box])
    let before = try saved(scene), digest = try scene.digest()
    XCTAssertNil(before["bodies"])
    XCTAssertEqual(before["version"] as? Int, 3)
    XCTAssertNil(try RenderScene.load(from: file).bodies)
    scene.bodies = BodySettings(steps: 8)
    XCTAssertEqual(try saved(scene)["version"] as? Int, 20)
    XCTAssertEqual(try RenderScene.load(from: file), scene)
    XCTAssertNotEqual(try scene.digest(), digest)
    scene.bodies?.steps = 5
    XCTAssertThrowsError(try scene.save(to: file))
  }

  /// What came with version 21 says so, each by itself: an app from before would lose it or could not read it.
  func testWhatPushesAndBreaksIsSavedWithTheScene() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    func version(_ change: (inout RenderScene) -> Void) throws -> Int? {
      var box = SceneObject(shape: .cube), scene = RenderScene(objects: [])
      box.physics = RigidSettings()
      scene.objects = [box, SceneObject(shape: .cube), SceneObject(shape: .cube)]
      scene.bodies = BodySettings()
      change(&scene)
      try scene.save(to: file)
      XCTAssertEqual(try RenderScene.load(from: file), scene)
      return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])["version"] as? Int
    }
    let group = UUID(), places = CopyPlaces(positions: [[1, 0, 0], [2, 0, 0]], turns: [[0, 0, 0, 1], [0, 0, 0, 1]])
    XCTAssertEqual(try version { _ in }, 20)
    XCTAssertEqual(try version { $0.objects[0].physics?.bond = RigidBond(group: group) }, 20)
    XCTAssertEqual(try version { $0.objects[1].copies = [ObjectCopies(of: $0.objects[2].id, places: places)] }, 20)
    XCTAssertEqual(try version { $0.objects[0].physics?.proxy = .exact }, 21)
    XCTAssertEqual(try version { $0.objects[0].physics?.pieces = true }, 21)
    XCTAssertEqual(try version { $0.objects[0].physics?.bond = RigidBond(group: group, tension: 0.3) }, 21)
    func copies(_ scene: inout RenderScene) { scene.objects[1].copies = [ObjectCopies(of: scene.objects[0].id, places: places)] }
    XCTAssertEqual(try version(copies), 21)
    // Copies stand still in a scene from before, and it stays one.
    XCTAssertEqual(try version { copies(&$0); $0.bodies = BodySettings(asShown: nil) }, 20)
    XCTAssertEqual(try version { copies(&$0); $0.bodies = nil }, 3)
    // So does a mesh that is met by its box there, and by its own form here.
    let mesh = try SceneObject(shape: .sphere).triangleMesh()
    func ball(_ scene: inout RenderScene) { (scene.objects[0].shape, scene.objects[0].mesh) = (.mesh, mesh) }
    XCTAssertEqual(try version(ball), 21)
    XCTAssertEqual(try version { ball(&$0); $0.bodies = BodySettings(asShown: nil) }, 20)
    XCTAssertEqual(try version { ball(&$0); $0.objects[0].physics?.proxy = .convex }, 20)
  }

  /// What moves by itself can push others, but nothing pushes it, and no joint takes it: it is many bodies.
  func testWhatMovesByItselfIsNothingLoose() throws {
    var walker = SceneObject(shape: .cube), box = SceneObject(shape: .cube)
    walker.rig = MotionRig(.crowd)
    walker.physics = RigidSettings(mass: 0)
    box.physics = RigidSettings()
    XCTAssertNoThrow(try RenderScene(objects: [walker, box]).validate())
    var loose = walker, joined = walker, onIt = box
    loose.physics?.mass = 1
    joined.physics?.joints = [RigidJoint(target: box.id, kind: .ball)]
    onIt.physics?.joints = [RigidJoint(target: walker.id, kind: .ball)]
    XCTAssertThrowsError(try RenderScene(objects: [loose, box]).validate())
    XCTAssertThrowsError(try RenderScene(objects: [joined, box]).validate())
    XCTAssertThrowsError(try RenderScene(objects: [walker, onIt]).validate())

    // What others lie on pushes them from the moment it has a track. What was loose goes along it, and nothing else moves it.
    var door = SceneObject(shape: .cube)
    let track = try AnimationClip(door, fps: 30, first: 0)
    XCTAssertFalse(door.movesByItself)
    door.physics = RigidSettings(mass: 0)
    try door.installClip(track)
    XCTAssertEqual(door.physics, RigidSettings(mass: 0))
    XCTAssertTrue(door.movesByItself)
    onIt.physics?.joints = [RigidJoint(target: door.id, kind: .ball)]
    XCTAssertNoThrow(try RenderScene(objects: [door, onIt]).validate(), "It is one thing, and others can hang on it.")
    // Where joints are solved at once, something can hang on whatever goes its own way: it need not even push.
    func linked(_ objects: SceneObject...) -> RenderScene { var scene = RenderScene(objects: objects); scene.bodies = BodySettings(); return scene }
    var drifting = door, standing = onIt
    drifting.physics = nil
    XCTAssertNoThrow(try linked(drifting, onIt).validate())
    XCTAssertThrowsError(try RenderScene(objects: [drifting, onIt]).validate())
    onIt.physics?.joints = [RigidJoint(target: walker.id, kind: .cone)]
    XCTAssertNoThrow(try linked(walker, onIt).validate())
    XCTAssertThrowsError(try linked(joined, box).validate(), "It itself hangs on nothing.")
    // So it can on what is no solid body at all, as on a nail. Hair and smoke hold nothing.
    let picture = SceneObject(shape: .cube)
    var smoke = SceneObject(shape: .cube)
    smoke.effect = .smoke
    onIt.physics?.joints = [RigidJoint(target: picture.id, kind: .ball)]
    XCTAssertNoThrow(try linked(picture, onIt).validate())
    XCTAssertThrowsError(try RenderScene(objects: [picture, onIt]).validate())
    onIt.physics?.joints = [RigidJoint(target: smoke.id, kind: .ball)]
    XCTAssertThrowsError(try linked(smoke, onIt).validate())
    standing.physics?.mass = 0
    XCTAssertThrowsError(try linked(door, standing).validate(), "One of the two has to be loose.")
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"), kept = RenderScene(objects: [door])
    defer { try? FileManager.default.removeItem(at: file) }
    try kept.save(to: file)
    XCTAssertEqual(try RenderScene.load(from: file), kept)
    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    XCTAssertEqual(saved?["version"] as? Int, 21, "An app from before would refuse it.")
    door.physics?.mass = 1
    XCTAssertThrowsError(try RenderScene(objects: [door]).validate())
    door.clip = nil
    try door.installClip(track)
    XCTAssertNil(door.physics)
  }

  func testPicksClosestTransformedPrimitive() {
    let camera = OrbitCamera(target: .zero, distance: 6, yaw: 0, pitch: 0)
    var cube = SceneObject(shape: .cube)
    cube.transform.rotation = [0, 30, 0]
    cube.transform.scale = [2, 1, 0.4]
    var sphere = SceneObject(shape: .sphere)
    sphere.transform.position = [0, 0, 2]
    let size = SIMD2<Float>(640, 320)
    let scene = RenderScene(objects: [sphere, cube])
    XCTAssertEqual(camera.pick(at: size / 2, viewportSize: size, scene: scene), sphere.id)
    XCTAssertNil(camera.pick(at: [1, 1], viewportSize: size, scene: scene))
    XCTAssertNil(camera.pick(at: [-1, 160], viewportSize: size, scene: scene))
    let ground = SceneObject(shape: .plane)
    let overhead = OrbitCamera(target: .zero, distance: 4, pitch: 1.4)
    XCTAssertEqual(overhead.pick(at: size / 2, viewportSize: size, scene: RenderScene(objects: [ground])), ground.id)
  }

  func testOrbitPanZoomAndFrame() {
    var camera = OrbitCamera()
    let start = camera
    camera.orbit(delta: [60, -12])
    XCTAssertNotEqual(camera.position, start.position)
    XCTAssertEqual(camera.distance, start.distance)
    camera.pan(delta: [15, 22], viewportHeight: 400)
    XCTAssertNotEqual(camera.target, start.target)
    camera.zoom(by: 4)
    XCTAssertLessThan(camera.distance, start.distance)
    var cube = SceneObject(shape: .cube)
    cube.transform.position = [-2, 4, -3]
    cube.transform.scale = [3, 1, 4]
    camera.frame(cube, aspect: 0.45)
    XCTAssertEqual(camera.target, cube.transform.position)
    let m = camera.viewProjection(aspect: 0.45) * cube.transform.matrix
    for x: Float in [-0.5, 0.5] {
      for y: Float in [-0.5, 0.5] {
        for z: Float in [-0.5, 0.5] {
          let projected = m * SIMD4<Float>(x, y, z, 1)
          XCTAssertLessThan(abs(projected.x), projected.w)
          XCTAssertLessThan(abs(projected.y), projected.w)
          XCTAssertGreaterThan(projected.z, 0)
          XCTAssertLessThan(projected.z, projected.w)
        }
      }
    }
  }

  func testFlightLooksInPlaceAndClampsDiagonalTravel() {
    var camera = OrbitCamera(target: .zero, distance: 7, yaw: 0, pitch: 0)
    let start = camera
    camera.look(delta: [30, -10])
    XCTAssertNotEqual(camera.target, start.target)
    XCTAssertEqual(camera.distance, start.distance)
    XCTAssertEqual(simd_distance(camera.position, start.position), 0, accuracy: 0.00001)

    let beforeLift = camera.position
    camera.fly(local: [0, 1, 0], deltaTime: 0.05)
    let lift = camera.position - beforeLift
    XCTAssertEqual(lift.x, 0, accuracy: 0.00001)
    XCTAssertEqual(lift.y, 0.15, accuracy: 0.00001)
    XCTAssertEqual(lift.z, 0, accuracy: 0.00001)

    let beforeDiagonal = camera.position
    camera.fly(local: [1, 0, 1], deltaTime: 5)
    XCTAssertEqual(simd_distance(camera.position, beforeDiagonal), 0.3, accuracy: 0.00001)
    let afterDiagonal = camera
    camera.fly(local: [1, 0, 1], deltaTime: .nan)
    camera.fly(local: [1, 0, 1], deltaTime: -1)
    camera.look(delta: [.infinity, 0])
    XCTAssertEqual(camera, afterDiagonal)
  }
}
