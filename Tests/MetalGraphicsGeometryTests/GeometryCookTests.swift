@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class GeometryCookTests: XCTestCase {
  func testAListIsMadeMovedAndTaken() throws {
    var graph = GeometryGraph.list()
    let a = try graph.insert(.subdivide), b = try graph.insert(.mirror), c = try graph.insert(.smooth, after: a)
    XCTAssertEqual(graph.rows.map(\.id), ["object", a, c, b])
    try graph.shift(b, after: "object")
    XCTAssertEqual(graph.rows.map(\.id), ["object", b, a, c])
    try graph.shift(b, after: b)
    try graph.take(a)
    XCTAssertEqual(graph.rows.map(\.id), ["object", b, c])
    try graph.validate()
    XCTAssertEqual(try graph.start(from: .cube), "cube")
    XCTAssertEqual(graph.rows.map(\.id), ["cube", b, c])
    XCTAssertEqual(fault { try graph.take("cube") }, "The list needs what it starts from; take something else in its place.")
    XCTAssertEqual(fault { try graph.insert(.sphere) }, "\"Sphere\" starts a list; it cannot come after something.")
    XCTAssertEqual(fault { try graph.insert(.smooth, after: "nobody") }, "There is no operation \"nobody\" in the list.")
  }

  func testTakingAStepTakesItsPick() throws {
    var graph = GeometryGraph.list()
    let smooth = try graph.insert(.smooth), mirror = try graph.insert(.mirror), group = try graph.add(.group)
    try graph.connect(WiredPort(group, "pick"), WiredPort(smooth, "only"))
    XCTAssertEqual(fault { try graph.connect(WiredPort(group, "pick"), WiredPort("output", "mesh")) }, "\"Mesh\" of \"Output\" takes a mesh, not a pick.")
    try graph.take(smooth)
    XCTAssertEqual(graph.nodes.map(\.id).sorted(), [mirror, "object", "output"].sorted())
  }

  func testADoubleHasItsOwnPick() throws {
    var graph = GeometryGraph.list()
    let smooth = try graph.insert(.smooth), mirror = try graph.insert(.mirror), group = try graph.add(.group)
    try graph.set(smooth, "times", .number(9))
    try graph.rename(smooth, "Softer")
    try graph.set(group, "rule", .text("facing"))
    try graph.connect(WiredPort(group, "pick"), WiredPort(smooth, "only"))
    let double = try graph.duplicate(smooth)
    XCTAssertEqual(graph.rows.map(\.id), ["object", smooth, double, mirror])
    let made = try XCTUnwrap(graph.node(double)), pick = try XCTUnwrap(graph.source(of: double, "only")).node
    XCTAssertEqual([made.value("times"), .text(made.name ?? "")], [.number(9), .text("Softer")])
    XCTAssertNotEqual(pick, group)
    XCTAssertEqual(graph.node(pick)?.value("rule"), .text("facing"))
    try graph.validate()
    XCTAssertEqual(fault { try graph.duplicate("object") }, "\"Object\" starts the list; there is only one.")
  }

  func testJSONComesBackTheSame() throws {
    var graph = GeometryGraph.list()
    let step = try graph.insert(.subdivide)
    try graph.set(step, "levels", .number(3))
    try graph.turn(step, on: false)
    try graph.rename(step, "Rounder")
    let coder = JSONEncoder()
    coder.outputFormatting = .sortedKeys
    let data = try coder.encode(graph)
    XCTAssertEqual(try JSONDecoder().decode(GeometryGraph.self, from: data), graph)
    XCTAssertEqual(fault { try graph.set(step, "levels", .number(2.5)) }, "\"Levels\" takes a whole number, 0 to 5.")
    let wrong = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"levels\":3", with: "\"levels\":9")
    XCTAssertThrowsError(try JSONDecoder().decode(GeometryGraph.self, from: Data(wrong.utf8)))
  }

  func testEveryKindIsDescribed() throws {
    for kind in OperationKind.allCases {
      let known = kind.definition
      XCTAssertEqual(Set(known.settings.map(\.name)).count, known.settings.count, kind.rawValue)
      for setting in known.settings {
        XCTAssertNoThrow(try setting.check(setting.standard), "\(kind) \(setting.name)")
        XCTAssertFalse(setting.help.isEmpty || setting.label.isEmpty)
      }
    }
  }

  func testOnlyWhatChangedIsWorkedOutAgain() throws {
    let cook = GeometryCook()
    var graph = GeometryGraph.list()
    let a = try graph.insert(.subdivide), b = try graph.insert(.smooth), c = try graph.insert(.mirror)
    var starts = 0
    func result(_ key: String = "one") throws -> GeometryResult { try cook.cook(graph, startKey: key) { starts += 1; return box() } }
    let first = try result()
    XCTAssertEqual([first.worked, starts], [4, 1])
    XCTAssertEqual(Set(first.steps.keys), ["object", a, b, c])
    XCTAssertEqual(first.steps[a]?.faces, 24)
    XCTAssertEqual(try result().worked, 0)
    try graph.set(c, "at", .number(-0.1))
    XCTAssertEqual(try result().worked, 1)
    try graph.set(c, "at", .number(0))
    let back = try result()
    XCTAssertEqual(back.worked, 0)
    XCTAssertEqual(back.mesh, first.mesh)
    XCTAssertEqual(try result("two").worked, 4)
    try graph.turn(b, on: false)
    let without = try result()
    XCTAssertEqual(without.worked, 1)
    XCTAssertNil(without.steps[b])
    XCTAssertEqual(try GeometryCook().cook(graph, startKey: "x") { box() }.mesh, without.mesh, "from nothing the same, bit for bit")
    XCTAssertEqual(try cook.cook(graph, startKey: "one", at: a) { box() }.mesh.faceCount, 24)
  }

  func testItSaysWhichStepIsNext() throws {
    let cook = GeometryCook()
    var graph = GeometryGraph.list(), heard = [String]()
    let a = try graph.insert(.subdivide), b = try graph.insert(.smooth)
    func work() throws { _ = try cook.cook(graph, onStep: { heard.append("\($0) \($1) of \($2)") }) { box() } }
    try work()
    XCTAssertEqual(heard, ["object 0 of 3", "\(a) 1 of 3", "\(b) 2 of 3"])
    try graph.set(b, "times", .number(2))
    heard = []
    try work()
    XCTAssertEqual(heard, ["\(b) 2 of 3"], "only what is worked out again")
  }

  func testAFaultSaysWhere() throws {
    var graph = GeometryGraph.list()
    let mirror = try graph.insert(.mirror)
    try graph.set(mirror, "at", .number(4))
    XCTAssertThrowsError(try GeometryCook().cook(graph) { box() }) {
      XCTAssertEqual(($0 as? StepFault)?.node, mirror)
      XCTAssertEqual($0.localizedDescription, "Mirror: Nothing is left on this side of the mirror.")
    }
  }

  func testTheOldestResultsGo() throws {
    let size = box(.one, 8).bytes
    let cook = GeometryCook(mostBytes: size * 3 + size / 2)
    let graph = GeometryGraph.list()
    for i in 0..<6 { _ = try cook.cook(graph, startKey: "\(i)") { box(.one, 8) } }
    XCTAssertEqual(cook.bytes, size * 3)
    XCTAssertEqual(try cook.cook(graph, startKey: "5") { box(.one, 8) }.worked, 0)
    XCTAssertEqual(try cook.cook(graph, startKey: "0") { box(.one, 8) }.worked, 1)
  }
}
