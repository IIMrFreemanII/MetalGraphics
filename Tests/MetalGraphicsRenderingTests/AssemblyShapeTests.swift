import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Parts whose points follow controls: `RigOperator.shape`.
final class AssemblyShapeTests: XCTestCase {
  typealias V = SIMD3<Float>

  /// A sheet that stands in x and y, a metre wide, with a texture seam up its middle.
  private func sheet() throws -> Geometry {
    let n = 9
    let points = (0..<(n * n)).map { V(Float($0 % n) / 8 - 0.5, Float($0 / n) / 8 - 0.5, 0) }
    var faces = [[Int]](), uv = [[SIMD2<Float>]]()
    for y in 0..<(n - 1) {
      for x in 0..<(n - 1) {
        let a = y * n + x
        faces.append([a, a + 1, a + n + 1, a + n])
        let shift: Float = x < 4 ? 0 : 2
        uv.append([[Float(x) + shift, Float(y)], [Float(x + 1) + shift, Float(y)], [Float(x + 1) + shift, Float(y + 1)], [Float(x) + shift, Float(y + 1)]])
      }
    }
    var model = try SurfaceModel(PolygonSurface(points: points, primitives: faces))
    model.data.cornerUV = uv
    try model.set(AttributeKey<PointDomain, V>("bulge"), points.map { V(0, 0, max(0, 0.25 - simd_length_squared($0))) })
    try model.set(AttributeKey<PointDomain, Float>("fold"), points.map { max(0, $0.y) * 2 })
    return try model.geometry()
  }

  private func face(_ extra: [AssemblyNode] = [], _ geometry: Geometry? = nil) throws -> AssemblyDefinition {
    let sheet = try geometry ?? sheet()
    return try AssemblyDefinition(source: "", recipe: Assembly("Face") {
      RigControl("Left", 0, in: 0...1)
      RigControl("Right", 0, in: 0...1)
      RigControl("Fold", 0, in: 0...90)
      RigControl("Turn", 0, in: -90...90)
      Joint("head", at: [0, 1, 0], axis: [0, 1, 0], drive: Drive("Turn"))
      Prototype("sheet", sheet)
      Part("Sheet", .mesh("sheet"), on: "head", at: [0, 0, 0.1])
      RigOperator.shape("bulge", of: "Sheet", by: [Drive("Left")], within: 0...1, side: ShapeSide([1, 0, 0], blend: 0.2))
      RigOperator.shape("bulge", of: "Sheet", by: [Drive("Right")], within: 0...1, side: ShapeSide([-1, 0, 0], blend: 0.2))
      RigOperator.shape("fold", of: "Sheet", by: [Drive("Fold")], within: 0...90, about: ShapeTurn(.zero, axis: [1, 0, 0]))
      extra
    })
  }

  private func pose(_ d: AssemblyDefinition, _ values: [String: Float]) throws -> SceneObject {
    let pose = try AssemblyPose(AssemblyInstance(d, overrides: values), root: SceneObject(shape: .cube))
    pose.evaluate(SceneTransform(), tick: 0)
    return pose.objects[0]
  }

  func testControlsMoveThePointsOfAPart() throws {
    let d = try face()
    let rest = try pose(d, [:]), mesh = try XCTUnwrap(rest.mesh)
    XCTAssertGreaterThan(mesh.positions.count, 81, "a seam gives two vertices to a point")
    func moved(_ values: [String: Float]) throws -> (SceneObject, SceneMesh) {
      var o = try pose(d, values)
      let whole = o
      try o.freezeDeformation()
      return (whole, try XCTUnwrap(o.mesh))
    }
    XCTAssertEqual(try moved([:]).1.positions, mesh.positions)
    // Both halves together are the whole shape, and each leaves the far side alone.
    let both = try moved(["Left": 1, "Right": 1]).1, left = try moved(["Left": 1]).1
    for (i, p) in mesh.positions.enumerated() {
      let bulge = max(0, 0.25 - simd_length_squared(p))
      XCTAssertEqual(both.positions[i].z, bulge, accuracy: 1e-6)
      XCTAssertEqual(left.positions[i].z, p.x < -0.2 ? 0 : p.x > 0.2 ? bulge : left.positions[i].z, accuracy: 1e-6)
      XCTAssertEqual(simd_length(both.normals[i]), 1, accuracy: 1e-4)
    }
    // Vertices on either side of the seam stay together, normals too.
    let places = Dictionary(grouping: mesh.positions.indices, by: { mesh.positions[$0] })
    for pair in places.values where pair.count == 2 {
      XCTAssertEqual(both.positions[pair[0]], both.positions[pair[1]])
      XCTAssertEqual(both.normals[pair[0]], both.normals[pair[1]])
    }
    // The fold takes the bulge along, and the part still stands on its joint.
    let (whole, folded) = try moved(["Left": 1, "Right": 1, "Fold": 90, "Turn": 90])
    for (i, p) in mesh.positions.enumerated() {
      let angle = max(0, p.y) * 2 * Float.pi / 2, z = max(0, 0.25 - simd_length_squared(p))
      let want = V(p.x, p.y * cos(angle) - z * sin(angle), p.y * sin(angle) + z * cos(angle))
      XCTAssertLessThan(simd_distance(folded.positions[i], want), 1e-6)
    }
    XCTAssertLessThan(simd_distance(whole.transform.position, V(0.1, 1, 0)), 1e-5)
    XCTAssertEqual(whole.transform.rotation.y, 90, accuracy: 0.05)
  }

