import Foundation
import XCTest
import simd

@testable import MetalGraphicsQuads

/// Quads laid over closed surfaces: whole, square, few breaks, and along what they are to follow. docs/QuadLayout.md.
final class QuadLayerTests: XCTestCase {
  typealias V = SIMD3<Double>
  typealias Solid = (points: [V], faces: [[Int]])

  // MARK: Shapes

  /// A ball of a grid's six sides, moved to a shape.
  static func ball(_ n: Int = 24, _ shape: (V) -> V = { $0 }) -> Solid {
    var points = [V](), faces = [[Int]](), at = [SIMD3<Int>: Int]()
    func point(_ p: SIMD3<Int>) -> Int {
      if let i = at[p] { return i }
      at[p] = points.count
      points.append(shape(normalize(V(Double(p.x), Double(p.y), Double(p.z)).mapped { tan($0 / Double(n) * .pi / 4) })))
      return points.count - 1
    }
    for axis in 0..<3 {
      for side in [-n, n] {
        for u in stride(from: -n, to: n, by: 2) {
          for v in stride(from: -n, to: n, by: 2) {
            let face = [(u, v), (u + 2, v), (u + 2, v + 2), (u, v + 2)].map { a, b -> Int in
              var p = SIMD3<Int>()
              p[axis] = side
              p[(axis + 1) % 3] = a
              p[(axis + 2) % 3] = b
              return point(p)
            }
            faces.append(side > 0 ? face : face.reversed())
          }
        }
      }
    }
    return (points, faces)
  }
  static func torus(_ around: Int = 72, _ across: Int = 30, radius: Double = 1, tube: Double = 0.35) -> Solid {
    var points = [V](), faces = [[Int]]()
    for i in 0..<around {
      for j in 0..<across {
        // Its own rows wind, so that nothing in them helps.
        let a = 2 * Double.pi * (Double(i) + 0.4 * Double(j) / Double(across)) / Double(around), b = 2 * Double.pi * Double(j) / Double(across)
        points.append(V(cos(a) * (radius + tube * cos(b)), tube * sin(b), sin(a) * (radius + tube * cos(b))))
        // The last row meets the first one 0.4 further on: near enough for a closed skin.
        let i1 = (i + 1) % around, j1 = (j + 1) % across
        faces.append([i * across + j, i * across + j1, i1 * across + j1, i1 * across + j])
      }
    }
    return (points, faces)
  }

  // MARK: Checks

  struct Report { var euler = 0, turned = 0, square = 0.0, stretch = 0.0, fold = 0.0 }
  /// Fails unless every edge lies between two quads; then says how good they are.
  func check(_ s: QuadSurface, file: StaticString = #filePath, line: UInt = #line) -> Report {
    var sides = [SIMD2<Int32>: V](), report = Report(), good = 0, valence = [Int](repeating: 0, count: s.points.count)
    for q in s.quads {
      let p = (0..<4).map { s.points[Int(q[$0])] }, up = normalize(cross(p[2] - p[0], p[3] - p[1]))
      let lengths = (0..<4).map { distance(p[$0], p[($0 + 1) % 4]) }
      report.stretch = max(report.stretch, lengths.max()! / lengths.min()!)
      for k in 0..<4 {
        let a = p[(k + 1) % 4] - p[k], b = p[(k + 3) % 4] - p[k], angle = acos(dot(normalize(a), normalize(b))) * 180 / .pi
        if dot(cross(a, b), up) <= 0 { report.turned += 1 }
        if (60...120).contains(angle) { good += 1 }
        valence[Int(q[k])] += 1
        XCTAssertNil(sides.updateValue(up, forKey: [q[k], q[(k + 1) % 4]]), "an edge used twice", file: file, line: line)
      }
    }
    for (side, up) in sides {
      guard let other = sides[[side.y, side.x]] else {
        XCTFail("an open edge", file: file, line: line)
        break
      }
      report.fold = max(report.fold, acos(min(1, dot(up, other))) * 180 / .pi)
    }
    report.euler = s.points.count - sides.count / 2 + s.quads.count
    report.square = Double(good) / Double(s.quads.count * 4)
    XCTAssertEqual(Set(valence.indices.filter { valence[$0] != 4 }), Set(s.breaks), "the breaks", file: file, line: line)
    XCTAssertEqual(valence.reduce(0) { $0 + 4 - $1 }, 4 * report.euler, "breaks against handles", file: file, line: line)
    return report
  }
  /// The share of a curve along which an edge close by runs within 10 degrees.
  func follows(_ s: QuadSurface, _ curve: [V]) -> Double {
    let edges = s.quads.flatMap { q in (0..<4).map { (s.points[Int(q[$0])], s.points[Int(q[($0 + 1) % 4])]) } }
    var good = 0
    for i in curve.indices {
      let p = curve[i], way = normalize(curve[(i + 1) % curve.count] - p)
      let near = edges.map { (distance_squared(($0.0 + $0.1) / 2, p), abs(dot(normalize($0.1 - $0.0), way))) }.sorted { $0.0 < $1.0 }.prefix(12)
      if near.contains(where: { $0.1 > cos(10 * Double.pi / 180) }) { good += 1 }
    }
    return Double(good) / Double(curve.count)
  }
  func lay(_ s: Solid, _ edge: Double, _ guides: QuadGuides = .init()) throws -> QuadSurface {
    try QuadLayer.lay(points: s.points, faces: s.faces, edge: edge, guides: guides)
  }

  // MARK: Tests

