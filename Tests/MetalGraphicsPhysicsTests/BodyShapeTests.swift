#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Things with holes and hollows among others: what stands and what moves by itself is met by its triangles, what is loose by the distances around it (Shaders/Exact.metal). There is no twin of
/// these kernels in Swift. What they do is checked by where things come to rest, by what formulas say, and against the same scenes of planes and boxes.
final class BodyShapeTests: XCTestCase {
  private func body(_ shape: RigidShape, _ at: V, _ mass: Float = 1, turned: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), _ change: (inout RigidSettings) -> Void = { _ in }) -> RigidBody {
    Scenes.body(shape, at, mass, turned: turned, change)
  }
  /// How deep any of them ever lies in another, in metres.
  private func deepest(_ world: BodyWorld, _ ticks: some Sequence<Int>) throws -> Float { try ticks.reduce(0) { max($0, try world.evaluate(at: $1).penetration) } }
  /// The corners of a box of which two are cut off.
  private let stone: RigidShape = .convex([[-0.1, -0.05, -0.08], [0.1, -0.05, -0.08], [-0.1, -0.05, 0.08], [0.1, -0.05, 0.08], [-0.1, 0.05, -0.08], [0.1, 0.05, -0.08], [-0.1, 0.05, 0.03], [-0.05, 0.05, 0.08], [0.1, 0.05, 0.08]])
  private let upright = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])

  // MARK: triangles

  /// A ball let go beside the middle of a bowl comes to rest at its lowest place.
  func testABallInABowl() throws {
    let bowl = Form.bowl(0.15, 0.01, 32, 64), ball: Float = 0.03
    let world = try world([try bowl.body(), body(.sphere(ball), [0.08, 0.08, 0.02], 0.2)], duration: 4800)
    let rest = try world.body(1, at: 4800)
    XCTAssertLessThan(length(rest.velocity), 1e-3)
    XCTAssertLessThan(length(SIMD2(rest.position.x, rest.position.z)), 0.002)
    XCTAssertEqual(rest.position.y, ball, accuracy: 0.002)
    XCTAssertLessThan(try deepest(world, stride(from: 1, through: 4800, by: 60)), 0.001)
  }

  /// What slides or rolls over a floor of many triangles goes as it does over one of a single plane: it does not catch on the edges between them.
  func testNothingCatchesOnAFloorOfTriangles() throws {
    for (name, shape, height) in [("a crate", RigidShape.box(half: [0.1, 0.05, 0.08]), Float(0.05)), ("a ball", .sphere(0.05), 0.05), ("a stone", stone, 0.05), ("a capsule", .capsule(radius: 0.04, halfLength: 0.08), 0.04)] {
      func slide(_ floor: RigidBody) throws -> [RigidPose] {
        let isRound = name == "a capsule"
        let world = try world([floor, body(shape, [-1, height + 0.0005, 0.013], turned: isRound ? simd_quatf(angle: .pi / 2, axis: [1, 0, 0]) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) {
          $0.velocity = [3, 0, 0.4]; $0.friction = 0.2
        }], duration: 240)
        return try stride(from: 20, through: 240, by: 20).map { try world.body(1, at: $0) }
      }
      let plane = try slide(body(.plane, .zero, 0) { $0.friction = 0.2 }), many = try slide(try Form.sheet(8, 80).body { $0.friction = 0.2 })
      for (k, (a, b)) in zip(plane, many).enumerated() {
        XCTAssertLessThan(distance(a.position, b.position), 0.01, "\(name) \(k): \(a.position) \(b.position)")
        XCTAssertEqual(a.position.y, b.position.y, accuracy: 0.001, name)
        XCTAssertGreaterThan(abs(dot(a.rotation, b.rotation)), 0.9995, "\(name) \(k)")
      }
    }
  }

  /// Things thrown down stairs stay on them, and none goes into them.
  func testStairs() throws {
    let stairs = Form.stairs(6, 0.3, 0.18, 2)
    var bodies = [body(.plane, [0, -0.18, 0], 0), try stairs.body()]
    for k in 0..<12 {
      let at = V(1.65 - 0.02 * Float(k % 3), 1.2 + 0.25 * Float(k / 4), -0.6 + 0.4 * Float(k % 4)), turn = simd_quatf(angle: 0.3 * Float(k), axis: normalize([1, 2, Float(k % 3)]))
      bodies.append(body([.sphere(0.08), .box(half: [0.1, 0.06, 0.08]), stone, .capsule(radius: 0.05, halfLength: 0.08)][k % 4], at, 1, turned: turn) { $0.velocity = [-1.5, 0, 0] })
    }
    let world = try world(bodies, duration: 960)
    XCTAssertLessThan(try deepest(world, stride(from: 1, through: 960, by: 7)), 0.004)
    let points = stairs.positions
    XCTAssertEqual(points.count, 28)
    for i in 2..<bodies.count {
      let end = try world.body(i, at: 960)
      // Balls roll away over the ground.
      XCTAssertLessThan((i - 2) % 4 == 0 ? abs(end.velocity.y) : length(end.velocity), 0.3, "\(i)")
      XCTAssertGreaterThan(end.position.y, -0.18 + 0.03, "\(i)")
      // The nearest step is beneath it.
      if abs(end.position.z) < 0.95, end.position.x > 0, end.position.x < 1.8 { XCTAssertGreaterThan(stairs.distance(end.position), 0.035, "\(i): \(end.position)") }
    }
  }
}
