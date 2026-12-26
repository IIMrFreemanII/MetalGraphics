import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Materials with numbers that the controls of an assembly set: `driven` nodes and `RigOperator.look`.
final class DrivenMaterialTests: XCTestCase {
  typealias V = SIMD3<Float>
  static let depth: Float = 0.001

  /// Rings round a bar, as deep as "Rings" says, over a fine weave that is always there. "Blush" reddens it.
  private static func ringed(relief: Bool = true) throws -> SceneMaterial {
    var g = SurfaceWriter()
    let rings = g.times(g.bands(scale: 250, angle: 90, lay: .around), g.driven("Rings"))
    let height = g.plus(g.times(rings, g.number(depth)), g.times(g.weave(scale: 900), g.number(0.0001)))
    var look = SurfaceFinish(color: [0.6, 0.6, 0.62], roughness: 0.4)
    look.graph = g.graph([
      "baseColor": g.mixed(g.color([0.6, 0.6, 0.62]), g.color([0.8, 0.2, 0.2]), g.driven("Blush")), "roughness": g.number(0.4), "metallic": g.number(0),
      "height": height,
    ])
    if relief { look.relief = MaterialRelief(depth: 0.0011, level: 0, detail: 0.0004) }
    return try SceneMaterial(look)
  }
  private static func bar(_ values: [String: Float]?, relief: Bool = true, _ mesh: SceneMesh, _ id: UUID = UUID()) throws -> SceneObject {
    var o = SceneObject(shape: .mesh, id: id, transform: .init(rotation: [10, 0, 0], scale: [0.045, 0.05, 0.045]), material: try ringed(relief: relief))
    o.mesh = mesh
    o.driven = values
    return o
  }
  private static func stage() throws -> SurfaceStage {
    let stage = try SurfaceStage()
    stage.gpu.reliefPolicy = ReliefPolicy(limit: 300_000)
    stage.camera = OrbitCamera(target: .zero, distance: 0.12, yaw: 0.4, pitch: 0.3)
    return stage
  }

  // MARK: The program

  /// Whatever a driven number becomes, also one that other constants have, the program keeps its length and its order.
  func testAProgramKeepsItsShape() throws {
    let material = try Self.ringed()
    let rest = try XCTUnwrap(SurfaceKey(material)).program()
    for v in [Float(0), 0.0001, 0.37, 0.4, 0.6, 1] {
      let made = try XCTUnwrap(SurfaceKey(material, ["Rings": v, "Blush": 1 - v])).program()
      XCTAssertEqual(made.steps.map(\.code), rest.steps.map(\.code), "at \(v)")
      XCTAssertEqual([made.surface, made.height], [rest.surface, rest.height])
    }
    XCTAssertNotEqual(try XCTUnwrap(SurfaceKey(material, ["Rings": 1])).program().steps, rest.steps)
    XCTAssertEqual(material.graph?.drivers.sorted(), ["Blush", "Rings"])
    XCTAssertEqual(material.graph?.raised, ["Rings"])
  }

  /// Relief keeps its depth: what is driven counts with all it can become, also where it is nothing now.
  func testTheHeightCountsAllThatCanBeDriven() throws {
    let graph = try XCTUnwrap(Self.ringed().graph)
    XCTAssertEqual(try XCTUnwrap(graph.heightSpan), 0.0011, accuracy: 1e-7)
    let relief = MaterialRelief(depth: 0.0011)
    for v in [Float(0), 0.5, 1, 3] {
      let now = graph.driven(by: ["Rings": v])
      XCTAssertEqual(try XCTUnwrap(now.heightSpan), 0.0011, accuracy: 1e-7)
      XCTAssertEqual(try relief.reach(now).gain, 1, accuracy: 1e-4)
    }
    // A number stays within its limits, whoever sets it.
    XCTAssertEqual(try graph.driven(by: ["Rings": 3]).resolve(SceneMaterial()).baseColor, try graph.resolve(SceneMaterial()).baseColor)
    var memo = [String: V]()
    let node = MaterialGraph.Node("n", .driven, value: V(repeating: 9), settings: ["from": -1, "to": 2])
    XCTAssertEqual(try MaterialGraph.typical("n", ["n": node], &memo), V(repeating: 2))
  }

