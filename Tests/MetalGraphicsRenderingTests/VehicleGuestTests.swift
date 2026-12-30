import MetalGraphicsGeometry
import MetalGraphicsMachines
import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

/// A vehicle among a scene's solid bodies (docs/Physics.md ▸ What has a solver of its own).
final class VehicleGuestTests: XCTestCase {
  private typealias V = SIMD3<Float>
  /// The small car of the recipes' tests, at speed, and looking along -z where it is turned by 90 degrees.
  private func vehicle(speed: Float = 14, at root: SceneTransform = SceneTransform(position: [0, 0, 5], rotation: [0, 90, 0]), keys: [String: [RigKey]]? = nil) throws -> SceneObject {
    var o = SceneObject(shape: .cube, name: "Car", transform: root)
    o.assembly = try AssemblyInstance(AssemblyDefinition(source: "", recipe: ChassisRecipeTests.car(.init(speed: speed, bumper: true))), keys: keys)
    return o
  }
  private func thing(_ name: String, _ at: V, _ settings: (inout RigidSettings) -> Void = { _ in }) -> SceneObject {
    var o = SceneObject(shape: .cube, name: name, transform: SceneTransform(position: at, scale: [0.4, 0.4, 0.4]))
    o.physics = RigidSettings(mass: 10)
    settings(&o.physics!)
    return o
  }
  private func held(_ settings: inout RigidSettings) { settings.bond = RigidBond(group: UUID(), strength: 1, tension: 0.3) }

  private func body(_ shape: RigidShape, _ at: V, _ mass: Float, _ settings: (inout RigidSettings) -> Void = { _ in }) -> RigidBody {
    var s = RigidSettings(mass: mass)
    s.friction = 0.6
    settings(&s)
    return RigidBody(shape: shape, position: at, settings: s)
  }
  /// The car and the world that it goes through, whose first body is the floor.
  private struct Drive {
    let root: SceneObject, pose: AssemblyPose, guest: VehicleGuest, world: BodyWorld
    func reading(_ tick: Int) throws -> MachineState {
      _ = try world.evaluate(at: tick)
      pose.evaluate(root.transform, tick: tick)
      return try XCTUnwrap(pose.machineState)
    }
    func speed(_ tick: Int) throws -> Double { try XCTUnwrap(reading(tick).vehicle).speed.x }
    /// How far its frame has got along -z.
    func front(_ tick: Int) throws -> Float {
      let frame = try world.evaluate(at: tick)
      var least = Float.infinity
      for (k, body) in zip(world.guests[0].bodies, guest.bodies) {
        guard case .convex(let points) = body.shape else { continue }
        for p in points { least = min(least, (frame.bodies[k].position + frame.bodies[k].rotation.act(p)).z) }
      }
      return -least
    }
    /// How fast all that it weighs goes along -z.
    func flow(_ tick: Int) throws -> Double {
      _ = try world.evaluate(at: tick)
      return -(try guest.motion(at: tick)).speed.z
    }
  }
  private func drive(_ car: SceneObject, _ bodies: [RigidBody], ties: [BodyTie] = [], duration: Int = 720) throws -> Drive {
    let around = SceneSurroundings(of: car, in: [car, thing("held", [0, 50, 0], held)], BodySettings())
    let pose = try AssemblyPose(car.assembly!, root: car, among: around), guest = try XCTUnwrap(VehicleGuest(pose))
    let all = [body(.plane, .zero, 0)] + bodies, numbers = Array(all.count..<all.count + guest.bodies.count)
    return Drive(root: car, pose: pose, guest: guest, world: try BodyWorld(all + guest.bodies, ties: ties, duration: duration, guests: [guest.guest(numbers, passes: [0])]))
  }
  private func wall(_ long: Int, _ high: Int, z: Float, mass: Float = 3.9) -> [RigidBody] {
    let half = V(0.125, 0.0325, 0.06)
    return (0..<high).flatMap { row in (0..<long).map { k in
      body(.box(half: half), [0.25 * (Float(k) - Float(long - 1) / 2 + (row % 2 == 0 ? 0 : 0.5)), 0.0325 + 0.065 * Float(row), z], mass)
    } }
  }
  /// Holds bricks, whose numbers begin at `first`, together by all faces that they share, and those of the lowest row to the floor.
  private func ties(_ bricks: [RigidBody], _ first: Int, _ strength: Float) -> [BodyTie] {
    func box(_ half: V, _ at: V) -> SharedFaces.Thing {
      let corners = (0..<8).map { V($0 & 1 == 0 ? -half.x : half.x, $0 & 2 == 0 ? -half.y : half.y, $0 & 4 == 0 ? -half.z : half.z) + at }
      return .init(positions: corners, indices: [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5])
    }
    let things = bricks.map { b in
      guard case .box(let half) = b.shape else { fatalError() }
      return box(half, b.position)
    }
    return SharedFaces.between(things + [box([50, 0.1, 50], [0, -0.1, 0])]).map { f in
      BodyTie(first + f.one, f.two == things.count ? 0 : first + f.two, middle: f.middle, normal: f.normal, area: f.area, spread: f.spread, skew: f.skew, strength: strength)
    }
  }

