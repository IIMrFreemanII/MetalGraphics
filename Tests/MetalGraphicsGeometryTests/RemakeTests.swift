@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class RemakeTests: XCTestCase {
  private func ball(_ n: Int, bumps: Float = 0) -> PolyMesh {
    var mesh = box(.one, n)
    for i in mesh.positions.indices {
      let p = normalize(mesh.positions[i])
      mesh.positions[i] = p * (1 + bumps * sin(p.x * 9) * cos(p.y * 7) * sin(p.z * 8 + 1))
    }
    return mesh
  }
  /// How far the points of one are from the other at most, either way.
  private func apart(_ a: PolyMesh, _ b: PolyMesh) -> Double {
    func most(_ a: PolyMesh, _ b: PolyMesh) -> Double {
      let surface = Distance(b)
      return a.positions.reduce(0) { max($0, surface(SIMD3<Double>($1), within: 100)) }
    }
    return max(most(a, b), most(b, a))
  }

  func testATenthOfABigMesh() throws {
    let mesh = ball(120, bumps: 0.1)
    XCTAssertEqual(mesh.faceCount, 86_400)
    let clock = ContinuousClock.now, out = try mesh.reduced(input(.reduce, ["share": .number(0.1)], mesh))
    print("reduced in \(ContinuousClock.now - clock), \(out.faceCount) triangles, \(apart(mesh, out)) away")
    try assertSolid(out)
    XCTAssertEqual(Double(out.faceCount), 17_280, accuracy: 20)
    XCTAssertLessThan(apart(mesh, out), 0.005 * 2.2)
    XCTAssertEqual(out, try mesh.reduced(input(.reduce, ["share": .number(0.1)], mesh)))
  }

  func testAFlatSidedShapeStaysItself() throws {
    let mesh = box(.one, 12), out = try mesh.reduced(input(.reduce, ["share": .number(0.001)], mesh))
    try assertSolid(out)
    XCTAssertEqual(out.faceCount, 12, "two triangles a side")
    XCTAssertEqual(out.volume, 8, accuracy: 1e-5)
    XCTAssertEqual(try mesh.reduced(input(.reduce, ["share": .number(1)], mesh)), mesh)
    let sheet = sheet(16), flat = try sheet.reduced(input(.reduce, ["share": .number(0.001)], sheet))
    XCTAssertEqual(flat.bounds.max, sheet.bounds.max)
    XCTAssertLessThanOrEqual(flat.faceCount, 4)
  }

  func testPicturesStayWhereTheyAre() throws {
    // Two halves with UV of their own: the line between them stays, and every corner keeps what was there.
    var mesh = ball(24)
    let topology = PolyTopology(mesh)
    mesh.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, mesh.corners.indices.flatMap { c -> [Float] in
      let p = mesh.positions[Int(mesh.corners[c])], isUp = mesh.center(Int(topology.faceOf[c])).y > 0
      return [p.x + (isUp ? 0 : 5), p.z]
    })
    mesh.groups["up"] = PolyPick(.face, (0..<mesh.faceCount).map { mesh.center($0).y > 0 })
    let out = try mesh.reduced(input(.reduce, ["share": .number(0.2)], mesh))
    try assertSolid(out)
    let t = PolyTopology(out), uv = out.columns[PolyMesh.uv]!.values
    for c in out.corners.indices {
      let p = out.positions[Int(out.corners[c])], isUp = out.groups["up"]!.members[Int(t.faceOf[c])]
      XCTAssertEqual(uv[2 * c], p.x + (isUp ? 0 : 5), accuracy: 1e-6)
      XCTAssertEqual(uv[2 * c + 1], p.z, accuracy: 1e-6)
      XCTAssertEqual(isUp, out.center(Int(t.faceOf[c])).y > 0)
    }
  }

  func testOnlyAPartAndAMask() throws {
    let mesh = ball(16), up = PolyPick(.face, (0..<mesh.faceCount).map { mesh.center($0).y > 0 })
    let part = try mesh.reduced(input(.reduce, ["share": .number(0.2)], mesh, picks: ["only": up]))
    try assertSolid(part)
    let ids = Set(part.faceIDs)
    XCTAssertTrue((0..<mesh.faceCount).allSatisfy { up.members[$0] || ids.contains(mesh.faceIDs[$0]) }, "the other half is as it was")
    XCTAssertLessThan(part.faceCount, mesh.faceCount * 3 / 4)
    let node = GeometryNode(id: "r", kind: .reduce, settings: ["share": .number(0.3)])
    let masked = try mesh.reduced(OperationInput(node, mesh, masks: ["mask": PolyColumn(.point, .number, mesh.positions.map { $0.y > 0 ? 1 : 0 })]))
    try assertSolid(masked)
    let points = Set(masked.pointIDs)
    XCTAssertTrue(mesh.positions.indices.allSatisfy { mesh.positions[$0].y > 0 || points.contains(mesh.pointIDs[$0]) })
  }

  func testRemeshingKeepsEdges() throws {
    let mesh = box([1, 0.6, 0.8]), sharp = try mesh.remeshed(input(.remesh, ["cell": .number(0.07)], mesh))
    try assertSolid(sharp)
    XCTAssertEqual(sharp.volume, mesh.volume, accuracy: 0.002)
    XCTAssertLessThan(apart(mesh, sharp), 0.01, "its edges and corners are still there")
    let round = try mesh.remeshed(input(.remesh, ["cell": .number(0.07), "sharp": .flag(false)], mesh))
    try assertSolid(round)
    XCTAssertLessThan(round.volume, sharp.volume)
    let bumpy = ball(40, bumps: 0.1), out = try bumpy.remeshed(input(.remesh, ["cell": .number(0.05)], bumpy))
    try assertSolid(out)
    XCTAssertLessThan(apart(bumpy, out), 0.01)
    XCTAssertEqual(out, try bumpy.remeshed(input(.remesh, ["cell": .number(0.05)], bumpy)))
    XCTAssertNotNil(fault { _ = try sheet(2).remeshed(input(.remesh, [:], sheet(2))) })
  }

  func testRemeshingTakesValuesAlong() throws {
    var mesh = ball(20)
    mesh.columns["point.x"] = PolyColumn(.point, .number, mesh.positions.map(\.x))
    mesh.groups["up"] = PolyPick(.face, (0..<mesh.faceCount).map { mesh.center($0).y > 0 })
    let out = try mesh.remeshed(input(.remesh, ["cell": .number(0.1)], mesh))
    try out.check()
    for (p, x) in zip(out.positions, out.columns["point.x"]!.values) { XCTAssertEqual(p.x, x, accuracy: 1e-4) }
    for f in 0..<out.faceCount where abs(out.center(f).y) > 0.02 { XCTAssertEqual(out.groups["up"]!.members[f], out.center(f).y > 0) }
  }

  func testAShell() throws {
    let sheet = sheet(4), plate = try sheet.shelled(input(.shell, ["thickness": .number(0.1)], sheet))
    try assertSolid(plate)
    XCTAssertEqual(plate.volume, 0.1, accuracy: 1e-6)
    XCTAssertEqual(plate.bounds.max.y, 0, accuracy: 1e-6)
    XCTAssertEqual(plate.faceCount, 32 + 16)
    let up = try sheet.shelled(input(.shell, ["thickness": .number(0.1), "side": .text("both")], sheet))
    XCTAssertEqual(up.bounds.max.y, 0.05, accuracy: 1e-6)
    // A closed shape gets hollow, with walls as thick as asked everywhere.
    let cube = box(), hollow = try cube.shelled(input(.shell, ["thickness": .number(0.25)], cube))
    XCTAssertEqual(hollow.volume, 8 - 1.5 * 1.5 * 1.5, accuracy: 1e-5)
    XCTAssertTrue(PolyTopology(hollow).isClosed)
    var note = ""
    _ = try cube.shelled(OperationInput(GeometryNode(id: "s", kind: .shell, settings: ["thickness": .number(1.5)]), cube, note: { note = $0 }))
    XCTAssertEqual(note, "The wall is thicker than the shape has room for in places, and goes through itself there.")
  }

  func testQuads() throws {
    let mesh = ball(16), out = try mesh.inQuads(input(.quads, ["edge": .number(0.2)], mesh))
    try assertSolid(out)
    XCTAssertTrue((0..<out.faceCount).allSatisfy { out.face($0).count == 4 })
    XCTAssertEqual(Double(out.faceCount), 4 * .pi / 0.04, accuracy: 60)
    let cube = box(.one, 6), laid = try cube.inQuads(input(.quads, ["edge": .number(0.25)], cube))
    try assertSolid(laid)
    XCTAssertEqual(laid.volume, 8, accuracy: 0.01, "the rows run along its edges")
    XCTAssertEqual(fault { _ = try cube.inQuads(input(.quads, ["edge": .number(100)], cube)) }, "The edge does not suit a shape of this size. Take one between 0.0035 m and 0.98 m.")
  }
}
