import MetalGraphicsRendering
import XCTest
import simd

final class VolumeJoinTests: XCTestCase {
  typealias V = SIMD3<Float>
  typealias UV = SIMD2<Float>

  /// Two walls at a right angle, solid below x 0 and below y 0.
  private let left = SignedVolume { $0.x }
  private let floor = SignedVolume { $0.y }

  func testJoinsHaveTheirSizeAndLeaveTheRestAlone() {
    let size: Float = 0.02
    for i in 0...8 {
      let a = Float(i) / 8 * .pi / 2
      let p = V(size - size * cos(a), size - size * sin(a), 0)
      XCTAssertEqual(left.union(floor, .round(size)).sample(p), 0, accuracy: 1e-6)
    }
    for t: Float in [0, 0.3, 0.5, 1] {
      let p = V(size * t, size * (1 - t), 0)
      XCTAssertEqual(left.union(floor, .chamfer(size)).sample(p), 0, accuracy: 1e-6)
    }
    XCTAssertEqual(left.union(floor, .smooth(size)).sample(.zero), -size * 3 / 16, accuracy: 1e-6)
    for join: SignedVolume.Join in [.sharp, .smooth(size), .round(size), .chamfer(size)] {
      let corner = left.union(floor, join)
      XCTAssertEqual(corner.sample([0, size * 1.01, 0]), 0, accuracy: 1e-7, "\(join) goes too far")
      XCTAssertEqual(corner.sample([size * 1.01, 0, 0]), 0, accuracy: 1e-7, "\(join) goes too far")
      for p: V in [[0.004, 0.007, 0], [-0.01, 0.003, 0], [0.03, 0.001, 0], [-0.02, -0.004, 0]] {
        // A cut is the union seen from the other side.
        let cut = SignedVolume { -$0.x }.subtract(floor, join).sample(p)
        let both = SignedVolume { -$0.x }.intersect(SignedVolume { -$0.y }, join).sample(p)
        XCTAssertEqual(cut, -corner.sample(p), accuracy: 1e-7)
        XCTAssertEqual(both, -corner.sample(p), accuracy: 1e-7)
        XCTAssertLessThanOrEqual(corner.sample(p), left.union(floor).sample(p) + 1e-7)
      }
    }
    for join: SignedVolume.Join in [.smooth(0), .round(0), .chamfer(-1)] {
      XCTAssertEqual(left.union(floor, join).sample([0.004, 0.007, 0]), 0.004)
    }
  }

  func testASmoothJoinStartsWithoutAJumpOfCurvature() {
    // One wall against a slope: the second difference is the join's curvature.
    let flat = SignedVolume { _ in 0 }
    let size: Float = 1
    func curvature(_ v: SignedVolume, _ x: Float) -> Float {
      let h: Float = 0.02
      return (v.sample([x + h, 0, 0]) - 2 * v.sample([x, 0, 0]) + v.sample([x - h, 0, 0])) / (h * h)
    }
    let start = size * 0.97
    XCTAssertGreaterThan(abs(curvature(flat.union(left, blend: size), start)), 0.4)
    XCTAssertLessThan(abs(curvature(flat.union(left, .smooth(size)), start)), 0.1)
    XCTAssertGreaterThan(abs(curvature(flat.union(left, .smooth(size)), 0)), 0.5)
  }

  func testOffsetShellTubeAndSweep() {
    let ball = SignedVolume.sphere(.zero, radius: 0.1)
    XCTAssertEqual(ball.offset(0.02).sample([0.12, 0, 0]), 0, accuracy: 1e-6)
    let wall = ball.shell(0.01)
    XCTAssertEqual(wall.sample([0.1, 0, 0]), 0, accuracy: 1e-6)
    XCTAssertEqual(wall.sample([0.09, 0, 0]), 0, accuracy: 1e-6)
    XCTAssertEqual(wall.sample([0.095, 0, 0]), -0.005, accuracy: 1e-6)
    XCTAssertGreaterThan(wall.sample(.zero), 0)
    let bar = SignedVolume.tube([[0, 0, 0], [1, 0, 0], [1, 1, 0]], radius: 0.1)
    XCTAssertEqual(bar.sample([0.5, 0.3, 0]), 0.2, accuracy: 1e-6)
    XCTAssertEqual(bar.sample([1.4, 0.5, 0]), 0.3, accuracy: 1e-6)
    XCTAssertEqual(SignedVolume.tube([[1, 0, 0]], radius: 0.1).sample([1, 0, 1]), 0.9, accuracy: 1e-6)
    XCTAssertEqual(SignedVolume.tube([], radius: 0.1).sample(.zero), .infinity)
    let poses = (0...30).map {
      simd_float4x4(simd_quatf(angle: Float($0) * .pi / 60, axis: [0, 0, 1]))
    }
    let swing = SignedVolume.sphere([1, 0, 0], radius: 0.1).swept(through: poses)
    for i in stride(from: 0, through: 30, by: 5) {
      let a = Float(i) * .pi / 60
      XCTAssertEqual(swing.sample([cos(a), sin(a), 0]), -0.1, accuracy: 1e-5)
      XCTAssertEqual(swing.sample([1.3 * cos(a), 1.3 * sin(a), 0]), 0.2, accuracy: 1e-5)
    }
    XCTAssertGreaterThan(swing.sample([-1, 0, 0]), 1)
  }

  /// A quarter of a barrel, u around it and v up it, in metres.
  private let barrel = SurfacePanel { u, v in [0.1 * sin(u / 0.1), v, 0.1 * cos(u / 0.1)] }