  func testWhoGoesAmongTheBodies() throws {
    let car = try vehicle(), free = thing("free", [0, 1, 0]), brick = thing("brick", [1, 1, 0], held), bodies = BodySettings()
    XCTAssertFalse(SceneSurroundings.goesAmong(bodies, [car, free]), "Its own solver takes what is only loose.")
    XCTAssertTrue(SceneSurroundings.goesAmong(bodies, [car, free, brick]))
    XCTAssertEqual(SceneSurroundings.loose(in: [car, free], bodies), [free.id])
    XCTAssertEqual(SceneSurroundings.loose(in: [car, free, brick], bodies), [])
    // As they were saved before there was more than that, and beside a hand.
    XCTAssertEqual(SceneSurroundings.loose(in: [car, free, brick]), [free.id])
    XCTAssertFalse(SceneSurroundings.goesAmong(BodySettings(asShown: nil), [car, free, brick]))
    var cell = SceneObject(shape: .cube)
    cell.rig = MotionRig(.workcell)
    XCTAssertFalse(SceneSurroundings.goesAmong(bodies, [car, free, brick, cell]))
    XCTAssertFalse(SceneSurroundings.goesAmong(bodies, [free, brick]))
    let hung = thing("hung", [2, 1, 0]) { $0.joints = [RigidJoint(target: free.id, kind: .ball)] }, hollow = thing("hollow", [2, 1, 0]) { $0.proxy = .exact }, many = thing("many", [2, 1, 0]) { $0.pieces = true }
    for more in [hung, hollow, many] { XCTAssertTrue(SceneSurroundings.goesAmong(bodies, [car, free, more]), more.name) }
    let slab = thing("slab", .zero) { $0.mass = 0 }
    XCTAssertFalse(SceneSurroundings.goesAmong(bodies, [car, free, slab]))
    let second = try vehicle(), around = SceneSurroundings(of: car, in: [slab, car, second, brick], bodies)
    XCTAssertTrue(around.isAmongBodies)
    XCTAssertFalse(around.isEmpty)
    XCTAssertEqual(around.groundIDs, [slab.id])
    XCTAssertFalse(SceneSurroundings(of: second, in: [slab, car, second, brick], bodies).isAmongBodies, "Only the first one does.")
    let pose = try AssemblyPose(car.assembly!, root: car, among: around)
    XCTAssertFalse(pose.fits(SceneSurroundings(of: car, in: [slab, car, second], bodies), at: car.transform))
    XCTAssertNotNil(VehicleGuest(pose))
    XCTAssertNil(VehicleGuest(try AssemblyPose(car.assembly!, root: car, among: SceneSurroundings(of: car, in: [car, free], bodies))))
  }

  func testItDrivesAsAloneWhereItTouchesNothing() throws {
    let car = try vehicle(at: SceneTransform(position: [20, 0, 5], rotation: [0, 40, 0]), keys: ["steer": [RigKey(0, 0), RigKey(1, 0.4), RigKey(2, -0.5)]])
    let one = try drive(car, [body(.box(half: [1, 1, 1]), [0, 1, 0], 50)], duration: 360), alone = try AssemblyPose(car.assembly!, root: car)
    for tick in [1, 60, 200, 360] {
      let now = try one.reading(tick)
      alone.evaluate(car.transform, tick: tick)
      XCTAssertEqual(now, alone.machineState, "\(tick)")
    }
    XCTAssertEqual(one.pose.objects.map(\.transform), alone.objects.map(\.transform))
    XCTAssertNil(one.guest.changed())
  }

  func testItPushesACrateAsItsOwnSolverDoes() throws {
    let car = try vehicle(), side: Float = 0.3, place = V(0.1, side, -2)
    let one = try drive(car, [body(.box(half: [side, side, side]), place, 120)])
    var crate = SceneObject(shape: .cube, name: "crate", transform: SceneTransform(position: place, scale: V(repeating: 2 * side)))
    crate.physics = RigidSettings(mass: 120)
    crate.physics!.friction = 0.6
    let own = try AssemblyPose(car.assembly!, root: car, among: SceneSurroundings(of: car, in: [car, crate], BodySettings()))
    for tick in [30, 60, 120, 240] {
      let speed = try one.speed(tick), there = try one.world.body(1, at: tick).position
      own.evaluate(car.transform, tick: tick)
      let other = try XCTUnwrap(own.machineState?.vehicle).speed.x, here = try XCTUnwrap(own.strewn[crate.id]).position
      print("MEASURED \(name) \(tick): \(speed) m/s and the crate at \(there), by its own solver \(other) m/s and \(here)")
      XCTAssertEqual(speed, other, accuracy: 0.3)
      XCTAssertEqual(distance(there, here), 0, accuracy: 0.08)
    }
    XCTAssertLessThan(try one.speed(240), 11, "It is slowed down by it.")
    XCTAssertNil(one.guest.changed())
  }

