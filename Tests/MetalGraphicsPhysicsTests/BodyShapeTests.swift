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
  /// One of each kind, about as large as a brick.
  private var things: [RigidShape] { [.sphere(0.08), .box(half: [0.1, 0.06, 0.08]), stone, .capsule(radius: 0.05, halfLength: 0.08)] }

  // MARK: triangles

  /// A ball let go beside the middle of a bowl comes to rest at its lowest place, but for 3 mm: what rests is 0.2 mm in, and the lowest ring slopes by only 1.4°, so there it touches the bowl all around.
  func testABallInABowl() throws {
    let bowl = Form.bowl(0.15, 0.01, 32, 64), ball: Float = 0.03
    for start in [V(0.08, 0.08, 0.02), [0.064, 0.08, 0.066], [-0.034, 0.08, -0.053]] {
      let world = try world([try bowl.body(), body(.sphere(ball), start, 0.2)], duration: 3600)
      let rest = try world.body(1, at: 3600)
      XCTAssertLessThan(length(rest.velocity), 1e-3, "\(start)")
      XCTAssertLessThan(length(SIMD2(rest.position.x, rest.position.z)), 0.003, "\(start)")
      XCTAssertEqual(rest.position.y, ball, accuracy: 0.0005, "\(start)")
      XCTAssertLessThan(try deepest(world, stride(from: 1, through: 3600, by: 60)), 0.001, "\(start)")
    }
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

  /// A bowl that is lifted and shaken keeps what is in it.
  func testABowlThatIsCarried() throws {
    let form = Form.bowl(0.15, 0.01, 32, 64), bowl = try form.body()
    guard case .exact(let shape) = bowl.shape else { return XCTFail() }
    // Half a metre up in a second, then twice to and fro by 6 cm: at the ends that pulls to the side as much as half its weight.
    func at(_ tick: Int) -> V {
      let t = Float(tick) / 120, up = min(1, t), s = min(max(t - 1, 0), 2)
      return [0.03 * (1 - cos(2 * .pi * s)), 0.5 * up * up * (3 - 2 * up), 0]
    }
    let balls = [V(0, 0.035, 0), V(0.05, 0.06, 0.02), V(-0.05, 0.07, 0), V(0, 0.08, 0.06), V(0.01, 0.1, -0.05)]
    let world = try world([Scenes.floor] + balls.map { body(.sphere(0.03), $0, 0.2) } + [bowl], duration: 960, ways: [{ BodyPlace(shape.body(at($0)).position) }])
    for tick in stride(from: 5, through: 960, by: 5) {
      let f = try world.evaluate(at: tick), low = at(tick)
      XCTAssertLessThan(f.penetration, 0.002, "\(tick)")
      for i in 1...5 { XCTAssertLessThan(distance(f.bodies[i].position, low + [0, 0.15, 0]), 0.15 - 0.03 + 0.002, "\(i) at \(tick)") }
    }
    for i in 1...5 { XCTAssertLessThan(length(try world.body(i, at: 960).velocity), 0.05, "\(i)") }
  }
  /// What is thrown at 60 m/s stops at a sheet, from above, from below and aslant, and at a plate of 8 mm.
  func testNothingGoesThrough() throws {
    let sheet = try Form.sheet(6, 24).body(), plate = try Form.box([3, 0.004, 3]).body()
    for (name, wall, half) in [("a sheet", sheet, Float(0)), ("a plate", plate, 0.004)] {
      // The capsule that comes down on one end turns by more than half a turn a tick from there: its other end may be in for that long, but not its middle.
      for (what, shape, reach) in [("a ball", RigidShape.sphere(0.03), Float(0.03)), ("a crate", .box(half: [0.05, 0.03, 0.04]), 0.03), ("a stone", stone, 0.05), ("a capsule", .capsule(radius: 0.02, halfLength: 0.05), 0.008)] {
        for side: Float in [1, -1] {
          for (way, turn) in [(V(0, -60, 0), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)), (V(20, -56, 3), simd_quatf(angle: 0.7, axis: normalize([1, 2, 3])))] {
            let start = body(shape, V(-0.3, 1.37, 0.011) * [1, side, 1], 0.5, turned: turn) { $0.velocity = way * V(1, side, 1) }
            let world = try self.world([wall, start], gravity: [0, -9.81 * side, 0], duration: 60)
            for tick in 1...60 {
              let p = try world.body(1, at: tick).position
              // What is thrown aslant slides off over its edge in the end.
              if max(abs(p.x), abs(p.z)) < 2.9 { XCTAssertGreaterThan(p.y * side, half + reach - 0.004, "\(what) at \(name), \(way), \(side), \(tick)") }
            }
            if way.x == 0 { XCTAssertLessThan(try world.body(1, at: 60).position.y * side, 0.5, "\(what) at \(name), \(side)") }
          }
        }
      }
    }
  }
  /// What falls on hilly ground lies on it.
  func testHills() throws {
    func height(_ x: Float, _ z: Float) -> Float { 0.25 * sin(1.7 * x) * cos(1.3 * z) + 0.03 * sin(9 * x + 4 * z) }
    let form = Form.sheet(8, 100, height)
    var bodies = [try form.body()]
    for k in 0..<100 {
      let at = V(-2.7 + 0.6 * Float(k % 10), 0.6 + 0.1 * Float(k % 3), -2.7 + 0.6 * Float(k / 10)), turn = simd_quatf(angle: Float(k), axis: normalize([1, 2, Float(k % 3)]))
      bodies.append(body(things[k % 4], at, 2, turned: turn) { $0.rolling = 0.1 })
    }
    let world = try world(bodies, duration: 960), end = try world.evaluate(at: 960)
    XCTAssertLessThan(try deepest(world, 720...960), 0.002)
    for (k, b) in end.bodies.enumerated().dropFirst() where max(abs(b.position.x), abs(b.position.z)) < 3.9 {
      // Its middle is as far above the ground as its thinnest side at least; what lies in a dip touches it at its ends.
      XCTAssertGreaterThan(form.distance(b.position), [0.08, 0.06, 0.05, 0.05][(k - 1) % 4] - 0.003, "\(k): \(b.position)")
      XCTAssertLessThan(length(b.velocity), 0.05, "\(k)")
    }
  }
  /// What a pair has to look at is counted, and when there is no room for it the ticks are given again with more.
  func testRoomForPartsGrows() throws {
    var bodies = [try Form.sheet(3, 300).body()]
    for k in 0..<9 { bodies.append(body(.box(half: [0.45, 0.1, 0.45]), [Float(k % 3) - 1, 0.1, Float(k / 3) - 1], 50)) }
    let world = try world(bodies, duration: 24), end = try world.evaluate(at: 24), n = world.numbers(at: 24)
    XCTAssertGreaterThan(n.parts, 1024 + 4 * 9)
    XCTAssertEqual(end.points, 9 * 4)
    for b in end.bodies.dropFirst() { XCTAssertEqual(b.position.y, 0.1, accuracy: 0.0005) }
  }
  /// The same bits however one gets to a tick.
  func testTheSameHoweverOneGetsThere() throws {
    var bodies = [try Form.stairs(6, 0.3, 0.18, 2).body(), body(.plane, [0, -0.18, 0], 0)]
    for k in 0..<24 {
      let at = V(1.6 - 0.1 * Float(k % 3), 1.2 + 0.2 * Float(k / 6), -0.75 + 0.3 * Float(k % 6))
      bodies.append(body(things[k % 4], at, 1) { $0.velocity = [-1.5, 0, 0] })
    }
    let straight = try world(bodies, duration: 480), end = try straight.bits(at: 480), other = try world(bodies, duration: 480)
    for tick in 0...130 { _ = try other.poseBuffer(at: tick) }
    XCTAssertEqual(try other.bits(at: 77), try straight.bits(at: 77))
    XCTAssertEqual(try other.bits(at: 480), end)
    XCTAssertEqual(try other.bits(at: 130), try straight.bits(at: 130))
  }

  /// Things thrown down stairs stay on them, and none goes into them.
  func testStairs() throws {
    let stairs = Form.stairs(6, 0.3, 0.18, 2)
    var bodies = [body(.plane, [0, -0.18, 0], 0), try stairs.body()]
    for k in 0..<12 {
      let at = V(1.65 - 0.02 * Float(k % 3), 1.2 + 0.25 * Float(k / 4), -0.6 + 0.4 * Float(k % 4)), turn = simd_quatf(angle: 0.3 * Float(k), axis: normalize([1, 2, Float(k % 3)]))
      bodies.append(body(things[k % 4], at, 1, turned: turn) { $0.velocity = [-1.5, 0, 0] })
    }
    let world = try world(bodies, duration: 960)
    // What falls on something that the stairs stop in the same tick is into it for a part of that: they meet at up to 5 m/s.
    XCTAssertLessThan(try deepest(world, 1...960), 0.01)
    XCTAssertLessThan(try deepest(world, 720...960), 0.001)
    let points = stairs.positions
    XCTAssertEqual(points.count, 28)
    for i in 2..<bodies.count {
      let end = try world.body(i, at: 960)
      // What is round rolls away over the ground.
      XCTAssertLessThan((i - 2) % 4 == 0 || (i - 2) % 4 == 3 ? abs(end.velocity.y) : length(end.velocity), 0.3, "\(i)")
      XCTAssertGreaterThan(end.position.y, -0.18 + 0.03, "\(i)")
      // The nearest step is beneath it.
      if abs(end.position.z) < 0.95, end.position.x > 0, end.position.x < 1.8 { XCTAssertGreaterThan(stairs.distance(end.position), 0.035, "\(i): \(end.position)") }
    }
  }
}
