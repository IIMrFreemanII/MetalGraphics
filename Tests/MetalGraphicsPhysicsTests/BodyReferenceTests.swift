import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Solid bodies on the GPU against the same sums in Swift (`BodyReference`): a compiler that loses a write, a barrier that is missing or a wrong buffer shows as two places.
///
/// But for the heap no scene is on the edge between two outcomes: where one rounding error decides which way something falls, the two would say nothing about each other. Joints that are solved all at once are not
/// in it: `linked: false` is how worlds from before there were such did it, whose bits have to stay.
final class BodyReferenceTests: XCTestCase {
  private let cube: RigidShape = .box(half: [0.1, 0.1, 0.1])

  /// Runs both, and compares the counted numbers of the first tick in which something touches, and every body where it is at the end.
  @discardableResult
  private func together(_ bodies: [RigidBody], gravity: V = [0, -9.81, 0], ticks: Int = 60, steps: Int = 4, within: Float = 1e-4, ways: [(Int) -> BodyPlace] = [], linked: Bool = true,
                        _ each: (BodyReference) -> Void = { _ in }, file: StaticString = #filePath, line: UInt = #line) throws -> (reference: BodyReference, world: BodyWorld) {
    let world = try world(bodies, gravity: gravity, duration: ticks, steps: steps, ways: ways, linked: linked), end = try world.evaluate(at: ticks)
    let start = DispatchTime.now().uptimeNanoseconds
    var reference = BodyReference(try BodyInput(bodies, linked: linked), gravity: gravity, steps: steps), met = false
    for tick in 1...ticks {
      reference.tick(zip(world.driven, ways).map { BodyLead($0, from: $1(tick - 1), to: $1(tick)) })
      each(reference)
      if !met && reference.numbers.rows > 0 {
        met = true
        let n = world.numbers(at: tick)
        var there = BodyReference.Numbers(pairs: Int(n.pairs), rows: Int(n.rows), points: Int(n.points), known: Int(n.known), colors: Int(n.colors), left: Int(n.left))
        (there.deepest, there.error) = (reference.numbers.deepest, reference.numbers.error)
        XCTAssertEqual(reference.numbers, there, "The first contacts, at tick \(tick).", file: file, line: line)
      }
    }
    let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    var far: Float = 0, turned: Float = 0, farthest = 0, mostTurned = 0
    for (i, b) in end.bodies.enumerated() {
      let d = distance(reference.position(i), b.position), q = reference.rotation(i).vector, p = b.rotation.vector
      let angle = 4 * asin(min(1, min(length(q - p), length(q + p)) / 2))
      if !(d <= far) { (far, farthest) = (d, i) }
      if !(angle <= turned) { (turned, mostTurned) = (angle, i) }
    }
    print("MEASURED \(name): \(far * 1000) mm and \(turned) rad apart, \(seconds) s")
    XCTAssertLessThan(far, within, "Body \(farthest) of \(bodies.count) is elsewhere.", file: file, line: line)
    XCTAssertLessThan(turned, 0.002, "Body \(mostTurned) of \(bodies.count) is turned otherwise.", file: file, line: line)
    return (reference, world)
  }

