import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// A picture of the sky lights what stands in the viewport as it does in a still.
final class SkyPictureTests: XCTestCase {
  /// How bright a sky is towards a side, `y` up.
  typealias Sky = (SIMD3<Float>) -> SIMD3<Float>

  /// A sky as a picture, row by row from the top.
  static func picture(_ sky: Sky, width: Int = 512) throws -> SceneImage {
    var half = [UInt16]()
    half.reserveCapacity(width * width * 2)
    for y in 0..<width / 2 {
      for x in 0..<width {
        // A small sun covers part of a pixel at its edge.
        var sum = SIMD3<Float>.zero
        for i in 0..<16 {
          let across = 2 * Float.pi * ((Float(x) + (Float(i % 4) + 0.5) / 4) / Float(width) - 0.5), down = 2 * Float.pi * (Float(y) + (Float(i / 4) + 0.5) / 4) / Float(width)
          sum += sky([sin(down) * cos(across), cos(down), sin(down) * sin(across)]) / 16
        }
        for v in [sum.x, sum.y, sum.z, 1] { half.append(Float16(v).bitPattern) }
      }
    }
    return try SceneImage(width: width, height: width / 2, pixels: half.withUnsafeBytes { Data($0) })
  }

  static func side(up: Float, round: Float) -> SIMD3<Float> {
    let (a, b) = (up * .pi / 180, round * .pi / 180)
    return [cos(a) * cos(b), sin(a), cos(a) * sin(b)]
  }

  /// The sun is gone, and a band above the horizon still glows on one side.
  static func evening(_ d: SIMD3<Float>) -> SIMD3<Float> {
    guard d.y > 0 else { return [0.07, 0.06, 0.06] }
    let up = asin(min(d.y, 1)) * 180 / .pi, to = max(d.x / max(length(SIMD2(d.x, d.z)), 1e-6), 0)
    return SIMD3(0.16, 0.2, 0.32) + SIMD3(1.9, 1.0, 0.45) * exp(-up * up / 300) * (0.15 + 0.85 * to * to * to)
  }

  /// A clear sky with a sun that is six degrees wide, so that a still finds it often enough. Level ground gets two thirds of its light from it.
  static let sunSide = side(up: 38, round: 40)
  static func clear(_ d: SIMD3<Float>) -> SIMD3<Float> {
    guard d.y > 0 else { return [0.2, 0.18, 0.15] }
    let up = asin(min(d.y, 1)) * 180 / .pi
    return SIMD3(0.35, 0.55, 0.95) + 0.45 * exp(-up / 18) + (dot(d, sunSide) > cos(3 * .pi / 180) ? SIMD3(1000, 900, 750) : .zero)
  }

  private func floor(_ color: Float, metallic: Float = 0, roughness: Float) -> SceneObject {
    var floor = SceneObject(shape: .plane, transform: .init(scale: [60, 1, 60]), color: SIMD3(repeating: color))
    floor.material.roughness = roughness
    floor.material.metallic = metallic
    return floor
  }

  /// The mean light around the middle of the viewport, and of a still. Neither has its exposure and tone.
  private func light(_ stage: SurfaceStage, _ scene: RenderScene, samples: Int, _ columns: Range<Int> = 0..<200, _ rows: Range<Int> = 68..<92) throws -> (view: Float, still: Float) {
    let shown = try stage.picture(scene)
    _ = try stage.picture(scene, .pathTraced, samples: samples)
    let mean = try XCTUnwrap(stage.gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self)
    var (view, still) = (Float(0), Float(0))
    for y in rows {
      for x in columns {
        let c = shown[x, y].y, linear = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        view += linear / (1 - linear) / exp2(stage.options.studio.exposure)
        still += mean[y * stage.size.x + x].y
      }
    }
    let all = Float(rows.count * columns.count)
    return (view / all, still / all)
  }

