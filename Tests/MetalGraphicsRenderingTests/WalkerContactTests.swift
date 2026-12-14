import XCTest
import simd

@testable import MetalGraphicsRendering

final class WalkerContactTests: XCTestCase {
  func testUppermostTriangleWindingAndHoles() throws {
    let mesh = try SceneMesh(
      positions: [
        [-1, -1, -1], [1, -1, -1], [0, -1, 1], [-1, 1, -1], [1, 2, -1], [0, 1.5, 1],
      ], indices: [0, 1, 2, 5, 4, 3])
    let ground = try CrowdSurface(mesh: mesh, matrix: matrix_identity_float4x4)
    let s = try XCTUnwrap(ground.hit(0, 0))
    XCTAssertEqual(s.y, 1.5, accuracy: 1e-5)
    XCTAssertLessThan(distance(s.up, normalize(V3(-0.5, 1, 0))), 1e-5)
    XCTAssertNil(ground.hit(0.91, 0.97))
    XCTAssertNil(ground.hit(1.1, 0))
    let wall = try SceneMesh(positions: [[0, 0, 0], [0, 0, 1], [0, 1, 1]], indices: [0, 1, 2])
    XCTAssertThrowsError(try CrowdSurface(mesh: wall, matrix: matrix_identity_float4x4))
  }

  func testReachAgainstOwnTrunkPreservesBonesAndStance() throws {
    let (g, mesh) = try CrowdTrack.character.get()
    var o = SceneObject(shape: .mesh)
    o.mesh = mesh
    o.generator = g
    let animator = try ModelAnimator(o)
    let rig = try BodyRig(g)
    let t = 48
    let before = animator.inspect(at: t)
    let target = before.root + V3(0, 0.31, 0.025)
    let preview = [ReachKey(t, .leftArm, .target, target)]
    let original = animator.inspect(at: t, preview: preview)
    var solve = LimbContacts()
    solve.begin(t)
    solve.add(animator, o.transform, preview)
    solve.solve()
    let stats = animator.limbReport(at: t)
    XCTAssertGreaterThan(stats.selfCount, 0)
    XCTAssertLessThan(stats.residual, stats.depth)
    let posed = animator.inspect(at: t, preview: preview)
    XCTAssertNotEqual(posed.sockets["leftHand"], original.sockets["leftHand"])
    for (i, limb) in BodyLimb.allCases.enumerated() {
      let chain = try XCTUnwrap(posed.limb(limb))
      let d = rig.lengths(limb)
      XCTAssertEqual(distance(chain.start, chain.mid), d.x, accuracy: 0.0001)
      XCTAssertEqual(distance(chain.mid, chain.end), d.y, accuracy: 0.0001)
      if i >= 2 && original.contacts[i - 2] {
        XCTAssertLessThan(distance(posed.feet[i - 2], original.feet[i - 2]), 0.0001)
      }
    }
  }
}
