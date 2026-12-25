@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class LoopTests: XCTestCase {
  private let half = SIMD3<Float>(repeating: 0.5)

  private func edge(_ mesh: PolyMesh, _ isIn: (SIMD3<Float>, SIMD3<Float>) -> Bool) throws -> Int {
    try XCTUnwrap(mesh.edges(where: isIn).members.firstIndex(of: true))
  }

  func testLoopAndRing() throws {
    let cube = box(half, 4), topology = PolyTopology(cube)
    // Round the cube through the middle.
    let start = try edge(cube) { $0.y == 0 && $1.y == 0 }
    let loop = topology.loop(from: start, in: cube)
    XCTAssertEqual(loop.count, 16)
    XCTAssertEqual(loop[0], start)
    XCTAssertEqual(Set(loop).count, 16)
    let ring = try XCTUnwrap(topology.ring(from: start, in: cube))
    XCTAssertTrue(ring.isClosed)
    XCTAssertEqual([ring.rungs.count, ring.faces.count], [16, 16])
    // The border of a sheet, and a strip from side to side.
    let flat = sheet(3), sides = PolyTopology(flat)
    let border = try edge(flat) { $0.z == -0.5 && $1.z == -0.5 }
    XCTAssertEqual(sides.loop(from: border, in: flat).count, 12)
    let strip = try XCTUnwrap(sides.ring(from: border, in: flat))
    XCTAssertFalse(strip.isClosed)
    XCTAssertEqual([strip.rungs.count, strip.faces.count], [4, 3])
    for rung in strip.rungs { XCTAssertEqual(flat.positions[Int(rung.from)].x, flat.positions[Int(strip.rungs[0].from)].x, accuracy: 1e-6) }
    // From the middle of a strip it goes both ways.
    let inside = try edge(flat) { abs($0.z + 1.0 / 6) < 1e-4 && abs($1.z + 1.0 / 6) < 1e-4 }
    XCTAssertEqual(try XCTUnwrap(sides.ring(from: inside, in: flat)).rungs.count, 4)
    XCTAssertEqual(sides.loop(from: inside, in: flat).count, 3)
  }

  func testSlideWaysAreWhereSlideGoes() throws {
    let cube = box(half, 4), topology = PolyTopology(cube)
    let start = try edge(cube) { $0.y == 0 && $1.y == 0 }
    var pick = PolyPick(.edge, Array(repeating: false, count: topology.edges.count))
    for e in topology.loop(from: start, in: cube) { pick.members[e] = true }
    let ways = [true, false].map { cube.slideWays(pick, topology, forward: $0) }
    for way in ways {
      XCTAssertEqual(way.count, 16)
      for (_, v) in way { XCTAssertEqual(abs(v.y), 0.25, accuracy: 1e-6) }
      XCTAssertEqual(Set(way.values.map { $0.y > 0 }).count, 1, "all to one side")
    }
    XCTAssertNotEqual(ways[0].first!.value.y > 0, ways[1].first!.value.y > 0)
    for (amount, side) in [(0.5, 0), (-0.5, 1)] {
      let slid = try done(.slide, cube, ["amount": .number(amount)], only: pick)
      for p in cube.positions.indices {
        XCTAssertLessThan(simd_distance(slid.positions[p], cube.positions[p] + (ways[side][p] ?? .zero) / 2), 1e-6)
      }
    }
  }

  func testAGroupSaysWhatItPicks() throws {
    let cube = box(half), topology = PolyTopology(cube)
    let names = cube.names(of: PolyPick(.face, (0..<6).map { $0 == 2 }), topology)
    let group = GeometryNode(id: "g", kind: .group, settings: ["of": .text("faces"), "rule": .text("picked"), "picked": .words(names)])
    XCTAssertEqual(try cube.picked(by: group).members, (0..<6).map { $0 == 2 })
  }

  func testLoopCut() throws {
    let cube = box(half), upright = cube.edges { $0.y != $1.y && $0.x < 0 && $0.z < 0 && $1.x < 0 && $1.z < 0 }
    XCTAssertEqual(upright.count, 1)
    let one = try done(.loopCut, cube, only: upright)
    try assertSolid(one)
    XCTAssertEqual([one.faceCount, one.pointCount], [10, 12])
    XCTAssertEqual(one.volume, 1, accuracy: 1e-6)
    XCTAssertEqual(one.positions.suffix(4).map(\.y), [0, 0, 0, 0])
    let slid = try done(.loopCut, cube, ["slide": .number(0.25)], only: upright)
    XCTAssertEqual(Set(slid.positions.suffix(4).map { abs($0.y) }), [0.25])
    XCTAssertEqual(Set(slid.positions.suffix(4).map(\.y)).count, 1, "all at one height")
    XCTAssertEqual(slid.pointIDs, one.pointIDs)
    let three = try done(.loopCut, cube, ["cuts": .number(3)], only: upright)
    try assertSolid(three)
    XCTAssertEqual([three.faceCount, three.pointCount], [18, 20])
    XCTAssertEqual(Set(three.positions.suffix(12).map(\.y)), [-0.25, 0, 0.25])
    // Across every edge there is: each ring once.
    let all = try done(.loopCut, cube, only: PolyPick(.edge, Array(repeating: true, count: 12)))
    try assertSolid(all)
    XCTAssertEqual(all.volume, 1, accuracy: 1e-6)
    XCTAssertEqual(all.bounds.max, half)
  }

  func testACutThatEndsAtACap() throws {
    let cylinder = try PolyMesh.made(.cylinder)
    // The point of the rim that lies furthest along x.
    func isFirst(_ p: SIMD3<Float>) -> Bool { abs(p.z) < 1e-4 && p.x > 0 }
    let upright = cylinder.edges { $0.y != $1.y && isFirst($0) && isFirst($1) }
    XCTAssertEqual(upright.count, 1)
    let around = try done(.loopCut, cylinder, only: upright)
    try assertSolid(around)
    XCTAssertEqual(around.faceCount, 34 + 32)
    // Up the side, from cap to cap: both caps get one corner more.
    let rim = cylinder.edges { $0.y > 0 && $1.y > 0 && (isFirst($0) && $1.z > 1e-4 || isFirst($1) && $0.z > 1e-4) }
    XCTAssertEqual(rim.count, 1)
    let up = try done(.loopCut, cylinder, only: rim)
    try assertSolid(up)
    XCTAssertEqual(up.faceCount, 34 + 1)
    XCTAssertEqual((0..<up.faceCount).filter { up.face($0).count == 33 }.count, 2)
  }

  func testValuesOfACutLieBetween() throws {
    var flat = sheet(1)
    flat.columns["x"] = PolyColumn(.point, .number, flat.positions.map(\.x))
    flat.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, flat.corners.flatMap { [flat.positions[Int($0)].x, flat.positions[Int($0)].z] })
    let out = try done(.loopCut, flat, ["cuts": .number(3)], only: flat.edges { $0.z == $1.z && $0.z < 0 })
    try out.check()
    XCTAssertEqual(out.faceCount, 4)
    for (p, place) in out.positions.enumerated() { XCTAssertEqual(out.columns["x"]!.values[p], place.x, accuracy: 1e-6) }
    for (c, p) in out.corners.enumerated() {
      XCTAssertEqual(out.columns[PolyMesh.uv]!.values[2 * c], out.positions[Int(p)].x, accuracy: 1e-6)
      XCTAssertEqual(out.columns[PolyMesh.uv]!.values[2 * c + 1], out.positions[Int(p)].z, accuracy: 1e-6)
    }
    XCTAssertTrue((0..<4).allSatisfy { out.areaVector($0).y > 0 })
  }

  func testSlide() throws {
    let cube = box(half, 2), loop = cube.edges { $0.y == 0 && $1.y == 0 }
    let up = try done(.slide, cube, ["amount": .number(0.5)], only: loop), down = try done(.slide, cube, ["amount": .number(-0.5)], only: loop)
    let ys = [up, down].map { mesh in Set(cube.positions.indices.filter { cube.positions[$0].y == 0 }.map { mesh.positions[$0].y }) }
    XCTAssertEqual(ys.map(\.count), [1, 1], "all to one side")
    XCTAssertEqual(ys[0].first!, -ys[1].first!, accuracy: 1e-6)
    XCTAssertEqual(abs(ys[0].first!), 0.25, accuracy: 1e-6)
    try assertSolid(up)
    XCTAssertEqual(try done(.slide, cube, only: loop), cube)
  }

  func testBridgeBetweenTwoFaces() throws {
    // Two cubes that face each other become one bar.
    let left = box(half)
    let two = try done(.array, left, ["count": .number(2), "step": .vector([2, 0, 0])])
    let ends = two.faces { f in
      let c = two.center(f), n = simd_normalize(two.areaVector(f))
      return n.x > 0.9 && c.x < 1 || n.x < -0.9 && c.x > 1
    }
    XCTAssertEqual(ends.count, 2)
    for (rows, curve) in [(1, 1.0), (4, 0), (4, 1)] {
      let bar = try done(.bridge, two, ["segments": .number(Double(rows)), "curve": .number(curve)], only: ends)
      try assertSolid(bar)
      XCTAssertEqual(bar.volume, 3, accuracy: 1e-5)
      XCTAssertEqual(bar.faceCount, 10 + 4 * rows)
    }
    XCTAssertEqual(fault { _ = try done(.bridge, two, only: two.faces { $0 == 0 }) }, "Pick two separate faces, or two open rings of edges.")
  }

  func testAHandle() throws {
    // Two faces of one side, one above the other, tall and wide: the inner edges meet and the handle stays thick.
    for size in [SIMD3<Float>(0.5, 1.5, 0.5), [0.5, 1.5, 0.1]] {
      let post = try done(.loopCut, box(size), ["cuts": .number(4)], only: box(size).edges { $0.y != $1.y && $0.x > 0 && $0.z > 0 && $1.x > 0 })
      let side = post.faces { f in simd_normalize(post.areaVector(f)).x > 0.9 && (0.3..<1.2).contains(abs(post.center(f).y)) }
      XCTAssertEqual(side.count, 2)
      let out = try done(.bridge, post, ["segments": .number(12), "curve": .number(2)], only: side)
      try assertSolid(out, euler: 0)
      XCTAssertGreaterThan(out.bounds.max.x, 0.9)
      // As thick at its middle as where it begins.
      let new = out.positions.suffix(4 * 11), middle = Array(new)[20..<24]
      let xs = middle.map(\.x)
      XCTAssertEqual(xs.max()! - xs.min()!, 0.6, accuracy: 0.05)
      XCTAssertEqual(middle.map(\.y).max()!, 0, accuracy: 1e-4)
    }
  }

  func testBridgeBetweenOpenRings() throws {
    let tube = try PolyMesh.made(.cylinder, ["caps": .flag(false), "rings": .number(3)])
    // Without its middle row: two rings, joined again.
    let open = try done(.delete, tube, only: tube.faces { abs(tube.center($0).y) < 0.1 })
    let rings = open.edges { abs($0.y) < 0.2 && abs($1.y) < 0.2 }
    XCTAssertEqual(rings.count, 64)
    let out = try done(.bridge, open, only: rings)
    try out.check()
    XCTAssertEqual(out.faceCount, tube.faceCount)
    XCTAssertEqual(PolyTopology(out).faces.count { $0 == 1 }, 64)
    XCTAssertEqual(Set(out.pointIDs), Set(open.pointIDs))
    for f in 0..<out.faceCount { XCTAssertGreaterThan(simd_dot(out.areaVector(f) * [1, 0, 1], out.center(f) * [1, 0, 1]), 0, "faces out") }
    let uneven = try done(.array, box(half), ["count": .number(2), "step": .vector([2, 0, 0])])
    let cut = try done(.loopCut, uneven, only: uneven.edges { $0.x == 0.5 && $1.x == 0.5 && $0.y != $1.y && $0.z > 0 })
    let pick = cut.faces { f in
      let c = cut.center(f), n = simd_normalize(cut.areaVector(f))
      return n.x > 0.9 && c.x < 1 || n.x < -0.9 && c.x > 1
    }
    XCTAssertEqual(pick.count, 3)
    XCTAssertEqual(fault { _ = try done(.bridge, cut, only: pick) }, "Both ends need the same number of edges; these have 6 and 4.")
  }

  func testPicksFindTheirFacesAfterAChangeAbove() throws {
    var graph = GeometryGraph.list(from: .cube)
    let first = try graph.insert(.extrude), second = try graph.insert(.extrude)
    let cube = try PolyMesh.made(.cube), lid = PolyID.text(cube.faceIDs[cube.faces(facing: 2).members.firstIndex(of: true)!])
    for step in [first, second] {
      let group = try graph.add(.group)
      try graph.set(group, "rule", .text("picked"))
      try graph.set(group, "picked", .words([lid]))
      try graph.connect(WiredPort(group, "pick"), WiredPort(step, "only"))
    }
    for distance in [0.1, 0.7] {
      try graph.set(first, "distance", .number(distance))
      let result = try GeometryCook().cook(graph) { cube }
      XCTAssertEqual(result.steps[second]?.picks["only"], PickReport(found: 1, wanted: 1))
      XCTAssertEqual(result.mesh.volume, 1.1 + distance, accuracy: 1e-5)
    }
  }
}
