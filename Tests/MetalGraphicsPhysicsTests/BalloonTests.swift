import XCTest
import simd
@testable import MetalGraphicsPhysics

/// Closed cloths that gas pushes at from inside (docs/Physics.md ▸ Balloons).
final class BalloonTests: XCTestCase {
  /// Threads that go all ways alike, nearly, and hold little against bending. And what a party balloon is of.
  private let even = ClothSettings(weight: 0.15, stretch: 2000, shear: 1000, bend: 2e-6), latex = ClothSettings(weight: 0.012, stretch: 500, shear: 170, bend: 1e-7, thickness: 0.0001, grip: 1)
  private var n: Int { Cloths.isSlow ? 9 : 14 }
  private func middle(_ x: [V]) -> V { x.reduce(.zero, +) / Float(x.count) }
  /// How far the points are from their middle: the least, the mean and the most.
  private func radius(_ x: [V]) -> (least: Float, mean: Float, most: Float) {
    let m = middle(x), r = x.map { distance($0, m) }
    return (r.min()!, r.reduce(0, +) / Float(r.count), r.max()!)
  }

  // MARK: Its shape

  /// The larger it gets the more the pressure has to push at, and the more its threads pull: for a ball that was made with a radius R, p·R·s²/(2·stretch) = s − 1 when it is s times as large.
  func testABallGrowsAsMuchAsItShould() throws {
    let mesh = Balloons.ball(0.15, n), R = radius(mesh.points).mean
    for p: Float in [500, 2000, 6000] {
      var cloth = Balloons.blown(mesh, even, ClothGas(pressure: p))
      cloth.made = mesh.points
      let world = try world([], gravity: .zero, duration: 60, cloths: [cloth]), a = p * R / (2 * even.stretch), s = (1 - (1 - 4 * a).squareRoot()) / (2 * a)
      for tick in [0, 60] {
        let r = radius(try world.points(of: 0, at: tick))
        XCTAssertEqual(r.mean, s * R, accuracy: (Cloths.isSlow ? 0.006 : 0.003) * R)
        XCTAssertLessThan(r.most - r.least, 0.005 * R)
      }
      XCTAssertEqual(try world.gas(of: 0, at: 0)!.pressure, p, accuracy: 0.001 * p)
    }
  }
  /// What is drawn full is as large as it is drawn, however easy it is to stretch, weighs as much as that much of its fabric, and rests there.
  func testWhatIsDrawnFullStaysAsLarge() throws {
    let mesh = Balloons.ball(0.14, n), r = radius(mesh.points).mean
    for (settings, p): (ClothSettings, Float) in [(even, 2000), (latex, 2500)] {
      let world = try world([], gravity: .zero, duration: 120, cloths: [Balloons.blown(mesh, settings, ClothGas(pressure: p))])
      for tick in [0, 1, 120] { XCTAssertEqual(radius(try world.points(of: 0, at: tick)).mean, r, accuracy: 0.004 * r) }
      XCTAssertLessThan(try world.speeds(of: 0, at: 120).map(length).max()!, 0.004)
      XCTAssertEqual(middle(try world.points(of: 0, at: 120)), .zero, accuracy: 1e-4)
    }
  }
  /// Two round sheets of foil that are sewn together all around, each with a radius a: such a balloon is 0.7627·a wide to each side and 0.9139·a high, and has 1.2185·a³ of room
  /// (W. H. Paulsen, What is the shape of a mylar balloon?, 1994). Its rim lies in folds, for it was longer.
  func testFoilTakesTheShapeThatIsKnown() throws {
    let a: Float = 0.2, mesh = Balloons.foil(a, Cloths.isSlow ? 12 : 24), foil = ClothSettings(weight: 0.05, stretch: 20000, shear: 10000, bend: 1e-6), loose: Float = Cloths.isSlow ? 3 : 1
    let world = try world([], gravity: .zero, duration: 60, cloths: [Balloons.blown(mesh, foil, ClothGas(pressure: 500))])
    let rim = mesh.points.indices.filter { abs(length(V(mesh.points[$0].x, 0, mesh.points[$0].z)) - a) < 1e-4 }
    for tick in Cloths.isSlow ? [0] : [0, 60] {
      let x = try world.points(of: 0, at: tick)
      XCTAssertEqual(rim.reduce(0) { $0 + length(V(x[$1].x, 0, x[$1].z)) } / Float(rim.count), 0.7627 * a, accuracy: 0.02 * loose * a)
      XCTAssertEqual(x.map(\.y).max()! - x.map(\.y).min()!, 0.9139 * a, accuracy: 0.05 * loose * a)
      XCTAssertEqual(try world.gas(of: 0, at: tick)!.room, 1.2185 * a * a * a, accuracy: 0.05 * loose * a * a * a)
      XCTAssertEqual(try world.crossings(at: tick), 0)
    }
  }

