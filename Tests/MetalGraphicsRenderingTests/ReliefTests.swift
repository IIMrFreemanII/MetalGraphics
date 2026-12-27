import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Materials whose height moves the surface.
final class ReliefTests: XCTestCase {
  static let lights = [
    SceneLight(kind: .directional, direction: [0.9, 0.5, 0.5], intensity: 2.6),
    SceneLight(kind: .directional, direction: [-0.8, 0.4, 0.3], intensity: 0.4, castsShadows: false),
  ]

  /// Rounded pebbles, or pits when `depth` is taken from the top.
  static func pebbles(_ scale: Float, depth: Float, level: Float = 0, detail: Float = 0.0005, relief: Bool = true) -> SurfaceFinish {
    var finish = SurfaceFinish(color: [0.62, 0.58, 0.52], roughness: 0.55)
    finish.graph = MaterialGraph(nodes: [
      .init("colour", .color, value: finish.color), .init("rough", .value, value: [0.55, 0, 0]),
      .init("cells", .cells, settings: ["scale": scale, "style": 1]),
      .init("round", .range, inputs: ["value": "cells"], settings: ["from": 0, "to": 0.35]),
      .init("depth", .value, value: SIMD3(repeating: depth)),
      .init("height", .multiply, inputs: ["a": "round", "b": "depth"]),
      .init("surface", .principled, inputs: ["baseColor": "colour", "roughness": "rough", "height": "height"]),
      .init("out", .output, inputs: ["surface": "surface"]),
    ])
    if relief { finish.relief = MaterialRelief(depth: depth, level: level, detail: detail) }
    return finish
  }

  /// A closed cylinder one across and one tall, with sharp rims.
  static func cylinder(_ sides: Int = 48) throws -> SceneMesh {
    var positions = [SIMD3<Float>](), normals = positions, uv = [SIMD2<Float>](), indices = [UInt32]()
    for i in 0...sides {
      let t = Float(i) / Float(sides), a = 2 * Float.pi * Float(i % sides) / Float(sides), n = SIMD3<Float>(sin(a), 0, cos(a))
      for y in [Float(-0.5), 0.5] {
        positions.append(n * 0.5 + [0, y, 0])
        normals.append(n)
        uv.append([t, y + 0.5])
      }
    }
    for i in 0..<UInt32(sides) { indices += [2 * i, 2 * i + 2, 2 * i + 1, 2 * i + 1, 2 * i + 2, 2 * i + 3] }
    for y in [Float(-0.5), 0.5] {
      let first = UInt32(positions.count)
      for i in 0..<sides {
        let a = 2 * Float.pi * Float(i) / Float(sides)
        positions.append([0.5 * sin(a), y, 0.5 * cos(a)])
        normals.append([0, 2 * y, 0])
        uv.append([0.5 + 0.5 * sin(a), 0.5 + 0.5 * cos(a)])
      }
      for i in 1..<UInt32(sides - 1) { indices += y > 0 ? [first, first + i, first + i + 1] : [first, first + i + 1, first + i] }
    }
    return try SceneMesh(positions: positions, normals: normals, uv: uv, indices: indices)
  }

  /// A material with one pattern as its height.
  static func finish(_ depth: Float, color: SIMD3<Float> = [0.6, 0.6, 0.62], rough: Float = 0.4, metal: Float = 0, level: Float = 0,
                     _ pattern: (inout SurfaceWriter) -> String) -> SurfaceFinish {
    var g = SurfaceWriter()
    let height = pattern(&g)
    var finish = SurfaceFinish(color: color, roughness: rough, metallic: metal)
    finish.graph = g.graph([
      "baseColor": g.color(color), "roughness": g.number(rough), "metallic": g.number(metal), "height": g.times(height, g.number(depth)),
    ])
    finish.relief = MaterialRelief(depth: depth, level: level, detail: 0.0004)
    return finish
  }

