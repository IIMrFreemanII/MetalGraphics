import XCTest
import simd

@testable import MetalGraphicsRendering

/// Varnish, water and glass look in the viewport as they do in a still.
final class CoatAndGlassTests: XCTestCase {
  private func object(_ shape: SceneShape = .plane, at: SIMD3<Float> = .zero, scale: SIMD3<Float> = [60, 1, 60], color: Float = 1, _ change: (inout SceneMaterial) -> Void) -> SceneObject {
    var object = SceneObject(shape: shape, transform: .init(position: at, scale: scale), color: SIMD3(repeating: color))
    change(&object.material)
    return object
  }
  private func glass(_ shape: SceneShape = .cube, at: SIMD3<Float> = .zero, scale: SIMD3<Float> = [60, 0.02, 60], frost: Float? = nil) -> SceneObject {
    object(shape, at: at, scale: scale) { $0.roughness = 0.02; $0.transmission = 1; $0.transmissionRoughness = frost }
  }
  /// Out of sight. With it in a scene all is drawn as beside varnish, and without varnish, frost and patterns by simpler formulas.
  private var varnished: SceneObject { object(.cube, at: [0, -50, -40], scale: .init(repeating: 0.01)) { $0.coat = 0.001 } }
  private func scene(_ objects: [SceneObject], _ world: StudioWorld?, lights: [SceneLight] = []) -> RenderScene {
    var scene = RenderScene(objects: objects, lights: lights)
    scene.world = world
    return scene
  }

