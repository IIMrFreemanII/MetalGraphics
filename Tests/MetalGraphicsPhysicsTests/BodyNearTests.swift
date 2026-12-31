import XCTest
import simd

@testable import MetalGraphicsPhysics

private typealias D = SIMD3<Double>

/// Something that goes its own way and touches bodies by itself, at places around it, as a car does with its wheels.
private final class Hand: GuestSolver {
  let start: BodyMotion, places: (Int) -> [BodyReach], push: (Int, [BodyNear]) -> [BodyShove]
  private(set) var told = [Int: [BodyNear]](), asked = [Int](), known = 0
  init(_ start: BodyMotion, _ places: @escaping (Int) -> [BodyReach], push: @escaping (Int, [BodyNear]) -> [BodyShove] = { _, _ in [] }) { (self.start, self.places, self.push) = (start, places, push) }
  func motion(at tick: Int) throws -> BodyMotion {
    XCTAssertLessThanOrEqual(tick, known)
    var now = start
    now.place += start.speed * Double(tick) / 120
    return now
  }
  func go(from tick: Int, with blow: BodyBlow) throws { known = max(known, tick + 1) }
  func forget(after tick: Int) throws {
    known = min(known, tick)
    told = told.filter { $0.key < tick }
  }
  func reaches(at tick: Int) throws -> [BodyReach] { places(tick) }
  func pushes(from tick: Int, near: [BodyNear]) throws -> [BodyShove] {
    XCTAssertEqual(tick, known, "It is asked before it goes there.")
    XCTAssertNil(told[tick], "It is asked once.")
    told[tick] = near
    asked.append(tick)
    return push(tick, near)
  }
}

/// What something that has a solver of its own touches by itself (docs/Physics.md ▸ What has a solver of its own).
final class BodyNearTests: XCTestCase {
  private let half = V(0.2, 0.2, 0.2)
  /// The world with a small body high above it as a guest, the last of all.
  private func world(_ bodies: [RigidBody], _ hand: Hand, ties: [BodyTie] = [], passes: Set<Int> = [0], duration: Int = 720) throws -> BodyWorld {
    let own = Scenes.body(.box(half: half), V(hand.start.place), 1)
    return try world(bodies + [own], ties: ties, duration: duration, guests: [BodyGuest([bodies.count], passes: passes, mass: 100, inertia: [1.6, 1.6, 1.6], center: hand.start.place, solver: hand)])
  }
  private let above = BodyMotion([0, 50, 0])

  func testItIsToldWhatIsNear() throws {
    let hand = Hand(above, { _ in [BodyReach([0, 0.3, 0], axle: [1, 0, 0], radius: 0.3, half: 0.1)] })
    let bodies = [
      Scenes.floor,
      Scenes.body(.box(half: [0.5, 0.05, 0.5]), [0, 0.05, 0], 20) { $0.velocity = [0, 0, 0.5] },  // 1: under it
      Scenes.body(.box(half: [0.1, 0.1, 0.1]), [0, 0.2, 0.38], 5),  // 2: before it, on 1
      Scenes.body(.box(half: [0.1, 0.1, 0.1]), [0.35, 0.2, 0], 5),  // 3: beside it, on 1, too far to the side
      Scenes.body(.box(half: [0.1, 0.1, 0.1]), [0, 0.2, 0.95], 5),  // 4: far
      Scenes.body(.box(half: [2, 0.2, 0.1]), [0, 0.4, -0.35], 0),  // 5: stands behind it
      Scenes.body(.sphere(0.1), [0.02, 0.68, 0], 3) { $0.friction = 0.3 },  // 6: a ball on top of it
      Scenes.body(.plane, [0, 0, -0.25], 0, turned: simd_quatf(angle: .pi / 2, axis: [1, 0, 0])),  // 7: a wall that has no end
    ]
    let world = try world(bodies, hand)
    _ = try world.evaluate(at: 1)
    let near = try XCTUnwrap(hand.told[0])
    XCTAssertEqual(near.map(\.body), [1, 2, 5, 6, 7, 3], "Those near it, and then what these touch.")
    for (one, mass) in zip(near, [20.0, 5, 0, 3, 0, 0]) { XCTAssertEqual(one.mass, mass, accuracy: 1e-6 * mass) }
    XCTAssertEqual(near[0].motion, BodyMotion([0, Double(Float(0.05)), 0], speed: [0, 0, 0.5]))
    XCTAssertEqual(V(near[0].inertia), V(20.0 / 3 * 0.2525, 20.0 / 3 * 0.5, 20.0 / 3 * 0.2525), accuracy: 1e-4)
    XCTAssertEqual(near.map(\.friction), [0.6, 0.6, 0.6, 0.3, 0.6, 0.6].map { Double(Float($0)) })
  }

