import XCTest
import simd

@testable import MetalGraphicsMachines
@testable import MetalGraphicsRendering

/// The marks of tyres as they are drawn on the road.
final class SkidMarksGPUTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws {
    stage = try SurfaceStage()
    look(at: .zero)
    stage.options.studio.reflections = false
  }
  /// Straight down on a few metres of road: x to the right, z down.
  private func look(at p: SIMD3<Float>) { stage.camera = OrbitCamera(target: p, distance: 4, yaw: 0, pitch: .pi / 2 - 0.001, projection: .orthographic) }

  /// A tyre that slides with its wheel locked from `from` on, two metres a second, and burns so many W.
  private func slide(from: SIMD3<Float> = [0, 0, -1], way: SIMD2<Float> = [0, 1], ticks: Int = 120, burns: Float = 6000) -> [Scuff] {
    (0..<ticks).map { t in
      let far = 2 * Float(t) / 120
      return Scuff(at: from + SIMD3(way.x, 0, way.y) * far, burns: burns, ahead: way, slides: way * 2)
    }
  }
  private func trail(_ corners: [[Scuff]]) -> SkidTrail {
    let trail = SkidTrail(corners: corners.count)
    for t in corners[0].indices { trail.add(corners.map { $0[t] }) }
    return trail
  }
  private func road(_ trail: SkidTrail?, at tick: Int = .max, place: simd_float4x4 = matrix_identity_float4x4, marked: Bool = true, height: Float = 0) -> RenderScene {
    var floor = SceneObject(shape: .plane, transform: .init(position: [0, height, 0], scale: [2000, 1, 2000]), material: .init(baseColor: [0.5, 0.5, 0.5], roughness: 0.9))
    var state = SurfaceState()
    state.road = marked
    floor.state = state
    var scene = RenderScene(objects: [floor], lights: [SceneLight(kind: .directional, direction: [0.2, 1, 0.3], intensity: 2)])
    if let trail { scene.traces = [RoadTraces(trail: trail, marks: trail.hand(at: tick), smoke: [], seconds: 0, place: place)] }
    return scene
  }
  /// How much darker a place on the road is than without marks.
  private func dark(_ a: Picture, _ b: Picture, _ x: Float, _ z: Float) -> Float {
    let i = Int(100 + x * scale), j = Int(80 + z * scale)
    return 1 - a.mean(i - 1..<i + 2, j - 1..<j + 2).x / b.mean(i - 1..<i + 2, j - 1..<j + 2).x
  }
  private var scale: Float {
    let vp = stage.camera.viewProjection(aspect: 200 / 160)
    return (vp * SIMD4<Float>(1, 0, 0, 0)).x * 100
  }

  func testAStripLiesWhereTheTyreSlid() throws {
    let trail = trail([slide()])
    for mode in [StudioMode.realtime, .pathTraced] {
      let bare = try stage.picture(road(nil), mode, samples: 24), marked = try stage.picture(road(trail), mode, samples: 24, name: "strip \(mode)")
      for z in [Float(-0.6), 0, 0.6] {
        XCTAssertGreaterThan(dark(marked, bare, 0, z), 0.3, "\(mode) \(z)")
        for x in [Float(-0.2), 0.2] { XCTAssertLessThan(abs(dark(marked, bare, x, z)), 0.03, "\(mode) \(x) \(z)") }
      }
      XCTAssertLessThan(abs(dark(marked, bare, 0, -1.2)), 0.03, "\(mode)")
      XCTAssertLessThan(abs(dark(marked, bare, 0, 1.2)), 0.03, "\(mode)")
      // Without a gap or a double line where pieces meet.
      let along = stride(from: Float(-0.6), to: 0.6, by: 0.02).map { dark(marked, bare, 0, $0) }
      XCTAssertLessThan(along.max()! - along.min()!, 0.08, "\(mode)")
    }
  }
  func testOnlyWhatIsRoadAndLevelWithThemHasMarks() throws {
    let trail = trail([slide()]), bare = try stage.picture(road(nil))
    XCTAssertGreaterThan(try stage.picture(road(trail)).difference(bare), 0.002)
    XCTAssertEqual(try stage.picture(road(trail, marked: false)), try stage.picture(road(nil, marked: false)))
    XCTAssertEqual(try stage.picture(road(trail, height: 0.1)), try stage.picture(road(nil, height: 0.1)))
  }
  func testATickShowsWhatWasThereByThen() throws {
    let trail = trail([slide()]), bare = try stage.picture(road(nil)), all = try stage.picture(road(trail)), half = try stage.picture(road(trail, at: 60))
    XCTAssertGreaterThan(dark(half, bare, 0, -0.5), 0.25)
    XCTAssertLessThan(abs(dark(half, bare, 0, 0.5)), 0.03)
    // Back and forth it stays the same, and so it does for one who comes later.
    XCTAssertEqual(try stage.picture(road(trail)), all)
    XCTAssertEqual(try stage.picture(road(trail, at: 60)), half)
    let other = try SurfaceStage()
    (other.camera, other.options) = (stage.camera, stage.options)
    XCTAssertEqual(try other.picture(road(self.trail([slide()]), at: 60)), half)
  }
  /// Drawn tick by tick, or all at once: thousands of marks over each other, so that the table grows and squares fill up.
  func testManyMarksAreTheSameHoweverTheyCome() throws {
    let round = (0..<4).map { c in
      (0..<2400).map { t -> Scuff in
        let a = Float(t) * 0.031 + Float(c), r = 0.5 + 0.25 * Float(c) + 0.1 * sin(Float(t) * 0.0021)
        return Scuff(at: [r * cos(a), 0, r * sin(a)], burns: c == 3 ? 400 : 9000, ahead: [-sin(a), cos(a)], slides: [0, 1])
      }
    }
    let all = trail(round), once = try stage.picture(road(all), name: "round")
    let other = try SurfaceStage(), step = trail(round)
    (other.camera, other.options) = (stage.camera, stage.options)
    for t in stride(from: 40, to: 2400, by: 97) { _ = try other.frame(road(step, at: t)) }
    XCTAssertEqual(try other.picture(road(step)), once)
    XCTAssertEqual(try other.picture(road(step, at: 900)), try stage.picture(road(all, at: 900)))
  }
  /// The road is the vehicle's: turned, moved and larger in the scene.
  func testMarksLieInTheVehiclesPlace() throws {
    let place = SceneTransform(position: [300, 2, -400], rotation: [0, 90, 0], scale: .init(repeating: 2)).matrix
    let trail = trail([slide(from: [0, 0, -0.5], ticks: 60)])
    look(at: [300, 2, -400])
    let bare = try stage.picture(road(nil, height: 2)), marked = try stage.picture(road(trail, place: place, height: 2))
    // z of the vehicle is x of the scene, and all is twice as large.
    for x in [Float(-0.7), 0, 0.6] {
      XCTAssertGreaterThan(dark(marked, bare, x, 0), 0.25, "\(x)")
      XCTAssertGreaterThan(dark(marked, bare, x, 0.12), 0.25, "\(x)")
      XCTAssertLessThan(abs(dark(marked, bare, x, 0.3)), 0.03, "\(x)")
    }
  }
  /// Marks that stay do not start a picture anew.
  func testMarksThatStayDrawNothingAnew() throws {
    let trail = trail([slide()])
    _ = try stage.picture(road(trail, at: 60), .pathTraced, samples: 5)
    XCTAssertEqual(stage.gpu.sampleCount, 5)
    _ = try stage.frame(road(trail, at: 61))
    XCTAssertEqual(stage.gpu.sampleCount, 1)
  }
  /// Not a check but a measurement, with the path of a file in `MEASURE`: ms of the GPU per frame at 1920 by 1080, without and with marks.
  func testMeasuresWhatMarksCost() throws {
    guard let path = ProcessInfo.processInfo.environment["MEASURE"] else { throw XCTSkip("set MEASURE to a file") }
    stage.size = [1920, 1080]
    let stop = trail([Float(-0.7), 0.7, -0.7, 0.7].enumerated().map { i, x in
      (0..<240).map { t in Scuff(at: [x, 0, 6 - Float(t) * 0.08 - (i < 2 ? 0 : 2.2)], burns: 9000, ahead: [0, 1], slides: [0, -10]) }
    })
    let round = trail((0..<4).map { c in
      (0..<3600).map { t -> Scuff in
        let a = Float(t) * 0.031 + Float(c), r = 1.5 + 0.7 * Float(c) + 0.3 * sin(Float(t) * 0.0021)
        return Scuff(at: [r * cos(a), 0, r * sin(a)], burns: c == 3 ? 400 : 9000, ahead: [-sin(a), cos(a)], slides: [0, 1])
      }
    })
    // As the car does it at full throttle in first gear: its rear wheels burn some 20 kW each and circle at 2 m/s for 10 s.
    let donut = trail([Float(1.8), 3.2].map { r in
      (0..<1200).map { t -> Scuff in
        let a = Float(t) / 120 * 0.8, wide = r + 0.1 * a
        return Scuff(at: [wide * cos(a), 0, wide * sin(a)], burns: 20_000, ahead: [-sin(a), cos(a)], slides: [0, 15])
      }
    })
    var lines = [String]()
    for mode in [StudioMode.realtime, .pathTraced] {
      stage.options.studio.mode = mode
      for (name, trail) in [("a stop", stop), ("a donut", donut), ("faint ones over each other", round)] {
        var times = [[Double]](repeating: [], count: 2)
        for i in 0..<160 {
          stage.camera = OrbitCamera(target: [0, 0, 0], distance: 6, yaw: 0.5 + Float(i) * 0.001, pitch: 0.45)
          _ = try stage.frame(road(trail, marked: i % 2 == 1))
          Thread.sleep(forTimeInterval: 0.001)
          if i >= 40, let ms = stage.gpu.lastGPUTimeMilliseconds { times[i % 2].append(ms) }
        }
        let m = times.map { $0.sorted()[$0.count / 2] }
        lines.append(String(format: "%@, %@: %.3f ms bare, %.3f with marks, %.3f more", "\(mode)", name, m[0], m[1], m[1] - m[0]))
      }
    }
    try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
  }
}
