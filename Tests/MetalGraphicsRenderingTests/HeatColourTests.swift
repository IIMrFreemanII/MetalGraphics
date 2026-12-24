import XCTest
import simd

@testable import MetalGraphicsRendering

final class HeatColourTests: XCTestCase {
  func testColoursGoFromBlueOverGreenToRed() {
    let range: ClosedRange<Float> = 20...120
    let cold = HeatColours.colour(20, in: range), middle = HeatColours.colour(70, in: range), hot = HeatColours.colour(120, in: range)
    XCTAssertGreaterThan(cold.z, 2 * max(cold.x, cold.y))
    XCTAssertGreaterThan(middle.y, 2 * max(middle.x, middle.z))
    XCTAssertGreaterThan(hot.x, 2 * max(hot.y, hot.z))
    XCTAssertEqual(HeatColours.colour(-40, in: range), cold)
    XCTAssertEqual(HeatColours.colour(900, in: range), hot)
    // No jumps on the way.
    for t in stride(from: Float(20), to: 120, by: 1) {
      XCTAssertLessThan(simd_distance(HeatColours.colour(t, in: range), HeatColours.colour(t + 1, in: range)), 0.05)
    }
  }
  func testIronGlowsFrom500Degrees() {
    XCTAssertEqual(HeatColours.glow(500), .zero)
    let dark = HeatColours.glow(550), bright = HeatColours.glow(750)
    XCTAssertGreaterThan(dark.x, 0)
    XCTAssertGreaterThan(bright.x, 4 * dark.x)
    XCTAssertGreaterThan(dark.x, 10 * dark.y)
    XCTAssertGreaterThan(bright.y / bright.x, dark.y / dark.x, "it goes from red towards orange")
  }

  private let lights = [SceneLight(kind: .directional, direction: [0.5, 0.9, 0.6], intensity: 2.2)]
  private func ball(_ finish: SurfacePreset?, _ state: SurfaceState?) throws -> RenderScene {
    var o = SceneObject(shape: .sphere, material: try finish.map { try SceneMaterial($0.finish(wear: 0.3, dust: 0.3)) } ?? SceneMaterial(baseColor: [0.05, 0.05, 0.05], roughness: 0.8))
    o.state = state
    return RenderScene(objects: [o], lights: lights)
  }
  private func state(tint: SIMD4<Float> = .zero, glow: SIMD3<Float> = .zero, water: Float = 0) -> SurfaceState {
    var s = SurfaceState()
    s.tint = tint
    s.glow = glow
    s.water = water
    return s
  }

  /// On plain materials and on ones with a pattern, live and path traced.
  func testAColourLiesOverTheMaterial() throws {
    let stage = try SurfaceStage()
    for finish in [nil, .rubber, .brushed] as [SurfacePreset?] {
      for mode in [StudioMode.realtime, .pathTraced] {
        let name = "\(finish.map { "\($0)" } ?? "plain") \(mode)"
        let bare = try stage.picture(ball(finish, nil), mode, samples: 16)
        let none = try stage.picture(ball(finish, state()), mode, samples: 16)
        XCTAssertLessThan(bare.difference(none), 0.002, name)
        let red = try stage.picture(ball(finish, state(tint: [0.9, 0.1, 0.07, 0.85])), mode, samples: 16).mean(80..<120, 60..<100)
        XCTAssertGreaterThan(red.x, 1.6 * max(red.y, red.z), name)
        let glowing = try stage.picture(ball(finish, state(glow: [1, 0.1, 0])), mode, samples: 16).mean(80..<120, 60..<100), dull = bare.mean(80..<120, 60..<100)
        XCTAssertGreaterThan(glowing.x, dull.x + 0.2, name)
        XCTAssertEqual(glowing.z, dull.z, accuracy: 0.05, name)
      }
    }
  }
  func testAWetFloorIsDarkerAndMirrors() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: [0, 0.2, 0], distance: 5, yaw: 0, pitch: 0.22)
    func scene(_ water: Float) -> RenderScene {
      var floor = SceneObject(shape: .plane, transform: .init(scale: [20, 1, 20]), material: .init(baseColor: [0.5, 0.5, 0.5], roughness: 0.9))
      floor.state = water > 0 ? state(water: water) : nil
      let post = SceneObject(shape: .cube, transform: .init(position: [0, 0.5, 0], scale: [0.6, 1, 0.6]), material: .init(baseColor: [0.9, 0.05, 0.05], roughness: 0.6))
      return RenderScene(objects: [floor, post], lights: lights)
    }
    for mode in [StudioMode.realtime, .pathTraced] {
      let dry = try stage.picture(scene(0), mode, samples: 64, name: "dry \(mode)"), wet = try stage.picture(scene(2), mode, samples: 64, name: "wet \(mode)")
      // Right in front of the camera, where one looks into the water steeply.
      let near = (dry.mean(20..<60, 145..<158), wet.mean(20..<60, 145..<158))
      XCTAssertLessThan(near.1.x, 0.9 * near.0.x, "\(mode)")
      // Under the post the floor shows it.
      let under = (dry.mean(92..<108, 112..<120), wet.mean(92..<108, 112..<120))
      XCTAssertGreaterThan(under.1.x / under.1.y, 1.12 * under.0.x / under.0.y, "\(mode)")
    }
  }
  /// What a state shows is part of the scene: a picture goes on getting finer while it stays, and starts again when it changes.
  func testAStillStateDrawsNothingAnew() throws {
    let stage = try SurfaceStage()
    _ = try stage.picture(ball(nil, state(tint: [1, 0, 0, 1])), .pathTraced, samples: 5)
    XCTAssertEqual(stage.gpu.sampleCount, 5)
    _ = try stage.frame(ball(nil, state(tint: [0, 1, 0, 1])))
    XCTAssertEqual(stage.gpu.sampleCount, 1)
  }
  func testAStateIsNotSaved() throws {
    var o = SceneObject(shape: .cube)
    let bare = try JSONEncoder().encode(o)
    o.state = state(tint: [1, 0, 0, 1], water: 2)
    XCTAssertEqual(try JSONDecoder().decode(SceneObject.self, from: JSONEncoder().encode(o)), try JSONDecoder().decode(SceneObject.self, from: bare))
  }
}