  /// Nothing that a wheel could touch is left out, and not much else is named.
  func testNothingIsMissed() throws {
    var dice: UInt64 = 7
    func some(_ low: Float, _ high: Float) -> Float {
      dice = dice &* 6364136223846793005 &+ 1442695040888963407
      return low + (high - low) * Float((dice >> 33) & 0xffffff) / Float(0x1000000)
    }
    let bodies = [Scenes.floor] + (0..<400).map { k -> RigidBody in
      let turn = simd_quatf(angle: some(0, 6), axis: normalize(V(some(-1, 1), some(-1, 1), some(0.1, 1)))), at = V(some(-1.2, 1.2), some(0, 2), some(-1.2, 1.2))
      let shape: RigidShape = k % 4 == 0 ? .sphere(some(0.02, 0.2)) : k % 4 == 1 ? .capsule(radius: some(0.02, 0.1), halfLength: some(0.05, 0.3)) : .box(half: [some(0.02, 0.4), some(0.02, 0.2), some(0.02, 0.1)])
      return Scenes.body(shape, at, 2, turned: turn)
    }
    let input = try BodyInput(bodies), search = input.state.withUnsafeBufferPointer { rows in
      (0..<20).map { k -> (found: Set<Int>, disc: BodyReach) in
        let disc = BodyReach([Double(k) * 0.05 - 0.5, 1, 0.2], axle: normalize(D(1, Double(k) * 0.05, 0.3)), radius: 0.35, half: 0.12)
        return (Set(BodySearch(input: input, rows: rows.baseAddress!, wholes: nil, up: [0, 1, 0]).near([disc], but: [0]).filter { $0.mass > 0 }.map(\.body)), disc)
      }
    }
    var named = 0, inside = 0
    for (found, disc) in search {
      let place = V(disc.place), axle = V(disc.axle)
      for (i, b) in bodies.enumerated().dropFirst() {
        // Points all through it.
        let hits = (0..<1000).contains { k in
          let c = (V(Float(k % 10), Float(k / 10 % 10), Float(k / 100)) - 4.5) / 4.5, p: V
          switch b.shape {
          case .sphere(let r): p = c * r / max(1, length(c))
          case .capsule(let r, let h):
            let q = V(c.x, 0, c.z) / max(1, length(V(c.x, 0, c.z)))
            p = V(q.x * r, c.y * h, q.z * r)
          case .box(let half): p = c * half
          default: return false
          }
          let d = b.position + b.rotation.act(p) - place, along = dot(d, axle)
          return abs(along) <= Float(disc.half) && length(d - along * axle) <= Float(disc.radius)
        }
        if hits { inside += 1; if found.count < BodySearch.most { XCTAssertTrue(found.contains(i), "\(i) of \(b.shape)") } }
      }
      named += found.count
      XCTAssertLessThanOrEqual(found.count, BodySearch.most)
    }
    print("MEASURED \(name): \(named) named for \(inside) that are inside")
    XCTAssertLessThan(Double(named), 1.4 * Double(inside))
  }

  /// A brick of a wall that is held by the floor stands, one of a piece that lies loose answers with all of that.
  func testWhatIsHeldAnswersWithAllOfIt() throws {
    var held = Scenes.wall(4, 3), loose = Scenes.wall(4, 3)
    // The other one has no ties to its slab, and a metre away.
    for i in loose.indices { loose[i].position.x += 3 }
    let n = held.count
    let ties = Scenes.ties(held, 1e8) + Scenes.ties(loose, 1e8).filter { min($0.one, $0.two) > 0 }.map { t in
      BodyTie(t.one + n, t.two + n, middle: t.middle, normal: t.normal, area: t.area, spread: t.spread, skew: t.skew, strength: t.strength)
    }
    held += loose
    let first = held[1].position, second = held[n + 1].position, end = held[2 * n - 1].position
    let hand = Hand(above, { _ in [first, second, end].map { BodyReach(D($0) + [0, 0, 0.06], axle: [1, 0, 0], radius: 0.01, half: 0.01) } })
    let world = try world(held, hand, ties: ties, passes: [])
    _ = try world.evaluate(at: 1)
    let near = try XCTUnwrap(hand.told[0]), by = Dictionary(uniqueKeysWithValues: near.map { ($0.body, $0) })
    XCTAssertEqual(by[1]?.mass, 0)
    let low = try XCTUnwrap(by[n + 1]), high = try XCTUnwrap(by[2 * n - 1]), bricks = 12.0, all = bricks * 3.9
    print("MEASURED \(name): \(low.mass) and \(high.mass) kg of \(all) answer, with \(low.inertia) kg·m²")
    // Straight up at the end of 1 m of wall it turns too.
    XCTAssertLessThan(low.mass, 0.6 * all)
    XCTAssertGreaterThan(low.mass, 0.2 * all)
    XCTAssertEqual(low.mass, high.mass, accuracy: 0.35 * low.mass)
    XCTAssertGreaterThan(low.inertia.y, 2)
  }