  func testPresetSheet() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to draw the sheet.")
    let stage = try SurfaceStage()
    stage.size = [1600, 700]
    stage.options.studio.tone = .filmic
    stage.camera = OrbitCamera(target: [0, 0.0, 0.03], distance: 0.3, yaw: 0, pitch: 0.5)
    var objects = [SceneObject(shape: .plane, transform: .init(position: [0, -0.025, 0], scale: [2, 1, 2]), material: .init(baseColor: [0.5, 0.5, 0.5], roughness: 0.7))]
    let presets = SurfacePreset.allCases.filter { $0.finish().relief != nil }
    for (i, preset) in presets.enumerated() {
      let x = (Float(i) - Float(presets.count - 1) / 2) * 0.07, look = try SceneMaterial(preset.finish())
      objects.append(SceneObject(shape: .sphere, transform: .init(position: [x, 0, 0], scale: SIMD3(repeating: 0.05)), material: look))
      objects.append(SceneObject(shape: .cube, transform: .init(position: [x, -0.015, 0.06], rotation: [0, 25, 0], scale: [0.045, 0.02, 0.04]), material: look))
    }
    let scene = RenderScene(objects: objects, lights: Self.lights)
    _ = try stage.picture(scene, .realtime, name: "presets-view")
    stage.gpu.reliefPolicy = .still
    _ = try stage.picture(scene, .pathTraced, samples: 96, name: "presets-still")
  }

  func testPatternSheet() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to draw the sheet.")
    let stage = try SurfaceStage()
    stage.size = [1500, 800]
    stage.options.studio.tone = .filmic
    stage.camera = OrbitCamera(target: [0, 0.0, 0.03], distance: 0.3, yaw: 0, pitch: 0.55)
    let looks = [
      Self.finish(0.0009, metal: 1) { $0.knurl(scale: 400, lay: .around, around: 56) },
      Self.finish(0.0012, color: [0.12, 0.12, 0.13]) { $0.bands(scale: 300, angle: 90, lay: .around) },
      Self.finish(0.001, color: [0.55, 0.2, 0.1]) { $0.bands(scale: 200, angle: 35, fill: 0.6, lay: .around, around: 30) },
      Self.finish(0.0008, color: [0.15, 0.22, 0.4], rough: 0.8) { $0.weave(scale: 500, style: 2) },
      Self.finish(0.0012, color: [0.7, 0.66, 0.55], rough: 0.8) { $0.weave(scale: 320) },
    ]
    var objects = [SceneObject(shape: .plane, transform: .init(position: [0, -0.025, 0], scale: [2, 1, 2]), material: .init(baseColor: [0.5, 0.5, 0.5], roughness: 0.7))]
    for (i, look) in looks.enumerated() {
      let x = (Float(i) - 2) * 0.056
      var round = SceneObject(shape: .mesh, transform: .init(position: [x, 0, 0], scale: [0.045, 0.05, 0.045]), material: try SceneMaterial(look))
      round.mesh = try Self.cylinder(64)
      objects.append(round)
      objects.append(SceneObject(shape: i < 3 ? .cube : .sphere, transform: .init(position: [x, -0.005, 0.065], rotation: [0, 25, 0], scale: SIMD3(repeating: i < 3 ? 0.034 : 0.04)), material: try SceneMaterial(look)))
    }
    let scene = RenderScene(objects: objects, lights: Self.lights)
    _ = try stage.picture(scene, .realtime, name: "patterns-view")
    print("RELIEF view triangles \(stage.gpu.reliefTriangles) growth \(stage.gpu.reliefGrowth)")
    stage.gpu.reliefPolicy = .still
    _ = try stage.picture(scene, .pathTraced, samples: 96, name: "patterns-still")
    print("RELIEF still triangles \(stage.gpu.reliefTriangles) growth \(stage.gpu.reliefGrowth)")
    for (name, target, distance) in [("weave", SIMD3<Float>(0.105, 0.024, 0.012), Float(0.055)), ("knurl", [-0.115, 0.018, 0.02], 0.055), ("denim", [0.056, 0.005, 0.08], 0.05)] {
      stage.camera = OrbitCamera(target: target, distance: distance, yaw: -0.2, pitch: 0.5)
      stage.gpu.reliefPolicy = ReliefPolicy()
      _ = try stage.picture(scene, .realtime, name: "close-\(name)-view")
      stage.gpu.reliefPolicy = .still
      _ = try stage.picture(scene, .pathTraced, samples: 96, name: "close-\(name)-still")
      print("RELIEF \(name) still triangles \(stage.gpu.reliefTriangles) growth \(stage.gpu.reliefGrowth)")
    }
  }

  /// Every side of a triangle has another triangle on it that runs the other way: a surface without
  /// holes. Points in one place count as one.
  static func openSides(_ points: [SIMD3<Float>], _ indices: [UInt32]) -> [(SIMD3<Float>, SIMD3<Float>)] {
    var place = [SIMD3<Float>: Int32](), at = [SIMD3<Float>]()
    let ids = points.map { p in
      if let id = place[p + 0] { return id }
      place[p + 0] = Int32(at.count)
      at.append(p)
      return Int32(at.count - 1)
    }
    var sides = [SIMD2<Int32>: Int]()
    for t in stride(from: 0, to: indices.count, by: 3) {
      let c = (0..<3).map { ids[Int(indices[t + $0])] }
      for k in 0..<3 {
        let a = c[k], b = c[(k + 1) % 3]
        if a != b { sides[[min(a, b), max(a, b)], default: 0] += a < b ? 1 : -1 }
      }
    }
    return sides.filter { $0.value != 0 }.map { (at[Int($0.key.x)], at[Int($0.key.y)]) }
  }

  /// How far the points of the wall stand from the axis of `cylinder()` scaled to 45 mm across.
  private func radii(_ stage: SurfaceStage, _ look: SurfaceFinish) throws -> (least: Float, most: Float, triangles: Int) {
    var round = SceneObject(shape: .mesh, transform: .init(scale: [0.045, 0.05, 0.045]), material: try SceneMaterial(look))
    round.id = Self.wall
    round.mesh = try Self.cylinder(192)
    _ = try stage.picture(RenderScene(objects: [round], lights: Self.lights), .realtime)
    let cut = try XCTUnwrap(stage.gpu.cutSurface(round.id))
    // Away from the rims, where the lid and the wall meet.
    let r = cut.points.filter { abs($0.y) < 0.4 }.map { simd_length(SIMD2($0.x, $0.z)) * 0.045 }
    return (try XCTUnwrap(r.min()), try XCTUnwrap(r.max()), cut.indices.count / 3)
  }
  private static let wall = UUID()

  func testReliefGoesInwardsAndLevelRaisesIt() throws {
    let stage = try SurfaceStage(), depth: Float = 0.001
    for (name, pattern) in [
      ("knurl", { $0.knurl(scale: 300, lay: .around, around: 40) }),
      ("bands", { $0.bands(scale: 250, angle: 90, lay: .around) }),
      ("weave", { $0.weave(scale: 300) }),
    ] as [(String, (inout SurfaceWriter) -> String)] {
      let sunk = try radii(stage, Self.finish(depth, pattern))
      XCTAssertLessThanOrEqual(sunk.most, 0.0225 + 2e-6, "\(name) grows out of its part")
      XCTAssertGreaterThan(sunk.most - sunk.least, depth * 0.8, "\(name) has no rough outline")
      XCTAssertLessThan(sunk.most - sunk.least, depth * 1.05, name)
      let raised = try radii(stage, Self.finish(depth, level: 1, pattern))
      XCTAssertEqual(raised.most - sunk.most, depth, accuracy: depth * 0.02, name)
      XCTAssertEqual(raised.triangles, sunk.triangles)
    }
  }

  func testAnEditedHeightKeepsTheCut() throws {
    let stage = try SurfaceStage()
    let first = try radii(stage, Self.finish(0.001) { $0.knurl(scale: 300, lay: .around, around: 40) })
    // Within the same band of depths, the triangles stay and only their points move.
    let second = try radii(stage, Self.finish(0.0008) { $0.knurl(scale: 360, lay: .around, around: 48) })
    XCTAssertEqual(second.triangles, first.triangles)
    XCTAssertEqual((second.most - second.least) / (first.most - first.least), 0.8, accuracy: 0.08)
  }

  func testReliefIsOptionalAndSaved() throws {
    let plain = try JSONEncoder().encode(SceneMaterial(Self.pebbles(110, depth: 0.002, relief: false)))
    XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("relief"))
    XCTAssertNil(try JSONDecoder().decode(SceneMaterial.self, from: plain).relief)
    let deep = try SceneMaterial(Self.pebbles(110, depth: 0.002, level: 0.5))
    XCTAssertEqual(try JSONDecoder().decode(SceneMaterial.self, from: JSONEncoder().encode(deep)), deep)
  }

  func testReliefBecomesAMesh() throws {
    var cube = SceneObject(shape: .cube, transform: .init(rotation: [0, 25, 0], scale: [0.034, 0.02, 0.05]),
                           material: try SceneMaterial(Self.finish(0.001) { $0.knurl(scale: 320) }))
    let made = try cube.applyingRelief(limit: 200_000)
    let mesh = try XCTUnwrap(made.mesh)
    XCTAssertEqual(Self.openSides(mesh.positions, mesh.indices).count, 0)
    XCTAssertGreaterThan(mesh.indices.count / 3, 20_000)
    XCTAssertLessThanOrEqual(mesh.indices.count / 3, 200_000)
    XCTAssertNil(made.material.relief)
    XCTAssertNil(made.material.graph?.heightSpan)
    XCTAssertEqual([made.shape, cube.shape], [.mesh, .cube])
    XCTAssertEqual(made.id, cube.id)
    // Inside the part's own bounds, and pressed in by about the depth.
    XCTAssertLessThanOrEqual(simd_reduce_max(simd_abs(mesh.bounds.max)), 0.5 + 1e-4)
    XCTAssertEqual(mesh.positions.filter { abs($0.x) < 0.3 && abs($0.z) < 0.3 && $0.y > 0 }.map { $0.y * 0.02 }.min()!, 0.009, accuracy: 0.0001)
    // Both look alike.
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 0.14, yaw: 0.4, pitch: 0.5)
    let a = try stage.picture(RenderScene(objects: [cube], lights: Self.lights), .pathTraced, samples: 16, name: "relief-live")
    let b = try stage.picture(RenderScene(objects: [made], lights: Self.lights), .pathTraced, samples: 16, name: "relief-applied")
    let x = 0..<a.size.x, y = 0..<a.size.y
    XCTAssertLessThan(simd_length(a.mean(x, y) - b.mean(x, y)), 0.02)
    cube.material.relief = nil
    XCTAssertThrowsError(try cube.applyingRelief())
  }

  func testScenesWithReliefAreAVersionOfTheirOwn() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    func version(_ scene: RenderScene) throws -> Int? {
      try scene.save(to: url)
      XCTAssertEqual(try RenderScene.load(from: url), scene)
      return (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["version"] as? Int
    }
    var object = SceneObject(shape: .cube)
    XCTAssertEqual(try version(RenderScene(objects: [object])), 2)
    object.material = try SceneMaterial(Self.pebbles(110, depth: 0.002, relief: false))
    XCTAssertEqual(try version(RenderScene(objects: [object])), 3)
    object.material = try SceneMaterial(Self.pebbles(110, depth: 0.002))
    XCTAssertEqual(try version(RenderScene(objects: [object])), 5)
    // A large mesh is saved as bytes, 44 for a point and its two triangles, and comes back the same.
    let side = 330
    var points = [SIMD3<Float>](), indices = [UInt32]()
    for y in 0..<side { for x in 0..<side { points.append([Float(x) * 0.013, sin(Float(x * y)), Float(y) / 7]) } }
    for y in 0..<UInt32(side - 1) { for x in 0..<UInt32(side - 1) { let i = y * UInt32(side) + x; indices += [i, i + 1, i + UInt32(side), i + 1, i + UInt32(side) + 1, i + UInt32(side)] } }
    object = SceneObject(shape: .mesh)
    object.mesh = try SceneMesh(positions: points, indices: indices)
    XCTAssertEqual(try version(RenderScene(objects: [object])), 5)
    XCTAssertLessThan(try Data(contentsOf: url).count, points.count * 80)
  }

  func testInspectionShowsTheCutMeshes() throws {
    let stage = try SurfaceStage()
    let ball = SceneObject(shape: .sphere, transform: .init(scale: SIMD3(repeating: 0.04)), material: try SceneMaterial(Self.finish(0.001) { $0.weave(scale: 320) }))
    stage.camera = OrbitCamera(target: .zero, distance: 0.12, yaw: 0, pitch: 0.3)
    let scene = RenderScene(objects: [ball], lights: Self.lights)
    for shading in [SceneShading.meshlets, .wireframe, .xray] {
      stage.options.shading = shading
      let picture = try stage.picture(scene, .realtime)
      XCTAssertGreaterThan(Set(picture.bytes).count, 20, "\(shading) shows nothing")
    }
  }

  /// How long an edit of a large cut takes. Drawing the sheet measures it.
  func testEditTime() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to measure.")
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 0.5, yaw: 0, pitch: 0.3)
    for step in 0..<12 {
      var look = Self.pebbles(110, depth: 0.0025, detail: 0.0003)
      look.graph!.nodes[2].settings!["scale"] = 110 + Float(step)
      var ball = SceneObject(shape: .sphere, transform: .init(scale: SIMD3(repeating: 0.24)), material: try SceneMaterial(look))
      ball.id = Self.wall
      let begin = Date()
      let frame = try stage.gpu.render(scene: RenderScene(objects: [ball], lights: Self.lights), camera: stage.camera, selected: nil, options: stage.options, pixelSize: [1200, 800])
      let sent = Date()
      XCTAssertTrue(frame.readyEvent!.wait(untilSignaledValue: frame.readyValue, timeoutMS: 60_000))
      print(String(format: "RELIEF edit %d: %.1f ms to send, %.1f ms in all, %d triangles", step, sent.timeIntervalSince(begin) * 1000, Date().timeIntervalSince(begin) * 1000, stage.gpu.reliefTriangles))
    }
  }

  func testACutSurfaceHasNoGaps() throws {
    let stage = try SurfaceStage()
    let look = try SceneMaterial(Self.finish(0.0012) { $0.weave(scale: 320) })
    var round = SceneObject(shape: .mesh, transform: .init(scale: [0.045, 0.05, 0.045]), material: look)
    round.mesh = try Self.cylinder(64)
    let cube = SceneObject(shape: .cube, transform: .init(rotation: [0, 25, 0], scale: SIMD3(repeating: 0.034)), material: look)
    let ball = SceneObject(shape: .sphere, transform: .init(scale: SIMD3(repeating: 0.04)), material: look)
    stage.camera = OrbitCamera(target: [0, 0.02, 0], distance: 0.055, yaw: -0.2, pitch: 0.5)
    for (name, object) in [("cylinder", round), ("cube", cube), ("ball", ball)] {
      for policy in [ReliefPolicy(limit: 400_000), ReliefPolicy(limit: 600_000, followsCamera: true)] {
        stage.gpu.reliefPolicy = policy
        _ = try stage.picture(RenderScene(objects: [object], lights: Self.lights), .pathTraced)
        let cut = try XCTUnwrap(stage.gpu.cutSurface(object.id))
        let open = Self.openSides(cut.points, cut.indices)
        XCTAssertEqual(open.count, 0, "\(name) \(policy.followsCamera ? "cut for the camera" : "cut evenly"): \(open.prefix(4))")
        XCTAssertGreaterThan(cut.indices.count / 3, 20_000)
      }
    }
  }

  /// A wall 40 mm tall and a lower one 3 mm in front of it, joined at the bottom like a neck and its collar.
  /// The lower one ends `rows` cells up. Every point is a corner of all the faces around it.
  static func neckAndCollar(_ rows: Int) throws -> SceneMesh {
    let x: [Float] = [0, 4, 7, 9], y: [Float] = [0, 4, 12, 30, 40], z: [Float] = [0, 60]
    let full = { (c: SIMD3<Int>) in c.x >= 0 && c.x < 3 && c.y >= 0 && c.y < 4 && c.z == 0 && (c.x == 0 || c.y == 0 || c.x == 2 && c.y < rows) }
    var positions = [SIMD3<Float>](), normals = positions, indices = [UInt32]()
    for i in 0..<3 {
      for j in 0..<4 {
        let cell = SIMD3(i, j, 0)
        guard full(cell) else { continue }
        for axis in 0..<3 {
          for side in 0...1 {
            var out = SIMD3<Int>.zero
            out[axis] = 2 * side - 1
            if full(cell &+ out) { continue }
            let first = UInt32(positions.count)
            for (u, v) in [(0, 0), (1, 0), (1, 1), (0, 1)] {
              var p = cell
              p[axis] += side
              p[(axis + 1) % 3] += u
              p[(axis + 2) % 3] += v
              positions.append([x[p.x], y[p.y], z[p.z]] * 0.001)
              normals.append(SIMD3<Float>(out))
            }
            indices += (side == 1 ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2]).map { first + $0 }
          }
        }
      }
    }
    return try SceneMesh(positions: positions, normals: normals, indices: indices)
  }

  /// A seam moves the surface around it, not what lies across a gap, whether the two are joined within
  /// reach of the seam or not.
  func testASeamLeavesTheSurfaceInFrontOfItAlone() throws {
    let stage = try SurfaceStage()
    stage.gpu.reliefPolicy = ReliefPolicy(limit: 800_000)
    func cut(_ rows: Int, _ depth: Float, _ heights: ClosedRange<Float>) throws -> (neck: Set<SIMD3<Float>>, open: Int) {
      var body = SceneObject(shape: .mesh, material: try SceneMaterial(Self.finish(depth) { $0.weave(scale: 320) }))
      body.mesh = try Self.neckAndCollar(rows)
      _ = try stage.picture(RenderScene(objects: [body], lights: Self.lights), .realtime)
      let cut = try XCTUnwrap(stage.gpu.cutSurface(body.id))
      // The face of the neck beside the collar, where none of its own edges is within the band but the one below.
      let neck = cut.points.filter { $0.x > 0.0045 - depth - 0.001 && $0.x < 0.0045 && heights.contains($0.y) && $0.z > 0.018 && $0.z < 0.042 }
      return (Set(neck), Self.openSides(cut.points, cut.indices).count)
    }
    // The band is 3.9 mm and the collar's upper edge 26 mm above the bottom of the gap, then 15.6 mm and 8 mm.
    for (name, rows, depth, heights) in [("apart", 3, 0.002, 0.018...0.035), ("joined", 2, 0.006, 0.013...0.024)] as [(String, Int, Float, ClosedRange<Float>)] {
      let alone = try cut(1, depth, heights), beside = try cut(rows, depth, heights)
      XCTAssertGreaterThan(alone.neck.count, 1000, name)
      XCTAssertEqual(beside.neck.symmetricDifference(alone.neck).count, 0, "\(name): points of the neck that the collar moved, of \(alone.neck.count)")
      XCTAssertEqual([alone.open, beside.open], [0, 0], "\(name): gaps")
    }
  }

  func testSheet() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to draw the sheet.")
    let stage = try SurfaceStage()
    stage.size = [1500, 620]
    stage.options.studio.tone = .filmic
    stage.camera = OrbitCamera(target: [0, 0.005, 0], distance: 0.62, yaw: 0, pitch: 0.4)
    for (name, relief) in [("bumps", false), ("relief", true)] {
      let finish = Self.pebbles(110, depth: 0.0025, relief: relief)
      var round = SceneObject(shape: .mesh, transform: .init(position: [0.13, 0, 0], scale: [0.09, 0.1, 0.09]), material: try SceneMaterial(finish))
      round.mesh = try Self.cylinder()
      let scene = RenderScene(
        objects: [
          SceneObject(shape: .plane, transform: .init(position: [0, -0.05, 0], scale: [2, 1, 2]), material: .init(baseColor: [0.6, 0.6, 0.6], roughness: 0.7)),
          SceneObject(shape: .sphere, transform: .init(position: [-0.13, 0, 0], scale: SIMD3(repeating: 0.1)), material: try SceneMaterial(finish)),
          SceneObject(shape: .cube, transform: .init(position: [0, 0, 0], rotation: [0, 30, 0], scale: [0.09, 0.09, 0.09]), material: try SceneMaterial(finish)),
          round,
        ], lights: Self.lights)
      stage.gpu.reliefPolicy = ReliefPolicy()
      _ = try stage.picture(scene, .realtime, name: name + "-view")
      print("RELIEF \(name) view triangles \(stage.gpu.reliefTriangles) growth \(stage.gpu.reliefGrowth)")
      stage.gpu.reliefPolicy = .still
      _ = try stage.picture(scene, .pathTraced, samples: 64, name: name + "-still")
      print("RELIEF \(name) still triangles \(stage.gpu.reliefTriangles) growth \(stage.gpu.reliefGrowth)")
    }
  }
}

