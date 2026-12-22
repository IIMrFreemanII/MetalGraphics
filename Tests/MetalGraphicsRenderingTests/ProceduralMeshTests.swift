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
  /// `folds` is the area that a triangle may have facing away from its shading.
  private func volume(
    _ m: SceneMesh, folds: Float = 0, file: StaticString = #filePath, line: UInt = #line
  ) -> Double {
    var sum = 0.0
    for i in stride(from: 0, to: m.indices.count, by: 3) {
      let a = Int(m.indices[i])
      let p = m.positions[a]
      let q = m.positions[Int(m.indices[i + 1])]
      let r = m.positions[Int(m.indices[i + 2])]
      let area = cross(q - p, r - p)
      XCTAssertGreaterThan(dot(area, m.normals[a]), -2 * folds, file: file, line: line)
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
  /// How far a mesh is from a closed one where its gaps are alike on both sides: in a closed one, area
  /// along one axis summed over the place along another cancels out.
  private func twist(_ m: SceneMesh) -> Double {
    var sums = simd_double3x3()
    for i in stride(from: 0, to: m.indices.count, by: 3) {
      let (a, b, c) = (SIMD3<Double>(m.positions[Int(m.indices[i])]), SIMD3<Double>(m.positions[Int(m.indices[i + 1])]), SIMD3<Double>(m.positions[Int(m.indices[i + 2])]))
      let area = cross(b - a, c - a) / 2, middle = (a + b + c) / 3
      sums += simd_double3x3(columns: (area * middle.x, area * middle.y, area * middle.z))
    }
    let rest = sums - simd_double3x3(diagonal: SIMD3(repeating: sums[0][0]))
    return max(length(rest[0]), length(rest[1]), length(rest[2]))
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
    fails(disc, Extrude(.circle(radius: 0.2), height: 2, rounded: 9, fillet: 0.1, operation: .intersect))
    // A notch in the side: its rim runs over the plate's own round edge.
    let notch = Extrude(.circle(radius: 0.2), height: 0.6, rounded: 9, fillet: 0.03, at: [0.5, 0.3, 0], operation: .subtract)
    XCTAssertEqual(leaks(try Geometry { Extrude(.rectangle(width: 1, depth: 1, corner: 0.1), height: 0.6, bevel: 0.05, rounded: 9); notch }.mesh()), 0)
  }
  /// A rounded rim runs over edges sharper than itself, each side as if it went on past the edge.
  func testFilletsCrossSharpEdges() throws {
    typealias Size = MetalGraphicsRendering.Dimension
    let f = 0.05
    func plate(_ corner: Size, _ bevel: Size) -> Extrude {
      Extrude(.rectangle(width: 1, depth: 1, corner: corner), height: 0.6, bevel: bevel, rounded: 9)
    }
    func cut(_ a: Extrude, _ b: (Size?) -> Extrude, _ name: String) throws -> Double {
      let round = try Geometry { a; b(Size(f)) }.mesh(), sharp = try Geometry { a; b(nil) }.mesh()
      XCTAssertLessThan(opening(round), 2e-6, name)
      XCTAssertLessThan(twist(round), 2e-6, name)
      return volume(sharp) - volume(round, folds: 1e-7)
    }
    // A slot through two sides. The ball rolls along its top and around both mouths, where it turns about
    // the slot's lower corners. At the plate's edge the two roundings share a corner.
    let slot = try cut(
      plate(0, 0), { Extrude(.rectangle(width: 0.3, depth: 2), height: 0.4, rounded: 24, fillet: $0, at: [0, 0.3, 0], operation: .subtract) }, "slot")
    let section = f * f * (1 - 4 * sin(.pi / 16))
    let rims = 2 * 1.0 + 2 * (0.2 + 0.2 + 0.3), turns = 4 * .pi / 2 * 0.2234 * f
    XCTAssertEqual(slot, section * (rims + turns) - 4 * f * f * f * (5.0 / 3 - .pi / 2), accuracy: slot * 0.005)

    for (corner, bevel) in [(0.0, 0.0), (0.1, 0), (0.1, 0.02), (0.03, 0.01), (0.0501, 0.0499)] {
      let a = plate(Size(corner), Size(bevel)), name = "corner \(corner) bevel \(bevel)"
      // A notch in a side, a bite out of a corner, and a groove in the middle of a side.
      let notch = try cut(a, { Extrude(.circle(radius: 0.2), height: 0.6, rounded: 9, fillet: $0, at: [0.5, 0.3, 0], operation: .subtract) }, name)
      let bite = try cut(a, { Extrude(.circle(radius: 0.25), height: 0.6, rounded: 9, fillet: $0, at: [0.45, 0.3, 0.4], operation: .subtract) }, name)
      let groove = try cut(a, { Extrude(.rectangle(width: 0.4, depth: 2, corner: 0.1), height: 0.2, bevel: 0.06, rounded: 9, fillet: $0, at: [0.5, 0, 0], operation: .subtract) }, name)
      for removed in [notch, bite, groove] { XCTAssertGreaterThan(removed, 0.2 * section, name) }
    }
    _ = try cut(
      Extrude(.circle(radius: 0.5), height: 0.6, bevel: 0.02, rounded: 12),
      { Extrude(.circle(radius: 0.2), height: 0.6, rounded: 9, fillet: $0, at: [0.5, 0.3, 0], operation: .subtract) }, "disc")

    // Shapes at random. Those with a wall too thin for the ball may be refused, but none comes out open.
    var random = SeededRandom(seed: 11), built = 0
    func any(_ range: ClosedRange<Double>) -> Size { Size(.random(in: range, using: &random)) }
    for i in 0..<30 {
      let a = Extrude(
        i % 5 == 0 ? .circle(radius: 0.5) : .rectangle(width: 1, depth: any(0.6...1), corner: any(0.1...0.28)),
        height: 0.6, bevel: i % 3 == 0 ? 0 : any(0.002...0.09), rounded: 3 + i % 8)
      let profile = i % 2 == 0 ? MetalGraphicsRendering.Profile.circle(radius: any(0.15...0.4))
        : .rectangle(width: any(0.3...0.8), depth: 0.3, corner: any(0.03...0.14))
      let at = SIMD3(any(-0.5...0.5).value, any(-0.3...0.3).value, any(-0.5...0.5).value)
      let b = Extrude(profile, height: any(0.3...1.4), rounded: 3 + i % 8, fillet: any(0.02...0.09), at: at, operation: .subtract)
      do {
        let mesh = try Geometry { a; b }.mesh()
        XCTAssertLessThan(opening(mesh), 1e-5, "\(i)")
        XCTAssertLessThan(twist(mesh), 1e-5, "\(i)")
        built += 1
      } catch StudioError.invalid(let message) { XCTAssertTrue(message.contains("fillet"), message) }
    }
    XCTAssertGreaterThanOrEqual(built, 24)
  }
  /// Rounded rims whose corners stay square meet in creases. The ball rolls along them inside a block,
  /// and turns about them around a pocket or an added block.
  func testFilletsOnBevelledSquareCorners() throws {
    typealias Size = MetalGraphicsRendering.Dimension
    func block(_ bevel: Double) -> Extrude { Extrude(.rectangle(width: 1, depth: 1), height: 0.6, bevel: Size(bevel), rounded: 9) }
    func joined(_ a: Extrude, _ b: (Size?) -> Extrude, _ name: String, leaks check: Bool = false) throws -> Double {
      let round = try Geometry { a; b(0.05) }.mesh(), sharp = try Geometry { a; b(nil) }.mesh()
      XCTAssertLessThan(opening(round), 2e-6, name)
      XCTAssertLessThan(twist(round), 2e-6, name)
      if check { XCTAssertEqual(leaks(round), 0, name) }
      return volume(sharp) - volume(round, folds: 2e-5)
    }
    func pocket(_ bevel: Double) -> (Size?) -> Extrude {
      { Extrude(.rectangle(width: 0.5, depth: 0.5), height: 0.6, bevel: Size(bevel), rounded: 9, fillet: $0, at: [0, 0.3, 0], operation: .subtract) }
    }
    let post: (Size?) -> Extrude = { Extrude(.circle(radius: 0.2), height: 1, rounded: 9, fillet: $0, at: [0, 0.3, 0]) }
    let plain = (try joined(block(0), pocket(0), "pocket"), try joined(block(0), post, "post"))
    // Smaller than the ball, a hair to each side of it, and larger.
    for bevel in [0.02, 0.0499, 0.05, 0.0501, 0.12] {
      let a = block(bevel), name = "bevel \(bevel)"
      // Away from the creases, nothing changes.
      XCTAssertEqual(try joined(a, pocket(bevel), name + " pocket"), plain.0, accuracy: abs(plain.0) * 0.002, name)
      XCTAssertEqual(try joined(a, post, name + " post"), plain.1, accuracy: abs(plain.1) * 0.002, name)
      // A bite out of a corner, a groove in a side, and a hole that leaves a wall too thin for the ball.
      let bite = try joined(a, { Extrude(.circle(radius: 0.25), height: 0.6, rounded: 9, fillet: $0, at: [0.45, 0.3, 0.4], operation: .subtract) }, name + " bite", leaks: bevel == 0.12)
      let groove = try joined(a, { Extrude(.rectangle(width: 0.4, depth: 2, corner: 0.1), height: 0.2, bevel: 0.06, rounded: 9, fillet: $0, at: [0.5, 0, 0], operation: .subtract) }, name + " groove")
      let thin = try joined(a, { Extrude(.circle(radius: 0.25), height: 2, rounded: 9, fillet: $0, at: [0.18, 0, 0.12], operation: .subtract) }, name + " thin")
      for removed in [bite, groove, thin] { XCTAssertGreaterThan(removed, 0.0005, name) }
      // Two blocks, one over the corner of the other.
      let corner = try joined(a, { Extrude(.rectangle(width: 0.6, depth: 0.5), height: 0.5, bevel: Size(bevel), rounded: 9, fillet: $0, at: [0.42, 0.23, 0.31]) }, name + " blocks", leaks: bevel == 0.02)
      XCTAssertLessThan(corner, -0.0005, name)
    }

    // At random, with walls thicker than the ball or none at all. Few are refused, and none comes out open.
    var random = SeededRandom(seed: 21), tried = 0, built = 0
    func any(_ range: ClosedRange<Double>) -> Double { .random(in: range, using: &random) }
    while tried < 30 {
      let f = any(0.02...0.08), bevel = any(0.004...0.2), segments = 3 + tried % 7
      let cut = SIMD3(any(0.1...0.4), any(0.15...0.7), any(0.1...0.4)), at = SIMD3(any(-0.5...0.5), any(-0.3...0.3), any(-0.5...0.5))
      let walls = (0..<3).flatMap { i in [[0.5, 0.3, 0.5][i] - at[i] - cut[i], [0.5, 0.3, 0.5][i] + at[i] - cut[i]] }
      guard walls.allSatisfy({ abs($0) > 1.2 * f }), walls.contains(where: { $0 < 0 }) else { continue }
      tried += 1
      do {
        let mesh = try Geometry {
          Extrude(.rectangle(width: 1, depth: 1), height: 0.6, bevel: Size(bevel), rounded: segments)
          Extrude(.rectangle(width: Size(2 * cut.x), depth: Size(2 * cut.z)), height: Size(2 * cut.y), bevel: Size(min(any(0...0.1), cut.min() - 0.01)), rounded: segments, fillet: Size(f), at: at, operation: tried % 3 == 0 ? .union : .subtract)
        }.mesh()
        XCTAssertLessThan(opening(mesh), 1e-5, "\(tried)")
        XCTAssertLessThan(twist(mesh), 1e-5, "\(tried)")
        built += 1
      } catch StudioError.invalid(let message) { XCTAssertTrue(message.contains("fillet"), message) }
    }
    XCTAssertGreaterThanOrEqual(built, 27)
  }
  /// A ball larger than the wall beside a cut, or than the plate around it, rounds both sides until they
  /// meet. So does one that only just reaches a side.
  func testFilletsBesideThinWallsAndGrazingCuts() throws {
    typealias Size = MetalGraphicsRendering.Dimension
    func build(_ a: Extrude, _ b: Extrude, _ name: String) throws -> SceneMesh {
      let mesh = try Geometry { a; b }.mesh()
      XCTAssertLessThan(opening(mesh), 1e-5, name)
      XCTAssertLessThan(twist(mesh), 1e-5, name)
      XCTAssertTrue(mesh.normals.allSatisfy { abs(length($0) - 1) < 0.001 }, name)
      return mesh
    }
    /// A hole of radius 0.2 through a disc of 0.5. Around the hole, two quarter circles end the disc.
    func disc(height: Double, _ f: Double) throws {
      let mesh = try build(
        Extrude(.circle(radius: 0.5), height: Size(height), rounded: 24),
        Extrude(.circle(radius: 0.2), height: 2, rounded: 24, fillet: Size(f), operation: .subtract), "disc \(height)")
      let steps = 3000, width = 0.3 / Double(steps)
      let volume = (0..<steps).reduce(0.0) { sum, i in
        let d = (Double(i) + 0.5) * width, across = max(f - d, 0)
        return sum + 2 * .pi * (0.2 + d) * width * max(height - 2 * f + 2 * sqrt(f * f - across * across), 0)
      }
      // The curves' chords make it a little smaller.
      XCTAssertEqual(self.volume(mesh, folds: 1e-7), volume, accuracy: volume * 0.015, "disc \(height)")
    }
    try disc(height: 0.06, 0.05)
    try disc(height: 0.1, 0.05)
    try disc(height: 1, 0.6)

    for (corner, bevel) in [(0.0, 0.0), (0.2, 0), (0.2, 0.03), (0, 0.03), (0, 0.12)] {
      let a = Extrude(.rectangle(width: 1, depth: 1, corner: Size(corner)), height: 0.6, bevel: Size(bevel), rounded: 7)
      let name = "corner \(corner) bevel \(bevel)"
      // Walls of 0.03, 0.1 (as thick as the ball) and 0.01, and cuts 0.01 deep.
      let cuts = [
        Extrude(.rectangle(width: 0.5, depth: 0.4), height: 0.6, rounded: 7, fillet: 0.05, at: [0.22, 0.3, 0], operation: .subtract),
        Extrude(.circle(radius: 0.3), height: 2, rounded: 7, fillet: 0.05, at: [0.1, 0, 0], operation: .subtract),
        Extrude(.circle(radius: 0.3), height: 0.4, rounded: 7, fillet: 0.05, at: [0, 0.3, 0.19], operation: .subtract),
        Extrude(.circle(radius: 0.3), height: 0.4, rounded: 7, fillet: 0.05, at: [0.79, 0, 0], operation: .subtract),
        Extrude(.rectangle(width: 0.4, depth: 0.4, corner: 0.1), height: 0.2, bevel: 0.03, rounded: 7, fillet: 0.05, at: [0, 0.39, 0], operation: .subtract),
      ]
      for (i, b) in cuts.enumerated() {
        let mesh = try build(a, b, "\(name) cut \(i)")
        if corner > 0, bevel > 0, i < 2 { XCTAssertEqual(leaks(mesh), 0, "\(name) cut \(i)") }
      }
    }
    // One that only touches from outside changes nothing.
    let block = Extrude(.rectangle(width: 1, depth: 1), height: 0.6, rounded: 7)
    let beside = Extrude(.rectangle(width: 0.4, depth: 0.4), height: 0.4, rounded: 7, fillet: 0.05, at: [0.7, 0, 0], operation: .subtract)
    XCTAssertEqual(try volume(build(block, beside, "beside")), 0.6, accuracy: 1e-5)

    // At random, some thinner than the ball all over. None is refused.
    var random = SeededRandom(seed: 5)
    func any(_ range: ClosedRange<Double>) -> Double { .random(in: range, using: &random) }
    for i in 0..<40 {
      let height = i % 4 == 0 ? any(0.03...0.1) : 0.6, corner = i % 2 == 0 ? 0 : any(0.02...0.4)
      let bevel = i % 3 == 0 ? 0 : any(0.002...0.2), segments = 3 + i % 6
      let half = SIMD3(any(0.1...0.45), any(0.1...0.7), any(0.1...0.45))
      let profile = i % 5 < 2 ? MetalGraphicsRendering.Profile.circle(radius: Size(half.x))
        : .rectangle(width: Size(2 * half.x), depth: Size(2 * half.z))
      let a = Extrude(
        .rectangle(width: 1, depth: 1, corner: Size(corner)), height: Size(height),
        bevel: Size(min(bevel, height / 2 - 0.002, corner > 0 ? corner - 0.002 : 1)), rounded: segments)
      let b = Extrude(
        profile, height: Size(2 * half.y), rounded: segments, fillet: Size(any(0.02...0.08)),
        at: [any(-0.6...0.6), any(-0.4...0.4) * height, any(-0.6...0.6)], operation: .subtract)
      _ = try build(a, b, "\(i)")
    }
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
