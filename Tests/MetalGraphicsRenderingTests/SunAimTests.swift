import Metal
import MetalGraphicsEffects
import MetalGraphicsHair
import XCTest
import simd

@testable import MetalGraphicsMachines
@testable import MetalGraphicsRendering

/// The rays of a still aim at the sun in a picture of the sky. After a few samples it shows what very many would come to that meet the sun by chance.
final class SunAimTests: XCTestCase {
  private static let side = SkyPictureTests.sunSide
  private var stage: SurfaceStage!

  override func setUpWithError() throws {
    stage = try SurfaceStage()
    stage.size = [640, 400]
    // Towards the sun, down to where a mirror on the ground shows it.
    stage.camera = OrbitCamera(target: .zero, distance: 1.2, yaw: 50 * .pi / 180 + .pi, pitch: 38 * .pi / 180)
  }

  /// The sky of `SkyPictureTests`, as finely as pictures of real skies have it, with a sun of its own: whatever is that bright and less than 4 degrees from its middle.
  static func sky(_ bright: SIMD3<Float>, _ isSun: (SIMD3<Float>) -> Bool) throws -> SceneImage {
    let width = 4096, height = 2048, level = normalize(SIMD3(side.x, 0, side.z))
    func pixel(_ c: SIMD3<Float>) -> SIMD4<UInt16> { SIMD4(Float16(c.x).bitPattern, Float16(c.y).bitPattern, Float16(c.z).bitPattern, Float16(1).bitPattern) }
    func way(_ x: Float, _ y: Float) -> SIMD3<Float> {
      let across = 2 * .pi * (x / Float(width) - 0.5), down = .pi * y / Float(height)
      return [sin(down) * cos(across), cos(down), sin(down) * sin(across)]
    }
    var pixels = [SIMD4<UInt16>]()
    pixels.reserveCapacity(width * height)
    let middle = SIMD2(Int(Float(width) * (0.5 + 40 / 360)), Int(Float(height) * 52 / 180))
    for y in 0..<height {
      // Each row is one colour, but for the sun.
      let up = way(0, Float(y) + 0.5).y, plain = SkyPictureTests.clear((1 - up * up).squareRoot() * -level + [0, up, 0])
      pixels += [SIMD4<UInt16>](repeating: pixel(plain), count: width)
      guard abs(y - middle.y) < 46 else { continue }
      for x in middle.x - 60..<middle.x + 60 {
        // A small sun covers part of a pixel at its edge.
        var part: Float = 0
        for i in 0..<16 where isSun(way(Float(x) + (Float(i % 4) + 0.5) / 4, Float(y) + (Float(i / 4) + 0.5) / 4)) { part += 1 / 16 }
        if part > 0 { pixels[y * width + x] = pixel(plain + part * bright) }
      }
    }
    return try SceneImage(width: width, height: height, pixels: pixels.withUnsafeBytes { Data($0) })
  }

  private func ground(_ color: Float = 0.5, metallic: Float = 0, roughness: Float, at height: Float = 0) -> SceneObject {
    var ground = SceneObject(shape: .plane, transform: .init(position: [0, height, 0], scale: [60, 1, 60]), color: SIMD3(repeating: color))
    (ground.material.roughness, ground.material.metallic) = (roughness, metallic)
    return ground
  }
  private var grounds: [(String, SceneObject)] {
    [("matt", ground(roughness: 0.93)), ("half rough", ground(roughness: 0.5)), ("like a mirror", ground(0.9, metallic: 1, roughness: 0.1))]
  }

