@testable import MetalGraphicsPhysics
@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import XCTest
import simd

/// Bodies that are held together until something hits them.
final class RigidBondTests: XCTestCase {
  let floor = RigidBody(shape: .plane, settings: .init(mass: 0))

  func held(_ bodies: [RigidBody], _ strength: Float) -> [RigidBody] {
    let group = UUID()
    return bodies.map { b in
      var b = b
      b.settings.bond = RigidBond(group: group, strength: strength)
      return b
    }
  }
  func boxes(_ at: SIMD3<Float>) -> [RigidBody] {
    (0..<8).map { k in
      RigidBody(shape: .box(half: [0.1, 0.1, 0.1]), position: at + 0.1 * SIMD3(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1), settings: .init(mass: 0.5))
    }
  }

  /// Eight boxes held together do what one box of their size does.
  func testHeldMovesAsOne() throws {
    var one = RigidSettings(mass: 4)
    one.velocity = [1, 0, 0.3]
    one.angular = [2, 1, 3]
    var many = boxes([0, 1.5, 0])
    for i in many.indices {
      many[i].settings.velocity = one.velocity
      many[i].settings.angular = one.angular
    }
    let whole = try RigidWorld([RigidBody(shape: .box(half: [0.2, 0.2, 0.2]), position: [0, 1.5, 0], settings: one)])
    let parts = try RigidWorld(held(many, 1))
    XCTAssertEqual(parts.count, 9)
    let a = try whole.evaluate(at: 120).bodies[0], f = try parts.evaluate(at: 120)
    for (k, b) in f.bodies.prefix(8).enumerated() {
      let at = a.position + a.rotation.act(many[k].position - [0, 1.5, 0])
      XCTAssertLessThan(simd_distance(b.position, at), 2e-3)
      XCTAssertTrue(b.isHeld)
    }
  }

  func testLiesHeldAndBreaksWhenItFalls() throws {
    let lying = try RigidWorld([floor] + held(boxes([0, 0.2, 0]), 0.5))
    let still = try lying.evaluate(at: 720)
    XCTAssertTrue(still.bodies[1...8].allSatisfy(\.isHeld))
    XCTAssertNil(lying.broken(lying.bonds[0]))
    XCTAssertEqual(still.bodies[1].position.y, 0.1, accuracy: 0.002)
    XCTAssertEqual(still.bodies[8].position.y, 0.3, accuracy: 0.002)

    let falling = try RigidWorld([floor] + held(boxes([0, 1.2, 0]), 2))
    try falling.prepare()
    let tick = try XCTUnwrap(falling.broken(falling.bonds[0]))
    XCTAssertEqual(tick, 54, accuracy: 2)   // 1 m: 0.45 s
    XCTAssertTrue(try falling.evaluate(at: tick - 1).bodies[1...8].allSatisfy(\.isHeld))
    XCTAssertFalse(try falling.evaluate(at: tick).bodies[1...8].contains(where: \.isHeld))
    // Falls from 0.1 m less far, and holds.
    let low = try RigidWorld([floor] + held(boxes([0, 0.3, 0]), 2))
    XCTAssertTrue(try low.evaluate(at: 720).bodies[1...8].allSatisfy(\.isHeld))
  }

  /// A vase of 50 pieces, a metre up.
  func vase() throws -> [RigidBody] {
    func made(_ kind: OperationKind, _ settings: [String: WiredValue], _ mesh: PolyMesh) throws -> PolyMesh {
      try kind.perform(OperationInput(GeometryNode(id: kind.rawValue, kind: kind, settings: settings), mesh))
    }
    let line = try PolyMesh.made(.curve, ["points": .numbers([0.001, 0, 0, 0.09, 0.0, 0, 0.14, 0.12, 0, 0.1, 0.27, 0, 0.055, 0.36, 0, 0.08, 0.42, 0])])
    let outside = try made(.revolve, ["segments": .number(48), "caps": .flag(false)], line).welded(within: 0.0015)
    let vase = try made(.shell, ["thickness": .number(0.009)], outside)
    let pieces = try made(.fracture, ["pieces": .number(50)], vase).pieces()
    return pieces.map { p -> RigidBody in
      let box = p.bounds, c = (box.min + box.max) / 2
      return RigidBody(shape: .convex(hull(p.positions.map { $0 - c }, 12)), position: c + [0, 1, 0], settings: .init(mass: Float(2 * p.volume / vase.volume)))
    }
  }
  /// It falls, breaks as it lands, and every piece comes to rest.
  func testAVaseBreaksAndItsPiecesComeToRest() throws {
    let bodies = try vase(), world = try RigidWorld([floor] + held(bodies, 1))
    try world.prepare()
    XCTAssertEqual(try XCTUnwrap(world.broken(world.bonds[0])), 54, accuracy: 2)
    let end = try world.evaluate(at: 720).bodies[1...50]
    XCTAssertTrue(end.allSatisfy { $0.velocity == .zero && $0.angular == .zero }, "still moving")
    XCTAssertTrue(end.allSatisfy { (0..<0.3).contains($0.position.y) }, "through the floor, or in the air")
    XCTAssertGreaterThan(end.map(\.position.x).max()! - end.map(\.position.x).min()!, 0.3)
    // The same again.
    let again = try RigidWorld([floor] + held(bodies, 1)).evaluate(at: 720).bodies[1...50]
    XCTAssertEqual(end.map(\.position), again.map(\.position))
  }

