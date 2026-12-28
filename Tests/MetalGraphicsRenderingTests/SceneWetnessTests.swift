import Foundation
import MetalGraphicsEffects
import XCTest
import simd

@testable import MetalGraphicsRendering

/// What rain leaves on a scene: dark and shiny where it falls, nothing under a roof, and still water with rings.
final class SceneWetnessTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws {
    stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 4, yaw: 0, pitch: 0.9)
  }
  override func tearDown() { stage = nil }

  private func floor(_ rough: Float = 0.9) -> SceneObject {
    var floor = SceneObject(shape: .plane, transform: .init(position: .zero, scale: [12, 1, 12]))
    floor.material = SceneMaterial(baseColor: [0.35, 0.33, 0.3], roughness: rough)
    return floor
  }
  private func wetness(_ depth: Float, seconds: Double = 5, rate: Float = 0, roof: Bool = false) throws -> SceneWetness {
    var tops = try TopMap(middle: .zero, size: [8, 8], cell: 0.1, ground: 0)
    if roof { tops.cover(AirObstacle(shape: .box(half: [1, 0.05, 1]), position: [0, 1, 0])) }
    return SceneWetness(tops: tops, depths: [Float](repeating: depth, count: tops.heights.count), film: 0.1, seconds: seconds, rate: rate)
  }
  private func scene(_ objects: [SceneObject], _ wet: SceneWetness?, sun: Bool = false) throws -> RenderScene {
    var scene = RenderScene(objects: objects, lights: sun ? [HairTracingTests.sun] : [])
    scene.world = try HairTracingTests.evenWorld(0.5)
    scene.wetness = wet
    return scene
  }

  /// A film makes rough ground darker, and in the viewport as much as in a still.
  func testWetGroundIsDarkerInTheViewportAndInAStill() throws {
    for depth: Float in [0.05, 0.3, 2] {
      var light = [Float]()
      for mode in [StudioMode.realtime, .pathTraced] {
        let samples = mode == .pathTraced ? 64 : 1
        let dry = try stage.light(try scene([floor()], nil), mode, samples: samples, columns: 60..<140), wet = try stage.light(try scene([floor()], try wetness(depth)), mode, samples: samples, columns: 60..<140)
        print("MEASURED \(depth) mm, \(mode): \(wet) of \(dry)")
        light.append(wet)
        XCTAssertLessThan(wet, dry * (depth < 0.1 ? 0.975 : 0.88), "\(depth) mm, \(mode)")
        XCTAssertGreaterThan(wet, dry * 0.35, "\(depth) mm, \(mode)")
      }
      XCTAssertEqual(light[0] / light[1], 1, accuracy: 0.1, "\(depth) mm")
    }
  }

  /// Ground under a roof stays as it was, and so does everything when no rain is there.
  func testUnderARoofItStaysDry() throws {
    var roof = SceneObject(shape: .cube, transform: .init(position: [0, 1, 0], scale: [2, 0.1, 2]))
    roof.material = SceneMaterial(baseColor: .one, roughness: 0.9)
    // From the side, under it.
    stage.camera = OrbitCamera(target: [0, 0.1, 0], distance: 3, yaw: 0, pitch: 0.25)
    let dry = try stage.picture(try scene([floor(), roof], nil)), wet = try stage.picture(try scene([floor(), roof], try wetness(1, roof: true)), name: "wet-roof")
    func change(_ rows: Range<Int>) -> Float {
      var most: Float = 0
      for y in rows { for x in 90..<110 { most = max(most, simd_length(SIMD3(dry[x, y].x, dry[x, y].y, dry[x, y].z) - SIMD3(wet[x, y].x, wet[x, y].y, wet[x, y].z))) } }
      return most
    }
    print("MEASURED under the roof \(change(84..<90)), in front of it \(change(140..<160))")
    XCTAssertLessThan(change(84..<90), 0.03)
    XCTAssertGreaterThan(change(140..<160), 0.03)
  }

  /// Deep water has rings when it rains, which move, and none when it does not.
  func testPuddlesHaveRingsWhileItRains() throws {
    var picture = SceneMaterial(baseColor: [0.1, 0.1, 0.1], roughness: 0.9)
    picture.metallic = 0
    var ground = floor()
    ground.material = picture
    stage.camera = OrbitCamera(target: .zero, distance: 0.6, yaw: 0, pitch: 0.35)
    func shot(_ rate: Float, _ seconds: Double, _ name: String) throws -> Picture { try stage.picture(try scene([ground], try wetness(4, seconds: seconds, rate: rate), sun: true), name: name) }
    let still = try shot(0, 5, "wet-still"), rain = try shot(20, 5, "wet-rings"), later = try shot(20, 5.1, "wet-later")
    XCTAssertEqual(still, try shot(0, 5.1, "wet-still2"))
    XCTAssertEqual(rain, try shot(20, 5, "wet-rings2"))
    print("MEASURED rings \(rain.difference(still)), later \(rain.difference(later))")
    XCTAssertGreaterThan(rain.difference(still), 0.0005)
    XCTAssertGreaterThan(rain.difference(later), 0.0005)
  }

  /// Metal and what has a smooth skin take in no water, and get no darker.
  func testSmoothThingsGetNoDarker() throws {
    for (what, change) in [("metal", { $0.metallic = 1 }), ("plastic", { $0.roughness = 0.1 })] as [(String, (inout SceneMaterial) -> Void)] {
      var ball = SceneObject(shape: .sphere, transform: .init(position: [0, 0, 0], scale: .init(repeating: 2)))
      ball.material = SceneMaterial(baseColor: [0.5, 0.2, 0.1], roughness: 0.2)
      change(&ball.material)
      let dry = try stage.light(try scene([ball], nil), columns: 90..<110), wet = try stage.light(try scene([ball], try wetness(0.1)), columns: 90..<110)
      print("MEASURED \(what): \(wet) of \(dry)")
      XCTAssertGreaterThan(wet, 0.9 * dry, what)
    }
  }
}
