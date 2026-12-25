@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class ValuesTests: XCTestCase {
  private func cook(_ graph: GeometryGraph, at node: String? = nil, start: PolyMesh = sheet(8), other: PolyMesh? = nil) throws -> GeometryResult {
    try GeometryCook().cook(graph, at: node, other: { name in
      guard let other else { throw GeometryFault("None.") }
      return OtherMesh(key: name) { other }
    }) { start }
  }

  func testAnExpressionMovesThePoints() throws {
    var graph = GeometryGraph.list()
    let step = try graph.insert(.expression)
    try graph.set(step, "formula", .text("position + normal * position.x"))
    XCTAssertEqual(try cook(graph).mesh.positions.map(\.y), sheet(8).positions.map(\.x))
    try graph.set(step, "formula", .text("position.x"))
    XCTAssertEqual(fault { _ = try self.cook(graph) }, "Expression: The position is a vector, such as position + normal * 0.1; this gives a number.")
    try graph.set(step, "formula", .text("position + normal *"))
    XCTAssertEqual(fault { _ = try self.cook(graph) }, "Expression: The expression ends too early; here comes a number, a name or \"(\". (letter 20)")
  }

  func testAnExpressionMakesValuesForLaterSteps() throws {
    var graph = GeometryGraph.list()
    let wear = try graph.insert(.expression), half = try graph.insert(.expression), group = try graph.add(.group)
    for (setting, value) in ["formula": "position.x > 0", "into": "wear", "of": "faces"] { try graph.set(wear, setting, .text(value)) }
    for (setting, value) in ["formula": "5", "into": "wear", "of": "faces"] { try graph.set(half, setting, .text(value)) }
    try graph.set(group, "rule", .text("inside"))
    try graph.set(group, "center", .vector([0, 0, 0.5]))
    try graph.set(group, "size", .vector([4, 4, 1]))
    try graph.connect(WiredPort(group, "pick"), WiredPort(half, "only"))
    let made = try cook(graph), column = try XCTUnwrap(made.mesh.columns["wear"])
    // Outside of its pick what the first one said stays.
    XCTAssertEqual([0, 1, 5].map { v in column.values.count { $0 == v } }, [16, 16, 32])
    XCTAssertEqual(made.steps[half]?.values["values"], 0...5)
    for (into, words) in [("normal", "\"normal\" has a meaning of its own; take another name."), ("2x", "\"2x\" is no name for values: letters, numbers and _, a letter first."),
                          ("corner.uv", "\"corner.uv\" takes a vector for each corner.")] {
      try graph.set(half, "into", .text(into))
      XCTAssertEqual(fault { _ = try self.cook(graph) }, "Expression: " + words)
    }
    try graph.set(half, "of", .text("corners"))
    try graph.set(half, "formula", .text("position.x + 0.5 > 2 ? vector(0) : vector(position.x, position.z, 0)"))
    try graph.disconnect(WiredPort(group, "pick"), WiredPort(half, "only"))
    XCTAssertEqual(try cook(graph).mesh.columns["corner.uv"]?.kind, .pair)
  }

  func testAMaskSaysHowMuch() throws {
    var graph = GeometryGraph.list()
    let step = try graph.insert(.transform), mask = try graph.add(.expression)
    try graph.set(step, "move", .vector([0, 2, 0]))
    try graph.set(mask, "formula", .text("position.x * 4"))
    try graph.connect(WiredPort(mask, "values"), WiredPort(step, "mask"))
    let made = try cook(graph)
    XCTAssertEqual(made.mesh.positions.map(\.y), sheet(8).positions.map { min(1, max(0, $0.x * 4)) * 2 })
    XCTAssertEqual(made.steps[step]?.values["mask"], -2...2)
    // Looked at, it shows its values on what comes into the step.
    let seen = try cook(graph, at: mask)
    XCTAssertEqual(seen.mesh.positions, sheet(8).positions)
    XCTAssertEqual(seen.mesh.columns["mask"]?.values, sheet(8).positions.map { $0.x * 4 })
    try graph.turn(mask, on: false)
    XCTAssertEqual(try cook(graph).mesh.positions.map(\.y), Array(repeating: 2, count: 81))
    try graph.turn(mask, on: true)
    try graph.set(mask, "formula", .text("position"))
    XCTAssertEqual(fault { _ = try self.cook(graph) }, "Expression: A mask is one number for each point; Expression gives a vector. Take .x, .y or .z of it, or its length.")
    // It goes with the step it works for, and is doubled with it.
    let double = try graph.duplicate(step)
    XCTAssertNotEqual(graph.source(of: double, "mask")?.node, mask)
    XCTAssertEqual(graph.nodes.count, 6)
    try graph.take(step)
    XCTAssertNil(graph.node(mask))
    XCTAssertEqual(graph.nodes.count, 4)
  }

  func testMasksForFacesAndCopies() throws {
    var graph = GeometryGraph.list()
    let step = try graph.insert(.extrude), mask = try graph.add(.expression)
    try graph.set(step, "each", .flag(true))
    try graph.set(step, "distance", .number(1))
    try graph.set(mask, "of", .text("faces"))
    try graph.set(mask, "formula", .text("number == 3 ? 0.5 : number == 9"))
    try graph.connect(WiredPort(mask, "values"), WiredPort(step, "mask"))
    let made = try cook(graph).mesh
    XCTAssertEqual(made.faceCount, 64 + 8)
    XCTAssertEqual(Set(made.positions.map(\.y)), [0, 0.5, 1])
    try made.check()

    func scatter(_ formula: String?, _ settings: [String: WiredValue], _ kind: OperationKind = .scatter) throws -> [SIMD3<Float>] {
      let mesh = sheet(8), node = GeometryNode(id: "s", kind: kind, settings: settings.merging(["with": .text("a")]) { a, _ in a })
      let masks = try formula.map { ["mask": PolyColumn(.point, .number, try MeshExpression($0, ExpressionGround(mesh, .point, PolyTopology(mesh))).work())] } ?? [:]
      let input = OperationInput(node, mesh, masks: masks, models: ["with": CopyModel(key: "", turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) { box() }])
      return try (kind == .copy ? input.copied() : input.scattered()).flatMap(\.places.positions)
    }
    // As many in all, but only where the mask lets them; by density fewer.
    let all = try scatter("position.x > 0", ["number": .number(400)])
    XCTAssertEqual(all.count, 400)
    XCTAssertTrue(all.allSatisfy { $0.x > -0.126 })
    let ramp = try scatter("position.x + 0.5", ["number": .number(4000)])
    XCTAssertEqual(Double(ramp.count { $0.x > 0 }) / 4000, 0.75, accuracy: 0.03)
    XCTAssertEqual(try scatter("position.x + 0.5", ["by": .text("density"), "density": .number(1000)]).count, 500)
    XCTAssertEqual(fault { _ = try scatter("0", [:]) }, "The mask is 0 everywhere.")
    XCTAssertEqual(Double(try scatter("0.5", [:], .copy).count), 40, accuracy: 15)
    XCTAssertEqual(try scatter("position.x > 0.2", [:], .copy).count, sheet(8).positions.count { $0.x > 0.2 })
  }

  func testMeasure() throws {
    func measure(_ mesh: PolyMesh, _ settings: [String: WiredValue], other: PolyMesh? = nil) throws -> [Float] {
      let node = GeometryNode(id: "m", kind: .measure, settings: settings)
      return try XCTUnwrap(mesh.values(OperationInput(node, mesh, other: other)).first).column.values
    }
    XCTAssertTrue(try measure(box(), ["scale": .text("real")]).allSatisfy { abs($0 - 90) < 1e-3 })
    XCTAssertTrue(try measure(box().flipped(), ["scale": .text("real")]).allSatisfy { abs($0 + 90) < 1e-3 })
    XCTAssertEqual(try measure(box([1, 2, 3]), ["what": .text("area"), "of": .text("faces"), "scale": .text("real")]).sorted(), [8, 8, 12, 12, 24, 24])
    XCTAssertEqual(Set(try measure(box(), ["what": .text("height"), "invert": .flag(true)])), [0, 1])
    let far: [String: WiredValue] = ["what": .text("distance"), "with": .text("b"), "scale": .text("real")]
    XCTAssertEqual(try measure(box([3, 1, 1]), far, other: box()).max()!, 2, accuracy: 1e-5)
    XCTAssertEqual(try measure(sheet(1, 10), far, other: box()).max()!, sqrt(32), accuracy: 1e-4)
    XCTAssertEqual(try measure(sheet(1, 10), far.merging(["scale": .text("between"), "high": .number(1)]) { $1 }, other: box()), [1, 1, 1, 1])
  }

  func testTransferTakesFromTheNearest() throws {
    var other = sheet(2, 4)
    other.columns["heat"] = PolyColumn(.point, .number, other.positions.map(\.x))
    other.columns["side"] = PolyColumn(.face, .number, [0, 1, 2, 3])
    var graph = GeometryGraph.list()
    let step = try graph.insert(.transfer)
    try graph.set(step, "with", .text("b"))
    let start = sheet(8).placed(by: simd_float4x4(translation: [0, 1, 0]))
    let made = try cook(graph, start: start, other: other).mesh
    for (i, value) in try XCTUnwrap(made.columns["heat"]).values.enumerated() { XCTAssertEqual(value, start.positions[i].x, accuracy: 1e-5) }
    XCTAssertEqual(Set(try XCTUnwrap(made.columns["side"]).values), [0, 1, 2, 3])
    try graph.set(step, "column", .text("position"))
    XCTAssertTrue(try cook(graph, start: start, other: other).mesh.positions.allSatisfy { abs($0.y) < 1e-6 })
    try graph.set(step, "column", .text("cold"))
    XCTAssertEqual(fault { _ = try self.cook(graph, other: other) }, "Transfer: The other object has no values \"cold\", only \"heat\", \"side\".")
  }

  func testNumbersByName() throws {
    var mesh = box()
    mesh.groups["g"] = PolyPick(.face, [true, false, false, false, false, false])
    XCTAssertEqual(try mesh.numbers("position.y").values, mesh.positions.map(\.y))
    XCTAssertEqual(try mesh.numbers("g").values, [1, 0, 0, 0, 0, 0])
    XCTAssertEqual(fault { _ = try mesh.numbers("position") }, "\"position\" is not one number; say which, such as position.x.")
    let uv = try XCTUnwrap(mesh.painted(mesh.numbers("position.y"), over: -1...1).columns[PolyMesh.uv])
    XCTAssertEqual(Set(uv.values.map { ($0 * 1000).rounded() }), [2, 998, 500])
  }
}

private extension simd_float4x4 {
  init(translation: SIMD3<Float>) { self.init(diagonal: .one); columns.3 = SIMD4(translation, 1) }
}
