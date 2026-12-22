import XCTest
import simd

@testable import MetalGraphicsRendering

private struct SeededRandom: RandomNumberGenerator {
  var seed: UInt64
  mutating func next() -> UInt64 {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return seed ^ (seed >> 29)
  }
}

final class ProceduralMeshTests: XCTestCase {
  private func volume(_ m: SceneMesh, file: StaticString = #filePath, line: UInt = #line) -> Double
  {
    var sum = 0.0
    for i in stride(from: 0, to: m.indices.count, by: 3) {
      let a = Int(m.indices[i])
      let p = m.positions[a]
      let q = m.positions[Int(m.indices[i + 1])]
      let r = m.positions[Int(m.indices[i + 2])]
      let area = cross(q - p, r - p)
      XCTAssertGreaterThan(dot(area, m.normals[a]), 0, file: file, line: line)
      sum += Double(dot(p, area)) / 6
    }
    return sum
  }
  func testCoplanarAndNestedBooleanVolumes() throws {
    let square = Profile.rectangle(width: 2, depth: 2)
    for (op, expected) in [(BooleanOperation.union, 12.0), (.intersect, 4), (.subtract, 4)] {
      let g = Geometry {
        Extrude(square, height: 2)
        Extrude(square, height: 2, at: [1, 0, 0], operation: op)
      }
      XCTAssertEqual(volume(try g.mesh()), expected, accuracy: 0.0001)
    }
    let restored = Geometry {
      Extrude(square, height: 2)
      Extrude(square, height: 2, operation: .subtract)
      Extrude(square, height: 2)
    }
    XCTAssertEqual(volume(try restored.mesh()), 8, accuracy: 0.0001)
    let bore = Geometry {
      Extrude(square, height: 2)
      Extrude(.circle(radius: 0.5), height: 3, operation: .subtract)
    }
    XCTAssertEqual(volume(try bore.mesh()), 8 - 8 * sin(Double.pi / 16), accuracy: 0.0001)
    XCTAssertNil(try bore.mesh().hit([0, 2, 0], [0, -1, 0]))
    XCTAssertNotNil(try bore.mesh().hit([0.8, 2, 0], [0, -1, 0]))
  }
  /// The normals at every point of a rounded solid must be those of the shape it stands for.
  func testRoundedSolidsShadeAndMeasureAsCurves() throws {
    let r = 0.5, h = 0.4, b = 0.1
    let disc = Geometry { Extrude(.circle(radius: 0.5), height: 0.8, bevel: 0.1, rounded: 16) }
    let mesh = try disc.mesh()
    for (p, n) in zip(mesh.positions, mesh.normals) {
      // The nearest point of the disc shrunk by the edge's radius, then outward from it.
      let flat = SIMD2(Double(p.x), Double(p.z)), out = length(flat)
      let core = min(out, r - b), level = min(max(Double(p.y), b - h), h - b)
      let across = out < 1e-9 ? .zero : flat / out * (out - core)
      let expected = normalize(SIMD3(across.x, Double(p.y) - level, across.y))
      XCTAssertEqual(length(SIMD3<Double>(n)), 1, accuracy: 1e-5)
      XCTAssertGreaterThan(dot(expected, SIMD3<Double>(n)), 0.9999, "\(p) \(n)")
    }
    // Pappus: a straight middle, and at each end a rim swept about a smaller disc.
    let c = r - b
    let exact = Double.pi * (r * r * 2 * (h - b) + 2 * (c * c * b + .pi * b * b / 2 * c + 2 * b * b * b / 3))
    XCTAssertEqual(volume(mesh), exact, accuracy: exact * 0.005)

    // Cut by another solid, the rest keeps its curve, and a hole's wall faces into the hole.
    let bore = try Geometry {
      Extrude(.circle(radius: 0.5), height: 0.8, bevel: 0.1, rounded: 16)
      Extrude(.circle(radius: 0.2), height: 2, rounded: 16, operation: .subtract)
    }.mesh()
    for (p, n) in zip(bore.positions, bore.normals) where abs(length(SIMD2(p.x, p.z)) - 0.2) < 0.001 && abs(n.y) < 0.5 {
      XCTAssertLessThan(dot(normalize(SIMD2(p.x, p.z)), SIMD2(n.x, n.z)), -0.999)
    }
    XCTAssertEqual(volume(bore), exact - .pi * 0.04 * 0.8, accuracy: exact * 0.005)

    // A square profile keeps its upright edges and rounds only its rims.
    let box = try Geometry { Extrude(.rectangle(width: 1, depth: 1), height: 1, bevel: 0.1, rounded: 9) }.mesh()
    XCTAssertTrue(box.normals.allSatisfy { min(abs($0.x), abs($0.z)) < 1e-5 })
    XCTAssertGreaterThan(volume(box), 0.95)
    let slab = try Geometry { Extrude(.rectangle(width: 2, depth: 1, corner: 0.3), height: 1, bevel: 0.1, rounded: 9) }.mesh()
    XCTAssertGreaterThan(volume(slab), 1.8)

    XCTAssertThrowsError(try Geometry { Extrude(.circle(radius: 1), height: 1, rounded: 2) }.mesh())
  }
  /// The areas of a closed mesh's faces, each along its normal, cancel out. A hole leaves its own area.
  private func opening(_ m: SceneMesh) -> Float {
    var sum = SIMD3<Float>.zero
    for i in stride(from: 0, to: m.indices.count, by: 3) {
      let p = (0..<3).map { m.positions[Int(m.indices[i + $0])] }
      sum += cross(p[1] - p[0], p[2] - p[0]) / 2
    }
    return length(sum)
  }
  /// Rays from all around that reach the back of a face first: they went in through a crack.
  private func leaks(_ m: SceneMesh) -> Int {
    let triangles = stride(from: 0, to: m.indices.count, by: 3).map { i in
      (0..<3).map { SIMD3<Double>(m.positions[Int(m.indices[i + $0])]) }
    }
    var count = 0
    var random = SeededRandom(seed: 7)
    // Aim just outside the edges of faces, where cracks would be.
    for (n, t) in triangles.enumerated() {
      let i = n % 3, at = t[i] + (t[(i + 1) % 3] - t[i]) * Double.random(in: 0...1, using: &random)
      let away = normalize(cross(t[(i + 1) % 3] - t[i], cross(t[1] - t[0], t[2] - t[0])))
      let tilt = SIMD3<Double>.random(in: -0.6...0.6, using: &random)
      let from = at + (normalize(cross(t[1] - t[0], t[2] - t[0])) + tilt) * 5
      let ray = normalize(at + away * Double.random(in: 0...0.0015, using: &random) - from)
      var hits = [(Double, Bool)]()
      for q in triangles {
        let e = q[1] - q[0], f = q[2] - q[0], p = cross(ray, f), d = dot(e, p)
        guard abs(d) > 1e-14 else { continue }
        let s = from - q[0], u = dot(s, p) / d, w = cross(s, e), v = dot(ray, w) / d
        guard u >= -1e-5, v >= -1e-5, u + v <= 1.00001 else { continue }
        let far = dot(f, w) / d
        if far > 0 { hits.append((far, dot(cross(e, f), ray) < 0)) }
      }
      // Looking under a strip that lies on whole faces is no leak: they follow close behind.
      guard let nearest = hits.map(\.0).min() else { continue }
      if !hits.contains(where: { $0.1 && $0.0 < nearest + 0.1 }) { count += 1 }
    }
    return count
  }
  /// A post on a plate, a hole in it, and a post in the hole: each joint is a quarter circle turned
  /// about the axis, which Pappus measures.
  func testFilletsRoundJointsAndRims() throws {
    let f = 0.1, r = 0.4
    func quarter() -> Double {
      // The corner between two walls less the quarter disc in it; its centroid is 0.2234 f from them.
      // Drawn with 8 segments, the disc is a little smaller.
      let area = f * f * (1 - 4 * sin(.pi / 16))
      return area * 2 * .pi * (r + 0.22340 * f)
    }
    func make(_ op: BooleanOperation, _ fillet: MetalGraphicsRendering.Dimension?, height: MetalGraphicsRendering.Dimension = 1, y: Double = 0.5) throws -> SceneMesh {
      try Geometry {
        Extrude(.rectangle(width: 2, depth: 2), height: 0.6, rounded: 24)
        Extrude(.circle(radius: 0.4), height: height, rounded: 24, fillet: fillet, at: [0, y, 0], operation: op)
      }.mesh()
    }
    for (op, sign) in [(BooleanOperation.union, 1.0), (.subtract, -1)] {
      let sharp = try make(op, nil), round = try make(op, 0.1)
      XCTAssertEqual(volume(round) - volume(sharp), sign * quarter(), accuracy: quarter() * 0.005, "\(op)")
      XCTAssertLessThan(opening(round), 1e-5)
      // On the ball's path: at a quarter circle's middle the normal leans half way.
      let at = Array(zip(round.positions, round.normals)).filter { (p, _) -> Bool in
        let d = Double(length(SIMD2(p.x, p.z)))
        return d > r + 0.001 && d < r + f - 0.001 && abs(Double(p.y) - 0.3) > 0.0001 && abs(p.y) < 0.45
      }
      XCTAssertGreaterThan(at.count, 200)
      for (p, n) in at {
        let out = SIMD2(p.x, p.z) / length(SIMD2(p.x, p.z))
        let ball = SIMD3(out.x * 0.5, op == .union ? 0.4 : 0.2, out.y * 0.5)
        let toward = (ball - p) * (op == .union ? 1 : -1)
        XCTAssertEqual(length(toward), 0.1, accuracy: 0.001)
        XCTAssertGreaterThan(dot(normalize(toward), n), 0.999)
      }
    }
    // A hole right through is rounded at both ends.
    let through = try make(.subtract, 0.1, height: 3, y: 0)
    XCTAssertEqual(try volume(make(.subtract, nil, height: 3, y: 0)) - volume(through), 2 * quarter(), accuracy: quarter() * 0.01)
    // Sides that cross: the joint runs up the walls and over the rounded rims, and stays closed.
    func pair(_ fillet: MetalGraphicsRendering.Dimension?, _ op: BooleanOperation = .union) throws -> SceneMesh {
      try Geometry {
        Extrude(.rectangle(width: 1.2, depth: 1, corner: 0.3), height: 0.8, bevel: 0.1, rounded: 9)
        Extrude(.rectangle(width: 0.7, depth: 0.5, corner: 0.1), height: 0.6, bevel: 0.05, rounded: 9, fillet: fillet, at: [0.4, 0.23, 0.37], operation: op)
      }.mesh()
    }
    for op in [BooleanOperation.union, .subtract] {
      let (sharp, round) = (try pair(nil, op), try pair(0.04, op))
      XCTAssertEqual(leaks(sharp), 0, "\(op)")
      XCTAssertEqual(leaks(round), 0, "\(op)")
      XCTAssertGreaterThan(round.positions.count, sharp.positions.count + 300)
    }
    // Solids that do not touch stay apart, and a radius that slides to zero is a sharp edge.
    let apart = try Geometry {
      Extrude(.circle(radius: 0.4), height: 1, rounded: 9)
      Extrude(.circle(radius: 0.4), height: 1, rounded: 9, fillet: 0.1, at: [0.9, 0, 0])
    }.mesh()
    XCTAssertEqual(volume(apart), 2 * .pi * 0.16, accuracy: 0.01)
    let slider = MetalGraphicsRendering.Dimension("Fillet", 0.1, in: 0...0.2)
    let g = Geometry {
      Extrude(.circle(radius: 1), height: 1, rounded: 9)
      Extrude(.circle(radius: 0.5), height: 2, rounded: 9, fillet: slider)
    }
    XCTAssertGreaterThan(try volume(g.mesh()), try volume(g.mesh(overrides: ["Fillet": 0])) + 0.01)
    XCTAssertEqual(try JSONDecoder().decode(Geometry.self, from: JSONEncoder().encode(g)), g)

    func fails(_ a: Extrude, _ b: Extrude) { XCTAssertThrowsError(try Geometry { a; b }.mesh()) }
    let disc = Extrude(.circle(radius: 0.5), height: 1, rounded: 9)
    fails(Extrude(.circle(radius: 1), height: 0.4), Extrude(.circle(radius: 0.5), height: 1, rounded: 9, fillet: 0.1))
    fails(disc, Extrude(.circle(radius: 0.2), height: 2, rounded: 9, fillet: 0.6, operation: .subtract))
    fails(disc, Extrude(.circle(radius: 0.2), height: 2, rounded: 9, fillet: 0.1, operation: .intersect))
    // A notch in the side: its rim runs over the plate's own edge, which must be as round.
    let notch = Extrude(.circle(radius: 0.2), height: 0.6, rounded: 9, fillet: 0.03, at: [0.5, 0.3, 0], operation: .subtract)
    fails(Extrude(.rectangle(width: 1, depth: 1, corner: 0.1), height: 0.6, rounded: 9), notch)
    XCTAssertEqual(leaks(try Geometry { Extrude(.rectangle(width: 1, depth: 1, corner: 0.1), height: 0.6, bevel: 0.05, rounded: 9); notch }.mesh()), 0)
  }
  /// Shapes saved before the option existed open without it, and shade flat.
  func testASolidWithoutRoundingIsUnchanged() throws {
    let flat = Extrude(.rectangle(width: 1, depth: 1, corner: 0.2), height: 1, bevel: 0.1)
    let json = try JSONEncoder().encode(flat)
    XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("rounded"))
    XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("fillet"))
    XCTAssertEqual(try JSONDecoder().decode(Extrude.self, from: json), flat)
    let mesh = try Geometry { flat }.mesh()
    // Two ends, and three bands of 36 faces: each face has one normal.
    XCTAssertEqual(Set(mesh.normals.map { SIMD3<Int>($0 * 1000) }).count, 2 + 3 * 36)
  }
  func testParametersBevelAndValidation() throws {
    let g = Geometry {
      Extrude(.rectangle(width: 2, depth: 2), height: 2, bevel: MetalGraphicsRendering.Dimension("Trim", 0, in: 0...1))
      for x in [-0.5, 0.5] {
        Extrude(.circle(radius: 0.1), height: 3, at: [x, 0, 0], operation: .subtract)
      }
    }
    XCTAssertLessThan(volume(try g.mesh(overrides: ["Trim": 0.1])), volume(try g.mesh()))
    XCTAssertThrowsError(try g.mesh(overrides: ["Trim": 1]))
    XCTAssertThrowsError(try g.mesh(overrides: ["Trim": Double.nan]))
    XCTAssertThrowsError(try g.mesh(overrides: ["Other": 1]))
    XCTAssertThrowsError(try Geometry {}.mesh())
    XCTAssertThrowsError(
      try Geometry {
        Extrude(.circle(radius: 1), height: 1)
        Extrude(.circle(radius: 1), height: 1, operation: .subtract)
      }.mesh())
  }
}
