import XCTest
import simd

@testable import MetalGraphicsMachines
@testable import MetalGraphicsRendering

/// The smoke of tyres as it is drawn.
final class SmokeGPUTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws {
    stage = try SurfaceStage()
    look()
  }
  /// At the origin from 3 m in front of it: 64 pixels are a metre there.
  private func look(from distance: Float = 3) { stage.camera = OrbitCamera(target: .zero, distance: distance, yaw: 0, pitch: 0) }

  private func traces(_ puffs: [SmokePuff], place: simd_float4x4 = matrix_identity_float4x4, seconds: Float = 1) -> RoadTraces {
    RoadTraces(trail: SkidTrail(corners: 1), marks: 0, smoke: puffs, seconds: puffs.isEmpty ? 0 : seconds, place: place)
  }
  private let ball = SmokePuff(ball: [0, 0, 0, 0.5], depth: 6)
  /// A dark wall behind the origin, and a small red cube before it.
  private func scene(_ smoke: [SmokePuff], wall: Bool = true, material: SceneMaterial? = nil, place: simd_float4x4 = matrix_identity_float4x4) -> RenderScene {
    var objects = [SceneObject(shape: .cube, transform: .init(position: [-0.2, 0, 0.8], scale: .init(repeating: 0.2)), material: .init(baseColor: [0.6, 0.05, 0.05], roughness: 0.8))]
    if wall { objects.append(SceneObject(shape: .cube, transform: .init(position: [0, 0, -1], scale: [6, 6, 0.1]), material: material ?? .init(baseColor: [0.03, 0.03, 0.03], roughness: 0.9))) }
    var scene = RenderScene(objects: objects, lights: [SceneLight(kind: .directional, direction: [0.3, 0.6, 1], intensity: 2)])
    // Also without smoke: with traces, the viewport shades as the studio does, in the classic mode too.
    scene.traces = [traces(smoke, place: place)]
    return scene
  }
  private func check(_ bare: Picture, _ smoky: Picture, _ mode: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertGreaterThan(smoky.mean(100..<112, 74..<86).x, bare.mean(100..<112, 74..<86).x + 0.25, "\(mode): the middle", file: file, line: line)
    XCTAssertEqual(smoky.mean(80..<85, 77..<83).x, bare.mean(80..<85, 77..<83).x, accuracy: 0.03, "\(mode): the cube before it", file: file, line: line)
    XCTAssertEqual(smoky.mean(170..<190, 70..<90).x, bare.mean(170..<190, 70..<90).x, accuracy: 0.025, "\(mode): beside it", file: file, line: line)
  }

  func testItHidesWhatIsBehindAndNotWhatIsBeforeIt() throws {
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let bare = try stage.picture(scene([]), mode, samples: 24), smoky = try stage.picture(scene([ball]), mode, samples: 24, name: "ball \(mode)")
      check(bare, smoky, "\(mode)")
      // Before nothing at all, too.
      let empty = try stage.picture(scene([], wall: false), mode, samples: 8), open = try stage.picture(scene([ball], wall: false), mode, samples: 8, name: "open \(mode)")
      XCTAssertGreaterThan(open.difference(empty), 0.004, "\(mode)")
    }
  }
  /// A scene with relief is traced and not drawn.
  func testItIsThereWhereTheViewportIsTraced() throws {
    stage.gpu.reliefPolicy = .still
    var finish = SurfacePreset.sandCast.finish()
    finish.relief = finish.relief ?? MaterialRelief(depth: 0.001, level: 0, detail: 0.0004)
    var rough = try SceneMaterial(finish)
    rough.baseColor = [0.03, 0.03, 0.03]
    let bare = try stage.picture(scene([], material: rough)), smoky = try stage.picture(scene([ball], material: rough), name: "relief")
    XCTAssertEqual(stage.gpu.backend, "traced")
    XCTAssertGreaterThan(smoky.mean(100..<112, 74..<86).x, bare.mean(100..<112, 74..<86).x + 0.2)
    XCTAssertEqual(smoky.mean(80..<85, 77..<83).x, bare.mean(80..<85, 77..<83).x, accuracy: 0.03)
  }
  func testTheViewportAndARenderShowTheSame() throws {
    let live = try stage.picture(scene([ball])), traced = try stage.picture(scene([ball]), .pathTraced, samples: 32)
    let a = live.mean(100..<112, 74..<86), b = traced.mean(100..<112, 74..<86)
    XCTAssertLessThan(simd_reduce_max(abs(SIMD3(a.x, a.y, a.z) - SIMD3(b.x, b.y, b.z))), 0.06)
  }
  func testItLiesInTheVehiclesPlaceAndChangesNothingWhenGone() throws {
    let place = SceneTransform(position: [0.5, 0, 0], rotation: [0, 90, 0], scale: .init(repeating: 2)).matrix
    // The same ball, seen from the vehicle's ground: half as large, and at its origin less what it was moved.
    let its = place.inverse * SIMD4<Float>(0, 0, 0, 1)
    let small = SmokePuff(ball: [its.x, its.y, its.z, 0.25], depth: 6)
    XCTAssertLessThan(try stage.picture(scene([small], place: place)).difference(stage.picture(scene([ball]))), 0.001)
    var none = scene([])
    let bare = try stage.picture(none)
    none.traces = []
    XCTAssertEqual(try stage.picture(none), bare)
  }
  /// From within it, and with some behind the camera and at the edges, the pixels it is worked out for are enough.
  func testNoneIsCutOff() throws {
    var veil = SmokeVeil()
    let puffs = (0..<40).map { i in SmokePuff(ball: [Float(i % 8) * 0.4 - 1.4, Float(i / 8) * 0.3 - 0.6, sin(Float(i)) * 0.5, 0.25], depth: 0.6) }
    veil.take([traces(puffs)])
    XCTAssertEqual(veil.puffs, 40)
    XCTAssertEqual(veil.groups, 3)
    XCTAssertEqual(veil.rows.count, 3 + 40)
    XCTAssertEqual(simd_distance(veil.ball(17), puffs[17].ball), 0, accuracy: 1e-3)
    for (i, p) in puffs.enumerated() {
      let b = veil.rows[i / 16]
      XCTAssertLessThanOrEqual(simd_distance(SIMD3(b.x, b.y, b.z), SIMD3(p.ball.x, p.ball.y, p.ball.z)) + p.ball.w, b.w + 1e-5)
    }
    let size = SIMD2(200, 160), vp = stage.camera.viewProjection(aspect: 200 / 160)
    veil.take([traces([ball])])
    let w = veil.window(vp, size)
    XCTAssertEqual(Float(w.x), 100 - 39, accuracy: 6)
    XCTAssertEqual(Float(w.z), 78, accuracy: 12)
    look(from: 0.3)
    XCTAssertEqual(veil.window(stage.camera.viewProjection(aspect: 200 / 160), size), [0, 0, 200, 160])
    let bare = try stage.picture(scene([])), within = try stage.picture(scene([ball]), name: "within")
    for (x, y) in [(2, 2), (190, 2), (2, 150), (190, 150), (150, 80)] {
      XCTAssertGreaterThan(within.mean(x..<x + 6, y..<y + 6).y, bare.mean(x..<x + 6, y..<y + 6).y + 0.05, "\(x) \(y)")
    }
  }

  /// A burnout: the smoke of two tyres that circle on the spot and burn `watts` each.
  private func burnout(_ watts: Float, at tick: Int = 600) -> [SmokePuff] {
    var puffs = [SmokePuff]()
    TyreSmoke.puffs(at: tick, corners: 2, scuffs: { t, c in
      let a = Float(t) / 120 * 0.8, r = Float(1.8) + 1.4 * Float(c), ahead = SIMD2<Float>(-sin(a), cos(a))
      return Scuff(at: [r * cos(a), 0, r * sin(a)], burns: watts, ahead: ahead, slides: ahead * 15)
    }, into: &puffs)
    return puffs
  }
  /// Tiles of the drawn viewport leave out the puffs that none of their rays could meet. The traced viewport has no tiles.
  func testTilesLeaveOutNothingThatShows() throws {
    stage.gpu.reliefPolicy = .still
    let puffs = burnout(8000)
    XCTAssertGreaterThan(puffs.count, 100)
    var finish = SurfacePreset.sandCast.finish()
    finish.relief = finish.relief ?? MaterialRelief(depth: 0.001, level: 0, detail: 0.0004)
    /// Nothing but smoke in the picture; what is far below it decides how it is made.
    func picture(_ material: SceneMaterial, _ name: String) throws -> Picture {
      var scene = RenderScene(objects: [SceneObject(shape: .cube, transform: .init(position: [0, -100, 0], scale: .init(repeating: 0.2)), material: material)])
      scene.traces = [traces(puffs)]
      return try stage.picture(scene, name: name)
    }
    for projection in [CameraProjection.perspective, .orthographic] {
      for distance in [Float(1.5), 9] {
        stage.camera = OrbitCamera(target: [0.5, 0.8, 0.5], distance: distance, yaw: 0.9, pitch: 0.3)
        stage.camera.projection = projection
        let drawn = try picture(.init(), "tiles \(projection) \(distance) drawn")
        XCTAssertNotEqual(stage.gpu.backend, "traced")
        let traced = try picture(SceneMaterial(finish), "tiles \(projection) \(distance) traced")
        XCTAssertEqual(stage.gpu.backend, "traced")
        XCTAssertLessThan(drawn.difference(traced), 0.0005, "\(projection) from \(distance) m")
        XCTAssertGreaterThan(drawn.mean(0..<200, 0..<160).x, 0.118, "\(projection) from \(distance) m: there is smoke")
      }
    }
  }

  /// Not a check but a measurement, with the path of a file in `MEASURE`: ms of the GPU per frame at 1920 by 1080, without and with smoke.
  func testMeasuresWhatSmokeCosts() throws {
    guard let path = ProcessInfo.processInfo.environment["MEASURE"] else { throw XCTSkip("set MEASURE to a file") }
    let floor = SceneObject(shape: .plane, transform: .init(scale: [200, 1, 200]), material: .init(baseColor: [0.2, 0.2, 0.2], roughness: 0.9))
    let puffs = burnout(8000)
    var lines = ["\(puffs.count) puffs"]
    for mode in [StudioMode.realtime, .pathTraced] {
      stage.options.studio.mode = mode
      for (name, distance) in [("a burnout from 8 m", Float(8)), ("from within", 1.5)] {
        stage.size = [1920, 1080]
        var times = [[Double]](repeating: [], count: 2)
        for i in 0..<160 {
          stage.camera = OrbitCamera(target: [0, 0.8, 0], distance: distance, yaw: 0.5 + Float(i) * 0.001, pitch: 0.2)
          var scene = RenderScene(objects: [floor])
          scene.traces = [traces(i % 2 == 0 ? [] : puffs)]
          _ = try stage.frame(scene)
          Thread.sleep(forTimeInterval: 0.001)
          if i >= 40, let ms = stage.gpu.lastGPUTimeMilliseconds { times[i % 2].append(ms) }
        }
        // The faster frames: the GPU slows its clock between some.
        let m = times.map { $0.sorted()[$0.count / 4] }
        lines.append(String(format: "%@, %@: %.3f ms bare, %.3f with smoke, %.3f more", "\(mode)", name, m[0], m[1], m[1] - m[0]))
        stage.size = [960, 540]
        var scene = RenderScene(objects: [floor])
        scene.traces = [traces(puffs)]
        _ = try stage.picture(scene, mode, samples: 32, name: "\(name) \(mode)")
      }
    }
    try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
  }

  // MARK: Fire

  private let flame = SmokePuff(ball: [0, 0, 0, 0.3], depth: 0, glow: 2)
  /// The most any channel of any pixel got darker.
  private func darkened(_ bare: Picture, _ lit: Picture) -> Float {
    var most: Float = 0
    for y in 0..<bare.size.y { for x in 0..<bare.size.x { most = max(most, simd_reduce_max(bare[x, y] - lit[x, y])) } }
    return most
  }

  func testFireBrightensAndNeverDarkensAndHidesBehindWhatStandsBeforeIt() throws {
    var middles = [SIMD3<Float>]()
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      for wall in [true, false] {
        let bare = try stage.picture(scene([], wall: wall), mode, samples: 64), lit = try stage.picture(scene([flame], wall: wall), mode, samples: 64, name: "fire \(mode) \(wall)")
        let before = bare.mean(100..<112, 74..<86), after = lit.mean(100..<112, 74..<86), more = after - before
        print("MEASURE fire \(mode) wall \(wall): middle \(before) to \(after), darkest change \(darkened(bare, lit))")
        XCTAssertGreaterThan(more.x, 0.2, "\(mode)")
        XCTAssertGreaterThan(more.x, more.z + 0.05, "\(mode): red more than blue")
        XCTAssertLessThanOrEqual(darkened(bare, lit), 2.5 / 255, "\(mode) wall \(wall)")
        XCTAssertEqual(lit.mean(80..<85, 77..<83).x, bare.mean(80..<85, 77..<83).x, accuracy: 0.03, "\(mode): the cube before it")
        XCTAssertEqual(lit.mean(170..<190, 70..<90).x, bare.mean(170..<190, 70..<90).x, accuracy: 0.025, "\(mode): beside it")
        if wall { middles.append(after) }
      }
    }
    XCTAssertLessThan(simd_reduce_max(abs(middles[1] - middles[2])), 0.08, "viewport and path tracer")
    XCTAssertLessThan(simd_reduce_max(abs(middles[0] - middles[2])), 0.08, "classic viewport and path tracer")
  }

  /// Nothing but fire before the empty sky, as in `testTilesLeaveOutNothingThatShows`: what is far below decides how the viewport is made.
  func testAFaintFireShowsTooAndAlikeInBothViewports() throws {
    stage.gpu.reliefPolicy = .still
    var finish = SurfacePreset.sandCast.finish()
    finish.relief = finish.relief ?? MaterialRelief(depth: 0.001, level: 0, detail: 0.0004)
    let rough = try SceneMaterial(finish)
    func picture(_ material: SceneMaterial, _ glow: Float, _ name: String) throws -> Picture {
      var scene = RenderScene(objects: [SceneObject(shape: .cube, transform: .init(position: [0, -100, 0], scale: .init(repeating: 0.2)), material: material)])
      scene.traces = [traces(glow > 0 ? [SmokePuff(ball: [0, 0, 0, 0.3], depth: 0, glow: glow)] : [SmokePuff(ball: [0, 50, 0, 0.1], depth: 1)])]
      return try stage.picture(scene, name: name)
    }
    for glow in [Float(0.15), 2] {
      let drawnBare = try picture(.init(), 0, "sky"), drawn = try picture(.init(), glow, "fire drawn \(glow)")
      XCTAssertNotEqual(stage.gpu.backend, "traced")
      let bare = try picture(rough, 0, "sky traced"), traced = try picture(rough, glow, "fire traced \(glow)")
      XCTAssertEqual(stage.gpu.backend, "traced")
      let a = drawn.mean(94..<106, 74..<86), b = traced.mean(94..<106, 74..<86)
      print("MEASURE fire glow \(glow) on the sky: drawn viewport \(drawnBare.mean(94..<106, 74..<86)) to \(a), traced \(bare.mean(94..<106, 74..<86)) to \(b)")
      XCTAssertGreaterThan(a.x, drawnBare.mean(94..<106, 74..<86).x + 0.01)
      XCTAssertLessThan(simd_reduce_max(abs(a - b)), 0.08, "glow \(glow)")
      XCTAssertLessThanOrEqual(darkened(bare, traced), 2.5 / 255)
    }
  }

  func testSmokeAndFireTogetherShowBoth() throws {
    let smoke = SmokePuff(ball: [0, 0, 0, 0.5], depth: 1.5)
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let smoky = try stage.picture(scene([smoke]), mode, samples: 48), fired = try stage.picture(scene([flame]), mode, samples: 48)
      let both = try stage.picture(scene([smoke, flame]), mode, samples: 48, name: "both \(mode)")
      let s = smoky.mean(100..<112, 74..<86), f = fired.mean(100..<112, 74..<86), b = both.mean(100..<112, 74..<86)
      print("MEASURE \(mode): smoke \(s), fire \(f), both \(b)")
      XCTAssertGreaterThan(b.x, s.x + 0.1, "\(mode): the fire in the smoke")
      XCTAssertGreaterThan(b.z, f.z + 0.1, "\(mode): the smoke around the fire")
    }
  }

  /// Flames of a car are a few centimetres: the drawn viewport's tiles must not lose them.
  func testASmallFlameIsNotLost() throws {
    let small = SmokePuff(ball: [0.3, 0.2, 0, 0.04], depth: 0, glow: 3)
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let bare = try stage.picture(scene([]), mode, samples: 32), lit = try stage.picture(scene([small]), mode, samples: 32)
      XCTAssertGreaterThan(lit.mean(118..<121, 66..<69).x, bare.mean(118..<121, 66..<69).x + 0.15, "\(mode)")
    }
  }
}
