import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Solid bodies that hold together by the faces that they share, each until it bears too much (docs/Physics.md ▸ Ties).
final class BodyTieTests: XCTestCase {
  /// How much of what it can the tie bears that bears the most.
  private func tight(_ world: BodyWorld, _ tick: Int) throws -> Float {
    _ = try world.poseBuffer(at: tick)
    return Float(bitPattern: world.numbers(at: tick).tight)
  }

  // MARK: as one

  /// Eight boxes tied together do what one box of their size does.
  func testTiedMovesAsOne() throws {
    let spins: (inout RigidSettings) -> Void = { $0.velocity = [1, 0, 0.3]; $0.angular = [2, 1, 3] }
    var many = Scenes.eight([0, 1.5, 0])
    for i in many.indices { spins(&many[i].settings) }
    let whole = try world([Scenes.floor, Scenes.body(.box(half: [0.2, 0.2, 0.2]), [0, 1.5, 0], 4, spins)]), parts = try world([Scenes.floor] + many, ties: Scenes.ties(many, 1e9).map {
      var t = $0
      (t.one, t.two) = (t.one + 1, t.two + 1)
      return t
    })
    XCTAssertEqual(parts.count, 9 + 4)
    // Until it falls onto the floor, and when it has come to rest there.
    let a = try whole.body(1, at: 50), f = try parts.evaluate(at: 50)
    for (k, b) in f.bodies[1...8].enumerated() {
      XCTAssertLessThan(distance(b.position, a.position + a.rotation.act(many[k].position - [0, 1.5, 0])), 2e-3)
      XCTAssertTrue(b.isHeld)
    }
    let end = try parts.evaluate(at: 720).bodies[1...8]
    XCTAssertEqual(end.map(\.position.y).reduce(0, +) / 8, try whole.body(1, at: 720).position.y, accuracy: 0.002)
    XCTAssertEqual(parts.snapped, [:])
  }

  // MARK: what they bear

  /// A beam out of a wall bears the most at the wall, and there as much as the formula says: its moment over 1/6 of its width times its height squared.
  func testABeamBearsWhatTheFormulaSays() throws {
    for n in [2, 5, 9] {
      let beam = Scenes.beam(n), long = 0.1 * Float(n - 1), most = 2000 * 9.81 * 0.01 * long * long / 2 / (0.001 / 6), world = try world(beam, ties: Scenes.ties(beam, 1e6))
      XCTAssertEqual(try tight(world, 1), most / 1e6, accuracy: 0.01 * most / 1e6, "\(n) blocks")
      XCTAssertEqual(try tight(world, 120), most / 1e6, accuracy: 0.01 * most / 1e6, "\(n) blocks")
    }
  }
  /// What lies on it counts as well, once it has lain there for a while.
  func testABeamBearsWhatLiesOnIt() throws {
    let beam = Scenes.beam(5)
    // Its middle is 35 cm from the wall.
    let crate = Scenes.body(.box(half: [0.05, 0.05, 0.05]), [0.4, 2.1, 0], 10), world = try world(beam + [crate], ties: Scenes.ties(beam, 1e6))
    let own = 2 * 9.81 * (0.05 + 0.15 + 0.25 + 0.35), most = Float((own + 10 * 9.81 * 0.35) / (0.001 / 6) / 1e6)
    XCTAssertEqual(try tight(world, 600), most, accuracy: 0.01 * most)
    XCTAssertEqual(world.snapped, [:])
  }
  /// A push lasts for a quarter of a tick, so it is four times as strong as if it went on for all of it, and it leaves nothing behind.
  func testAPushIsBorneAtOnce() throws {
    var beam = Scenes.beam(2)
    beam[1].settings.impulses = [RigidImpulse(tick: 100, impulse: [0, -2, 0])]
    let world = try world(beam, ties: Scenes.ties(beam, 1e6)), own: Float = 2 * 9.81 * 0.05 / (0.001 / 6) / 1e6
    XCTAssertEqual(try tight(world, 100), own, accuracy: 0.01 * own)
    XCTAssertEqual(try tight(world, 101), own + 4 * 2 * 120 * 0.05 / (0.001 / 6) / 1e6, accuracy: 0.01)
    XCTAssertEqual(try tight(world, 102), own, accuracy: 0.01 * own)
  }
  /// What spins pulls itself apart: a bar the most in its middle, by its density times (how fast it spins, times how long it is)² / 8.
  func testABarThatSpinsFliesApart() throws {
    func bar(_ spin: Float) -> [RigidBody] {
      (0..<8).map { k in
        let x = 0.1 * (Float(k) - 3.5)
        return Scenes.body(.box(half: [0.05, 0.05, 0.05]), [x, 0, 0], 2) { $0.velocity = [0, spin * x, 0]; $0.angular = [0, 0, spin] }
      }
    }
    // 1 MPa at 25 turns by 1 rad in a second would be 2,000 · 25² · 0.8² / 8.
    let slow = try world(bar(24), ties: Scenes.ties(bar(24), 1e5), gravity: .zero)
    XCTAssertEqual(try tight(slow, 1), 0.96 * 0.96, accuracy: 0.01)
    XCTAssertEqual(try tight(slow, 120), 0.96 * 0.96, accuracy: 0.01)
    XCTAssertEqual(slow.snapped, [:])
    let fast = try world(bar(25.4), ties: Scenes.ties(bar(25.4), 1e5), gravity: .zero), f = try fast.evaluate(at: 60)
    XCTAssertEqual(fast.snapped, [3: 1])
    // Both halves go on as fast as their middles went, and turn as they did.
    var push = V.zero, turn = V.zero
    for b in f.bodies[0..<8] {
      push += 2 * b.velocity
      turn += 2 * cross(b.position, b.velocity) + 2 * 0.01 / 6 * b.angular
      XCTAssertEqual(b.angular, [0, 0, 25.4], accuracy: 0.01)
    }
    XCTAssertEqual(length(f.bodies[8 + 0].velocity), 25.4 * 0.2, accuracy: 0.01)
    XCTAssertLessThan(length(push), 1e-3)
    let all = 2 * 25.4 * (2 * (0.05 * 0.05 + 0.15 * 0.15 + 0.25 * 0.25 + 0.35 * 0.35) + 8 * 0.01 / 6)
    XCTAssertEqual(turn, [0, 0, Float(all)], accuracy: 0.01)
  }

