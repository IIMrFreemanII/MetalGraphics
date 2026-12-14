import XCTest
import simd

@testable import MetalGraphicsRendering

@GeometryKernel(.point)
func pulse(_ p: inout KernelPoint, _ u: KernelControls) {
  let width = wave(u.time) * u.amount
  p.position = choose(p.activation > 0.2, p.restPosition + p.restNormal * width, p.restPosition)
}

final class ModelingTests: XCTestCase {
  func testMacroMathAndNamedFields() throws {
    let input = AttributeKey<PointDomain, Float>("point.mass")
    let combined = pulseKernel().then { p, _ in
      let weight = p.attribute(input)
      p.position = p.position + p.restNormal * weight
    }
    let p = [SIMD3<Float>](repeating: .zero, count: 37)
    let n = [SIMD3<Float>](repeating: [1, 0, 0], count: p.count)
    let mask = p.indices.map { Float($0 % 3) / 3 }
    let mass = p.indices.map { Float($0) / 37 }
    let u = KernelControls(amount: 1.5, time: 0.37)
    var columns = Attributes<PointDomain>(count: p.count)
    try columns.bind(.restPosition, p)
    try columns.bind(.restNormal, n)
    try columns.bind(.activation, mask)
    XCTAssertThrowsError(try combined.run(columns: columns, controls: u))
    try columns.bind(input, mass)
    let cpu = try combined.run(columns: columns, controls: u, backend: .cpu)
    let gpu = try combined.run(columns: columns, controls: u, backend: .metal)
    var sparse = p
    try combined.update(
      &sparse, from: columns, changed: IndexSet([0, 11]), controls: u, backend: .metal)
    for i in p.indices {
      var point = KernelPoint(p[i], n[i], mask[i])
      pulse(&point, u)
      XCTAssertEqual(cpu.positions[i].x, point.position.x + mass[i], accuracy: 0.00001)
      XCTAssertEqual(cpu.positions[i].x, gpu.positions[i].x, accuracy: 0.00001)
      XCTAssertEqual(sparse[i].x, i == 0 || i == 11 ? gpu.positions[i].x : 0, accuracy: 0.00001)
    }
    XCTAssertEqual(combined.customInputs, ["point.mass"])
    XCTAssertFalse(try combined.metalSource().contains(input.name))
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        PointProgram.self, from: Data(#"{"version":1,"ops":[{"choose":{}}]}"#.utf8)
      ).metalSource())
  }
  func testSweepSubdivisionUVAndGroups() throws {
    let guide = [
      GuideSection([0, 0, 0], [1, 1]), GuideSection([0, 1, 0], [1, 0.8], twist: 0.4),
      GuideSection([0.3, 2, 0], [0.5, 0.4]),
    ]
    var shape = try SurfaceModel.sweep(guide, sides: 8, steps: 2)
    shape.group("base") { $0.y < 0.1 }
    let before = shape.data
    try shape.mask(.activation, from: [0, 0, 0], to: [0, 1, 0], radius: 2)
    try shape.subdivide(1, creases: [ModelEdge(0, 1)])
    XCTAssertEqual(Array(shape.data.pointIDs.prefix(before.pointIDs.count)), before.pointIDs)
    XCTAssertEqual(shape.data.groups, before.groups)
    let weights = try shape.values(.activation)
    XCTAssertEqual(weights.count, shape.surface.points.count)
    XCTAssertTrue(weights.allSatisfy { (0...1).contains($0) })
    let mesh = try shape.geometry().mesh()
    XCTAssertGreaterThan(mesh.positions.count, shape.surface.points.count)
    XCTAssertTrue(try shape.surface.halfEdges().allSatisfy { $0.twin != nil })
    XCTAssertEqual(mesh.uv.count, mesh.positions.count)
    let old = shape.surface
    try shape.edit("base") { $0 + [0, -0.1, 0] }
    XCTAssertEqual(old.points[10], shape.surface.points[10])
    XCTAssertNotEqual(old.points[0], shape.surface.points[0])
    try shape.mirror(axis: 0)
    try shape.twist(radiansPerUnit: 0.15, taper: 0.1)
    try shape.relax()
    try shape.lattice(Array(repeating: [0, 0.1, 0], count: 8))
    _ = try shape.geometry().mesh()
    XCTAssertThrowsError(try SurfaceModel.sweep([guide[0], guide[0]]))
  }
  func testTopologyAndAttributeTransfer() throws {
    var shape = try SurfaceModel(
      PolygonSurface(
        points: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], primitives: [[0, 1, 2, 3]]))
    try shape.projectUV()
    try shape.set(.activation, [0, 1, 1, 0])
    try shape.split(ModelEdge(0, 1), at: 0.3)
    XCTAssertEqual(try shape.values(.activation).last, 0.3)
    try shape.weld(4, into: 0)
    try shape.extrude(face: 0, by: [0, 0, 1], inset: 0.25)
    XCTAssertEqual(shape.surface.primitives.count, 5)
    XCTAssertEqual(try shape.values(.activation), [0, 1, 1, 0, 0, 1, 1, 0])
    let saved = shape.surface
    XCTAssertThrowsError(try shape.bridge([0, 1, 2], [0, 2, 3]))
    XCTAssertEqual(shape.surface, saved)
    _ = try shape.geometry().mesh()
  }
  func testGraphValidationAndBindMatrices() throws {
    let bad = Assembly("Loop") {
      Joint("a", parent: "b")
      Joint("b", parent: "a")
      Part("part", .box, on: "a")
    }
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: bad))
    let missing = Assembly("Missing") {
      Joint("a", drive: Drive("speed"))
      Part("body", .box, on: "a")
    }
    XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: missing))
    let recipe = Assembly("Chain") {
      Socket("end", on: "arm", at: [0, 1, 0])
      Part("tool", .sphere, on: "end")
      Joint(
        "arm", parent: "root", at: [0, 1, 0], axis: [0, 0, 1], limits: 0...90, drive: Drive("turn"))
      Joint("root")
      RigControl("turn", 0, in: 0...180)
    }
    let d = try AssemblyDefinition(source: "", recipe: recipe)
    let root = SceneObject(shape: .cube)
    XCTAssertEqual(d.parents, [-1, 0, 1])
    let rest = try AssemblyPose(AssemblyInstance(d), root: root)
    rest.evaluate(root.transform, tick: 0)
    XCTAssertEqual(rest.objects.first?.transform.position, [0, 2, 0])
    let bind = try XCTUnwrap(rest.matrix(for: "end"))
    XCTAssertEqual((bind * d.inverseBinds[2]).columns.3, [0, 0, 0, 1])
    rest.evaluate(root.transform, tick: 0)
    XCTAssertEqual(rest.evaluations, 1)
    let pose = try AssemblyPose(AssemblyInstance(d, overrides: ["turn": 180]), root: root)
    pose.evaluate(root.transform, tick: 0)
    XCTAssertEqual(pose.objects[0].transform.position.x, -1, accuracy: 0.0001)
    XCTAssertEqual(pose.objects[0].transform.position.y, 1, accuracy: 0.0001)
    XCTAssertEqual(pose.objects[0].id, rest.objects[0].id)
    XCTAssertThrowsError(try AssemblyInstance(d, overrides: ["turn": 181]))
  }
}

