import MetalGraphicsRendering
import XCTest
import simd

final class TrimmedShellTests: XCTestCase {
  typealias P = SIMD3<Float>
  typealias UV = SIMD2<Float>

  /// A torso-like tube, open at the back: u runs around it, v up, in metres.
  private let barrel = SurfacePanel { u, v in
    let a = u * .pi
    let r = 0.15 + 0.04 * sin(v * 2.6)
    return [r * sin(a), v * 0.5, 0.75 * r * cos(a)]
  }
  /// A dome without a pole.
  private let cap = SurfacePanel { u, v in
    let r = max(length(UV(u, v)), 1e-5)
    let a = r * 1.25
    return [0.08 * sin(a) * u / r, 0.08 * sin(a) * v / r, 0.07 * cos(a)]
  }
  private func circle(_ center: UV, _ radius: UV, _ count: Int = 48) -> [UV] {
    (0..<count).map {
      let a = Float($0) / Float(count) * 2 * .pi
      return center + radius * UV(cos(a), sin(a))
    }
  }

  private func volume(_ s: PolygonSurface) -> Float {
    let p = s.points.map { SIMD3<Double>($0 - s.points[0]) }
    return Float(s.primitives.reduce(0) { $0 + dot(p[$1[0]], cross(p[$1[1]], p[$1[2]])) / 6 })
  }
  private func assertClosed(_ g: Geometry, holes: Int = 0, file: StaticString = #filePath, line: UInt = #line) throws -> PolygonSurface {
    let s = try XCTUnwrap(g.surface, file: file, line: line)
    let edges = try s.halfEdges()
    XCTAssertTrue(edges.allSatisfy { $0.twin != nil }, "open edges", file: file, line: line)
    XCTAssertEqual(Set(s.primitives.joined()).count, s.points.count, "loose points", file: file, line: line)
    let euler = s.points.count - edges.count / 2 + s.primitives.count
    XCTAssertEqual(euler, 2 - 2 * holes, "openings", file: file, line: line)
    XCTAssertGreaterThan(volume(s), 0, "inside out", file: file, line: line)
    return s
  }

  func testChestWithArmOpeningsANeckNotchAndANarrowFront() throws {
    // The outline dips at the neck and narrows towards the waist, as the Android's chest does.
    let outline: [UV] = [
      [-0.9, 0.35], [-0.35, 0.3], [-0.12, 0.06], [0.12, 0.06], [0.35, 0.3], [0.9, 0.35],
      [0.9, 0.95], [0.25, 0.95], [0, 0.82], [-0.25, 0.95], [-0.9, 0.95],
    ]
    let arms = [circle([0.5, 0.64], [0.11, 0.12]), circle([-0.5, 0.64], [0.11, 0.12])]
    let g = try barrel.trimmedShell(
      outer: outline, holes: arms, thickness: 0.0065, radius: 0.003, gap: 0.0012, spacing: 0.005,
      rounding: 0.012)
    let s = try assertClosed(g, holes: 2)
    // Away from the edges, no point of the inner skin is nearer than the wall is thick, and one is
    // right behind each point of the outer skin.
    func depth(_ p: P) -> Float {
      let r = 0.15 + 0.04 * sin(p.y * 5.2)
      return length(SIMD2(p.x, p.z / 0.75)) / r
    }
    let front = s.points.filter { abs($0.x) < 0.08 && (0.17...0.33).contains($0.y) && $0.z > 0 }
    let skin = front.filter { abs(depth($0) - 1) < 1e-4 }.filter { abs($0.x) < 0.06 && (0.19...0.31).contains($0.y) }
    let inner = front.filter { depth($0) < 0.98 }
    XCTAssertGreaterThan(skin.count, 300)
    for p in skin {
      let wall = inner.reduce(Float.infinity) { min($0, distance($1, p)) }
      XCTAssertEqual(wall, 0.0065, accuracy: 0.0001)
    }
  }

