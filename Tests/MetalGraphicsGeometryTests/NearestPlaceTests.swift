import XCTest
import simd

@testable import MetalGraphicsGeometry

/// The nearest place on a surface, against what can be said of simple ones without looking at triangles, and against the slow way.
final class NearestPlaceTests: XCTestCase {
  typealias V = SIMD3<Float>
  private let corners: [V] = (0..<8).map { [$0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5] }
  /// Two triangles for each side of a box of 1 m.
  private let sides: [UInt32] = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]].flatMap { q -> [UInt32] in [q[0], q[1], q[2], q[0], q[2], q[3]] }
  private func places(_ count: Int, _ size: Float) -> [V] {
    var random = SystemRandomNumberGenerator()
    return (0..<count).map { _ in V(.random(in: -size...size, using: &random), .random(in: -size...size, using: &random), .random(in: -size...size, using: &random)) }
  }

  func testABox() throws {
    let scale = V(2, 1, -0.5), half = simd_abs(scale) / 2
    for p in places(500, 1.5) {
      let found = try XCTUnwrap(NearestPlace(to: p, positions: corners, indices: sides, scale: scale)), out = simd_clamp(p, -half, half)
      if out != p {
        // Where two places are as far to within a rounding it may be the other one, up to a millimetre beside it.
        XCTAssertLessThan(distance(found.place, out), 2e-3)
        XCTAssertEqual(found.distance, distance(out, p), accuracy: 1e-5)
      } else {
        // From inside it is as far as to the nearest side.
        XCTAssertEqual(found.distance, (half - simd_abs(p)).min(), accuracy: 1e-5)
      }
      XCTAssertEqual(found.distance, distance(found.place, p), accuracy: 1e-5)
      // It is on the triangle that it says.
      let t = 3 * found.triangle, a = corners[Int(sides[t])] * scale, b = corners[Int(sides[t + 1])] * scale, c = corners[Int(sides[t + 2])] * scale
      XCTAssertLessThan(abs(dot(normalize(cross(b - a, c - a)), found.place - a)), 1e-5)
    }
  }

  /// Triangles that lie anyhow, each looked at in many places.
  func testAnyTriangles() throws {
    let points = places(90, 1), all = (0..<90).map(UInt32.init)
    for p in places(40, 1.5) {
      let found = try XCTUnwrap(NearestPlace(to: p, positions: points, indices: all))
      var least = Float.infinity
      for t in 0..<30 {
        let a = points[3 * t], b = points[3 * t + 1], c = points[3 * t + 2]
        for i in 0...60 { for j in 0...60 - i { least = min(least, distance(p, a + (b - a) * (Float(i) / 60) + (c - a) * (Float(j) / 60))) } }
      }
      XCTAssertLessThan(found.distance, least + 1e-5)
      XCTAssertGreaterThan(found.distance, least - 0.06)
    }
  }

  func testWhatHasNoArea() throws {
    let points: [V] = [[1, 0, 0], [1, 0, 0], [1, 0, 0], [2, 0, 0], [3, 0, 0], [4, 0, 0]]
    let found = try XCTUnwrap(NearestPlace(to: .zero, positions: points, indices: [0, 1, 2, 3, 4, 5]))
    XCTAssertEqual(found.place, [1, 0, 0])
    XCTAssertEqual(found.triangle, 0)
    XCTAssertTrue(try XCTUnwrap(NearestPlace(to: [2.5, 1, 0], positions: points, indices: [3, 4, 5])).place.x.isFinite)
    XCTAssertNil(NearestPlace(to: .zero, positions: points, indices: [0, 1, 2], within: 0.9))
    XCTAssertNotNil(NearestPlace(to: .zero, positions: points, indices: [0, 1, 2], within: 1.1))
    XCTAssertNil(NearestPlace(to: .zero, positions: [], indices: []))
  }

  /// A machine has a million of them.
  func testItIsFastEnoughForACommand() {
    let n = 600, points = (0...n).flatMap { i in (0...n).map { j in V(Float(i) / Float(n), 0.1 * sin(Float(i + j) / 40), Float(j) / Float(n)) } }
    let faces = (0..<n).flatMap { i in (0..<n).flatMap { j -> [UInt32] in let a = UInt32(i * (n + 1) + j), b = a + UInt32(n + 1); return [a, a + 1, b, b, a + 1, b + 1] } }
    let clock = ContinuousClock(), time = clock.measure { XCTAssertNotNil(NearestPlace(to: [0.3, 1, 0.8], positions: points, indices: faces)) }
    print("MEASURED \(faces.count / 3) triangles in \(time)")
    XCTAssertLessThan(time, .milliseconds(200))
  }
}