  // MARK: when they give way

  /// It holds just below what it bears and gives way just above that: in the first tick, and where it bears the most.
  func testGivesWayWhereItBearsTooMuch() throws {
    for n in [2, 5] {
      let beam = Scenes.beam(n), long = 0.1 * Float(n - 1), most = 2000 * 9.81 * 0.01 * long * long / 2 / (0.001 / 6)
      let holds = try world(beam, ties: Scenes.ties(beam, 1.02 * most)), gives = try world(beam, ties: Scenes.ties(beam, 0.98 * most))
      XCTAssertEqual(try holds.body(n - 1, at: 720).position, beam[n - 1].position, accuracy: 1e-6)
      XCTAssertEqual(holds.snapped, [:])
      // All the rest falls, still in one piece.
      let f = try gives.evaluate(at: 30), fell = V(0, -9.81 / 2 * 0.25 * 0.25, 0)
      XCTAssertEqual(gives.snapped, [0: 1], "\(n) blocks")
      for k in 1..<n { XCTAssertEqual(f.bodies[k].position, beam[k].position + fell, accuracy: 0.02) }
    }
  }
  /// Pulled at ever harder it tears at its strength times its area.
  func testTearsWhenPulledAt() throws {
    let bodies = [Scenes.body(.box(half: [0.05, 0.05, 0.05]), [0, 2, 0], 0), Scenes.body(.box(half: [0.05, 0.05, 0.05]), [0, 1.9, 0], 2)], world = try world(bodies, ties: Scenes.ties(bodies, 1e5))
    // By 5 N more in each tick, beside its weight of 20 N.
    for tick in 0..<240 where world.snapped.isEmpty {
      _ = try world.poseBuffer(at: tick)
      try world.push(at: tick, [(1, [0, -5 * Float(tick) / 120 / 2, 0], .zero)])
    }
    let pull = 5 * Float(try XCTUnwrap(world.snapped[0]) - 1) + 2 * 9.81
    XCTAssertEqual(pull, 1000, accuracy: 50)
  }
  /// A ball of 50 kg at 10 m/s makes a hole in a wall of 500 bricks, and the rest of it stands.
  func testABallBreaksAHoleIntoAWall() throws {
    let wall = Scenes.wall(20, 25), end = Self.isSlow ? 40 : 480
    let ball = Scenes.body(.sphere(0.1165), [0, 0.9, 0.24], 50) { $0.velocity = [0, 0, -10] }, world = try world(wall + [ball, Scenes.body(.plane, [0, -0.2, 0], 0)], ties: Scenes.ties(wall, 0.3e6))
    let f = try world.evaluate(at: end), bricks = 1..<wall.count
    XCTAssertLessThan(f.bodies[wall.count].position.z, -0.3, "The ball goes through.")
    XCTAssertGreaterThan(bricks.filter { distance(f.bodies[$0].position, wall[$0].position) > 0.05 }.count, 10)
    XCTAssertGreaterThan(bricks.filter { f.bodies[$0].isHeld && distance(f.bodies[$0].position, wall[$0].position) < 1e-3 }.count, 300)
    // Nothing goes on breaking for long after that.
    XCTAssertEqual(world.snapped.values.filter { $0 > 240 }.count, 0)
  }
  /// The same bits, whether a tick after a break is reached by playing, by jumping, once more after going back, or in another run.
  func testBreaksTheSameHoweverOneGetsThere() throws {
    let wall = Scenes.wall(8, 8), ball = Scenes.body(.sphere(0.1), [0.1, 0.25, 0.24], 20) { $0.velocity = [0, 0, -8] }, all = wall + [ball, Scenes.body(.plane, [0, -0.2, 0], 0)]
    let ties = Scenes.ties(wall, 0.3e6), played = try world(all, ties: ties), jumped = try world(all, ties: ties)
    var bits = [Data]()
    for tick in 0...90 { bits.append(try played.bits(at: tick)) }
    XCTAssertEqual(try jumped.bits(at: 90), bits[90])
    XCTAssertEqual(jumped.snapped, played.snapped)
    XCTAssertGreaterThan(played.snapped.count, 20)
    // Back to before the hit, and into the midst of it. An event that changes nothing drops all that came after.
    let snapped = played.snapped, first = snapped.values.min()!
    for back in [max(0, first - 1), first + 1, 20] {
      try played.changed(after: back)
      XCTAssertTrue(played.snapped.values.allSatisfy { $0 <= back })
      for tick in [back, back + 1, 30, 90] { XCTAssertEqual(try played.bits(at: tick), bits[tick], "\(tick) after \(back)") }
      XCTAssertEqual(played.snapped, snapped)
    }
  }

