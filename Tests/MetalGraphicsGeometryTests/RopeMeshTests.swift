import MetalGraphicsNodes
import XCTest
import simd

@testable import MetalGraphicsGeometry

/// A curve in even pieces, and a surface along it whose vertices know their link.
final class RopeMeshTests: XCTestCase {
  typealias V = SIMD3<Float>

  private func cook(_ graph: GeometryGraph, start: PolyMesh = PolyMesh(points: [], faces: [])) throws -> PolyMesh {
    try GeometryCook(mostBytes: 0).cook(graph, start: { start }).mesh
  }
  private func curve(_ more: (inout GeometryGraph) throws -> Void = { _ in }) throws -> PolyMesh {
    var graph = GeometryGraph.list(from: .curve)
    try more(&graph)
    return try cook(graph)
  }
  private func ring() throws -> PolyMesh {
    try curve {
      try $0.set($0.rows[0].id, "closed", .flag(true))
      try $0.set($0.rows[0].id, "points", .numbers([1, 0, 0, 0, 1, 0, -1, 0, 0, 0, -1, 0]))
    }
  }
  /// What a sweep and other steps make of a curve that is laid out for links.
  private func swept(_ curve: RopeCurve, _ settings: [String: WiredValue] = [:], _ more: (inout GeometryGraph) throws -> Void = { _ in }) throws -> PolyMesh {
    var graph = GeometryGraph.list()
    let sweep = try graph.insert(.sweep)
    for (name, value) in settings { try graph.set(sweep, name, value) }
    try more(&graph)
    return try cook(graph, start: curve.mesh)
  }

  func testEvenPieces() throws {
    let found = try RopeCurve(curve()), laid = found.laid(for: 10), p = laid.mesh.positions
    XCTAssertEqual(p.count, 41)
    XCTAssertEqual(laid.joints.count, 11)
    XCTAssertEqual(p.first, [-1, 0, 0])
    XCTAssertEqual(p.last, [1, 0.5, 0])
    let steps = (1..<p.count).map { distance(p[$0], p[$0 - 1]) }
    XCTAssertLessThan(steps.max()! / steps.min()!, 1.01)
    // It goes round between the points that the curve had: along straight pieces some places would have no turn, and those beside them all of it.
    let turns = (1..<p.count - 1).map { acos(min(1, dot(normalize(p[$0] - p[$0 - 1]), normalize(p[$0 + 1] - p[$0])))) }
    XCTAssertTrue((1..<turns.count - 1).allSatisfy { turns[$0] > 0.6 * min(turns[$0 - 1], turns[$0 + 1]) - 0.01 })
    XCTAssertEqual(found.length, steps.reduce(0, +), accuracy: 0.003)
  }

  /// Corners stay corners, a stretch counts, and values of the curve's points go along.
  func testCornersStretchAndValues() throws {
    var line = PolyMesh(positions: [[0, 0, 0], [1, 0, 0], [1, 1, 0]], corners: [], starts: [0])
    line.lines = [PolyLine([0, 1, 2])]
    line.columns["wide"] = PolyColumn(.point, .number, [0, 1, 3])
    line.groups["last"] = PolyPick(.point, [false, false, true])
    let made = try RopeCurve(line, stretch: [1, 3, 1]), laid = made.laid(for: 4)
    XCTAssertEqual(made.length, 4, accuracy: 1e-5)
    for (a, b) in zip(laid.joints, [[0, 0, 0], [1, 0, 0], [1, 1.0 / 3, 0], [1, 2.0 / 3, 0], [1, 1, 0]] as [V]) { XCTAssertLessThan(distance(a, b), 1e-5) }
    let wide = laid.mesh.columns["wide"]!.values
    for (k, value) in [(0, 0), (2, 0.5), (4, 1), (10, 2), (16, 3)] as [(Int, Float)] { XCTAssertEqual(wide[k], value, accuracy: 1e-5) }
    XCTAssertEqual(laid.mesh.groups["last"]!.members.firstIndex(of: true), 10)
  }

  func testWhatIsNoRope() throws {
    XCTAssertThrowsError(try RopeCurve(.made(.cube))) { XCTAssertEqual(($0 as? GeometryFault)?.message, "There is no curve here.") }
    var two = try curve()
    two.lines.append(PolyLine([0, 5, 9]))
    XCTAssertThrowsError(try RopeCurve(two)) { XCTAssertEqual(($0 as? GeometryFault)?.message, "There are 2 curves here, and a rope is one.") }
    XCTAssertThrowsError(try RopeCurve(curve(), stretch: [1, 0, 1]))
    let laid = try RopeCurve(curve()).laid(for: 4)
    XCTAssertThrowsError(try RopeMesh(.made(.cube), along: laid, links: 4))
  }

