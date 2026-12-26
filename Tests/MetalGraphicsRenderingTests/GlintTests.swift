import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// The light that polished things and clear glass throw onto others in a still. Rays that left something rough used to meet the sun and small lamps in them only by
/// chance, and each one that did made a bright dot. Now there are none, the light is as much as it was, and all else is the same to the bit.
final class GlintTests: XCTestCase {
  private var stage: SurfaceStage!

  override func setUpWithError() throws {
    stage = try SurfaceStage()
    // 576,000 pixels.
    stage.size = [960, 600]
    stage.camera = OrbitCamera(target: [0, 0.28, 0.1], distance: 3.1, yaw: 0.2, pitch: 0.3)
  }

  /// A clear sky with a sun that is so many degrees wide. However wide, it gives as much light.
  private func sky(sun degrees: Float) throws -> StudioWorld {
    let r = degrees * .pi / 360
    return StudioWorld(image: try SunAimTests.sky(SIMD3(4, 3.6, 3) / (2 * .pi * (1 - cos(r)))) { simd_distance($0, SkyPictureTests.sunSide) < 2 * sin(r / 2) })
  }
  private func thing(_ shape: SceneShape, _ at: SIMD3<Float>, _ size: SIMD3<Float>, _ material: SceneMaterial, turn: Float = 0) -> SceneObject {
    SceneObject(shape: shape, transform: .init(position: at, rotation: [0, turn, 0], scale: size), material: material)
  }
  private func look(_ color: SIMD3<Float>, _ roughness: Float, metallic: Float = 0, clear: Float? = nil) -> SceneMaterial {
    var look = SceneMaterial(baseColor: color, roughness: roughness, metallic: metallic)
    look.transmission = clear
    return look
  }
  private var floor: SceneObject { thing(.plane, .zero, [60, 1, 60], look(.init(repeating: 0.5), 0.85)) }
  private var chrome: SceneMaterial { look(.init(repeating: 0.95), 0.05, metallic: 1) }
  /// Chrome, varnish and brushed metal beside leather and skin.
  private func polished() throws -> [SceneObject] {
    func finish(_ preset: SurfacePreset) throws -> SceneMaterial { try SceneMaterial(preset.finish()) }
    return try [
      floor, thing(.sphere, [-0.95, 0.35, -0.2], .init(repeating: 0.7), finish(.chrome)), thing(.sphere, [-0.1, 0.35, -0.3], .init(repeating: 0.7), finish(.clearCoat)),
      thing(.cube, [0.75, 0.3, -0.3], [0.5, 0.6, 0.5], finish(.brushed), turn: -15), thing(.sphere, [0.45, 0.2, 0.55], .init(repeating: 0.4), finish(.leather)),
      thing(.sphere, [-0.45, 0.16, 0.6], .init(repeating: 0.32), finish(.skin)),
    ]
  }
  private var glass: [SceneObject] {
    [
      floor, thing(.sphere, [-0.95, 0.35, -0.1], .init(repeating: 0.7), look([0.97, 0.98, 0.98], 0.03, clear: 1)), thing(.cube, [0.05, 0.4, -0.2], [0.7, 0.8, 0.02], look([0.96, 0.98, 0.97], 0.03, clear: 1), turn: 30),
      thing(.cube, [0.85, 0.2, 0.1], .init(repeating: 0.4), look([0.7, 0.9, 0.8], 0.03, clear: 1), turn: -20),
    ]
  }
  /// A mirror that throws the sun onto the floor before it.
  private var mirror: [SceneObject] { [floor, thing(.cube, [0.1, 0.35, -0.5], [0.9, 0.7, 0.02], chrome, turn: 40)] }
  /// A floor of half rough metal, in which a ball of chrome is seen, and the sun in that.
  private var halfRough: [SceneObject] {
    [
      thing(.plane, .zero, [60, 1, 60], look([0.8, 0.78, 0.75], 0.3, metallic: 1)), thing(.sphere, [-0.6, 0.35, -0.2], .init(repeating: 0.7), chrome),
      thing(.cube, [0.4, 0.3, -0.2], .init(repeating: 0.6), look([0.75, 0.3, 0.2], 0.7), turn: 25),
    ]
  }
  private func scene(_ objects: [SceneObject], _ world: StudioWorld? = nil, lights: [SceneLight] = []) -> RenderScene {
    var scene = RenderScene(objects: objects, lights: lights)
    scene.world = world
    return scene
  }

