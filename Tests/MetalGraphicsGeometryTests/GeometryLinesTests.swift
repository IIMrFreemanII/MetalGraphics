@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

/// Graphs with more than one line.
final class GeometryLinesTests: XCTestCase {
  private func cook(_ graph: GeometryGraph, _ cook: GeometryCook = GeometryCook(), at node: String? = nil) throws -> GeometryResult { try cook.cook(graph, at: node) { box() } }
  private func wire(_ graph: inout GeometryGraph, _ from: String, _ to: String, _ socket: String, _ output: String = "mesh") throws {
    try graph.connect(WiredPort(from, output), WiredPort(to, socket))
  }

  /// A cube without a cylinder, whose own edges are bevelled first.
  private func drilled() throws -> (graph: GeometryGraph, cut: String, pin: String, bevel: String) {
    var graph = GeometryGraph.list(from: .cube)
    let cut = try graph.insert(.subtract), pin = try graph.add(.cylinder), bevel = try graph.add(.bevel)
    try graph.set(pin, "radius", .number(0.2))
    try graph.set(pin, "height", .number(2))
    try graph.set(bevel, "width", .number(0.02))
    try wire(&graph, pin, bevel, "mesh")
    try wire(&graph, bevel, cut, "with")
    try graph.validate()
    return (graph, cut, pin, bevel)
  }

  func testALineBesideTheOther() throws {
    let (graph, cut, pin, bevel) = try drilled(), cook = GeometryCook()
    let made = try self.cook(graph, cook)
    try assertSolid(made.mesh, euler: 0)
    XCTAssertEqual(made.worked, 4)
    XCTAssertEqual(Set(made.steps.keys), ["cube", cut, pin, bevel])
    XCTAssertEqual(try self.cook(graph, cook).worked, 0)
    // What only the one line needs is not done again for the other.
    var next = graph
    try next.set(bevel, "width", .number(0.03))
    XCTAssertEqual(try self.cook(next, cook).worked, 2)
    XCTAssertEqual(try self.cook(next, cook, at: bevel).worked, 0)
    // Bit for bit as if the other shape came from another object.
    var alone = GeometryGraph.list(from: .cube)
    let same = try alone.insert(.subtract)
    XCTAssertEqual(same, cut)
    try alone.set(same, "with", .text("b"))
    let side = try self.cook(graph, at: bevel).mesh
    let other = try GeometryCook().cook(alone, other: { _ in OtherMesh(key: "b") { side } }) { box() }
    XCTAssertEqual(other.mesh, made.mesh)
  }

  func testWhatIsBesideGoesWithItsStep() throws {
    var (graph, cut, pin, bevel) = try drilled()
    let double = try graph.duplicate(cut)
    XCTAssertEqual(graph.nodes.count, 8)
    XCTAssertEqual(graph.rows.map(\.id), ["cube", cut, double])
    let line = try XCTUnwrap(graph.source(of: double, "with")).node
    XCTAssertNotEqual(line, bevel)
    XCTAssertEqual(graph.source(of: line, "mesh").flatMap { graph.node($0.node) }?.value("radius"), .number(0.2))
    try graph.take(cut)
    XCTAssertNil(graph.node(pin))
    XCTAssertNil(graph.node(bevel))
    XCTAssertEqual(graph.nodes.count, 5)
    XCTAssertEqual(Set(graph.working.map(\.kind)), [.cube, .subtract, .cylinder, .bevel])
  }

  func testOffStepsInALineLetTheMeshThrough() throws {
    var (graph, _, _, bevel) = try drilled()
    try graph.turn(bevel, on: false)
    let made = try cook(graph)
    XCTAssertNil(made.steps[bevel])
    try assertSolid(made.mesh, euler: 0)
  }