  /// The solver for many bodies has nothing that puts pieces to sleep: they come to rest by themselves, those on five corners too.
  func testTheVaseAmongManyBodies() throws {
    guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    let bodies = try vase(), world = try BodyWorld([floor] + held(bodies, 1), duration: 1440, on: device)
    try world.prepare()
    XCTAssertEqual(try XCTUnwrap(world.broken(world.bonds[0])), 54, accuracy: 2)
    let pieces = try world.evaluate(at: 720).bodies[1...50], later = try world.evaluate(at: 1440).bodies[1...50]
    XCTAssertLessThan(pieces.map { length($0.velocity) }.max()!, 0.002)
    XCTAssertLessThan(zip(pieces, later).map { distance($0.position, $1.position) }.max()!, 0.0005)
    XCTAssertGreaterThan(pieces.map(\.position.y).min()!, 0)
  }

  /// Two groups; a ball breaks the one it hits, and wakes what sleeps.
  func testABallBreaksOnlyWhatItHits() throws {
    var ball = RigidSettings(mass: 3)
    ball.velocity = [8, 0, 0]
    let bodies = [floor, RigidBody(shape: .sphere(0.1), position: [-1.5, 0.3, 0], settings: ball)]
      + held(boxes([0, 0.2, 0]), 0.5) + held(boxes([0, 0.2, 5]), 0.5)
    let world = try RigidWorld(bodies)
    let end = try world.evaluate(at: 240)
    XCTAssertNotNil(world.broken(world.bonds[0]))
    XCTAssertNil(world.broken(world.bonds[1]))
    XCTAssertFalse(end.bodies[2..<10].contains(where: \.isHeld))
    XCTAssertTrue(end.bodies[10..<18].allSatisfy(\.isHeld))
  }

  /// A kick goes to all of them, and breaks them when it is hard enough. What sleeps wakes by one.
  func testKicks() throws {
    var bodies = held(boxes([0, 0.2, 0]), 1)
    bodies[0].settings.impulses = [RigidImpulse(tick: 10, impulse: [0, 2, 0])]   // 0.5 m/s of 4 kg
    XCTAssertTrue(try RigidWorld([floor] + bodies).evaluate(at: 30).bodies[1...8].allSatisfy(\.isHeld))
    bodies[0].settings.impulses = [RigidImpulse(tick: 10, impulse: [0, 6, 0])]
    XCTAssertFalse(try RigidWorld([floor] + bodies).evaluate(at: 30).bodies[1...8].contains(where: \.isHeld))

    bodies = held(boxes([0, 0.5, 0]), 0.2)
    bodies[7].settings.impulses = [RigidImpulse(tick: 600, impulse: [0.5, 1.5, 0])]
    let world = try RigidWorld([floor] + bodies)
    XCTAssertTrue(try world.evaluate(at: 599).bodies[1...8].allSatisfy { $0.velocity == .zero })
    XCTAssertGreaterThan(simd_length(try world.evaluate(at: 610).bodies[8].velocity), 1)
  }

