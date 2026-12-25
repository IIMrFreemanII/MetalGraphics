@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class DeformTests: XCTestCase {
  func done(_ kind: OperationKind, _ mesh: PolyMesh, _ settings: [String: WiredValue] = [:], only: PolyPick? = nil) throws -> PolyMesh {
    let out = try kind.perform(input(kind, settings, mesh, picks: only.map { ["only": $0] } ?? [:]))
    try out.check()
    XCTAssertEqual(out.pointIDs, mesh.pointIDs)
    XCTAssertEqual(out.faceIDs, mesh.faceIDs)
    return out
  }

  func bar() throws -> PolyMesh {
    try PolyMesh.cube(input(.cube, ["size": .vector([1, 10, 1]), "segments": .vector([2, 40, 2])]))
  }

  func testTwistThereAndBack() throws {
    let start = try bar()
    let turned = try done(.twist, start, ["angle": .number(170)])
    for (p, q) in zip(start.positions, turned.positions) { XCTAssertEqual(p.y.bitPattern, q.y.bitPattern) }
    try assertSolid(turned)
    let back = try done(.twist, turned, ["angle": .number(-170)])
    for (p, q) in zip(start.positions, back.positions) { XCTAssertLessThan(simd_distance(p, q), 1e-4) }
  }

  func testTwistIsRightHanded() throws {
    let out = try done(.twist, box(), ["angle": .number(90)])
    for (p, q) in zip(box().positions, out.positions) {
      let expected: SIMD3<Float> = p.y < 0 ? p : [p.z, p.y, -p.x]
      XCTAssertLessThan(simd_distance(q, expected), 1e-6)
    }
  }

  func testBendKeepsTheMiddle() throws {
    let start = try bar()
    let out = try done(.bend, start, ["angle": .number(90)])
    try assertSolid(out)
    XCTAssertEqual(out.volume, 10, accuracy: 0.1)
    let heights = Set(start.positions.map(\.y)).sorted()
    let middle = heights.map { y -> SIMD3<Float> in
      let ring = start.positions.indices.filter { start.positions[$0].y == y && (abs(start.positions[$0].x) == 0.5 || abs(start.positions[$0].z) == 0.5) }
      return ring.reduce(SIMD3<Float>.zero) { $0 + out.positions[$1] } / Float(ring.count)
    }
    XCTAssertEqual(zip(middle, middle.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }, 10, accuracy: 0.1)
    // It leans toward z, the first way across y.
    XCTAssertGreaterThan(middle.last!.z, 3)
    XCTAssertEqual(middle.last!.x, 0, accuracy: 1e-5)
    XCTAssertEqual(try done(.bend, start, ["angle": .number(0)]).positions, start.positions)
  }

  func testTaper() throws {
    let out = try done(.taper, box(), ["scale": .number(0.5)])
    for p in out.positions { XCTAssertEqual(abs(p.x), p.y > 0 ? 0.5 : 1) }
    let bulge = try done(.taper, box(.one, 2), ["scale": .number(1), "curve": .number(1)])
    XCTAssertEqual(bulge.bounds.max.x, 1.5)
    XCTAssertEqual(bulge.bounds.max.y, 1)
  }

  func testFlatAlongTheAxisStays() throws {
    for kind in [OperationKind.twist, .bend, .taper] { XCTAssertEqual(try done(kind, sheet(3)).positions, sheet(3).positions) }
  }

  func testLatticeWithEveryCornerMovedIsAMove() throws {
    let start = box(.one, 3)
    let out = try done(.lattice, start, ["corners": .numbers(Array(repeating: [1.0, 2, 3], count: 8).flatMap { $0 })])
    for (p, q) in zip(start.positions, out.positions) { XCTAssertLessThan(simd_distance(q, p + [1, 2, 3]), 1e-5) }
    // One corner, the fifth: low x, low y, high z.
    var one = Array(repeating: 0.0, count: 24)
    one[13] = 1
    let pulled = try done(.lattice, start, ["corners": .numbers(one)])
    for (p, q) in zip(start.positions, pulled.positions) {
      XCTAssertEqual(q.y - p.y, p == [-1, -1, 1] ? 1 : (1 - p.x) / 2 * (1 - p.y) / 2 * (p.z + 1) / 2, accuracy: 1e-6)
    }
    // A flat direction counts as 0: the corners on its far side do nothing.
    var far = Array(repeating: 0.0, count: 24)
    far[19] = 1
    XCTAssertEqual(try done(.lattice, sheet(2), ["corners": .numbers(far)]).positions, sheet(2).positions)
  }

  func testNoise() throws {
    let start = box(.one, 7)
    for along in ["normal", "all"] {
      func rough(_ seed: Double, _ height: Double = 0.2) throws -> PolyMesh {
        try done(.noise, start, ["seed": .number(seed), "height": .number(height), "along": .text(along)])
      }
      let out = try rough(3)
      XCTAssertEqual(out, try rough(3))
      XCTAssertNotEqual(out.positions, try rough(4).positions)
      XCTAssertNotEqual(out.positions, start.positions)
      for (p, q) in zip(start.positions, out.positions) {
        if along == "all" { XCTAssertLessThanOrEqual(simd_abs(q - p).max(), 0.2 + 1e-6) } else { XCTAssertLessThanOrEqual(simd_distance(p, q), 0.2 + 1e-6) }
      }
      XCTAssertEqual(try rough(3, 0).positions, start.positions)
    }
  }

  /// Its corners lie at whole numbers of the noise's lattice.
  func testNoiseMovesEveryCornerOfADefaultCube() throws {
    let cube = try PolyMesh.cube(input(.cube))
    for seed in 0..<20 {
      let out = try done(.noise, cube, ["seed": .number(Double(seed)), "along": .text("all")])
      XCTAssertTrue(zip(cube.positions, out.positions).allSatisfy { $0 != $1 }, "seed \(seed)")
    }
  }

  func testAPickMovesOnlyItsPoints() throws {
    let start = sheet(8, 8)
    let only = PolyPick(.point, start.positions.indices.map { $0 == 40 })
    for (kind, settings) in [(OperationKind.transform, ["move": WiredValue.vector([0, 1, 0])]), (.noise, ["height": .number(1), "size": .number(0.7)])] {
      let out = try done(kind, start, settings, only: only)
      XCTAssertEqual(start.positions.indices.filter { out.positions[$0] != start.positions[$0] }, [40], kind.rawValue)
    }
    let soft = try done(.transform, start, ["move": .vector([0, 1, 0]), "soft": .number(2.5)], only: only)
    XCTAssertEqual(soft.positions[40].y, 1)
    XCTAssertGreaterThan(soft.positions[41].y, soft.positions[42].y)
    XCTAssertGreaterThan(soft.positions[42].y, 0)
    XCTAssertEqual(soft.positions[43].y, 0)
  }

  /// The far end is that of the picked points, not of the whole.
  func testTheRangeIsThePicks() throws {
    let start = try bar()
    let lower = PolyPick(.point, start.positions.map { $0.y <= 0 })
    let out = try done(.twist, start, ["angle": .number(90)], only: lower)
    for (p, q) in zip(start.positions, out.positions) where p.y == 0 {
      XCTAssertLessThan(simd_distance(q, [p.z, 0, -p.x]), 1e-6)
    }
    XCTAssertEqual(try done(.twist, start, only: PolyPick(.point, start.positions.map { _ in false })).positions, start.positions)
  }

  func testTransformTurnsXThenYThenZ() throws {
    let point = PolyMesh(points: [[0, 1, 0], [1, 1, 0], [0, 1, 1]], faces: [[0, 1, 2]])
    for (turn, expected) in [(SIMD3<Double>(90, 0, 90), SIMD3<Float>(0, 0, 1)), ([90, 90, 0], [1, 0, 0])] {
      let out = try done(.transform, point, ["turn": .vector(turn)])
      XCTAssertLessThan(simd_distance(out.positions[0], expected), 1e-6)
    }
    let out = try done(.transform, point, ["scale": .vector([2, 2, 2]), "pivot": .vector([0, 1, 0]), "move": .vector([0, 0, 5])])
    XCTAssertEqual(out.positions[1], [2, 1, 5])
  }

  func testAMirroringScaleStaysOutward() throws {
    var cube = box()
    cube.positions = cube.positions.map { $0 + [3, 0, 0] }
    cube.columns["point.way"] = PolyColumn(.point, .vector, cube.positions.flatMap { _ in [1, 1, 0] as [Float] })
    cube.columns["point.colour"] = PolyColumn(.point, .colour, cube.positions.flatMap { _ in [1, 1, 0] as [Float] })
    let out = try done(.transform, cube, ["scale": .vector([-2, 1, 1]), "turn": .vector([0, 0, 90])])
    try assertSolid(out)
    XCTAssertEqual(out.volume, 16, accuracy: 1e-4)
    XCTAssertLessThan(simd_distance(SIMD3(out.columns["point.way"]!.values[0..<3]), [-1, -1, 0]), 1e-6)
    XCTAssertEqual(out.columns["point.colour"], cube.columns["point.colour"])
    XCTAssertEqual(fault { _ = try done(.transform, cube, ["scale": .vector([1, 0, 1])]) }, "Scale cannot be 0.")
  }
}