extension ModelingTests {
  func testResidentChainTracksActualReads() throws {
    let n = 113
    let mass = AttributeKey<PointDomain, Float>("point.mass")
    var columns = Attributes<PointDomain>(count: n)
    try columns.bind(.restPosition, Array(repeating: .zero, count: n))
    try columns.bind(.restNormal, Array(repeating: [0, 1, 0], count: n))
    try columns.bind(.activation, Array(repeating: 0.5, count: n))
    try columns.bind(mass, Array(repeating: 0.25, count: n))
    let offset = PointProgram { p, u in
      p.position = p.restPosition + p.restNormal * (p.attribute(mass) * u.amount)
    }
    let graph = try MetalPointGraph([bulgeKernel(), offset], count: n)
    try graph.setColumns(columns)
    var controls = [KernelControls(amount: 1), KernelControls(amount: 2)]
    XCTAssertEqual(try graph.snapshot(controls)[n - 1].y, 1)
    XCTAssertEqual(graph.dispatches, 2)
    controls[1].time = 1
    XCTAssertEqual(try graph.snapshot(controls)[0].y, 1)
    XCTAssertEqual(graph.dispatches, 0)
    XCTAssertEqual(graph.uploadedBytes, 0)
    controls[1].amount = 1
    XCTAssertEqual(try graph.snapshot(controls)[0].y, 0.75)
    XCTAssertEqual(graph.dispatches, 1)
    XCTAssertEqual(graph.uploadedBytes, 16)
    controls[0].amount = 0
    XCTAssertEqual(try graph.snapshot(controls)[0].y, 0.25)
    XCTAssertEqual(graph.dispatches, 2)
    try columns.bind(mass, Array(repeating: 0.125, count: n))
    try graph.setColumns(columns)
    XCTAssertEqual(try graph.snapshot(controls)[0].y, 0.125)
    XCTAssertEqual(graph.dispatches, 1)
    XCTAssertEqual(graph.uploadedBytes, n * 4)
    graph.invalidate()
    XCTAssertEqual(try graph.snapshot(controls)[0].y, 0.125)
    XCTAssertEqual(graph.dispatches, 2)
  }
}
