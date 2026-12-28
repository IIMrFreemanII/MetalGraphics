@testable import MetalGraphicsRendering
import XCTest
import simd

final class SceneCamerasTests: XCTestCase {
  private let start = OrbitCamera(target: [0, 1, 0], distance: 5, yaw: 0, pitch: 0)

  private func key(_ time: Float, target: SIMD3<Float> = [0, 1, 0], distance: Float = 5, yaw: Float = 0, pitch: Float = 0,
                   lens: Float = OrbitCamera.usualFieldOfView, roll: Float = 0, focus: LensFocus? = nil) -> CameraKey {
    CameraKey(time: time, view: OrbitCamera(target: target, distance: distance, yaw: yaw, pitch: pitch, fieldOfView: lens, roll: roll), focus: focus)
  }

  private func camera(_ keys: [CameraKey] = [], even: Bool = false) -> SceneCamera {
    SceneCamera(name: "Front", view: start, keys: keys, isEven: even)
  }

  func testWithoutKeysItIsItsViewAndWithOneItStandsThere() {
    XCTAssertEqual(camera().view(at: 3), start)
    XCTAssertFalse(camera().moves)
    let one = camera([key(2, target: [1, 2, 3], distance: 4, yaw: 0.5, pitch: 0.2, lens: 0.5, roll: 0.1)])
    let there = one.view(at: 2)
    XCTAssertEqual(there.target, [1, 2, 3])
    XCTAssertEqual(there.distance, 4)
    XCTAssertEqual(there.fieldOfView, 0.5)
    for time: Float in [0, 1, 2, 3, 100] { XCTAssertEqual(one.view(at: time), there) }
    XCTAssertFalse(one.moves)
    XCTAssertFalse(camera([key(0), key(1)]).moves)
    XCTAssertTrue(camera([key(0), key(1, yaw: 1)]).moves)
  }

  func testBetweenTwoKeysItGoesEvenlyOrSoftly() {
    let wide = OrbitCamera.fieldOfView(focalLength: 35), long = OrbitCamera.fieldOfView(focalLength: 85)
    let keys = [key(0, target: [1, 2, 3], distance: 2, yaw: 0.2, pitch: -0.2, lens: wide, roll: -0.1),
                key(4, target: [5, 6, 9], distance: 8, yaw: 2.2, pitch: 0.6, lens: long, roll: 0.3)]
    for even in [true, false] {
      let half = camera(keys, even: even).view(at: 2)
      XCTAssertLessThan(simd_distance(half.target, [3, 4, 6]), 1e-4)
      XCTAssertEqual(half.distance, 5, accuracy: 1e-4)
      XCTAssertEqual(half.yaw, 1.2, accuracy: 1e-4)
      XCTAssertEqual(half.pitch, 0.2, accuracy: 1e-4)
      XCTAssertEqual(half.roll, 0.1, accuracy: 1e-4)
      XCTAssertEqual(half.focalLength(), 60, accuracy: 60 * 1e-4)
    }
    XCTAssertEqual(camera(keys, even: true).view(at: 0.4).distance, 2.6, accuracy: 1e-4)
    let soft = camera(keys)
    XCTAssertEqual(soft.view(at: 0.4).distance, 2 + 6 * 0.028, accuracy: 1e-4)
    // The average speed is 1.5 a second.
    XCTAssertLessThan(abs(soft.view(at: 0.004).distance - soft.view(at: 0).distance) / 0.004, 0.02)
    XCTAssertLessThan(abs(soft.view(at: 4).distance - soft.view(at: 3.996).distance) / 0.004, 0.02)
  }

