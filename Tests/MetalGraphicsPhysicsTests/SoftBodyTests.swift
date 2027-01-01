import MetalGraphicsPhysics
import XCTest
import simd
@testable import MetalGraphicsPhysics

/// What is soft all through: boxes in a lattice, whose surface is a cloth without threads (docs/Physics.md ▸ Soft bodies).
final class SoftBodyTests: XCTestCase {
  private let foam = SoftSettings(stiffness: 50_000, thins: 0.3, weight: 200), firm = SoftSettings(stiffness: 600_000, thins: 0.3, weight: 100)
  /// So heavy that the air hardly slows it.
  private let heavy = SoftSettings(stiffness: 1_250_000, thins: 0.3, weight: 5000)
  private let up = V(0, 9.81, 0), turned = simd_quatf(angle: 0.7, axis: normalize([1, 0.3, 0.7]))
  /// How the nodes of one move at a tick, each as heavy as the boxes around it: where its middle is, how fast that goes, and what it has of motion and of height, in J for each kilogram.
  private struct Told { var middle = V.zero, goes = V.zero, turns = V.zero, energy: Float = 0, fastest: Float = 0, low: Float = .infinity, volume: Float = 0 }
  private func told(_ world: BodyWorld, _ lattice: Softs.Lattice, _ i: Int = 0, at tick: Int) throws -> Told {
    let x = try world.nodes(of: i, at: tick), before = try world.nodes(of: i, at: tick - 1), v = zip(x, before).map { 120 * ($0 - $1) }, mass = Softs.shares(lattice)
    var told = Told()
    for k in x.indices {
      told.middle += mass[k] * x[k]
      told.goes += mass[k] * v[k]
      told.turns += mass[k] * cross(x[k], v[k])
      told.energy += mass[k] * (length_squared(v[k]) / 2 + 9.81 * x[k].y)
      told.fastest = max(told.fastest, length(v[k]))
      told.low = min(told.low, x[k].y)
    }
    told.turns -= cross(told.middle, told.goes)
    told.volume = Softs.volume(x, lattice).all / Softs.volume(lattice.nodes, lattice).all
    return told
  }

  // MARK: How it gives

