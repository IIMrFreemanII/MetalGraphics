import MetalGraphicsSimulation
import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Solid bodies on the GPU, alone and in heaps (docs/Physics.md ▸ Many bodies).
final class BodyWorldTests: XCTestCase {
  private let cube: RigidShape = .box(half: [0.1, 0.1, 0.1])

  // MARK: against what is known

  func testATowerStands() throws {
    let world = try world(Scenes.stack(10), duration: 1200)
    let end = try world.evaluate(at: 1200)
    for (k, b) in end.bodies.dropFirst().enumerated() {
      XCTAssertEqual(b.position.y, 0.1 + 0.2 * Float(k), accuracy: 0.01)
      XCTAssertLessThan(length(b.velocity), 0.01)
    }
    let some = end.places(3..<6)
    XCTAssertEqual(some.middles, end.bodies[3..<6].map { SIMD4($0.position, 1) })
    XCTAssertEqual(some.turns, end.bodies[3..<6].map(\.rotation.vector))
  }
  /// Boxes that stand crooked on each other touch in eight points. A stack of them stops too, and stays as it is (docs/Physics.md ▸ What holds a stack still).
  func testCrookedStacksStop() throws {
    let cube = V(repeating: 0.1), brick = V(0.125, 0.0325, 0.06), tall = V(0.05, 0.15, 0.05)
    for (name, half, many, turn) in [("cubes", cube, 3, Float(0.1)), ("cubes", cube, 3, 0.785), ("cubes", cube, 6, 0.1), ("cubes", cube, 8, 0.3), ("bricks", brick, 3, 0.1), ("bricks", brick, 8, 0.1), ("tall ones", tall, 4, 0.3)] {
      let world = try self.world([Scenes.floor] + (0..<many).map { k in
        Scenes.body(.box(half: half), [0.004 * Float(k % 3), half.y * Float(2 * k + 1), 0], 4, turned: simd_quatf(angle: turn * Float(k), axis: [0, 1, 0]))
      }, duration: 1440)
      let one = try world.evaluate(at: 1200), end = try world.evaluate(at: 1440)
      for k in 1...many {
        XCTAssertLessThan(length(end.bodies[k].velocity), 0.002, "\(many) \(name) turned by \(turn), \(k)")
        XCTAssertLessThan(distance(one.bodies[k].position, end.bodies[k].position), 0.0005, "\(many) \(name) turned by \(turn), \(k)")
        XCTAssertEqual(end.bodies[k].position.y, half.y * Float(2 * k - 1), accuracy: 0.0005 * Float(k), "\(many) \(name) turned by \(turn), \(k)")
      }
    }
  }
  func testHeavyOnLight() throws {
    let end = try world(Scenes.stack(10) { $0 == 9 ? 800 : 8 }, duration: 1200, steps: 8).evaluate(at: 1200)
    for (k, b) in end.bodies.dropFirst().enumerated() { XCTAssertEqual(b.position.y, 0.1 + 0.2 * Float(k), accuracy: 0.02) }
  }
  /// A box slides down a slope as far as the formula says, or not at all.
  func testSlopes() throws {
    for degrees in [Float(25), 35, 45] {
      let a = degrees * .pi / 180, slides = max(0, 9.81 * (sin(a) - 0.6 * cos(a)))
      let end = try world(Scenes.stack(1, tilt: 0), gravity: [9.81 * sin(a), -9.81 * cos(a), 0]).body(1, at: 240)
      XCTAssertEqual(end.position.x, 0.5 * slides * 4, accuracy: 0.001 + 0.01 * 0.5 * slides * 4, "\(degrees)°")
      XCTAssertEqual(end.velocity.x, slides * 2, accuracy: 0.001 + 0.01 * slides * 2, "\(degrees)°")
    }
  }
  func testAHeap() throws {
    let world = try world(Scenes.heap(4000, side: 16))
    let end = try world.evaluate(at: 720), n = world.numbers(at: 720)
    XCTAssertGreaterThan(end.bodies.dropFirst().map(\.position.y).reduce(0, +) / 4000, 1.1, "It has sunk into itself.")
    XCTAssertTrue(end.bodies.dropFirst().allSatisfy { $0.position.y > 0.09 })
    XCTAssertLessThan(Float(n.sunk), 0.01 * Float(n.points), "Too many are more than 2 mm deep.")
    XCTAssertGreaterThan(Float(n.known), 0.99 * Float(n.points), "Points are not known again.")
    XCTAssertEqual(n.left, 0)
  }