  func testEdgesAreRoundAndTheSeamIsAsWideAsTheGap() throws {
    let flat = SurfacePanel { [$0, $1, 0] }
    let left = try assertClosed(
      flat.trimmedShell(
        outer: [[0, 0], [0.1, 0], [0.1, 0.1], [0, 0.1]], thickness: 0.006, radius: 0.003,
        gap: 0.002, spacing: 0.004))
    let right = try assertClosed(
      flat.trimmedShell(
        outer: [[0.1, 0], [0.2, 0], [0.2, 0.1], [0.1, 0.1]], thickness: 0.006, radius: 0.003,
        gap: 0.002, spacing: 0.004))
    let middle = { (p: P) in abs(p.y - 0.05) < 0.02 }
    let a = try XCTUnwrap(left.points.filter(middle).map(\.x).max())
    let b = try XCTUnwrap(right.points.filter(middle).map(\.x).min())
    XCTAssertEqual(b - a, 0.002, accuracy: 1e-5)
    // Every point of the edge is a radius from the line the edge rolls around.
    for p in right.points where middle(p) && p.x < 0.1039 {
      XCTAssertEqual(length(SIMD2(p.x - 0.104, p.z + 0.003)), 0.003, accuracy: 2e-5)
    }
  }

  func testASeamStaysFineBesideAThickRim() throws {
    let flat = SurfacePanel { [$0, $1, 0] }
    let s = try assertClosed(
      flat.trimmedShell(
        outer: [[0, 0], [0.1, 0], [0.1, 0.1], [0, 0.1]], thickness: 0.0065, radius: 0.003,
        gap: 0.001, spacing: 0.005, edge: { $0.x < 0.001 ? 0.0005 : 0.003 }))
    // On the outer skin the seam's edge starts half a gap and its own radius from the outline.
    let skin = s.points.filter { abs($0.z) < 1e-6 && abs($0.y - 0.05) < 0.02 }.map(\.x)
    XCTAssertEqual(try XCTUnwrap(skin.min()), 0.001, accuracy: 2e-5)
    XCTAssertEqual(try XCTUnwrap(skin.max()), 0.1 - 0.0035, accuracy: 2e-5)
    // Its corner is as fine as the seam, not as the rim.
    let corner = s.points.reduce(Float.infinity) { min($0, length(SIMD2($1.x, $1.y))) }
    XCTAssertLessThan(corner, 0.002)
  }

  func testAHairlineSeamBesideAWideGap() throws {
    let flat = SurfacePanel { [$0, $1, 0] }
    func plate(_ x: Float, flipped: Bool = false) throws -> PolygonSurface {
      try assertClosed(
        flat.trimmedShell(
          outer: [[x, 0], [x + 0.1, 0], [x + 0.1, 0.1], [x, 0.1]], thickness: 0.0065, radius: 0.0005,
          gap: 0.004, spacing: 0.005, flipped: flipped, edge: { _ in 0.0005 },
          seam: { abs($0.x - 0.1) < 0.001 ? 0.0004 : 0.004 }))
    }
    for flipped in [false, true] {
      let x = try [plate(0, flipped: flipped), plate(0.1, flipped: flipped)].map { s in
        s.points.filter { abs($0.y - 0.05) < 0.02 }.map(\.x)
      }
      XCTAssertEqual(try XCTUnwrap(x[1].min()) - XCTUnwrap(x[0].max()), 0.0004, accuracy: 1e-5)
      XCTAssertEqual(try XCTUnwrap(x[0].min()), 0.002, accuracy: 1e-5)
    }
  }