  /// A bar held at one end sags as the formula for beams says, bending and shearing together.
  func testABarSags() throws {
    let long: Float = 0.6, side: Float = 0.1, n = 4, stiff: Float = 6e6, weight: Float = 1000
    let lattice = Softs.Lattice([24, n, n], [long, side, side])
    let held = lattice.nodes.indices.filter { lattice.nodes[$0].x < -long / 2 + 1e-4 }.map { ClothPin($0) }
    let body = Softs.body(lattice, SoftSettings(stiffness: stiff, thins: 0, weight: weight, damping: 1), pins: held)
    let world = try self.world([], duration: 480, cloths: [body])
    let end = lattice.nodes.indices.filter { lattice.nodes[$0].x > long / 2 - 1e-4 }
    func sag(_ tick: Int) throws -> Float { let x = try world.nodes(of: 0, at: tick); return -end.reduce(Float(0)) { $0 + x[$1].y - lattice.nodes[$1].y } / Float(end.count) }
    let q = weight * 9.81 * side * side, bends = q * pow(long, 4) / (8 * stiff * pow(side, 4) / 12), shears = q * long * long / (2 * stiff / 2 * side * side * 10 / 12)
    XCTAssertEqual(try sag(480), bends + shears, accuracy: 0.05 * (bends + shears))
  }
  /// What hangs on it pulls it longer, by its weight over what the bar is stiff with, and stays where its nodes hold it.
  func testWhatHangsOnItPullsItLonger() throws {
    let lattice = Softs.Lattice([3, 12, 3], [0.05, 0.3, 0.05]), stiff: Float = 1e6
    let top = lattice.nodes.indices.filter { lattice.nodes[$0].y > 0.1499 }, low = lattice.nodes.indices.filter { lattice.nodes[$0].y < -0.1499 }
    let body = Softs.body(lattice, SoftSettings(stiffness: stiff, thins: 0, weight: 1000, damping: 2), at: [0, 1, 0], pins: top.map { ClothPin($0) } + low.map { ClothPin($0, to: 0) })
    let crate = Scenes.body(.box(half: [0.1, 0.05, 0.1]), [0, 0.8, 0], 3), world = try self.world([crate], duration: 720, cloths: [body])
    let own: Float = 1000 * 0.05 * 0.05 * 0.3, longer = 0.3 * 9.81 * (3 + own / 2) / (stiff * 0.05 * 0.05)
    let there = try world.body(0, at: 720), x = try world.nodes(of: 0, at: 720)
    XCTAssertEqual(0.8 - there.position.y, longer, accuracy: 0.03 * longer)
    XCTAssertLessThan(length(there.velocity), 0.005)
    for i in low { XCTAssertEqual(x[i], there.position + there.rotation.act(lattice.nodes[i] + [0, 0.2, 0]), accuracy: 1e-5) }
    for i in top { XCTAssertEqual(x[i], lattice.nodes[i] + [0, 1, 0], accuracy: 1e-6) }
  }
  /// A bar on something that is carried around goes with it.
  func testItGoesWhereWhatHoldsItGoes() throws {
    let lattice = Softs.Lattice([12, 3, 3], [0.4, 0.08, 0.08]), held = lattice.nodes.indices.filter { lattice.nodes[$0].x < -0.1999 }
    func post(_ tick: Int) -> BodyPlace {
      let t = Float(tick) / 120
      return BodyPlace([0.2 * sin(3 * t), 1, 0.2 * (1 - cos(3 * t))], simd_quatf(angle: t, axis: [0, 1, 0]) * simd_quatf(angle: 0.3 * sin(3 * t), axis: [1, 0, 0]))
    }
    let body = Softs.body(lattice, SoftSettings(stiffness: 200_000, thins: 0.3, weight: 200), at: [0.25, 1, 0], pins: held.map { ClothPin($0, to: 0) })
    let world = try self.world([Scenes.body(.box(half: [0.05, 0.1, 0.1]), [0, 1, 0], 0)], duration: 360, ways: [post], cloths: [body])
    for tick in stride(from: 40, through: 360, by: 40) {
      let x = try world.nodes(of: 0, at: tick), at = post(tick), told = try told(world, lattice, at: tick)
      for i in held { XCTAssertEqual(x[i], at.position + at.rotation.act(lattice.nodes[i] + [0.25, 0, 0]), accuracy: 2e-5) }
      XCTAssertEqual(told.volume, 1, accuracy: 0.03)
      XCTAssertLessThan(distance(told.middle, at.position + at.rotation.act([0.25, 0, 0])), 0.1)
    }
  }
  /// Nothing pulls at it: it flies on as fast and goes on turning, and its surface goes along with it from the first moment on.
  func testLeftAloneItFliesOn() throws {
    let lattice = Softs.Lattice([6, 4, 3], [0.12, 0.08, 0.06])
    var body = Softs.body(lattice, heavy, turned: turned)
    let spin: V = [2, 5, -3]
    body.filling!.speeds = body.filling!.nodes.map { cross(spin, $0) + [1, 0.5, 0.2] }
    let world = try self.world([], gravity: .zero, duration: 240, cloths: [body]), first = try told(world, lattice, at: 1), last = try told(world, lattice, at: 240)
    XCTAssertEqual(last.goes, first.goes, accuracy: 0.02)
    XCTAssertEqual(last.turns, first.turns, accuracy: 0.03 * length(first.turns))
    for (i, v) in try world.speeds(of: 0, at: 0).enumerated() { XCTAssertEqual(v, cross(spin, body.points[i]) + [1, 0.5, 0.2], accuracy: 1e-5) }
  }

  // MARK: What it falls on