  /// How bright each pixel of a still is. With `chance`, light of a lamp in something polished is only met by chance.
  private func still(_ scene: RenderScene, chance: Bool = false, samples: Int) throws -> [Float] {
    let usual = stage.gpu.softestGlint
    defer { stage.gpu.softestGlint = usual }
    if chance { stage.gpu.softestGlint = 0 }
    // Only other random numbers start a still again.
    stage.options.studio.seed += 1
    _ = try stage.picture(scene, .pathTraced, samples: samples)
    return try pixels().map { 0.2126 * $0.x + 0.7152 * $0.y + 0.0722 * $0.z }
  }
  private func pixels() throws -> UnsafeBufferPointer<SIMD4<Float>> {
    UnsafeBufferPointer(start: try XCTUnwrap(stage.gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self), count: stage.size.x * stage.size.y)
  }
  /// The pixels that are more than twice as bright as all but one of those around them.
  private func bright(_ p: [Float]) -> Set<Int> {
    let across = stage.size.x
    var all = Set<Int>()
    for y in 1..<stage.size.y - 1 {
      for k in y * across + 1..<(y + 1) * across - 1 where p[k] > 2 * min(p[k - 1], p[k + 1]) + 0.1 {
        let around = [k - across - 1, k - across, k - across + 1, k - 1, k + 1, k + across - 1, k + across, k + across + 1].map { p[$0] }.sorted()
        if p[k] > 2 * around[6] + 0.1 { all.insert(k) }
      }
    }
    return all
  }
  /// The dots in a still. What two stills with random numbers of their own both have is the sun itself, seen in something polished.
  private func dots(_ scene: RenderScene, chance: Bool = false, samples: Int) throws -> Int {
    let one = try bright(still(scene, chance: chance, samples: samples)), other = try bright(still(scene, chance: chance, samples: samples))
    return max(one.subtracting(other).count, other.subtracting(one).count)
  }

  func testThereAreNoDots() throws {
    let sunny = try sky(sun: 0.53)
    var small = SceneLight(kind: .area, direction: [-0.4, -0.8, -0.4], position: [1.2, 2, 1.2], intensity: 14)
    small.size = [0.1, 0.1]
    // The more samples a still takes, the more lamps count as wide, but a sun as small as ours never does.
    let scenes = try [
      ("polished things", scene(polished(), sunny), 256), ("clear glass", scene(glass, sunny), 256), ("a mirror", scene(mirror, sunny), 1024), ("a half rough floor", scene(halfRough, sunny), 256),
      ("polished things under small lamps", scene(polished(), lights: [SceneLight(kind: .directional, direction: [-0.5, 0.9, 0.6], intensity: 2.2), small]), 256),
    ]
    for (what, scene, samples) in scenes {
      let count = try dots(scene, samples: samples)
      print("MEASURED glints | \(what) | \(count) dots after \(samples) samples")
      XCTAssertLessThanOrEqual(count, 5, what)
    }
    let before = try dots(scenes[0].1, chance: true, samples: 256)
    print("MEASURED glints | \(scenes[0].0), by chance | \(before) dots after 256 samples")
    XCTAssertGreaterThan(before, 50, "This scene shows no dots any more.")
  }

  /// Around the polished things the floor gets the light that it gets by chance after very many samples. A sun six degrees wide gives it that many a hundred times sooner.
  func testTheFloorGetsAsMuchLight() throws {
    let scene = scene(try polished(), try sky(sun: 6)), across = stage.size.x, size = 24
    // All is black but for the floor, which shines.
    var shining = self.scene(scene.objects)
    for i in shining.objects.indices { shining.objects[i].material = SceneMaterial(baseColor: .zero, roughness: 1, emission: i == 0 ? .one : .zero, emissionStrength: 10) }
    let isFloor = try still(shining, samples: 1).map { $0 > 5 }
    var many = [Float](repeating: 0, count: isFloor.count)
    for _ in 0..<2 { many = try zip(many, still(scene, chance: true, samples: 512)).map { $0 + $1 / 2 } }
    let now = try still(scene, samples: 256)
    var off = [(Float, SIMD2<Int>)]()
    for y in stride(from: 0, to: stage.size.y, by: size) {
      for x in stride(from: 0, to: across, by: size) {
        let block = (0..<size * size).map { (y + $0 / size) * across + x + $0 % size }
        guard block.allSatisfy({ isFloor[$0] }) else { continue }
        off.append((block.reduce(0) { $0 + now[$1] } / block.reduce(0) { $0 + many[$1] } - 1, [x, y]))
      }
    }
    let worst = try XCTUnwrap(off.max { abs($0.0) < abs($1.0) })
    print("MEASURED glints | \(off.count) blocks of floor, the light of the worst is off by \(worst.0 * 100)% at \(worst.1)")
    XCTAssertGreaterThan(off.count, 300)
    XCTAssertLessThan(abs(worst.0), 0.05)
  }