  /// The mean light of a still, and its grain: how far off a pixel is, as a part of that. Two stills with random numbers of their own tell.
  private func light(_ scene: RenderScene, aimed: Bool = true, samples: Int) throws -> (mean: SIMD3<Float>, grain: Float) {
    stage.gpu.aimsAtTheSun = aimed
    var sum = SIMD3<Double>.zero, off = 0.0, first = [SIMD4<Float>]()
    for still in 0..<2 {
      // Only other random numbers start a still again. Another way to meet the sun would go on with the last one.
      stage.options.studio.seed += 1
      _ = try stage.picture(scene, .pathTraced, samples: samples)
      let pixels = UnsafeBufferPointer(start: try XCTUnwrap(stage.gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self), count: stage.size.x * stage.size.y)
      for (i, p) in pixels.enumerated() {
        sum += SIMD3(Double(p.x), Double(p.y), Double(p.z))
        if still == 1 { off += Double((p.y - first[i].y) * (p.y - first[i].y)) }
      }
      first = Array(pixels)
    }
    let count = Double(first.count), mean = sum / (2 * count)
    return (SIMD3<Float>(mean), Float((off / (2 * count)).squareRoot() / mean.y))
  }
  private func check(_ what: String, _ scene: RenderScene, by chance: Int, _ few: Int, file: StaticString = #filePath, line: UInt = #line) throws {
    let many = try light(scene, aimed: false, samples: chance), aimed = try light(scene, samples: few), off = aimed.mean / many.mean
    print("MEASURED sun | \(what) | by chance, 2 × \(chance) samples: \(many.mean.y), grain \(many.grain) | aimed, 2 × \(few): \(aimed.mean.y), grain \(aimed.grain) | \(off)")
    for i in 0..<3 { XCTAssertEqual(off[i], 1, accuracy: 0.02, "\(what), colour \(i)", file: file, line: line) }
  }

  /// A sun as small as the real one is as clean as a lamp in the scene, and as bright. By chance, one ray in 80,000 finds it. So is one that gives a fiftieth of the
  /// light, which is too faint to be a lamp in the viewport: many pictures cut the sun off at such a brightness.
  func testASmallSunIsAsCleanAsALamp() throws {
    // Half a degree wide. A picture holds no more than 65,504.
    let r = Float.pi / 720, size = 2 * .pi * (1 - cos(r)), plain = StudioWorld(image: try Self.sky(.zero) { _ in false })
    // From the side, where a mirror does not show the sun: a lamp is not to be seen in it.
    stage.camera = OrbitCamera(target: .zero, distance: 1.2, yaw: 0, pitch: 1.2)
    for (which, bright, better) in [("bright", 50_000, 5), ("faint", 400, 3)] as [(String, Float, Float)] {
      let sunny = StudioWorld(image: try Self.sky(SIMD3(repeating: bright)) { simd_distance($0, Self.side) < 2 * sin(r / 2) })
      for (what, ground) in grounds {
        var scene = RenderScene(objects: [ground], lights: [SceneLight(kind: .directional, direction: Self.side, color: .one, intensity: bright * size)])
        scene.world = plain
        let lamp = try light(scene, samples: 64)
        (scene.lights, scene.world) = ([], sunny)
        let aimed = try light(scene, samples: 64), chance = try light(scene, aimed: false, samples: 64)
        print("MEASURED small sun | \(which), \(what) | a lamp: \(lamp.mean.y), grain \(lamp.grain) | aimed: \(aimed.mean.y), grain \(aimed.grain) | by chance: \(chance.mean.y), grain \(chance.grain)")
        for i in 0..<3 { XCTAssertEqual(aimed.mean[i] / lamp.mean[i], 1, accuracy: 0.01, "\(which), \(what), colour \(i)") }
        XCTAssertLessThan(aimed.grain, lamp.grain * 1.2, "\(which), \(what)")
        if what == "matt" { XCTAssertLessThan(aimed.grain * better, chance.grain, which) }
      }
    }
  }

