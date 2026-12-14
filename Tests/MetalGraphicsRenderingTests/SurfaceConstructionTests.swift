import MetalGraphicsRendering
import XCTest
import simd

final class SurfaceConstructionTests: XCTestCase {
  typealias P = SIMD3<Float>
  typealias UV = SIMD2<Float>
  private var floorPatch: SurfacePanel { SurfacePanel { [$0, $1, 0] } }
  private var wall: SurfacePanel { SurfacePanel { [$0, 0.5, $1 - 0.5] } }
  private let square: [UV] = [[0, 0], [1, 0], [1, 1], [0, 1]]

  func testNURBSQuarterCylinderUsesRationalWeights() throws {
    let arc: [P] = [[1, 0, 0], [1, 1, 0], [0, 1, 0]]
    let weights: [Float] = [1, sqrt(0.5), 1]
    let curve = try NURBSCurve(arc, degree: 2, knots: [2, 2, 2, 7, 7, 7], weights: weights)
    let cylinder = try NURBSSurface(
      [arc, arc.map { $0 + P(0, 0, 2) }], degreeU: 2, degreeV: 1,
      weights: [weights, weights.map { 2 * $0 }])
    for i in 0...40 {
      let t = Float(i) / 40
      XCTAssertEqual(length(curve.point(t)), 1, accuracy: 1e-6)
      let q = cylinder.panel.point(t, 0.5)
      XCTAssertEqual(q.z, 4.0 / 3, accuracy: 1e-6)
      XCTAssertLessThan(length(q - P(0, 0, q.z) - curve.point(t)), 1e-6)
    }
    let g = try cylinder.panel.validatedShell(16, 4, thickness: 0.02)
    XCTAssertTrue(try XCTUnwrap(g.surface).halfEdges().allSatisfy { $0.twin != nil })
  }

  func testNURBSNonuniformKnotsAndMalformedData() throws {
    let curve = try NURBSCurve(
      [[0, 0, 0], [1, 0, 0], [2, 0, 0]], degree: 1, knots: [0, 0, 0.25, 1, 1])
    XCTAssertEqual(curve.point(0.25), P(1, 0, 0))
    XCTAssertEqual(curve.point(0.625), P(1.5, 0, 0))
    XCTAssertEqual(curve.point(-1), P.zero)
    XCTAssertEqual(curve.point(2), P(2, 0, 0))
    XCTAssertThrowsError(try NURBSCurve([.zero, .one], degree: 1, weights: [1, 0]))
    XCTAssertThrowsError(try NURBSCurve([.zero, .one], degree: 1, knots: [0, 0, 0, 0]))
    XCTAssertThrowsError(try NURBSCurve([.zero, .one], degree: 2))
    XCTAssertThrowsError(try NURBSCurve([.zero, .one], degree: 1, knots: [0, 1, 0, 1]))
    XCTAssertThrowsError(try NURBSSurface([[.zero, .one], [.zero]], degreeU: 1, degreeV: 1))
    XCTAssertThrowsError(try NURBSSurface([], degreeU: 1, degreeV: 1))
  }

  func testG2MatchesJetsWithoutChangingTheRestOfThePanel() throws {
    let first = SurfacePanel { u, v -> P in
      let t = v - 1
      return [u, t, 2 * t * t + u * t]
    }
    let second = SurfacePanel { u, v in [u, v, -v * 0.2] }
    let match = try second.matchedG2(after: first, width: 0.3)
    for u: Float in [0, 0.5, 1] {
      XCTAssertEqual(match.point(u, 0), first.point(u, 1))
      XCTAssertEqual(match.point(u, 0.3), second.point(u, 0.3))
      let h: Float = 1 / 2048.0
      let a = match.point(u, 0)
      let b = match.point(u, h)
      let c = match.point(u, 2 * h)
      let slope = ((b - a) * 4 - (c - a)) / (2 * h)
      let bend = ((c - b) - (b - a)) / (h * h)
      XCTAssertLessThan(length(slope - P(0, 1, u)), 0.0001)
      XCTAssertLessThan(length(bend - P(0, 0, 4)), 0.02)
    }
    XCTAssertThrowsError(try second.matchedG2(after: first, width: 0.6))
  }

