import Foundation
import Metal
import MetalGraphicsEffects
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Flames in pictures: how bright glowing soot is by Planck's law, the light that a fire throws on things, and the viewport against the path tracer.
final class AirFireGPUTests: XCTestCase {
  private var stage: SurfaceStage!
  override func setUpWithError() throws {
    stage = try SurfaceStage()
    stage.size = [160, 120]
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0)
  }
  override func tearDown() { stage = nil }

  private let speck = SceneObject(shape: .cube, transform: .init(position: [0, 0, -60], scale: .init(repeating: 0.01)), color: [0.5, 0.5, 0.5])

  /// Flames that a function gives: kelvins, grams of soot and megawatts, both for each cubic metre.
  private func fire(_ look: FireLook = FireLook(blue: 0), cell: Float = 1 / 32, smoke: (SIMD3<Float>) -> Float = { _ in 0 }, _ flames: @escaping (SIMD3<Float>) -> SIMD3<Float>) throws -> SceneSmoke {
    let box = try AirBox(bottom: -1, size: [2, 2, 2], cell: cell)
    return SceneSmoke(id: UUID(), volume: try AirVolume(box, on: stage.device, density: smoke, fire: flames), look: SmokeLook(color: .init(repeating: 0.5)), fire: look)
  }
  private func scene(_ smoke: [SceneSmoke], _ objects: [SceneObject] = [], lights: [SceneLight] = []) -> RenderScene {
    var scene = RenderScene(objects: objects + [speck], lights: lights)
    scene.world = StudioWorld(image: nil, strength: 0)
    scene.smoke = smoke
    return scene
  }
  /// The mean light of a part of the last path traced picture.
  private func traced(_ x: Range<Int>, _ y: Range<Int>) throws -> SIMD3<Float> {
    let p = try XCTUnwrap(stage.gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self)
    var sum = SIMD3<Double>.zero
    for j in y { for i in x { let c = p[j * stage.size.x + i]; sum += SIMD3(Double(c.x), Double(c.y), Double(c.z)) } }
    return SIMD3<Float>(sum / Double(x.count * y.count))
  }
  /// The same from what the viewport shows.
  private func shown(_ picture: Picture, _ x: Range<Int>, _ y: Range<Int>) -> SIMD3<Float> {
    func linear(_ s: Float) -> Float {
      let l = s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
      return l / max(1 - l, 1e-3)
    }
    var sum = SIMD3<Float>.zero
    for j in y { for i in x { let c = picture[i, j]; sum += [linear(c.x), linear(c.y), linear(c.z)] } }
    return sum / Float(x.count * y.count)
  }

  /// Red, green and blue of a black body, in 10,000 cd/m²: Planck's law times what an eye sees (CIE 1931), for a camera set for lamps of 3200 K.
  private let black: [(kelvins: Float, light: SIMD3<Float>)] = [
    (1500, [1.857, 0.4475, 0.0059]), (1800, [23.2, 8.445, 1.469]), (2100, [139.1, 68.44, 23.62]),
  ]

  /// A slab of soot shines like a black body as far as it is dense: 1 - e^-depth of it, 8.7 m² for each gram.
  func testGlowingSootIsAsBrightAsPlancksLawSays() throws {
    stage.camera.projection = .orthographic
    let x = 40..<120, y = 30..<90
    for (kelvins, light) in black {
      for depth in [0.2, 2] as [Float] {
        let right = light * (1 - exp(-depth)), brightness = 0.5 / right.x
        let slab = try fire(FireLook(brightness: brightness / VolumeUniform.dusk, blue: 0)) { [kelvins, abs($0.z) < 0.25 ? depth / 0.5 / 8.7 : 0, 0] }
        let view = shown(try stage.picture(scene([slab])), x, y)
        _ = try stage.picture(scene([slab]), .pathTraced, samples: 60)
        let path = try traced(x, y), want = right * brightness
        print("MEASURED \(kelvins) K, \(depth) deep: right \(want), viewport \(view), path tracer \(path)")
        for (name, got) in [("viewport", view), ("path tracer", path)] {
          // What is behind the slab shines through a thin one in the viewport, which has a blue there.
          for c in 0..<3 where c < 1 || depth > 1 || name == "path tracer" { XCTAssertEqual(got[c], want[c], accuracy: 0.03 * want[c] + 0.006, "\(name), \(kelvins) K, \(depth) deep, colour \(c)") }
        }
      }
    }
  }

  /// A small thin flame lights a wall as a lamp of the same strength does.
  func testAFlameLightsAWallAsALampDoes() throws {
    let at = SIMD3<Float>(0.7, 0.1, 0.2), radius: Float = 0.15, cell: Float = 1 / 64, soot: Float = 0.005, side = FireLook(brightness: 20, blue: 0)
    var wall = SceneObject(shape: .cube, transform: .init(position: [0, 0, -1.3], scale: [6, 6, 0.1]), color: [0.8, 0.8, 0.8])
    wall.material.roughness = 0.9
    let flame = try fire(side, cell: cell) { [1800, simd_distance($0, at) < radius ? soot : 0, 0] }
    // What it gives off to each side: so much for each cubic metre that glows. It is so thin that nearly all of it gets out.
    var volume: Float = 0
    for i in 0..<(128 * 128 * 128) {
      let p = SIMD3(Float(i % 128), Float(i / 128 % 128), Float(i / 16384)) * cell + 0.5 * cell - 1
      if simd_distance(p, at) < radius { volume += cell * cell * cell }
    }
    let power = black[1].light * side.brightness * VolumeUniform.dusk * soot * 8.7 * volume, most = power.max()
    func shows(_ v: Float) -> Float { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }
    let color = SIMD3(shows(power.x / most), shows(power.y / most), shows(power.z / most))
    let lamp = SceneLight(kind: .point, position: at, color: color, intensity: most, range: 100)
    // A part of the wall that no flame is seen before.
    let parts = [(30..<50, 50..<70), (60..<80, 20..<40), (60..<80, 80..<100)]
    for mode in [StudioMode.realtime, .pathTraced] {
      func light(_ s: RenderScene) throws -> [SIMD3<Float>] {
        let p = try stage.picture(s, mode, samples: 400)
        return try parts.map { mode == .pathTraced ? try traced($0.0, $0.1) : shown(p, $0.0, $0.1) }
      }
      let by = (lamp: try light(scene([], [wall], lights: [lamp])), flame: try light(scene([flame], [wall])))
      for (n, (l, f)) in zip(by.lamp, by.flame).enumerated() {
        print("MEASURED \(mode), part \(n): by the lamp \(l), by the flame \(f)")
        XCTAssertGreaterThan(l.x, 0.05)
        XCTAssertEqual(f.x / l.x, 1, accuracy: 0.05, "\(mode), part \(n)")
        XCTAssertEqual(f.y / l.y, 1, accuracy: 0.08, "\(mode), part \(n)")
      }
    }
  }

  /// A flame the size of a campfire's: tongues around a hollow middle, thinner and cooler towards their tips.
  private func tongues(_ look: FireLook) throws -> SceneSmoke {
    try fire(look, smoke: { p in p.y > 0 ? 0.05 * max(0, 1 - simd_length(SIMD2(p.x, p.z)) / 0.4) : 0 }) { p in
      let up = p.y + 1, r = simd_length(SIMD2(p.x, p.z)), wide = 0.28 * (1 - up / 1.1), turn = atan2(p.z, p.x)
      guard up > 0.05, up < 1.1 else { return [300, 0, 0] }
      let sheet = max(0, 1 - abs(r - wide * (0.8 + 0.2 * sin(5 * turn + 9 * up))) / 0.06)
      return [1200 + 600 * sheet, 0.25 * sheet * min(1, up / 0.3), 1.2 * sheet]
    }
  }
  private func thing(_ shape: SceneShape, _ at: SIMD3<Float>, _ size: SIMD3<Float>, _ color: SIMD3<Float>) -> SceneObject {
    var o = SceneObject(shape: shape, transform: .init(position: at, scale: size), color: color)
    o.material.roughness = 0.8
    return o
  }

  /// Such a flame on a floor, with a box and a ball beside it: the viewport gives the picture of the path tracer.
  func testTheViewportMatchesThePathTracer() throws {
    stage.camera = OrbitCamera(target: [0, -0.3, 0], distance: 3.4, yaw: 0.3, pitch: 0.3)
    let things = [thing(.plane, [0, -1, 0], [12, 1, 12], [0.6, 0.55, 0.5]), thing(.cube, [0.8, -0.75, 0], [0.4, 0.5, 0.5], [0.5, 0.5, 0.5]),
                  thing(.sphere, [-0.8, -0.75, 0.3], [0.5, 0.5, 0.5], [0.7, 0.7, 0.7])]
    let flame = try tongues(FireLook(brightness: 0.5))
    let view = try stage.picture(scene([flame], things), name: "fire-view")
    _ = try stage.picture(scene([flame], things), .pathTraced, samples: 500, name: "fire-path")
    let all = (0..<160, 0..<120), path = try traced(all.0, all.1), seen = shown(view, all.0, all.1)
    print("MEASURED campfire on average: viewport \(seen), path tracer \(path), off by \(simd_length(seen - path) / simd_length(path))")
    XCTAssertLessThan(simd_length(seen - path) / simd_length(path), 0.1, "the average colour of the picture")
    for (name, x, y) in [("floor", 66..<94, 92..<104), ("flame", 72..<88, 40..<80)] {
      let v = shown(view, x, y), p = try traced(x, y)
      print("MEASURED \(name): viewport \(v), path tracer \(p)")
      XCTAssertEqual(v.x / p.x, 1, accuracy: 0.15, name)
      XCTAssertEqual(v.y / p.y, 1, accuracy: 0.15, name)
    }
  }

  /// A ball full of hot soot and the smoke that this is shines from its outside: what is around it gets as much light as in the path tracer. So it does when half of it has burnt out.
  func testAFireballShinesFromItsOutside() throws {
    stage.camera = OrbitCamera(target: [0, -0.5, 0], distance: 4.2, yaw: 0.3, pitch: 0.5)
    let things = [thing(.plane, [0, -1, 0], [12, 1, 12], [0.6, 0.55, 0.5])]
    for (name, burns) in [("whole", { _ in true }), ("half", { $0.x < 0 })] as [(String, (SIMD3<Float>) -> Bool)] {
      for soot in [1, 4] as [Float] {
        func inside(_ p: SIMD3<Float>) -> Float { simd_smoothstep(0.62, 0.55, simd_length(p - [0, -0.35, 0])) }
        var ball = try fire(FireLook(brightness: 0.02, blue: 0), smoke: { soot * inside($0) }) { [1700, burns($0) ? soot * inside($0) : 0, 0] }
        ball.look = SmokeLook(color: .init(repeating: 0.2))
        let view = try stage.picture(scene([ball], things), name: "ball-view-\(name)-\(soot)")
        _ = try stage.picture(scene([ball], things), .pathTraced, samples: 300, name: "ball-path-\(name)-\(soot)")
        var seen: [String: Float] = [:]
        for (place, x, y) in [("front", 70..<90, 100..<115), ("left", 8..<28, 60..<75), ("right", 132..<152, 60..<75)] {
          let v = shown(view, x, y).x, p = try traced(x, y).x
          print("MEASURED fireball \(name), \(soot) g/m³, \(place): viewport \(v), path tracer \(p), \(v / p)")
          seen[place] = v
          // On its burnt out side it is dark, which the viewport knows only roughly.
          if name == "whole" || place == "left" { XCTAssertEqual(v / p, 1.05, accuracy: 0.2, "\(name), \(soot), \(place)") }
        }
        if name == "half" { XCTAssertLessThan(seen["right"]!, 0.25 * seen["left"]!, "\(soot)") }
      }
    }
  }

  /// Pixels that lie together share the rays that ask for the light of a fire. On a floor of triangles smaller than a pixel they give the light and the shadows of one of two.
  func testFineTrianglesAreLitAsLargeOnesAre() throws {
    stage.camera = OrbitCamera(target: [0, -0.6, 0], distance: 3, yaw: 0.3, pitch: 0.6)
    let flame = try tongues(FireLook(brightness: 0.5)), box = thing(.cube, [0.7, -0.7, 0.2], [0.3, 0.6, 0.3], [0.5, 0.5, 0.5])
    func floor(_ cells: Int) throws -> SceneObject {
      var points: [SIMD3<Float>] = [], corners: [UInt32] = []
      for j in 0...cells { for i in 0...cells { points.append([Float(i) / Float(cells) - 0.5, 0, Float(j) / Float(cells) - 0.5]) } }
      for j in 0..<cells {
        for i in 0..<cells {
          let a = UInt32(j * (cells + 1) + i), b = a + UInt32(cells + 1)
          corners += [a, b, a + 1, a + 1, b, b + 1]
        }
      }
      var o = thing(.mesh, [0, -1, 0], [4, 1, 4], [0.6, 0.55, 0.5])
      o.mesh = try SceneMesh(positions: points, indices: corners)
      return o
    }
    let large = try stage.picture(scene([flame], [floor(1), box]), name: "floor-large"), fine = try stage.picture(scene([flame], [floor(300), box]), name: "floor-fine")
    var sum: (large: Float, off: Float) = (0, 0), astray = 0, all = 0
    for y in 70..<118 {
      for x in 4..<156 {
        let a = shown(large, x..<(x + 1), y..<(y + 1)).x, b = shown(fine, x..<(x + 1), y..<(y + 1)).x
        sum.large += a; sum.off += b - a; all += 1
        if abs(b - a) > 0.1 * a + 0.004 { astray += 1 }
      }
    }
    print("MEASURED fine triangles: \(100 * sum.off / sum.large)% more light, \(astray) of \(all) pixels off by more than a tenth")
    XCTAssertGreaterThan(sum.large / Float(all), 0.02)
    XCTAssertEqual(sum.off / sum.large, 0, accuracy: 0.01)
    XCTAssertLessThan(astray, all / 50, "but for the edges of the shadows")
  }

  /// A polished floor beside a fire shows a box as the fire lights it.
  func testAMirrorShowsWhatTheFireLights() throws {
    stage.camera = OrbitCamera(target: [0.5, -0.9, 0], distance: 2, yaw: -0.8, pitch: 0.25)
    var floor = thing(.plane, [0, -1, 0], [6, 1, 6], [0.9, 0.9, 0.9])
    (floor.material.metallic, floor.material.roughness) = (1, 0.05)
    let flame = try tongues(FireLook(brightness: 0.5)), box = thing(.cube, [0.8, -0.8, 0], [0.4, 0.4, 0.6], [0.7, 0.7, 0.7])
    let view = try stage.picture(scene([flame], [floor, box]), name: "mirror-view")
    _ = try stage.picture(scene([flame], [floor, box]), .pathTraced, samples: 400, name: "mirror-path")
    // The lit side of the box in the floor against the floor beside it, on which the viewport also shows a soft highlight of the fire.
    let on = (90..<98, 74..<86), beside = (104..<110, 74..<86)
    let seen = shown(view, on.0, on.1).x - shown(view, beside.0, beside.1).x, path = try traced(on.0, on.1).x - traced(beside.0, beside.1).x
    print("MEASURED a lit box in a polished floor: viewport \(seen), path tracer \(path)")
    XCTAssertGreaterThan(path, 0.5)
    XCTAssertEqual(seen / path, 1, accuracy: 0.25)
  }

  /// Where the gas is ever richer towards one side, the glow gathers in sheets across it: three times as bright where they are, dark between them, and as much light in all as without
  /// them, as long as they are thin enough not to shade themselves. Along the view they cannot be told apart, and nothing changes.
  func testSheetsGatherTheGlowAndKeepItsLight() throws {
    stage.camera.projection = .orthographic
    // A metre is 48.3 pixels wide, and a sheet comes each half a metre, or 16 cells: these columns show two whole times.
    let x = 56..<104, y = 30..<90, box = try AirBox(bottom: -1, size: [2, 2, 2], cell: 1.0 / 32)
    func slab(_ sheets: Float, _ rich: @escaping (SIMD3<Float>) -> Float) throws -> SceneSmoke {
      let volume = try AirVolume(box, on: stage.device, density: { _ in 0 }, fire: { [1800, abs($0.z) < 0.25 ? 0.02 / 0.5 / 8.7 : 0, 0] }, rich: rich)
      return SceneSmoke(id: UUID(), volume: volume, fire: FireLook(brightness: 0.05, blue: 0, sheets: sheets))
    }
    for (name, rich) in [("across", { 16 + 4 * $0.x }), ("along", { 16 + 4 * $0.z })] as [(String, (SIMD3<Float>) -> Float)] {
      for mode in [StudioMode.realtime, .pathTraced] {
        func light(_ sheets: Float, _ columns: Range<Int>) throws -> Float {
          let picture = try stage.picture(scene([slab(sheets, rich)]), mode, samples: 100)
          return mode == .pathTraced ? try traced(columns, y).x : shown(picture, columns, y).x
        }
        let all = try (light(0, x), light(1, x))
        print("MEASURED sheets \(name) the view, \(mode): even \(all.0), gathered \(all.1)")
        XCTAssertEqual(all.1 / all.0, 1, accuracy: 0.05, "\(name), \(mode): all of the light")
        guard name == "across" else { continue }
        let middle = try light(1, 79..<81) / light(0, 79..<81)
        print("MEASURED the middle of a sheet, \(mode): \(middle) times as bright")
        XCTAssertEqual(middle, 3.2, accuracy: 0.35, "\(mode): the middle of a sheet")
      }
    }
  }

  func testItsLightIsWorkedOutOnlyWhenTheFlamesChange() throws {
    let flame = try fire { simd_length($0) < 0.3 ? [1700, 0.1, 0] : [300, 0, 0] }
    let box = SceneObject(shape: .cube, transform: .init(position: [0, -0.9, 0]), color: [0.5, 0.5, 0.5])
    var now = scene([flame], [box])
    func draws(_ what: String, _ times: Int) throws {
      let before = stage.gpu.flameLightings
      for _ in 0..<3 { _ = try stage.picture(now) }
      XCTAssertEqual(stage.gpu.flameLightings - before, times, what)
    }
    try draws("the first pictures", 1)
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.6, pitch: 0)
    try draws("another view", 0)
    now.objects[0].transform.position.x = 0.4
    try draws("a thing that moved", 0)
    now.smoke[0].fire.brightness = 2
    try draws("a brighter flame", 1)
    now.smoke = []
    try draws("no fire", 0)
  }

  /// Smoke that could burn but does not looks just like smoke, but for what the camera makes of very bright light.
  func testSmokeWithoutFlamesLooksTheSame() throws {
    let sun = SceneLight(kind: .directional, direction: [1, 0.3, 0.4], intensity: 1)
    let box = try AirBox(bottom: -1, size: [2, 2, 2], cell: 1 / 32), ball = { (p: SIMD3<Float>) -> Float in max(0, 1 - simd_length(p) / 0.7) }
    let floor = SceneObject(shape: .plane, transform: .init(position: [0, -0.9, 0], scale: [8, 1, 8]), color: [0.5, 0.5, 0.5])
    func picture(_ volume: AirVolume, _ mode: StudioMode) throws -> [UInt8] {
      try stage.picture(scene([SceneSmoke(id: UUID(), volume: volume, look: SmokeLook(color: .init(repeating: 0.8)))], [floor], lights: [sun]), mode, samples: 4).bytes
    }
    for mode in [StudioMode.realtime, .classic] {
      let plain = try picture(AirVolume(box, on: stage.device, density: ball), mode)
      let could = try picture(AirVolume(box, on: stage.device, density: ball, fire: { _ in [300, 0, 0] }), mode)
      let off = zip(plain, could).map { abs(Int($0) - Int($1)) }.max() ?? 255
      XCTAssertLessThanOrEqual(off, 1, "\(mode)")
    }
  }
}
