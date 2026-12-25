@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

func done(_ kind: OperationKind, _ mesh: PolyMesh, _ settings: [String: WiredValue] = [:], only: PolyPick? = nil, id: String? = nil) throws -> PolyMesh {
  try kind.perform(input(kind, settings, mesh, picks: only.map { ["only": $0] } ?? [:], id: id))
}

extension PolyMesh {
  func faces(where isIn: (Int) -> Bool) -> PolyPick { PolyPick(.face, (0..<faceCount).map(isIn)) }
  /// Faces that look along an axis: 1 for +x, −1 for −x, 2 for +y and so on.
  func faces(facing way: Int) -> PolyPick {
    faces { f in
      let n = simd_normalize(areaVector(f))
      return n[abs(way) - 1] * (way > 0 ? 1 : -1) > 0.99
    }
  }
  func edges(where isIn: (SIMD3<Float>, SIMD3<Float>) -> Bool) -> PolyPick {
    PolyPick(.edge, PolyTopology(self).edges.map { isIn(positions[Int($0.x)], positions[Int($0.y)]) })
  }
  func points(where isIn: (SIMD3<Float>) -> Bool) -> PolyPick { PolyPick(.point, positions.map(isIn)) }
}

final class FaceTests: XCTestCase {
  private let half = SIMD3<Float>(repeating: 0.5)

  func testExtrudingAFaceOfACubeAddsItsBlock() throws {
    let cube = box(half), top = cube.faces(facing: 2)
    for (distance, rows) in [(0.3, 1), (1.5, 4), (-0.4, 2)] {
      let out = try done(.extrude, cube, ["distance": .number(distance), "segments": .number(Double(rows))], only: top)
      try assertSolid(out)
      XCTAssertEqual(out.volume, 1 + distance, accuracy: 1e-6)
      XCTAssertEqual(out.faceCount, 6 + 4 * rows)
      XCTAssertEqual(out.pointCount, 8 + 4 * rows)
      // The face itself keeps its identity: a pick finds it on top.
      let lid = try XCTUnwrap(out.faceIDs.firstIndex(of: cube.faceIDs[top.members.firstIndex(of: true)!]))
      XCTAssertEqual(out.center(lid).y, 0.5 + Float(distance), accuracy: 1e-6)
    }
    XCTAssertEqual(try done(.extrude, cube, ["distance": .number(0)], only: top), cube)
    XCTAssertEqual(try done(.extrude, cube, only: PolyPick(.face, Array(repeating: false, count: 6))), cube)
  }

  func testFacesTogetherKeepTheirThickness() throws {
    // Three sides of a cube round one corner: each plane moves by the whole distance.
    let cube = box(half), n = [1, 2, 3].map { cube.faces(facing: $0).members }
    let corner = cube.faces { f in n.contains { $0[f] } }
    let out = try done(.extrude, cube, ["distance": .number(0.5)], only: corner)
    try assertSolid(out)
    XCTAssertEqual(out.bounds.max, [1, 1, 1])
    XCTAssertEqual(out.faceCount, 6 + 6)
    // All of a closed shape: larger all round, with no sides.
    let all = try done(.extrude, cube, ["distance": .number(0.25)])
    try assertSolid(all)
    XCTAssertEqual(all.faceCount, 6)
    XCTAssertEqual(Set(all.pointIDs), Set(cube.pointIDs))
    XCTAssertEqual(all.volume, 1.5 * 1.5 * 1.5, accuracy: 1e-5)
  }

  func testEachByItself() throws {
    let cube = box(half, 2), top = cube.faces(facing: 2)
    let out = try done(.extrude, cube, ["distance": .number(0.2), "each": .flag(true), "segments": .number(2)], only: top)
    try out.check()
    XCTAssertEqual(out.faceCount, 24 + 4 * 4 * 2)
    XCTAssertEqual(out.volume, 1.2, accuracy: 1e-6)
    XCTAssertEqual(Set(out.pointIDs).count, out.pointCount)
    XCTAssertEqual(Set(out.faceIDs).count, out.faceCount)
    let together = try done(.extrude, cube, ["distance": .number(0.2)], only: top)
    try assertSolid(together)
    XCTAssertEqual(together.faceCount, 24 + 8)
  }

