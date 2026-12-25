import XCTest
import simd

@testable import MetalGraphicsRendering

/// Rays against a mesh large enough to be tested in blocks.
final class MeshRaysTests: XCTestCase {
  typealias V = SIMD3<Float>

  /// A ball with bumps standing on a flat floor: 48,002 triangles.
  private func bumpy() throws -> SceneMesh {
    let rows = 120, columns = 200
    var points = [V](), indices = [UInt32]()
    for r in 0...rows {
      for c in 0..<columns {
        let a = Float(r) / Float(rows) * .pi, b = Float(c) / Float(columns) * 2 * .pi, far = 1 + 0.1 * sin(9 * a) * cos(7 * b)
        points.append(V(sin(a) * cos(b), cos(a), sin(a) * sin(b)) * far)
        let next = (c + 1) % columns
        if r < rows {
          let q = [r * columns + c, r * columns + next, (r + 1) * columns + next, (r + 1) * columns + c].map(UInt32.init)
          indices += [q[0], q[1], q[2], q[0], q[2], q[3]]
        }
      }
    }
    let first = UInt32(points.count)
    points += [[-3, -1.5, -3], [3, -1.5, -3], [3, -1.5, 3], [-3, -1.5, 3]]
    indices += [0, 1, 2, 0, 2, 3].map { $0 + first }
    return try SceneMesh(positions: points, indices: indices)
  }

  /// Every ray meets what it would meet if each triangle were tested, also along the axes, from inside and past it.
  func testBlocksAnswerAsEveryTriangleWould() throws {
    let mesh = try bumpy()
    XCTAssertGreaterThan(mesh.indices.count, MeshRays.least)
    var seed: UInt64 = 7, met = 0
    func random(_ size: Float) -> Float {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return (Float(seed >> 40) / Float(1 << 23) - 1) * size
    }
    var rays = [(V([0, 3, 0]), V([0, -1, 0])), ([2.5, 3, 2.5], [0, -1, 0]), ([-5, 0, 0], [1, 0, 0]), ([0, 0, 0], [0, 0, 1]), ([0, 3, 0], [0, 1, 0]), ([-5, -1.5, 0], [1, 0, 0])]
    for _ in 0..<60 {
      func point(_ size: Float) -> V { V(random(size), random(size), random(size)) }
      let from = point(4)
      rays.append((from, normalize(point(1.6) - from)))
    }
    for (o, d) in rays {
      let all = SceneMesh.hit(mesh.positions, mesh.indices, mesh.indices.indices, o, d)
      XCTAssertEqual(mesh.hit(o, d), all, "from \(o) along \(d)")
      met += all == nil ? 0 : 1
    }
    XCTAssertGreaterThan(met, 10)
    XCTAssertLessThan(met, rays.count)
  }

  /// A mesh of its own, not one of the same size that was asked before.
  func testEachMeshHasItsOwnBlocks() throws {
    let mesh = try bumpy(), moved = try SceneMesh(positions: mesh.positions.map { $0 + [10, 0, 0] }, indices: mesh.indices)
    XCTAssertNotNil(mesh.hit([0, 3, 0], [0, -1, 0]))
    XCTAssertNil(moved.hit([0, 3, 0], [0, -1, 0]))
    XCTAssertNotNil(moved.hit([10, 3, 0], [0, -1, 0]))
  }
}