  func testAdaptiveJoinHasExactlyOneSharedEdgeChain() throws {
    let next = SurfacePanel { u, v in [u, 1 + v, u * u * v] }
    let geometry = try floorPatch.joinedMesh(
      to: next, columns: 1, rows: 1, tolerance: 0.01, maxDepth: 6)
    let s = try XCTUnwrap(geometry.surface)
    let row = s.points.indices.filter { s.points[$0].y == 1 }
    XCTAssertGreaterThan(row.count, 2)
    XCTAssertEqual(row.count, Set(row.map { s.points[$0] }).count)
    let edges = try s.halfEdges()
    let cuts = edges.filter { row.contains($0.origin) && row.contains(edges[$0.next].origin) }
    XCTAssertEqual(cuts.count, 2 * (row.count - 1))
    XCTAssertTrue(cuts.allSatisfy { $0.twin != nil })
    XCTAssertThrowsError(
      try floorPatch.joinedMesh(to: next, columns: 1, rows: 1, tolerance: 0.0001, maxDepth: 0))
    XCTAssertThrowsError(
      try floorPatch.joinedMesh(to: floorPatch, columns: 3, rows: 3, tolerance: 0.5))
  }

  func testConcaveTrimWithTwoHolesAndAVerticalStep() throws {
    let outer: [UV] = [[0, 0], [1, 0], [1, 0.75], [0.75, 0.75], [0.75, 1], [0, 1], [0, 0]]
    let h1: [UV] = [[0.25, 0.25], [0.5, 0.25], [0.5, 0.5], [0.25, 0.5]]
    let h2: [UV] = [[0.625, 0.25], [0.875, 0.25], [0.75, 0.5]]
    let g = try floorPatch.trimmedMesh(outer: outer.reversed(), holes: [h1, h2], refinement: 2)
    let s = try XCTUnwrap(g.surface)
    var area: Float = 0
    for face in s.primitives {
      let a = s.points[face[0]]
      let b = s.points[face[1]]
      let c = s.points[face[2]]
      let d = cross(b - a, c - a).z
      XCTAssertGreaterThan(d, 0)
      area += d / 2
    }
    XCTAssertEqual(area, 1 - 0.0625 - 0.0625 - 0.03125, accuracy: 1e-5)
    let mesh = try floorPatch.trimmedMesh(
      outer: outer, holes: [h2, h1.reversed()], refinement: 1, thickness: 0.02)
    let closed = try XCTUnwrap(mesh.surface)
    let edges = try closed.halfEdges()
    XCTAssertTrue(edges.allSatisfy { $0.twin != nil })
    // Euler characteristic of a connected closed surface of genus two.
    XCTAssertEqual(closed.points.count - edges.count / 2 + closed.primitives.count, -2)
    XCTAssertEqual(try SurfaceIndex(closed).crossings(), 0)
  }

  func testCircularBoreDoesNotLeaveSliversOnACurvedPanel() throws {
    let panel = SurfacePanel { u, v in [u, v, 0.25 * (u * u + v * v)] }
    let hole = (0..<64).map { i -> UV in
      let angle = 2 * Float.pi * Float(i) / 64
      return UV(0.5, 0.5) + UV(cos(angle), sin(angle)) * 0.22
    }
    let mesh = try panel.trimmedMesh(outer: square, holes: [hole], refinement: 1, thickness: 0.005)
    let s = try XCTUnwrap(mesh.surface)
    let vertices = Set(s.points)
    for uv in hole { XCTAssertTrue(vertices.contains(panel.point(uv.x, uv.y))) }
    XCTAssertTrue(try s.halfEdges().allSatisfy { $0.twin != nil })
  }

  func testRejectAmbiguousContoursAndBadOffsets() throws {
    let bad: [UV] = [[0, 0], [1, 1], [1, 0], [0, 1]]
    XCTAssertThrowsError(try floorPatch.trimmedMesh(outer: bad))
    XCTAssertThrowsError(try floorPatch.trimmedMesh(outer: square, holes: [square]))
    XCTAssertThrowsError(
      try floorPatch.trimmedMesh(outer: square, holes: [square.map { $0 + UV(2, 2) }]))
    let center = square.map { $0 * 0.5 + UV(0.25, 0.25) }
    XCTAssertThrowsError(try floorPatch.trimmedMesh(outer: square, holes: [center, center]))
    XCTAssertThrowsError(
      try floorPatch.trimmedMesh(outer: square, thickness: 0.01, minimumThickness: 0.02))
    XCTAssertThrowsError(
      try floorPatch.validatedShell(4, 4, thickness: 0.01, minimumThickness: 0.015))
    let folding = SurfacePanel { u, v in [cos(2 * Float.pi * u), sin(2 * Float.pi * u), v] }
    XCTAssertThrowsError(try folding.validatedShell(16, 2, wrapped: true, thickness: 1.1))
    let crossing = SurfacePanel { u, v in [sin(2 * Float.pi * u), v, sin(4 * Float.pi * u)] }
    XCTAssertThrowsError(try crossing.validatedShell(29, 2, wrapped: true, thickness: 0.001))
  }