  func testAlongPicksAChannel() throws {
    var g = SurfaceWriter()
    let place = g.position(), side = g.shaped(g.along(place, g.vector([0, 0, 1])), from: -0.1, to: 0.1)
    var look = SurfaceFinish()
    look.graph = g.graph(["baseColor": g.mixed(g.color([1, 0, 0]), g.color([0, 0, 1]), side), "roughness": g.number(1), "metallic": g.number(0)])
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: .pi / 2, pitch: 0)
    var ball = SceneObject(shape: .sphere, material: try SceneMaterial(look))
    ball.transform.scale = V(repeating: 1.4)
    let shown = try stage.picture(RenderScene(objects: [ball], lights: Self.front), .realtime)
    // Seen from the side: blue to the front, red to the back.
    let a = shown.mean(75..<85, 75..<85), b = shown.mean(115..<125, 75..<85)
    XCTAssertGreaterThan(max(a.x - a.z, b.x - b.z), 0.2)
    XCTAssertGreaterThan(max(a.z - a.x, b.z - b.x), 0.2)
    XCTAssertLessThan((a.x - a.z) * (b.x - b.z), 0)
  }
  private static let front = [SceneLight(kind: .directional, direction: [1, 0.2, 0], intensity: 2.6)]

  // MARK: On the GPU

  /// The rings rise and sink with their number. The cut stays, and what does not move costs nothing.
  func testReliefComesAndGoesWithoutANewCut() throws {
    let stage = try Self.stage(), mesh = try ReliefTests.cylinder(64), id = UUID()
    func cut(_ values: [String: Float]?) throws -> (points: [V], moved: Int) {
      _ = try stage.picture(RenderScene(objects: [try Self.bar(values, mesh, id)], lights: ReliefTests.lights), .realtime)
      return (try XCTUnwrap(stage.gpu.cutSurface(id)).points.map { $0 * [0.045, 0.05, 0.045] }, stage.gpu.reliefDispatches)
    }
    // Between the rims, how far the points lie from the smooth bar.
    func rough(_ points: [V]) -> Float {
      let out = points.filter { abs($0.y) < 0.02 }.map { simd_length(SIMD2($0.x, $0.z)) }.filter { $0 > 0.015 }
      return out.max()! - out.min()!
    }
    let flat = try cut(["Rings": 0, "Blush": 0])
    XCTAssertGreaterThan(flat.moved, 0)
    XCTAssertLessThan(rough(flat.points), 0.00015)
    let builds = stage.gpu.geometryBuilds, made = stage.gpu.materialWrites.made
    let half = try cut(["Rings": 0.5, "Blush": 0]), full = try cut(["Rings": 1, "Blush": 0])
    XCTAssertEqual(rough(half.points), 0.0005, accuracy: 0.00012)
    XCTAssertEqual(rough(full.points), 0.001, accuracy: 0.00015)
    XCTAssertEqual(full.points.count, flat.points.count)
    XCTAssertEqual(try cut(["Rings": 1, "Blush": 0]).moved, 0, "the same numbers move nothing")
    XCTAssertEqual(try cut(["Rings": 1, "Blush": 1]).moved, 0, "what does not reach the height moves nothing")
    let back = try cut(["Rings": 0, "Blush": 0])
    XCTAssertEqual(zip(back.points, flat.points).map { simd_distance($0, $1) }.max()!, 0, accuracy: 1e-7)
    XCTAssertEqual(stage.gpu.geometryBuilds, builds, "the cut stays")
    XCTAssertEqual(stage.gpu.materialWrites.made, made, "no program was made again")
    XCTAssertEqual(stage.gpu.materialWrites.driven, 4)
  }

  /// A surface that was driven there looks as one that starts there: relief, bumps, colour, and the points the viewport remembers.
  func testADrivenLookIsTheLookItself() throws {
    let mesh = try ReliefTests.cylinder(64), id = UUID(), there: [String: Float] = ["Rings": 0.8, "Blush": 0.6]
    for relief in [true, false] {
      for mode in [StudioMode.realtime, .pathTraced] {
        let moving = try Self.stage(), fresh = try Self.stage()
        for values in [["Rings": 0, "Blush": 0], ["Rings": 0.3, "Blush": 1]] as [[String: Float]] {
          _ = try moving.picture(RenderScene(objects: [try Self.bar(values, relief: relief, mesh, id)], lights: ReliefTests.lights), mode)
        }
        let scene = RenderScene(objects: [try Self.bar(there, relief: relief, mesh, id)], lights: ReliefTests.lights)
        // Reflections in a viewport take a few frames of rest to be whole.
        fresh.options.studio.mode = mode
        if mode == .realtime { for _ in 0..<8 { _ = (try moving.frame(scene), try fresh.frame(scene)) } }
        let a = try moving.picture(scene, mode, samples: 24, name: "driven-\(relief)-\(mode)"), b = try fresh.picture(scene, mode, samples: 24)
        XCTAssertLessThan(a.difference(b), 0.0004, "relief \(relief), \(mode)")
        let still = try fresh.picture(RenderScene(objects: [try Self.bar(nil, relief: relief, mesh, id)], lights: ReliefTests.lights), mode, samples: 24)
        XCTAssertGreaterThan(a.difference(still), 0.01, "it shows")
      }
    }
  }

  /// Two objects of one material each have their own numbers.
  func testObjectsOfOneMaterialAreDrivenApart() throws {
    let stage = try Self.stage(), mesh = try ReliefTests.cylinder(64)
    stage.camera = OrbitCamera(target: .zero, distance: 0.2, yaw: 0, pitch: 0.3)
    var a = try Self.bar(["Rings": 0, "Blush": 0], relief: false, mesh), b = try Self.bar(["Rings": 0, "Blush": 0], relief: false, mesh)
    a.transform.position.x = -0.03
    b.transform.position.x = 0.03
    let left = (50..<70, 70..<90), right = (130..<150, 70..<90)
    let before = try stage.picture(RenderScene(objects: [a, b], lights: ReliefTests.lights), .realtime)
    b.driven = ["Rings": 0, "Blush": 1]
    let after = try stage.picture(RenderScene(objects: [a, b], lights: ReliefTests.lights), .realtime)
    XCTAssertLessThan(simd_length(after.mean(left.0, left.1) - before.mean(left.0, left.1)), 0.004)
    let turned = after.mean(right.0, right.1) - before.mean(right.0, right.1)
    XCTAssertLessThan(turned.z, -0.1)
    XCTAssertEqual(stage.gpu.materialWrites.driven, 1)
  }

  // MARK: Controls

  private static func recipe(_ looks: [RigOperator]? = nil) throws -> AssemblyDefinition {
    var model = try SurfaceModel(PolygonSurface(points: [[-0.5, 0, 0], [0.5, 0, 0], [0.5, 1, 0], [-0.5, 1, 0]], primitives: [[0, 1, 2, 3]]))
    try model.set(AttributeKey<PointDomain, V>("up"), [V](repeating: [0, 0, 0.1], count: 4))
    let sheet = try model.geometry()
    return try AssemblyDefinition(source: "", recipe: Assembly("Face") {
      RigControl("Frown", 0, in: 0...1)
      RigControl("Still", 0, in: 0...1)
      Joint("head")
      Prototype("sheet", sheet)
      PartMaterial("Skin", SurfaceFinish())
      Part("Sheet", .mesh("sheet"), on: "head", material: "Skin")
      Part("Ball", .sphere, on: "head", material: "Skin")
      RigOperator.shape("up", of: "Sheet", by: [Drive("Frown")])
      for look in looks ?? [
        .look("Rings", of: "Sheet", by: [Drive("Frown", gain: 2)], times: [Drive("Still", gain: -1, offset: 1)], within: 0...1),
        .look("Blush", of: "Sheet", by: [Drive("Frown", gain: 0.25)]),
      ] { [.operation(look)] }
    })
  }

  func testControlsSetTheLook() throws {
    let d = try Self.recipe()
    let again = try JSONDecoder().decode(AssemblyDefinition.self, from: JSONEncoder().encode(d))
    XCTAssertEqual(again, d)
    for definition in [d, again] {
      let instance = try AssemblyInstance(definition, overrides: ["Still": 0.75], keys: ["Frown": [RigKey(0, 0), RigKey(1, 1)]])
      let pose = try AssemblyPose(instance, root: SceneObject(shape: .cube))
      func look(_ tick: Int) -> [String: Float]? {
        pose.evaluate(SceneTransform(), tick: tick)
        return pose.objects[0].driven
      }
      XCTAssertEqual(look(0), ["Rings": 0, "Blush": 0])
      XCTAssertEqual(look(120), ["Rings": 0.5, "Blush": 0.25])
      XCTAssertNil(pose.objects[1].driven, "another part of the same material stays as it is")
      // A material of the placement's own takes the numbers, and one without such nodes does not mind.
      XCTAssertTrue(try pose.updateBinding(instance.wearing(["Skin": Self.ringed()])))
      XCTAssertEqual(look(120), ["Rings": 0.5, "Blush": 0.25])
      XCTAssertEqual(pose.objects[0].material.graph?.drivers.count, 2)
    }
  }

  func testRecipesAreChecked() throws {
    func refused(_ looks: [RigOperator], _ words: String, line: UInt = #line) {
      XCTAssertThrowsError(try Self.recipe(looks), line: line) { XCTAssertTrue($0.localizedDescription.contains(words), $0.localizedDescription, line: line) }
    }
    refused([.look("Rings", of: "Mask", by: [Drive("Frown")])], "Mask")
    refused([.look("Rings", of: "Sheet", by: [Drive("Nobody")])], "Nobody")
    refused([.look("Rings", of: "Sheet", by: [])], "Invalid drive")
    refused([.look("", of: "Sheet", by: [Drive("Frown")])], "Invalid name")
    refused([.look("Rings", of: "Sheet", by: [Drive("Frown")]), .look("Rings", of: "Sheet", by: [Drive("Still")])], "set twice")
  }

  /// A baked motion keeps what the controls had set.
  func testAClipKeepsTheLook() throws {
    let d = try Self.recipe()
    let pose = try AssemblyPose(AssemblyInstance(d, keys: ["Frown": [RigKey(0, 0), RigKey(1, 1)]]), root: SceneObject(shape: .cube))
    pose.evaluate(SceneTransform(), tick: 0)
    var clip = try AnimationClip(pose.objects[0], fps: 24, first: 0)
    for frame in 1...24 {
      pose.evaluate(SceneTransform(), tick: frame * 5)
      try clip.append(pose.objects[0])
    }
    clip = try JSONDecoder().decode(AnimationClip.self, from: JSONEncoder().encode(clip))
    var shown = pose.objects[0]
    try clip.apply(&shown, index: 12, motion: clip.motion(at: 12))
    XCTAssertEqual(try XCTUnwrap(shown.driven?["Rings"]), 1, accuracy: 1e-5)
    XCTAssertEqual(try XCTUnwrap(shown.driven?["Blush"]), 0.125, accuracy: 1e-5)
    try clip.apply(&shown, index: 0, motion: clip.motion(at: 0))
    XCTAssertEqual(shown.driven, ["Rings": 0, "Blush": 0])
  }

  func testScenesWithDrivenLooksAreAVersionOfTheirOwn() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let scene = RenderScene(objects: [SceneObject(shape: .cube, material: try Self.ringed())])
    try scene.save(to: url)
    XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("\"version\" : 8"))
    XCTAssertEqual(try RenderScene.load(from: url), scene)
  }
}