  func testEveryKeyIsMetAndNothingLeavesTheRangeOfTheTwoAroundIt() {
    let keys = [key(0, target: [1, 2, 3], distance: 2, yaw: 0.2, pitch: -0.2, lens: 0.3, roll: -0.1),
                key(1.7, target: [4, 2.5, -3], distance: 9, yaw: 0.3, pitch: 0.9, lens: 1.4, roll: 0.5),
                key(5, target: [2, 7, 1], distance: 3, yaw: -2, pitch: 0.1, lens: 0.7, roll: 0.4)]
    let values: [(OrbitCamera) -> Float] = [{ $0.target.x }, { $0.target.y }, { $0.target.z }, { $0.distance }, { $0.yaw }, { $0.pitch }, { $0.roll }, { $0.fieldOfView }]
    for even in [true, false] {
      let moving = camera(keys, even: even)
      for key in keys {
        let view = moving.view(at: key.time)
        XCTAssertEqual(view.target, key.target)
        XCTAssertEqual(view.distance, key.distance)
        XCTAssertEqual(view.yaw, key.yaw)
        XCTAssertEqual(view.pitch, key.pitch)
        XCTAssertEqual(view.roll, key.roll)
        XCTAssertEqual(view.fieldOfView, key.fieldOfView, accuracy: 1e-6)
      }
      for (a, b) in zip(keys, keys.dropFirst()) {
        let from = moving.view(at: a.time), to = moving.view(at: b.time)
        for step in 0...200 {
          let view = moving.view(at: a.time + (b.time - a.time) * Float(step) / 200)
          for (n, value) in values.enumerated() {
            let low = min(value(from), value(to)), high = max(value(from), value(to))
            XCTAssertTrue((low - 1e-5...high + 1e-5).contains(value(view)), "value \(n) at step \(step) is \(value(view)), not in \(low)...\(high)")
          }
        }
      }
    }
  }

  func testWhatAllKeysShareStaysToTheBit() {
    var lens = OrbitCamera(projection: .orthographic)
    lens.setShift([0.3, -0.7])
    let keys = [key(0, target: [0.1, 0.7, 0.3], distance: 3.3, yaw: 0.1, pitch: 0.7, lens: 0.61, roll: 0.13),
                key(1, target: [0.1, 0.7, 0.3], distance: 3.3, yaw: 1.9, pitch: 0.7, lens: 0.61, roll: 0.13),
                key(3, target: [0.1, 0.7, 0.3], distance: 3.3, yaw: 0.4, pitch: 0.7, lens: 0.61, roll: 0.13)]
    let moving = SceneCamera(name: "Front", view: lens, keys: keys)
    for step in 0...60 {
      let view = moving.view(at: Float(step) / 20)
      XCTAssertEqual(view.target, keys[0].target)
      XCTAssertEqual(view.distance, keys[0].distance)
      XCTAssertEqual(view.pitch, keys[0].pitch)
      XCTAssertEqual(view.fieldOfView, keys[0].fieldOfView)
      XCTAssertEqual(view.roll, keys[0].roll)
      XCTAssertEqual(view.projection, .orthographic)
      XCTAssertEqual(view.shift, [0.3, -0.7])
    }
  }

  func testAKeyThatIsPutGoesTheShorterWay() {
    var moving = camera()
    moving.put(key(0, yaw: 3))
    XCTAssertEqual(moving.keys.map(\.yaw), [3])
    moving.put(key(2, yaw: -3))
    XCTAssertEqual(moving.keys[1].yaw, 2 * .pi - 3, accuracy: 1e-5)
    moving.put(key(2.003, distance: 7, yaw: -3))
    XCTAssertEqual(moving.keys.map(\.time), [0, 2.003])
    XCTAssertEqual(moving.keys[1].distance, 7)
    moving.put(key(1, yaw: 3))
    XCTAssertEqual(moving.keys.map(\.time), [0, 1, 2.003])
    XCTAssertFalse(moving.removeKey(at: 1.5))
    XCTAssertTrue(moving.removeKey(at: 1.003))
    XCTAssertEqual(moving.keys.map(\.time), [0, 2.003])
    moving.removeKeys()
    XCTAssertEqual(moving.keys, [])

    var round = camera([key(0), key(6, yaw: 2 * .pi)], even: true)
    round.put(key(3, yaw: -3))
    XCTAssertEqual(round.keys.map(\.time), [0, 3, 6])
    XCTAssertEqual(round.keys[1].yaw, 2 * .pi - 3, accuracy: 1e-5)
    XCTAssertEqual(camera([key(4), key(1)]).keys.map(\.time), [1, 4])
  }

