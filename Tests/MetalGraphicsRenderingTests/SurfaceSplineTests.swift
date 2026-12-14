import XCTest
import simd

@testable import MetalGraphicsRendering

final class SurfaceSplineTests: XCTestCase {
  func testLinearGuideAndClampedDomain() throws {
    let line = try SurfaceSpline([[1, 2, 3], [5, 0, 0]])
    XCTAssertEqual(line.point(0.25), [2, 1.5, 2.25])
    XCTAssertEqual(line.tangent(0.5), [4, -2, -3])
    XCTAssertEqual(line.secondDerivative(0.5), .zero)
    XCTAssertEqual(line.point(-3), [1, 2, 3])
    XCTAssertEqual(line.point(.infinity), [5, 0, 0])
    XCTAssertEqual(line.point(.nan), [1, 2, 3])
  }

  func testNonuniformNaturalSpline() throws {
    // Unique interior moment from 2*(1+2)*m = 6*(-1/2 - 1).
    let curve = try SurfaceSpline([[0, 0, 0], [1, 1, 0], [3, 0, 0]], knots: [-1, 0, 2])
    XCTAssertEqual(curve.secondDerivative(-1), .zero)
    XCTAssertEqual(curve.secondDerivative(0), [0, -1.5, 0])
    XCTAssertEqual(curve.secondDerivative(2), .zero)
    XCTAssertEqual(curve.point(1), [2, 0.875, 0])
    XCTAssertEqual(curve.tangent(0), [1, 0.5, 0])
  }

  func testBothDerivativesAcrossEveryJoin() throws {
    let knots: [Float] = [0, 0.5, 2, 3, 7]
    let points: [SIMD3<Float>] = [[0, 0, 0], [1, 0, -1], [1, 2, 3], [2, 3, 1], [1, 8, 5]]
    let curve = try SurfaceSpline(points, knots: knots)
    for (i, t) in knots.enumerated() {
      XCTAssertEqual(curve.point(t), points[i])
      XCTAssertLessThan(distance(curve.tangent(t.nextDown), curve.tangent(t.nextUp)), 1e-5)
      XCTAssertLessThan(
        distance(curve.secondDerivative(t.nextDown), curve.secondDerivative(t.nextUp)), 1e-5)
    }
  }

  func testInvalidInputs() {
    XCTAssertThrowsError(try SurfaceSpline([]))
    XCTAssertThrowsError(try SurfaceSpline([.zero]))
    XCTAssertThrowsError(try SurfaceSpline([.zero, [0, .nan, 1]]))
    for knots: [Float] in [
      [0], [1, 1], [2, 1], [.nan, 1], [1, .infinity], [0, .leastNonzeroMagnitude],
    ] {
      XCTAssertThrowsError(try SurfaceSpline([.zero, .one], knots: knots))
    }
  }
}