  // MARK: What it bears

  /// A plate that can only go up and down lies on it: its weight is the pressure times where it touches. And squeezed, all of the pressure times the room stays the same.
  func testItBearsItsPressureTimesWhereItTouches() throws {
    let mesh = Balloons.ball(0.15, Cloths.isSlow ? 9 : 16, at: [0, 0.153, 0]), mass: Float = 10
    var bodies = [Scenes.floor, Scenes.body(.box(half: [0.25, 0.02, 0.25]), [0, 0.326, 0], mass)]
    bodies[1].settings.joints = [RigidJoint(target: bodies[0].id, kind: .slider, anchor: .zero, axis: [0, 1, 0])]
    let world = try world(bodies, cloths: [Balloons.blown(mesh, even, ClothGas(pressure: 2000))]), last = Cloths.isSlow ? 360 : 720
    func all(_ tick: Int) throws -> Float { let gas = try world.gas(of: 0, at: tick)!; return (gas.pressure + ClothGas.outside) * gas.room }
    let begins = try all(0)
    var most: Float = 0
    for tick in stride(from: 20, through: last, by: 20) {
      XCTAssertEqual(try all(tick), begins, accuracy: 1e-4 * begins)
      most = max(most, try world.gas(of: 0, at: tick)!.pressure)
    }
    XCTAssertGreaterThan(most, 3000)
    let x = try world.points(of: 0, at: last), plate = try world.body(1, at: last)
    let touches = x.map { plate.position.y - 0.02 - $0.y < 0.0015 }
    // A point at the rim of where it touches is held by its threads as much as by the plate.
    var rim = Set<UInt32>(), area: Float = 0
    for t in mesh.triangles where ![t.x, t.y, t.z].allSatisfy({ touches[Int($0)] }) { rim.formUnion([t.x, t.y, t.z]) }
    for t in mesh.triangles {
      let size = length(cross(x[Int(t.y)] - x[Int(t.x)], x[Int(t.z)] - x[Int(t.x)])) / 6
      for i in [t.x, t.y, t.z] where touches[Int(i)] { area += rim.contains(i) ? size / 2 : size }
    }
    XCTAssertEqual(try world.gas(of: 0, at: last)!.pressure * area, mass * 9.81, accuracy: (Cloths.isSlow ? 0.2 : 0.08) * mass * 9.81)
    XCTAssertLessThan(length(plate.velocity), Cloths.isSlow ? 0.05 : 0.02)
  }
  /// One that is filled with helium rises, one with air sinks: what the air that it takes the place of weighs lifts it, and half as much of that has to come along. One that was drawn flat weighs what is
  /// in it once it is blown up.
  func testHeliumRisesAndAirSinks() throws {
    let ball = Balloons.ball(0.14, n), foil = Balloons.foil(0.23, Cloths.isSlow ? 8 : 16), thin = ClothSettings(weight: 0.03, stretch: 20000, shear: 10000, bend: 1e-6, thickness: 0.0001)
    for (name, mesh, settings) in [("ball", ball, latex), ("foil", foil, thin)] {
      for gas in [ClothGas(pressure: 1500), ClothGas(pressure: 1500, weight: ClothGas.helium)] {
        let world = try world([], duration: 6, cloths: [Balloons.blown(mesh, settings, gas)]), V0 = try world.gas(of: 0, at: 0)!.room
        let skin = settings.weight * mesh.triangles.reduce(Float(0)) { $0 + length(cross(mesh.points[Int($1.y)] - mesh.points[Int($1.x)], mesh.points[Int($1.z)] - mesh.points[Int($1.x)])) / 2 }
        let inside = gas.weight * (1 + gas.pressure / ClothGas.outside) * V0, faster = 9.81 * (ClothGas.air * V0 - inside - skin) / (skin + inside + ClothGas.air / 2 * V0)
        func speed(_ tick: Int) throws -> Float { middle(try world.speeds(of: 0, at: tick)).y }
        XCTAssertEqual((try speed(6) - speed(0)) / 0.05, faster, accuracy: 0.03 * abs(faster))
      }
    }
  }
  /// A large one with helium takes along what hangs on it, a crate that holds seven of its points, when that is light enough. One that weighs just as much as it lifts hovers.
  func testItLiftsWhatHangsOnIt() throws {
    let mesh = Balloons.ball(0.6, n, at: [0, 1.5, 0]), foot = mesh.points.indices.min { mesh.points[$0].y < mesh.points[$1].y }!, gas = ClothGas(pressure: 300, weight: ClothGas.helium)
    let held = Set(mesh.triangles.filter { [Int($0.x), Int($0.y), Int($0.z)].contains(foot) }.flatMap { [Int($0.x), Int($0.y), Int($0.z)] }).sorted(), fabric = ClothSettings(weight: 0.05, stretch: 3000, shear: 1000, bend: 1e-6)
    let skin = fabric.weight * ClothGas.surface(mesh.triangles.map { SIMD3(Int($0.x), Int($0.y), Int($0.z)) }) { mesh.points[$0] }, lifts = (ClothGas.air - gas.weight * (1 + 300 / ClothGas.outside)) * Balloons.room(mesh.points, mesh) - skin
    for mass in [lifts, lifts / 2] {
      let crate = Scenes.body(.box(half: V(repeating: 0.05)), [0, mesh.points[foot].y - 0.06, 0], mass)
      let world = try world([Scenes.floor, crate], duration: 120, cloths: [Balloons.blown(mesh, fabric, gas, pins: held.map { ClothPin($0, to: 1) })])
      let there = try world.body(1, at: 120), x = try world.points(of: 0, at: 120), begins = try world.points(of: 0, at: 0)
      if mass == lifts {
        XCTAssertLessThan(abs(there.velocity.y), 0.05)
        XCTAssertLessThan(abs(there.position.y - crate.position.y), 0.05)
      } else { XCTAssertGreaterThan(there.position.y - crate.position.y, 0.7) }
      for i in held { XCTAssertEqual(x[i], there.position + there.rotation.act(begins[i] - crate.position), accuracy: 2e-4) }
    }
  }

