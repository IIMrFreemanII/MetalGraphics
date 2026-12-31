#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Bodies that move by themselves: doors with keys, lifts, parts of machines, limbs (docs/Physics.md ▸ What moves by itself).
final class BodyWayTests: XCTestCase {
  private let cube: RigidShape = .box(half: [0.1, 0.1, 0.1])

  /// How deep the corners of a crate are in a door, in metres, and how deep the door's edges are in the crate, as if both stood upright.
  private func depth(_ crate: RigidPose, _ half: Float, in door: RigidPose, _ size: V) -> Float {
    func inside(_ p: V, _ h: V) -> Float { max(0, min(h.x - abs(p.x), h.z - abs(p.z))) }
    var deepest: Float = 0
    for x in [Float(-1), 1] { for z in [Float(-1), 1] {
      deepest = max(deepest, inside(door.rotation.inverse.act(crate.position + crate.rotation.act(V(x, 0, z) * half) - door.position), size))
      deepest = max(deepest, inside(crate.rotation.inverse.act(door.position + door.rotation.act(V(x, 0, z) * size) - crate.position), V(repeating: half)))
    } }
    return deepest
  }

  /// A door pushes a crate as far as it opens, and never lies in it.
  func testADoorPushesACrate() throws {
    let (door, crate) = Scenes.door, world = try world([Scenes.floor, crate, door], ways: [Scenes.opens])
    var deepest: Float = 0, last = V.zero, touched = 0
    for tick in 1...240 {
      let f = try world.evaluate(at: tick), it = f.bodies[1], there = f.bodies[2], now = Scenes.opens(tick)
      XCTAssertEqual(there.position, now.position, "The door is where it has to be, at tick \(tick).")
      XCTAssertGreaterThan(abs(dot(there.rotation.vector, now.rotation.vector)), 0.999999)
      deepest = max(deepest, depth(it, 0.2, in: there, [0.45, 1, 0.02]))
      if f.points > 4 { touched += 1 }
      last = it.position
    }
    print("MEASURED \(name): \(deepest * 1000) mm deep, \(touched) ticks at the door, the crate at \(last)")
    XCTAssertLessThan(deepest, 0.002)
    XCTAssertGreaterThan(touched, 30)
    // The door is open: along +z, with its far side at x = 0.02. The crate is beyond it, or was turned aside.
    XCTAssertLessThan(last.x + 0.2, 0.65 + 0.2)
    XCTAssertGreaterThan(length(V(last.x, 0, last.z) - V(0.65, 0, 0.32)), 0.3)
    XCTAssertEqual(try world.body(1, at: 720).position.y, 0.2, accuracy: 0.002)
    XCTAssertEqual(try world.body(1, at: 720).velocity, .zero, accuracy: 1e-3)
  }
  /// What stands on a lift goes up with it, and what stands on a turntable goes round with it as long as friction holds it.
  func testTheyCarry() throws {
    let plate = Scenes.body(.box(half: [0.4, 0.05, 0.4]), Scenes.lift(0).position, 0), crate = Scenes.body(cube, [3.2, 0.35, 0.1])
    let up = try world([Scenes.floor, crate, plate], ways: [Scenes.lift])
    for tick in [60, 120, 180, 240, 400] {
      let now = Scenes.lift(tick), b = try up.body(1, at: tick), there = now.position + now.rotation.act([0.2, 0.15, 0.1])
      XCTAssertLessThan(distance(b.position, there), 0.004, "\(tick)")
      if tick == 120 { XCTAssertEqual(b.velocity.y, 0.3, accuracy: 0.01) }
    }
    // 2 turns a second at 0.2 m would need a friction of 3.2: it slides off. A third of a turn needs 0.09. It takes a second to turn as fast as that.
    for (turns, stays) in [(Float(0.33), true), (2, false)] {
      let table = Scenes.body(.box(half: [0.4, 0.05, 0.4]), [0, 0.2, 0], 0)
      func way(_ tick: Int) -> BodyPlace {
        let t = Float(tick) / 120
        return BodyPlace([0, 0.2, 0], simd_quatf(angle: turns * 2 * .pi * (t < 1 ? t * t / 2 : t - 0.5), axis: [0, 1, 0]))
      }
      let round = try world([Scenes.floor, Scenes.body(cube, [0.2, 0.35, 0]), table], ways: [way])
      let b = try round.body(1, at: 480), there = way(480).rotation.act([0.2, 0.15, 0]) + [0, 0.2, 0]
      print("MEASURED \(name): at \(turns) turns a second \(distance(b.position, there) * 1000) mm from where it stood on it")
      XCTAssertEqual(distance(b.position, there) < 0.003, stays, "\(turns) turns a second: \(b.position), not \(there)")
    }
  }
  /// A walk that begins again goes a step and is back at once: what stands beside it is pushed on the way, and not when it is back.
  func testAJumpPushesNothing() throws {
    let foot = Scenes.body(cube, [-0.4, 0.1, 0], 0), crate = Scenes.body(cube, [0, 0.1, 0], 5)
    func way(_ tick: Int) -> BodyPlace { BodyPlace([-0.4 + 0.3 * Float(tick % 60) / 60, 0.1, 0], jumps: tick % 60 == 0) }
    let world = try world([Scenes.floor, crate, foot], ways: [way])
    var last = Float(0)
    for tick in 1...360 {
      let x = try world.body(1, at: tick).position.x
      XCTAssertGreaterThan(x, last - 1e-3, "Nothing pulls it back, at tick \(tick).")
      XCTAssertLessThan(x - last, 0.02, "Nor does anything throw it.")
      last = max(last, x)
    }
    // Pushed to 9.5 cm at 0.6 m/s, it slides on for 3 cm.
    XCTAssertEqual(last, 0.095 + 0.6 * 0.6 / (2 * 0.6 * 9.81), accuracy: 0.003)
    // It jumps to the other side of a crate. Without the word that it does it would go through its place at 100 m/s and take it along.
    for jumps in [true, false] {
      func over(_ tick: Int) -> BodyPlace { tick < 60 ? way(tick) : BodyPlace([-1.2, 0.1, 0], jumps: jumps && tick == 60) }
      let world = try self.world([Scenes.floor, Scenes.body(cube, [-0.7, 0.1, 0], 5), foot], ways: [over]), x = try world.body(1, at: 200).position.x
      if jumps { XCTAssertEqual(x, -0.7, accuracy: 1e-3) } else { XCTAssertLessThan(x, -1.3) }
    }
  }
  /// A part that is not there for a while: what lay on it falls, and what lies where it comes back is not thrown to where it came from.
  func testWhatIsAwayPushesNothing() throws {
    let plate = Scenes.body(.box(half: [0.3, 0.05, 0.3]), [0, 0.3, 0], 0), crate = Scenes.body(cube, [0, 0.451, 0], 5)
    let world = try world([Scenes.floor, crate, plate], ways: [{ tick in (60..<240).contains(tick) ? .away : BodyPlace([0, 0.3, 0]) }])
    XCTAssertEqual(try world.body(1, at: 59).position, [0, 0.45, 0], accuracy: 1e-3)
    XCTAssertEqual(try world.body(1, at: 239).position, [0, 0.1, 0], accuracy: 1e-3)
    // Its lower side is 5 cm above the crate's upper one.
    XCTAssertEqual(try world.body(1, at: 400).position, [0, 0.1, 0], accuracy: 1e-3)
    XCTAssertEqual(try world.body(2, at: 400).position, [0, 0.3, 0], accuracy: 1e-6)
    XCTAssertEqual(try world.body(1, at: 400).velocity, .zero, accuracy: 1e-3)
  }
  /// However one gets to a tick, and whatever is not known yet when it is asked for.
  func testTheSameHoweverOneGetsThere() throws {
    let (door, crate) = Scenes.door, all = [Scenes.floor, crate, door]
    let straight = try world(all, ways: [Scenes.opens]), end = try straight.bits(at: 720), middle = try straight.bits(at: 77)
    let steps = try world(all, ways: [Scenes.opens])
    for tick in 0...130 { _ = try steps.poseBuffer(at: tick) }
    XCTAssertEqual(try steps.bits(at: 77), middle)
    XCTAssertEqual(try steps.bits(at: 720), end)
    XCTAssertEqual(try steps.bits(at: 77), middle)
    // A machine that is worked out beside it, and has not got farther than some tick.
    let late = try world(all, ways: [Scenes.opens])
    var known = 50, waited = 0
    late.places = { tick, waits in
      if waits { known = max(known, tick); waited += 1 }
      return tick <= known ? [Scenes.opens(tick)] : nil
    }
    // However slow the GPU is.
    func gets(to far: Int) throws -> Int {
      for _ in 0..<200 { let got = try late.advance(to: 200, within: 0.05); if got >= far { return got } }
      return 0
    }
    XCTAssertEqual(try gets(to: 50), 50)
    XCTAssertEqual(try late.advance(to: 200, within: 0), 50)
    known = 90
    XCTAssertEqual(try gets(to: 90), 90)
    XCTAssertEqual(waited, 0)
    XCTAssertEqual(try late.bits(at: 77), middle)
    XCTAssertEqual(try late.bits(at: 720), end)
    XCTAssertGreaterThan(waited, 0)
  }
  /// The door goes another way from a tick on: what came before stays, and what came after is as if it had always been so.
  func testItGoesAnotherWay() throws {
    let (door, crate) = Scenes.door, all = [Scenes.floor, crate, door]
    func stops(_ tick: Int) -> BodyPlace { Scenes.opens(min(tick, 70)) }
    let world = try world(all, ways: [Scenes.opens]), other = try self.world(all, ways: [stops])
    let before = try world.bits(at: 70), after = try world.bits(at: 200), first = world.version
    world.places = { tick, _ in [stops(tick)] }
    try world.changed(after: 70)
    XCTAssertNotEqual(world.version, first)
    XCTAssertEqual(world.through, 70)
    XCTAssertEqual(try world.bits(at: 70), before)
    XCTAssertNotEqual(try world.bits(at: 200), after)
    XCTAssertEqual(try world.bits(at: 200), try other.bits(at: 200))
    // What water pushed after that is forgotten, and may be told anew.
    try other.push(at: 200, [(1, [0, 1, 0], .zero)])
    XCTAssertEqual(try other.body(1, at: 201).velocity.y, 1, accuracy: 0.1)
    try other.changed(after: 100)
    XCTAssertEqual(other.pushed, 100)
    XCTAssertEqual(try other.bits(at: 201), try world.bits(at: 201))
  }
  /// What hangs on something that moves goes with it, and a chain on it as well.
  func testTheyPullWhatHangsOnThem() throws {
    for linked in [true, false] {
      let hook = Scenes.body(.sphere(0.05), [0, 3, 0], 0)
      let upper = Scenes.body(cube, [0, 2.5, 0]) { $0.joints = [RigidJoint(target: hook.id, kind: .ball, anchor: [0, 0.5, 0])] }
      let lower = Scenes.body(cube, [0, 2, 0]) { $0.joints = [RigidJoint(target: upper.id, kind: .ball, anchor: [0, 0.25, 0], otherAnchor: [0, -0.25, 0])] }
      // Two metres to the side in two seconds, then it stands.
      func way(_ tick: Int) -> BodyPlace { let t = min(1, Float(tick) / 240); return BodyPlace([2 * t * t * (3 - 2 * t), 3, 0]) }
      let world = try world([Scenes.floor, upper, lower, hook], ways: [way], linked: linked)
      var most: Float = 0
      for tick in stride(from: 0, through: 720, by: 5) {
        let f = try world.evaluate(at: tick), a = f.bodies[1], b = f.bodies[2]
        most = max(most, distance(a.position + a.rotation.act([0, 0.5, 0]), way(tick).position), distance(b.position + b.rotation.act([0, 0.25, 0]), a.position + a.rotation.act([0, -0.25, 0])))
      }
      XCTAssertLessThan(most, 0.002)
      XCTAssertGreaterThan(try world.body(2, at: 300).position.x, 1.2)
    }
  }
  /// A ball that rolls lies as deep as one that rests, however fast it is, and is held back by what `rolling` says and by nothing else.
  func testWhatRolls() throws {
    func ball(_ r: Float, _ v: Float, _ rolling: Float?, at: V = .zero) -> RigidBody {
      Scenes.body(.sphere(r), at + [0, r, 0]) { $0.rolling = rolling; $0.velocity = [v, 0, 0]; $0.angular = [0, 0, -v / r] }
    }
    for (r, v) in [(Float(0.1), Float(1)), (0.1, 10), (0.03, 3), (0.5, 15)] {
      let world = try world([Scenes.floor, ball(r, v, 0.01), ball(r, v, 0, at: [0, 0, 3])])
      var deepest: Float = 0
      for tick in stride(from: 100, through: 720, by: 20) { deepest = max(deepest, r - (try world.body(1, at: tick).position.y)) }
      let one = try world.body(1, at: 720), free = try world.body(2, at: 720)
      XCTAssertLessThan(deepest, 0.00025, "\(r) m at \(v) m/s")
      XCTAssertEqual(one.velocity.x, v - 5 / 7 * 0.01 * 9.81 * 6, accuracy: 0.01)
      XCTAssertEqual(-one.angular.z * r, one.velocity.x, accuracy: 0.005 * v)
      XCTAssertEqual(free.velocity.x, v, accuracy: 0.002 * v)
      XCTAssertEqual(free.position.x, 6 * v, accuracy: 0.01 * v)
    }
    // On a slope of 2%: 1% holds back half of what pulls, 3% all of it.
    let a = atan(Float(0.02)), down = V(9.81 * sin(a), -9.81 * cos(a), 0)
    let slope = try world([Scenes.floor, ball(0.1, 0, 0.01), ball(0.1, 0, 0.03, at: [0, 0, 3])], gravity: down)
    XCTAssertEqual(try slope.body(1, at: 720).velocity.x, 5 / 7 * 9.81 * 0.01 * 6, accuracy: 0.01)
    XCTAssertEqual(try slope.body(2, at: 720).position.x, 0, accuracy: 0.001)
    // On a carpet the floor holds it back.
    var carpet = Scenes.floor
    carpet.settings.rolling = 0.05
    XCTAssertEqual(try world([carpet, ball(0.1, 3, 0.01)]).body(1, at: 240).velocity.x, 3 - 5 / 7 * 0.05 * 9.81 * 2, accuracy: 0.01)
    // One that spins on its spot comes to rest too.
    let top = try world([Scenes.floor, Scenes.body(.sphere(0.1), [0, 0.1, 0]) { $0.angular = [0, 10, 0] }])
    XCTAssertEqual(try top.body(1, at: 720).angular, .zero, accuracy: 0.01)
  }
  /// A scene from before there was a number for rolling has none, and is saved without one.
  func testRollingInAScene() throws {
    var settings = RigidSettings(mass: 2)
    XCTAssertEqual(settings.rolling, 0.01)
    XCTAssertEqual(RigidSettings(mass: 0).rolling, 0)
    XCTAssertEqual(try JSONDecoder().decode(RigidSettings.self, from: JSONEncoder().encode(settings)), settings)
    settings.rolling = nil
    let text = try JSONEncoder().encode(settings)
    XCTAssertFalse(try XCTUnwrap(String(data: text, encoding: .utf8)).contains("rolling"))
    XCTAssertEqual(try JSONDecoder().decode(RigidSettings.self, from: text), settings)
    settings.rolling = 1.5
    XCTAssertThrowsError(try settings.validate())
  }
  func testWhatCannotMoveByItself() throws {
    let crate = Scenes.body(cube, .zero), post = Scenes.body(cube, [1, 0, 0], 0)
    guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    for (bodies, driven) in [([crate, post], [0]), ([crate, post], [2]), ([crate, post], [1, 1]), ([crate, Scenes.floor], [1])] {
      XCTAssertThrowsError(try BodyWorld(bodies, driven: driven, on: device))
    }
    let world = try BodyWorld([crate, post], driven: [1], on: device)
    // It stands where it is as long as nobody says where it goes.
    XCTAssertEqual(try world.body(1, at: 20).position, [1, 0, 0])
    for wrong in [[BodyPlace](), [BodyPlace([.nan, 0, 0])], [BodyPlace(.zero, simd_quatf(ix: 0, iy: 0, iz: 0, r: 2))]] {
      let world = try BodyWorld([crate, post], driven: [1], on: device)
      world.places = { _, _ in wrong }
      XCTAssertThrowsError(try world.body(1, at: 20))
    }
  }
}
