import XCTest
import simd

@testable import MetalGraphicsRendering

/// Sliding joints, steady spin, keyed controls and aiming.
final class RigCurvesTests: XCTestCase {
  typealias V = SIMD3<Float>
  private func pose(
    _ recipe: Assembly, _ values: [String: Float] = [:], keys: [String: [RigKey]]? = nil,
    interacting: Bool = false
  ) throws -> AssemblyPose {
    var root = SceneObject(shape: .cube)
    let definition = try AssemblyDefinition(source: "", recipe: recipe)
    root.assembly = try AssemblyInstance(definition, overrides: values, keys: keys)
    return try AssemblyPose(root.assembly!, root: root, interacting: interacting)
  }
  private func at(_ pose: AssemblyPose, _ id: String, _ tick: Int = 0, _ local: V = .zero) throws -> V {
    pose.evaluate(SceneTransform(), tick: tick)
    let p = try XCTUnwrap(pose.matrix(for: id)) * SIMD4(local, 1)
    return V(p.x, p.y, p.z)
  }
  private func message(_ body: () throws -> Any) -> String {
    do { _ = try body() } catch { return error.localizedDescription }
    return "no error"
  }

  func testSlideMovesAlongItsAxisWithinItsLimits() throws {
    let recipe = Assembly("Fork") {
      RigControl("Turn", 0, in: -90...90)
      RigControl("Travel", 0, in: -100...100)
      Joint("head", rotation: [0, 0, 30], axis: [0, 0, 1], drive: Drive("Turn"))
      Joint("axle", parent: "head", at: [0, -1, 0], axis: [0, 2, 0], limits: -0.04...0.08,
        drive: Drive("Travel", gain: 0.001), kind: .slide)
      Part("box", .box, on: "axle")
    }
    // The solver that skins and muscles need gives the same pose.
    for interacting in [false, true] {
      let rest = try at(pose(recipe, interacting: interacting), "axle")
      let up = V(-0.5, sqrt(0.75), 0)
      XCTAssertLessThan(try distance(at(pose(recipe, ["Travel": 50], interacting: interacting), "axle"), rest + up * 0.05), 1e-6)
      XCTAssertLessThan(try distance(at(pose(recipe, ["Travel": 100], interacting: interacting), "axle"), rest + up * 0.08), 1e-6)
      XCTAssertLessThan(try distance(at(pose(recipe, ["Travel": -100], interacting: interacting), "axle"), rest - up * 0.04), 1e-6)
    }
  }

  func testSteadySpin() throws {
    let recipe = Assembly("Spin") {
      RigControl("Go", 0, in: 0...1)
      Joint("wheel", axis: [0, 0, 1], drive: Drive("Go", rate: 90))
      Joint("door", axis: [0, 0, 1], limits: 0...45, drive: Drive("Go", rate: 90))
      Joint("cart", axis: [1, 0, 0], limits: 0...3, drive: Drive("Go", rate: 1), kind: .slide)
      Part("box", .box, on: "wheel")
    }
    let p = try pose(recipe)
    XCTAssertLessThan(try distance(at(p, "wheel", 120, [1, 0, 0]), [0, 1, 0]), 1e-5)
    XCTAssertLessThan(try distance(at(p, "wheel", 600, [1, 0, 0]), [0, 1, 0]), 1e-5, "past a full turn")
    XCTAssertLessThan(try distance(at(p, "door", 600, [1, 0, 0]), [sqrt(0.5), sqrt(0.5), 0]), 1e-5, "a door stops")
    XCTAssertEqual(try at(p, "cart", 240).x, 2, accuracy: 1e-5)
    XCTAssertEqual(try at(p, "cart", 720).x, 3, accuracy: 1e-5)
  }