  // MARK: Among others

  /// Two cushions and what is soft all through fall on each other: nothing goes through anything, and none loses what is in it.
  func testTheyLieOnEachOther() throws {
    let gap: Float = Cloths.isSlow ? 0.03 : 0.0125, a = Balloons.cushion(0.4, 0.4, gap, at: [0, 0.03, 0]), b = Balloons.cushion(0.35, 0.35, gap, at: [0.02, 0.27, 0.01]), gas = ClothGas(pressure: 1500)
    let lattice = Softs.Lattice([4, 4, 4], V(repeating: 0.1)), cube = Softs.body(lattice, SoftSettings(stiffness: 50_000, weight: 200), at: [0.01, 0.42, 0])
    let world = try world([Scenes.floor], cloths: [Balloons.blown(a, .cotton, gas), cube, Balloons.blown(b, .cotton, gas)]), last = Cloths.isSlow ? 60 : 480
    for tick in [0, last / 4, last / 2, last] {
      for (i, mesh) in [(0, a), (2, b)] {
        let x = try world.points(of: i, at: tick), now = try world.gas(of: i, at: tick)!, begins = try world.gas(of: i, at: 0)!
        XCTAssertGreaterThan(x.map(\.y).min()!, 0)
        XCTAssertEqual((now.pressure + ClothGas.outside) * now.room, (1500 + ClothGas.outside) * begins.room, accuracy: 1e-3 * ClothGas.outside * begins.room)
        XCTAssertGreaterThan(Balloons.room(x, mesh), 0.9 * begins.room)
      }
      XCTAssertEqual(try world.crossings(at: tick), 0)
    }
    // Outside of all others: none of its points is within either cushion.
    let x = try world.nodes(of: 1, at: last)
    for (i, mesh) in [(0, a), (2, b)] { XCTAssertGreaterThan(Softs.distances(x, try world.points(of: i, at: last), mesh.triangles).min()!, 0) }
  }

  // MARK: The timeline