  func testItBreaksThroughAWall() throws {
    let bricks = wall(25, 20, z: -2), held = ties(bricks, 1, 3e5), car = try vehicle(speed: 13.9), one = try drive(car, bricks, ties: held)
    XCTAssertEqual(try one.speed(30), 13.9, accuracy: 0.2)
    let end = try one.world.evaluate(at: 240), ways = bricks.indices.map { distance(end.bodies[$0 + 1].position, bricks[$0].position) }, left = try one.speed(240)
    let stand = ways.count { $0 < 0.002 }, gone = ways.count { $0 > 0.05 }
    print("MEASURED \(name): \(stand) stand, \(gone) are gone, \(left) m/s are left, \(one.world.tickMilliseconds) ms a tick")
    XCTAssertGreaterThan(stand, 250)
    XCTAssertGreaterThan(gone, 40)
    XCTAssertTrue((7..<12.5).contains(left), "\(left)")
    // The same however one gets there.
    let again = try drive(car, bricks, ties: held)
    for tick in stride(from: 0, through: 200, by: 25) { _ = try again.reading(tick) }
    XCTAssertEqual(try again.reading(240), try one.reading(240))
    XCTAssertEqual(try again.reading(90), try one.reading(90), "back")
    let places = try again.world.evaluate(at: 240).bodies.map { [$0.position, $0.rotation.vector.lowHalf.x * V(1, 0, 0)] }
    XCTAssertEqual(places, end.bodies.map { [$0.position, $0.rotation.vector.lowHalf.x * V(1, 0, 0)] })
  }

  func testAWallThatHoldsStopsIt() throws {
    let bricks = wall(25, 20, z: -2), one = try drive(vehicle(speed: 10), bricks, ties: ties(bricks, 1, 1e12)), face: Float = 2 - 0.06
    let deepest = try stride(from: 0, through: 480, by: 1).map { try one.front($0) }.max()!, late = try one.front(360), later = try one.front(480)
    print("MEASURED \(name): \((deepest - face) * 1000) mm deep, \((late - face) * 1000) and \((later - face) * 1000) mm later, \(try one.speed(60)) and \(try one.speed(480)) m/s")
    XCTAssertGreaterThan(deepest, face - 0.002, "It gets there.")
    XCTAssertLessThan(deepest, face + 0.02)
    XCTAssertLessThan(later, face + 0.001)
    XCTAssertEqual(try one.speed(480), 0, accuracy: 0.3)
    let end = try one.world.evaluate(at: 480)
    for i in bricks.indices { XCTAssertEqual(distance(end.bodies[i + 1].position, bricks[i].position), 0, accuracy: 1e-4) }
  }

  func testWhatHangsIsPushed() throws {
    // 60 kg on a rod of 2 m, as high as its front.
    let at = V(0, 0.4, -2), top = body(.box(half: [0.1, 0.1, 0.1]), at + [0, 2.1, 0], 0)
    let ball = body(.sphere(0.2), at, 60) { $0.joints = [RigidJoint(target: top.id, kind: .ball, anchor: [0, 2, 0], otherAnchor: [0, -0.1, 0])] }
    let one = try drive(vehicle(speed: 8), [top, ball]), before = try one.speed(20)
    var highest: Float = 0, slowest = Double.infinity
    for tick in stride(from: 0, through: 240, by: 4) {
      let now = try one.world.body(2, at: tick)
      XCTAssertEqual(distance(now.position, at + [0, 2, 0]), 2, accuracy: 0.02, "\(tick)")
      highest = max(highest, now.position.y - at.y)
      slowest = min(slowest, try one.speed(tick))
    }
    print("MEASURED \(name): \(highest) m up, from \(before) to \(slowest) m/s")
    XCTAssertGreaterThan(highest, 0.8)
    XCTAssertLessThan(slowest, before - 0.5)
  }

  /// A push outside is one inside, however large and however turned it stands.
  func testPushesAreTheSameAtAnySize() throws {
    for size in [Float(0.5), 1, 2] {
      let car = try vehicle(speed: 6 / size, at: SceneTransform(position: [0, 0, 5], rotation: [0, 90, 0], scale: V(repeating: size)))
      // It does not rub, so that only the car pushes it along.
      let one = try drive(car, [body(.sphere(0.3 * size), [0, 0.3 * size, 0], 200) { $0.friction = 0 }])
      let mass = one.pose.instance.definition.machineMasses.values.reduce(0, +)
      XCTAssertEqual(try one.flow(1), 6, accuracy: 0.05)
      var before = 0.0
      for tick in 1...240 {
        let now = try one.flow(tick), ball = Double(-(try one.world.body(1, at: tick)).velocity.z)
        if ball > 0.5 {
          let lost = mass * (before - now), got = 200 * ball
          print("MEASURED \(name) \(size): it lost \(lost) N·s and the ball got \(got) by tick \(tick)")
          // Its wheels turn on as fast as before and push it a little in that tick: by no more than they grip, which is 53 N·s.
          XCTAssertEqual(lost, got, accuracy: 0.02 * got)
          break
        }
        XCTAssertLessThan(tick, 240)
        before = now
      }
    }
  }
}