  /// Of a wide lamp a mirror throws as much light as by chance. Rays that aim at the lamp and rays that meet it have to share it, and which finds what changes with
  /// the samples.
  func testWideLampsAreNotCountedTwice() throws {
    stage.size = [320, 200]
    stage.camera = OrbitCamera(target: [0, 0, 1.9], distance: 2.2, yaw: 0, pitch: 1.2)
    let mirror = thing(.cube, [0, 1.2, -0.2], [2.4, 2.4, 0.02], chrome)
    for width: Float in [0.6, 1, 2] {
      // It faces the mirror. The floor in sight is behind it and only gets what the mirror throws.
      var lamp = SceneLight(kind: .area, direction: [0, 0, -1], position: [0, 1.1, 0.7], intensity: 20)
      lamp.size = [width, width]
      let scene = scene([floor, mirror], lights: [lamp]), many = try still(scene, chance: true, samples: 1024).reduce(0, +)
      for samples in [16, 64, 256] {
        let part = try (0..<3).reduce(0) { sum, _ in try sum + still(scene, samples: samples).reduce(0, +) } / 3 / many
        print("MEASURED glints | a lamp \(width) m wide, \(samples) samples | a mirror throws \(part) of its light")
        XCTAssertEqual(part, 1, accuracy: 0.012, "\(width) m, \(samples) samples")
      }
    }
  }

  /// The light that a mirror throws is softer than it is, and the more samples a still takes the less so.
  func testManySamplesComeCloseToHowItIs() throws {
    let scene = scene(mirror, try sky(sun: 6))
    var many = [Float](repeating: 0, count: stage.size.x * stage.size.y)
    for _ in 0..<2 { many = try zip(many, still(scene, chance: true, samples: 512)).map { $0 + $1 / 2 } }
    func off(_ p: [Float]) -> Float {
      // By blocks, as the grain of a few samples would cover it.
      let size = 20
      var sum: Float = 0
      for y in stride(from: 0, to: stage.size.y, by: size) {
        for x in stride(from: 0, to: stage.size.x, by: size) { sum += abs((0..<size * size).reduce(0) { $0 + p[(y + $1 / size) * stage.size.x + x + $1 % size] - many[(y + $1 / size) * stage.size.x + x + $1 % size] }) }
      }
      return sum / many.reduce(0, +)
    }
    let few = try still(scene, samples: 16), lots = try still(scene, samples: 1024)
    print("MEASURED glints | a mirror's light is off by \(off(few) * 100)% after 16 samples, \(off(lots) * 100)% after 1024; all of it \(few.reduce(0, +) / many.reduce(0, +)), \(lots.reduce(0, +) / many.reduce(0, +))")
    XCTAssertLessThan(off(lots), off(few) * 0.8)
    XCTAssertEqual(lots.reduce(0, +) / many.reduce(0, +), 1, accuracy: 0.01)
  }

  /// Scenes without anything polished, and what the camera sees in mirrors, are the same to the bit.
  func testAllElseStaysAsItWas() throws {
    let sunny = try sky(sun: 0.53), lamp = [SceneLight(kind: .directional, direction: [-0.5, 0.9, 0.6], intensity: 2.2)]
    let matt = [floor, thing(.sphere, [-0.95, 0.35, -0.2], .init(repeating: 0.7), look([0.7, 0.3, 0.2], 0.55)), thing(.sphere, [0.8, 0.3, 0.3], .init(repeating: 0.6), look(.init(repeating: 0.8), 0.55, metallic: 1))]
    let mirrors = [thing(.sphere, [-0.4, 0.35, 0], .init(repeating: 0.7), chrome), thing(.sphere, [0.4, 0.35, 0.1], .init(repeating: 0.7), chrome)]
    for (what, scene) in [("matt things in the sun", scene(matt, sunny)), ("matt things under a lamp", scene(matt, lights: lamp)), ("mirrors in the sun", scene(mirrors, sunny)), ("mirrors under a lamp", scene(mirrors, lights: lamp))] {
      var stills = [[SIMD4<Float>]]()
      for softness in [0, stage.gpu.softestGlint] {
        let usual = stage.gpu.softestGlint
        defer { stage.gpu.softestGlint = usual }
        stage.gpu.softestGlint = softness
        // Another scene in between starts the still again, with the same random numbers.
        _ = try stage.picture(RenderScene(objects: [], lights: []), .pathTraced)
        _ = try stage.picture(scene, .pathTraced, samples: 16)
        stills.append(Array(try pixels()))
      }
      guard stills[0] != stills[1] else { continue }
      let off: [Float] = zip(stills[0], stills[1]).filter { $0 != $1 }.map { simd_reduce_max(abs($0 - $1)) / max(simd_reduce_max($0), 1e-6) }
      XCTFail("\(what): \(off.count) pixels differ, the most by \((off.max() ?? 0) * 100)%")
    }
  }
}