  func testCrossingsAtDiscretizationEdgesAndVaryingRadii() throws {
    let curves = try floorPatch.intersectionCurves(with: wall, resolution: 10)
    XCTAssertEqual(curves.count, 1)
    let path = try XCTUnwrap(curves.first)
    XCTAssertEqual(path.count, 11)
    XCTAssertEqual(abs(path[0].position.x - path.last!.position.x), 1, accuracy: 1e-5)
    let fillet = try floorPatch.rollingFillet(to: wall, path: path) { 0.05 + 0.02 * $0 }
    for (i, u) in fillet.stations.enumerated() {
      let c = fillet.centers[i]
      XCTAssertEqual(c.y, 0.5 - fillet.radii[i], accuracy: 1e-5)
      XCTAssertEqual(c.z, fillet.radii[i], accuracy: 1e-5)
      let left = fillet.firstUV[i]
      let right = fillet.secondUV[i]
      XCTAssertLessThan(distance(fillet.panel.point(u, 0), floorPatch.point(left.x, left.y)), 1e-5)
      XCTAssertLessThan(distance(fillet.panel.point(u, 1), wall.point(right.x, right.y)), 1e-5)
      for v: Float in [0.1, 0.4, 0.6, 0.8] {
        let ray = fillet.panel.point(u, v) - c
        XCTAssertEqual(length(ray), fillet.radii[i], accuracy: 1e-5)
      }
    }
    let reversed = try floorPatch.rollingFillet(
      to: wall, path: path, reverseFirst: true, reverseSecond: true
    ) { _ in 0.1 }
    XCTAssertEqual(reversed.centers[0].z, -0.1, accuracy: 1e-5)
    XCTAssertEqual(reversed.centers[0].y, 0.6, accuracy: 1e-5)
    XCTAssertThrowsError(try floorPatch.rollingFillet(to: wall, path: path) { _ in -1 })
    XCTAssertThrowsError(try floorPatch.rollingFillet(to: wall, path: path) { _ in 2 })
  }

  func testRefinementLandsOnAnalyticCurvedIntersectionAndCloses() throws {
    let bowl = SurfacePanel { u, v -> P in
      let d = UV(u - 0.5, v - 0.5)
      return P(u, v, length_squared(d) - 0.09)
    }
    let cuts = try floorPatch.intersectionCurves(with: bowl, resolution: 16, tolerance: 1e-5)
    XCTAssertEqual(cuts.count, 1)
    let ring = try XCTUnwrap(cuts.first)
    XCTAssertGreaterThan(ring.count, 24)
    XCTAssertEqual(ring.first?.position, ring.last?.position)
    for hit in ring {
      let p = floorPatch.point(hit.first.x, hit.first.y)
      let q = bowl.point(hit.second.x, hit.second.y)
      XCTAssertLessThan(distance(p, q), 1e-5)
      XCTAssertEqual(length(hit.first - UV(0.5, 0.5)), 0.3, accuracy: 1e-5)
    }
    let fillet = try floorPatch.rollingFillet(to: bowl, path: ring) { _ in 0.01 }
    for v: Float in [0, 0.25, 0.5, 0.75, 1] {
      XCTAssertEqual(fillet.panel.point(0, v), fillet.panel.point(1, v))
    }
    XCTAssertThrowsError(try floorPatch.rollingFillet(to: bowl, path: ring) { 0.01 + $0 * 0.002 })
    let bore = try floorPatch.trimmedMesh(
      outer: square, holes: [ring.map(\.first)], thickness: 0.01)
    XCTAssertTrue(try XCTUnwrap(bore.surface).halfEdges().allSatisfy { $0.twin != nil })
    XCTAssertThrowsError(try floorPatch.intersectionCurves(with: floorPatch))
    let above = SurfacePanel { [$0, $1, 1] }
    XCTAssertTrue(try floorPatch.intersectionCurves(with: above).isEmpty)
  }
}