  /// Dropped askew it bounces, never as high as before, gets its shape back and lies still.
  func testItBouncesAndLiesStill() throws {
    let lattice = Softs.Lattice([6, 6, 6], V(repeating: 0.1)), ticks = 600
    for (seed, turn) in [simd_quatf(angle: 0, axis: [0, 1, 0]), turned, simd_quatf(from: normalize([1, 1, 1]), to: [0, 1, 0])].enumerated() {
      let world = try self.world([Scenes.floor], duration: ticks, cloths: [Softs.body(lattice, foam, at: [0, 0.5, 0], turned: turn, speed: [0.3, 0, 0])])
      var most: Float = .infinity, highest: Float = 0
      let had: Float = 9.81 * 0.5 + 0.3 * 0.3 / 2
      for tick in stride(from: 10, through: ticks, by: 10) {
        let told = try told(world, lattice, at: tick)
        // Of what it had it can have put something into its own shape for a moment, so it may get some of it back, but never more than it began with.
        XCTAssertLessThan(told.energy, had + 0.02, "\(seed) at \(tick)")
        if tick > 80 { highest = max(highest, told.middle.y) }
        most = min(most, told.low)
      }
      let end = try told(world, lattice, at: ticks)
      XCTAssertLessThan(highest, 0.4)
      XCTAssertGreaterThan(end.low, -0.001)
      XCTAssertLessThan(end.fastest, 0.05)
      XCTAssertEqual(end.volume, 1, accuracy: 0.02)
    }
  }
  /// Ten on top of each other come to rest.
  func testAStackStands() throws {
    let many = Softs.isSlow ? 3 : 10, lattice = Softs.Lattice([6, 6, 6], V(repeating: 0.1)), ticks = Softs.isSlow ? 240 : 720
    let bodies = (0..<many).map { Softs.body(lattice, firm, at: [0, 0.051 + 0.102 * Float($0), 0], turned: simd_quatf(angle: 0.1 * Float($0), axis: [0, 1, 0])) }
    let world = try self.world([Scenes.floor], duration: ticks, cloths: bodies)
    for i in bodies.indices {
      let told = try told(world, lattice, i, at: ticks)
      XCTAssertLessThan(told.fastest, 0.02, "\(i)")
      XCTAssertEqual(told.middle.x, 0, accuracy: 0.003)
      XCTAssertEqual(told.middle.z, 0, accuracy: 0.003)
      XCTAssertEqual(told.middle.y, 0.0499 + 0.0999 * Float(i), accuracy: 0.001)
    }
    XCTAssertEqual(try world.crossings(at: ticks), 0)
  }
  /// One on another on a slope that they do not slide on: neither creeps.
  func testNothingCreeps() throws {
    let lattice = Softs.Lattice([6, 6, 6], V(repeating: 0.1)), bodies = (0..<2).map { Softs.body(lattice, firm, at: [0, 0.0505 + 0.1001 * Float($0), 0]) }
    let world = try self.world([Scenes.floor], gravity: 9.81 * [sin(0.1), -cos(0.1), 0], duration: 480, cloths: bodies)
    for i in 0..<2 {
      let before = try told(world, lattice, i, at: 240).middle, after = try told(world, lattice, i, at: 480).middle
      XCTAssertEqual(before, after, accuracy: 2e-5)
    }
  }
  /// Two that meet in the air: together they go on as before, and have less than they had.
  func testTheyMeetInTheAir() throws {
    let lattice = Softs.Lattice([6, 6, 6], V(repeating: 0.1))
    for (fast, seeds): (Float, Int) in Softs.isSlow ? [(2, 2)] : [(2, 5), (8, 4)] {
      for seed in 0..<seeds {
        let k = Float(seed), turns = [Float(1), 2].map { simd_quatf(angle: 1.7 * $0 + 0.3 * k, axis: normalize([sin($0 + k), cos(2 * $0 + k), 0.5])) }
        let bodies = [Softs.body(lattice, heavy, turned: turns[0], speed: [0, fast / 2, 0]), Softs.body(lattice, heavy, at: [0.02 * sin(k), 0.2, 0.03 * cos(k)], turned: turns[1], speed: [0, -fast / 2, 0])]
        let world = try self.world([], gravity: .zero, duration: 90, cloths: bodies)
        var least = Float.infinity
        for tick in stride(from: 10, through: 90, by: 10) {
          let one = try told(world, lattice, 0, at: tick), two = try told(world, lattice, 1, at: tick)
          let left = (one.energy + two.energy - 9.81 * (one.middle.y + two.middle.y)) / (fast * fast / 4)
          XCTAssertEqual(one.goes + two.goes, .zero, accuracy: 0.005 * fast)
          XCTAssertLessThan(left, min(1, least) + 0.1, "\(fast) m/s, start \(seed), tick \(tick)")
          least = min(least, left)
        }
        XCTAssertLessThan(least, 0.95, "They hit each other.")
      }
    }
  }
  /// A crate that is put on it, and one that falls on it with a corner first: it bears both, and nothing of it is in them.
  func testItBearsACrate() throws {
    let lattice = Softs.Lattice([8, 8, 8], V(repeating: 0.2)), half: Float = 0.06, corner = simd_quatf(from: normalize([-1, -1, -1]), to: [0, -1, 0])
    for (k, turn) in [simd_quatf(angle: 0.3, axis: [0, 1, 0]), corner].enumerated() {
      let high = k == 0 ? 0.263 : 0.45 + half * Float(3).squareRoot(), box = Scenes.body(.box(half: V(repeating: half)), [0.01, Float(high), 0], 3, turned: turn), ticks = 480
      let world = try self.world([Scenes.floor, box], duration: ticks, cloths: [Softs.body(lattice, foam, at: [0, 0.1005, 0])])
      var deepest: Float = 0
      for tick in stride(from: 20, through: ticks, by: 20) {
        let at = try world.body(1, at: tick)
        for p in try world.points(of: 0, at: tick) {
          let r = simd_abs(at.rotation.inverse.act(p - at.position)) - V(repeating: half)
          deepest = max(deepest, -r.max())
        }
      }
      let end = try world.body(1, at: ticks)
      XCTAssertLessThan(deepest, 0.001)
      if k == 0 {
        XCTAssertLessThan(length(end.velocity), 0.01)
        XCTAssertEqual(end.position.y, 0.255, accuracy: 0.007)
      }
    }
  }

