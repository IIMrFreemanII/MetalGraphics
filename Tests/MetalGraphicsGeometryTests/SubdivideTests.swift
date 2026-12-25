@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class SubdivideTests: XCTestCase {
  func divided(_ mesh: PolyMesh, _ levels: Double, creases: PolyPick? = nil) throws -> PolyMesh {
    try mesh.subdivided(input(.subdivide, ["levels": .number(levels)], mesh), creases: creases)
  }

  func testACubeOnce() throws {
    let out = try divided(box(), 1)
    XCTAssertEqual([out.pointCount, out.faceCount], [26, 24])
    for i in 0..<8 { for k in 0..<3 { XCTAssertEqual(abs(out.positions[i][k]), 5.0 / 9, accuracy: 1e-6) } }
    try assertSolid(out)
    XCTAssertEqual(try divided(box(), 0), box())
  }

  func testLevelsKeepItClosedAndTheSame() throws {
    let once = try divided(box(), 3), again = try divided(box(), 3)
    XCTAssertEqual(once, again)
    XCTAssertEqual(once.faceCount, 6 * 64)
    try assertSolid(once)
    try assertSolid(divided(box(), 5))
  }

  func testCreasesStay() throws {
    let cube = box(), t = PolyTopology(cube)
    let all = try divided(cube, 2, creases: PolyPick(.edge, t.edges.map { _ in true }))
    XCTAssertEqual(all.volume, 8, accuracy: 1e-5, "all edges sharp: still the cube")
    // Around the top only: its corners go to the middle of their sides, its height stays.
    let top = PolyPick(.edge, t.edges.map { cube.positions[Int($0.x)].y > 0 && cube.positions[Int($0.y)].y > 0 })
    let lid = try divided(cube, 3, creases: top)
    XCTAssertEqual(lid.bounds.max.y, 1, accuracy: 1e-6)
    XCTAssertGreaterThan(lid.bounds.min.y, -1)
    try assertSolid(lid)
  }

  func testOpenEdgesStayInTheirPlane() throws {
    let out = try divided(sheet(2), 2)
    XCTAssertTrue(out.positions.allSatisfy { $0.y == 0 })
    XCTAssertEqual(out.bounds.max.x, 0.5, accuracy: 1e-6, "the middle of a side stays")
    XCTAssertEqual(out.faceCount, 64)
  }

  func testValuesAndGroupsGoAlong() throws {
    var cube = box()
    let t = PolyTopology(cube)
    cube.columns["point.x"] = PolyColumn(.point, .number, cube.positions.map(\.x))
    cube.columns["face.part"] = PolyColumn(.face, .number, (0..<6).map(Float.init))
    cube.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, cube.corners.indices.flatMap { [[0, 0], [1, 0], [1, 1], [0, 1]][$0 % 4] as [Float] })
    cube.columns["edge.crease"] = PolyColumn(.edge, .number, t.edges.indices.map(Float.init))
    cube.groups["side"] = PolyPick(.face, (0..<6).map { $0 == 2 })
    cube.groups["rim"] = PolyPick(.edge, t.edges.indices.map { $0 == 3 })
    let out = try divided(cube, 2)
    try out.check()
    for (p, x) in zip(out.positions, out.columns["point.x"]!.values) { XCTAssertEqual(p.x, x, accuracy: 1e-6) }
    XCTAssertEqual(out.groups["side"]!.count, 16)
    XCTAssertEqual(out.groups["rim"]!.count, 4)
    XCTAssertEqual(out.columns["edge.crease"]!.values.filter { $0 == 7 }.count, 4)
    XCTAssertEqual(out.columns["face.part"]!.values.filter { $0 == 5 }.count, 16)
    let uv = out.columns[PolyMesh.uv]!.values
    XCTAssertEqual(Set(uv), [0, 0.25, 0.5, 0.75, 1])
  }

  func testTooMuchIsRefusedBeforeTheWork() throws {
    let start = ContinuousClock.now
    let words = fault { _ = try divided(sheet(500), 3) }
    XCTAssertEqual(words, "This would make 4,004,001 points; the most is 4,000,000.")
    XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
  }

  func testWhatIsRoundedShowsNoEdges() throws {
    let cube = box(), t = PolyTopology(cube)
    let round = try divided(cube, 1)
    XCTAssertNil(round.columns[PolyMesh.hard])
    XCTAssertEqual(round.drawn().positions.count, round.pointCount, "smooth all over")
    let sharp = try divided(cube, 2, creases: PolyPick(.edge, t.edges.indices.map { $0 == 0 }))
    XCTAssertEqual(sharp.columns[PolyMesh.hard]!.values.filter { $0 == 1 }.count, 4)
  }

  /// 15 ms is the aim; the bound leaves room for a busy machine.
  func testSpeed() throws {
    let flat = sheet(224)
    XCTAssertEqual(flat.faceCount, 50_176)
    let times = try (0..<7).map { _ in
      let start = ContinuousClock.now
      _ = try divided(flat, 1)
      return ContinuousClock.now - start
    }
    print("SPEED subdivide 50,176 quads:", times.min()!)
    XCTAssertLessThan(times.min()!, .milliseconds(60))
  }

  func testStopsWhenNobodyWaits() {
    struct Stop: Error {}
    var rounds = 0
    let x = OperationInput(GeometryNode(id: "s", kind: .subdivide, settings: ["levels": .number(4)]), box()) { rounds += 1; if rounds == 2 { throw Stop() } }
    XCTAssertThrowsError(try box().subdivided(x, creases: nil)) { XCTAssertTrue($0 is Stop) }
  }

  func testSmooth() throws {
    var rough = sheet(8, 8)
    for i in rough.positions.indices where i % 2 == 0 { rough.positions[i].y = 0.5 }
    func roughness(_ m: PolyMesh) -> Float { PolyTopology(m).edges.reduce(0) { $0 + abs(m.positions[Int($1.x)].y - m.positions[Int($1.y)].y) } }
    let out = try rough.smoothed(input(.smooth, [:], rough))
    XCTAssertLessThan(roughness(out), roughness(rough) * 0.7)
    XCTAssertEqual(out.positions[0], rough.positions[0], "open edges are held")
    XCTAssertEqual(try rough.smoothed(input(.smooth, ["strength": .number(0)], rough)).positions, rough.positions)
    let only = PolyPick(.point, rough.positions.indices.map { $0 == 40 })
    let one = try rough.smoothed(input(.smooth, [:], rough, picks: ["only": only]))
    XCTAssertEqual(rough.positions.indices.filter { one.positions[$0] != rough.positions[$0] }, [40])
  }
}
