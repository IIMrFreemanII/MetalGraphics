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
  private func openSides(_ points: [SIMD3<Float>], _ indices: [UInt32]) -> [(SIMD3<Float>, SIMD3<Float>)] {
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
        let open = openSides(cut.points, cut.indices)
        XCTAssertEqual(open.count, 0, "\(name) \(policy.followsCamera ? "cut for the camera" : "cut evenly"): \(open.prefix(4))")
        XCTAssertGreaterThan(cut.indices.count / 3, 20_000)
      }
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
