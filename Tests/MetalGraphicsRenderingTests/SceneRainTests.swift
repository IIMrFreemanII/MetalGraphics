import Foundation
import MetalGraphicsEffects
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Rain in pictures: drops that are made for whoever looks.
final class SceneRainTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws { stage = try SurfaceStage() }
  override func tearDown() { stage = nil }

  private let id = UUID()
  private func rain(_ rate: Float = 50, seconds: Double = 100, spray: [RainFall.Drop] = []) throws -> SceneRain {
    SceneRain(id: id, fall: RainFall(rate: rate), tops: try TopMap(middle: .zero, size: [8, 8], cell: 0.1, ground: 0), seconds: seconds, open: 0.01, spray: spray)
  }
  /// Before a dark wall, with light from behind the camera.
  private func scene(_ rain: SceneRain?) throws -> RenderScene {
    var scene = RenderScene(objects: [
      SceneObject(shape: .plane, transform: .init(scale: [30, 1, 30]), color: .init(repeating: 0.05)),
      SceneObject(shape: .cube, transform: .init(position: [0, 5, -12], scale: [40, 10, 0.2]), color: .init(repeating: 0.02)),
    ], lights: [])
    scene.world = try HairTracingTests.evenWorld(0.8)
    scene.rain = rain.map { [$0] } ?? []
    return scene
  }

  /// The same drops brighten a dark wall as much in the viewport as in a still, though there it has fewer that are larger.
  func testItLooksAlikeInTheViewportAndInAStill() throws {
    stage.camera = OrbitCamera(target: [0, 1.5, 0], distance: 6, yaw: 0, pitch: 0.05)
    var brighter = [Float]()
    for (mode, samples) in [(StudioMode.realtime, 1), (.pathTraced, 32)] {
      func light(_ rain: SceneRain?) throws -> Float { try stage.light(try scene(rain), mode, samples: samples, columns: 20..<180, rows: 20..<100) }
      let dry = try light(nil), wet = try light(try rain())
      brighter.append(wet - dry)
      print("MEASURED \(mode): \(dry) dry, \(wet) in the rain")
      XCTAssertGreaterThan(wet, dry * 1.05)
      let now = try stage.picture(try scene(try rain()), mode, samples: samples, name: "rain-\(mode)"), later = try stage.picture(try scene(try rain().after(1 / 60)), mode, samples: samples)
      XCTAssertGreaterThan(now.difference(later), 0.004, "they fall")
    }
    XCTAssertEqual(brighter[0] / brighter[1], 1, accuracy: 0.25)
  }

  /// Nothing is made anew for whoever looks at the same rain from the same place.
  func testDropsAreMadeOnceForEachLook() throws {
    let device = stage.device, wet = try scene(try rain()), camera = OrbitCamera()
    var store = RainStore()
    let first = try store.water(wet, camera, aspect: 1.5, live: true, on: device)
    XCTAssertEqual(first.map(\.id), [id])
    XCTAssert(try store.water(wet, camera, aspect: 1.5, live: true, on: device)[0].mesh === first[0].mesh)
    var next = camera
    next.orbit(delta: [30, 0])
    XCTAssert(try store.water(wet, next, aspect: 1.5, live: true, on: device)[0].mesh !== first[0].mesh)
    XCTAssertEqual(try store.water(scene(nil), camera, aspect: 1.5, live: true, on: device), [])
  }

  /// Beside surfaces with relief, which are laid out in the background, rain comes and goes without that being done again.
  func testItKeepsWhatIsLaidOut() throws {
    let gpu = stage.gpu, ready = DispatchSemaphore(value: 0)
    gpu.onGeometryReady = { ready.signal() }
    var dry = try scene(nil), wall = SceneObject(shape: .cube, transform: .init(position: [0, 1, -3]))
    wall.material.relief = MaterialRelief(depth: 0.001, detail: 0.0003)
    dry.objects.append(wall)
    func draw(_ rain: SceneRain, hidden: Set<UUID> = []) throws -> Bool {
      var scene = dry
      scene.rain = [rain]
      guard gpu.prepareGeometry(scene: scene, hidden: hidden) else { return false }
      var options = SceneDrawOptions()
      (options.studio.mode, options.hidden) = (.realtime, hidden)
      _ = try gpu.render(scene: scene, camera: stage.camera, selected: nil, options: options, pixelSize: [64, 40])
      return true
    }
    XCTAssertFalse(try draw(rain()))
    XCTAssertEqual(ready.wait(timeout: .now() + 20), .success)
    XCTAssertTrue(try draw(rain()))
    let builds = gpu.geometryBuilds
    for (i, rate) in [Float(1), 5, 25, 100, 200].enumerated() {
      let spray = (0..<2000 * i).map { RainFall.Drop(position: [Float($0) * 0.001, 1, 0], velocity: [1, 1, 0], diameter: 2) }
      XCTAssertTrue(try draw(rain(rate, seconds: Double(i), spray: spray)), "\(rate) mm/h")
    }
    // None in view.
    stage.camera = OrbitCamera(target: [0, -100, 0])
    XCTAssertTrue(try draw(rain()))
    XCTAssertEqual(gpu.geometryBuilds, builds)
    // Hidden, there is no room for it.
    XCTAssertFalse(try draw(rain(), hidden: [id]))
    XCTAssertEqual(ready.wait(timeout: .now() + 20), .success)
    XCTAssertTrue(try draw(rain(), hidden: [id]))
    XCTAssertEqual(gpu.geometryBuilds, builds + 1)
    XCTAssertTrue(try draw(rain(seconds: 7), hidden: [id]))
  }

  /// The drops around a camera are in its picture, and what wheels throw up is there for all of them.
  func testACameraGetsTheDropsInItsPicture() throws {
    let thrown = (0..<500).map { RainFall.Drop(position: [Float($0) * 0.001, 1, 0], velocity: [1, 1, 0], diameter: 2) }
    let camera = OrbitCamera(target: [0, 1.5, 0], distance: 6, yaw: 0.3, pitch: 0.1), wet = try rain(spray: thrown)
    let seen = wet.drops(seen: camera, aspect: 1.6, live: false), m = camera.viewProjection(aspect: 1.6)
    XCTAssertEqual(Array(seen.drops.suffix(500)), thrown)
    let own = seen.drops.dropLast(500)
    let inside = own.count { drop in
      let p = m * SIMD4(drop.position, 1)
      return p.w > 0 && abs(p.x) <= p.w && abs(p.y) <= p.w
    }
    print("MEASURED \(own.count) drops, \(inside) in the picture")
    XCTAssertGreaterThan(inside, own.count / 3)
    // The corner of the picture is in it.
    let more = wet.drops(seen: camera, aspect: 1.6, live: false).drops.count
    XCTAssertEqual(more, seen.drops.count)
    let live = wet.drops(seen: camera, aspect: 1.6, live: true)
    XCTAssertLessThan(live.drops.count, own.count / 2)
    XCTAssertEqual(wet.after(0.5).spray[0].position, [0.5, 1.5, 0])
    // A camera without a perspective looks from everywhere: the rain is around what it looks at.
    var flat = camera
    flat.projection = .orthographic
    let around = wet.drops(seen: flat, aspect: 1.6, live: false).drops.dropLast(500)
    XCTAssert(around.contains { $0.position.z > 2 } && around.contains { $0.position.z < -2 })
  }
}