  func testGoingRound() {
    var moving = camera()
    moving.goRound(1, from: 0, to: 6)
    XCTAssertTrue(moving.isEven)
    XCTAssertEqual(moving.keys.map(\.time), [0, 6])
    XCTAssertEqual(moving.keys.map(\.focus), [nil, nil])
    for step in 0...60 {
      let view = moving.view(at: Float(step) / 10)
      XCTAssertEqual(simd_distance(view.position, view.target), 5, accuracy: 1e-4)
    }
    XCTAssertLessThan(simd_distance(moving.view(at: 0).position, [0, 1, 5]), 1e-4)
    XCTAssertLessThan(simd_distance(moving.view(at: 1.5).position, [5, 1, 0]), 1e-4)
    XCTAssertLessThan(simd_distance(moving.view(at: 6).position, [0, 1, 5]), 1e-4)

    var back = camera()
    back.goRound(-2, from: 0, to: 6)
    XCTAssertEqual(back.keys[1].yaw, -4 * .pi, accuracy: 1e-5)
    XCTAssertLessThan(simd_distance(back.view(at: 0.75).position, [-5, 1, 0]), 1e-4)

    let before = back
    back.goRound(1, from: 3, to: 3)
    XCTAssertEqual(back, before)

    var focused = camera([key(0, focus: .distance(2)), key(5, focus: .distance(9))])
    focused.goRound(1, from: 4, to: 8)
    XCTAssertEqual(focused.keys.map(\.focus), [.distance(9), .distance(9)])
  }

  func testFocus() throws {
    func away(_ focus: LensFocus) -> Float? { if case .distance(let metres) = focus { metres } else { nil } }
    XCTAssertNil(camera([key(0), key(4)]).focus(at: 2, away: away))
    XCTAssertNil(camera().focus(at: 2, away: away))
    let two = camera([key(0, focus: .distance(1)), key(4, focus: .distance(3))], even: true)
    XCTAssertEqual(try XCTUnwrap(two.focus(at: 2, away: away)), 1.5, accuracy: 1e-5)
    XCTAssertEqual(try XCTUnwrap(two.focus(at: 0, away: away)), 1, accuracy: 1e-5)
    XCTAssertEqual(try XCTUnwrap(two.focus(at: 9, away: away)), 3, accuracy: 1e-5)
    let passed = camera([key(0, focus: .distance(1)), key(1), key(4, focus: .distance(3))], even: true)
    XCTAssertEqual(try XCTUnwrap(passed.focus(at: 2, away: away)), 1.5, accuracy: 1e-5)

    let first = UUID(), second = UUID()
    let objects = camera([key(0, focus: .object(first)), key(4, focus: .object(second))], even: true)
    var asked = [LensFocus]()
    func look(_ near: Float, _ far: Float) -> Float? {
      objects.focus(at: 2) { focus in
        asked.append(focus)
        return focus == .object(first) ? near : far
      }
    }
    XCTAssertEqual(try XCTUnwrap(look(1, 3)), 1.5, accuracy: 1e-5)
    XCTAssertEqual(asked, [.object(first), .object(second)])
    XCTAssertEqual(try XCTUnwrap(look(2, 6)), 3, accuracy: 1e-5)
    XCTAssertEqual(asked.count, 4)

    let circled = camera([key(0, distance: 2, focus: .target), key(4, distance: 6, focus: .target)], even: true)
    XCTAssertEqual(try XCTUnwrap(circled.focus(at: 1, away: away)), 3, accuracy: 1e-5)
  }

  private func unusual() -> SceneCamera {
    var view = OrbitCamera(target: [1, 2, 3], distance: 4, yaw: 7, pitch: -0.3, projection: .orthographic, fieldOfView: 0.4, roll: 0.2)
    view.setShift([0.1, -0.2])
    var settings = CameraSettings()
    (settings.tone, settings.exposure, settings.aperture, settings.photo) = (.agx, -1.5, 0.03, .worn)
    let keys = [key(0, lens: 0.3, roll: 0.4, focus: .point([1, 0, 2])), key(1, focus: .object(UUID())), key(2, yaw: 9, focus: .distance(3)),
                key(3, focus: .target), key(4)]
    return SceneCamera(name: "Round", view: view, settings: settings, keys: keys, isEven: true, follows: UUID())
  }