  /// Nothing of the sun is lost and nothing is counted twice, in its light and in a shadow. It is six degrees wide here, so that chance finds it, and half of it is
  /// behind a cloud: how often to aim at which part of it matters.
  func testTheLightIsWhatVeryManySamplesComeTo() throws {
    let edge = normalize(cross(Self.side, [0.3, 1, 0]))
    let sky = try Self.sky([1000, 900, 750]) { simd_distance($0, Self.side) < 0.0523 && dot($0, edge) > 0 }
    let plate = SceneObject(shape: .cube, transform: .init(position: Self.side * (1.5 / Self.side.y), scale: [2.4, 0.01, 2.4]), color: SIMD3(repeating: 0.5)), usual = stage.gpu.softestGlint
    for (what, ground) in grounds {
      for (place, objects) in [("in light", [ground]), ("in shadow", [ground, plate])] {
        var scene = RenderScene(objects: objects, lights: [])
        scene.world = StudioWorld(image: sky)
        // A mirror throws the sun onto the plate above it, softer than it is. `GlintTests` are about that.
        stage.gpu.softestGlint = what == "like a mirror" && place == "in shadow" ? 0 : usual
        try check("\(what), \(place)", scene, by: 128, 16)
      }
    }
    stage.gpu.softestGlint = usual
    // A sky that is turned and made brighter takes the sun along.
    var scene = RenderScene(objects: [ground(roughness: 0.5), SceneObject(shape: .cube, transform: .init(position: [0.2, 0.1, 0], scale: .init(repeating: 0.2)), color: SIMD3(repeating: 0.6))], lights: [])
    scene.world = StudioWorld(image: sky, strength: 1.7, rotation: 100)
    try check("turned and brighter", scene, by: 128, 16)
  }

  /// So it is where light goes into things: hair, skin and wax, smoke, soot, and what is behind a puff of smoke.
  func testHairSkinAndSmoke() throws {
    let r = Float(0.0523), sky = StudioWorld(image: try Self.sky([1000, 900, 750]) { simd_distance($0, Self.side) < r })
    func scene(_ objects: [SceneObject]) -> RenderScene {
      var scene = RenderScene(objects: objects, lights: [])
      scene.world = sky
      return scene
    }
    stage.camera = OrbitCamera(target: [0, 0.1, 0], distance: 0.42, yaw: 0.6, pitch: 0.4)
    var hairy = scene([ground(roughness: 0.8)])
    hairy.hair = [SceneHair(strands: try .ball(hairs: 20_000, centre: [0, 0.12, 0]), look: .blond)]
    try check("hair", hairy, by: 64, 16)

    let balls = try [SurfacePreset.skin, .wax, .wool, .clearCoat].enumerated().map { i, preset in
      SceneObject(shape: .sphere, transform: .init(position: [Float(i % 2) * 0.2 - 0.1, 0.1, Float(i / 2) * 0.2 - 0.1], scale: .init(repeating: 0.2)), material: try SceneMaterial(preset.finish(wear: 0.3, dust: 0.2)))
    }
    try check("skin, wax, wool and varnish", scene([ground(roughness: 0.8)] + balls), by: 64, 16)

    stage.camera = OrbitCamera(target: .zero, distance: 1.7, yaw: 0.6, pitch: 0.4)
    let box = try AirBox(bottom: -1, size: [2, 2, 2], cell: 1 / 32), low = ground(roughness: 0.8, at: -1)
    var smoky = scene([low]), sooty = scene([low]), behind = scene([ground(roughness: 0.8)])
    smoky.smoke = [SceneSmoke(id: UUID(), volume: try AirVolume(box, on: stage.device) { max(0, 1 - simd_length_squared($0) / 0.64) * 6 }, look: SmokeLook(color: .init(repeating: 0.9)))]
    try check("smoke", smoky, by: 64, 16)

    let hot = try AirVolume(box, on: stage.device, density: { 0.3 * max(0, 1 - simd_length(SIMD2($0.x, $0.z)) / 0.6) }) { [900, simd_length(SIMD2($0.x, $0.z)) < 0.5 ? 0.15 : 0, 0] }
    sooty.smoke = [SceneSmoke(id: UUID(), volume: hot, look: SmokeLook(color: .init(repeating: 0.5)), fire: FireLook(brightness: 0.01))]
    stage.camera = OrbitCamera(target: [-0.7, -1, -0.6], distance: 1.6, yaw: 0.6, pitch: 1)
    try check("soot", sooty, by: 64, 16)

    behind.traces = [RoadTraces(trail: SkidTrail(corners: 1), marks: 0, smoke: [SmokePuff(ball: [0, 0.6, 0, 0.6], depth: 2)], seconds: 1, place: matrix_identity_float4x4)]
    stage.camera = OrbitCamera(target: SIMD3(Self.side.x, 0, Self.side.z) * (-0.6 / Self.side.y), distance: 0.5, yaw: 0, pitch: 1.5)
    try check("behind a puff", behind, by: 64, 16)
  }