  func testAnOpenSheetGetsSides() throws {
    let out = try done(.extrude, sheet(2), ["distance": .number(1)])
    let topology = PolyTopology(out)
    XCTAssertEqual(out.faceCount, 4 + 8)
    XCTAssertEqual(topology.faces.count { $0 == 1 }, 8)
    XCTAssertEqual(topology.faces.max(), 2)
  }

  func testInset() throws {
    let cube = box(half), top = cube.faces(facing: 2)
    let out = try done(.inset, cube, ["distance": .number(0.2)], only: top)
    try assertSolid(out)
    XCTAssertEqual(out.volume, 1, accuracy: 1e-6)
    XCTAssertEqual(out.faceCount, 10)
    let lid = try XCTUnwrap(out.faceIDs.firstIndex(of: cube.faceIDs[top.members.firstIndex(of: true)!]))
    XCTAssertEqual(simd_length(out.areaVector(lid)) / 2, 0.36, accuracy: 1e-5)
    // Too far: it stops before it turns inside out.
    let most = try done(.inset, cube, ["distance": .number(5)], only: top)
    try assertSolid(most)
    XCTAssertTrue((0..<most.faceCount).allSatisfy { most.areaVector($0)[1] >= -1e-6 || most.center($0).y < 0.4 })
    // Four faces together have one rim, each by itself one of its own.
    let fine = box(half, 2), four = fine.faces(facing: 2)
    let together = try done(.inset, fine, ["distance": .number(0.1)], only: four)
    try assertSolid(together)
    XCTAssertEqual(together.faceCount, 24 + 8)
    XCTAssertEqual(try done(.inset, fine, ["distance": .number(0.1), "each": .flag(true)], only: four).faceCount, 24 + 16)
  }

  func testInsetOfARoundCapIsRound() throws {
    let cylinder = try PolyMesh.made(.cylinder), top = cylinder.faces(facing: 2)
    XCTAssertEqual(top.count, 1)
    let out = try done(.inset, cylinder, ["distance": .number(0.1)], only: top)
    try assertSolid(out)
    let apothem = 0.5 * cos(Float.pi / 32), inner = (apothem - 0.1) / cos(Float.pi / 32)
    let rim = out.positions.suffix(32).map { simd_length(SIMD2($0.x, $0.z)) }
    for radius in rim { XCTAssertEqual(radius, inner, accuracy: 1e-5) }
  }

  func testDeleteAndFillAgain() throws {
    let cube = box(half, 2), top = cube.faces(facing: 2)
    let open = try done(.delete, cube, only: top)
    XCTAssertEqual([open.faceCount, open.pointCount], [20, 25])
    XCTAssertFalse(PolyTopology(open).isClosed)
    let closed = try done(.fill, open)
    try assertSolid(closed)
    XCTAssertEqual(closed.faceCount, 21)
    XCTAssertEqual(closed.volume, 1, accuracy: 1e-6)
    XCTAssertEqual(try done(.fill, cube), cube)
    XCTAssertEqual(fault { _ = try done(.fill, cube, only: top) }, "There is no open edge here to fill.")
    XCTAssertEqual(fault { _ = try done(.delete, cube) }, "This would delete the whole shape.")
    // A point takes the faces around it along; only the hole that was picked is filled.
    let holes = try done(.delete, cube, only: cube.points { abs($0.x) == 0.5 && $0.y == 0 && $0.z == 0 })
    XCTAssertEqual(holes.faceCount, 16)
    let one = try done(.fill, holes, only: holes.edges { $0.x == 0.5 && $1.x == 0.5 })
    XCTAssertEqual(one.faceCount, 17)
    XCTAssertEqual(PolyTopology(one).faces.count { $0 == 1 }, 8)
  }