  // MARK: what they hold on to

  /// A long wall that nothing holds stands on the ground by what weighs on it, and nothing in it gives way.
  func testAFreeWallStands() throws {
    var wall = Scenes.wall(16, 10)
    wall[0] = Scenes.floor
    let world = try world(wall, ties: Scenes.ties(wall, 0.3e6), duration: 1200), f = try world.evaluate(at: Self.isSlow ? 120 : 1200)
    XCTAssertEqual(world.snapped, [:])
    for k in 1..<wall.count { XCTAssertEqual(f.bodies[k].position, wall[k].position, accuracy: 0.002) }
  }
  /// What is tied to something that moves by itself goes with it, and pushes what is loose as that does.
  func testGoesWithWhatMovesByItself() throws {
    let lift = Scenes.body(.box(half: [0.5, 0.1, 0.5]), Scenes.lift(0).position, 0), block = Scenes.body(.box(half: [0.1, 0.1, 0.1]), Scenes.lift(0).position + [0.35, 0.2, 0], 8)
    let box = Scenes.body(.box(half: [0.05, 0.05, 0.05]), block.position + [0, 0.15, 0], 1), world = try world([Scenes.floor, box, block, lift], ties: Scenes.ties([Scenes.floor, box, block, lift], 1e6), ways: [Scenes.lift])
    let f = try world.evaluate(at: 200), way = Scenes.lift(200)
    XCTAssertTrue(f.bodies[2].isHeld)
    XCTAssertEqual(f.bodies[2].position, way.position + way.rotation.act([0.35, 0.2, 0]), accuracy: 1e-4)
    XCTAssertEqual(f.bodies[1].position.y, way.position.y + 0.35, accuracy: 0.003)
    XCTAssertEqual(world.snapped, [:])
  }
  /// Ties that make no sense are refused, and those never hold that have nothing to hold: between two things that stand, or to what a joint or a group has.
  func testWhatTheyDoNotHold() throws {
    let two = Scenes.eight([0, 0.2, 0]), good = Scenes.ties(Array(two[0...1]), 1e6)[0]
    let wrong: [(inout BodyTie) -> Void] = [{ $0.two = $0.one }, { $0.two = 9 }, { $0.one = -1 }, { $0.area = 0 }, { $0.strength = 0 }, { $0.middle.x = .nan }, { $0.spread = .zero }]
    for change in wrong {
      var tie = good
      change(&tie)
      XCTAssertThrowsError(try BodyWorld.validate(two, ties: [tie]))
    }
    XCTAssertNoThrow(try BodyWorld.validate(two, ties: [good]))
    var stand = two
    for i in 0...1 { stand[i].settings.mass = 0 }
    XCTAssertEqual(try world([Scenes.floor] + stand, ties: [{ var t = good; (t.one, t.two) = (1, 2); return t }()]).evaluate(at: 10).bodies.count, 9)
    // The two of a group keep to it, with a body of its own that stands for it, and none for a tie.
    let grouped = Scenes.held(Array(two[0...1]), 100), world = try world([Scenes.floor] + grouped, ties: [{ var t = good; (t.one, t.two) = (1, 2); return t }()])
    XCTAssertEqual(world.count, 4)
    XCTAssertTrue(try world.body(1, at: 10).isHeld)
    XCTAssertEqual(world.snapped, [:])
  }