  /// Something that acts on what it finds breaks what is held together, and wakes what sleeps.
  func testWhatActsOnThemWhileTheyLie() throws {
    let world = try RigidWorld([floor] + held(boxes([0, 0.2, 0]), 1))
    func kick(_ tick: Int, _ impulse: SIMD3<Float>) throws {
      try world.control(at: tick, reading: Array(1...8)) { poses in poses.indices.map { ($0 + 1, RigidImpulse(tick: tick, impulse: impulse)) } }
    }
    try kick(20, [0, 0.4, 0])   // each of half a kilogram
    XCTAssertNil(world.broken(world.bonds[0]))
    try kick(60, [0, 1, 0])
    XCTAssertGreaterThan(try world.evaluate(at: 61).bodies[3].velocity.y, 1.5)
    XCTAssertEqual(world.broken(world.bonds[0]), 60)
    XCTAssertTrue(try world.evaluate(at: 599).bodies[1...8].allSatisfy { $0.velocity == .zero })
    try kick(600, [0, 1, 0])
    XCTAssertGreaterThan(try world.evaluate(at: 601).bodies[3].velocity.y, 1.5)
    XCTAssertThrowsError(try world.control(at: 601, reading: [0]) { _ in [(0, RigidImpulse(tick: 601, impulse: [0, 1, 0]))] }, "The floor has no mass.")
  }

  func testWhatIsWrong() throws {
    XCTAssertFalse(RigidSettings.valid(bond: -1))
    XCTAssertTrue(RigidSettings.valid(bond: 2))
    // Old files have none.
    let old = try JSONDecoder().decode(RigidSettings.self, from: JSONEncoder().encode(RigidSettings(mass: 2)))
    XCTAssertNil(old.bond)
    // One alone is no group.
    let world = try RigidWorld([floor] + held(Array(boxes([0, 1, 0]).prefix(1)), 1))
    XCTAssertEqual(world.count, 2)
    XCTAssertEqual(world.bonds, [])
  }

  func hull(_ points: [SIMD3<Float>], _ most: Int) -> [SIMD3<Float>] {
    var out = [SIMD3<Float>]()
    // Ways spread evenly over a ball.
    for k in 0..<most {
      let y = 1 - (2 * Float(k) + 1) / Float(most), r = (1 - y * y).squareRoot(), a = Float(k) * 2.399963
      let way = SIMD3(cos(a) * r, y, sin(a) * r)
      let p = points.max { dot($0, way) < dot($1, way) }!
      if !out.contains(p) { out.append(p) }
    }
    return out
  }
}

private extension RigidSettings {
  static func valid(bond strength: Float) -> Bool {
    var settings = RigidSettings(mass: 1)
    settings.bond = RigidBond(group: UUID(), strength: strength)
    return (try? settings.validate()) != nil
  }
}

final class RigidShapeTests: XCTestCase {
  func testWhatIsTooThinForAHull() {
    let flat: [SIMD3<Float>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]]
    XCTAssertFalse(RigidShape.convex(flat).isSolid)
    XCTAssertFalse(RigidShape.convex(Array(flat.prefix(3))).isSolid)
    XCTAssertTrue(RigidShape.convex(flat + [[0.5, 0.5, 0.01]]).isSolid)
    XCTAssertTrue(RigidShape.sphere(1).isSolid)
  }

  /// A bent shard, thin as a vase's wall: little of it stands out of a hull with sixteen corners.
  func testAHullOfFewCornersFitsAShard() {
    var points = [SIMD3<Float>]()
    for r in [Float(0.131), 0.14] {
      for i in 0...20 {
        for k in 0...20 {
          let turn = 0.5 * (Float(i) / 20 - 0.5), y = 0.09 * (Float(k) / 20 - 0.5)
          points.append([cos(turn) * r - 0.135, y * (1 - 0.4 * abs(turn)), sin(turn) * r])
        }
      }
    }
    guard case .convex(let corners) = RigidShape.convex(fitting: points, corners: 16), let hull = try? RigidHull(corners) else { return XCTFail() }
    XCTAssertLessThanOrEqual(corners.count, 16)
    XCTAssertTrue(corners.allSatisfy(points.contains))
    let outside = points.map { p in hull.faces.map { dot($0, SIMD4(p, -1)) }.max()! }.max()!
    XCTAssertLessThan(outside, 0.003)
    XCTAssertEqual(RigidShape.convex(fitting: points, corners: 16), .convex(corners))
    XCTAssertFalse(RigidShape.convex(fitting: points.map { [$0.x, $0.y, 0] }, corners: 16).isSolid)
    XCTAssertFalse(RigidShape.convex(fitting: [], corners: 16).isSolid)
  }
}
