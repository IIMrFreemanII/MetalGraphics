import MetalGraphicsRendering
import XCTest
import simd

final class SurfaceLoftTests: XCTestCase {
  typealias P = SIMD3<Float>

  func testClosedProfilesAndMixedSpansPreserveTheOriginalCurves() throws {
    let cage: [P] = [[1, 0, 1], [1, 0, -1], [-1, 0, -1], [-1, 0, 1]]
    let lower = try SurfaceProfile.bSpline(cage)
    XCTAssertEqual(lower.point(0), [2.0 / 3, 0, 2.0 / 3])
    let middle = try SurfaceProfile.ellipse(center: [0, 1, 0], radii: [1, 2], segments: 12)
    XCTAssertEqual(middle.point(0).z, 2, accuracy: 1e-6)
    XCTAssertEqual(middle.point(0.25).x, 1, accuracy: 1e-6)
    let upper = try SurfaceProfile.bezier([
      [0, 2, 1], [1, 2, 1], [1, 2, 0],
      [1, 2, -1], [0.5, 2, -1], [-0.5, 2, -1],
      [-1, 2, -1], [-1, 2, 0], [-1, 2, 1],
    ])
    XCTAssertEqual(upper.point(0), upper.point(1))
    XCTAssertEqual(upper.point(-0.25), upper.point(0.75))
    let wide = try SurfaceProfile.ellipse(center: [0, 4, 0], radii: [2, 1], segments: 7)
    let profiles = [lower, middle, upper, wide]
    let loft = try SurfaceLoft(profiles: profiles)
    for i in 0...96 {
      let u = Float(i) / 96
      for (j, profile) in profiles.enumerated() {
        XCTAssertLessThan(distance(loft.point(u, Float(j)), profile.point(u)), 2e-6)
      }
    }
  }

  func testBuilderRailsWrapAndShareNonuniformKnots() throws {
    let knots: [Float] = [0, 0.25, 2, 3]
    let moves: [P] = [.zero, [0, 0, 0.2], [0, 0, -0.1], .zero]
    let loft = try SurfaceLoft(knots: knots) {
      for t in knots {
        try SurfaceProfile.ellipse(center: [0, t, 0], radii: [1, 2])
      }
      if !moves.isEmpty { SurfaceRail(u: 0, offsets: moves) }
      SurfaceRail(u: 0.5, offsets: Array(repeating: .zero, count: knots.count))
    }
    XCTAssertEqual(loft.point(0, 1).z, 2.2, accuracy: 1e-6)
    XCTAssertEqual(loft.point(1, 2).z, 1.9, accuracy: 1e-6)
    XCTAssertEqual(loft.point(0.5, 1).z, -2, accuracy: 1e-6)
    XCTAssertEqual(loft.point(0, 1.5), loft.point(0, knot: 1.125))
    for knot in knots.dropFirst().dropLast() {
      for u: Float in [0, 0.3, 0.75, 0.99] {
        let left = loft.jet(u, knot: knot.nextDown)
        let right = loft.jet(u, knot: knot.nextUp)
        XCTAssertLessThan(distance(left.first, right.first), 1e-5)
        XCTAssertLessThan(distance(left.second, right.second), 1e-5)
      }
    }
  }

  func testQuinticPatchReproducesPolynomialThroughSecondDerivatives() {
    // Six independent conditions, including nonzero endpoint curvature.
    let patch = SurfacePanel.blend(
      from: { u in SurfaceJet(position: [u, 0, 0], first: [0, 1, 0], second: [0, 0, 2]) },
      to: { u in SurfaceJet(position: [u, 1, 2], first: [0, 1, 7], second: [0, 0, 22]) })
    for i in 0...20 {
      let v = Float(i) / 20
      let z = v * v + pow(v, 5)
      XCTAssertLessThan(distance(patch.point(0.25, v), [0.25, v, z]), 1e-6)
    }
  }