  /// A bond with a tension makes no group: its bodies go by themselves until somebody ties them, and with ties as one.
  func testABondWithATensionLeavesThemToTies() throws {
    let group = UUID(), two = Scenes.eight([0, 1, 0])[0...1].map { b in
      var b = b
      b.settings.bond = RigidBond(group: group, tension: 0.3)
      return b
    }
    let loose = try world(two), tied = try world(two, ties: Scenes.ties(two, 0.3e6))
    XCTAssertEqual(loose.count, 2)
    XCTAssertEqual(loose.bonds, [])
    XCTAssertFalse(try loose.body(0, at: 10).isHeld)
    XCTAssertEqual(tied.bonds, [])
    XCTAssertTrue(try tied.body(0, at: 10).isHeld)
  }
  /// What a bond and a body say of it is saved only when it is there, so that a scene from before is read and saved as it was.
  func testSettingsAreSavedAsBefore() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bond = RigidBond(group: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, strength: 3)
    XCTAssertEqual(String(decoding: try encoder.encode(bond), as: UTF8.self), #"{"group":"00000000-0000-0000-0000-000000000001","strength":3}"#)
    XCTAssertEqual(String(decoding: try encoder.encode(BodySettings(steps: 8, asShown: nil, linked: nil)), as: UTF8.self), #"{"steps":8}"#)
    XCTAssertNil(try JSONDecoder().decode(BodySettings.self, from: Data(#"{"steps":8}"#.utf8)).asShown)
    var settings = RigidSettings(mass: 2)
    XCTAssertFalse(String(decoding: try encoder.encode(settings), as: UTF8.self).contains("pieces"))
    settings.bond = RigidBond(group: UUID(), tension: 0.3)
    settings.bond?.isFree = true
    settings.bond?.gap = 0.02
    settings.pieces = true
    XCTAssertEqual(try JSONDecoder().decode(RigidSettings.self, from: encoder.encode(settings)), settings)
    XCTAssertNoThrow(try settings.validate())
    let wrong: [(inout RigidBond) -> Void] = [{ $0.tension = 0 }, { $0.tension = 1e6 }, { $0.tension = .nan }, { $0.gap = -1 }, { $0.gap = 2 }]
    for change in wrong {
      var other = settings
      change(&other.bond!)
      XCTAssertThrowsError(try other.validate())
    }
  }

  /// The GPU of others in the tests, which is this processor, takes a hundred times as long.
  private static var isSlow: Bool {
    #if METAL_STAND_IN
    true
    #else
    false
    #endif
  }
}