  /// It is asked for each tick once, however one gets there, and its pushes do what they say.
  func testItPushesByItself() throws {
    let crate = Scenes.body(.box(half: [0.25, 0.25, 0.25]), [0, 0.25, 0], 40) { $0.friction = 0 }
    var floor = Scenes.floor
    floor.settings.friction = 0
    func make() throws -> (BodyWorld, Hand) {
      let hand = Hand(above, { tick in tick < 60 ? [BodyReach([0, 0.25, -0.4], axle: [1, 0, 0], radius: 0.2, half: 0.1)] : [] }) { tick, near in
        near.filter { $0.body == 1 }.map { BodyShove($0.body, impulse: [0, 0, 4], twist: [0, 0.1, 0]) }
      }
      return (try world([floor, crate], hand), hand)
    }
    let (played, one) = try make(), bits = try (1...120).map { try played.bits(at: $0) }, now = try played.body(1, at: 120), times = Double(one.asked.count)
    print("MEASURED \(name): pushed in \(times) ticks, it goes at \(now.velocity) and turns at \(now.angular)")
    XCTAssertGreaterThan(times, 5)
    XCTAssertLessThan(times, 60, "It gets away.")
    XCTAssertEqual(Double(now.velocity.z), times * 4 / 40, accuracy: 1e-3)
    XCTAssertEqual(Double(now.angular.y), times * 0.1 / (40.0 / 6 * 0.25), accuracy: 0.02)
    let (jumped, other) = try make()
    XCTAssertEqual(try jumped.bits(at: 120), bits[119])
    XCTAssertEqual(other.asked, one.asked)
    for tick in [3, 40, 12] { XCTAssertEqual(try jumped.bits(at: tick), bits[tick - 1]) }
    XCTAssertEqual(other.asked, one.asked, "Going back it is not asked again.")
    // Its solver goes another way from there on, and is asked anew.
    try jumped.changed(after: 5)
    XCTAssertEqual(try jumped.bits(at: 120), bits[119])
    XCTAssertEqual(other.asked, one.asked + one.asked.filter { $0 >= 5 })
  }

  func testWhatItMayNotPush() throws {
    let crate = Scenes.body(.box(half: [0.25, 0.25, 0.25]), [0, 0.25, 0], 40), far = Scenes.body(.box(half: [0.25, 0.25, 0.25]), [5, 0.25, 0], 40)
    for shove in [BodyShove(2, impulse: [1, 0, 0]), BodyShove(1, impulse: [.nan, 0, 0]), BodyShove(1, impulse: [1e7, 0, 0])] {
      let hand = Hand(above, { _ in [BodyReach([0, 0.25, 0], axle: [1, 0, 0], radius: 0.2, half: 0.1)] }) { _, _ in [shove] }
      XCTAssertThrowsError(try world([Scenes.floor, crate, far], hand).evaluate(at: 1))
    }
  }

  func testAmongManyItIsQuick() throws {
    let side = 256, bodies = [Scenes.floor] + (0..<side * side - 2 - 1).map { k in Scenes.body(.box(half: [0.1, 0.05, 0.1]), [0.3 * Float(k % side) - 38, 0.05, 0.3 * Float(k / side) - 38], 4) }
    let input = try BodyInput(bodies), reaches = [D(0.7, 0.3, 1), D(-0.7, 0.3, 1), D(0.7, 0.3, -1), D(-0.7, 0.3, -1)].map { BodyReach($0, axle: [1, 0, 0], radius: 0.45, half: 0.2) }
    let start = DispatchTime.now().uptimeNanoseconds
    var count = 0
    input.state.withUnsafeBufferPointer { rows in for _ in 0..<20 { count = BodySearch(input: input, rows: rows.baseAddress!, wholes: nil, up: [0, 1, 0]).near(reaches, but: [0]).count } }
    print("MEASURED \(name): \(count) of \(bodies.count) in \(Double(DispatchTime.now().uptimeNanoseconds - start) / 20e6) ms")
    XCTAssertGreaterThan(count, 16)
  }
}
