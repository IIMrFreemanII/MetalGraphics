import MetalGraphicsGeometry
import MetalGraphicsNodes
@testable import MetalGraphicsRendering
import simd
import XCTest

final class OutsideSettingTests: XCTestCase {
  private func fault(_ work: () throws -> Void) -> String? { do { try work(); return nil } catch { return error.localizedDescription } }

  /// A box with a wall 0.1 thick, open above.
  private func box() throws -> ObjectOperations {
    var graph = GeometryGraph.list(from: .cube)
    let cut = try graph.insert(.subtract), inside = try graph.add(.cube), up = try graph.add(.transform)
    try graph.set("cube", "size", .vector([2, 1, 1]))
    try graph.set(inside, "size", .vector([1.8, 1, 0.8]))
    try graph.set(up, "move", .vector([0, 0.1, 0]))
    try graph.connect(WiredPort(inside, "mesh"), WiredPort(up, "mesh"))
    try graph.connect(WiredPort(up, "mesh"), WiredPort(cut, "with"))
    return ObjectOperations(graph, start: .shape(.cube))
  }

  func testOneSliderTurnsSeveral() throws {
    var made = try box()
    try made.expose("cube", "size", part: "x", as: "Length")
    try made.expose("cube2", "size", part: "x", as: "Length")
    XCTAssertEqual(made.outside.map(\.places.count), [2])
    XCTAssertEqual(made.outside[0].places[1].plus, -0.2)
    XCTAssertEqual(try made.value(outside: "Length"), .number(2))
    XCTAssertEqual(try made.setting(of: made.outside[0]).kind, .number(0.0001...10_000, unit: "m"))
    try made.set(outside: "Length", .number(3))
    XCTAssertEqual(try made.graph.value("cube", "size"), .vector([3, 1, 1]))
    XCTAssertEqual(try made.graph.value("cube2", "size"), .vector([2.8, 1, 0.8]))
    // Turned at the step, the slider and the rest go along.
    try made.set("cube2", "size", .vector([0.8, 1, 0.7]))
    XCTAssertEqual(try made.value(outside: "Length"), .number(1))
    XCTAssertEqual(try made.graph.value("cube", "size"), .vector([1, 1, 1]))
    XCTAssertEqual(try made.graph.value("cube2", "size"), .vector([0.8, 1, 0.7]))
    // A value that one of them cannot have changes none.
    let before = made
    XCTAssertEqual(fault { try made.set(outside: "Length", .number(0.1)) }, "\"Size\" takes three numbers, 0.0001 to 10000 m.")
    XCTAssertEqual(made, before)
    try made.expose("transform", "move", part: "x", as: "Length", times: 0.5, plus: -0.5)
    XCTAssertEqual(try made.graph.value("transform", "move"), .vector([0, 0.1, 0]))
    XCTAssertEqual(fault { try made.expose("cube", "size", as: "Size") }, "A part of this is outside already.")
    XCTAssertEqual(fault { try made.expose("cube", "size", part: "x", as: "Other") }, "This is \"Length\" outside already.")
    XCTAssertEqual(fault { try made.expose("subtract", "hide", as: "Length") }, "\"Length\" is another sort of value.")

    try made.takeBack("cube", "size", part: "x")
    XCTAssertEqual(try made.value(outside: "Length"), .number(1))
    // A step that goes takes its places along.
    try made.graph.take("subtract")
    XCTAssertEqual(made.outside, [])
  }

  func testCopiesKeepTheirSliders() throws {
    var one = try box()
    one.asset = OperationsAsset(name: "Box")
    try one.expose("cube", "size", part: "y", as: "Height")
    try one.expose("cube", "segments", as: "Rows")
    var two = one
    try two.set(outside: "Height", .number(0.5))
    let bevel = try one.graph.insert(.bevel)
    try one.takeBack("Rows")
    two.take(stepsOf: one)
    XCTAssertNotNil(two.graph.node(bevel))
    XCTAssertEqual(two.outside.map(\.name), ["Height"])
    XCTAssertEqual(try two.value(outside: "Height"), .number(0.5))
    XCTAssertEqual(try one.value(outside: "Height"), .number(1))

    let data = try JSONEncoder().encode(two)
    XCTAssertEqual(try JSONDecoder().decode(ObjectOperations.self, from: data), two)
    let plain = String(decoding: try JSONEncoder().encode(try box()), as: UTF8.self)
    XCTAssertFalse(plain.contains("outside") || plain.contains("asset"))
    let broken = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"part\":\"y\"", with: "\"part\":\"w\"")
    XCTAssertThrowsError(try JSONDecoder().decode(ObjectOperations.self, from: Data(broken.utf8)))
  }

  func testAnObjectWithoutAnythingYet() throws {
    var object = SceneObject(shape: .cube, name: "New")
    try object.setOperations(GeometryGraph(nodes: [GeometryNode(id: "output", kind: .output)]))
    XCTAssertNil(try object.workOut())
    var scene = RenderScene(objects: [object], lights: [], shadowsEnabled: true)
    XCTAssertEqual(scene.hiddenByOperations, [object.id])
    let cube = try XCTUnwrap(scene.objects[0].operations?.graph.add(.cube))
    XCTAssertEqual(scene.hiddenByOperations, [object.id])
    try scene.objects[0].operations?.graph.connect(WiredPort(cube, "mesh"), WiredPort("output", "mesh"))
    XCTAssertEqual(scene.hiddenByOperations, [])
    XCTAssertEqual(try scene.objects[0].workOut()?.mesh.faceCount, 6)
  }
}
