@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class SharedFacesTests: XCTestCase {
  typealias Thing = SharedFaces.Thing
  typealias Face = SharedFaces.Face

  private func thing(_ mesh: PolyMesh, _ place: simd_float4x4 = matrix_identity_float4x4, gap: Float = 0.001) -> Thing {
    let drawn = mesh.drawn()
    return Thing(positions: drawn.positions, indices: drawn.indices, place: place, gap: gap)
  }

  private func move(_ to: SIMD3<Float>) -> simd_float4x4 {
    var out = matrix_identity_float4x4
    out.columns.3 = SIMD4(to, 1)
    return out
  }

  private func cube(_ at: SIMD3<Float> = .zero, gap: Float = 0.001) -> Thing { thing(box([0.5, 0.5, 0.5]), move(at), gap: gap) }

  private func assertNear(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ accuracy: Float = 1e-5, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(simd_abs(a - b).max(), accuracy, "\(a) is not \(b)", file: file, line: line)
  }

  private func only(_ things: [Thing], file: StaticString = #filePath, line: UInt = #line) throws -> Face {
    let faces = SharedFaces.between(things)
    XCTAssertEqual(faces.count, 1, file: file, line: line)
    return try XCTUnwrap(faces.first, file: file, line: line)
  }

  private func total(_ faces: [Face]) -> Double { faces.reduce(0) { $0 + Double($1.area) } }

  func testTwoCubesFaceToFace() throws {
    let face = try only([cube(), cube([1, 0, 0])])
    XCTAssertEqual(face.one, 0)
    XCTAssertEqual(face.two, 1)
    XCTAssertEqual(face.area, 1, accuracy: 1e-5)
    assertNear(face.middle, [0.5, 0, 0])
    assertNear(face.normal, [1, 0, 0])
    assertNear(face.spread, [0, 1.0 / 12, 1.0 / 12])
    assertNear(face.skew, .zero)
  }

  func testMovedByHalf() throws {
    let face = try only([cube(), cube([1, 0.5, 0])])
    XCTAssertEqual(face.area, 0.5, accuracy: 1e-5)
    assertNear(face.middle, [0.5, 0.25, 0])
    // 1 wide along z and half as high.
    assertNear(face.spread, [0, 1.0 / 96, 1.0 / 24])
    assertNear(face.skew, .zero)
  }

  func testTurnedAboutTheNormal() throws {
    let turn = simd_float4x4(simd_quatf(angle: .pi / 4, axis: [1, 0, 0]))
    let face = try only([cube(), thing(box([0.5, 0.5, 0.5]), move([1, 0, 0]) * turn)])
    XCTAssertEqual(face.area, 2 * (Float(2).squareRoot() - 1), accuracy: 1e-5)
    assertNear(face.middle, [0.5, 0, 0])
    assertNear(face.normal, [1, 0, 0])
  }

  func testTheGap() throws {
    let apart = try only([cube(gap: 0.012), cube([1.01, 0, 0], gap: 0.012)])
    XCTAssertEqual(apart.area, 1, accuracy: 1e-5)
    assertNear(apart.middle, [0.505, 0, 0])
    XCTAssertEqual(SharedFaces.between([cube(gap: 0.012), cube([1.01, 0, 0], gap: 0.005)]), [])
    XCTAssertEqual(SharedFaces.between([cube(gap: 0.005), cube([1.01, 0, 0], gap: 0.012)]), [])
    let inside = try only([cube(gap: 0.002), cube([0.999, 0, 0], gap: 0.002)])
    XCTAssertEqual(inside.area, 1, accuracy: 1e-5)
    assertNear(inside.middle, [0.4995, 0, 0])
  }

  func testAnEdgeOrACornerIsNothing() {
    XCTAssertEqual(SharedFaces.between([cube(), cube([1, 1, 0])]), [])
    XCTAssertEqual(SharedFaces.between([cube(), cube([1, 1, 1])]), [])
  }

  func testAMirroredThing() throws {
    var mirror = move([1, 0.5, 0])
    mirror.columns.0.x = -1
    let plain = try only([cube(), cube([1, 0.5, 0])])
    let face = try only([cube(), thing(box([0.5, 0.5, 0.5]), mirror)])
    XCTAssertEqual(face.area, plain.area, accuracy: 1e-6)
    assertNear(face.middle, plain.middle, 1e-6)
    assertNear(face.normal, plain.normal, 1e-6)
    assertNear(face.spread, plain.spread, 1e-6)
    assertNear(face.skew, plain.skew, 1e-6)
  }

  func testTheOtherWayRound() {
    let things = [cube(), cube([1, 0.3, 0.1]), cube([0.2, 1, 0]), cube([1.1, 1.3, 0.4])]
    let faces = SharedFaces.between(things), back = SharedFaces.between(things.reversed())
    XCTAssertGreaterThan(faces.count, 2)
    XCTAssertEqual(back.count, faces.count)
    for face in faces {
      guard let other = back.first(where: { $0.one == things.count - 1 - face.two && $0.two == things.count - 1 - face.one }) else { return XCTFail("\(face) is missing") }
      XCTAssertEqual(other.area, face.area, accuracy: 1e-6 * face.area)
      assertNear(other.normal, -face.normal)
      assertNear(other.middle, face.middle)
      assertNear(other.spread, face.spread)
      assertNear(other.skew, face.skew)
    }
    XCTAssertEqual(faces.map { $0.one * 100 + $0.two }, faces.map { $0.one * 100 + $0.two }.sorted())
  }

  private func broken(_ pieces: Int, rough: Double) throws -> PolyMesh {
    let settings: [String: WiredValue] = ["pieces": .number(Double(pieces)), "rough": .number(rough)]
    return try OperationKind.fracture.perform(input(.fracture, settings, box([0.5, 0.5, 0.5], 4)), marks: ["inside"])
  }

  func testTheWallsOfABrokenCube() throws {
    for rough in [0, 0.5] {
      let out = try broken(40, rough: rough)
      let inside = try XCTUnwrap(out.groups.first { $0.key.hasSuffix("inside") }?.value)
      var area = 0.0
      for f in 0..<out.faceCount where inside.members[f] {
        for t in out.triangles(of: f) {
          let p = (0..<3).map { SIMD3<Double>(out.positions[Int(out.corners[t[$0]])]) }
          area += simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
        }
      }
      let pieces = out.pieces()
      XCTAssertEqual(pieces.count, 40)
      let faces = SharedFaces.between(pieces.map { thing($0) })
      // Each wall lies on two pieces.
      XCTAssertEqual(total(faces), area / 2, accuracy: 0.01 * area / 2, "roughness \(rough)")
      var reached: Set<Int> = [0], more = true
      while more {
        more = false
        for face in faces where reached.contains(face.one) != reached.contains(face.two) {
          reached.formUnion([face.one, face.two])
          more = true
        }
      }
      XCTAssertEqual(reached.count, pieces.count, "they fall apart with roughness \(rough)")
    }
  }

  /// Bricks of 0.25 × 0.065 × 0.12 m, every second row moved by half a brick.
  private func wall(_ across: Int, _ up: Int) -> [Thing] {
    let brick = thing(box([0.125, 0.0325, 0.06]))
    return (0..<up).flatMap { row in
      (0..<across).map { column in
        var out = brick
        out.place = move([Float(column) * 0.25 + (row % 2 == 0 ? 0 : 0.125), Float(row) * 0.065, 0])
        return out
      }
    }
  }

  func testAWallOfBricks() {
    let across = 25, up = 20, faces = SharedFaces.between(wall(across, up))
    // Side by side in a row; between two rows each brick is on two, but for the one at the end.
    let sideways = (across - 1) * up, between = (2 * across - 1) * (up - 1)
    XCTAssertEqual(faces.count, sideways + between)
    let area = Double(sideways) * 0.065 * 0.12 + Double(between) * 0.125 * 0.12
    XCTAssertEqual(total(faces), area, accuracy: 1e-4 * area)
  }

  func testABrickOnWideGround() throws {
    let ground = Thing(positions: [[-1000, 0, -1000], [-1000, 0, 1000], [1000, 0, 1000], [1000, 0, -1000]], indices: [0, 1, 2, 0, 2, 3])
    let face = try only([ground, thing(box([0.125, 0.0325, 0.06]), move([300, 0.0325, 0]))])
    XCTAssertEqual(face.area, 0.25 * 0.12, accuracy: 1e-4 * 0.25 * 0.12)
    assertNear(face.middle, [300, 0, 0], 1e-4)
    assertNear(face.normal, [0, 1, 0], 1e-6)
  }

  func testTheSameTwice() {
    let things = wall(8, 6)
    XCTAssertEqual(SharedFaces.between(things), SharedFaces.between(things))
  }

  /// A round of `sides` flat sides from radius `inner` to `outer`, `height` high about y = 0; without an inner radius it is full.
  private func round(_ sides: Int, _ inner: Float, _ outer: Float, _ height: Float) -> Thing {
    var positions = [SIMD3<Float>](), indices = [UInt32]()
    // Around the outline of its cross section: bottom inside, bottom outside, top outside, top inside.
    let outline: [(Float, Float)] = [(inner, -height / 2), (outer, -height / 2), (outer, height / 2), (inner, height / 2)]
    for k in 0..<sides {
      let angle = Float(k) / Float(sides) * 2 * .pi
      for (radius, y) in outline { positions.append([radius * cos(angle), y, radius * sin(angle)]) }
    }
    for k in 0..<sides {
      for e in 0..<4 {
        let a = UInt32(k * 4 + e), b = UInt32(k * 4 + (e + 1) % 4), c = UInt32((k + 1) % sides * 4 + (e + 1) % 4), d = UInt32((k + 1) % sides * 4 + e)
        indices += [a, b, c, a, c, d]
      }
    }
    return Thing(positions: positions, indices: indices)
  }

  func testARingAroundAPeg() throws {
    let sides = 48, peg = round(sides, 0, 0.1, 0.3), ring = round(sides, 0.1, 0.2, 0.05)
    let face = try only([peg, ring])
    let area = Float(sides) * 2 * 0.1 * sin(.pi / Float(sides)) * 0.05
    XCTAssertEqual(face.area, area, accuracy: 0.02 * area)
    XCTAssertLessThan(simd_length(face.normal), 0.01)
    assertNear(face.middle, .zero)
  }

  func testNothingToShare() {
    XCTAssertEqual(SharedFaces.between([]), [])
    XCTAssertEqual(SharedFaces.between([cube()]), [])
    let none = Thing(positions: [], indices: [])
    XCTAssertEqual(SharedFaces.between([none, none]), [])
    XCTAssertEqual(SharedFaces.between([cube(), none]), [])
    // Numbers that are not finite, and indices that lead nowhere.
    var lost = cube([1, 0, 0])
    lost.positions[0].x = .nan
    XCTAssertEqual(SharedFaces.between([cube(), lost]), [])
    XCTAssertEqual(SharedFaces.between([cube(), cube([.infinity, 0, 0])]), [])
    XCTAssertEqual(SharedFaces.between([cube(), cube([1, 0, 0], gap: .nan)]), [])
    var beyond = cube([1, 0, 0])
    beyond.indices += [0, 1, 1000, 2]
    XCTAssertEqual(SharedFaces.between([cube(), beyond]).count, 1)
  }

  func testSeveralPlacesAreOneFace() throws {
    let two = box([0.5, 0.5, 0.5]).joined(box([0.5, 0.5, 0.5]).moved([0, 2, 0]), by: 7)
    let face = try only([thing(two), thing(two, move([1, 0, 0]))])
    XCTAssertEqual(face.area, 2, accuracy: 1e-5)
    assertNear(face.middle, [0.5, 1, 0])
  }

  /// Reports how long it takes; the times depend on the machine and on what else it does.
  func testHowLongItTakes() throws {
    func measure(_ name: String, _ things: [Thing]) {
      var best = Double.infinity, faces = 0
      for _ in 0..<5 {
        let start = ContinuousClock.now
        faces = SharedFaces.between(things).count
        let took = (ContinuousClock.now - start).components
        best = min(best, Double(took.seconds) * 1000 + Double(took.attoseconds) * 1e-15)
      }
      let triangles = things.reduce(0) { $0 + $1.indices.count / 3 }
      print("SharedFaces, \(name): \(String(format: "%.1f", best)) ms, \(things.count) things, \(triangles) triangles, \(faces) faces")
    }
    measure("wall of 500 bricks", wall(25, 20))
    measure("wall of 10,000 bricks", wall(100, 100))
    for rough in [0, 0.5] { measure("cube in 400 pieces, roughness \(rough)", try broken(400, rough: rough).pieces().map { thing($0) }) }
  }
}

private extension PolyMesh {
  func moved(_ by: SIMD3<Float>) -> PolyMesh {
    PolyMesh(points: positions.map { $0 + by }, faces: (0..<faceCount).map { face($0).map { Int(corners[$0]) } })
  }
}