  func testATickIsTheSameHoweverOneGetsThere() throws {
    let gap: Float = Cloths.isSlow ? 0.04 : 0.02, cushion = Balloons.cushion(0.4, 0.4, gap, at: [0, 0.03, 0]), ball = Balloons.ball(0.08, Cloths.isSlow ? 4 : 8, at: [0, 0.4, 0])
    var first = Balloons.blown(cushion, .cotton, ClothGas(pressure: 1500), settles: 40)
    first.settings.wind = [1, 0, 0.5]
    let cloths = [first, Balloons.blown(ball, latex, ClothGas(pressure: 2000), speed: [0, -2, 0]), Cloths.cloth(Cloths.sheet(0.3, 0.3, gap) { [$0, 0.5, -$1] }, .cotton)]
    let bodies = [Scenes.floor, Scenes.body(.box(half: [0.1, 0.02, 0.1]), [0.02, 0.6, 0], 1)], ticks = Cloths.isSlow ? 40 : 160, middle = Cloths.isSlow ? 15 : 60
    let (played, jumped, back) = try (world(bodies, cloths: cloths), world(bodies, cloths: cloths), world(bodies, cloths: cloths))
    for tick in stride(from: 3, through: ticks, by: 3) { _ = try played.body(0, at: tick) }
    _ = try played.body(0, at: ticks)
    let last = try jumped.bits(at: ticks)
    XCTAssertEqual(try played.bits(at: ticks), last)
    _ = try back.bits(at: ticks)
    XCTAssertEqual(try back.bits(at: middle), try played.bits(at: middle))
    XCTAssertEqual(try back.bits(at: ticks), last)
    let slow = try world(bodies, cloths: cloths)
    XCTAssertFalse(slow.isSettled)
    var tick = 0, seen = Set<Float>()
    while tick < ticks {
      tick = max(tick, try slow.advance(to: ticks, within: 0.002))
      // It can be looked at while it is blown up.
      if let x = try slow.settling(0) { seen.insert(Balloons.room(x, cushion)) }
    }
    XCTAssertGreaterThan(seen.count, 1)
    XCTAssertEqual(try slow.bits(at: ticks), last)
    // It was blown up where it was drawn and then fell: the ball only was blown up, and goes as fast as it was given.
    XCTAssertEqual(self.middle(try played.points(of: 1, at: 0)), [0, 0.4, 0], accuracy: 0.002)
    XCTAssertEqual(self.middle(try played.speeds(of: 1, at: 0)), [0, -2, 0], accuracy: 0.002)
    XCTAssertEqual(try played.gas(of: 1, at: 0)!.pressure, 2000, accuracy: 5)
  }

  // MARK: What cannot be

  func testWhatCannotBeBlownUpIsRefused() throws {
    let mesh = Balloons.ball(0.1, 4)
    func refused(_ words: String? = nil, _ change: (inout BodyCloth) -> Void, line: UInt = #line) {
      var cloth = Balloons.blown(mesh, .cotton, ClothGas(pressure: 1000))
      change(&cloth)
      XCTAssertThrowsError(try world([], cloths: [cloth]), line: line) { if let words { XCTAssertTrue("\($0)".contains(words), "\($0)", line: line) } }
    }
    refused("3 sides of its triangles are open") { $0.triangles.removeLast() }
    refused("it holds 159") { $0.gas!.pressure = 20_000 }
    refused { $0.gas!.pressure = -100_000 }
    refused { $0.gas!.pressure = .nan }
    refused { $0.gas!.weight = -1 }
    refused("soft all through") {
      $0 = Softs.body(Softs.Lattice([2, 2, 2], V(repeating: 0.1)), SoftSettings(), at: .zero)
      $0.gas = ClothGas()
    }
    XCTAssertNoThrow(try world([], cloths: [Balloons.blown(mesh, .cotton, ClothGas(pressure: 1000))]).points(of: 0, at: 1))
    // It does not matter which way its triangles look.
    let turned = (points: mesh.points, triangles: mesh.triangles.map { SIMD3($0.x, $0.z, $0.y) }), other = try world([], gravity: .zero, cloths: [Balloons.blown(turned, .cotton, ClothGas(pressure: 1000))])
    XCTAssertEqual(radius(try other.points(of: 0, at: 30)).mean, radius(mesh.points).mean, accuracy: 0.0005)
  }
}