  func testNewFacesAndCutEdgesArePicked() throws {
    var (graph, cut, _, _) = try drilled()
    let round = try graph.insert(.bevel)
    try graph.set(round, "width", .number(0.01))
    try wire(&graph, cut, round, "only", "cut")
    let made = try cook(graph)
    let edges = try XCTUnwrap(made.steps[round]?.picks["only"]?.found)
    XCTAssertGreaterThanOrEqual(edges, 64)
    XCTAssertEqual(made.mesh.groups["\(cut).cut"]?.domain, .edge)
    try assertSolid(made.mesh, euler: 0)

    var tower = GeometryGraph.list(from: .cube)
    let up = try tower.insert(.extrude), group = try tower.add(.group), inset = try tower.insert(.inset)
    try tower.set(group, "rule", .text("facing"))
    try wire(&tower, group, up, "only", "pick")
    try wire(&tower, up, inset, "only", "faces")
    XCTAssertEqual(try cook(tower).steps[inset]?.picks["only"], PickReport(found: 4, wanted: 4))
    // Off, it made nothing: the next step does nothing rather than everything.
    try tower.turn(up, on: false)
    XCTAssertEqual(try cook(tower).mesh.faceCount, 6)
    // Before it, there is nothing to pick yet.
    try tower.turn(up, on: true)
    try tower.disconnect(WiredPort(up, "faces"), WiredPort(inset, "only"))
    try tower.shift(inset, after: "cube")
    try tower.insert(.fill)
    XCTAssertEqual(fault { try self.wire(&tower, up, inset, "only", "faces") }, "The wires go in a circle.")
  }

  func testLookingAtAGroup() throws {
    var graph = GeometryGraph.list(from: .cube)
    let step = try graph.insert(.extrude), group = try graph.add(.group)
    XCTAssertEqual(fault { _ = try self.cook(graph, at: group) }, "Group: It picks for no step yet. Wire it to an Only.")
    try wire(&graph, group, step, "only", "pick")
    let seen = try cook(graph, at: group).mesh
    XCTAssertEqual(seen.faceCount, 6)
    XCTAssertEqual(seen.groups[GeometryCook.picked]?.count, 6)
  }

  func testOnlyObjectsAreCopied() throws {
    var graph = GeometryGraph.list(from: .grid)
    let scatter = try graph.insert(.scatter), other = try graph.add(.other)
    try graph.set(other, "with", .text("a"))
    try wire(&graph, other, scatter, "with")
    XCTAssertEqual(graph.usedObjects.map(\.name), ["a"])
    XCTAssertEqual(graph.usedObjects.map(\.node.id), [scatter])
    let made = try GeometryCook().cook(graph, model: { name in CopyModel(key: name, turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) { box() } }) { box() }
    XCTAssertEqual(made.copies.map(\.of), ["a"])
    try graph.disconnect(WiredPort(other, "mesh"), WiredPort(scatter, "with"))
    let cube = try graph.add(.cube)
    try wire(&graph, cube, scatter, "with")
    XCTAssertEqual(fault { _ = try self.cook(graph) }, "Scatter: Only an Other Object can be copied.")
    XCTAssertEqual(graph.usedObjects.map(\.name), [])
  }

  func testCirclesAndLooseEnds() throws {
    let graph = GeometryGraph(nodes: [GeometryNode(id: "output", kind: .output)])
    XCTAssertEqual(fault { _ = try self.cook(graph) }, "Output: Nothing leads into it.")
    let circle = GeometryGraph(nodes: [GeometryNode(id: "a", kind: .smooth), GeometryNode(id: "b", kind: .smooth), GeometryNode(id: "output", kind: .output)],
                               wires: [WiredLink(WiredPort("a", "mesh"), WiredPort("b", "mesh")), WiredLink(WiredPort("b", "mesh"), WiredPort("a", "mesh")),
                                       WiredLink(WiredPort("b", "mesh"), WiredPort("output", "mesh"))])
    XCTAssertEqual(fault { _ = try self.cook(circle) }, "The wires go in a circle.")
  }
}
