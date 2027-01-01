#if !METAL_STAND_IN
import Metal
#endif
import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Ropes: the line that one lies in, its links, and what they do.
final class RopeTests: XCTestCase {
  typealias V = SIMD3<Float>

  /// How high the lowest line of a length between two places on one height is above its lowest point at some place across.
  private func formula(_ length: Float, _ apart: Float) -> (Double) -> Double {
    let a = LinkTests.catenary(length, apart).a
    return { a * (cosh($0 / a) - cosh(Double(apart) / 2 / a)) }
  }
  private func laid(_ points: [V], _ radius: Float, _ settings: RigidSettings, isClosed: Bool = false) -> BodyRope {
    let line = RopeLine.even(points, isClosed: isClosed, pieces: 2000)
    let length = RopeLine.length(line, isClosed: isClosed), n = BodyRope.count(length: length, radius: radius, asked: settings.rope?.links)
    var settings = settings
    settings.rope?.weight = settings.mass / length
    return BodyRope(through: RopeLine.even(line, isClosed: isClosed, pieces: n), isClosed: isClosed, radius: radius, settings: settings)
  }
  /// `mass` is that of the whole rope, once it is laid.
  private func rope(_ mass: Float, _ more: (inout RigidRope) -> Void = { _ in }) -> RigidSettings {
    var settings = RigidSettings(mass: mass), rope = RigidRope()
    more(&rope)
    settings.rope = rope
    return settings
  }
  /// The bodies of a rope between two nails, which come first.
  private func held(_ rope: BodyRope) -> [RigidBody] {
    var rope = rope
    let nails = [rope.joints[0], rope.joints[rope.joints.count - 1]].map(BodyRope.nail)
    rope.tie(.first, to: nails[0].id, at: .zero)
    rope.tie(.last, to: nails[1].id, at: .zero)
    return nails + rope.bodies
  }

  func testHowManyLinks() {
    XCTAssertEqual(BodyRope.count(length: 2, radius: 0.01), 40)
    XCTAssertEqual(BodyRope.count(length: 100, radius: 0.01), 300)
    XCTAssertEqual(BodyRope.count(length: 100, radius: 0.01, asked: 900), 900)
    // None is shorter than the rope is thick, and there are four at least.
    XCTAssertEqual(BodyRope.count(length: 1, radius: 0.01, asked: 900), 50)
    XCTAssertEqual(BodyRope.count(length: 0.05, radius: 0.02), 4)
    // A string of 2 mm weighs 2.5 g a metre, so that a link of a tenth of a gram is 4 cm long. A thread has 16.
    XCTAssertEqual(BodyRope.count(length: 1.5, radius: 0.001), 38)
    XCTAssertEqual(BodyRope.count(length: 1, radius: 0.0003), 16)
  }

  /// The line has the length that was asked for, goes from end to end, and lies in its formula's.
  func testTheLineThatItHangsIn() {
    for (a, b, length) in [(V(-1, 2, 0), V(1, 2, 0), Float(2.5)), ([-1, 2, 0], [1, 2, 0], 2.001), ([0, 1, 0], [1, 2.5, 2], 6), ([3, 0, 1], [3, 0, 1.01], 4), ([0, 3, 0], [0, 1, 0], 5), ([0, 1, 0], [0, 1, 0], 2)] {
      let line = RopeLine.hanging(from: a, to: b, length: length, places: 2001)
      XCTAssertEqual(line[0], a)
      XCTAssertEqual(line[2000], b)
      XCTAssertEqual(RopeLine.length(line), length, accuracy: 2e-4 * length, "\(a) \(b)")
      // Nowhere does a push along it change by anything but its weight: the way across that it goes with is the same everywhere.
      let ways = (1...2000).map { normalize(line[$0] - line[$0 - 1]) }, slopes = ways.map { Double($0.y) / Double(max(length_squared(SIMD2($0.x, $0.z)).squareRoot(), 1e-9)) }
      XCTAssertEqual(slopes.last! > slopes.first!, true)
    }
    let line = RopeLine.hanging(from: [-1, 0, 0], to: [1, 0, 0], length: 2.5, places: 101), y = formula(2.5, 2)
    for p in line { XCTAssertEqual(Double(p.y), y(Double(p.x)), accuracy: 1e-5) }
    // One that is no longer than the way is straight, and halves above each other can be kept apart.
    XCTAssertEqual(RopeLine.hanging(from: .zero, to: [2, 0, 0], length: 1, places: 5).map(\.x), [0, 0.5, 1, 1.5, 2])
    let folded = RopeLine.hanging(from: .zero, to: .zero, length: 2, places: 201, wide: 0.1)
    XCTAssertEqual(folded.map(\.x).max()!, 0.05, accuracy: 1e-3)
    XCTAssertEqual(folded.map(\.y).min()!, -1, accuracy: 1e-3)
  }