  /// It was lit by the one point of the picture that it faces or mirrors: to between a sixth and nine tenths of the light in a still.
  func testAFloorIsAsBrightAsInAStill() throws {
    let stage = try SurfaceStage()
    let floors = [
      ("black, 0.2", floor(0.001, roughness: 0.2)), ("black, 0.5", floor(0.001, roughness: 0.5)),
      ("grey, 0.2", floor(0.5, roughness: 0.2)), ("grey, 0.5", floor(0.5, roughness: 0.5)), ("grey, 0.93", floor(0.5, roughness: 0.93)),
      ("metal, 0.2", floor(0.9, metallic: 1, roughness: 0.2)), ("metal, 0.5", floor(0.9, metallic: 1, roughness: 0.5)), ("metal, 0.93", floor(0.9, metallic: 1, roughness: 0.93)),
    ]
    for (sky, light, samples) in [("evening", Self.evening, 48), ("clear", Self.clear, 256)] as [(String, Sky, Int)] {
      let world = StudioWorld(image: try Self.picture(light))
      for (what, floor) in floors {
        var scene = RenderScene(objects: [floor], lights: [])
        scene.world = world
        stage.options.studio.exposure = what.hasPrefix("black") ? 3 : 0
        // With the sun or the glow behind the viewer, and ahead.
        for yaw: Float in [0, 0.87 + .pi] {
          for (angle, pitch) in [("from above", 1.4), ("aslant", 0.5), ("flat", 0.25)] as [(String, Float)] {
            stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: yaw, pitch: pitch)
            let (view, still) = try self.light(stage, scene, samples: samples)
            XCTAssertEqual(view / still, 1, accuracy: 0.1, "\(sky), \(what), \(angle), \(yaw)")
          }
        }
      }
    }
  }

  /// The sun in a picture casts shadows, and turns with the sky.
  func testTheSunCastsAShadow() throws {
    let stage = try SurfaceStage(), sky = try Self.picture(Self.clear)
    let plate = SceneObject(shape: .cube, transform: .init(position: [0, 1.5, 0], scale: [0.8, 0.01, 0.8]), color: SIMD3(repeating: 0.5))
    for turn: Float in [0, 100] {
      let sun = Self.side(up: 38, round: 40 - turn)
      // From straight above where the plate's shadow is. The plate itself is out of sight.
      stage.camera = OrbitCamera(target: SIMD3(sun.x, 0, sun.z) * (-1.5 / sun.y), distance: 1.2, yaw: 0, pitch: 1.5)
      var lit = [Float]()
      for objects in [[floor(0.5, roughness: 0.9)], [floor(0.5, roughness: 0.9), plate]] {
        var scene = RenderScene(objects: objects, lights: [])
        scene.world = StudioWorld(image: sky, rotation: turn)
        let (view, still) = try light(stage, scene, samples: 256, 90..<110, 70..<90)
        XCTAssertEqual(view / still, 1, accuracy: 0.12, "turned by \(turn), \(objects.count) objects")
        lit.append(view)
      }
      XCTAssertLessThan(lit[1], lit[0] * 0.45, "turned by \(turn)")
    }
  }

  /// The sun glints on a polished ball, but a matt floor beside it does not mirror that as a sharp spot.
  func testAMattFloorMirrorsNoGlints() throws {
    let stage = try SurfaceStage()
    var ball = SceneObject(shape: .sphere, transform: .init(position: [0, 0.6, 0]), color: SIMD3(repeating: 0.9))
    ball.material.metallic = 1
    // With varnish in a scene, a reflection shows the sky that things in it mirror.
    var varnished = SceneObject(shape: .cube, transform: .init(position: [0, 0, -40], scale: .init(repeating: 0.01)), color: .one)
    varnished.material.coat = 1
    stage.camera = OrbitCamera(target: [0, 0.1, 0], distance: 3, yaw: 0.6, pitch: 0.35)
    for polish: Float in [0.02, 0.15] {
      ball.material.roughness = polish
      var scene = RenderScene(objects: [floor(0.36, roughness: 0.92), ball, varnished], lights: [])
      scene.world = StudioWorld(image: try Self.picture(Self.clear))
      stage.options.studio.exposure = -1.5
      let shown = try stage.picture(scene, name: "glint \(polish)")
      // In front of the ball, where the floor mirrors its lit side.
      let rows = 125..<158, columns = 60..<140, usual = shown.mean(columns, rows).y
      let most = rows.flatMap { y in columns.map { shown[$0, y].y } }.max()!
      print("MEASURED glint \(polish): usual \(usual), most \(most)")
      XCTAssertLessThan(most, usual * 1.04, "polish \(polish)")
    }
  }

  /// The sun in a photograph of a sky can be brighter than the numbers that a picture is kept in: infinite, as those have it.
  func testASunBrighterThanAPictureHoldsStillLights() throws {
    // A Radiance file with a grey sky and a sun of 4 pixels.
    let width = 256, sun = (x: 156..<158, y: 36..<38)
    var file = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(width / 2) +X \(width)\n".utf8)
    for y in 0..<width / 2 { for x in 0..<width { file.append(contentsOf: sun.x.contains(x) && sun.y.contains(y) ? [146, 146, 146, 147] : [128, 128, 128, 128]) } }
    let sky = try SceneImage(file: file, as: .light)
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0.5)
    stage.options.studio.exposure = -5
    for roughness: Float in [0.02, 0.5, 0.9] {
      var scene = RenderScene(objects: [floor(0.5, roughness: roughness)], lights: [])
      scene.world = StudioWorld(image: sky)
      let (view, still) = try light(stage, scene, samples: 256)
      print("MEASURED too bright, \(roughness): view \(view), still \(still)")
      XCTAssertEqual(view / still, 1, accuracy: 0.12, "roughness \(roughness)")
    }
  }

  /// Clear glass mirrors the sun or lets it through, but never scatters it, in a scene of plain materials as beside varnish.
  func testClearGlassDoesNotScatterTheSun() throws {
    let stage = try SurfaceStage()
    stage.options.studio.exposure = 1
    // The sun is behind the viewer, so that its image is out of sight.
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.87, pitch: 0.9)
    var pane = SceneObject(shape: .cube, transform: .init(scale: [60, 0.02, 60]), color: .one)
    pane.material.roughness = 0.05
    pane.material.transmission = 1
    // Of metal, so that nothing at all shines on it: a still shows the sun on what lies behind glass, and the viewport does not.
    var under = floor(0, roughness: 0.9)
    under.material.metallic = 1
    under.transform.position.y = -1
    for coat: Float in [0, 1] {
      under.material.coat = coat
      var scene = RenderScene(objects: [pane, under], lights: [])
      scene.world = StudioWorld(image: try Self.picture(Self.clear))
      let (view, still) = try light(stage, scene, samples: 128)
      print("MEASURED clear glass, coat \(coat): view \(view), still \(still)")
      XCTAssertLessThan(view, still * 1.1, "coat \(coat)")
      // The far side of the pane mirrors as well, but only in a still.
      XCTAssertGreaterThan(view, still * 0.4, "coat \(coat)")
    }
  }

  /// Glass with frost on it glows around the sun behind it.
  func testFrostedGlassGlowsAroundTheSun() throws {
    let stage = try SurfaceStage(), side = Self.side(up: 12, round: 180)
    let sky = try Self.picture { d in SIMD3(repeating: d.y > 0 ? 0.5 : 0.2) + (dot(d, side) > cos(3 * .pi / 180) ? SIMD3(repeating: 500) : .zero) }
    stage.options.studio.exposure = -1
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: .pi / 2 + 0.3, pitch: 0)
    for frost: Float in [0.2, 0.3] {
      var pane = SceneObject(shape: .cube, transform: .init(scale: [0.02, 60, 60]), color: .one)
      pane.material.roughness = 0.05
      pane.material.transmission = 1
      pane.material.transmissionRoughness = frost
      var scene = RenderScene(objects: [pane], lights: [])
      scene.world = StudioWorld(image: sky)
      let (view, still) = try light(stage, scene, samples: 256)
      XCTAssertEqual(view / still, 1, accuracy: 0.15, "frost \(frost)")
    }
  }

  /// A picture is made ready once, however the sky is turned and however strong it is.
  func testAPictureIsMadeReadyOnce() throws {
    let stage = try SurfaceStage()
    let skies = try [Self.picture(Self.evening, width: 64), Self.picture(Self.clear, width: 64)]
    func shown(_ world: StudioWorld?) throws -> Float {
      var scene = RenderScene(objects: [floor(0.5, roughness: 0.9)], lights: [])
      scene.world = world
      stage.options.studio.exposure = -2
      let c = try stage.picture(scene).mean(80..<120, 60..<100).y, linear = pow((c + 0.055) / 1.055, 2.4)
      return linear / (1 - linear)
    }
    let once = try shown(StudioWorld(image: skies[0]))
    XCTAssertEqual(try shown(StudioWorld(image: skies[0], strength: 2)) / once, 2, accuracy: 0.05)
    XCTAssertEqual(try shown(StudioWorld(image: skies[0], rotation: 70)) / once, 1, accuracy: 0.05)
    XCTAssertEqual(stage.gpu.skylights, 1)
    XCTAssertGreaterThan(try shown(StudioWorld(image: skies[1])), once * 3)
    XCTAssertEqual(stage.gpu.skylights, 2)
    _ = try shown(StudioWorld())
    _ = try shown(nil)
    XCTAssertEqual(stage.gpu.skylights, 2)
  }
}