/// Relief on a surface that bends: it is cut at rest and goes along.
extension ReliefTests {
  /// Three matrices for the points of a closed cylinder: its foot stays, its head goes by `turn` and `shift`.
  private static func bend(_ mesh: SceneMesh, _ matrix: simd_float4x4) -> VertexMotion {
    VertexMotion(
      weights: mesh.positions.map { p in SkinWeight(0, 1, min(1, max(0, p.y + 0.5))) },
      matrices: [SkinMatrix(matrix_identity_float4x4), SkinMatrix(matrix)])
  }
  private static func turned(_ degrees: Float, _ axis: SIMD3<Float>, _ shift: SIMD3<Float> = .zero) -> simd_float4x4 {
    var m = simd_float4x4(simd_quatf(angle: degrees * .pi / 180, axis: simd_normalize(axis)))
    m.columns.3 = SIMD4(shift, 1)
    return m
  }
  private static func bar(_ look: SurfaceFinish, _ matrix: simd_float4x4?, _ mesh: SceneMesh? = nil) throws -> SceneObject {
    var round = SceneObject(shape: .mesh, transform: .init(position: [0.002, 0, 0], rotation: [10, 0, 0], scale: [0.045, 0.05, 0.045]), material: try SceneMaterial(look))
    let mesh = try mesh ?? cylinder(64)
    round.mesh = mesh
    round.deformation = matrix.map { bend(mesh, $0) }
    return round
  }