  func testAShapedPanelFollowsTheShapeAndIsItselfElsewhere() {
    let ball = SignedVolume.sphere([0, 0, 0.095], radius: 0.012)
    let body = barrel.shaped(step: 0.004) { $0.union(ball, .smooth(0.005)) }
    XCTAssertEqual(body.point(0, 0).z, 0.107, accuracy: 1e-5)
    XCTAssertEqual(distance(body.point(0.05, 0.02), barrel.point(0.05, 0.02)), 0, accuracy: 1e-6)
    let dent = barrel.shaped(step: 0.004) { $0.subtract(ball) }
    XCTAssertEqual(dent.point(0, 0).z, 0.083, accuracy: 1e-5)
    // The same surface seen the other way round is solid outside.
    let other = barrel.shaped(step: 0.004, flipped: true) { $0.union(ball) }
    XCTAssertEqual(other.point(0, 0).z, 0.083, accuracy: 1e-5)
    let plain = barrel.shaped(step: 0.004) { $0 }
    XCTAssertEqual(distance(plain.point(0.03, 0.01), barrel.point(0.03, 0.01)), 0, accuracy: 1e-6)
    let grown = barrel.shaped(step: 0.004) { $0.offset(0.002) }.point(0.03, 0.01)
    XCTAssertEqual(length(UV(grown.x, grown.z)), 0.102, accuracy: 1e-5)
  }

  func testPlatesCutFromAShapedBodyKeepTheirSeam() throws {
    let mound = SignedVolume.capsule([0, -0.01, 0.094], [0, 0.05, 0.094], radius: 0.012)
    let body = barrel.shaped(step: 0.004) { $0.union(mound, .smooth(0.02)) }
    // The seam runs over the mound.
    let seam = (0...24).map { UV(-0.05 + 0.1 * Float($0) / 24, 0.02 + 0.004 * sin(Float($0) / 4)) }
    let gap: Float = 0.0012
    func plate(_ far: [UV]) throws -> PolygonSurface {
      let g = try body.trimmedShell(
        outer: seam + far, thickness: 0.003, radius: 0.001, gap: gap, spacing: 0.002)
      return try XCTUnwrap(g.surface)
    }
    let below = try plate([[0.05, -0.03], [-0.05, -0.03]])
    let above = try plate([[0.05, 0.07], [-0.05, 0.07]])
    XCTAssertTrue(try below.halfEdges().allSatisfy { $0.twin != nil })
    XCTAssertGreaterThan(below.points.map(\.z).max()!, 0.1055, "no mound on the plate")
    let other = try SurfaceIndex(above)
    // Along the seam, away from its ends.
    let near = below.points.filter { abs($0.x) < 0.035 }.compactMap { other.nearest($0)?.distance }
    XCTAssertEqual(near.min()!, gap, accuracy: 1.5e-4)
  }

  func testCarvingASweepKeepsRoomForAMovingPart() throws {
    // A ball on a crank passes through a flat plate.
    let sheet = SurfacePanel { u, v in [u, v, 0] }
    let poses = (0...40).map { i -> simd_float4x4 in
      var m = matrix_identity_float4x4
      let a = Float(i) / 40 * .pi
      m.columns.3 = [0.02 * cos(a), 0, 0.012 - 0.008 * sin(a), 1]
      return m
    }
    let swing = SignedVolume.sphere(.zero, radius: 0.008).swept(through: poses)
    let room: Float = 0.001
    let dish = sheet.shaped(step: 0.002) { $0.subtract(swing.offset(room), .smooth(0.01)) }
    let border: [UV] = [[-0.05, -0.03], [0.05, -0.03], [0.05, 0.03], [-0.05, 0.03]]
    func least(_ p: SurfacePanel) throws -> Float {
      let g = try p.trimmedShell(outer: border, thickness: 0.002, radius: 0.0005, spacing: 0.0015)
      return try XCTUnwrap(g.surface).points.map { swing.sample($0) }.min()!
    }
    XCTAssertLessThan(try least(sheet), -0.003)
    XCTAssertGreaterThan(try least(dish), room * 0.98)
  }

  func testWhatCannotBeFollowedIsRefused() {
    let sheet = SurfacePanel { u, v in [u, v, 0] }
    let border: [UV] = [[-0.05, -0.05], [0.05, -0.05], [0.05, 0.05], [-0.05, 0.05]]
    let gone = sheet.shaped(step: 0.004) { _ in SignedVolume { _ in 1 } }
    XCTAssertTrue(gone.point(0, 0).x.isNaN)
    XCTAssertThrowsError(try gone.trimmedShell(outer: border, thickness: 0.002, spacing: 0.005))
    // Only the middle is missing: the outline itself is fine.
    let hole = sheet.shaped(step: 0.004) { skin in
      SignedVolume { length(UV($0.x, $0.y)) < 0.02 ? 1 : skin.sample($0) }
    }
    XCTAssertThrowsError(try hole.trimmedShell(outer: border, thickness: 0.002, spacing: 0.005))
    // A crease narrower than the wall folds the plate's inner side.
    func groove(_ r: Float) -> SurfacePanel {
      sheet.shaped(step: 0.001) {
        $0.subtract(.tube([[-0.1, 0, r - 0.001], [0.1, 0, r - 0.001]], radius: r), .smooth(0.002))
      }
    }
    XCTAssertThrowsError(try groove(0.0015).trimmedShell(outer: border, thickness: 0.003, spacing: 0.001))
    XCTAssertNoThrow(try groove(0.03).trimmedShell(outer: border, thickness: 0.003, spacing: 0.001))
  }
}
