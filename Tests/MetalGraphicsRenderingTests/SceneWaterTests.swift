import Foundation
import MetalGraphicsEffects
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Water in pictures: triangles that the GPU gives for each of them, and colour by how far light goes through it.
final class SceneWaterTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws { stage = try SurfaceStage() }
  override func tearDown() { stage = nil }

  private let id = UUID()
  private let clear = WaterLook(color: .one)
  /// A box whose top has waves of some height. Its sides lie apart from each other, as those of a cube do.
  private func box(_ low: SIMD3<Float>, _ high: SIMD3<Float>, waves: Float = 0, cells n: Int = 40) throws -> WaterMesh {
    var points = [SIMD3<Float>](), normals = [SIMD3<Float>](), triangles = [UInt32]()
    let size = high - low
    func height(_ x: Float, _ z: Float) -> Float { waves * sin(9 * x) * cos(7 * z) }
    for axis in 0..<3 {
      for up in [false, true] {
        let top = axis == 1 && up, m = top && waves > 0 ? n : 1, first = UInt32(points.count), u = (axis + 1) % 3, v = (axis + 2) % 3
        for j in 0...m {
          for i in 0...m {
            var p = up ? high : low, normal = SIMD3<Float>.zero
            p[u] = low[u] + size[u] * Float(i) / Float(m)
            p[v] = low[v] + size[v] * Float(j) / Float(m)
            normal[axis] = up ? 1 : -1
            if top, waves > 0 {
              normal = simd_normalize([-9 * waves * cos(9 * p.x) * cos(7 * p.z), 1, 7 * waves * sin(9 * p.x) * sin(7 * p.z)])
              p.y += height(p.x, p.z)
            }
            points.append(p)
            normals.append(normal)
          }
        }
        for j in 0..<m {
          for i in 0..<m {
            let a = first + UInt32(j * (m + 1) + i), b = a + 1, c = a + UInt32(m + 1), d = c + 1
            triangles += up ? [a, b, d, a, d, c] : [a, d, b, a, c, d]
          }
        }
      }
    }
    return try WaterMesh(points, normals: normals, triangles: triangles, on: stage.device)
  }
  private func scene(_ objects: [SceneObject], _ mesh: WaterMesh?, _ look: WaterLook? = nil, world: StudioWorld? = nil, lights: [SceneLight] = []) throws -> RenderScene {
    var scene = RenderScene(objects: objects, lights: lights)
    scene.world = try world ?? HairTracingTests.evenWorld(0.5)
    if let mesh { scene.water = [SceneWater(id: id, mesh: mesh, look: look ?? clear)] }
    return scene
  }
  private func floor(_ color: Float = 0.5, at y: Float = -1) -> SceneObject { SceneObject(shape: .plane, transform: .init(position: [0, y, 0], scale: [12, 1, 12]), color: .init(repeating: color)) }

  /// It looks as a cube of glass does that bends light as water does.
  func testABoxOfWaterLooksLikeOneOfGlass() throws {
    var cube = SceneObject(shape: .cube, transform: .init(position: [0, 0, 0], scale: [1.2, 0.8, 1]))
    cube.material = SceneMaterial(baseColor: .one, roughness: 0.035)
    (cube.material.transmission, cube.material.ior) = (1, 1.333)
    let water = try box([-0.6, -0.4, -0.5], [0.6, 0.4, 0.5])
    for mode in [StudioMode.realtime, .pathTraced] {
      let samples = mode == .pathTraced ? 64 : 1
      let a = try stage.picture(try scene([floor(), cube], nil), mode, samples: samples, name: "water-glass-\(mode)")
      let b = try stage.picture(try scene([floor()], water), mode, samples: samples, name: "water-box-\(mode)")
      XCTAssertLessThan(a.difference(b), mode == .pathTraced ? 0.012 : 0.004, "\(mode)")
      let none = try stage.picture(try scene([floor()], nil), mode, samples: samples)
      XCTAssertGreaterThan(a.difference(none), 0.01, "\(mode)")
    }
  }

  /// Nothing but water asks for more than the plain viewport can draw, whatever its mode: it is there with no sky, and among plain things.
  func testAPlainSceneShowsIt() throws {
    let water = try box([-0.6, -0.4, -0.5], [0.6, 0.4, 0.5])
    // What stands for its effect is not drawn, and does not hide it.
    var tank = SceneObject(shape: .sphere, id: id)
    tank.effect = .tank
    for objects in [[floor()], [], [floor(), tank]] {
      for mode in [StudioMode.classic, .realtime] {
        var plain = RenderScene(objects: objects, lights: [SceneLight(kind: .directional, direction: [-0.8, 1.2, 0.7])])
        let without = objects.isEmpty ? nil : try stage.picture(plain, mode)
        plain.water = [SceneWater(id: id, mesh: water, look: WaterLook(color: [0.3, 0.6, 0.8], depth: 0.5))]
        let with = try stage.picture(plain, mode)
        if let without { XCTAssertGreaterThan(with.difference(without), 0.005, "\(mode)") }
      }
    }
  }

  /// Light loses e⁻ˣ on its way through it, each colour its own part, and the viewport shows that as a still does.
  func testItTakesColourByItsDepth() throws {
    stage.camera = OrbitCamera(target: .zero, distance: 4, yaw: 0, pitch: 1.5)
    // 0.5 of display colour is 0.214 of light: that much is left after 0.4 m.
    let look = WaterLook(color: [0.5, 0.5, 0.5], depth: 0.4), half: Float = 0.2140
    for depth: Float in [0.1, 0.4, 0.8] {
      let water = try box([-6, -depth, -6], [6, 0, 6])
      for (what, mode, samples) in [("viewport", StudioMode.realtime, 1), ("still", .pathTraced, 64)] {
        let with = try stage.light(try scene([], water, look), mode, samples: samples, columns: 90..<110), without = try stage.light(try scene([], water), mode, samples: samples, columns: 90..<110)
        print("MEASURED \(what), \(depth) m deep: \(with / without) of the light, of what goes in \(pow(half, depth / 0.4)) gets through")
        // Each side mirrors 2% of the light, and what the far one mirrors goes through the water twice.
        let left = pow(half, depth / 0.4), wanted = 0.0203 + 0.9797 * 0.9797 * left + 0.0203 * 0.9797 * 0.9797 * left * left
        XCTAssertEqual(with / without / wanted, 1, accuracy: 0.05, "\(what), \(depth) m")
      }
    }
  }

  /// Red goes first in clean water: at 5 m what is white below looks blue-green.
  func testCleanWaterTurnsBlueWithItsDepth() throws {
    let left = exp(-5 * SceneWater.absorption(WaterLook()))
    XCTAssertEqual(left.x, 0.18, accuracy: 0.03)
    XCTAssertEqual(left.y, 0.76, accuracy: 0.03)
    XCTAssertEqual(left.z, 0.955, accuracy: 0.03)
  }

  /// A pool with waves, a floor and something in it: the viewport is within a tenth of a still.
  func testAPoolLooksAlikeInTheViewportAndInAStill() throws {
    let crate = SceneObject(shape: .cube, transform: .init(position: [0.3, -0.35, 0.1], rotation: [0, 30, 0], scale: .init(repeating: 0.4)), color: [0.7, 0.35, 0.15])
    let water = try box([-1.5, -0.61, -1.5], [1.5, -0.2, 1.5], waves: 0.02)
    for (what, look) in [("clear", clear), ("tinted", WaterLook(color: [0.4, 0.8, 0.85], depth: 1)), ("green", WaterLook(color: [0.3, 0.4, 0.3], depth: 0.5))] {
    let pool = try scene([floor(0.6, at: -0.6), crate], water, look)
    for pitch: Float in [1.2, 0.6, 0.3] {
      stage.camera = OrbitCamera(target: [0, -0.3, 0], distance: 3, yaw: 0.4, pitch: pitch)
      let still = try stage.light(pool, .pathTraced, samples: 128, columns: 40..<160, rows: 60..<120), view = try stage.light(pool, columns: 40..<160, rows: 60..<120)
      _ = try stage.picture(pool, .realtime, name: "pool-\(what)-\(pitch)-view")
      _ = try stage.picture(pool, .pathTraced, samples: 128, name: "pool-\(what)-\(pitch)-still")
      print("MEASURED \(what) pool, pitch \(pitch): viewport \(view), still \(still)")
      XCTAssertEqual(view / still, 1, accuracy: 0.1, "\(what), pitch \(pitch)")
    }
    }
  }

  /// Water that moves gives other triangles for each picture. The rest of the scene stays as it was laid out, and no triangle of an earlier picture is left.
  func testEachPictureHasItsOwnTriangles() throws {
    let still = [floor()]
    _ = try stage.picture(try scene(still, try box([-0.5, -0.5, -0.5], [0.5, 0.1, 0.5], waves: 0.05)))
    let built = stage.gpu.geometryBuilds
    for i in 1...8 {
      let k = Float(i) / 8
      let moved = try scene(still, try box([-0.5 + k, -0.5, -0.5], [0.5 + k, 0.1, 0.5], waves: 0.05, cells: 40 - 2 * i))
      let picture = try stage.picture(moved)
      let fresh = try SurfaceStage()
      XCTAssertEqual(picture, try fresh.picture(moved), "picture \(i)")
    }
    XCTAssertEqual(stage.gpu.geometryBuilds, built)
    // Without triangles there is nothing of it, and with many more it gets more room.
    let none = try WaterMesh([], normals: [], triangles: [], on: stage.device)
    XCTAssertEqual(try stage.picture(try scene(still, none)), try stage.picture(try scene(still, nil)))
    let large = try scene(still, try box([-0.5, -0.5, -0.5], [0.5, 0.1, 0.5], waves: 0.05, cells: 200))
    XCTAssertEqual(try stage.picture(large), try SurfaceStage().picture(large))
  }

  /// With its effect hidden it is not there, and hiding other things leaves it.
  func testItIsHiddenWithItsEffect() throws {
    let water = try scene([floor()], try box([-0.5, -0.5, -0.5], [0.5, 0.1, 0.5]))
    let shown = try stage.picture(water)
    stage.options.hidden = [id]
    XCTAssertEqual(try stage.picture(water), try stage.picture(try scene([floor()], nil)))
    stage.options.hidden = [UUID()]
    XCTAssertEqual(try stage.picture(water), shown)
    var tank = SceneObject(shape: .sphere, id: id)
    tank.effect = .tank
    var whole = water
    whole.objects.append(tank)
    stage.options.hidden = []
    XCTAssertEqual(try stage.picture(whole), shown)
    stage.options.hidden = [id]
    XCTAssertEqual(try stage.picture(whole), try stage.picture(try scene([floor()], nil)))
  }
}
