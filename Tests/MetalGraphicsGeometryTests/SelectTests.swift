@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class SelectTests: XCTestCase {
  func pick(_ mesh: PolyMesh, _ of: String, _ rule: String, _ settings: [String: WiredValue] = [:]) throws -> (PolyPick, PickReport) {
    var all = settings
    all["of"] = .text(of)
    all["rule"] = .text(rule)
    return try mesh.picked(by: input(.group, all, mesh))
  }

  func count(_ mesh: PolyMesh, _ of: String, _ rule: String, _ settings: [String: WiredValue] = [:]) throws -> Int {
    let (pick, report) = try pick(mesh, of, rule, settings)
    XCTAssertEqual(report, PickReport(found: pick.count, wanted: pick.count))
    return pick.count
  }

  /// Points, edges and faces.
  func counts(_ mesh: PolyMesh, _ rule: String, _ settings: [String: WiredValue] = [:]) throws -> [Int] {
    try ["points", "edges", "faces"].map { try count(mesh, $0, rule, settings) }
  }

  func testAllAndFacing() throws {
    XCTAssertEqual(try counts(box(), "all"), [8, 12, 6])
    XCTAssertEqual(try counts(box(), "facing"), [0, 4, 1])
    XCTAssertEqual(try counts(box(), "facing", ["within": .number(60)]), [4, 4, 1])
    XCTAssertEqual(try counts(box(), "facing", ["direction": .vector([0, -1, 0]), "within": .number(90)]), [4, 8, 5])
    XCTAssertEqual(fault { _ = try pick(box(), "faces", "facing", ["direction": .vector([0, 0, 0])]) }, "Direction cannot be zero.")
  }

  func testInside() throws {
    XCTAssertEqual(try counts(sheet(4), "inside", ["size": .vector([0.5, 1, 0.5])]), [9, 12, 4])
  }

  func testSharperAndOpen() throws {
    XCTAssertEqual(try counts(box(.one, 2), "sharper"), [20, 24, 24])
    XCTAssertEqual(try counts(box(), "sharper", ["angle": .number(91)]), [0, 0, 0])
    XCTAssertEqual(try counts(sheet(3), "open"), [12, 12, 8])
    XCTAssertEqual(try counts(box(), "open"), [0, 0, 0])
  }

  func testRandom() throws {
    let mesh = sheet(20)
    for of in ["points", "edges", "faces"] {
      XCTAssertEqual(try count(mesh, of, "random", ["share": .number(0)]), 0)
      let all = try count(mesh, of, "all")
      XCTAssertEqual(try count(mesh, of, "random", ["share": .number(1)]), all)
      let half = try pick(mesh, of, "random").0
      XCTAssertEqual(Double(half.count), Double(all) / 2, accuracy: Double(all) * 0.1)
      XCTAssertEqual(half, try pick(mesh, of, "random").0)
      XCTAssertNotEqual(half, try pick(mesh, of, "random", ["seed": .number(1)]).0)
    }
  }

  func testLargerAndNamed() throws {
    XCTAssertEqual(try counts(box(), "larger", ["area": .number(3)]), [8, 12, 6])
    XCTAssertEqual(try counts(box(), "larger", ["area": .number(5)]), [0, 0, 0])
    var cube = box()
    cube.groups["lid"] = PolyPick(.face, (0..<6).map { $0 == 3 })
    XCTAssertEqual(try counts(cube, "named", ["name": .text("lid")]), [4, 4, 1])
    XCTAssertEqual(fault { _ = try pick(cube, "faces", "named", ["name": .text("no")]) }, "The mesh has no group \"no\".")
  }

  func testGrowShrinkAndInvert() throws {
    let flat = sheet(5)
    let one = WiredValue.words([PolyID.text(flat.faceIDs[12])])
    for (grow, faces) in [(1.0, 9), (2, 25), (100, 25), (-1, 0)] {
      let (out, report) = try pick(flat, "faces", "picked", ["picked": one, "grow": .number(grow)])
      XCTAssertEqual(out.count, faces, "\(grow)")
      XCTAssertEqual(report, PickReport(found: 1, wanted: 1))
    }
    let nine = WiredValue.words([6, 7, 8, 11, 12, 13, 16, 17, 18].map { PolyID.text(flat.faceIDs[$0]) })
    let shrunk = try pick(flat, "faces", "picked", ["picked": nine, "grow": .number(-1)]).0
    XCTAssertEqual(shrunk.members.indices.filter { shrunk.members[$0] }, [12])
    XCTAssertEqual(try pick(flat, "faces", "picked", ["picked": nine, "invert": .flag(true)]).0.count, 16)
    let middle = WiredValue.words([PolyID.text(sheet(2).pointIDs[4])])
    XCTAssertEqual(try pick(sheet(2), "points", "picked", ["picked": middle, "grow": .number(1)]).0.count, 5)
    let edge = WiredValue.words([PolyID.text(sheet(2).pointIDs[0]) + "-" + PolyID.text(sheet(2).pointIDs[1])])
    XCTAssertEqual(try pick(sheet(2), "edges", "picked", ["picked": edge, "grow": .number(1)]).0.count, 4)
  }

  func testEdgesByEitherOrder() throws {
    let cube = box()
    let edge = PolyTopology(cube).edges[5]
    let a = PolyID.text(cube.pointIDs[Int(edge.x)]), b = PolyID.text(cube.pointIDs[Int(edge.y)])
    for words in [["\(a)-\(b)"], ["\(b)-\(a)"]] {
      let (out, report) = try pick(cube, "edges", "picked", ["picked": .words(words)])
      XCTAssertEqual(out.members.indices.filter { out.members[$0] }, [5])
      XCTAssertEqual(report, PickReport(found: 1, wanted: 1))
    }
    let (_, report) = try pick(cube, "edges", "picked", ["picked": .words(["\(a)-\(b)", "\(b)-\(a)", "zz", "\(a)-", a])])
    XCTAssertEqual(report, PickReport(found: 1, wanted: 5))
    XCTAssertEqual(try pick(cube, "faces", "picked", ["picked": .numbers([])]).1, PickReport(found: 0, wanted: 0))
  }

  func testPickedStaysThroughChanges() throws {
    let cube = box()
    // The sides toward −x and +x.
    let words = WiredValue.words([cube.faceIDs[0], cube.faceIDs[1]].map(PolyID.text))
    let moved = try cube.arrayed(input(.array, [:], cube)).flipped()
    XCTAssertEqual(try pick(moved, "faces", "picked", ["picked": words]).1, PickReport(found: 2, wanted: 2))
    let cut = try cube.mirrored(input(.mirror, [:], cube))
    let (out, report) = try pick(cut, "faces", "picked", ["picked": words])
    XCTAssertEqual(report, PickReport(found: 1, wanted: 2))
    XCTAssertEqual(out.count, 1)
  }

  func testAWholeListWithAGroup() throws {
    var graph = GeometryGraph.list(from: .cube)
    try graph.set("cube", "segments", .vector([4, 4, 4]))
    let twist = try graph.insert(.twist)
    try graph.insert(.mirror)
    try graph.insert(.subdivide)
    let group = try graph.add(.group)
    try graph.set(group, "rule", .text("facing"))
    try graph.connect(WiredPort(group, "pick"), WiredPort(twist, "only"))
    func cooked() throws -> GeometryResult { try GeometryCook().cook(graph) { box() } }
    let once = try cooked()
    XCTAssertEqual(once.steps[twist]?.picks["only"], PickReport(found: 16, wanted: 16))
    try assertSolid(once.mesh)
    XCTAssertEqual(try cooked().mesh, once.mesh)
    // The group is to blame, not the step that it picks for.
    try graph.set(group, "direction", .vector([0, 0, 0]))
    XCTAssertThrowsError(try cooked()) { XCTAssertEqual(($0 as? StepFault)?.node, group) }
  }
}
