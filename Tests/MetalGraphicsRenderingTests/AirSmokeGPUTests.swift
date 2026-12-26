import Foundation
import Metal
import MetalGraphicsEffects
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Smoke that the air carries, in pictures: against what is known about light in smoke, and the viewport against the path tracer.
final class AirSmokeGPUTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws {
    stage = try SurfaceStage()
    stage.size = [160, 120]
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0)
  }
  override func tearDown() { stage = nil }

  /// What a scene needs at least, too far away and small to matter.
  private let speck = SceneObject(shape: .cube, transform: .init(position: [0, 0, -60], scale: .init(repeating: 0.01)), color: [0.5, 0.5, 0.5])
  private let night = StudioWorld(image: nil, strength: 0)
  private let sun = SceneLight(kind: .directional, direction: [1, 0, 0], intensity: 3)

  private func smoke(_ color: Float = 0.9, cell: Float = 1 / 32, _ density: (SIMD3<Float>) -> Float) throws -> SceneSmoke {
    let box = try AirBox(bottom: -1, size: [2, 2, 2], cell: cell)
    return SceneSmoke(id: UUID(), volume: try AirVolume(box, on: stage.device, density: density), look: SmokeLook(color: .init(repeating: color)))
  }
  /// A ball that is thinner towards its edge.
  private func ball(_ density: Float, _ color: Float = 0.9, at middle: SIMD3<Float> = .zero, radius: Float = 0.7) throws -> SceneSmoke {
    try smoke(color) { max(0, 1 - simd_distance_squared($0, middle) / (radius * radius)) * density }
  }
  private func scene(_ smoke: [SceneSmoke], _ objects: [SceneObject] = [], lights: [SceneLight] = [], world: StudioWorld? = nil) -> RenderScene {
    var scene = RenderScene(objects: objects + [speck], lights: lights)
    scene.world = world ?? night
    scene.smoke = smoke
    return scene
  }
  /// The mean light of a part of the last path traced picture.
  private func light(_ x: Range<Int>, _ y: Range<Int>) throws -> Float {
    let p = try XCTUnwrap(stage.gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self)
    var sum = 0.0
    for j in y { for i in x { sum += Double(p[j * stage.size.x + i].y) } }
    return Float(sum / Double(x.count * y.count))
  }
  /// The same from what the viewport shows.
  private func light(_ picture: Picture, _ x: Range<Int>, _ y: Range<Int>) -> Float {
    var sum: Float = 0
    for j in y { for i in x { sum += linear(picture[i, j].y) } }
    return sum / Float(x.count * y.count)
  }
  private func linear(_ shown: Float) -> Float {
    let l = shown <= 0.04045 ? shown / 12.92 : pow((shown + 0.055) / 1.055, 2.4)
    return l / max(1 - l, 1e-3)
  }

  /// Smoke is drawn in a scene with nothing else in it, too, as beside something too small to see.
  func testSmokeNeedsNoObjects() throws {
    let puff = try ball(1.5)
    for mode in [StudioMode.realtime, .pathTraced] {
      let beside = scene([puff], lights: [sun])
      var alone = beside
      alone.objects = []
      let right = try stage.picture(beside, mode, samples: 16), shown = try stage.picture(alone, mode, samples: 16)
      XCTAssertGreaterThan(right.mean(60..<100, 40..<80).y, 0.05, "\(mode)")
      XCTAssertEqual(shown, right, "\(mode)")
    }
  }

  // MARK: Light on its way through smoke

  /// Half a metre of soot lets as much light through as Beer's law says: 8.7 m² of it are taken away by each gram.
  func testASlabTakesAsMuchLightAsBeersLaw() throws {
    stage.camera.projection = .orthographic
    let x = 40..<120, y = 30..<90
    for depth in [0.1, 0.5, 1, 2, 3] as [Float] {
      let slab = try smoke(0) { abs($0.z) < 0.25 ? depth / 0.5 / 8.7 : 0 }
      _ = try stage.picture(scene([slab], world: HairTracingTests.evenWorld()), .pathTraced, samples: 200)
      let traced = try light(x, y), right = exp(-depth)
      XCTAssertEqual(traced / right, 1, accuracy: 0.01, "path tracer, \(depth) deep")
      // The viewport shows no sky, so here a wall shines.
      var wall = SceneObject(shape: .cube, transform: .init(position: [0, 0, -2], scale: [9, 9, 0.1]), color: .zero)
      (wall.material.emission, wall.material.emissionStrength) = ([1, 1, 1], 1)
      let bare = light(try stage.picture(scene([], [wall])), x, y), shown = light(try stage.picture(scene([slab], [wall])), x, y)
      // A step of the 255 that a picture has is so much light at this brightness.
      let step = (linear(sqrt(right) / 1.4 + 1 / 255) - linear(sqrt(right) / 1.4)) / bare
      XCTAssertEqual(shown / bare, right, accuracy: 0.01 * right + step, "viewport, \(depth) deep")
      print("MEASURED slab \(depth): right \(right), traced \(traced), shown \(shown / bare)")
    }
  }

  /// White smoke throws on all light that it takes. Where the same light comes from everywhere, nobody can see it, however dense it is.
  func testWhiteSmokeInEvenLightCannotBeSeen() throws {
    let world = try HairTracingTests.evenWorld()
    var wall = SceneObject(shape: .cube, transform: .init(position: [0, 0, -2], scale: [9, 9, 0.1]), color: .zero)
    (wall.material.emission, wall.material.emissionStrength) = ([1, 1, 1], 1)
    for density in [0.2, 1, 4, 16] as [Float] {
      let white = try ball(density, 1)
      _ = try stage.picture(scene([white], world: world), .pathTraced, samples: 32)
      XCTAssertEqual(try light(40..<120, 20..<100), 1, accuracy: 0.01, "path tracer, \(density) g/m³")
      let shown = try stage.picture(scene([white], [wall], world: world))
      // Light of 1 is 187.5 of 255 in the picture.
      for y in stride(from: 4, to: 116, by: 8) { for x in stride(from: 4, to: 156, by: 8) {
        XCTAssertEqual(shown[x, y].y * 255, 187.5, accuracy: 2, "viewport, \(density) g/m³ at \(x), \(y)")
      } }
    }
  }

  // MARK: The viewport against the path tracer

  /// What a ball of smoke throws on of the sun beside it, and of a sky: from thin to so dense that light passes 12 grains on its way in.
  func testTheViewportMatchesThePathTracer() throws {
    let y = 50..<70, parts = [50..<58, 58..<68, 68..<92, 92..<102, 102..<110]
    var off = [Float]()
    for sky in [false, true] {
      let world = sky ? StudioWorld(image: nil, strength: 1) : night, lights = sky ? [] : [sun]
      for density in [0.1, 0.5, 2] as [Float] {
        // Only what is thrown on: less the picture with smoke that throws nothing on.
        func thrown(_ mode: StudioMode, _ color: Float) throws -> [Float] {
          let black = try stage.picture(scene([ball(density, 0)], lights: lights, world: world), mode, samples: 100)
          let less = try parts.map { mode == .pathTraced ? try light($0, y) : light(black, $0, y) }
          let bright = try stage.picture(scene([ball(density, color)], lights: lights, world: world), mode, samples: 100, name: "air-\(sky)-\(density)-\(color)-\(mode)")
          return try zip(parts.map { mode == .pathTraced ? try light($0, y) : light(bright, $0, y) }, less).map { $0 - $1 }
        }
        for color in [0.9, 0.5] as [Float] {
          let traced = try thrown(.pathTraced, color), shown = try thrown(.realtime, color)
          // Away from the sun, in the dark, a few hundredths more or less do not show.
          for (t, s) in zip(traced, shown) {
            XCTAssertEqual(s, t, accuracy: 0.1 * t + 0.012, "\(sky ? "sky" : "sun") \(density) g/m³, colour \(color)")
            if t > 0.05 { off.append(abs(s / t - 1)) }
          }
        }
      }
    }
    let mean = off.reduce(0, +) / Float(off.count)
    print("MEASURED viewport against path tracer: off by \(mean) on average, at most \(off.max()!)")
    XCTAssertLessThan(mean, 0.05)
  }

  /// The same under pictures of a sky. Few rays of a still find the sun in the clear one, so half a ball is compared with half a ball.
  func testAPictureOfTheSkyLightsItAsInAStill() throws {
    let y = 30..<90, parts = [50..<80, 80..<110]
    for (what, sky, samples) in [("evening", SkyPictureTests.evening, 64), ("clear", SkyPictureTests.clear, 768)] as [(String, SkyPictureTests.Sky, Int)] {
      let world = StudioWorld(image: try SkyPictureTests.picture(sky))
      for density in [0.5, 2] as [Float] {
        func thrown(_ mode: StudioMode) throws -> [Float] {
          // Smoke that throws nothing on shows what is behind it, as much as gets through.
          let less = try stage.picture(scene([ball(density, 0)], world: world), mode, samples: 32)
          let behind = try parts.map { mode == .pathTraced ? try light($0, y) : light(less, $0, y) }
          let bright = try stage.picture(scene([ball(density, 0.9)], world: world), mode, samples: samples, name: "air-\(what)-\(density)-\(mode)")
          return try zip(parts.map { mode == .pathTraced ? try light($0, y) : light(bright, $0, y) }, behind).map { $0 - $1 }
        }
        let traced = try thrown(.pathTraced), shown = try thrown(.realtime)
        print("MEASURED smoke under \(what), \(density) g/m³: traced \(traced), shown \(shown), \(zip(shown, traced).map { $0 / $1 })")
        for (t, s) in zip(traced, shown) { XCTAssertEqual(s / t, 1, accuracy: 0.1, "\(what), \(density) g/m³") }
      }
    }
  }

  /// Smoke before a ball hides it and smoke behind it does not, and the ground is darker where the smoke's shadow falls.
  func testItStandsAmongThings() throws {
    stage.camera = OrbitCamera(target: [0, -0.2, 0], distance: 4, yaw: 0, pitch: 0.35)
    let red = SceneObject(shape: .sphere, transform: .init(scale: .init(repeating: 0.5)), color: [0.8, 0.05, 0.05])
    let floor = SceneObject(shape: .plane, transform: .init(position: [0, -0.9, 0], scale: [8, 1, 8]), color: [0.5, 0.5, 0.5])
    let above = SceneLight(kind: .directional, direction: [0, 1, 0.001], intensity: 3)
    func sees(_ smoke: [SceneSmoke], _ mode: StudioMode, _ name: String) throws -> Picture {
      try stage.picture(scene(smoke, [red, floor], lights: [above]), mode, samples: 60, name: "air-\(name)-\(mode)")
    }
    var shadows = [Float]()
    let x = 97..<104, y = 80..<85
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let bare = try sees([], mode, "bare")
      let before = try sees([ball(12, 0.9, at: [0, 0, 0.6], radius: 0.35)], mode, "before")
      let behind = try sees([ball(12, 0.9, at: [0, 0, -0.6], radius: 0.35)], mode, "behind")
      func red(_ p: Picture) -> Float { let c = p.mean(76..<84, 50..<56); return c.x - c.y }
      XCTAssertGreaterThan(red(bare), 0.2, "\(mode)")
      XCTAssertLessThan(red(before), 0.3 * red(bare), "\(mode)")
      XCTAssertEqual(red(behind), red(bare), accuracy: 0.05, "\(mode)")
      // A thin cloud to the side, up in the air: its shadow on the ground.
      let cloud = try sees([ball(0.8, 0.5, at: [0.6, 0.4, 0], radius: 0.4)], mode, "cloud")
      if mode == .pathTraced { continue }
      shadows.append(light(cloud, x, y) / light(bare, x, y))
      XCTAssertLessThan(shadows.last!, 0.9, "\(mode)")
    }
    _ = try sees([], .pathTraced, "bare")
    let lit = try light(x, y)
    _ = try sees([ball(0.8, 0.5, at: [0.6, 0.4, 0], radius: 0.4)], .pathTraced, "cloud")
    let traced = try light(x, y) / lit
    print("MEASURED shadow: viewport \(shadows), path tracer \(traced)")
    for shadow in shadows { XCTAssertEqual(shadow, traced, accuracy: 0.08) }
  }

  // MARK: What it is drawn with

  func testItsLightIsWorkedOutOnlyWhenSomethingChanged() throws {
    let cloud = try ball(1), box = SceneObject(shape: .cube, transform: .init(position: [0, -0.9, 0]), color: [0.5, 0.5, 0.5])
    var now = scene([cloud], [box], lights: [sun])
    func draws(_ what: String, _ times: Int) throws {
      let before = stage.gpu.smokeLightings
      for _ in 0..<3 { _ = try stage.picture(now) }
      XCTAssertEqual(stage.gpu.smokeLightings - before, times, what)
    }
    try draws("the first pictures", 1)
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.6, pitch: 0)
    try draws("another view", 0)
    now.smoke = [SceneSmoke(id: cloud.id, volume: try ball(2).volume, look: cloud.look)]
    try draws("other smoke", 1)
    now.lights[0].intensity = 1
    try draws("another lamp", 1)
    now.objects[0].transform.position.x = 0.4
    try draws("a thing that moved", 1)
    now.smoke[0].look.color = [0.2, 0.2, 0.2]
    try draws("another colour", 1)
    now.smoke = []
    try draws("no smoke", 0)
  }

  /// The object that a volume belongs to hides it, and a scene with nothing else in it still shows it.
  func testHidingItsObjectHidesIt() throws {
    var cloud = try ball(4), effect = speck
    effect.effect = .smoke
    cloud.id = effect.id
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      stage.options.hidden = []
      var now = RenderScene(objects: [effect], lights: [sun])
      now.world = night
      let bare = try stage.picture(now, mode, samples: 24)
      now.smoke = [cloud]
      let smoky = try stage.picture(now, mode, samples: 24, name: "air-alone-\(mode)")
      XCTAssertGreaterThan(smoky.mean(84..<100, 50..<70).y, bare.mean(84..<100, 50..<70).y + 0.1, "\(mode)")
      stage.options.hidden = [effect.id]
      XCTAssertEqual(try stage.picture(now, mode, samples: 24), bare, "\(mode)")
    }
  }

  /// Its place is an effect's object: where that stands, no cube is drawn.
  func testAnEffectsObjectIsNotDrawn() throws {
    var cube = SceneObject(shape: .cube, color: [0.8, 0.2, 0.2])
    let floor = SceneObject(shape: .plane, transform: .init(position: [0, -0.9, 0], scale: [8, 1, 8]), color: [0.5, 0.5, 0.5])
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let bare = try stage.picture(RenderScene(objects: [floor], lights: [sun]), mode, samples: 8)
      cube.effect = nil
      XCTAssertGreaterThan(try stage.picture(RenderScene(objects: [floor, cube], lights: [sun]), mode, samples: 8).difference(bare), 0.01, "\(mode)")
      cube.effect = .smoke
      XCTAssertLessThan(try stage.picture(RenderScene(objects: [floor, cube], lights: [sun]), mode, samples: 8).difference(bare), 0.001, "\(mode)")
    }
  }

  /// Nor is it in the way of a click: what stands behind it is taken.
  func testAClickGoesThroughAnEffectsObject() throws {
    var near = SceneObject(shape: .sphere), wall = SceneObject(shape: .cube)
    wall.transform.position.z = -2
    let size = SIMD2<Float>(160, 120)
    func hits() throws -> (picked: UUID?, through: [UUID]) {
      let scene = RenderScene(objects: [near, wall])
      return (stage.camera.pick(at: size / 2, viewportSize: size, scene: scene),
              try stage.gpu.selectThrough(scene: scene, camera: stage.camera, viewportSize: size, from: size / 2, to: size / 2))
    }
    var found = try hits()
    XCTAssertEqual(found.picked, near.id)
    XCTAssertEqual(found.through, [near.id, wall.id])
    near.effect = .smoke
    found = try hits()
    XCTAssertEqual(found.picked, wall.id)
    XCTAssertEqual(found.through, [wall.id])
  }

  /// Beside the things that bring shaders of their own: relief, hair, the denoiser, a layered finish and the smoke of tyres' shader.
  func testItIsDrawnBesideEverythingElse() throws {
    var cloud = try ball(3, at: [0.4, 0, 0.5], radius: 0.4)
    cloud.look.color = [0.1, 0.9, 0.1]
    let x = 88..<104, y = 52..<68
    stage.gpu.reliefPolicy = .still
    let lights = [SceneLight(kind: .directional, direction: [0.5, 0.6, 1], intensity: 3)]
    func shows(_ what: String, _ object: SceneObject?, hair: [SceneHair] = [], modes: [StudioMode] = [.realtime, .pathTraced]) throws {
      for mode in modes {
        // So dense that it looks the same whatever is behind it.
        let alone = try stage.picture(scene([cloud], lights: lights), mode, samples: 16)
        var now = scene([], object.map { [$0] } ?? [], lights: lights)
        now.hair = hair
        let bare = try stage.picture(now, mode, samples: 16)
        now.smoke = [cloud]
        let smoky = try stage.picture(now, mode, samples: 16, name: "air-\(what)-\(mode)")
        XCTAssertLessThan(simd_reduce_max(abs(smoky.mean(x, y) - alone.mean(x, y))), 0.04, "\(what) in \(mode)")
        XCTAssertGreaterThan(simd_reduce_max(abs(smoky.mean(x, y) - bare.mean(x, y))), 0.05, "\(what) in \(mode)")
        XCTAssertLessThan(simd_reduce_max(abs(smoky.mean(62..<68, 56..<64) - bare.mean(62..<68, 56..<64))), 0.03, "\(what) in \(mode), beside it")
      }
    }
    let size = SceneTransform(scale: .init(repeating: 0.9))
    try shows("relief", SceneObject(shape: .sphere, transform: size, material: SceneMaterial(ReliefTests.pebbles(20, depth: 0.004))))
    try shows("layers", SceneObject(shape: .sphere, transform: size, material: SceneMaterial(SurfacePreset.brushed.finish(wear: 0.4, dust: 0.3))))
    try shows("hair", nil, hair: [SceneHair(strands: try .ball(hairs: 1500))], modes: [.pathTraced])
    stage.options.studio.denoise = true
    try shows("denoiser", SceneObject(shape: .sphere, transform: size, color: [0.5, 0.1, 0.1]), modes: [.pathTraced])
  }

  func testSeveralCloudsAreDrawnTogether() throws {
    let left = try ball(3, at: [-0.5, 0, 0], radius: 0.3), right = try ball(3, at: [0.5, 0, 0], radius: 0.3)
    let sun = SceneLight(kind: .directional, direction: [0, 0, 1], intensity: 3)
    for mode in [StudioMode.realtime, .pathTraced] {
      let both = try stage.picture(scene([left, right], lights: [sun]), mode, samples: 60, name: "air-two-\(mode)")
      let one = try stage.picture(scene([left], lights: [sun]), mode, samples: 60)
      XCTAssertEqual(both.mean(54..<62, 56..<64).y, one.mean(54..<62, 56..<64).y, accuracy: 0.03, "\(mode)")
      XCTAssertEqual(both.mean(98..<106, 56..<64).y, both.mean(54..<62, 56..<64).y, accuracy: 0.03, "\(mode)")
      XCTAssertGreaterThan(both.mean(98..<106, 56..<64).y, one.mean(98..<106, 56..<64).y + 0.2, "\(mode)")
    }
  }

  // MARK: In a file

  func testAnEffectIsSavedAndItsSmokeIsNot() throws {
    var object = SceneObject(shape: .cube, color: [0.5, 0.5, 0.5])
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("effect-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    func version() throws -> Int { try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["version"] as? Int) }
    try RenderScene(objects: [object]).save(to: file)
    XCTAssertLessThan(try version(), 6, "older apps still open scenes without effects")
    object.effect = .smoke
    try object.effect?.set("wind", "wind", .vector([2, 0, 1]))
    var now = RenderScene(objects: [object])
    now.smoke = [try ball(1)]
    try now.save(to: file)
    XCTAssertEqual(try version(), 6)
    let loaded = try RenderScene.load(from: file)
    XCTAssertEqual(loaded.objects.first?.effect, object.effect)
    XCTAssertEqual(loaded.smoke, [])
    let text = try String(contentsOf: file, encoding: .utf8)
    try text.replacingOccurrences(of: "turbulence", with: "nonsense").write(to: file, atomically: true, encoding: .utf8)
    XCTAssertThrowsError(try RenderScene.load(from: file))
  }

  func testWhatBurnsAndStirsIsSaved() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("marks-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var objects = (0..<3).map { _ in SceneObject(shape: .cube, color: [0.5, 0.5, 0.5]) }
    objects[0].air = SceneAirMark(burns: true)
    objects[1].air = SceneAirMark(stirs: false)
    try RenderScene(objects: objects).save(to: file)
    let version = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["version"] as? Int)
    XCTAssertEqual(version, 9, "older apps say that the file is too new, and do not drop the marks")
    XCTAssertEqual(try RenderScene.load(from: file).objects.map(\.air), objects.map(\.air))
  }
}