  // MARK: Cloth and soft things


  // MARK: Cloth and soft things

  func testClothLiesOnIt() throws {
    let lattice = Softs.Lattice([8, 8, 8], V(repeating: 0.2)), sheet = Cloths.sheet(0.5, 0.5, 0.02, even: true) { [$0, 0.22, -$1] }, ticks = Softs.isSlow ? 120 : 360
    let world = try self.world([Scenes.floor], duration: ticks, cloths: [Cloths.cloth(sheet), Softs.body(lattice, foam, at: [0, 0.1005, 0])])
    for tick in stride(from: 60, through: ticks, by: 60) {
      let x = try world.points(of: 1, at: tick), y = try world.points(of: 0, at: tick), near = Softs.distances(y, x, lattice.triangles).min()!
      XCTAssertGreaterThan(near, 0)
      XCTAssertEqual(Cloths.crossings(y, sheet.triangles), 0)
    }
    XCTAssertGreaterThan(try world.points(of: 0, at: ticks).map(\.y).max()!, 0.195)
  }
  /// A sheet that is held at two sides catches foam, dough and what is as heavy as stone, however these fall into it: no corner comes through, and nothing is thrown.
  func testAClothBearsIt() throws {
    let lattice = Softs.Lattice([8, 8, 8], V(repeating: 0.2)), sheet = Cloths.sheet(0.8, 0.8, 0.02, even: true) { [$0, 1, -$1] }, held = sheet.points.indices.filter { abs(abs(sheet.points[$0].x) - 0.4) < 1e-4 }.map { ClothPin($0) }
    let kinds: [(weight: Float, stiff: Float)] = [(200, 50_000), (1000, 50_000), (5000, 300_000)], ticks = Softs.isSlow ? 48 : 240
    for (k, kind) in (Softs.isSlow ? [kinds[1]] : kinds).enumerated() {
      for turn in Softs.isSlow ? 4..<5 : k..<k + 5 {
        let f = Float(turn), way = normalize(V(sin(f * 2.4), cos(f * 1.7), sin(f * 0.77 + 1)))
        let soft = Softs.body(lattice, SoftSettings(stiffness: kind.stiff, thins: 0.3, weight: kind.weight), at: [0, 1.2, 0], turned: simd_quatf(angle: 0.4 * f, axis: way))
        let world = try self.world([], duration: ticks, cloths: [soft, Cloths.cloth(sheet, .cotton, pins: held)])
        var near = Float.infinity, fastest: Float = 0
        for tick in stride(from: 24, through: ticks, by: 24) {
          near = min(near, Softs.distances(try world.points(of: 1, at: tick), try world.points(of: 0, at: tick), lattice.triangles).min()!)
          fastest = max(fastest, try told(world, lattice, at: tick).fastest)
        }
        let end = try told(world, lattice, at: ticks), x = try world.points(of: 0, at: ticks), y = try world.points(of: 1, at: ticks)
        XCTAssertGreaterThan(near, 0, "\(kind) \(turn)")
        XCTAssertLessThan(fastest, 5, "\(kind) \(turn)")
        XCTAssertGreaterThan(end.low, 0.4, "\(kind) \(turn)")
        XCTAssertEqual(end.volume, 1, accuracy: 0.05, "\(kind) \(turn)")
        XCTAssertLessThan(Softs.cuts(x, lattice.triangles, y, sheet.triangles), 6, "\(kind) \(turn)")
      }
    }
  }
  /// Two that begin a little in each other part slowly, and are not thrown.
  func testWhatBeginsInAnotherIsNotThrown() throws {
    let lattice = Softs.Lattice([6, 6, 6], V(repeating: 0.1)), world = try self.world([], gravity: .zero, duration: 120, cloths: [Softs.body(lattice, foam), Softs.body(lattice, foam, at: [0.01, 0.096, 0.02], turned: simd_quatf(angle: 0.3, axis: [0, 1, 0]))])
    var fastest: Float = 0, parting: Float = 0
    for tick in 1...120 {
      for i in 0..<2 {
        let now = try told(world, lattice, i, at: tick)
        fastest = max(fastest, now.fastest)
        parting = max(parting, length(now.goes))
      }
    }
    let one = try told(world, lattice, 0, at: 120), two = try told(world, lattice, 1, at: 120)
    // One point of a corner may flick back, but as a whole they part slowly.
    XCTAssertLessThan(fastest, 1)
    XCTAssertLessThan(parting, 0.15)
    XCTAssertGreaterThan(two.middle.y - one.middle.y, 0.0995)
  }