  func testReliefFollowsASurfaceThatBends() throws {
    let stage = try SurfaceStage()
    stage.gpu.reliefPolicy = ReliefPolicy(limit: 400_000)
    let look = Self.finish(0.0012) { $0.weave(scale: 320) }
    let id = UUID(), mesh = try Self.cylinder(64)
    func cut(_ matrix: simd_float4x4?) throws -> (points: [SIMD3<Float>], normals: [SIMD3<Float>], uv: [SIMD2<Float>], indices: [UInt32]) {
      var bar = try Self.bar(look, matrix, mesh)
      bar.id = id
      _ = try stage.picture(RenderScene(objects: [bar], lights: Self.lights), .realtime)
      return try XCTUnwrap(stage.gpu.cutSurface(id))
    }
    let still = try cut(nil)
    XCTAssertGreaterThan(still.points.count, 20_000)
    // At rest nothing changes.
    let rest = try cut(matrix_identity_float4x4), builds = stage.gpu.geometryBuilds
    XCTAssertEqual(rest.indices, still.indices)
    XCTAssertEqual(rest.uv, still.uv)
    XCTAssertLessThan(zip(rest.points, still.points).map { simd_distance($0, $1) }.max()!, 1e-6)
    XCTAssertLessThan(zip(rest.normals, still.normals).map { simd_distance($0, $1) }.max()!, 1e-3)
    for matrix in [Self.turned(50, [1, 0, 0.3], [0, 0.1, 0.2]), Self.turned(70, [0, 1, 0]), Self.turned(0, [1, 0, 0], [0.4, 0.3, 0])] {
      let bent = try cut(matrix)
      XCTAssertEqual(Self.openSides(bent.points, bent.indices).count, 0)
      // Each point goes where the skin takes it from the place that relief gave it: by its own height along the bar,
      // which relief changes by less than a hundredth of it.
      var far: Float = 0
      for (p, q) in zip(still.points, bent.points) {
        let t = min(1, max(0, p.y + 0.5)), moved = matrix * SIMD4(p, 1)
        far = max(far, simd_distance(q, p * (1 - t) + SIMD3(moved.x, moved.y, moved.z) * t))
      }
      XCTAssertLessThan(far, 0.03)
      XCTAssertTrue(bent.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 })
    }
    XCTAssertEqual(stage.gpu.geometryBuilds, builds, "a new pose keeps the cut")
  }

  /// A surface that its matrices turn as a whole looks as one that its object turns, relief, patterns and all.
  func testReliefLooksTheSameWhateverTurnsIt() throws {
    let stage = try SurfaceStage()
    stage.gpu.reliefPolicy = ReliefPolicy(limit: 400_000)
    stage.camera = OrbitCamera(target: .zero, distance: 0.1, yaw: 0.4, pitch: 0.5)
    let looks = [Self.pebbles(160, depth: 0.0012), Self.finish(0.001) { $0.weave(scale: 320) }, Self.pebbles(160, depth: 0.0012, relief: false)]
    let mesh = try Self.cylinder(64), turn = SIMD3<Float>(0, 70, 0)
    for (i, look) in looks.enumerated() {
      var whole = SceneObject(shape: .mesh, transform: .init(rotation: turn, scale: SIMD3(repeating: 0.05)), material: try SceneMaterial(look))
      whole.mesh = mesh
      var bent = SceneObject(shape: .mesh, transform: .init(scale: SIMD3(repeating: 0.05)), material: whole.material)
      bent.mesh = mesh
      bent.deformation = VertexMotion(
        weights: mesh.positions.map { _ in SkinWeight(0, 0, 0) }, matrices: [SkinMatrix(SceneTransform(rotation: turn).matrix)])
      for mode in [StudioMode.realtime, .pathTraced] {
        let a = try stage.picture(RenderScene(objects: [whole], lights: Self.lights), mode, samples: 16, name: "turn-\(i)-\(mode)-object")
        let b = try stage.picture(RenderScene(objects: [bent], lights: Self.lights), mode, samples: 16, name: "turn-\(i)-\(mode)-skin")
        XCTAssertLessThan(a.difference(b), 0.004, "look \(i), \(mode)")
      }
    }
  }

  /// A still picture costs nothing after its first frame, and one that moves leaves the rest alone.
  /// A renderer elsewhere moves the points itself, with what `skin`, `joints` and `reach` tell.
  func testARendererElsewhereIsToldHowASurfaceBendsAndHowDeepItIs() throws {
    let mesh = try Self.cylinder(12), motion = VertexMotion(
      weights: mesh.positions.map { SkinWeight(0, 1, min(1, max(0, $0.y + 0.5)), $0.x) },
      matrices: [SkinMatrix(matrix_identity_float4x4), SkinMatrix(Self.turned(40, [1, 0, 0], [0.1, 0.2, 0]), 0.3, [0, 0.05, 0])])
    let skin = motion.skin, joints = motion.joints
    for i in mesh.positions.indices {
      var p = SIMD3<Float>.zero, n = p
      for k in 0..<4 where skin.shares[i][k] > 0 {
        let (x, y, z, t) = joints[Int(skin.joints[i][k])].columns, at = mesh.positions[i] + mesh.normals[i] * (skin.bulges[i] * t.w)
        let xyz = simd_float3x3([x.x, x.y, x.z], [y.x, y.y, y.z], [z.x, z.y, z.z])
        p += skin.shares[i][k] * (xyz * at + SIMD3(t.x, t.y, t.z) + skin.bulges[i] * SIMD3(x.w, y.w, z.w))
        n += skin.shares[i][k] * (xyz * mesh.normals[i])
      }
      let moved = motion.vertex(i, of: mesh)
      XCTAssertLessThan(simd_distance(p, moved.position), 1e-6)
      XCTAssertLessThan(simd_distance(n, moved.normal), 1e-6)
    }
    let look = Self.finish(0.002) { $0.times($0.knurl(scale: 300), $0.number(0.5)) }, reach = try XCTUnwrap(look.relief).reach(look.graph)
    XCTAssertEqual(reach.top, 0.001, accuracy: 1e-7)
    XCTAssertEqual(reach.gain, 2, accuracy: 1e-4)
    XCTAssertEqual(look.graph?.isMapped, false)
  }

  func testAStillBendIsNotWorkedOutAgain() throws {
    let stage = try SurfaceStage()
    let look = Self.finish(0.001) { $0.weave(scale: 320) }
    let bar = try Self.bar(look, Self.turned(30, [1, 0, 0]))
    let scene = RenderScene(objects: [bar], lights: Self.lights)
    _ = try stage.picture(scene, .pathTraced)
    XCTAssertGreaterThan(stage.gpu.reliefDispatches, 0)
    _ = try stage.picture(scene, .pathTraced)
    XCTAssertEqual(stage.gpu.reliefDispatches, 0)
    XCTAssertEqual(stage.gpu.sampleCount, 2)
    var next = scene
    next.objects[0].deformation = Self.bend(try XCTUnwrap(bar.mesh), Self.turned(31, [1, 0, 0]))
    _ = try stage.picture(next, .pathTraced)
    XCTAssertEqual(stage.gpu.reliefDispatches, 3, "bends, points and faces, and not the relief itself")
    XCTAssertEqual(stage.gpu.sampleCount, 1)
  }
}