  func testKeysPassThroughEveryKeyAndStayBetweenThem() throws {
    let curve = ControlCurve([RigKey(1, 0), RigKey(2, 0), RigKey(3, 5), RigKey(4, 5), RigKey(4.5, 1)])
    for (t, v) in [(0, 0), (1, 0), (1.5, 0), (2, 0), (3, 5), (3.5, 5), (4.5, 1), (6, 1)] as [(Float, Float)] {
      XCTAssertEqual(curve.value(t), v, accuracy: 1e-5, "\(t)")
    }
    for i in 0...720 { XCTAssertTrue((0...5).contains(curve.value(Float(i) / 120))) }
    // A repeating motion joins itself: no jump in speed from the last tick to the first.
    let n = 48
    let wave = ControlCurve((0...n).map { RigKey(6 * Float($0) / Float(n), $0 == n ? 0 : sin(2 * .pi * Float($0) / Float(n))) })
    for i in 0...720 { XCTAssertEqual(wave.value(Float(i) / 120), sin(2 * .pi * Float(i) / 720), accuracy: 0.003) }
    XCTAssertEqual(wave.value(1 / 120), -wave.value(6 - 1 / 120), accuracy: 1e-4)
    XCTAssertGreaterThan(wave.value(1 / 120), 0.008)
  }

  func testKeysDriveControlsAndAHeldControlStops() throws {
    let recipe = Assembly("Keys") {
      RigControl("Lift", 1, in: 0...4, keys: [RigKey(0, 1), RigKey(2, 3)])
      RigControl("Side", 2, in: 0...4)
      Joint("lift", axis: [0, 1, 0], drive: Drive("Lift"), kind: .slide)
      Joint("side", parent: "lift", axis: [1, 0, 0], drive: Drive("Side"), kind: .slide)
      Part("box", .box, on: "side")
    }
    for interacting in [false, true] {
      let p = try pose(recipe, interacting: interacting)
      XCTAssertEqual(try at(p, "side", 120), [2, 2, 0])
      XCTAssertEqual(try at(p, "side", 240), [2, 3, 0])
      XCTAssertEqual(try at(p, "side", 0), [2, 1, 0])
      XCTAssertEqual(try at(pose(recipe, ["Lift": 4], interacting: interacting), "side", 240), [2, 4, 0], "held by hand")
      let own = ["Side": [RigKey(0, 0), RigKey(1, 4)], "Lift": []]
      XCTAssertEqual(try at(pose(recipe, keys: own, interacting: interacting), "side", 120), [4, 1, 0], "this placement's keys")
    }
    XCTAssertThrowsError(try pose(recipe, keys: ["Side": [RigKey(0, 5)]]))
    XCTAssertThrowsError(try pose(recipe, keys: ["Side": [RigKey(1, 0), RigKey(1, 1)]]))
    XCTAssertThrowsError(try pose(recipe, keys: ["Side": [RigKey(7, 0)]]))
    XCTAssertThrowsError(try pose(recipe, keys: ["Other": [RigKey(0, 0)]]))
    let saved = try AssemblyInstance(AssemblyDefinition(source: "", recipe: recipe), keys: ["Side": [RigKey(0, 1)]])
    XCTAssertEqual(try JSONDecoder().decode(AssemblyInstance.self, from: JSONEncoder().encode(saved)), saved)
  }

  func testAimPointsAndStretches() throws {
    func recipe(_ extra: RigOperator? = nil) -> Assembly {
      Assembly("Shock") {
        RigControl("Swing", 0, in: -60...60)
        Joint("frame")
        Joint("top", parent: "frame", at: [0, 2, 0])
        Joint("tip", parent: "top", at: [0, -0.5, 0])
        Joint("arm", parent: "frame", at: [-1, 0, 0], axis: [0, 0, 1], drive: Drive("Swing"))
        Joint("eye", parent: "arm", at: [1, 0, 0])
        Part("spring", .box, on: "top", at: [0, -1, 0], size: [0.1, 2, 0.1])
        Part("cap", .box, on: "top", at: [0, -0.1, 0], size: [0.2, 0.2, 0.2])
        RigOperator.aim(joint: "top", at: "eye", axis: [0, -1, 0], stretch: ["spring"])
        RigOperator.aim(joint: "eye", at: "top", axis: [0, 1, 0])
        if let extra { [AssemblyNode.operation(extra)] }
      }
    }
    for angle in [Float(0), 40, -55] {
      for interacting in [false, true] {
        let p = try pose(recipe(), ["Swing": angle], interacting: interacting)
        let top = try at(p, "top"), eye = try at(p, "eye")
        let span = distance(top, eye), way = normalize(eye - top)
        XCTAssertLessThan(try distance(at(p, "top", 0, [0, -1, 0]), top + way), 1e-5)
        XCTAssertLessThan(try distance(at(p, "tip"), top + way * 0.5), 1e-5, "what hangs on it turns too")
        XCTAssertLessThan(try distance(at(p, "eye", 0, [0, 1, 0]), eye - way), 1e-5)
        XCTAssertEqual(p.objects[0].transform.scale.y, span, accuracy: 1e-5)
        XCTAssertLessThan(distance(p.objects[0].transform.position, (top + eye) / 2), 1e-5)
        XCTAssertEqual(p.objects[1].transform.scale, [0.2, 0.2, 0.2])
      }
    }
    // Aiming alone needs no simulation.
    XCTAssertNil(try pose(recipe()).diagnostics)
    XCTAssertTrue(message { try self.pose(recipe(.aim(joint: "arm", at: "eye", axis: [1, 0, 0]))) }.contains("moves with it"))
    XCTAssertTrue(message { try self.pose(recipe(.aim(joint: "frame", at: "nowhere", axis: [1, 0, 0]))) }.contains("nowhere"))
    XCTAssertTrue(message { try self.pose(recipe(.aim(joint: "tip", at: "eye", axis: [1, 0, 0], stretch: ["cap"]))) }.contains("cap"))
    XCTAssertTrue(message { try self.pose(recipe(.aim(joint: "arm", at: "top", axis: [1, 1, 0]))) } == "no error")
  }