  /// Every vertex goes with the link that it is beside, and is as far along it.
  func testEachVertexKnowsItsLink() throws {
    let laid = try RopeCurve(curve()).laid(for: 10), swept = try swept(laid, ["radius": .number(0.02)]), rope = try RopeMesh(swept, along: laid, links: 10)
    XCTAssertEqual(rope.mesh, swept.drawn())
    XCTAssertEqual(rope.radius, 0.02, accuracy: 1e-4)
    let joints = laid.joints, line = laid.mesh.positions
    for (v, p) in rope.mesh.positions.enumerated() {
      let link = Int(rope.links[v]), part = rope.parts[v]
      XCTAssertTrue((0..<10).contains(link) && (0...1).contains(part))
      let ring = Int((Float(4 * link) + 4 * part).rounded())
      XCTAssertEqual(4 * part, (4 * part).rounded(), accuracy: 1e-4)
      XCTAssertLessThan(distance(p, line[ring]), 0.0204)
      if part == 0 { XCTAssertLessThan(distance(p, joints[link]), 0.0204) }
    }
    XCTAssertEqual(Set(rope.links).count, 10)
  }

  /// On a closed one the last link goes on to the first.
  func testAClosedOne() throws {
    let laid = try RopeCurve(ring()).laid(for: 12)
    XCTAssertEqual(laid.joints.count, 12)
    for more in [{ _ in }, { try $0.insert(.subdivide) }] as [(inout GeometryGraph) throws -> Void] {
      let swept = try swept(laid, ["radius": .number(0.02)], more), rope = try RopeMesh(swept, along: laid, links: 12), line = laid.mesh.positions
      let far = rope.mesh.positions.enumerated().map { v, p -> Float in
        let along = Float(4 * rope.links[v]) + 4 * rope.parts[v], i = Int(along), at = line[i % 48] + (line[(i + 1) % 48] - line[i % 48]) * (along - Float(i))
        return distance(p, at)
      }
      // Subdivide draws the tube in where it bends.
      XCTAssertLessThan(far.max()!, 0.027)
    }
  }

  /// One that comes apart is a closed body for each link, and together they look as the whole does.
  func testLinksThatComeApart() throws {
    for (isClosed, count) in [(false, 7), (true, 9)] {
      let laid = try RopeCurve(isClosed ? ring() : curve()).laid(for: count)
      let swept = try swept(laid, ["radius": .number(0.02), "sides": .number(8)]), whole = try RopeMesh(swept, along: laid, links: count), rope = try RopeMesh(swept, along: laid, links: count, comesApart: true)
      let mesh = rope.mesh
      XCTAssertEqual(mesh.positions.count, rope.links.count)
      XCTAssertEqual(mesh.positions.count, rope.parts.count)
      XCTAssertEqual(mesh.positions.count, mesh.normals.count)
      XCTAssertEqual(mesh.indices.count / 3, mesh.inner.isEmpty ? mesh.indices.count / 3 : mesh.inner.count)
      // Where links meet each of both has a lid of 8 triangles.
      let lids = 2 * (isClosed ? count : count - 1)
      XCTAssertEqual(mesh.indices.count / 3, whole.mesh.indices.count / 3 + 8 * lids)
      var volumes = [Double](repeating: 0, count: count), edges = [[SIMD2<Int32>: Int]](repeating: [:], count: count)
      let welded = PolyMesh.joined(mesh.positions, corners: mesh.indices.map(Int32.init), starts: (0...mesh.indices.count / 3).map { Int32(3 * $0) }).mesh.corners
      for t in 0..<mesh.indices.count / 3 {
        let v = (0..<3).map { Int(mesh.indices[3 * t + $0]) }, link = Int(rope.links[v[0]]), p = v.map { SIMD3<Double>(mesh.positions[$0]) }
        XCTAssertTrue(v.allSatisfy { Int(rope.links[$0]) == link })
        volumes[link] += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
        for k in 0..<3 {
          let a = welded[3 * t + k], b = welded[3 * t + (k + 1) % 3]
          edges[link][[a, b], default: 0] += 1
          edges[link][[b, a], default: 0] -= 1
        }
        let normal = simd_cross(p[1] - p[0], p[2] - p[0])
        for x in v { XCTAssertGreaterThan(simd_dot(normal, SIMD3<Double>(mesh.normals[x])), 0) }
      }
      XCTAssertTrue(edges.allSatisfy { $0.values.allSatisfy { $0 == 0 } }, "Every link is closed.")
      XCTAssertEqual(volumes.reduce(0, +), Double(swept.volume), accuracy: 1e-6)
      XCTAssertGreaterThan(volumes.min()!, 0.5 * volumes.max()!)
    }
  }
}
