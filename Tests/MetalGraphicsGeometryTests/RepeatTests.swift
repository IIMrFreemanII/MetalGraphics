@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class RepeatTests: XCTestCase {
  func arrayed(_ mesh: PolyMesh, _ settings: [String: WiredValue]) throws -> PolyMesh {
    let out = try mesh.arrayed(input(.array, settings, mesh))
    try out.check()
    return out
  }

  /// A small box at distance 3 from the y axis, toward z.
  func away() -> PolyMesh {
    var cube = box([0.25, 0.25, 0.25])
    cube.positions = cube.positions.map { $0 + [0, 0, 3] }
    return cube
  }

  func middle(_ mesh: PolyMesh, copy k: Int) -> SIMD3<Float> { mesh.positions[k * 8..<(k + 1) * 8].reduce(.zero, +) / 8 }

  func testInLine() throws {
    var cube = box()
    cube.groups["top"] = PolyPick(.face, (0..<6).map { $0 == 3 })
    cube.columns["face.part"] = PolyColumn(.face, .number, (0..<6).map(Float.init))
    let out = try arrayed(cube, ["step": .vector([3, 0, 0])])
    XCTAssertEqual([out.pointCount, out.faceCount], [24, 18])
    XCTAssertEqual(Set(out.pointIDs).count, 24)
    XCTAssertEqual(Set(out.faceIDs).count, 18)
    XCTAssertEqual(Array(out.pointIDs[0..<8]), cube.pointIDs)
    XCTAssertEqual(Array(out.faceIDs[0..<6]), cube.faceIDs)
    XCTAssertEqual(out.volume, 24, accuracy: 1e-4)
    XCTAssertEqual(out.bounds.max.x, 7)
    XCTAssertEqual(out.groups["top"]!.count, 3)
    XCTAssertEqual(out.columns["face.part"]!.values.filter { $0 == 5 }.count, 3)
    XCTAssertEqual(try arrayed(cube, ["count": .number(1)]), cube)
  }

  func testAFullCircleLeavesNoDouble() throws {
    var cube = away()
    cube.columns["face.way"] = PolyColumn(.face, .vector, (0..<6).flatMap { _ in [0, 0, 1] as [Float] })
    let out = try arrayed(cube, ["way": .text("round"), "count": .number(12)])
    XCTAssertEqual(out.pointCount, 96)
    XCTAssertEqual(out.volume, 12 * 0.125, accuracy: 1e-4)
    for a in 0..<12 { for b in a + 1..<12 { XCTAssertGreaterThan(simd_distance(middle(out, copy: a), middle(out, copy: b)), 1) } }
    let way = out.columns["face.way"]!.values
    for k in 0..<12 { XCTAssertLessThan(simd_distance(SIMD3(way[18 * k..<18 * k + 3]), middle(out, copy: k) / 3), 1e-5) }
  }

  func testAPartOfACircleEndsWhereItSays() throws {
    let out = try arrayed(away(), ["way": .text("round"), "count": .number(4), "angle": .number(90)])
    XCTAssertLessThan(simd_distance(middle(out, copy: 3), [3, 0, 0]), 1e-5)
    let around = try arrayed(away(), ["way": .text("round"), "count": .number(2), "angle": .number(180), "center": .vector([0, 0, 2])])
    XCTAssertLessThan(simd_distance(middle(around, copy: 1), [0, 0, 1]), 1e-5)
  }

  func testNeighboursThatTouchAreJoined() throws {
    let out = try arrayed(box(), ["step": .vector([2, 0, 0]), "weld": .number(0.001)])
    try assertSolid(out)
    XCTAssertEqual([out.pointCount, out.faceCount], [16, 14])
    XCTAssertEqual(out.volume, 24, accuracy: 1e-4)
  }

  func testTooManyIsRefusedBeforeTheWork() {
    let start = ContinuousClock.now
    XCTAssertEqual(fault { _ = try arrayed(sheet(100), ["count": .number(10_000)]) }, "This would make 102,010,000 points; the most is 4,000,000.")
    XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
  }
}