  private func json(_ camera: SceneCamera) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(camera)) as? [String: Any])
  }

  func testSaving() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var scene = RenderScene.starter
    XCTAssertEqual(scene.cameras, [])
    try scene.save(to: file)
    let old = try Data(contentsOf: file)
    scene.cameras = [camera()]
    scene.cameras = []
    try scene.save(to: file)
    XCTAssertEqual(try Data(contentsOf: file), old)
    XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("cameras"))
    XCTAssertTrue(String(decoding: old, as: UTF8.self).contains("\"version\" : 2"))

    scene.cameras = [unusual(), camera()]
    try scene.save(to: file)
    XCTAssertTrue(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("\"version\" : 13"))
    let loaded = try RenderScene.load(from: file)
    XCTAssertEqual(loaded.cameras, scene.cameras)

    let usual = try json(camera([]))
    XCTAssertEqual(Set(usual.keys), ["id", "name", "view"])
    XCTAssertEqual(Set(try XCTUnwrap(usual["view"] as? [String: Any]).keys), ["target", "distance", "yaw", "pitch"])
    let keyed = try XCTUnwrap(try json(camera([key(0)]))["keys"] as? [[String: Any]])
    XCTAssertEqual(Set(try XCTUnwrap(keyed.first).keys), ["time", "target", "distance", "yaw", "pitch"])
  }

  private func refuses(_ cameras: [SceneCamera], _ words: String..., file: StaticString = #filePath, line: UInt = #line) {
    var scene = RenderScene.starter
    scene.cameras = cameras
    XCTAssertThrowsError(try scene.validate(), file: file, line: line) { error in
      for word in words { XCTAssertTrue(error.localizedDescription.contains(word), "\(error.localizedDescription) has no \(word)", file: file, line: line) }
    }
  }

  func testWhatCannotBeACamera() throws {
    var scene = RenderScene.starter
    scene.cameras = (0..<64).map { SceneCamera(name: "Camera \($0)", view: start) }
    XCTAssertNoThrow(try scene.validate())
    refuses((0..<65).map { SceneCamera(name: "Camera \($0)", view: start) }, "cameras")
    let one = camera()
    var twin = one
    twin.name = "Side"
    refuses([one, twin], "Side", "ID")
    refuses([camera(), SceneCamera(name: "front", view: start)], "front")
    refuses([SceneCamera(name: "  ", view: start)], "camera", "name")
    refuses([SceneCamera(name: "two\nlines", view: start)], "lines")
    refuses([SceneCamera(name: String(repeating: "a", count: 49), view: start)], "aaa")

    var object = try json(camera([key(0), key(1)]))
    object["keys"] = Array(try XCTUnwrap(object["keys"] as? [Any]).reversed())
    let reversed = try JSONDecoder().decode(SceneCamera.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertEqual(reversed.keys.map(\.time), [1, 0])
    refuses([reversed], "Front", "0.0 s")

    refuses([camera([key(0), key(601)])], "Front", "601.0 s")
    refuses([camera([key(0), key(0.001)])], "Front", "0.001 s")
    refuses([camera([key(2, focus: .middle)])], "Front", "2.0 s", "middle")
    refuses([camera([key(2, focus: .distance(0))])], "Front", "2.0 s")
    var far = key(2)
    far.distance = 20000
    refuses([camera([far])], "Front", "2.0 s")
    var changed = camera()
    changed.settings.photo.blades = 99
    refuses([changed], "Front", "blades")
    changed = camera()
    changed.settings.exposure = 17
    refuses([changed], "Front", "exposure")
    changed = camera()
    changed.settings.aperture = .nan
    refuses([changed], "Front", "lens")
    XCTAssertNil(unusual().problem)
  }

  func testSettingsAndWhatLooksTheSame() {
    var studio = StudioSettings()
    (studio.tone, studio.exposure, studio.aperture, studio.photo, studio.samples) = (.agx, 2, 0.1, .usual, 7)
    var other = StudioSettings()
    other.camera = studio.camera
    XCTAssertEqual(other.camera, studio.camera)
    XCTAssertEqual(other.tone, .agx)
    XCTAssertEqual(other.photo, .usual)
    XCTAssertEqual(other.samples, StudioSettings().samples)

    let scene = RenderScene.starter
    var kept = scene
    kept.cameras = [camera()]
    XCTAssertNotEqual(kept, scene)
    XCTAssertTrue(kept.looksSame(as: scene))
    XCTAssertTrue(scene.looksSame(as: kept))
    var moved = kept
    moved.objects[0].transform.position.x += 1
    var lit = kept
    lit.lights[0].intensity = 2
    var world = kept
    world.world = StudioWorld(strength: 2)
    for changed in [moved, lit, world] { XCTAssertFalse(changed.looksSame(as: scene)) }
  }

  private func roundTrip(_ photo: StudioPhoto) throws -> StudioPhoto {
    try JSONDecoder().decode(StudioPhoto.self, from: JSONEncoder().encode(photo))
  }

  func testAPhotosSettingsAreSavedAndChecked() throws {
    XCTAssertEqual(String(decoding: try JSONEncoder().encode(StudioPhoto()), as: UTF8.self), "{}")
    var photo = StudioPhoto()
    (photo.fStop, photo.focus, photo.blades, photo.catsEye) = (2, .middle, 7, 0.3)
    (photo.autoExposure, photo.whiteBalance, photo.glare, photo.contrast) = (true, 3200, 0.2, 1.5)
    (photo.lens, photo.distortion, photo.tilt, photo.squeeze) = (.fisheye, -0.1, [0.2, -0.3], 2)
    (photo.readout, photo.vignette, photo.fringes, photo.grain) = (0.02, 1, 0.01, 800)
    XCTAssertEqual(try roundTrip(photo), photo)
    for focus: LensFocus in [.target, .distance(2.5), .point([1, 2, 3]), .object(UUID()), .middle] {
      var focused = StudioPhoto()
      focused.focus = focus
      XCTAssertEqual(try roundTrip(focused), focused)
    }
    XCTAssertThrowsError(try JSONDecoder().decode(StudioPhoto.self, from: Data(#"{"focus":"nowhere"}"#.utf8)))

    for fine in [StudioPhoto(), .usual, .worn] { XCTAssertNil(fine.problem) }
    func problem(_ change: (inout StudioPhoto) -> Void) -> String? {
      var photo = StudioPhoto()
      change(&photo)
      return photo.problem
    }
    func check(_ name: String, _ low: Float, _ high: Float, _ set: (inout StudioPhoto, Float) -> Void) {
      for value in [low, high] { XCTAssertNil(problem { set(&$0, value) }, "\(name) \(value)") }
      for value in [low - max(abs(low) * 1e-3, 1e-3), high + max(abs(high) * 1e-3, 1e-3), .nan] { XCTAssertNotNil(problem { set(&$0, value) }, "\(name) \(value)") }
    }
    check("fStop", 0.7, 64) { $0.fStop = $1 }
    check("catsEye", 0, 1) { $0.catsEye = $1 }
    check("glare", 0, 1) { $0.glare = $1 }
    check("contrast", 0.5, 2) { $0.contrast = $1 }
    check("whiteBalance", 1500, 25000) { $0.whiteBalance = $1 }
    check("distortion", -0.3, 0.15) { $0.distortion = $1 }
    check("tilt x", -1.56, 1.56) { $0.tilt.x = $1 }
    check("tilt y", -1.56, 1.56) { $0.tilt.y = $1 }
    check("squeeze", 1, 4) { $0.squeeze = $1 }
    check("readout", 0, 0.25) { $0.readout = $1 }
    check("vignette", 0, 4) { $0.vignette = $1 }
    check("fringes", 0, 0.02) { $0.fringes = $1 }
    check("grain", 100, 409_600) { $0.grain = $1 }
    for blades in [0, 3, 16] { XCTAssertNil(problem { $0.blades = blades }) }
    for blades in [-1, 1, 2, 17] { XCTAssertNotNil(problem { $0.blades = blades }) }
  }
}