  func testAStillFaceKeepsItsMotionAndAKeyMovesIt() throws {
    let d = try face()
    let instance = try AssemblyInstance(d, keys: ["Fold": [RigKey(0, 0), RigKey(1, 60)]])
    let pose = try AssemblyPose(instance, root: SceneObject(shape: .cube))
    func motion(_ tick: Int, _ x: Float = 0) throws -> VertexMotion {
      pose.evaluate(SceneTransform(position: [x, 0, 0]), tick: tick)
      return try XCTUnwrap(pose.objects[0].deformation)
    }
    let start = try motion(0)
    XCTAssertEqual(try motion(0, 1), start)
    try motion(0, 2).matrices.withUnsafeBufferPointer { a in start.matrices.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress, "nothing is worked out twice") } }
    XCTAssertNotEqual(try motion(60), start)
    XCTAssertEqual(try motion(0), start)
  }

  func testAmountsAddMultiplyAndStop() throws {
    let slots = ["a": 0, "b": 1]
    func drive(_ c: String, _ gain: Float, _ offset: Float = 0) -> (slot: Int, drive: Drive) { (slots[c]!, Drive(c, gain: gain, offset: offset)) }
    let one = ShapeDrive(name: "", by: [drive("a", 30), drive("b", -10)], times: [], within: 0...35, about: nil, side: nil)
    XCTAssertEqual(one.amount([1, 1], at: 0), 20)
    XCTAssertEqual(one.amount([1, -1], at: 0), 35)
    XCTAssertEqual(one.amount([0, 1], at: 0), 0)
    let two = ShapeDrive(name: "", by: [drive("a", 1)], times: [drive("b", -1, 1)], within: nil, about: nil, side: nil)
    XCTAssertEqual(two.amount([0.5, 0.25], at: 0), 0.375)
  }

  func testRecipesAreCheckedAndSaved() throws {
    func refused(_ op: RigOperator, _ words: String, line: UInt = #line) {
      XCTAssertThrowsError(try face([.operation(op)]), line: line) { XCTAssertTrue($0.localizedDescription.contains(words), $0.localizedDescription, line: line) }
    }
    refused(.shape("smile", of: "Sheet", by: [Drive("Left")]), "no vectors called smile")
    refused(.shape("bulge", of: "Sheet", by: [Drive("Left")], about: ShapeTurn(.zero, axis: [1, 0, 0])), "no numbers called bulge")
    refused(.shape("bulge", of: "Mask", by: [Drive("Left")]), "Mask")
    refused(.shape("bulge", of: "Sheet", by: [Drive("Nobody")]), "Nobody")
    refused(.shape("bulge", of: "Sheet", by: []), "Invalid drive")
    let d = try face()
    let again = try JSONDecoder().decode(AssemblyDefinition.self, from: JSONEncoder().encode(d))
    XCTAssertEqual(again, d)
    let values: [String: Float] = ["Left": 0.7, "Fold": 30]
    XCTAssertEqual(try pose(again, values).deformation, try pose(d, values).deformation)
  }

  func testTheGPUPutsThePointsThere() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let gpu = try SceneGPU(device: device)
    let o = try pose(face(), ["Left": 1, "Fold": 50]), mesh = try XCTUnwrap(o.mesh)
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .realtime
    let frame = try gpu.render(scene: RenderScene(objects: [o], lights: []), camera: OrbitCamera(), selected: nil, options: options, pixelSize: [64, 64])
    XCTAssertNotEqual(frame.readyEvent?.wait(untilSignaledValue: frame.readyValue, timeoutMS: 20_000), false)
    let motion = try XCTUnwrap(o.deformation)
    for i in stride(from: 0, to: mesh.positions.count, by: 7) {
      let p = try XCTUnwrap(gpu.posedVertexForTest(i)), want = motion.vertex(i, of: mesh).position
      XCTAssertLessThan(simd_distance(V(p.x, p.y, p.z), want), 1e-5)
    }
  }
}
