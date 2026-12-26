import XCTest
import simd

@testable import MetalGraphicsRendering

/// What becomes of patterns too fine to see, and of those seen in a mirror.
final class MaterialDistanceTests: XCTestCase {
  /// Light before the tone curve of `ToneCurve.classic`.
  private func light(_ p: SIMD3<Float>) -> Float {
    let v = p.y
    let l = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    return l / max(1 - l, 0.004)
  }

  private func metal(_ height: (inout SurfaceWriter) -> String) throws -> SceneMaterial {
    var g = SurfaceWriter()
    var finish = SurfaceFinish(color: [0.7, 0.7, 0.7], roughness: 0.2)
    finish.graph = g.graph(["baseColor": g.color([0.7, 0.7, 0.7]), "roughness": g.number(0.2), "metallic": g.number(1), "height": height(&g)])
    return try SceneMaterial(finish)
  }

  /// Bumps that a pixel is too wide for still spread the light: a picture of few pixels shows what the
  /// average of a fine one does. Without that the highlight was several times too bright.
  func testSmallBumpsStillSpreadTheLight() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 0.3, yaw: 0.3, pitch: 0.4)
    let looks: [(String, SceneMaterial)] = [
      ("noise", try metal { $0.times($0.noise(scale: 500, detail: 3), $0.number(0.0006)) }),
      ("knurled", try SceneMaterial(SurfacePreset.knurled.finish())),
    ]
    let fine = 1152, coarse = 72, k = fine / coarse
    for (name, look) in looks {
      let ball = SceneObject(shape: .sphere, transform: .init(scale: SIMD3(repeating: 0.1)), material: look)
      let scene = RenderScene(objects: [ball], lights: ReliefTests.lights)
      var still: SIMD2<Float>?
      for mode in [StudioMode.pathTraced, .realtime] {
        stage.size = [fine, fine]
        let near = try stage.picture(scene, mode, samples: 6)
        stage.size = [coarse, coarse]
        let far = try stage.picture(scene, mode, samples: 200)
        var sums = SIMD2<Float>.zero, peaks = SIMD2<Float>.zero
        for y in 0..<coarse {
          for x in 0..<coarse where simd_length((SIMD2(Float(x), Float(y)) + 0.5) / Float(coarse) * 2 - 1) < 0.3 {
            var mean: Float = 0
            for j in 0..<k { for i in 0..<k { mean += light(near[x * k + i, y * k + j]) } }
            let both = SIMD2(mean / Float(k * k), light(far[x, y]))
            sums += both
            peaks = simd_max(peaks, both)
          }
        }
        if name == "noise" {
          XCTAssertEqual(sums.y / sums.x, 1, accuracy: 0.06, "\(name) \(mode)")
          XCTAssertEqual(peaks.y / peaks.x, 1, accuracy: 0.45, "\(name) \(mode)")
        } else {
          // The four sides of a diamond throw four highlights, of which one wide one is the average.
          XCTAssertEqual(sums.y / sums.x, 1, accuracy: 0.25, "\(name) \(mode)")
          XCTAssertLessThan(peaks.y / peaks.x, 1.5, "\(name) \(mode)")
        }
        // The viewport is as bright as the still, seen from near and far. It was up to twice as bright.
        if let still { XCTAssertLessThan(simd_abs(sums / still - 1).max(), 0.12, "\(name): \(sums) \(still)") } else { still = sums }
      }
    }
  }

  /// Cast aluminium is as bright from five metres as from twenty centimetres.
  func testCastMetalKeepsItsBrightness() throws {
    let stage = try SurfaceStage()
    let ball = SceneObject(shape: .sphere, transform: .init(scale: SIMD3(repeating: 0.1)), material: try SceneMaterial(SurfacePreset.cast.finish()))
    let scene = RenderScene(objects: [ball], lights: ReliefTests.lights)
    func brightness(_ distance: Float, _ mode: StudioMode) throws -> Float {
      // The same part of the ball: the middle 60 % of it.
      stage.camera = OrbitCamera(target: .zero, distance: distance, yaw: 0.3, pitch: 0.4)
      stage.size = [900, 900]
      let picture = try stage.picture(scene, mode, samples: 16)
      let radius = Int(0.05 / (distance * 0.41421) * 450 * 0.6)
      var sum: Float = 0, count: Float = 0
      for y in -radius...radius {
        for x in -radius...radius where x * x + y * y <= radius * radius {
          sum += light(picture[450 + x, 450 + y])
          count += 1
        }
      }
      return sum / count
    }
    for mode in [StudioMode.pathTraced, .realtime] {
      let near = try brightness(0.3, mode)
      for distance in [Float(1), 5] { XCTAssertEqual(try brightness(distance, mode) / near, 1, accuracy: 0.08, "\(mode) at \(distance) m") }
    }
  }

  /// A chrome ball over a striped floor mirrors the stripes, unless they are switched off.
  func testMirrorsShowPatterns() throws {
    let stage = try SurfaceStage()
    stage.size = [480, 400]
    stage.camera = OrbitCamera(target: [0, 0.09, 0], distance: 0.6, yaw: 0, pitch: 0.35)
    var g = SurfaceWriter()
    var stripes = SurfaceFinish(color: [0.5, 0.5, 0.5], roughness: 0.6)
    let bars = g.bands(scale: 25, fill: 0.5, softness: 0.1, lay: .flat)
    stripes.graph = g.graph(["baseColor": g.mixed(g.color([0.8, 0.8, 0.8]), g.color([0.05, 0.05, 0.05]), bars), "roughness": g.number(0.6), "metallic": g.number(0)])
    let chrome = SceneMaterial(baseColor: [0.9, 0.9, 0.9], roughness: 0.05, metallic: 1)
    let scene = RenderScene(
      objects: [
        SceneObject(shape: .plane, transform: .init(scale: [2, 1, 2]), material: try SceneMaterial(stripes)),
        SceneObject(shape: .sphere, transform: .init(position: [0, 0.11, 0], scale: SIMD3(repeating: 0.2)), material: chrome),
      ], lights: ReliefTests.lights)
    /// The lower half of the ball, below the mirrored horizon.
    func contrast(_ p: Picture) -> Float { p.grain(180..<300, 235..<262) }
    let still = contrast(try stage.picture(scene, .pathTraced, samples: 64, name: "mirror-still"))
    let on = contrast(try stage.picture(scene, .realtime, name: "mirror-view"))
    stage.options.studio.reflectedPatterns = false
    let off = contrast(try stage.picture(scene, .realtime, name: "mirror-view-off"))
    XCTAssertLessThan(off, still * 0.3)
    XCTAssertEqual(on / still, 1, accuracy: 0.35)
  }

  /// A moving view works out a quarter of what its mirrors show in each frame, and says so until it is
  /// done. At rest it then looks as if it had been drawn at once.
  func testReflectionsSettleAfterAMove() throws {
    let moving = try SurfaceStage(), fresh = try SurfaceStage()
    let chrome = SceneMaterial(baseColor: [0.9, 0.9, 0.9], roughness: 0.05, metallic: 1)
    let scene = RenderScene(
      objects: [
        SceneObject(shape: .plane, transform: .init(scale: [2, 1, 2]), material: try SceneMaterial(SurfacePreset.knurled.finish())),
        SceneObject(shape: .sphere, transform: .init(position: [0, 0.11, 0], scale: SIMD3(repeating: 0.2)), material: chrome),
      ], lights: ReliefTests.lights)
    func view(_ yaw: Float) -> OrbitCamera { OrbitCamera(target: [0, 0.09, 0], distance: 0.6, yaw: yaw, pitch: 0.35) }
    for stage in [moving, fresh] { stage.size = [480, 400] }
    moving.camera = view(0)
    _ = try moving.picture(scene)
    XCTAssertFalse(moving.gpu.isSettling, "the first picture is complete")
    for i in 1...3 {
      moving.camera = view(Float(i) * 0.1)
      _ = try moving.picture(scene)
      XCTAssertTrue(moving.gpu.isSettling)
    }
    var frames = 0
    while moving.gpu.isSettling, frames < 10 { _ = try moving.picture(scene); frames += 1 }
    XCTAssertEqual(frames, 3)
    fresh.camera = view(0.3)
    let settled = try moving.picture(scene), whole = try fresh.picture(scene)
    moving.camera = view(0.4)
    _ = try moving.picture(scene)
    XCTAssertFalse(moving.gpu.isSettling, "a change after a rest may be the only one, so it is drawn whole")
    let off = zip(settled.bytes, whole.bytes).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    XCTAssertLessThan(Double(off) / Double(whole.bytes.count), 0.3)
  }

  /// A flat floor seen at an angle has no rows of the pattern's average in it.
  func testNoRowsOfAFloorAreMissed() throws {
    let stage = try SurfaceStage()
    stage.size = [600, 400]
    var g = SurfaceWriter()
    var look = SurfaceFinish(color: [0.5, 0.5, 0.5], roughness: 1)
    // Stripes along the view: every row of pixels looks like the next one.
    let bars = g.bands(scale: 10, fill: 0.5, softness: 0.05, lay: .flat)
    look.graph = g.graph(["baseColor": g.mixed(g.color([0.9, 0.9, 0.9]), g.color([0.02, 0.02, 0.02]), bars), "roughness": g.number(1), "metallic": g.number(0)])
    let scene = RenderScene(objects: [SceneObject(shape: .plane, transform: .init(scale: [4, 1, 4]), material: try SceneMaterial(look))], lights: ReliefTests.lights)
    for pitch in [Float(0.3), 0.35, 0.4, 0.5] {
      stage.camera = OrbitCamera(target: [0, 0, 0], distance: 0.6, yaw: 0, pitch: pitch)
      let p = try stage.picture(scene, .realtime, name: "floor-\(pitch)")
      var worst: Float = 0
      for y in 201..<398 {
        // Differs from the rows above and below it at the same time.
        var off: Float = 0
        for x in 0..<600 { off += max(0, min(abs(p[x, y].y - p[x, y - 1].y), abs(p[x, y].y - p[x, y + 1].y))) }
        worst = max(worst, off / 600)
      }
      XCTAssertLessThan(worst, 0.04, "pitch \(pitch)")
    }
  }
}
