@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class BevelTests: XCTestCase {
  private func edges(_ mesh: PolyMesh, _ which: (SIMD3<Float>, SIMD3<Float>) -> Bool) -> PolyPick {
    PolyPick(.edge, PolyTopology(mesh).edges.map { which(mesh.positions[Int($0.x)], mesh.positions[Int($0.y)]) })
  }
  private func bevel(_ mesh: PolyMesh, _ width: Double, _ segments: Int, profile: Double = 0.5, corners: String = "round", _ only: PolyPick? = nil,
                     note: @escaping (String) -> Void = { _ in }) throws -> PolyMesh {
    let node = GeometryNode(id: "bevel", kind: .bevel, settings: ["width": .number(width), "segments": .number(Double(segments)), "profile": .number(profile),
                                                                  "corners": .text(corners)])
    return try mesh.beveled(OperationInput(node, mesh, picks: only.map { ["only": $0] } ?? [:], note: note))
  }
  private let cube = box([0.5, 0.5, 0.5])
  private let upright: (SIMD3<Float>, SIMD3<Float>) -> Bool = { a, b in a.x > 0.4 && b.x > 0.4 && a.z > 0.4 && b.z > 0.4 }

  func testOneEdgeCutOff() throws {
    let out = try bevel(cube, 0.2, 1, edges(cube, upright))
    try assertSolid(out)
    XCTAssertEqual(out.volume, 1 - 0.02, accuracy: 1e-6)
    XCTAssertEqual(out.pointCount, 10)
    XCTAssertEqual(out.faceCount, 7)
  }

  func testOneEdgeRounded() throws {
    let out = try bevel(cube, 0.2, 32, edges(cube, upright))
    try assertSolid(out)
    XCTAssertEqual(out.volume / (1 - (1 - .pi / 4) * 0.04), 1, accuracy: 1e-3)
    XCTAssertEqual(try bevel(cube, 0.2, 32, profile: 1, edges(cube, upright)).volume, 1, accuracy: 1e-5, "out to where the edge was")
    XCTAssertEqual(try bevel(cube, 0.2, 32, profile: 0, edges(cube, upright)).volume, 0.98, accuracy: 1e-5)
  }

  func testAllEdgesOfACubeAreItsRoundedForm() throws {
    for n in [1, 2, 3, 4, 5, 8, 16, 17] {
      let out = try bevel(cube, 0.2, n)
      try assertSolid(out)
      guard n > 1 else { XCTAssertEqual(out.faceCount, 6 + 12 + 8); continue }
      // A cube of 0.6 with a ball of 0.2 rolled around it.
      for p in out.positions {
        let q = simd_max(abs(p) - 0.3, .zero)
        XCTAssertEqual(simd_length(q), 0.2, accuracy: 1e-5, "\(n) \(p)")
      }
    }
    let r = 0.2, a = 0.6, whole = a * a * a + 6 * a * a * r + 3 * .pi * r * r * a + 4.0 / 3 * .pi * r * r * r
    XCTAssertEqual(try bevel(cube, 0.2, 32).volume / whole, 1, accuracy: 1e-3)
  }

  func testSharpCorners() throws {
    for n in [2, 3, 4, 7] {
      let out = try bevel(cube, 0.2, n, corners: "sharp")
      try assertSolid(out)
      // Each edge is a cylinder of its own.
      for p in out.positions {
        let q = simd_max(abs(p) - 0.3, .zero), far = [q.x * q.x + q.y * q.y, q.y * q.y + q.z * q.z, q.z * q.z + q.x * q.x].max()!
        XCTAssertEqual(far.squareRoot(), 0.2, accuracy: 1e-5)
      }
    }
  }

  func testTwoEdgesThatMeet() throws {
    let two = edges(cube) { a, b in a.y > 0.4 && b.y > 0.4 && ((a.x > 0.4 && b.x > 0.4) || (a.z > 0.4 && b.z > 0.4)) }
    XCTAssertEqual(two.count, 2)
    for n in [1, 4, 5] { try assertSolid(bevel(cube, 0.1, n, two)) }
  }

  /// All the way around: the strips meet in one line at each corner.
  func testTheRimOfATop() throws {
    let rim = edges(cube) { a, b in a.y > 0.4 && b.y > 0.4 }
    let out = try bevel(cube, 0.1, 1, rim)
    try assertSolid(out)
    XCTAssertEqual(out.faceCount, 6 + 4)
    // The upper part is cut off slanting: a frustum.
    XCTAssertEqual(out.volume, 0.9 + 0.1 / 3 * (1 + 0.64 + 0.8), accuracy: 1e-5)
    try assertSolid(bevel(cube, 0.1, 6, rim))
  }

  func testAnEdgeInRowsStaysStraight() throws {
    let fine = box([0.5, 0.5, 0.5], 4)
    let out = try bevel(fine, 0.1, 1, edges(fine, upright))
    try assertSolid(out)
    XCTAssertEqual(out.volume, 1 - 0.005, accuracy: 1e-5)
    // Only a part of it: it ends in a wall, and the rest of the edge stays.
    let part = edges(fine) { a, b in self.upright(a, b) && a.y + b.y < 0 }
    XCTAssertEqual(part.count, 2)
    let short = try bevel(fine, 0.1, 1, part)
    try assertSolid(short)
    XCTAssertEqual(short.volume, 1 - 0.0025, accuracy: 1e-5)
  }

  func testTheEdgeOfAHole() throws {
    let pin = try OperationKind.cylinder.perform(input(.cylinder, ["radius": .number(0.2), "height": .number(3), "segments": .number(32)]))
    let cut = try cube.boolean(.subtract, with: pin)
    let out = try bevel(cut.mesh, 0.05, 4, cut.seam)
    try assertSolid(out, euler: 0)
    XCTAssertLessThan(out.volume, cut.mesh.volume)
    XCTAssertEqual(out.volume, cut.mesh.volume - 2 * (1 - .pi / 4) * 0.0025 * 2 * .pi * 0.21, accuracy: 2e-4)
  }

  func testItStopsBeforeEdgesCross() throws {
    var said: String?
    let out = try bevel(cube, 3, 2) { said = $0 }
    try assertSolid(out)
    XCTAssertEqual(said, "Stops at 0.5 m, before edges cross.")
    said = nil
    _ = try bevel(cube, 0.3, 2) { said = $0 }
    XCTAssertNil(said)
  }

  func testInwardEdges() throws {
    let step = try cube.boolean(.union, with: moved(cube, [0.5, 0.5, 0])).mesh
    try assertSolid(step)
    for n in [1, 3, 4] { try assertSolid(bevel(step, 0.05, n)) }
    let inner = edges(step) { a, b in abs(a.x) < 1e-5 && abs(b.x) < 1e-5 && abs(a.y - 0.5) < 1e-5 && abs(b.y - 0.5) < 1e-5 }
    XCTAssertEqual(inner.count, 1)
    XCTAssertEqual(try bevel(step, 0.1, 1, inner).volume, step.volume + 0.005, accuracy: 1e-5)
  }

  func testAnOpenSheetAndManyEdgesAtOnePoint() throws {
    let flat = sheet(3), some = PolyPick(.edge, PolyTopology(flat).edges.indices.map { $0 % 3 != 0 })
    for n in [1, 2, 3, 6] {
      let out = try bevel(flat, 0.05, n, some)
      try out.check()
      XCTAssertEqual(PolyTopology(out).twin.count { $0 < 0 }, PolyTopology(out).edges.indices.count { PolyTopology(out).faces[$0] == 1 })
      XCTAssertEqual((0..<out.faceCount).reduce(0) { $0 + simd_length(out.areaVector($1)) } / 2, 1, accuracy: 1e-4, "still the whole sheet")
    }
    let ball = try OperationKind.sphere.perform(input(.sphere, ["segments": .number(8), "rings": .number(4)]))
    for n in [1, 2, 3, 4] { try assertSolid(bevel(ball, 0.02, n, PolyPick(.edge, PolyTopology(ball).edges.map { _ in true }))) }
  }

  func testAnyPickIsClosed() throws {
    let shapes = [cube, box([0.5, 0.4, 0.3], 3), try cube.boolean(.subtract, with: moved(box([0.3, 0.3, 0.3], 2), [0.3, 0.4, 0.5])).mesh,
                  try OperationKind.cylinder.perform(input(.cylinder, ["segments": .number(7)]))]
    for (k, shape) in shapes.enumerated() {
      let count = PolyTopology(shape).edges.count, euler = PolyTopology(shape).euler(shape)
      for seed in 0..<60 {
        let pick = PolyPick(.edge, (0..<count).map { PolyID.number(seed * 1000 + $0) % 5 < UInt64(seed % 5 + 1) })
        for n in [1, 2, 3] {
          let out = try bevel(shape, 0.02, n, corners: seed % 2 == 0 ? "round" : "sharp", pick)
          try out.check()
          let topology = PolyTopology(out)
          XCTAssertTrue(topology.isClosed, "\(k) \(seed) \(n)")
          XCTAssertEqual(topology.euler(out), euler, "\(k) \(seed) \(n)")
          XCTAssertEqual(out.volume, shape.volume, accuracy: 0.03, "\(k) \(seed) \(n)")
        }
      }
    }
  }

  func testThePictureStaysWhereItWas() throws {
    var a = cube
    a.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, a.corners.flatMap { [a.positions[Int($0)].x, a.positions[Int($0)].y + 2 * a.positions[Int($0)].z] })
    let out = try bevel(a, 0.1, 1), uv = out.columns[PolyMesh.uv]!.values
    let old = Set(a.faceIDs)
    for f in 0..<out.faceCount where old.contains(out.faceIDs[f]) {
      for c in out.face(f) {
        let p = out.positions[Int(out.corners[c])]
        XCTAssertEqual(uv[2 * c], p.x, accuracy: 1e-5)
        XCTAssertEqual(uv[2 * c + 1], p.y + 2 * p.z, accuracy: 1e-5)
      }
    }
    XCTAssertEqual(Set(out.pointIDs), Set(try bevel(a, 0.15, 1).pointIDs), "who is who does not depend on the width")
  }

  func testSpeed() throws {
    let fine = box([0.5, 0.5, 0.5], 92)
    let time = try ContinuousClock().measure { _ = try bevel(fine, 0.002, 4) }
    print("triangles: bevel on", fine.faceCount, "quads:", time)
  }
}