  // MARK: The same every time

  /// Before the timeline begins it does what it would do while all else stands still.
  func testItLiesThereAsItBegins() throws {
    let lattice = Softs.Lattice([6, 6, 6], V(repeating: 0.1)), other = Softs.Lattice([4, 4, 4], V(repeating: 0.06))
    var body = Softs.body(lattice, foam, at: [0, 0.2, 0], turned: turned)
    let thrown = Softs.body(other, foam, at: [0.5, 0.5, 0], speed: [0, 2, 0])
    func bodies(_ mass: Float) -> [RigidBody] { [Scenes.floor, Scenes.body(.box(half: V(repeating: 0.04)), [0, 0.6, 0], mass)] }
    let still = try world(bodies(0), cloths: [body])
    body.settles = 240
    let (one, two) = try (world(bodies(1), cloths: [body, thrown]), world(bodies(1), cloths: [body, thrown]))
    XCTAssertFalse(one.isSettled)
    XCTAssertEqual(try one.settlingNodes(0)?.count, lattice.nodes.count)
    let begins = try one.nodes(of: 0, at: 0)
    XCTAssertTrue(one.isSettled)
    XCTAssertEqual(begins, try still.nodes(of: 0, at: 240))
    XCTAssertEqual(try one.points(of: 0, at: 0), try still.points(of: 0, at: 240))
    for (i, p) in try one.nodes(of: 1, at: 0).enumerated() { XCTAssertEqual(p, other.nodes[i] + [0.5, 0.5, 0], accuracy: 1e-6) }
    XCTAssertEqual(try told(one, other, 1, at: 12).goes.y, 2 - 9.81 * 0.1, accuracy: 0.05)
    let last = try two.bits(at: 120)
    XCTAssertEqual(try one.bits(at: 120), last)
    XCTAssertLessThan(try one.body(1, at: 60).position.y, 0.5, "The crate falls only when the timeline begins.")
  }
  /// Played in small pieces, jumped to, and gone back to: one that hangs on something loose, some that lie on each other, and cloth over them.
  func testATickIsTheSameHoweverOneGetsThere() throws {
    let lattice = Softs.Lattice([4, 4, 4], V(repeating: 0.1)), low = lattice.nodes.indices.filter { lattice.nodes[$0].y < -0.0499 }, sheet = Cloths.sheet(0.4, 0.4, 0.025) { [$0, 0.35, -$1] }
    let cloths = [Softs.body(lattice, foam, at: [0, 0.052, 0]), Cloths.cloth(sheet, .cotton, speed: [0, -4, 0]), Softs.body(lattice, foam, at: [0.02, 0.18, 0.01], turned: turned), Softs.body(lattice, foam, at: [0.5, 0.35, 0], pins: low.map { ClothPin($0, to: 1) })]
    let bodies = [Scenes.floor, Scenes.body(.box(half: [0.06, 0.05, 0.06]), [0.5, 0.25, 0], 2), Scenes.body(.sphere(0.04), [0, 0.6, 0], 0.5)], ticks = Softs.isSlow ? 60 : 180, middle = Softs.isSlow ? 25 : 70
    let (played, jumped, back) = try (world(bodies, cloths: cloths), world(bodies, cloths: cloths), world(bodies, cloths: cloths))
    for tick in stride(from: 3, through: ticks, by: 3) { _ = try played.body(0, at: tick) }
    let last = try jumped.bits(at: ticks)
    XCTAssertEqual(try played.bits(at: ticks), last)
    _ = try back.bits(at: ticks)
    XCTAssertEqual(try back.bits(at: middle), try played.bits(at: middle))
    XCTAssertEqual(try back.bits(at: ticks), last)
    let slow = try world(bodies, cloths: cloths)
    var tick = 0
    while tick < ticks { tick = max(tick, try slow.advance(to: ticks, within: 0.002)) }
    XCTAssertEqual(try slow.bits(at: ticks), last)
  }
  /// What holds it is elsewhere at once: it goes along as it is.
  func testItGoesAlongWhenItsHolderJumps() throws {
    let lattice = Softs.Lattice([3, 8, 3], [0.06, 0.2, 0.06]), top = lattice.nodes.indices.filter { lattice.nodes[$0].y > 0.0999 }
    let begins = BodyPlace([0, 1, 0], simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)), after = BodyPlace([3, 1.4, 1], simd_quatf(angle: 1.2, axis: [0, 1, 0]), jumps: true)
    func way(_ jumps: Int) -> (Int) -> BodyPlace { { $0 < jumps ? begins : $0 == jumps ? after : BodyPlace(after.position, after.rotation) } }
    let post = Scenes.body(.box(half: [0.05, 0.02, 0.05]), [0, 1, 0], 0), body = Softs.body(lattice, foam, at: [0, 0.88, 0], pins: top.map { ClothPin($0, to: 0) })
    func world(_ jumps: Int) throws -> BodyWorld { try self.world([post], duration: 360, ways: [way(jumps)], cloths: [body]) }
    let one = try world(121), still = try world(10_000)
    XCTAssertEqual(try one.bits(at: 120), try still.bits(at: 120), "Until then nothing is different.")
    for tick in [121, 122, 130, 240] {
      let now = try one.nodes(of: 0, at: tick), there = try still.nodes(of: 0, at: tick)
      let most = zip(now, there).map { distance(after.rotation.inverse.act($0 - after.position), $1 - begins.position) }.max()!
      XCTAssertLessThan(most, 1e-3, "\(tick)")
    }
  }
  /// Steps have to be the finer the stiffer it is and the smaller its boxes are. From some point on it is made softer instead, and says so.
  func testWhatIsTooStiffIsMadeSofter() throws {
    let lattice = Softs.Lattice([4, 4, 4], V(repeating: 0.04)), stiff = Softs.body(lattice, SoftSettings(stiffness: 5e8, thins: 0.45, weight: 1000), at: [0, 0.05, 0]), soft = Softs.body(lattice, foam, at: [0.2, 0.05, 0])
    let world = try self.world([Scenes.floor], duration: 60, cloths: [stiff, soft])
    XCTAssertTrue(world.isSofter(0))
    XCTAssertFalse(world.isSofter(1))
    XCTAssertEqual(try told(world, lattice, 0, at: 60).volume, 1, accuracy: 0.01)
  }
  func testWrongFillingsAreRefused() throws {
    let lattice = Softs.Lattice([2, 2, 2], V(repeating: 0.1))
    func refused(_ words: String? = nil, _ change: (inout BodyCloth) -> Void, line: UInt = #line) {
      var body = Softs.body(lattice, foam, at: [0, 0.1, 0])
      change(&body)
      XCTAssertThrowsError(try world([Scenes.floor], cloths: [body]), line: line) { if let words { XCTAssertTrue("\($0)".contains(words), "\($0)", line: line) } }
    }
    refused { $0.filling!.settings.stiffness = 0 }
    refused { $0.filling!.settings.thins = 0.5 }
    refused { $0.filling!.settings.weight = .nan }
    refused { $0.filling!.size.y = 0 }
    refused("nothing in it") { $0.filling!.cells = []; $0.filling!.fill = [] }
    refused { $0.filling!.fill.removeLast() }
    refused { $0.filling!.fill[1] = 0 }
    refused { $0.filling!.cells[3][2] = 1000 }
    refused { $0.filling!.joints[0].x = 1000 }
    refused { $0.filling!.joints.removeLast() }
    refused { $0.filling!.shares[4] = [1, 1, 0, 0] }
    refused { $0.filling!.speeds = [.zero] }
    refused("within 8 km") { $0.filling!.nodes[2].x = 9000 }
    refused { $0.pins = [ClothPin(lattice.nodes.count)] }
    refused { $0.pins = [ClothPin(1), ClothPin(1)] }
    refused { $0.pins = [ClothPin(1, to: 1)] }
    XCTAssertNoThrow(try world([Scenes.floor], cloths: [Softs.body(lattice, foam, at: [0, 0.1, 0])]).points(of: 0, at: 1))
  }
}
