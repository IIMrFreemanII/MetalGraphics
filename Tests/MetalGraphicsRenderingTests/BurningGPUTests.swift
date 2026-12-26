import Foundation
import Metal
import MetalGraphicsEffects
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Things that burn in pictures: char, ash and glow on their skin, the light of coals, embers, and hot air that bends what is seen through it.
final class BurningGPUTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws {
    stage = try SurfaceStage()
    stage.size = [160, 120]
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.5, pitch: 0.4)
  }
  override func tearDown() { stage = nil }

  private let block: SceneObject = {
    var o = SceneObject(shape: .cube, transform: .init(scale: .init(repeating: 0.6)), color: [0.6, 0.5, 0.4])
    o.material.roughness = 0.9
    return o
  }()
  private func skin(_ object: SceneObject) throws -> BurningSkin {
    let corners = (0..<8).map { object.transform.scale * (SIMD3(Float($0 & 1), Float($0 >> 1 & 1), Float($0 >> 2)) - 0.5) }
    return try BurningSkin(SolidField(positions: corners, indices: [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5], cell: 0.02))
  }
  /// The block, all of its skin alike: thousands of kelvins, how far it has charred, kilograms of char that have burnt off a square metre, and the part of the wood that is gone.
  private func burning(_ skin: BurningSkin, _ state: SIMD4<Float>, embers: [(at: SIMD3<Float>, heat: Float, speed: SIMD3<Float>)] = []) throws -> SceneSmoke {
    let volume = try AirVolume(AirBox(bottom: -1, size: [2, 2, 2], cell: 1 / 32), on: stage.device, density: { _ in 0 }, fire: { _ in .zero }, skins: .init(repeating: state, count: skin.points.count), embers: embers)
    return SceneSmoke(id: UUID(), volume: volume, fire: FireLook(shimmer: 0), burning: [AirBurning(id: block.id, skin: skin)])
  }
  private let speck = SceneObject(shape: .cube, transform: .init(position: [0, 0, -60], scale: .init(repeating: 0.01)), color: [0.5, 0.5, 0.5])
  private func scene(_ smoke: [SceneSmoke], _ objects: [SceneObject], lamp: Bool = false) -> RenderScene {
    var scene = RenderScene(objects: objects + [speck], lights: lamp ? [SceneLight(kind: .point, position: [1.2, 1.6, 2.4], color: [1, 1, 1], intensity: 6, range: 100)] : [])
    scene.world = StudioWorld(image: nil, strength: 0)
    scene.smoke = smoke
    return scene
  }
  private func light(_ scene: RenderScene, _ mode: StudioMode, _ x: Range<Int>, _ y: Range<Int>, samples: Int = 100, name: String? = nil) throws -> SIMD3<Float> {
    let picture = try stage.picture(scene, mode, samples: samples, name: name)
    var sum = SIMD3<Double>.zero
    func linear(_ s: Float) -> Double {
      let l = Double(s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4))
      return l / max(1 - l, 1e-3)
    }
    let p = stage.gpu.linearBuffer?.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    for j in y { for i in x {
      if mode == .pathTraced, let p { let c = p[j * stage.size.x + i]; sum += SIMD3(Double(c.x), Double(c.y), Double(c.z)) }
      else { let c = picture[i, j]; sum += SIMD3(linear(c.x), linear(c.y), linear(c.z)) }
    } }
    return SIMD3<Float>(sum / Double(x.count * y.count))
  }
  /// The light of a black body, as `testGlowingSootIsAsBrightAsPlancksLawSays` checks it.
  private func glowing(_ kelvins: Float) -> SIMD3<Float> {
    let over = max(kelvins - 1480, 0) / 1000, r = exp(15.7784 - 22752.1 / kelvins)
    return [r, exp(16.8297 - 26458 / kelvins), r * over * (0.12 + 0.251 * over)]
  }

  func testWoodCharsAndTurnsToAsh() throws {
    let skin = try skin(block), x = 62..<98, y = 44..<76
    var plain = try stage.picture(scene([], [block], lamp: true)).bytes
    XCTAssertEqual(try stage.picture(scene([burning(skin, [0.293, 0, 0, 0])], [block], lamp: true)).bytes, plain, "what has not burnt looks as it did")
    plain = []
    var seen = [String: Float]()
    for (name, state) in [("fresh", [0.293, 0, 0, 0]), ("brown", [0.4, 0.12, 0, 0]), ("char", [0.5, 1, 0, 0.3]), ("ash", [0.5, 1, 0.6, 1])] as [(String, SIMD4<Float>)] {
      let s = scene([try burning(skin, state)], [block], lamp: true), view = try light(s, .realtime, x, y, name: "burnt-\(name)-view"), path = try light(s, .pathTraced, x, y, name: "burnt-\(name)-path")
      print("MEASURED \(name): viewport \(view), path tracer \(path)")
      XCTAssertEqual(view.y / path.y, 1, accuracy: 0.12, name)
      seen[name] = path.y
    }
    XCTAssertLessThan(seen["brown"]!, 0.7 * seen["fresh"]!)
    XCTAssertLessThan(seen["char"]!, 0.2 * seen["fresh"]!)
    XCTAssertGreaterThan(seen["ash"]!, 3 * seen["char"]!)
  }

  /// Char that is so hot gives off what a black body does, more of it from its cracks.
  func testCharGlowsByItsHeat() throws {
    let skin = try skin(block), x = 62..<98, y = 44..<76
    for kelvins in [1000, 1200, 1400] as [Float] {
      let s = scene([try burning(skin, [kelvins / 1000, 1, 0, 0.3])], [block]), right = 0.9 * VolumeUniform.dusk * glowing(kelvins)
      let view = try light(s, .realtime, x, y, name: "glow-\(Int(kelvins))-view"), path = try light(s, .pathTraced, x, y, name: "glow-\(Int(kelvins))-path")
      print("MEASURED \(kelvins) K: black body \(right), viewport \(view), path tracer \(path)")
      XCTAssertEqual(path.x / right.x, 1, accuracy: 0.25, "\(kelvins) K")
      if path.x < 3 { XCTAssertEqual(view.x / path.x, 1, accuracy: 0.1, "\(kelvins) K") }
    }
  }

  /// The viewport has a ball of light for coals; the path tracer finds their glow by itself.
  func testCoalsLightTheGround() throws {
    var ground = SceneObject(shape: .plane, transform: .init(position: [0, -0.31, 0], scale: [12, 1, 12]), color: [0.7, 0.7, 0.7])
    ground.material.roughness = 0.9
    let skin = try skin(block), kelvins: Float = 1250, smoke = try burning(skin, [kelvins / 1000, 1, 0, 0.3])
    // What Skin.metal sums up.
    let all = try XCTUnwrap(smoke.volume.embers).contents().assumingMemoryBound(to: SIMD4<Float>.self)
    all[0] = [0, 0, 0, 0.35]
    let shine = glowing(kelvins), mean = shine.sum() / 3
    all[1] = SIMD4(skin.area * shine, skin.area * mean * mean)
    for (n, (x, y)) in [(20..<40, 60..<80), (120..<140, 80..<100), (60..<90, 100..<115)].enumerated() {
      let view = try light(scene([smoke], [block, ground]), .realtime, x, y, name: "coals-view"), path = try light(scene([smoke], [block, ground]), .pathTraced, x, y, samples: 400, name: "coals-path")
      print("MEASURED ground \(n): viewport \(view), path tracer \(path)")
      XCTAssertGreaterThan(path.x, 0.003)
      XCTAssertEqual(view.x / path.x, 1, accuracy: 0.25, "ground \(n)")
    }
  }

  /// An ember is as bright as it is hot, from near and far, still or in flight, and hidden behind things.
  func testEmbersAreAsBrightAsTheirHeat() throws {
    let skin = try skin(block), heat: Float = 1250
    // Three quarters of a circle whose radius is an ember's millimetre.
    let right = 0.9 * VolumeUniform.dusk * glowing(heat).x * 0.75 * .pi * 1e-6
    for (name, distance, speed) in [("near", 2, .zero), ("far", 6, .zero), ("in flight", 2, [0, 12, 0])] as [(String, Float, SIMD3<Float>)] {
      stage.camera = OrbitCamera(target: .zero, distance: distance, yaw: 0, pitch: 0)
      let pixel = 2 * distance * tan(.pi / 8) / Float(stage.size.y), s = scene([try burning(skin, [0.293, 0, 0, 0], embers: [([0, 0.005, 0], heat / 1000, speed)])], [])
      for mode in [StudioMode.realtime, .pathTraced] {
        let whole = try light(s, mode, 0..<160, 0..<120, samples: 200, name: "ember-\(name)-\(mode)") - (mode == .realtime ? try light(scene([], []), mode, 0..<160, 0..<120) : .zero)
        let got = whole.x * Float(160 * 120) * pixel * pixel
        print("MEASURED ember \(name), \(mode): \(got / right) of what it should be")
        // The viewport has one ray for a pixel.
        XCTAssertEqual(got / right, 1, accuracy: mode == .realtime ? 0.35 : 0.1, "\(name), \(mode)")
      }
    }
    stage.camera = OrbitCamera(target: .zero, distance: 2, yaw: 0, pitch: 0)
    let behind = scene([try burning(skin, [0.293, 0, 0, 0], embers: [([0, 0, -0.5], heat / 1000, .zero)])], [block])
    XCTAssertEqual(try light(behind, .pathTraced, 0..<160, 0..<120, samples: 20).x, 0)
  }

  /// Sparks from a source in air where nothing burns and there is no smoke, thrown by the solver: they are there in both pictures, as bright in one as in the other.
  func testSparksShowWithoutFireAndSmoke() throws {
    let solver = try AirSolver(AirBox(bottom: -1, size: [2, 2, 2], cell: 1 / 32), on: stage.device)
    let source = AirSource(shape: .sphere(radius: 0.02), position: [0, 0, 0], sparks: AirSparks(rate: 4800, speed: 4))
    for tick in 1...12 { try solver.step(sources: tick <= 5 ? [source] : []) }
    XCTAssertEqual(try solver.state().embers, 200)
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0)
    let s = scene([SceneSmoke(id: UUID(), volume: try solver.volume(), fire: FireLook(shimmer: 0))], [])
    let view = try light(s, .realtime, 0..<160, 0..<120, name: "sparks-view"), path = try light(s, .pathTraced, 0..<160, 0..<120, samples: 200, name: "sparks-path")
    print("MEASURED sparks: viewport \(view), path tracer \(path)")
    XCTAssertGreaterThan(path.x, 0.01)
    XCTAssertGreaterThan(path.x, path.z)
    // A pixel of the viewport that is white says no more than that.
    XCTAssertGreaterThan(view.x, 0.01)
  }

  /// Through air whose lightness rises evenly to one side, a thing is seen shifted by as much as Snell's law says.
  func testHotAirBendsWhatIsSeenThroughIt() throws {
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0, projection: .orthographic)
    var wall = SceneObject(shape: .cube, transform: .init(position: [10, 0, -20], scale: [20, 20, 1]), color: [0.05, 0.05, 0.05])
    wall.material.roughness = 1
    let x = 40..<120, y = 40..<80, pixel = 2 * 3 * tan(Float.pi / 8) / Float(stage.size.y)
    func edge(_ shimmer: Float, _ mode: StudioMode) throws -> Float {
      // Between z = -0.5 and 0.5 a quarter lighter for each metre.
      let volume = try AirVolume(AirBox(bottom: -1, size: [2, 2, 2], cell: 1 / 32), on: stage.device, density: { _ in 0 }, fire: { _ in .zero },
                                 heat: { p in abs(p.z) < 0.5 ? 293 / (1 - 0.25 * (p.x + 1)) : 293 })
      var s = scene([SceneSmoke(id: UUID(), volume: volume, fire: FireLook(shimmer: shimmer))], [wall])
      s.world = StudioWorld(image: nil, strength: 0.5)
      let picture = try stage.picture(s, mode, samples: 60, name: "shimmer-\(Int(shimmer))-\(mode)")
      // How many columns the bright side has.
      let light = x.map { i in y.reduce(Float(0)) { $0 + picture[i, $1].y } }, low = light.min()!, high = light.max()!
      return light.reduce(0) { $0 + ($1 - low) / (high - low) }
    }
    for mode in [StudioMode.realtime, .pathTraced] {
      let still = try edge(0, mode), bent = try edge(100, mode), right = 100 * 2.7e-4 * 0.25 * 1 * 20 / pixel
      print("MEASURED \(mode): the edge moves by \(bent - still) pixels, right \(right)")
      XCTAssertEqual(bent - still, right, accuracy: 0.12 * right + 0.3, "\(mode)")
    }
  }
}