  /// A skin named by an aim ends on the target, whatever its own joints do.
  func testAimCarriesASkinToItsTarget() throws {
    let tube = try SurfaceModel.sweep((0...12).map { GuideSection([0, -Float($0) * 0.1, 0], [0.05, 0.05]) }, sides: 8, steps: 1)
    let recipe = Assembly("Hose") {
      RigControl("Bend", 0, in: -40...40)
      RigControl("Move", 0, in: -1...1)
      Joint("a")
      Joint("b", parent: "a", at: [0, -0.4, 0], axis: [0, 0, 1], drive: Drive("Bend"))
      Joint("c", parent: "b", at: [0, -0.4, 0], axis: [0, 0, 1], drive: Drive("Bend", gain: -1))
      Joint("d", parent: "c", at: [0, -0.4, 0])
      Joint("fitting", at: [0, -1.2, 0], axis: [0, 1, 0], drive: Drive("Move"), kind: .slide)
      Prototype("tube", try! tube.geometry())
      Part("hose", .mesh("tube"), on: "a")
      Part("nut", .box, on: "fitting")
      RigOperator.aim(joint: "a", at: "fitting", axis: [0, -1, 0], stretch: ["hose"])
      RigOperator.skin(part: "hose", joints: ["a", "b", "c", "d"], radius: 0.1)
    }
    for (bend, move) in [(0, 0), (30, 0.1), (-20, -0.1)] as [(Float, Float)] {
      let p = try pose(recipe, ["Bend": bend, "Move": move])
      XCTAssertLessThan(try distance(at(p, "d"), at(p, "fitting")), 1e-5)
    }
  }

  func testSlidesAreRefusedWhereOnlyHingesWork() {
    func refused(_ op: RigOperator) -> String {
      message {
        try self.pose(Assembly("Rig") {
          RigControl("x", 0, in: 0...1)
          Joint("a", kind: .slide)
          Joint("b", parent: "a", at: [0, 1, 0])
          Joint("c", parent: "b", at: [0, 1, 0])
          Part("box", .box, on: "c")
          op
        })
      }
    }
    for op in [
      RigOperator.reach(from: "a", to: "c", target: [0, 1, 0], blend: "x"),
      .muscle(joint: "a", flex: "x", extend: "x", load: "x", origin: [0, 0, 1], insertion: [0, 1, 0], force: 10),
      .balance(hips: "a", feet: ["b", "c"], push: "x", mass: 10),
    ] { XCTAssertTrue(refused(op).contains("a slides"), refused(op)) }
  }