  func testTrimmedRefinementAndToleranceBudget() throws {
    let plane = SurfacePanel { u, v in [u, v, 0] }
    let grid = try plane.sampling(2, 2, tolerance: 0.005)
    XCTAssertEqual(grid.u, [0, 0.5, 1])
    let curved = try plane.sampling(
      2, 2, tolerance: 0.005, maxDepth: 5,
      trim: { u, v in [u, v + u * u * u] })
    XCTAssertTrue(curved.reachedTolerance)
    XCTAssertEqual(curved.v, grid.v)
    XCTAssertGreaterThan(curved.u.count, grid.u.count)
    XCTAssertGreaterThan(curved.u[1], 1 - curved.u[curved.u.count - 2])
    let saddle = SurfacePanel { u, v in [u, v, u * v] }
    let limited = try saddle.sampling(1, 1, tolerance: 0.001, maxDepth: 1)
    XCTAssertFalse(limited.reachedTolerance)
    XCTAssertEqual(limited.u.count, 3)
    XCTAssertEqual(limited.v.count, 3)
    XCTAssertEqual(limited.measuredError, 0.0625, accuracy: 1e-6)
  }

  func testWrappedAdaptiveShellClosesAndAvoidsCrossings() throws {
    let loft = try SurfaceLoft {
      try SurfaceProfile.ellipse(center: [0, 0, 0], radii: [0.8, 1])
      try SurfaceProfile.ellipse(center: [0, 0.6, 0], radii: [1, 0.9])
      try SurfaceProfile.ellipse(center: [0, 1, 0], radii: [0.8, 0.9])
      SurfaceRail(u: 0.1, offsets: [.zero, [0.05, 0, 0], .zero])
    }
    let g = try loft.panel.adaptiveShell(
      12, 3, tolerance: 0.01, wrapped: true, thickness: 0.04,
      gap: 0.003, radius: { _, v in 0.004 + v * 0.003 })
    let s = try XCTUnwrap(g.surface)
    let edges = try s.halfEdges()
    XCTAssertTrue(edges.allSatisfy { $0.twin != nil })
    XCTAssertEqual(s.points.count - edges.count / 2 + s.primitives.count, 0)
    XCTAssertEqual(try SurfaceIndex(s).crossings(limit: 4), 0)
  }

  func testRejectsMalformedRailsProfilesAndExcessiveSampling() throws {
    let p = try SurfaceProfile.ellipse(center: .zero, radii: .one)
    XCTAssertThrowsError(try SurfaceProfile.bezier([.one, .zero, .one]))
    XCTAssertThrowsError(try SurfaceProfile.bSpline([.zero, .one, [0, .nan, 0]]))
    XCTAssertThrowsError(try SurfaceProfile.ellipse(center: .zero, radii: [0, 1]))
    XCTAssertThrowsError(try SurfaceLoft(profiles: [p]))
    XCTAssertThrowsError(try SurfaceLoft(profiles: [p, p], knots: [1, 1]))
    XCTAssertThrowsError(
      try SurfaceLoft(
        profiles: [p, p],
        rails: [
          SurfaceRail(u: 0, offsets: [.zero, .zero]), SurfaceRail(u: 1, offsets: [.one, .one]),
        ]))
    XCTAssertThrowsError(
      try SurfaceLoft(profiles: [p, p], rails: [SurfaceRail(u: 0.5, offsets: [.one])]))
    let panel = SurfacePanel { u, v in [u, v, 0] }
    XCTAssertThrowsError(try panel.sampling(4096, 4096, tolerance: 0.01))
    XCTAssertThrowsError(try panel.sampling(1, 1, tolerance: .nan))
    XCTAssertThrowsError(try panel.sampling(1, 1, tolerance: 0.5, trim: { _, _ in [.nan, 0] }))
  }

