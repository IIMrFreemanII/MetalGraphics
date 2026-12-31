@testable import MetalGraphicsGeometry
import simd
import XCTest

/// The hull around points.
final class HullMeshTests: XCTestCase {
  typealias V = SIMD3<Float>

  private func solid(_ hull: HullMesh) -> PolyMesh {
    PolyMesh(positions: hull.corners, corners: hull.indices.map { Int32($0) }, starts: (0...hull.indices.count / 3).map { Int32(3 * $0) })
  }
  /// How far the farthest of some points is out of a hull.
  private func out(_ points: [V], of hull: HullMesh) -> Float {
    var most: Float = 0
    for t in stride(from: 0, to: hull.indices.count, by: 3) {
      let a = hull.corners[Int(hull.indices[t])], n = cross(hull.corners[Int(hull.indices[t + 1])] - a, hull.corners[Int(hull.indices[t + 2])] - a)
      guard length(n) > 0 else { continue }
      for p in points { most = max(most, dot(p - a, normalize(n))) }
    }
    return most
  }

  /// With points inside of it, on its faces and twice at its corners, a box has its eight corners and no other that stands out.
  func testABox() throws {
    var points = [V]()
    for i in 0..<125 { points.append((V(Float(i % 5), Float(i / 5 % 5), Float(i / 25)) / 4 - 0.5) * V(1, 2, 0.3) + V(3, 0, 0)) }
    let hull = try XCTUnwrap(HullMesh(points + points))
    try assertSolid(solid(hull))
    XCTAssertEqual(solid(hull).volume, 0.6, accuracy: 5e-5)
    XCTAssertLessThan(out(points, of: hull), 5e-5)
  }
  /// Of a mesh with many thousands of points some thousand stand for all.
  func testAnEgg() throws {
    let points = (0..<20_000).map { i -> V in
      let y: Float = 1 - (2 * Float(i) + 1) / 20_000, r = (1 - y * y).squareRoot(), turn = Float(i) * 2.399963
      return V(cos(turn) * r, y, sin(turn) * r) * V(0.1, 0.2, 0.07)
    }
    let clock = ContinuousClock()
    var made: HullMesh?
    let took = clock.measure { made = HullMesh(points) }, hull = try XCTUnwrap(made)
    try assertSolid(solid(hull))
    XCTAssertLessThan(hull.corners.count, 5500)
    XCTAssertGreaterThan(solid(hull).volume, 0.998 * 4 / 3 * .pi * 0.1 * 0.2 * 0.07)
    let deep = out(points.enumerated().filter { $0.offset % 23 == 0 }.map(\.element), of: hull)
    print("MEASURED \(hull.corners.count) corners in \(took), points up to \(deep * 1000) mm out of it")
    XCTAssertLessThan(deep, 0.00011)
    XCTAssertLessThan(took, .milliseconds(500))
  }
  /// What scatters anywhere is within its hull, a splinter too; what lies in a plane or on a line has none.
  func testWhatScatters() throws {
    var seed: UInt32 = 7
    func chance() -> Float { seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(seed >> 8) / Float(1 << 24) - 0.5 }
    for size in [V(1, 1, 1), V(1, 0.02, 0.01), V(0.001, 0.003, 0.002)] {
      let points = (0..<300).map { _ in V(chance(), chance(), chance()) * size }, hull = try XCTUnwrap(HullMesh(points))
      try assertSolid(solid(hull))
      XCTAssertLessThan(out(points, of: hull), 5e-5 * size.max())
    }
    // Rings of points, one above the other, some in one plane or on one line but for how numbers are rounded, and many nearly in the same place.
    for turned in [simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), simd_quatf(angle: 0.7, axis: normalize([1, 2, 3]))] {
      let rings = (0..<1500).map { i -> V in
        let a = Float(i % 50) / 50 * 2 * .pi, high = Float(i / 50 % 10) / 10
        return turned.act(V(0.1 * cos(a), 0.5 * high, 0.1 * sin(a))) + Float(i / 500) * 1e-7 * V(chance(), chance(), chance())
      }
      let hull = try XCTUnwrap(HullMesh(rings))
      try assertSolid(solid(hull))
      XCTAssertEqual(solid(hull).volume, 0.45 * 50 * 0.5 * 0.01 * Double(sin(2 * Float.pi / 50)), accuracy: 2e-5)
    }
    XCTAssertNil(HullMesh((0..<50).map { _ in V(chance(), 0.3, chance()) }))
    XCTAssertNil(HullMesh((0..<50).map { V(Float($0), 2 * Float($0), 0) }))
    XCTAssertNil(HullMesh([V.zero, V.one]))
    XCTAssertNil(HullMesh([]))
  }
}