  func testLimitsAreNamedWithTheirCounts() {
    func parts(_ n: Int) -> [AssemblyNode] { (0..<n).map { .part(Part("p\($0)", .box, on: "j")) } }
    XCTAssertEqual(message { try self.pose(Assembly("Big") { Joint("j"); parts(4309) }) }, "4,310 nodes; an assembly may have 4,096.")
    XCTAssertEqual(
      message { try self.pose(Assembly("Big") { Joint("j"); parts(1); (0..<70).map { AssemblyNode.control(RigControl("c\($0)", 0, in: 0...1)) } }) },
      "70 controls; an assembly may have 64.")
    XCTAssertEqual(message { try self.pose(Assembly("Empty") { Joint("j") }) }, "The assembly has no parts.")
    XCTAssertEqual(
      message { try AssemblyDefinition(source: String(repeating: " ", count: 262_145), recipe: Assembly("Big") { Joint("j"); parts(1) }) },
      "262,145 bytes of source; an assembly may have 262,144.")
  }

  func testABadMeshIsNamed() {
    let bad = Geometry(surface: PolygonSurface(points: [[0, 0, 0], [1, 0, 0], [2, 0, 0]], primitives: [[0, 1, 2]]))
    let text = message {
      try self.pose(Assembly("Broken") {
        Joint("j")
        Prototype("mesh.tank", bad)
        Part("Tank", .mesh("mesh.tank"), on: "j")
      })
    }
    XCTAssertTrue(text.hasPrefix("Tank (mesh.tank): "), text)
  }

  func testGlassReachesTheMaterialAndOldFilesOpen() throws {
    let recipe = Assembly("Lamp") {
      Joint("j", limits: 0...1)
      Part("lens", .sphere, on: "j", transmission: 0.9, ior: 1.52)
      Part("shell", .box, on: "j")
    }
    let p = try pose(recipe)
    XCTAssertEqual(p.objects[0].material.transmission, 0.9)
    XCTAssertEqual(p.objects[0].material.ior, 1.52)
    XCTAssertNil(p.objects[1].material.transmission)
    // A recipe that uses none of the new fields is written as before, so files from either side open.
    let text = String(decoding: try JSONEncoder().encode(Assembly("Old") {
      RigControl("c", 0, in: 0...1); Joint("j", drive: Drive("c")); Part("p", .box, on: "j")
    }), as: UTF8.self)
    for word in ["kind", "rate", "keys", "transmission", "ior"] { XCTAssertFalse(text.contains(word), word) }
    XCTAssertThrowsError(try pose(Assembly("Lamp") { Joint("j"); Part("lens", .sphere, on: "j", transmission: 2) }))
  }

  func testFramingAnAssemblyShowsAllOfIt() throws {
    var object = SceneObject(shape: .cube, transform: SceneTransform(position: [5, 0, 0]))
    object.assembly = try AssemblyInstance(AssemblyDefinition(source: "", recipe: Assembly("Long") {
      Joint("j")
      Part("a", .box, on: "j", at: [-4, 1, 0])
      Part("b", .box, on: "j", at: [6, 1, 0])
    }))
    var camera = OrbitCamera()
    camera.frame(object)
    XCTAssertLessThan(distance(camera.target, [6, 1, 0]), 1e-5)
    XCTAssertGreaterThan(camera.distance, 11)
  }

  func testCreaseAngleSplitsSharpEdgesOnly() throws {
    var points = [V](), faces = [[Int]]()
    for i in 0..<16 {
      let a = Float(i) / 16 * 2 * .pi
      points += [[cos(a), 0, -sin(a)], [cos(a), 1, -sin(a)]]
      faces.append([2 * i, (2 * i + 2) % 32, (2 * i + 3) % 32, 2 * i + 1])
    }
    faces += [(0..<16).map { 2 * $0 + 1 }, (0..<16).reversed().map { 2 * $0 }]
    var drum = try SurfaceModel(PolygonSurface(points: points, primitives: faces))
    drum.group("top") { $0.y > 0.5 }
    let soft = try drum.geometry(), hard = try drum.geometry(creaseAngle: 50)
    XCTAssertEqual(soft.surface?.points.count, 32)
    XCTAssertEqual(hard.surface?.points.count, 64, "each cap has its own rim")
    XCTAssertEqual(hard.modelData?.groups["top"]?.count, 32)
    XCTAssertEqual(try drum.geometry(creaseAngle: 120).surface, soft.surface)
    let mesh = try hard.mesh()
    for (p, n) in zip(mesh.positions, mesh.normals) { XCTAssertTrue(abs(n.y) > 0.999 || abs(n.y) < 0.001, "\(p) \(n)") }
    XCTAssertThrowsError(try drum.geometry(creaseAngle: 0))
  }
}