  func testShapesComeToRest() throws {
    let lying = simd_quatf(angle: .pi / 2, axis: [0, 0, 1]), askew = simd_quatf(angle: 0.3, axis: normalize(V(1, 0.4, 0.7)))
    // Three rings of corners, the middle one wider: sixteen of them.
    let points: [V] = (0..<16).map { k in
      let y: Float = k < 5 ? -0.1 : k < 11 ? 0 : 0.1, r: Float = k >= 5 && k < 11 ? 0.14 : 0.1, turn = Float(k) * 2 * .pi / (k < 5 ? 5 : k < 11 ? 6 : 5) + y
      return V(r * cos(turn), y, r * sin(turn))
    }
    let hull = RigidShape.convex(fitting: points, corners: 16)
    guard case .convex(let corners) = hull else { return XCTFail() }
    XCTAssertTrue((12...20).contains(corners.count), "\(corners.count)")
    for linked in [true, false] {
      try together([Scenes.floor, Scenes.body(.sphere(0.1), [0, 0.3, 0]), Scenes.body(.capsule(radius: 0.05, halfLength: 0.1), [1, 0.3, 0]),
                    Scenes.body(.capsule(radius: 0.05, halfLength: 0.1), [2, 0.2, 0], turned: lying), Scenes.body(cube, [3, 0.25, 0]),
                    Scenes.body(cube, [4, 0.3, 0], turned: askew), Scenes.body(hull, [5, 0.3, 0], turned: simd_quatf(angle: 0.15, axis: [1, 0, 0]))], linked: linked)
    }
  }
  /// Rods that come down askew, spinning, on the floor and across each other.
  func testRods() throws {
    func rod(_ at: V, _ lean: Float, _ spin: Float = 0) -> RigidBody {
      Scenes.body(.capsule(radius: 0.04, halfLength: 0.4), at, 2, turned: simd_quatf(angle: lean, axis: [0, 0, 1])) { $0.angular = [0, 0, spin] }
    }
    let across = Scenes.body(.capsule(radius: 0.05, halfLength: 0.5), [6, 0.05, 0], 5, turned: simd_quatf(angle: .pi / 2, axis: [1, 0, 0]))
    let (_, world) = try together([Scenes.floor, rod([0, 0.6, 0], 1), rod([2, 0.7, 0], 1.45), rod([4, 0.6, 0], 0.8, 8), across, rod([6.1, 0.4, 0], 1.5)], within: 5e-4)
    XCTAssertLessThan(try (1...60).map { try world.evaluate(at: $0).penetration }.max()!, 0.002)
  }
  func testAStack() throws { try together(Scenes.stack(5)) }
  func testAStackInEightSteps() throws { try together(Scenes.stack(5), steps: 8) }
  func testAStackInSixteenSteps() throws { try together(Scenes.stack(5), steps: 16) }
  func testSlopes() throws {
    for degrees in [Float(25), 45] {
      let a = degrees * .pi / 180
      try together(Scenes.stack(1, tilt: 0), gravity: [9.81 * sin(a), -9.81 * cos(a), 0])
    }
  }
  /// So many at once that there are several colours, and each kind of shape on each other. Where things tumble a rounding error soon becomes another fall, so every tick begins here where it began there.
  func testAHeapTickByTick() throws {
    let wedge: [V] = [[-0.1, -0.08, -0.1], [0.1, -0.08, -0.1], [0.1, -0.08, 0.1], [-0.1, -0.08, 0.1], [-0.06, 0.08, -0.06], [0.06, 0.08, -0.06], [0.06, 0.08, 0.06], [-0.06, 0.08, 0.06]]
    let shapes: [RigidShape] = [cube, .sphere(0.09), .capsule(radius: 0.05, halfLength: 0.1), .convex(wedge), .box(half: [0.2, 0.04, 0.04])]
    var bodies = [Scenes.floor]
    for k in 0..<42 {
      let x = 0.2 * Float(k % 3) + 0.02 * Float(k % 4), y = 0.12 + 0.17 * Float(k / 6), z = 0.2 * Float(k / 3 % 2) + 0.015 * Float(k % 5)
      bodies.append(Scenes.body(shapes[(k / 2 + k / 6) % 5], [x, y, z], turned: simd_quatf(angle: 0.25 * Float(k), axis: normalize(V(1, Float(k % 3), Float(k % 2))))))
    }
    let ticks = 60, world = try world(bodies, duration: ticks), n = world.count
    func there(_ tick: Int) throws -> [R4] { try world.bits(at: tick).withUnsafeBytes { Array($0.bindMemory(to: R4.self)) } }
    var reference = BodyReference(try BodyInput(bodies), gravity: [0, -9.81, 0], steps: 4), met = Set<[UInt32]>()
    var far: Float = 0, fast: Float = 0, others = 0, nudged = 0, colors = 0
    for tick in 1...ticks {
      let start = try there(tick - 1), end = try there(tick)
      var all: [(next: BodyReference, far: Float, fast: Float)] = []
      // Which of two ways is the shorter one out, or whether two points are one, may hang on a rounding error. So it may begin that much elsewhere too, but one of these beginnings has to lead to the same end.
      for nudge in 0..<24 where !(all.last.map { $0.far < 5e-6 && $0.fast < 2e-3 } ?? false) {
        var next = reference
        next.take(Self.nudged(start, n, nudge))
        next.tick()
        all.append((next, (0..<n).map { distance(next.state[$0].three, end[$0].three) }.max()!, (2 * n..<3 * n).map { distance(next.state[$0].three, end[$0].three) }.max()!))
      }
      if all.count > 1 { nudged += 1 }
      let best = all.min { $0.far < $1.far }!, a = best.next.numbers, b = world.numbers(at: tick)
      (reference, far, fast) = (best.next, max(far, best.far), max(fast, best.fast))
      if [a.pairs, a.rows, a.points, a.known, a.colors, a.left] != [b.pairs, b.rows, b.points, b.known, b.colors, b.left].map(Int.init) { others += 1 }
      colors = max(colors, a.colors)
      for row in reference.rows where row.pushed != 0 { met.insert([reference.input.tags[row.a].x, reference.input.tags[row.b].x].sorted()) }
    }
    print("MEASURED \(name): \(far * 1000) mm and \(fast) m/s apart in a tick, \(nudged) ticks nudged, \(others) counted otherwise, \(colors) colours")
    XCTAssertLessThan(far, 5e-6)
    XCTAssertLessThan(fast, 2e-3)
    XCTAssertLessThan(nudged, 12)
    // Whether a point that is just near enough counts is a matter of rounding too, and does not matter.
    XCTAssertLessThan(others, 4)
    XCTAssertGreaterThan(colors, 5)
    let kinds = (UInt32(0)...4).flatMap { a in (max(a, 1)...4).map { [a, $0] } }
    XCTAssertEqual(kinds.filter { !met.contains($0) }, [], "These kinds of shapes never pushed each other.")
  }
  /// The places and turns of a state, each number up to one step of its own away. The first is the state itself.
  private static func nudged(_ state: [R4], _ n: Int, _ nudge: Int) -> [R4] {
    var r = UInt64(nudge) &* 0x9e37_79b9_7f4a_7c15
    func step(_ x: Float) -> Float {
      r = r &* 6364136223846793005 &+ 1442695040888963407
      return switch r >> 62 { case 0: x.nextUp; case 1: x.nextDown; default: x }
    }
    return nudge == 0 ? state : state.enumerated().map { k, v in k >= 2 * n ? v : R4(step(v.x), step(v.y), step(v.z), k < n ? v.w : step(v.w)) }
  }
  func testJoints() throws {
    let anchor = Scenes.body(.sphere(0.05), [0, 2, 0], 0)
    func hung(_ x: Float, _ joint: RigidJoint) -> RigidBody { Scenes.body(.box(half: [0.1, 0.05, 0.05]), [x, 2, 0]) { $0.joints = [joint] } }
    let posts = (0..<5).map { Scenes.body(.sphere(0.05), [Float($0) * 2, 2, 0], 0) }
    let joints = [RigidJoint(target: posts[0].id, kind: .ball, anchor: [-0.6, 0, 0]),
                  RigidJoint(target: posts[1].id, kind: .hinge, anchor: [-0.5, 0, 0], lower: -0.4, upper: 0.4, speed: -2, effort: 3),
                  RigidJoint(target: posts[2].id, kind: .slider, anchor: [-0.5, 0, 0], axis: [1, 1, 0], lower: -0.3, upper: 0.3),
                  RigidJoint(target: posts[3].id, kind: .fixed, anchor: [-0.5, 0, 0]),
                  RigidJoint(target: posts[4].id, kind: .distance)]
    let things = joints.indices.map { hung(Float($0) * 2 + 0.5, joints[$0]) }
    // And two that hang one on the other, so that there are two colours.
    let upper = Scenes.body(cube, [0.5, 2, 3]) { $0.joints = [RigidJoint(target: anchor.id, kind: .ball, anchor: [-0.5, 0, -3])] }
    let lower = Scenes.body(cube, [1, 2, 3]) { $0.joints = [RigidJoint(target: upper.id, kind: .hinge, anchor: [-0.25, 0, 0], otherAnchor: [0.25, 0, 0])] }
    try together(posts + things + [anchor, upper, lower], linked: false)
  }
  func testAGroupThatHolds() throws {
    let tipped = simd_quatf(angle: 0.35, axis: [0, 0, 1])
    let eight = Scenes.eight(.zero).map { b in
      Scenes.body(b.shape, [0, 0.4, 0] + tipped.act(b.position), b.settings.mass, turned: tipped)
    }
    let (reference, world) = try together([Scenes.floor] + Scenes.held(eight, 5))
    XCTAssertTrue(reference.broken.isEmpty)
    XCTAssertNil(world.broken(world.bonds[0]))
  }
  func testAGroupThatBreaks() throws {
    let (reference, world) = try together([Scenes.floor] + Scenes.held(Scenes.eight([0, 0.7, 0]), 1))
    let tick = try XCTUnwrap(world.broken(world.bonds[0]))
    XCTAssertEqual(reference.broken, [0: tick])
  }
  func testAKick() throws {
    let kicked = Scenes.body(cube, [0, 0.1, 0]) { $0.impulses = [RigidImpulse(tick: 10, impulse: [0.5, 2, 0.2], lever: [0.07, 0, 0.03])] }
    let held = Scenes.held(Scenes.eight([2, 0.2, 0]), 3).enumerated().map { k, b in
      var b = b
      if k == 0 { b.settings.impulses = [RigidImpulse(tick: 10, impulse: [0, 2, 0], lever: [0, 0, 0.05])] }
      return b
    }
    // It tumbles and lands, so rounding errors grow.
    try together([Scenes.floor, kicked] + held, within: 5e-4)
  }
  func testWhatMovesByItself() throws {
    // The door turns the crate around a corner, and there a rounding error grows.
    let (door, crate) = Scenes.door
    try together([Scenes.floor, crate, door], ticks: 45, ways: [Scenes.opens])
    let plate = Scenes.body(.box(half: [0.4, 0.05, 0.4]), Scenes.lift(0).position, 0)
    try together([Scenes.floor, Scenes.body(.sphere(0.1), [3, 0.35, 0.1]), Scenes.body(.capsule(radius: 0.05, halfLength: 0.1), [2.9, 0.4, -0.1]), Scenes.body(cube, [3.2, 0.36, 0]), plate], ticks: 90, ways: [Scenes.lift])
  }
  func testBouncingBalls() throws {
    try together([Scenes.floor] + [Float(0), 0.5, 0.9].enumerated().map { k, bounce in Scenes.body(.sphere(0.1), [Float(k), 0.5 + 0.1 * Float(k), 0]) { $0.restitution = bounce } })
  }
}