  func testCoonsBoundaryTrimsConformAndOffset() throws {
    let cylinder = SurfacePanel { a, y in [sin(a), y, cos(a)] }
    let skin = try cylinder.offset(0.2)
    let a: Float = 0.58
    XCTAssertLessThan(distance(skin.point(a, 0.5), [1.2 * sin(a), 0.5, 1.2 * cos(a)]), 1e-5)
    let recess = try cylinder.displaced { _, y in -0.1 * y }
    XCTAssertEqual(recess.point(0, 0.5).z, 0.95, accuracy: 1e-6)
    let patch = try cylinder.trimmed(
      bottom: { u in [u, 0.1 * u * (1 - u)] },
      top: { u in [u, 1 + 0.2 * u * (1 - u)] },
      left: { v in [-0.4 * v * (1 - v), v] },
      right: { v in [1 + 0.4 * v * (1 - v), v] })
    XCTAssertEqual(patch.point(0.5, 0).y, 0.025, accuracy: 1e-6)
    XCTAssertEqual(patch.point(0.5, 1).y, 1.05, accuracy: 1e-6)
    XCTAssertEqual(patch.point(0, 0.5), cylinder.point(-0.1, 0.5))
    XCTAssertEqual(patch.point(1, 0.5), cylinder.point(1.1, 0.5))
    XCTAssertEqual(patch.point(0.5, 0.5).y, 0.5375, accuracy: 1e-6)
    let shell = try patch.adaptiveShell(
      8, 8, tolerance: 0.006,
      thickness: 0.025, gap: 0.005, radius: { _, _ in 0.003 })
    XCTAssertTrue(try XCTUnwrap(shell.surface).halfEdges().allSatisfy { $0.twin != nil })
    XCTAssertThrowsError(
      try cylinder.trimmed(
        bottom: { [$0, 0] }, top: { [$0, 1] }, left: { [0, $0] }, right: { [2, $0] }))
    XCTAssertThrowsError(try cylinder.offset(0.1, step: [0, 0]))
    let collapsed = try SurfacePanel { _, _ in .zero }.offset(0.01)
    XCTAssertThrowsError(try collapsed.shell(4, 4, thickness: 0.01))
  }

  func testCurvatureCombsOnProfileAndRail() throws {
    let loft = try SurfaceLoft {
      try SurfaceProfile.ellipse(center: .zero, radii: [2, 2], segments: 32)
      try SurfaceProfile.ellipse(center: [0, 1, 0], radii: [2, 2], segments: 32)
      SurfaceRail(u: 0, offsets: [.zero, [0, 0, 0.1]])
    }
    let ring = loft.sectionJet(0, knot: 0)
    XCTAssertEqual(try XCTUnwrap(ring.curvatureVector).z, -0.5, accuracy: 0.002)
    XCTAssertLessThan(distance(ring.first, loft.sectionJet(1, knot: 0).first), 1e-6)
    XCTAssertEqual(loft.jet(0, knot: 0.5).curvatureVector, .zero)
    let h: Float = 0.001
    let l = loft.sectionJet(0.13 - h, knot: 1)
    let m = loft.sectionJet(0.13, knot: 1)
    let r = loft.sectionJet(0.13 + h, knot: 1)
    XCTAssertLessThan(distance((r.position - l.position) / (2 * h), m.first), 0.002)
    XCTAssertLessThan(distance((r.first - l.first) / (2 * h), m.second), 0.01)
    XCTAssertNil(SurfaceJet(position: .zero, first: .zero, second: .one).curvatureVector)
  }

  func testSharedAssemblySourceByteLimit() throws {
    let recipe = Assembly("Limit") {
      Joint("base")
      Part("pin", .box, on: "base")
    }
    let source = String(repeating: "ñ", count: AssemblyDefinition.maximumSourceBytes / 2)
    let original = try AssemblyDefinition(source: source, recipe: recipe)
    let data = try JSONEncoder().encode(original)
    XCTAssertEqual(try JSONDecoder().decode(AssemblyDefinition.self, from: data), original)
    XCTAssertThrowsError(try AssemblyDefinition(source: source + "!", recipe: recipe))
  }
}