  /// Nothing to follow: a ball still gets its eight three-way points and even quads.
  func testABallWithNoGuides() throws {
    let made = try lay(Self.ball(), 0.12), report = check(made)
    XCTAssertEqual(report.euler, 2)
    XCTAssertEqual(made.breaks.count, 8)
    XCTAssertEqual(report.turned, 0)
    XCTAssertGreaterThan(report.square, 0.98)
    XCTAssertLessThan(report.stretch, 2.5)
    XCTAssertEqual(Double(made.quads.count), 4 * .pi / (0.12 * 0.12), accuracy: 120)
    // On the ball that the triangles stand for, not on their flat sides, which lie up to 0.003 inside it.
    XCTAssertLessThan(made.points.map { abs(length($0) - 1) }.max()!, 0.0007)
  }

  /// A curve across an ellipsoid at an angle that its own shape would never give.
  func testRowsRunAlongACurve() throws {
    let scale = V(1, 0.6, 0.8), solid = Self.ball(24) { $0 * scale }
    let up = normalize(V(0.3, 1, 0.5)), side = normalize(cross(up, V(1, 0, 0))), other = cross(up, side)
    let curve = (0..<200).map { i -> V in
      let a = Double(i) * .pi / 100
      return normalize(up * 0.4 + side * cos(a) + other * sin(a)) * scale
    }
    let plain = try lay(solid, 0.06), made = try lay(solid, 0.06, QuadGuides(curves: [.init(curve, closed: true)])), report = check(made)
    XCTAssertEqual(report.euler, 2)
    XCTAssertEqual(report.turned, 0)
    XCTAssertGreaterThan(report.square, 0.97)
    XCTAssertLessThan(follows(plain, curve), 0.8)
    XCTAssertGreaterThan(follows(made, curve), 0.97)
    // Whole edges lie on it, not only beside it.
    let on = made.points.count { p in curve.contains { distance($0, p) < 0.02 } }
    XCTAssertGreaterThan(on, Int(0.8 * zip(curve, curve.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) } / 0.06))
  }

  /// Rings round a torus need no break at all: the case with nothing to hold the grid in place.
  func testATorusHasNoBreaks() throws {
    let rings = QuadGuides.Rings(center: .zero, axis: V(0, 1, 0), radius: 0...2, along: -1...1)
    let made = try lay(Self.torus(), 0.09, QuadGuides(rings: [rings])), report = check(made)
    XCTAssertEqual(report.euler, 0)
    XCTAssertEqual(made.breaks, [])
    XCTAssertEqual(report.turned, 0)
    XCTAssertGreaterThan(report.square, 0.99)
  }

  /// Two solids in one surface are laid apart, and a curve guides only the one it is on.
  func testPiecesAreLaidApart() throws {
    let a = Self.ball(16), b = Self.ball(16) { $0 * 0.5 + V(3, 0, 0) }
    let both: Solid = (a.points + b.points, a.faces + b.faces.map { $0.map { $0 + a.points.count } })
    let made = try lay(both, 0.12, QuadGuides(curves: [.init((0..<64).map { V(cos(Double($0) * .pi / 32), 0, sin(Double($0) * .pi / 32)) }, closed: true)])), report = check(made)
    XCTAssertEqual(report.euler, 4)
    XCTAssertEqual(report.turned, 0)
    XCTAssertGreaterThan(made.points.count { $0.x > 2 }, 150)
  }

  /// The same every time, and at any size: a model in metres comes out as the same one in millimetres.
  func testTheSameEveryTimeAndAtAnySize() throws {
    let solid = Self.ball(16) { V($0.x, $0.y * (1 + 0.4 * $0.x), $0.z * 0.7) }
    let small: Solid = (solid.points.map { $0 * 0.001 }, solid.faces)
    let one = try lay(solid, 0.1), two = try lay(solid, 0.1), tiny = try lay(small, 0.0001)
    XCTAssertEqual(one.points, two.points)
    XCTAssertEqual(one.quads, two.quads)
    XCTAssertEqual(tiny.quads.count, one.quads.count)
    XCTAssertEqual(tiny.breaks.count, one.breaks.count)
  }

  /// A line that falls onto the surface lands on the side it comes from, though the other side of the plate is as near.
  func testAFallingCurveLandsOnItsSide() throws {
    let plate = try TriangleMesh(points: Self.ball(24).points.map { $0 * V(1, 1, 0.04) }, faces: Self.ball(24).faces)
    let boxes = TriangleBoxes(plate), flat = (0..<40).map { V(Double($0) / 40 - 0.5, 0.1, 0) }
    for side in [1.0, -1.0] {
      let line = GuideLine(.init(flat, falling: V(0, 0, -side)), on: plate, boxes: boxes, step: 0.02)
      XCTAssertTrue(line.points.allSatisfy { $0.z * side > 0.02 }, "\(side)")
      XCTAssertEqual(line.points.count, 50, accuracy: 3)
    }
  }

  func testWhatCannotBeLaid() {
    let ball = Self.ball(8)
    func expect(_ error: QuadLayingError, _ solid: Solid, _ edge: Double, _ guides: QuadGuides = .init(), line: UInt = #line) {
      XCTAssertThrowsError(try lay(solid, edge, guides), line: line) { XCTAssertEqual($0 as? QuadLayingError, error, line: line) }
    }
    expect(.open, (ball.points, Array(ball.faces.dropFirst())), 0.2)
    expect(.size, ball, 0)
    expect(.size, ball, 2)
    expect(.size, ball, 1e-6)
    expect(.input, ball, 0.2, QuadGuides(curves: [.init([.zero])]))
    expect(.input, ([V(0, 0, .nan)] + ball.points.dropFirst(), ball.faces), 0.2)
    expect(.input, ([], []), 0.2)
  }
}

extension SIMD3 where Scalar == Double {
  func mapped(_ f: (Double) -> Double) -> Self { [f(x), f(y), f(z)] }
}