  func testAFineLineEndsOnThePlate() throws {
    // A bent slit 0.45 mm wide with round ends.
    func side(_ s: Float) -> [UV] {
      (0...40).map { i in
        let a = Float(i) / 40 * 2.4
        return UV(0.05, 0.05) + UV(cos(a), sin(a)) * (0.025 + s * 0.000225)
      }
    }
    func end(_ at: Float, _ from: Float) -> [UV] {
      [1, 2, 3].map { k in
        let a = from + Float(k) * .pi / 4
        return UV(0.05, 0.05) + UV(cos(at), sin(at)) * 0.025 + UV(cos(a), sin(a)) * 0.000225
      }
    }
    let line = side(1) + end(2.4, 2.4) + side(-1).reversed() + end(0, .pi)
    let s = try assertClosed(
      SurfacePanel { [$0, $1, 0] }.trimmedShell(
        outer: [[0, 0], [0.1, 0], [0.1, 0.1], [0, 0.1]], holes: [line], thickness: 0.0065, radius: 0.003,
        spacing: 0.0065, edge: { length($0 - UV(0.05, 0.05)) < 0.03 ? 0.00033 : 0.003 }), holes: 1)
    // Through the wall it is as wide as given, all along.
    for i in 1...9 {
      let a = Float(i) * 0.24
      let near = s.points.filter { p in
        let d = SIMD2(p.x, p.y) - UV(0.05, 0.05)
        return abs(atan2(d.y, d.x) - a) < 0.1 && p.z < -0.0003 && p.z > -0.0062 && length(d) < 0.03
      }.map { length(SIMD2($0.x, $0.y) - UV(0.05, 0.05)) }
      XCTAssertEqual(near.filter { $0 < 0.025 }.max() ?? 0, 0.025 - 0.000225, accuracy: 5e-5, "\(a)")
      XCTAssertEqual(near.filter { $0 > 0.025 }.min() ?? 0, 0.025 + 0.000225, accuracy: 5e-5, "\(a)")
    }
  }

  func testACornerTighterThanTheEdgeIsRefusedWithItsPlace() throws {
    let square: [UV] = [[-0.8, -0.8], [0.8, -0.8], [0.8, 0.8], [-0.8, 0.8]]
    XCTAssertThrowsError(
      try cap.trimmedShell(
        outer: square, thickness: 0.006, radius: 0.003, spacing: 0.001, rounding: 0)
    ) { error in
      guard case SurfaceConstructionError.tight(let at) = error else {
        return XCTFail("\(error)")
      }
      let corner = cap.point(0.8, 0.8)
      XCTAssertLessThan(distance(simd_abs(at), corner), 0.006)
    }
    // Rounded enough, the same outline works.
    _ = try assertClosed(
      cap.trimmedShell(outer: square, thickness: 0.006, radius: 0.003, spacing: 0.001))
  }

  func testLeaningStripsWithAVaryingEdgeCanBeDrawn() throws {
    // Points of an outline that crowd together in a corner would leave triangles too thin for a mesh.
    let flat = SurfacePanel { u, v in [u, v, 0] }
    for (lean, spacing, radius) in [
      (-0.016, 0.002, 0.0002), (-0.008, 0.0025, 0.0002), (-0.008, 0.003, 0.0002), (-0.004, 0.0025, 0.0005),
    ] as [(Float, Float, Float)] {
      let strip: [UV] = [[0, 0], [0.12, 0], [0.12 + lean, 0.022], [lean, 0.022]]
      let g = try flat.trimmedShell(
        outer: strip, thickness: 0.002, radius: radius, spacing: spacing, segments: 3,
        edge: { _ in radius })
      _ = try assertClosed(g)
      XCTAssertNoThrow(try g.mesh(), "lean \(lean)")
    }
    // An edge may be sharp in places.
    let strip: [UV] = [[0, 0], [0.12, 0], [0.12, 0.022], [0, 0.022]]
    let g = try flat.trimmedShell(
      outer: strip, thickness: 0.002, radius: 0.0009, spacing: 0.005, edge: { $0.x > 0.1 ? 0 : 0.0009 })
    _ = try assertClosed(g)
    XCTAssertNoThrow(try g.mesh())
  }