  func testEvenPlaces() {
    let corner: [V] = [[0, 0, 0], [1, 0, 0], [1, 3, 0]]
    XCTAssertEqual(RopeLine.even(corner, pieces: 4), [[0, 0, 0], [1, 0, 0], [1, 1, 0], [1, 2, 0], [1, 3, 0]])
    let square: [V] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]]
    XCTAssertEqual(RopeLine.even(square, isClosed: true, pieces: 8), [[0, 0, 0], [0.5, 0, 0], [1, 0, 0], [1, 0.5, 0], [1, 1, 0], [0.5, 1, 0], [0, 1, 0], [0, 0.5, 0]])
  }

  /// One that is laid in its line stays there, and one that is dropped comes back to it.
  func testItHangsInItsLine() throws {
    for (length, radius, mass) in [(Float(2.5), Float(0.01), Float(0.6)), (3, 0.004, 0.12)] {
      let made = laid(RopeLine.hanging(from: [-1, 2, 0], to: [1, 2, 0], length: length, places: 400), radius, rope(mass)), y = formula(length, 2), sag = -y(0)
      let world = try world(held(made), duration: 960)
      var most = 0.0
      for t in stride(from: 60, through: 960, by: 60) {
        let links = try world.evaluate(at: t).bodies[2...]
        for (i, one) in links.dropLast().enumerated() {
          let p = one.position + one.rotation.act([0, distance(made.joints[i], made.joints[i + 1]) / 2, 0])
          most = max(most, abs(Double(p.y) - 2 - y(Double(p.x))))
        }
      }
      XCTAssertLessThan(most, 0.01 * sag)
    }
  }

  /// A stiff one that is held at one end like a beam bends under its weight as the formula for it says.
  func testItBendsAsItsStiffnessSays() throws {
    let length: Float = 1, mass: Float = 0.2, stiffness: Float = 20
    let made = laid([.zero, [length, 0, 0]], 0.005, rope(mass) { $0.stiffness = stiffness; $0.links = 40 })
    let wall = Scenes.body(.box(half: [0.1, 0.1, 0.1]), [-0.2, 0, 0], 0), n = made.bodies.count, link = length / Float(n)
    var bodies = made.bodies
    bodies[0].settings.joints.append(RigidJoint(target: wall.id, kind: .fixed, anchor: [0, -link / 2, 0], otherAnchor: [0.2, 0, 0]))
    let world = try world([wall] + bodies, duration: 1200), end = try world.evaluate(at: 1200).bodies[n]
    // Every joint bends by the weight of what is beyond it.
    let falls = (1..<n).reduce(Float(0)) { sum, i in
      let left = length - Float(i) * link
      return sum + mass * 9.81 / length * left * left / 2 / (stiffness / link) * left
    }
    // What holds it to the wall gives way by some tenths of a milliradian too: it is bent as seen from its first link.
    let first = try world.evaluate(at: 1200).bodies[1], tip = end.position + end.rotation.act([0, link / 2, 0])
    let bent = (first.rotation * made.bodies[0].rotation.inverse).inverse.act(tip - first.position)
    XCTAssertEqual(-bent.y, falls, accuracy: 0.02 * falls)
    XCTAssertEqual(-tip.y, falls, accuracy: 0.001)
  }

  /// One that is let go from a V swings for two seconds, and then hangs still: what it loses by bending does it.
  func testItComesToRest() throws {
    let made = laid([[-1, 2, 0], [0, 1.25, 0], [1, 2, 0]], 0.01, rope(0.6)), world = try world(held(made), duration: 720)
    func fastest(_ t: Int) throws -> Float { try world.evaluate(at: t).bodies[2...].map { length_squared($0.velocity).squareRoot() }.max()! }
    XCTAssertGreaterThan(try fastest(30), 0.1)
    XCTAssertLessThan(try fastest(720), 1e-3)
  }

  /// A weight on a rope that bears less tears it, and everything says where.
  func testItTears() throws {
    var made = laid([[0, 3, 0], [0, 2, 0]], 0.01, rope(0.3) { $0.snapsAt = 500 })
    let nail = BodyRope.nail(at: [0, 3, 0]), weight = Scenes.body(.box(half: [0.1, 0.1, 0.1]), [0, 1.9, 0], 40)
    made.tie(.first, to: nail.id, at: .zero)
    made.tie(.last, to: weight.id, at: [0, 0.1, 0])
    var bodies = [nail, weight] + made.bodies
    let holds = try world(bodies, duration: 480)
    XCTAssertEqual(try holds.body(1, at: 480).position.y, 1.9, accuracy: 0.005)
    XCTAssertTrue(holds.parted.isEmpty)
    bodies[1].settings.mass = 60
    let tears = try world(bodies, duration: 480)
    XCTAssertLessThan(try tears.body(1, at: 480).position.y, 0)
    let parted = tears.parted.map { (joint: made.number(BodyJoint($0.key.body - 2, $0.key.index)), tick: $0.value) }
    XCTAssertEqual(parted.count, 1)
    // Its own weight adds to that of the box, so it is where most hangs.
    XCTAssertLessThan(parted.first?.joint ?? .max, 3)
  }

  func testNumbers() {
    var made = laid([.zero, [1, 0, 0]], 0.01, rope(1) { $0.links = 6 })
    XCTAssertEqual(made.bodies.map(\.settings.joints.count), [0, 1, 1, 1, 1, 1])
    made.tie(.first, to: UUID(), at: .zero)
    made.tie(.last, to: UUID(), at: .zero)
    XCTAssertEqual(made.number(BodyJoint(0, 0)), 0)
    XCTAssertEqual((1..<6).map { made.number(BodyJoint($0, 0)) }, [1, 2, 3, 4, 5])
    XCTAssertEqual(made.number(BodyJoint(5, 1)), 6)
    let ring = laid([[1, 0, 0], [0, 1, 0], [-1, 0, 0], [0, -1, 0]], 0.01, rope(1) { $0.links = 8 }, isClosed: true)
    XCTAssertEqual(ring.bodies.map(\.settings.joints.count), Array(repeating: 1, count: 8))
    XCTAssertEqual((0..<8).map { ring.number(BodyJoint($0, 0)) }, Array(0..<8))
    XCTAssertEqual(ring.joints.count, 8)
  }

  /// What the rope is drawn by goes through its joints, and tears where they do.
  func testFrames() throws {
    let turn = simd_quatf(angle: 0.7, axis: normalize([1, 2, 3])), made = laid(RopeLine.hanging(from: [0, 1, 0], to: [1, 1.2, 0.4], length: 2, places: 60), 0.01, rope(1) { $0.links = 12 })
    func rows(_ bodies: [RigidBody]) -> ([SIMD4<Float>], [SIMD4<Float>]) { (bodies.map { SIMD4($0.position, 0) }, bodies.map(\.rotation.vector)) }
    func apart(_ a: SIMD4<Float>, _ b: simd_quatf) -> Float { min(distance(a, b.vector), distance(a, -b.vector)) }
    let each = BodyRope.stations, (at, turns) = rows(made.bodies), still = made.frames(at, turns, turn), places = BodyRope.stations(through: made.joints)
    XCTAssertEqual(still.places.count, 12 * each)
    XCTAssertEqual(places.count, 12 * each)
    for i in 0..<12 {
      for k in 0..<each {
        XCTAssertLessThan(distance(still.places[each * i + k], SIMD4(places[each * i + k], 0)), 1e-6)
        XCTAssertLessThan(apart(still.turns[each * i + k], turn), 1e-5)
      }
      XCTAssertLessThan(distance(places[each * i], made.joints[i]), 1e-6)
      XCTAssertLessThan(distance(places[each * i + each - 1], made.joints[i + 1]), 1e-6)
    }
    // All of it turned by a half, and the two halves then by a quarter against each other about the joint between them.
    let half = simd_quatf(angle: 1, axis: [0, 0, 1]), quarter = simd_quatf(angle: 0.5, axis: [1, 0, 0]), a = 6 * each - 1, b = 6 * each
    var moved = made.bodies
    let pivot = half.act(made.joints[6])
    for i in 0..<12 {
      (moved[i].position, moved[i].rotation) = (half.act(moved[i].position), half * moved[i].rotation)
      if i >= 6 { (moved[i].position, moved[i].rotation) = (pivot + quarter.act(moved[i].position - pivot), quarter * moved[i].rotation) }
    }
    let (at2, turns2) = rows(moved), bent = made.frames(at2, turns2, turn), torn = made.frames(at2, turns2, turn, parted: [6])
    XCTAssertEqual(bent.places[a], bent.places[b])
    XCTAssertEqual(bent.turns[a], bent.turns[b])
    // Far from there each half is as it was.
    for k in 0..<5 * each { XCTAssertLessThan(apart(bent.turns[k], half * turn), 1e-4) }
    for k in 7 * each..<12 * each { XCTAssertLessThan(apart(bent.turns[k], quarter * half * turn), 1e-4) }
    XCTAssertLessThan(apart(bent.turns[a], simd_quatf(angle: 0.25, axis: [1, 0, 0]) * half * turn), 0.02)
    // Torn there, each half ends as an end does: it no longer bends towards the other one.
    XCTAssertLessThan(apart(torn.turns[a], half * turn), 0.12)
    XCTAssertLessThan(apart(torn.turns[b], quarter * half * turn), 0.12)
    XCTAssertLessThan(distance(torn.places[a], SIMD4(pivot, 0)), 1e-5)
  }

  /// Few links around a circle make a round rope: every station is on it, along it, and turned no more than it has to be.
  func testItIsRound() throws {
    for n in [6, 12, 40] {
      let joints = (0..<n).map { i -> V in let a = 2 * Float.pi * Float(i) / Float(n); return [cos(a), 0.5, sin(a)] }, made = BodyRope(through: joints, isClosed: true, radius: 0.01, settings: rope(1))
      let now = made.frames(made.bodies.map { SIMD4($0.position, 0) }, made.bodies.map(\.rotation.vector), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)), most: Float = n == 6 ? 1e-4 : 5e-6
      for p in now.places { XCTAssertEqual(length(SIMD2(p.x, p.z)), 1, accuracy: most) }
      // Straight at first, and then bent to the circle: the turns say so for what is drawn.
      let line = laid([[0, 0, 0], [0, 2 * .pi, 0]], 0.01, rope(1) { $0.links = n })
      let bent = line.frames(made.bodies.map { SIMD4($0.position, 0) }, made.bodies.map(\.rotation.vector), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
      for k in BodyRope.stations..<(n - 1) * BodyRope.stations {
        let p = bent.places[k], way = simd_quatf(vector: bent.turns[k]).act([0, 1, 0])
        XCTAssertGreaterThan(dot(way, normalize([-p.z, 0, p.x])), 1 - most)
      }
    }
  }

  /// A throw, and a hit of all of it or of one place.
  func testItIsThrown() {
    var settings = rope(2) { $0.links = 10 }
    (settings.velocity, settings.angular) = ([1, 0, 0], [0, 0, 2])
    settings.impulses = [RigidImpulse(tick: 3, impulse: [0, 4, 0]), RigidImpulse(tick: 5, impulse: [0, 0, 1], lever: [0.42, 0, 0])]
    let made = laid([[-0.5, 1, 0], [0.5, 1, 0]], 0.01, settings)
    XCTAssertEqual(made.bodies.map(\.settings.mass).reduce(0, +), 2, accuracy: 1e-5)
    let own = BodyRope(through: made.joints, radius: 0.01, settings: settings).bodies.map(\.settings.mass).reduce(0, +)
    XCTAssertEqual(own, 0.2513, accuracy: 1e-3, "One metre of rope that is 2 cm thick.")
    XCTAssertEqual(made.bodies[9].settings.velocity.y, 0.9, accuracy: 1e-5)
    XCTAssertEqual(made.bodies.map { $0.settings.impulses.filter { $0.tick == 3 }.map(\.impulse.y).reduce(0, +) }.reduce(0, +), 4, accuracy: 1e-5)
    XCTAssertEqual(made.bodies.indices.filter { made.bodies[$0].settings.impulses.contains { $0.tick == 5 } }, [9])
  }

  func testWhatIsNoRope() throws {
    var settings = rope(1)
    XCTAssertNoThrow(try settings.validate())
    settings.rope?.length = 0
    XCTAssertThrowsError(try settings.validate())
    settings = rope(1) { $0.links = 2 }
    XCTAssertThrowsError(try settings.validate())
    settings = rope(1) { $0.snapsAt = -1 }
    XCTAssertThrowsError(try settings.validate())
    settings = rope(1)
    settings.joints = [RigidJoint(target: UUID(), kind: .ball)]
    XCTAssertThrowsError(try settings.validate())
    settings = rope(1)
    settings.mass = 0
    XCTAssertThrowsError(try settings.validate())
    // It is saved as it is, and one without anything of it as before.
    settings = rope(1) { $0.first = .init(target: UUID(), at: [1, 2, 3]); $0.last = nil; $0.length = 3 }
    XCTAssertEqual(try JSONDecoder().decode(RigidSettings.self, from: JSONEncoder().encode(settings)), settings)
    XCTAssertFalse(String(decoding: try JSONEncoder().encode(RigidSettings(mass: 1)), as: UTF8.self).contains("rope"))
  }
}
