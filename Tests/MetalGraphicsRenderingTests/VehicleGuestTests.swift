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
  private func drive(_ car: SceneObject, _ bodies: [RigidBody], ties: [BodyTie] = [], duration: Int = 720, driven: [Int] = [], cloths: [BodyCloth] = []) throws -> Drive {
    let around = SceneSurroundings(of: car, in: [car, thing("held", [0, 50, 0], held)], BodySettings())
    let pose = try AssemblyPose(car.assembly!, root: car, among: around), guest = try XCTUnwrap(VehicleGuest(pose))
    let all = [body(.plane, .zero, 0)] + bodies, numbers = Array(all.count..<all.count + guest.bodies.count)
    return Drive(root: car, pose: pose, guest: guest, world: try BodyWorld(all + guest.bodies, ties: ties, duration: duration, driven: driven, guests: [guest.guest(numbers, passes: [0], among: all + guest.bodies)], cloths: cloths))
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
    // Its own solver knows no ropes, and would let go of what is tied to one.
    let rope = thing("rope", [2, 1, 0]) { $0.rope = RigidRope(first: .init(target: free.id, at: .zero)) }
    XCTAssertTrue(SceneSurroundings.goesAmong(bodies, [car, rope]))
    XCTAssertEqual(SceneSurroundings.loose(in: [car, free, rope]), [])
    XCTAssertEqual(SceneSurroundings.loose(in: [car, free, thing("other", [2, 1, 0]) { $0.rope = RigidRope() }]), [free.id])
    // Nor cloth.
    let sheet = thing("sheet", [2, 1, 0]) { $0.cloth = RigidCloth(pins: [.init("top", to: free.id)]) }
    XCTAssertTrue(SceneSurroundings.goesAmong(bodies, [car, sheet]))
    XCTAssertEqual(SceneSurroundings.loose(in: [car, free, sheet]), [])
    // Stones that are strewn fall when the stone does, whatever they lie on.
    let stone = thing("stone", [3, 1, 0]), post = thing("post", [4, 0, 0]) { $0.mass = 0 }
    var places = CopyPlaces(), hill = SceneObject(shape: .cube, name: "hill")
    places.add([0, 1, 0], simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: 1, name: 0)
    hill.copies = [ObjectCopies(of: stone.id, places: places)]
    XCTAssertTrue(SceneSurroundings.goesAmong(bodies, [car, stone, hill]))
    hill.copies = [ObjectCopies(of: post.id, places: places)]
    XCTAssertTrue(SceneSurroundings.goesAmong(bodies, [car, free, post, hill]))
    hill.copies = [ObjectCopies(of: SceneObject(shape: .cube).id, places: places)]
    XCTAssertFalse(SceneSurroundings.goesAmong(bodies, [car, free, post, hill]))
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
    // One with nothing solid to run into them with stays as it is.
    var bare = car
    bare.assembly = try AssemblyInstance(AssemblyDefinition(source: "", recipe: ChassisRecipeTests.car(.init(speed: 14))))
    XCTAssertFalse(SceneSurroundings.goesAmong(bodies, [bare, free, brick]))
    XCTAssertEqual(SceneSurroundings.loose(in: [bare, free, brick], bodies), [free.id])
  }
  /// A curtain that it drives through lies on all of it that shows, its wheels too, and not on what it bumps into other things with.
  func testACurtainLiesOnAllOfIt() throws {
    let wide = 41, high = 17, gap: Float = 0.06
    let points = (0..<wide * high).map { V(gap * (Float($0 % wide) - 20), 1.1 - gap * Float($0 / wide), 2.5) }
    let triangles = (0..<(wide - 1) * (high - 1)).flatMap { k -> [SIMD3<UInt32>] in
      let a = UInt32(k / (wide - 1) * wide + k % (wide - 1)), b = a + UInt32(wide)
      return [[a, b, a + 1], [a + 1, b, b + 1]]
    }
    let drive = try drive(vehicle(), [], cloths: [BodyCloth(points: points, triangles: triangles, pins: (0..<wide).map { ClothPin($0) })])
    func frame(_ tick: Int) throws -> RigidPose { try drive.world.evaluate(at: tick).bodies[drive.world.guests[0].bodies[0]] }
    let still = try frame(0), cube = (0..<8).map { V($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5) }
    drive.pose.evaluate(drive.root.transform, tick: 0)
    // Its parts, as they lie to its frame before its wheels turn.
    let parts = drive.pose.objects.flatMap { o -> [V] in
      (o.mesh?.positions ?? cube).map {
        let p = o.transform.matrix * SIMD4($0, 1)
        return still.rotation.inverse.act(V(p.x, p.y, p.z) - still.position)
      }
    }
    func front(_ tick: Int) throws -> Float { let now = try frame(tick); return parts.map { (now.position + now.rotation.act($0)).z }.min()! }
    let tick = try XCTUnwrap(try (0..<240).first { try front($0) < 2 }), now = try front(tick), cloth = try drive.world.points(of: 0, at: tick).map(\.z).min()!
    print("MEASURED at tick \(tick) its parts come to \(now) m, its frame to \(-(try drive.front(tick))) m and the curtain to \(cloth) m")
    XCTAssertGreaterThan(abs(now + (try drive.front(tick))), 0.1)
    // It is thrown a little ahead.
    XCTAssertLessThan(cloth, now + 0.002)
    XCTAssertGreaterThan(cloth, now - 0.05)
  }
  /// What falls beside it lies as high as it stands itself, however it is placed. When it begins on something that is marked as ground, there is only a floor far below.
  func testWhereItsLevelGroundIs() throws {
    let brick = thing("brick", [1, 1, 0], held), bodies = BodySettings()
    func level(_ place: SceneTransform, _ more: [SceneObject] = []) throws -> RigidBody {
      let car = try vehicle(at: place), pose = try AssemblyPose(car.assembly!, root: car, among: SceneSurroundings(of: car, in: [car, brick] + more, bodies)), guest = try XCTUnwrap(VehicleGuest(pose))
      XCTAssertTrue(guest.run.isLed)
      return guest.level
    }
    func up(_ b: RigidBody) -> V { b.rotation.act([0, 1, 0]) }
    let plain = try level(SceneTransform(position: [2, 0, 5], rotation: [0, 90, 0]))
    XCTAssertEqual(plain.shape, .plane)
    XCTAssertEqual(plain.settings.mass, 0)
    XCTAssertEqual(plain.position.y, 0, accuracy: 1e-5)
    XCTAssertLessThan(distance(up(plain), [0, 1, 0]), 1e-5)
    XCTAssertEqual(try level(SceneTransform(position: [2, 0.7, 5], rotation: [0, 30, 0], scale: [2, 2, 2])).position.y, 0.7, accuracy: 1e-5)
    let tipped = try level(SceneTransform(position: [0, 1, 0], rotation: [0, 0, 10]))
    XCTAssertLessThan(distance(up(tipped), V(-sin(Float.pi / 18), cos(Float.pi / 18), 0)), 1e-5)
    XCTAssertEqual(dot(tipped.position - V(0, 1, 0), up(tipped)), 0, accuracy: 1e-5)
    // A road beside it, and one under all its wheels.
    var road = thing("road", [40, -0.5, 0]) { $0.mass = 0 }
    road.transform.scale = [30, 1, 30]
    XCTAssertEqual(try level(SceneTransform(position: [0, 0, 5]), [road]).position.y, -1, accuracy: 1e-5)
    road.transform.position.x = 0
    XCTAssertEqual(try level(SceneTransform(position: [0, 0, 5]), [road]).position.y, -21, accuracy: 1e-4)
  }

  /// That comes into the world with it, unless a plane already lies there: what lies on both would be held twice.
  func testItsLevelGroundComesAlong() throws {
    let car = try vehicle(), brick = thing("brick", [1, 1, 0], held)
    func joined(_ ground: [RigidBody]) throws -> (all: [RigidBody], guest: BodyGuest) {
      let guest = try XCTUnwrap(VehicleGuest(try AssemblyPose(car.assembly!, root: car, among: SceneSurroundings(of: car, in: [car, brick], BodySettings()))))
      var all = [body(.sphere(0.2), [0, 3, 0], 1)] + ground
      let made = guest.join(&all, on: Set(1..<all.count))
      XCTAssertEqual(all.suffix(guest.bodies.count).map(\.id), guest.bodies.map(\.id))
      XCTAssertEqual(made.bodies, Array(all.count - guest.bodies.count..<all.count))
      all.removeLast(guest.bodies.count)
      XCTAssertNoThrow(try BodyWorld(all + guest.bodies, guests: [made]))
      return (all, made)
    }
    let alone = try joined([])
    XCTAssertEqual(alone.all.count, 2)
    XCTAssertEqual(alone.all[1].shape, .plane)
    XCTAssertEqual(alone.all[1].position.y, 0, accuracy: 1e-6)
    XCTAssertEqual(alone.guest.passes, [1])
    let plane = body(.plane, [3, 0.0002, 2], 0), low = body(.plane, [3, -0.5, 2], 0), slab = body(.box(half: [2, 0.2, 2]), [0, -0.2, 0], 0)
    XCTAssertEqual(try joined([plane]).all.count, 2)
    XCTAssertEqual(try joined([slab, plane]).guest.passes, [1, 2])
    for ground in [[low], [slab], [slab, low]] {
      let (all, guest) = try joined(ground)
      XCTAssertEqual(all.count, 2 + ground.count)
      XCTAssertEqual(all.last!.position.y, 0, accuracy: 1e-6)
      XCTAssertEqual(guest.passes, Set(1...ground.count + 1))
    }
    let (shape, center) = try RigidShape.standing([[-5, 0, -5], [5, 0, -5], [5, 0, 5], [-5, 0, 5]], [0, 2, 1, 0, 3, 2]), sheet = try joined([body(shape, center, 0)])
    XCTAssertEqual(sheet.all.count, 3)
    XCTAssertEqual(sheet.all[2].position.y, -0.003, accuracy: 1e-6)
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
    XCTAssertTrue((6..<12.5).contains(left), "\(left)")
    // What its frame and its wheels give the bricks they lose themselves, and no more comes out of it.
    let mass = one.pose.instance.definition.machineMasses.values.reduce(0, +), start = try mass * one.flow(30)
    var most = 0.0
    for tick in stride(from: 32, through: 240, by: 4) {
      let flow = try one.world.evaluate(at: tick).bodies[1...bricks.count].reduce(0.0) { $0 - 3.9 * Double($1.velocity.z) }
      most = max(most, try flow + mass * one.flow(tick))
    }
    print("MEASURED \(name): \(start) N·s before, and never more than \(most)")
    // When it is slowed down its wheels still turn as fast as before, and push it on: four of 0.5 kg·m² that lose 5 m/s at their tread give 120 N·s.
    XCTAssertLessThan(most, start + 120)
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

  /// The highest that a wheel rises on the way, and the fastest that one of the bodies after the floor goes.
  private func over(_ one: Drive, _ bodies: Int, to end: Int) throws -> (lift: Double, fastest: Float) {
    var most = (lift: 0.0, fastest: Float(0))
    for tick in 0...end {
      most.lift = max(most.lift, try XCTUnwrap(one.reading(tick).vehicle).wheels.map(\.lift).max()!)
      most.fastest = max(most.fastest, try one.world.evaluate(at: tick).bodies[1...bodies].map { length($0.velocity) }.max()!)
    }
    return most
  }
  private func same(_ a: RigidFrame, _ b: RigidFrame) -> Bool { a.bodies.map(\.position) == b.bodies.map(\.position) && a.bodies.map(\.rotation.vector) == b.bodies.map(\.rotation.vector) }

  /// Bricks lie in its way: loose ones bear it nearly as well as those that cannot give way, and stay about where they are.
  func testItRollsOverBricks() throws {
    func bricks(_ mass: Float) -> [RigidBody] { (0..<12).map { k in body(.box(half: [0.125, 0.0325, 0.06]), [k % 2 == 0 ? -0.68 : 0.68, 0.0325, 1.5 - 0.5 * Float(k / 2)], mass) } }
    let car = try vehicle(speed: 5), loose = try drive(car, bricks(3.9)), fixed = try drive(car, bricks(0))
    let a = try over(loose, 12, to: 360), b = try over(fixed, 12, to: 360), end = try loose.world.evaluate(at: 360)
    let ways = zip(end.bodies[1...12], bricks(1)).map { distance($0.position, $1.position) }, left = (try loose.speed(360), try fixed.speed(360))
    print("MEASURED \(name): its wheels rise by \(1000 * a.lift) mm, on fixed ones by \(1000 * b.lift), the bricks go at \(a.fastest) m/s at most and end \(ways.map { Int(1000 * $0) }) mm away, \(left) m/s are left, \(loose.world.tickMilliseconds) ms a tick")
    XCTAssertEqual(a.lift, b.lift, accuracy: 0.25 * b.lift)
    XCTAssertEqual(left.0, left.1, accuracy: 0.3)
    XCTAssertLessThan(a.fastest, 2.5, "None is kicked away.")
    XCTAssertLessThan(ways.max()!, 0.08)
    // The same however one gets there.
    let again = try drive(car, bricks(3.9)), other = try drive(car, bricks(3.9))
    XCTAssertEqual(try again.reading(300), try loose.reading(300))
    XCTAssertTrue(same(try again.world.evaluate(at: 300), try loose.world.evaluate(at: 300)))
    XCTAssertEqual(try again.reading(130), try loose.reading(130), "back")
    var tick = 0
    while tick < 300 { tick = try other.world.advance(to: 300, within: 0.003) }
    XCTAssertTrue(same(try other.world.evaluate(at: 300), try loose.world.evaluate(at: 300)))
  }

  /// A line along z, 2.4 m wide, and all that is under it down to a millimetre above the ground: where a side lies in that, it is left to rounding which parts of the level under it count too.
  private func prism(_ line: [SIMD2<Float>]) -> (corners: [V], faces: [UInt32]) {
    let wide: Float = 1.2, n = UInt32(line.count)
    var corners = [V](), faces = [UInt32]()
    for (stands, side) in [(false, -wide), (false, wide), (true, -wide), (true, wide)] { corners += line.map { V(side, stands ? 0.001 : $0.y, $0.x) } }
    for k in 0..<n - 1 {
      let (a, b, c, d) = (k, n + k, 2 * n + k, 3 * n + k)
      faces += [a, b, b + 1, a, b + 1, a + 1, c, c + 1, d + 1, c, d + 1, d]
      faces += [a, a + 1, c + 1, a, c + 1, c, b, d + 1, b + 1, b, d, d + 1]
    }
    faces += [0, 2 * n, 3 * n, 0, 3 * n, n, n - 1, 2 * n - 1, 4 * n - 1, n - 1, 4 * n - 1, 3 * n - 1]
    return (corners, faces)
  }
  /// What stands in the world of solid bodies bears it as the same thing does in its own, whatever form it is taken for there, and however large and turned the car is.
  func testWhatStandsIsLikeItsOwnGround() throws {
    // Up for 1.2 m, and down after a step; and a hump.
    let steps = prism([[1.4, 0.002], [0.2, 0.12], [-0.6, 0.12], [-0.6, 0.05], [-1.2, 0.002]]), hump = prism((0..<12).map { k in SIMD2(0.5 * cos(Float(k) * .pi / 11), 0.002 + 0.06 * sin(Float(k) * .pi / 11)) })
    let exact = try ExactShape(standing: steps.corners, steps.faces), stands = body(.plane, .zero, 0).settings, box = V(1, 0.03, 0.4), middle = V(0, 0.02, 0)
    // As a hull it needs only the ends of its lower side.
    let few = (Array(0..<24) + [24, 35, 36, 47]).map { hump.corners[$0] - middle }
    for (size, turn) in [(Float(1), Float(90)), (0.6, 60)] {
      let facing = simd_quatf(angle: (turn - 90) * .pi / 180, axis: [0, 1, 0]), placed = SceneTransform(position: .zero, rotation: [0, turn - 90, 0])
      let car = try vehicle(speed: 4 / size, at: SceneTransform(position: facing.act([0, 0, 4]), rotation: [0, turn, 0], scale: V(repeating: size)))
      func ground(_ form: (corners: [V], faces: [UInt32])?, _ transform: SceneTransform) throws -> SceneObject {
        var o = SceneObject(shape: form == nil ? .cube : .mesh, name: "ramp", transform: transform)
        if let form { o.mesh = try SceneMesh(positions: form.corners, normals: Array(repeating: V(0, 1, 0), count: form.corners.count), indices: form.faces) }
        o.physics = RigidSettings(mass: 0)
        o.physics!.friction = 0.6
        return o
      }
      let at = exact.body(.zero, facing)
      let all: [(String, SceneObject, RigidBody)] = [
        ("triangles", try ground(steps, placed), RigidBody(shape: .exact(exact), position: at.position, rotation: at.rotation, settings: stands)),
        ("a box", try ground(nil, SceneTransform(position: [0, 0.03, 0], rotation: [0, turn - 90, 0], scale: 2 * box)), RigidBody(shape: .box(half: box), position: [0, 0.03, 0], rotation: facing, settings: stands)),
        ("a hull", try ground(hump, placed), RigidBody(shape: .convex(few), position: middle, rotation: facing, settings: stands)),
      ]
      for (what, thing, standing) in all {
        let one = try drive(car, [standing]), own = try AssemblyPose(car.assembly!, root: car, among: SceneSurroundings(of: car, in: [car, thing], BodySettings()))
        var worst = 0.0, highest = 0.0
        for tick in stride(from: 0, through: 240, by: 2) {
          let now = try XCTUnwrap(one.reading(tick).vehicle)
          own.evaluate(car.transform, tick: tick)
          let other = try XCTUnwrap(own.machineState?.vehicle)
          for (a, b) in zip(now.wheels, other.wheels) { (worst, highest) = (max(worst, abs(a.lift - b.lift)), max(highest, b.lift)) }
        }
        print("MEASURED \(name): \(what) at \(size): \(1000 * worst) mm apart, \(1000 * highest) mm up")
        XCTAssertGreaterThan(highest, 0.02, what)
        XCTAssertLessThan(worst, 2e-4, what)
      }
    }
  }

  /// A board between two posts, held to them by its ends: it bears the car, or breaks off under its first wheel.
  func testABridgeHoldsItOrBreaks() throws {
    let half = V(0.2, 0.01, 0.6), high: Float = 0.05
    var lifts = [Double](), down = [Float](), snapped = [Int]()
    // The first one stands by itself.
    for strength in [Float(0), 1e9, 1e6] {
      let ends: [Float] = [-1, 1], posts = ends.map { body(.box(half: [0.2, (high + half.y) / 2, 0.05]), [0.68, (high + half.y) / 2, 0.65 * $0], 0) }
      let board = body(.box(half: half), [0.68, high, 0], strength == 0 ? 0 : 4)
      let ties = strength == 0 ? [] : ends.enumerated().map { k, side in
        BodyTie(1 + k, 3, middle: [0.68, high, 0.6 * side], normal: [0, 0, -side], area: 0.4 * 0.02, spread: [0.4 * 0.4 / 12, 0.02 * 0.02 / 12, 0], strength: strength)
      }
      let one = try drive(vehicle(speed: 3), posts + [board], ties: ties), most = try over(one, 3, to: 300)
      lifts.append(most.lift)
      down.append(high - (try one.world.body(3, at: 300).position.y))
      snapped.append(one.world.snapped.count)
    }
    print("MEASURED \(name): \(lifts.map { 1000 * $0 }) mm up, the board \(down.map { 1000 * $0 }) mm down in the end, \(snapped) ties gave way")
    XCTAssertEqual(snapped, [0, 0, 2])
    XCTAssertEqual(lifts[1], lifts[0], accuracy: 1e-6, "As long as it holds it is like what stands.")
    XCTAssertLessThan(lifts[2], lifts[0] - 0.01)
    XCTAssertEqual(down[1], 0, accuracy: 1e-3)
    XCTAssertGreaterThan(down[2], 0.03)
  }

  /// It stands on something that rises, and goes up with it.
  func testALiftTakesItUp() throws {
    let slab = V(3, 0.1, 3), car = try vehicle(speed: 0, at: SceneTransform(position: [0, 0, -1.15], rotation: [0, 90, 0]))
    let one = try drive(car, [body(.box(half: slab), [0, -0.1, 0], 0)], driven: [1])
    func height(_ tick: Int) -> Float { let t = min(1, Float(tick) / 240); return 0.5 * t * t * (3 - 2 * t) }
    one.world.places = { tick, _ in [BodyPlace([0, height(tick) - 0.1, 0], simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))] }
    let start = try one.guest.motionAfter(0, one.world), top = try one.guest.motionAfter(480, one.world)
    print("MEASURED \(name): from \(start.place) to \(top.place), going at \(top.speed)")
    XCTAssertEqual(top.place.y - start.place.y, 0.5, accuracy: 0.003)
    XCTAssertEqual(length(SIMD2(top.place.x - start.place.x, top.place.z - start.place.z)), 0, accuracy: 0.03)
    XCTAssertLessThan(length(top.speed), 0.02)
  }

  /// Pebbles far lighter than what a wheel bears on them are not pressed into the ground.
  func testPebblesStayAboveTheGround() throws {
    var seed: UInt64 = 5
    func some(_ low: Float, _ high: Float) -> Float {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return low + (high - low) * Float((seed >> 33) & 0xffffff) / Float(0x1000000)
    }
    let sizes = (0..<80).map { _ in V(some(0.015, 0.03), some(0.01, 0.02), some(0.015, 0.03)) }
    let pebbles = sizes.enumerated().map { k, h -> RigidBody in
      let side: Float = k % 2 == 0 ? -0.68 : 0.68
      return body(.box(half: h), [side + some(-0.09, 0.09), h.y, 2 - 0.05 * Float(k)], 2600 * 8 * h.x * h.y * h.z)
    }
    let one = try drive(vehicle(speed: 5), pebbles)
    var deepest: Float = 0, fastest: Float = 0, deep = 0
    for tick in 0...300 {
      _ = try one.reading(tick)
      for (now, h) in zip(try one.world.evaluate(at: tick).bodies[1...pebbles.count], sizes) {
        let r = float3x3(now.rotation), low = now.position.y - abs(r[0].y) * h.x - abs(r[1].y) * h.y - abs(r[2].y) * h.z
        deepest = min(deepest, low)
        if low < -0.002 { deep += 1 }
        fastest = max(fastest, length(now.velocity))
      }
    }
    print("MEASURED \(name): \(sizes.count) pebbles of \(pebbles.map(\.settings.mass).min()!) to \(pebbles.map(\.settings.mass).max()!) kg, at most \(-1000 * deepest) mm deep, \(deep) of \(301 * sizes.count) times over 2 mm, \(fastest) m/s at most, \(one.world.tickMilliseconds) ms a tick")
    // An edge of those that lie askew goes deeper, for as long as the wheel is on them.
    XCTAssertGreaterThan(deepest, -0.01)
    XCTAssertLessThan(deep, 301 * sizes.count / 50)
    XCTAssertLessThan(fastest, 6, "None is shot away.")
  }
}

extension VehicleGuest {
  fileprivate func motionAfter(_ tick: Int, _ world: BodyWorld) throws -> BodyMotion {
    _ = try world.evaluate(at: tick)
    return try motion(at: tick)
  }
}