  func testASharpTipIsRoundedForItsEdge() throws {
    // A tip of about 30°, as two seams of a shell make where they meet.
    let tip: [UV] = [[-0.8, 0.43], [0.8, 0], [-0.8, -0.43]]
    for radius: Float in [0.0005, 0.001] {
      let s = try assertClosed(
        cap.trimmedShell(
          outer: tip, thickness: 0.004, radius: radius, gap: 0.001, spacing: 0.002))
      let end = cap.point(0.8, 0)
      let reached = s.points.map { distance($0, end) }.min()!
      XCTAssertLessThan(reached, 0.02, "the tip keeps its reach at \(radius)")
    }
  }

  func testAPanelThatBendsTighterThanTheWallIsRefused() throws {
    let bead = SurfacePanel { u, v in [0.004 * sin(u), 0.004 * cos(u), v] }
    XCTAssertThrowsError(
      try bead.trimmedShell(
        outer: [[-1, 0], [1, 0], [1, 0.05], [-1, 0.05]], thickness: 0.006, spacing: 0.0008,
        flipped: true)
    ) { error in
      guard case SurfaceConstructionError.tight = error else { return XCTFail("\(error)") }
    }
  }

  func testFlippedPutsTheWallOnTheOtherSide() throws {
    let flat = SurfacePanel { [$0, $1, 0] }
    let square: [UV] = [[0, 0], [0.1, 0], [0.1, 0.06], [0, 0.06]]
    let up = try assertClosed(flat.trimmedShell(outer: square, thickness: 0.005, spacing: 0.006))
    let down = try assertClosed(
      flat.trimmedShell(outer: square, thickness: 0.005, spacing: 0.006, flipped: true))
    XCTAssertEqual(up.points.map(\.z).min() ?? 0, -0.005, accuracy: 1e-6)
    XCTAssertEqual(up.points.map(\.z).max() ?? 1, 0, accuracy: 1e-6)
    XCTAssertEqual(down.points.map(\.z).max() ?? 0, 0.005, accuracy: 1e-6)
  }

  func testAPieceTooNarrowForTheGridStillCloses() throws {
    let flat = SurfacePanel { [$0, $1, 0] }
    // Two plates joined by a neck, and a strip thinner than a cell.
    let neck: [UV] = [
      [0, 0], [0.04, 0], [0.04, 0.018], [0.08, 0.018], [0.08, 0], [0.12, 0], [0.12, 0.04],
      [0.08, 0.04], [0.08, 0.022], [0.04, 0.022], [0.04, 0.04], [0, 0.04],
    ]
    _ = try assertClosed(
      flat.trimmedShell(outer: neck, thickness: 0.003, radius: 0.001, spacing: 0.003))
    _ = try assertClosed(
      flat.trimmedShell(
        outer: [[0, 0], [0.1, 0], [0.1, 0.004], [0, 0.004]], thickness: 0.003, radius: 0.001,
        spacing: 0.003))
  }

  func testTurnedRingAndSolid() throws {
    let ring = try assertClosed(
      Geometry.turned(
        [[0.03, 0], [0.05, 0], [0.05, 0.01], [0.03, 0.01]], rounding: 0.002, sides: 96,
        axis: [1, 0, 0], at: [1, 2, 3]),
      holes: 1)
    let exact = Float.pi * (0.05 * 0.05 - 0.03 * 0.03) * 0.01
    XCTAssertEqual(volume(ring), exact, accuracy: exact * 0.02)
    for p in ring.points {
      XCTAssertTrue((1.0 - 1e-6...1.01 + 1e-6).contains(p.x))
      XCTAssertTrue((0.03 - 1e-5...0.05 + 1e-5).contains(length(SIMD2(p.y - 2, p.z - 3))))
    }
    // The order of the outline does not matter.
    let solid = try assertClosed(
      Geometry.turned([[0, 0.02], [0.02, 0.02], [0.02, 0], [0, 0]], rounding: 0.004))
    XCTAssertEqual(volume(solid), .pi * 0.02 * 0.02 * 0.02, accuracy: 2e-6)
    XCTAssertThrowsError(try Geometry.turned([[0.01, 0], [-0.01, 0], [0.01, 0.01]]))
  }
}