  // MARK: shapes

  /// Every shape lies on the ground and on another as high as it is.
  func testShapesLieWhereTheyShould() throws {
    let lying = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
    let wedge: [V] = [[-0.2, -0.1, -0.2], [0.2, -0.1, -0.2], [0.2, -0.1, 0.2], [-0.2, -0.1, 0.2], [-0.1, 0.1, -0.1], [0.1, 0.1, -0.1], [0.1, 0.1, 0.1], [-0.1, 0.1, 0.1]]
    let things: [(RigidShape, simd_quatf, Float)] = [(.sphere(0.1), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), 0.1), (.capsule(radius: 0.05, halfLength: 0.1), lying, 0.05), (cube, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), 0.1),
                                                     (.convex(wedge), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), 0.1)]
    var bodies = [Scenes.floor], heights = [Float]()
    for (k, (shape, turned, high)) in things.enumerated() {
      let x = Float(k) * 2
      bodies.append(Scenes.body(shape, [x, high + 0.02, 0], turned: turned))
      heights.append(high)
      // On something that stands, on something that is loose, and on a hull that is a box.
      bodies.append(Scenes.body(.box(half: [0.4, 0.2, 0.4]), [x, 0.2, 2], 0))
      bodies.append(Scenes.body(shape, [x + 0.05, 0.4 + high + 0.02, 2.05], turned: turned))
      heights += [0.2, 0.4 + high]
      bodies.append(Scenes.body(.box(half: [0.4, 0.2, 0.4]), [x, 0.2, 4], 50))
      bodies.append(Scenes.body(shape, [x, 0.4 + high + 0.02, 4], turned: turned))
      heights += [0.2, 0.4 + high]
      bodies.append(Scenes.body(.convex((0..<8).map { V($0 & 1 == 0 ? -0.4 : 0.4, $0 & 2 == 0 ? -0.2 : 0.2, $0 & 4 == 0 ? -0.4 : 0.4) }), [x, 0.2, 6], 50))
      bodies.append(Scenes.body(shape, [x, 0.4 + high + 0.02, 6], turned: turned))
      heights += [0.2, 0.4 + high]
    }
    let end = try world(bodies).evaluate(at: 480)
    for (k, high) in heights.enumerated() {
      XCTAssertEqual(end.bodies[k + 1].position.y, high, accuracy: 0.002, "\(k): \(bodies[k + 1].shape)")
      XCTAssertLessThan(length(end.bodies[k + 1].velocity), 0.01, "\(k): \(bodies[k + 1].shape)")
    }
  }
  /// Boxes that are told as hulls pile up like boxes. How high a heap gets differs by a fifth with how it begins: so three of them.
  func testAHeapOfHulls() throws {
    let corners = (0..<8).map { V($0 & 1 == 0 ? -0.1 : 0.1, $0 & 2 == 0 ? -0.1 : 0.1, $0 & 4 == 0 ? -0.1 : 0.1) }
    func height(_ isHull: (Int) -> Bool) throws -> Float {
      var sum: Float = 0
      for seed in 1...3 {
        let boxes = Scenes.heap(600, side: 8, seed: UInt64(seed)), bodies = boxes.indices.map { k -> RigidBody in
          let b = boxes[k]
          return b.settings.mass == 0 || !isHull(k) ? b : RigidBody(shape: .convex(corners), position: b.position, rotation: b.rotation, settings: b.settings)
        }
        let world = try world(bodies), end = try world.evaluate(at: 480), n = world.numbers(at: 480)
        XCTAssertLessThan(Float(n.sunk), 0.01 * Float(n.points))
        XCTAssertGreaterThan(Float(n.known), 0.98 * Float(n.points))
        XCTAssertTrue(end.bodies.dropFirst().allSatisfy { $0.position.y > 0.09 })
        sum += end.bodies.map(\.position.y).reduce(0, +) / 600
      }
      return sum / 3
    }
    let boxes = try height { _ in false }, hulls = try height { _ in true }, mixed = try height { $0 % 2 == 1 }
    print("MEASURED \(name): \(boxes) m of boxes, \(hulls) m of hulls, \(mixed) m of both")
    XCTAssertEqual(hulls, boxes, accuracy: 0.12 * boxes)
    XCTAssertEqual(mixed, boxes, accuracy: 0.12 * boxes)
  }
  /// Two edges that cross hold each other: a beam lies across the edge of a roof.
  func testEdgesHold() throws {
    let beam: RigidShape = .box(half: [0.5, 0.05, 0.05]), corner = simd_quatf(angle: .pi / 4, axis: [1, 0, 0])
    // Both stand on an edge, one across the other, the lower one fixed.
    let upper = simd_quatf(angle: .pi / 2, axis: [0, 1, 0]) * corner
    for hull in [false, true] {
      let shape = hull ? RigidShape.convex((0..<8).map { V($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.05 : 0.05, $0 & 4 == 0 ? -0.05 : 0.05) }) : beam
      let world = try world([Scenes.body(shape, [0, 1, 0], 0, turned: corner), Scenes.body(shape, [0, 1 + 0.1 * Float(2).squareRoot() + 0.01, 0], turned: upper)])
      XCTAssertEqual(try world.body(1, at: 20).position.y, 1 + 0.1 * Float(2).squareRoot(), accuracy: 0.004, "hull: \(hull)")
    }
  }
  /// What goes farther in a tick than it is thick does not go through a thin wall.
  func testFastThingsStop() throws {
    let wall = Scenes.body(.box(half: [0.005, 1, 1]), [0, 0, 0], 0)
    for shape in [RigidShape.sphere(0.03), cube, .capsule(radius: 0.02, halfLength: 0.1), .convex([[-0.1, -0.1, -0.1], [0.1, -0.1, -0.1], [0, 0.1, 0], [0, -0.1, 0.1]])] {
      let world = try world([wall, Scenes.body(shape, [-3.217, 0, 0]) { $0.velocity = [100, 0, 0]; $0.angular = [3, 5, 7] }], gravity: .zero)
      for tick in 1...30 { XCTAssertLessThan(try world.body(1, at: tick).position.x, 0.02, "\(shape) at \(tick)") }
    }
  }
  /// Something that bounces comes back up as high as its bounce says.
  func testBounce() throws {
    for bounce in [Float(0), 0.5, 0.9] {
      let world = try world([Scenes.floor, Scenes.body(.sphere(0.1), [0, 1.1, 0]) { $0.restitution = bounce }])
      let heights = try (60..<240).map { try world.body(1, at: $0).position.y - 0.1 }
      XCTAssertEqual(heights.max()!, bounce * bounce, accuracy: 0.03, "\(bounce)")
    }
  }
  /// What a push from outside does in one tick, an explosion say, goes where it pushes: a crate that is hit at an edge does not tip to the side of the corner that is solved first.
  func testAPushGoesStraight() throws {
    var bodies = [Scenes.floor]
    for i in 0..<30 {
      let along: Float = 60 + 30 * Float(i % 9), up: Float = 12 * Float(i % 5)
      let lever = V(Float(i % 3 - 1) * 0.25, Float(i % 4) * 0.1 - 0.15, 0)
      bodies.append(Scenes.body(.box(half: V(repeating: 0.25)), [0, 0.25, 3 * Float(i)], 60) { $0.impulses = [RigidImpulse(tick: 6, impulse: [along, up, 0], lever: lever)] })
    }
    let end = Array(try world(bodies).evaluate(at: 30).bodies.dropFirst())
    XCTAssertGreaterThan(end.map { $0.position.x }.max()!, 0.5)
    for (i, b) in end.enumerated() {
      XCTAssertEqual(b.position.z, 3 * Float(i), accuracy: 0.005, "\(i)")
      XCTAssertGreaterThan(b.rotation.act([0, 0, 1]).z, cos(1.5 * .pi / 180), "\(i)")
    }
  }
  /// What water or wind carries in every tick rests as well as by its weight alone, and slides as it should.
  func testHalfCarried() throws {
    for degrees: Float in [0, 10, 20] {
      let a = degrees * .pi / 180, world = try self.world(Scenes.stack(1, tilt: 0), gravity: 9.81 * V(sin(a), -cos(a), 0), duration: 240)
      for tick in 0..<240 { try world.push(at: tick, [(1, [0, 0.5 * 9.81 / 120, 0], .zero)]) }
      let slides = max(0, 9.81 * (sin(a) - 0.6 * (cos(a) - 0.5))), end = try world.body(1, at: 240)
      XCTAssertEqual(end.position.x, 0.5 * slides * 4, accuracy: 0.0005 + 0.01 * 0.5 * slides * 4, "\(degrees)°")
      XCTAssertEqual(end.position.y, 0.1, accuracy: 0.001, "\(degrees)°")
    }
  }
  /// What does not bounce stays down when it has landed, and what comes down flat stays flat, however fast it is.
  func testNothingHops() throws {
    let shapes: [(String, RigidShape, Float)] = [("a cube", .box(half: V(repeating: 0.1)), 0.1), ("a brick", .box(half: [0.125, 0.0325, 0.06]), 0.0325), ("a tall box", .box(half: [0.05, 0.15, 0.05]), 0.15),
                                                 ("a plate", .box(half: [0.4, 0.01, 0.3]), 0.01), ("a hull", .convex([-0.1, 0.1].flatMap { x in [-0.06, 0.06].flatMap { y in [-0.08, 0.08].map { V(x, y, $0) } } }), 0.06)]
    for (name, shape, half) in shapes {
      for fall: Float in [0.05, 0.3, 1, 3, 10] {
        let world = try self.world([Scenes.floor, Scenes.body(shape, [0, half + fall, 0], 8)], duration: 300), all = try (0...300).map { try world.body(1, at: $0) }
        let down = all.firstIndex { $0.position.y < half + 0.001 }!
        XCTAssertLessThan(all[down...].map(\.position.y).max()!, half + 0.001, "\(name) from \(fall) m")
        XCTAssertGreaterThan(all.map { $0.rotation.act([0, 1, 0]).y }.min()!, cos(0.003), "\(name) from \(fall) m")
      }
    }
    // One that comes down on an edge rocks once more, but not farther than a stiff one does (Housner 1963): it falls over onto the other edge, and what is left of its speed lifts its middle by
    // 0.0234 of the height that it fell from.
    for fall: Float in [0.05, 0.3, 1] {
      let box = Scenes.body(.box(half: V(repeating: 0.1)), [0, 0.1 + fall, 0], 8, turned: simd_quatf(angle: 0.02, axis: normalize(V(1, 0, 0.3))))
      let world = try self.world([Scenes.floor, box], duration: 240), heights = try (0...240).map { try world.body(1, at: $0).position.y }
      XCTAssertLessThan(heights[heights.firstIndex { $0 < 0.103 }!...].max()!, 0.103 + 0.0234 * fall, "from \(fall) m")
      XCTAssertEqual(heights.last!, 0.1, accuracy: 0.001, "from \(fall) m")
    }
  }
  /// A thing that is not even around turns as Euler says: around its middle axis it flips over, and loses nothing by it.
  func testATurningPlateFlips() throws {
    let world = try world([Scenes.body(.box(half: [0.2, 0.05, 0.1]), .zero, 3) { $0.angular = [0.01, 0.01, 6] }], gravity: .zero)
    let inertia = V(3 / 3 * (0.0025 + 0.01), 3 / 3 * (0.04 + 0.01), 3 / 3 * (0.04 + 0.0025))
    func energy(_ b: RigidPose) -> Float { let l = b.rotation.inverse.act(b.angular); return dot(l * l, inertia) }
    func held(_ b: RigidPose) -> V { b.rotation.act(b.rotation.inverse.act(b.angular) * inertia) }
    let first = try world.body(0, at: 0)
    var least: Float = 1
    for tick in stride(from: 0, through: 720, by: 10) {
      let b = try world.body(0, at: tick)
      XCTAssertEqual(energy(b), energy(first), accuracy: 0.02 * energy(first), "\(tick)")
      XCTAssertLessThan(length(held(b) - held(first)), 0.02 * length(held(first)), "\(tick)")
      least = min(least, b.rotation.act([0, 0, 1]).z)
    }
    XCTAssertLessThan(least, -0.8, "It never flipped.")
  }
  func testWhoTouchesWhom() throws {
    // By their layers, and what is tiny among what is large.
    let world = try world([Scenes.floor, Scenes.body(cube, [0, 0.1, 0]) { $0.group = 2 }, Scenes.body(cube, [0, 0.6, 0]) { $0.mask = ~2 },
                           Scenes.body(.box(half: [20, 0.5, 20]), [0, 2, 0], 0), Scenes.body(.sphere(0.004), [3, 2.52, 4], 0.001), Scenes.body(.sphere(6), [-8, 8.6, 5], 900)])
    let end = try world.evaluate(at: 480).bodies
    XCTAssertEqual(end[2].position.y, 0.1, accuracy: 0.002)
    XCTAssertEqual(end[4].position.y, 2.504, accuracy: 0.001)
    XCTAssertEqual(end[5].position.y, 8.5, accuracy: 0.002)
  }

  // MARK: along the timeline

  func testTheSameHoweverOneGetsThere() throws {
    let bodies = Scenes.heap(400, side: 6), first = try world(bodies)
    let end = try first.bits(at: 300)
    // Tick by tick.
    let second = try world(bodies)
    for tick in 0...300 { _ = try second.poseBuffer(at: tick) }
    XCTAssertEqual(try second.bits(at: 300), end)
    for tick in [7, 60, 61, 119, 200] { XCTAssertEqual(try first.bits(at: tick), try second.bits(at: tick), "\(tick)") }
    // On, back, and on again.
    let third = try world(bodies)
    try third.prepare()
    XCTAssertEqual(try third.bits(at: 300), end)
    XCTAssertEqual(try third.bits(at: 720), try first.bits(at: 720))
    XCTAssertEqual(try third.bits(at: 0), try first.bits(at: 0))
  }
  /// Whoever draws gets what is there by then, and it is never another way.
  func testAdvanceDoesNotWait() throws {
    let bodies = Scenes.heap(400, side: 6), sure = try world(bodies), world = try world(bodies)
    var seen = [Int]()
    while seen.last != 300 {
      let tick = try world.advance(to: 300, within: 0.002)
      XCTAssertGreaterThanOrEqual(tick, seen.last ?? 0)
      XCTAssertEqual(try world.bits(at: tick), try sure.bits(at: tick), "\(tick)")
      seen.append(tick)
    }
    // It takes longer than 2 ms, so there were pictures on the way.
    XCTAssertGreaterThan(Set(seen).count, 2)
    XCTAssertEqual(try world.advance(to: 300, within: 0), 300)
    // Back it begins with what was kept, and beyond the end is the end.
    let back = try world.advance(to: 90, within: 0)
    XCTAssertTrue((60...90).contains(back), "\(back)")
    XCTAssertEqual(try world.bits(at: back), try sure.bits(at: back))
    XCTAssertEqual(try world.advance(to: 100_000, within: 60), 720)
    XCTAssertEqual(try world.bits(at: 720), try sure.bits(at: 720))
  }
  /// What was kept and what was let go both come back.
  func testALongTimeline() throws {
    let bodies = Scenes.stack(5) + [Scenes.body(.sphere(0.1), [-3, 0.5, 0], 20) { $0.velocity = [4, 0, 0] }], world = try world(bodies, duration: 3000)
    let early = try world.bits(at: 100), late = try world.bits(at: 3000)
    XCTAssertEqual(world.through, 3000)
    XCTAssertEqual(try world.bits(at: 100), early)
    XCTAssertEqual(world.through, 3000)
    XCTAssertEqual(try world.bits(at: 3000), late)
    // A slice that somebody still holds is not written to.
    let held = try world.poseBuffer(at: 100), copy = Data(bytes: held.memory.contents, count: 64 * world.count)
    for tick in stride(from: 3000, through: 0, by: -150) { _ = try world.poseBuffer(at: tick) }
    XCTAssertEqual(Data(bytes: held.memory.contents, count: 64 * world.count), copy)
  }
  /// With too little room a tick is given again, and nobody sees it.
  func testRoomGrows() throws {
    // All in one place, so that there are many more pairs than usual.
    let places: [V] = (0..<300).map { k -> V in
      let x = Float(k % 10), y = Float(3 + k / 100), z = Float(k / 10 % 10)
      return 0.02 * V(x, y, z)
    }
    let bodies = [Scenes.floor] + places.map { Scenes.body(.sphere(0.05), $0) }
    let world = try world(bodies)
    let bits = try world.bits(at: 40)
    XCTAssertGreaterThan(world.retries, 0)
    let again = try self.world(bodies)
    for tick in 0...40 { _ = try again.poseBuffer(at: tick) }
    XCTAssertEqual(try again.bits(at: 40), bits)
  }
  /// When macOS stops the GPU what is lost is worked out again, and comes out the same.
  func testAStopOfTheGPU() throws {
    let bodies = Scenes.heap(100, side: 4), calm = try world(bodies), end = try calm.bits(at: 300)
    for piece in [0, 1, 4, 9] {
      let world = try world(bodies)
      GPUWork.stops.withLock { $0 = [piece] }
      XCTAssertEqual(try world.bits(at: 300), end, "after \(piece)")
      XCTAssertEqual(GPUWork.stops.withLock { $0.count }, 0)
    }
    // Again and again it gives up, and says why.
    let world = try world(bodies)
    GPUWork.stops.withLock { $0 = [2, 0, 0, 0, 0, 0] }
    XCTAssertThrowsError(try world.prepare())
    GPUWork.stops.withLock { $0 = [] }
  }
  func testWhatIsWrong() throws {
    let world = try world([Scenes.floor, Scenes.body(cube, [0, 1, 0])], duration: 100)
    XCTAssertThrowsError(try world.poseBuffer(at: 101))
    XCTAssertThrowsError(try world.poseBuffer(at: -1))
    XCTAssertThrowsError(try world.body(2, at: 0))
    XCTAssertThrowsError(try self.world([Scenes.floor], duration: 0))
    XCTAssertThrowsError(try self.world([Scenes.floor], steps: 5))
    XCTAssertThrowsError(try self.world([]))
    // Away from everything, until its numbers are no good.
    let lost = try self.world([Scenes.body(cube, [999_900, 0, 0]) { $0.velocity = [10_000, 0, 0] }], duration: 720)
    XCTAssertThrowsError(try lost.prepare())
    XCTAssertThrowsError(try lost.poseBuffer(at: 720), "It stays so.")
  }
}