  func testDissolve() throws {
    let cube = box(half, 2), top = cube.faces(facing: 2)
    let whole = try done(.dissolve, cube, only: top)
    try assertSolid(whole)
    XCTAssertEqual(whole.faceCount, 21)
    XCTAssertEqual(whole.volume, 1, accuracy: 1e-6)
    // The point in the middle goes with the edges around it.
    let point = try done(.dissolve, cube, only: cube.points { $0 == [0, 0.5, 0] })
    try assertSolid(point)
    XCTAssertEqual(point.faceCount, 21)
    // A loop round the cube goes, and its points with it.
    let loop = try done(.dissolve, cube, only: cube.edges { $0.y == 0 && $1.y == 0 })
    try assertSolid(loop)
    XCTAssertEqual([loop.faceCount, loop.pointCount], [16, 18])
    let ring = sheet(3).faces { $0 != 4 }
    XCTAssertEqual(fault { _ = try done(.dissolve, sheet(3), only: ring) }, "One face cannot go around another. Pick these faces without a hole.")
  }

  func testWeldPickedPointsInTheirMiddle() throws {
    let cube = box(half), top = cube.points { $0.y > 0 }
    let out = try done(.weld, cube, ["way": .text("one")], only: top)
    try assertSolid(out)
    XCTAssertEqual([out.faceCount, out.pointCount], [5, 5])
    XCTAssertEqual(out.volume, 1.0 / 3, accuracy: 1e-6)
    XCTAssertEqual(fault { _ = try done(.weld, cube, ["way": .text("one")]) }, "Pick the points that become one.")
    // Two corners across one face: it would touch itself.
    let across = cube.points { $0 == [-0.5, 0.5, -0.5] || $0 == [0.5, 0.5, 0.5] }
    XCTAssertEqual(fault { _ = try done(.weld, cube, ["way": .text("one")], only: across) }, "These points cannot become one: a face would touch itself.")
  }

  func testValuesAndGroupsGoAlong() throws {
    var cube = box(half)
    cube.columns["heat"] = PolyColumn(.point, .number, cube.positions.map { $0.y })
    cube.columns["side"] = PolyColumn(.face, .number, (0..<6).map(Float.init))
    cube.columns[PolyMesh.hard] = PolyColumn(.edge, .number, Array(repeating: 1, count: 12))
    cube.groups["lid"] = cube.faces(facing: 2)
    let lid = cube.groups["lid"]!
    for (kind, settings) in [(OperationKind.extrude, ["segments": WiredValue.number(2)]), (.inset, [:]), (.dissolve, [:]), (.delete, [:])] {
      let out = try done(kind, cube, settings, only: lid)
      try out.check()
      XCTAssertEqual(Set(out.columns.keys), Set(cube.columns.keys), kind.rawValue)
      XCTAssertEqual(out, try done(kind, cube, settings, only: lid), "the same twice")
    }
    let tall = try done(.extrude, cube, only: lid), topology = PolyTopology(tall)
    XCTAssertEqual(tall.groups["lid"]?.count, 5, "sides are of the face they come from")
    // Where the block goes straight on nothing shows; all round its new top an edge does.
    let hard = try XCTUnwrap(tall.columns[PolyMesh.hard]).values
    for (e, ends) in topology.edges.enumerated() where tall.positions[Int(ends.x)].y > 0.55 && tall.positions[Int(ends.y)].y > 0.55 {
      XCTAssertEqual(hard[e], 1)
    }
  }

  /// Fifty thousand quads: fast enough for a slider.
  func testLargeMeshes() throws {
    let large = sheet(224), some = large.faces { $0 % 224 < 112 }
    for kind in [OperationKind.extrude, .inset] {
      let clock = ContinuousClock.now
      let out = try done(kind, large, ["distance": .number(0.001)], only: some)
      try out.check()
      print("\(kind) on 50,176 quads: \(ContinuousClock.now - clock)")
      XCTAssertGreaterThan(out.faceCount, large.faceCount)
    }
  }
}