  /// So it is behind clear glass, which bends light and bends it back: on a matt ground and on a mirror, and in a scene with anything that has a shader of its own.
  func testThroughClearGlass() throws {
    let sky = StudioWorld(image: try Self.sky([1000, 900, 750]) { simd_distance($0, Self.side) < 0.0523 })
    var clear = SceneMaterial(baseColor: [0.9, 0.97, 0.94], roughness: 0.05)
    clear.transmission = 1
    let pane = SceneObject(shape: .cube, transform: .init(position: Self.side * (1.5 / Self.side.y), rotation: [10, 0, 15], scale: [3, 0.02, 3]), material: clear)
    func scene(_ objects: [SceneObject]) -> RenderScene {
      var scene = RenderScene(objects: objects + [pane], lights: [])
      scene.world = sky
      return scene
    }
    for (what, ground) in grounds where what != "half rough" { try check("\(what), behind glass", scene([ground]), by: 128, 16) }

    stage.camera = OrbitCamera(target: [0, 0.1, 0], distance: 0.42, yaw: 0.6, pitch: 0.4)
    var hairy = scene([ground(roughness: 0.8)])
    hairy.hair = [SceneHair(strands: try .ball(hairs: 20_000, centre: [0, 0.12, 0]), look: .blond)]
    try check("hair behind glass", hairy, by: 64, 16)
    let balls = try [SurfacePreset.grainedLeather, .sandCast].enumerated().map { i, preset in
      SceneObject(shape: .sphere, transform: .init(position: [Float(i) * 0.2 - 0.1, 0.1, 0], scale: .init(repeating: 0.2)), material: try SceneMaterial(preset.finish()))
    }
    try check("relief behind glass", scene([ground(roughness: 0.8)] + balls), by: 64, 16)

    stage.camera = OrbitCamera(target: .zero, distance: 1.7, yaw: 0.6, pitch: 0.4)
    let box = try AirBox(bottom: -1, size: [2, 2, 2], cell: 1 / 32)
    var smoky = scene([ground(roughness: 0.8, at: -1)]), sooty = smoky
    smoky.smoke = [SceneSmoke(id: UUID(), volume: try AirVolume(box, on: stage.device) { max(0, 1 - simd_length_squared($0) / 0.64) * 6 }, look: SmokeLook(color: .init(repeating: 0.9)))]
    try check("smoke behind glass", smoky, by: 64, 16)
    let hot = try AirVolume(box, on: stage.device, density: { 0.3 * max(0, 1 - simd_length(SIMD2($0.x, $0.z)) / 0.6) }) { [900, simd_length(SIMD2($0.x, $0.z)) < 0.5 ? 0.15 : 0, 0] }
    sooty.smoke = [SceneSmoke(id: UUID(), volume: hot, look: SmokeLook(color: .init(repeating: 0.5)), fire: FireLook(brightness: 0.01))]
    stage.camera = OrbitCamera(target: [-0.7, -1, -0.6], distance: 1.6, yaw: 0.6, pitch: 1)
    try check("soot behind glass", sooty, by: 64, 16)
  }

  /// A picture without a sun has nothing to aim at, and a still of it takes no random numbers for that: it is the same to the bit.
  func testAPictureWithoutASunStaysAsItWas() throws {
    var scene = RenderScene(objects: [ground(roughness: 0.5)], lights: [])
    scene.world = StudioWorld(image: try SkyPictureTests.picture(SkyPictureTests.evening))
    var stills = [Data]()
    for aimed in [false, true] {
      stage.gpu.aimsAtTheSun = aimed
      // Another scene in between starts the still again.
      _ = try stage.picture(RenderScene(objects: [], lights: []), .pathTraced)
      _ = try stage.picture(scene, .pathTraced, samples: 4)
      stills.append(Data(bytes: try XCTUnwrap(stage.gpu.linearBuffer).contents(), count: stage.size.x * stage.size.y * 16))
    }
    XCTAssertEqual(stills[0], stills[1])
  }
}