  /// The mean light around the middle of the viewport, and of a still, or in the columns and rows named.
  private func light(_ stage: SurfaceStage, _ scene: RenderScene, samples: Int = 96, columns: Range<Int> = 0..<200, rows: Range<Int> = 68..<92) throws -> (view: Float, still: Float) {
    let still = try stage.light(scene, .pathTraced, samples: samples, columns: columns, rows: rows)
    // Half as bright as a pixel can be, where its steps are small.
    stage.options.studio.exposure = -log2(max(still, 0.001))
    return (try stage.light(scene, columns: columns, rows: rows), still)
  }
  private func compare(_ stage: SurfaceStage, _ scene: RenderScene, samples: Int = 96, accuracy: Float = 0.1, _ what: String) throws {
    for (angle, pitch) in [("from above", 1.4), ("aslant", 0.5), ("flat", 0.25)] as [(String, Float)] {
      stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: pitch)
      let (view, still) = try light(stage, scene, samples: samples)
      XCTAssertGreaterThan(still, 0.0005, "\(what), \(angle)")
      XCTAssertEqual(view / still, 1, accuracy: accuracy, "\(what), \(angle)")
    }
  }

  // MARK: Coats

  /// A dull coat mirrored the sky as a sharp one does: up to twice the light of a still at a flat angle. What lies under a coat lost nothing to it on the way in.
  func testVarnishIsAsBrightAsInAStill() throws {
    let stage = try SurfaceStage()
    for (sky, world) in [("even", try HairTracingTests.evenWorld(0.5)), ("brighter above", StudioWorld(strength: 0.5))] {
      for coat: Float in [0.05, 0.15, 0.3, 0.5] {
        for (what, color) in [("black", 0.001), ("grey", 0.5)] as [(String, Float)] {
          let floor = object(color: color) { $0.roughness = 0.8; $0.coat = 1; $0.coatRoughness = coat }
          try compare(stage, scene([floor], world), "\(what) under a coat of \(coat), sky \(sky)")
        }
      }
    }
  }

  /// Water on a road is a coat in a scene with varnish, and makes the road itself smooth in one without.
  func testAWetRoadIsAsBrightAsInAStill() throws {
    let stage = try SurfaceStage(), sky = try HairTracingTests.evenWorld(0.5)
    for depth: Float in [0.1, 0.4, 2] {
      var road = object(color: 0.09) { $0.roughness = 0.85 }
      road.state = SurfaceState()
      road.state!.water = depth
      try compare(stage, scene([road, varnished], sky), "\(depth) mm beside varnish")
      try compare(stage, scene([road], sky), "\(depth) mm")
    }
  }

  // MARK: Glass

  /// In a scene without varnish and patterns the viewport showed nothing of what is behind glass: a pane had a twentieth of the light of a still.
  func testClearGlassShowsWhatIsBehindIt() throws {
    let stage = try SurfaceStage(), sky = try HairTracingTests.evenWorld(0.5)
    let pane = glass()
    let floors = [("nothing", []), ("a black floor", [object(at: [0, -1, 0], color: 0.001) { $0.roughness = 0.9 }]), ("a grey floor", [object(at: [0, -1, 0], color: 0.5) { $0.roughness = 0.9 }]),
      ("another pane", [glass(at: [0, -1, 0])])]
    for (what, under) in floors {
      try compare(stage, scene([pane] + under, sky), "over \(what)")
      try compare(stage, scene([pane, varnished] + under, sky), "over \(what), beside varnish")
    }
  }

  /// Glass bends what is seen through it, at each of its sides: a ball turns it round, and a cube shows it at its edges only.
  func testGlassBendsWhatIsBehindItAsInAStill() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: [0, 0.45, 0], distance: 4, yaw: 0.1, pitch: 0.25)
    stage.options.studio.exposure = 0.5
    var red = object(.sphere, at: [-0.9, 0.4, -1.4], scale: .init(repeating: 0.8)) { $0.roughness = 0.6 }, blue = object(.cube, at: [0.6, 0.35, -1.7], scale: .init(repeating: 0.7)) { $0.roughness = 0.6 }
    red.material.baseColor = [0.8, 0.1, 0.1]
    blue.material.baseColor = [0.1, 0.25, 0.7]
    let floor = object(scale: [12, 1, 12], color: 0.6) { $0.roughness = 0.9 }
    let things = [("ball", glass(.sphere, at: [0, 0.5, 0], scale: .one)), ("cube", glass(at: [0, 0.4, 0], scale: .init(repeating: 0.8))), ("upright pane", glass(at: [0, 0.6, 0], scale: [1.6, 1.2, 0.04]))]
    for (what, thing) in things {
      for beside in [[], [varnished]] {
        let scene = scene([floor, red, blue, thing] + beside, StudioWorld(strength: 0.8))
        let view = try stage.picture(scene, name: "behind-\(what)-\(beside.count)-view"), still = try stage.picture(scene, .pathTraced, samples: 96, name: "behind-\(what)-\(beside.count)-still")
        // Inside of the glass: around it the viewport shows a backdrop, and a still the sky. In squares of 6 pixels, where a still has little noise.
        var off: Float = 0
        for y in stride(from: 64, to: 94, by: 6) {
          for x in stride(from: 82, to: 118, by: 6) { off += simd_reduce_add(simd_abs(view.mean(x..<x + 6, y..<y + 6) - still.mean(x..<x + 6, y..<y + 6))) / (3 * 5 * 6) }
        }
        print("MEASURED \(what), \(beside.count) varnished: off by \(off)")
        XCTAssertLessThan(off, 0.03, "\(what), \(beside.count) varnished")
      }
    }
  }

  /// Glass that stands on a floor has a side where the floor is, and it was chance which of the two a ray met first. In a still light came from below a dark floor,
  /// and light that went back up from a white one had never gone into the glass: it was up to nine times as bright there as under glass a millimetre above.
  func testGlassStandsOnAFloor() throws {
    let stage = try SurfaceStage(), sky = try HairTracingTests.evenWorld(1)
    for (what, color) in [("dark", 0.03), ("white", 0.9)] as [(String, Float)] {
      let floor = object(scale: [12, 1, 12], color: color) { $0.roughness = 0.9 }
      for beside in [[], [varnished]] {
        let (standing, above) = try (stood(0), stood(0.001))
        print("MEASURED on a \(what) floor, \(beside.count) varnished: standing \(standing), above \(above)")
        XCTAssertEqual(standing.still / above.still, 1, accuracy: 0.02, "\(what), \(beside.count) varnished: the still")
        XCTAssertEqual(standing.view / above.view, 1, accuracy: 0.02, "\(what), \(beside.count) varnished: the viewport")
        XCTAssertEqual(standing.view / standing.still, 1, accuracy: 0.1, "\(what), \(beside.count) varnished")
        func stood(_ lift: Float) throws -> (view: Float, still: Float) {
          stage.camera = OrbitCamera(target: [0, 0.2, 0], distance: 2, yaw: 0.4, pitch: 0.9)
          let cube = glass(at: [0, 0.2 + lift, 0], scale: .init(repeating: 0.4))
          return try light(stage, scene([floor, cube] + beside, sky), samples: 192, columns: 90..<110, rows: 66..<86)
        }
      }
    }
  }

  /// What stands in glass, like a table that a tile has sunk into by half a millimetre, was up to ten times as bright as in a still. No side beyond it sends light back,
  /// and much of its own is mirrored back to it by the side above. A single sheet has nothing beyond it either.
  func testThingsStandInGlass() throws {
    let stage = try SurfaceStage(), sky = try HairTracingTests.evenWorld(0.5)
    for frost: Float? in [nil, 0.42, 0.9] {
      for color: Float in [0.02, 0.35, 0.9] {
        let table = object(at: [0, 0.0005, 0], color: color) { $0.roughness = 0.8 }
        try compare(stage, scene([glass(at: [0, 0.01, 0], frost: frost), table], sky), "a table of \(color) in glass, frost \(frost ?? 0)")
      }
    }
    try compare(stage, scene([glass(.plane, scale: [60, 1, 60]), varnished], sky), "a single sheet")
  }

  /// Glass in a mirror, and in varnish, shows what is behind it. It showed the sky there, or nothing.
  func testGlassInAMirrorShowsWhatIsBehindIt() throws {
    let stage = try SurfaceStage(), sky = try HairTracingTests.evenWorld(0.3)
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0.5)
    let mirror = object(scale: [12, 1, 12], color: 0.95) { $0.metallic = 1; $0.roughness = 0.02 }, varnish = object(scale: [12, 1, 12], color: 0.01) { $0.coat = 1; $0.coatRoughness = 0.02 }
    let wall = object(.cube, at: [0, 1.5, -2.5], scale: [8, 5, 0.1], color: 0) { $0.emission = .one; $0.emissionStrength = 1 }
    for (what, floor) in [("a mirror", mirror), ("varnish", varnish)] {
      for frost: Float? in [nil, 0.45] {
        let pane = glass(at: [0, 1.1, -1.5], scale: [6, 2, 0.02], frost: frost)
        let (view, still) = try light(stage, scene([floor, wall, pane], sky), columns: 90..<110, rows: 70..<90)
        print("MEASURED in \(what), frost \(frost ?? 0): \(view) and \(still)")
        XCTAssertEqual(view / still, 1, accuracy: 0.1, "in \(what), frost \(frost ?? 0)")
      }
    }
  }

  /// Frosted glass lost up to half of its light in a still: what a facet sent on to another one was dropped. Under the same light from everywhere no pane can be seen.
  func testFrostNeitherGainsNorLosesLight() throws {
    let stage = try SurfaceStage(), sky = try HairTracingTests.evenWorld(0.5)
    for frost: Float in [0.05, 0.2, 0.45, 0.7, 1] {
      for (angle, pitch) in [("from above", 1.4), ("aslant", 0.5), ("flat", 0.25)] as [(String, Float)] {
        stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: pitch)
        let (view, still) = try light(stage, scene([glass(frost: frost)], sky), samples: 64)
        XCTAssertEqual(still, 0.5, accuracy: 0.005, "frost \(frost), \(angle): the still")
        XCTAssertEqual(view, 0.5, accuracy: 0.015, "frost \(frost), \(angle): the viewport")
      }
    }
    // A ball of it, where light goes in at every angle.
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0.3)
    let (view, still) = try light(stage, scene([glass(.sphere, scale: .one, frost: 0.4)], sky), samples: 64, columns: 80..<120)
    XCTAssertEqual(still, 0.5, accuracy: 0.005, "a ball: the still")
    XCTAssertEqual(view, 0.5, accuracy: 0.015, "a ball: the viewport")
  }

  /// Frosted glass showed the sky mixed with a sharp picture of what is behind it: a pane of much frost on a black floor had up to 27 times the light of a still.
  func testFrostShowsWhatIsBehindIt() throws {
    let stage = try SurfaceStage(), sky = try HairTracingTests.evenWorld(0.5)
    for frost: Float in [0.2, 0.45, 0.9] {
      for (place, gap) in [("on", 0), ("a metre above", 1)] as [(String, Float)] {
        // The viewport lights what lies under other things as if they took nothing of the sky's light from it: a grey floor here by up to 16% too much.
        for (what, color, accuracy) in [("black", 0.03, 0.1), ("grey", 0.5, 0.18)] as [(String, Float, Float)] {
          let floor = object(at: [0, -gap, 0], color: color) { $0.roughness = 0.9 }
          try compare(stage, scene([glass(at: [0, 0.01, 0], frost: frost), floor], sky), accuracy: accuracy, "frost \(frost) \(place) a \(what) floor")
        }
      }
    }
  }

  /// The more frost and the farther behind it a thing is, the more it is blurred. Each pixel of the viewport follows a few ways for that, the same in every frame.
  func testFrostBlursWhatIsBehindItAsInAStill() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: [0, 0.6, 0], distance: 3, yaw: 0.1, pitch: 0.15)
    stage.options.studio.exposure = 0.5
    var ball = object(.sphere, at: [-0.25, 0.4, -0.6], scale: .init(repeating: 0.6)) { $0.roughness = 0.5 }
    ball.material.baseColor = [0.8, 0.1, 0.05]
    let post = object(.cube, at: [0.3, 0.5, -0.3], scale: [0.12, 1, 0.12], color: 0.05) { $0.roughness = 0.5 }, floor = object(scale: [12, 1, 12], color: 0.4) { $0.roughness = 0.9 }
    for frost: Float in [0.2, 0.45, 0.9] {
      let scene = scene([floor, ball, post, glass(at: [0, 0.6, 0], scale: [1.4, 1.2, 0.02], frost: frost)], StudioWorld(strength: 0.8))
      let view = try stage.picture(scene, name: "frost-\(frost)-view"), still = try stage.picture(scene, .pathTraced, samples: 128, name: "frost-\(frost)-still")
      var off: Float = 0
      for y in stride(from: 50, to: 110, by: 4) {
        for x in stride(from: 72, to: 128, by: 4) { off += simd_reduce_add(simd_abs(view.mean(x..<x + 4, y..<y + 4) - still.mean(x..<x + 4, y..<y + 4))) / (3 * 15 * 14) }
      }
      let grain = view.grain(72..<127, 50..<110)
      print("MEASURED frost \(frost): off by \(off), grain \(grain)")
      XCTAssertLessThan(off, 0.03, "frost \(frost)")
      // Pixels side by side follow different ways. Without a mean of them they differ by 0.03 to 0.06 here, the more the more frost.
      XCTAssertLessThan(grain, 0.018, "frost \(frost)")
      XCTAssertEqual(try stage.picture(scene), view, "frost \(frost): it flickers")
    }
  }

  /// The sun in a picture of the sky, as small as the real one, shines through a pane as brightly in a still, which aims at it, as in the viewport.
  func testTheSunOfASkyPictureShinesThroughGlass() throws {
    let stage = try SurfaceStage(), side = SkyPictureTests.sunSide
    let sky = StudioWorld(image: try SunAimTests.sky([50_000, 45_000, 37_500]) { simd_distance($0, side) < .pi / 720 })
    let floor = object(scale: [12, 1, 12], color: 0.5) { $0.roughness = 0.9 }, pane = glass(at: side / side.y, scale: [3, 0.02, 3])
    // From below the pane.
    stage.camera = OrbitCamera(target: .zero, distance: 1.2, yaw: 0, pitch: 0.6)
    func lit(_ things: [SceneObject]) throws -> (view: Float, still: Float) { try light(stage, scene(things, sky), samples: 64, columns: 90..<110, rows: 70..<90) }
    let open = try lit([floor])
    XCTAssertEqual(open.view / open.still, 1, accuracy: 0.05)
    for beside in [[], [varnished]] {
      let glazed = try lit([floor, pane] + beside)
      print("MEASURED sun under a pane, \(beside.count) varnished: \(glazed), without it \(open)")
      XCTAssertEqual(glazed.view / glazed.still, 1, accuracy: 0.05, "\(beside.count) varnished")
      // The pane mirrors a twelfth of the sun away, which is a little less than half of the light here, and some of the sky.
      XCTAssertEqual(glazed.still / open.still, 0.95, accuracy: 0.02, "\(beside.count) varnished")
    }
  }

  /// The light of a lamp with a size comes through glass, and not through other things in its way. In the viewport glass was as dark as those.
  func testALampShinesThroughGlass() throws {
    let stage = try SurfaceStage()
    var lamp = SceneLight(kind: .area, name: "Lamp", direction: [0, -1, 0], position: [0, 3, 0], intensity: 40)
    lamp.size = [1, 1]
    let floor = object(scale: [12, 1, 12], color: 0.5) { $0.roughness = 0.9 }, pane = glass(at: [0, 1, 0], scale: [3, 0.02, 3])
    // From below the pane.
    stage.camera = OrbitCamera(target: .zero, distance: 1.2, yaw: 0, pitch: 0.6)
    func lit(_ more: [SceneObject]) throws -> (view: Float, still: Float) {
      try light(stage, scene([floor] + more, StudioWorld(strength: 0), lights: [lamp]), samples: 256, columns: 90..<110, rows: 70..<90)
    }
    let open = try lit([])
    XCTAssertEqual(open.view / open.still, 1, accuracy: 0.1)
    for beside in [[], [varnished]] {
      let glazed = try lit([pane] + beside)
      print("MEASURED under a pane, \(beside.count) varnished: \(glazed), without it \(open)")
      XCTAssertEqual(glazed.view / glazed.still, 1, accuracy: 0.1, "\(beside.count) varnished")
      XCTAssertEqual(glazed.still / open.still, 0.92, accuracy: 0.03, "\(beside.count) varnished")
      let dark = try lit([pane, object(.cube, at: [0, 1.5, 0], scale: [3, 0.02, 3], color: 0.5) { $0.roughness = 0.9 }] + beside)
      XCTAssertLessThan(max(dark.view, dark.still), open.still * 0.01, "\(beside.count) varnished")
    }
  }
}
