import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Cloth that hangs on joints, lies on what they hold, or pulls at it (docs/Physics.md ▸ What hangs on joints).
final class ClothJointTests: XCTestCase {
  private let gap: Float = Cloths.isSlow ? 0.04 : 0.02
  /// How long it is looked at, and from when on it has to be quiet.
  private let ticks = Cloths.isSlow ? 24 : 480, quiet = Cloths.isSlow ? 24 : 240

  /// How far the joints are open, in metres, and how fast the fastest goes of those that joints hold.
  private func told(_ world: BodyWorld, _ bodies: [RigidBody], _ tick: Int) throws -> (open: Float, fast: Float) {
    let at = try world.evaluate(at: tick).bodies, number = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($1.id, $0) })
    var open: Float = 0, fast: Float = 0
    for (i, b) in bodies.enumerated() {
      for j in b.settings.joints {
        let o = at[number[j.target]!]
        open = max(open, distance(at[i].position + at[i].rotation.act(j.anchor), o.position + o.rotation.act(j.otherAnchor)))
        fast = max(fast, length(at[i].velocity))
      }
    }
    return (open, fast)
  }
  /// The most of both, and how fast it still goes at the end.
  private func watched(_ world: BodyWorld, _ bodies: [RigidBody]) throws -> (open: Float, fast: Float) {
    var all: (open: Float, fast: Float) = (0, 0)
    for t in 1...ticks {
      let now = try told(world, bodies, t)
      all.open = max(all.open, now.open)
      if t > quiet { all.fast = max(all.fast, now.fast) }
    }
    return all
  }
  /// A cord from one post to another, a metre apart, with so many links, that sags so far.
  private func cord(_ links: Int, _ mass: Float, sag: Float = 0) -> (bodies: [RigidBody], height: (Float) -> Float) {
    let height: (Float) -> Float = { x in 1 - sag * (1 - 4 * x * x) }, posts = [Scenes.post([-0.5, 1, 0]), Scenes.post([0.5, 1, 0])]
    let line = (0...links).map { k -> V in let x = Float(k) / Float(links) - 0.5; return [x, height(x), 0] }
    return (posts + Scenes.rope(line, mass / Float(links), radius: 0.003, from: posts[0], to: posts[1]), height)
  }
  /// A curtain as wide as the cord, or from its beginning on so wide, each point of its hem held by the link above it.
  private func curtain(_ links: Int, _ fabric: ClothSettings, wide: Float = 1) -> BodyCloth {
    let sheet = Cloths.sheet(wide, 0.8, gap) { u, v in [u - (1 - wide) / 2, 0.598 - v, 0.0004 * sin(40 * u)] }
    return Cloths.cloth(sheet, fabric, pins: sheet.points.indices.filter { sheet.points[$0].y > 0.9979 }.map { ClothPin($0, to: 2 + min(links - 1, Int((sheet.points[$0].x + 0.5) * Float(links)))) })
  }

  /// A link of the cord weighs a gram and a quarter, and the cloth pulls at it with a multiple of that in every fine step.
  func testACurtainHangsStillOnACord() throws {
    for (fabric, mass) in Cloths.isSlow ? [(ClothSettings.denim, Float(0.05))] : [(.denim, 0.05), (.leather, 0.1), (.cotton, 0.2)] {
      let bodies = cord(40, mass).bodies, world = try world(bodies, cloths: [curtain(40, fabric)]), most = try watched(world, bodies)
      print("MEASURED", fabric.name ?? "", "joints", most.open * 1000, "mm, fastest", most.fast, "m/s, given again", world.retries)
      XCTAssertLessThan(most.open, 0.0005)
      XCTAssertLessThan(most.fast, 0.1)
      if !Cloths.isSlow { XCTAssertEqual(world.retries, 0) }
    }
  }
  /// The cord sags and the hem is straight: in the middle each link holds it with an arm that is ten times as long as half of itself. What the cloth pulls with goes through the equations of the joints again and again, and with
  /// numbers of 32 bits what rounding adds to them must not grow.
  func testItHangsFarAboveWhatHoldsIt() throws {
    let bodies = cord(34, 0.09, sag: 0.15).bodies, world = try world(bodies, cloths: [curtain(34, .denim)]), most = try watched(world, bodies)
    print("MEASURED joints", most.open * 1000, "mm, fastest", most.fast, "m/s, given again", world.retries)
    XCTAssertLessThan(most.open, 0.0005)
    XCTAssertLessThan(most.fast, 0.3)
    XCTAssertEqual(world.retries, 0)
  }
  /// Such a cord runs through the curtain that it holds. Pushed to both sides at once that would tremble for ever, so they never touch. A small cloth lies on the same cord, and hangs over it.
  func testACordRunsThroughWhatItHolds() throws {
    let (bodies, height) = cord(34, 0.09, sag: 0.06), x: Float = 0.25, ticks = Cloths.isSlow ? 36 : 360
    let cloths = [curtain(34, .denim, wide: 0.5), Cloths.cloth(Cloths.sheet(0.2, 0.2, gap) { [x + $0, height(x) + 0.03, -$1] }, .denim)]
    let input = try BodyInput(bodies, cloths: cloths), sees = input.cloth!.cloths.map(\.groups.y), above = try BodyInput(cord(34, 0.09).bodies, cloths: [curtain(34, .denim)])
    let passed = bodies.indices.filter { input.clothTags[$0].z & sees[0] == 0 }
    XCTAssertTrue(passed.count > 8 && passed.allSatisfy { (2..<20).contains($0) }, "\(passed)")
    XCTAssertTrue(bodies.indices.allSatisfy { input.clothTags[$0].z & sees[1] != 0 })
    // Where it only begins at the hem nothing is changed.
    XCTAssertTrue(above.clothTags.allSatisfy { $0.z & above.cloth!.cloths[0].groups.y != 0 })
    let world = try world(bodies, cloths: cloths), fast = try stride(from: ticks - 120, through: ticks, by: 12).filter { $0 > 0 }.map { try world.speeds(of: 0, at: $0).map(length).max()! }, mean = fast.reduce(0, +) / Float(fast.count)
    let small = try world.points(of: 1, at: ticks).map(\.y)
    print("MEASURED", passed.count, "links run through it: its fastest point goes at", mean, "m/s; the small one hangs from", small.max()!, "to", small.min()!, "on a cord at", height(x))
    XCTAssertGreaterThan(small.max()!, height(x) - 0.02)
    guard !Cloths.isSlow else { return }
    XCTAssertEqual(world.retries, 0)
    XCTAssertLessThan(mean, 0.4)
  }
  /// Nothing holds the towel but the line that it lies over.
  func testATowelHangsStillOverALine() throws {
    for fabric in Cloths.isSlow ? [ClothSettings.denim] : [.denim, .leather, .cotton] {
      let (bodies, height) = cord(40, 0.05, sag: 0.02), over: Float = 0.006, round = over * .pi / 2
      let sheet = Cloths.sheet(0.5, 0.8, gap) { u, v in
        let a = abs(v) <= round ? v / over : (v > 0 ? 1 : -1) * .pi / 2, down = max(0, abs(v) - round)
        return [u, height(u) + over * cos(a) - down, over * sin(a) + 0.0003 * sin(40 * u)]
      }
      let world = try world(bodies, cloths: [Cloths.cloth(sheet, fabric)]), most = try watched(world, bodies)
      print("MEASURED", fabric.name ?? "", "joints", most.open * 1000, "mm, fastest", most.fast, "m/s, given again", world.retries)
      XCTAssertLessThan(most.open, 0.0005)
      XCTAssertLessThan(most.fast, 0.05)
      XCTAssertEqual(try world.crossings(at: ticks), 0)
      if !Cloths.isSlow { XCTAssertEqual(world.retries, 0) }
    }
  }
  /// The string is as thin as strings are and weighs next to nothing, and the balloon pulls at its last link with what it lifts, all around where that holds it. What a link holds makes it as hard to turn as that is itself, else
  /// it would whirl.
  func testABalloonSwaysOnAString() throws {
    let r: Float = 0.2, mesh = Balloons.ball(r, Cloths.isSlow ? 7 : 14, at: [0, 0.36 + r, 0]), nail = BodyRope.nail(at: .zero)
    let line = RopeLine.even((0...200).map { V(0.1 * sin(.pi * Float($0) / 200), 0.35 * Float($0) / 200, 0) }, pieces: 16), long = RopeLine.length(line)
    var string = BodyRope(through: line, radius: 0.001, settings: { var s = RigidSettings(); s.rope = RigidRope(); return s }())
    string.tie(.first, to: nail.id, at: .zero)
    let bodies = [nail] + string.bodies, weight = string.bodies.reduce(Float(0)) { $0 + $1.settings.mass }
    let latex = ClothSettings(weight: 0.012, stretch: 500, shear: 170, bend: 1e-7, thickness: 0.0001, grip: 1), near: Float = Cloths.isSlow ? 0.06 : 0.03
    let pins = mesh.points.indices.filter { distance(mesh.points[$0], line[16]) < near }.map { ClothPin($0, to: 16) }
    let world = try world(bodies, cloths: [Balloons.blown(mesh, latex, ClothGas(pressure: 500, weight: ClothGas.helium), pins: pins)]), most = try watched(world, bodies)
    let x = try world.points(of: 0, at: ticks), middle = x.reduce(V.zero, +) / Float(x.count), v = try world.speeds(of: 0, at: ticks), speed = length(v.reduce(V.zero, +) / Float(v.count))
    print("MEASURED joints", most.open * 1000, "mm, fastest", most.fast, "m/s, given again", world.retries, "the balloon at", middle, "going", speed, "on a string of", long, "m and", weight * 1000, "g")
    XCTAssertEqual(weight, 0.0025 * long, accuracy: 0.0001)
    XCTAssertLessThan(most.open, 0.001)
    guard !Cloths.isSlow else { return }
    XCTAssertEqual(world.retries, 0)
    XCTAssertLessThan(most.fast, 1)
    XCTAssertLessThan(speed, 0.15)
    XCTAssertEqual(length(middle), long + r, accuracy: 0.01)
  }
  /// A thin rod that weighs a tenth of a gram holds the middle of a taut sheet of latex, far to both of its sides: by its own shape alone it would be so easy to turn around its length that the sheet made it whirl. It comes to rest,
  /// however it is turned at the beginning.
  func testALightThingDoesNotWhirlWhatItHolds() throws {
    let sheet = Cloths.sheet(0.4, 0.4, gap) { u, v in [u, 0, v] }, along = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
    let rod = Scenes.body(.capsule(radius: 0.001, halfLength: 0.012), .zero, 0.0001, turned: along) { $0.angular = [20, 5, 0] }, wide: Float = Cloths.isSlow ? 0.06 : 0.035
    let pins = sheet.points.indices.compactMap { i -> ClothPin? in
      let p = sheet.points[i]
      return max(abs(p.x), abs(p.z)) > 0.1999 ? ClothPin(i) : length(p) < wide ? ClothPin(i, to: 0) : nil
    }
    var cloth = Cloths.cloth(sheet, .latex, pins: pins)
    cloth.made = sheet.points.map { $0 * 0.9 }
    let world = try world([rod], cloths: [cloth]), all = try (1...(Cloths.isSlow ? 12 : 240)).map { try world.evaluate(at: $0).bodies[0] }
    print("MEASURED", pins.filter { $0.body != nil }.count, "points: it turns by at most", all.map { length($0.angular) }.max()!, "and at last", length(all.last!.angular), "going", length(all.last!.velocity), "given again", world.retries)
    XCTAssertLessThan(all.map { length($0.angular) }.max()!, 25)
    if !Cloths.isSlow { XCTAssertLessThan(length(all.last!.angular), 0.5) }
    XCTAssertEqual(world.retries, 0)
  }
  /// What hangs on strings pulls at their upper ends with what all of it weighs.
  func testWhatHangsPullsWithItsWeight() throws {
    let links = 10, each: Float = 0.002, rod: Float = 0.02, fabric = ClothSettings.denim
    let sheet = Cloths.sheet(0.3, 0.4, gap) { u, v in [u, 0.496 - v, 0.0004 * sin(40 * u)] }
    func snaps(_ share: Float) throws -> Bool {
      let bears = (rod + 0.12 * fabric.weight + 2 * Float(links) * each) * 9.81 / 2, posts = [Scenes.post([-0.15, 1, 0]), Scenes.post([0.15, 1, 0])]
      var bodies = posts + [Scenes.body(.box(half: [0.16, 0.004, 0.004]), [0, 0.7, 0], rod) { $0.mask = 0 }]
      for (k, post) in posts.enumerated() {
        let x = post.position.x
        bodies += Scenes.rope((0...links).map { [x, 1 - 0.3 * Float($0) / Float(links), 0] }, each, radius: 0.003, from: post, to: bodies[2]) { if k == 0, $0.target == post.id { $0.snapsAt = share * bears } }
      }
      let pins = sheet.points.indices.filter { sheet.points[$0].y > 0.6959 }.map { ClothPin($0, to: 2) }, world = try world(bodies, cloths: [Cloths.cloth(sheet, fabric, pins: pins)])
      let most = try watched(world, bodies), last = try world.evaluate(at: ticks).bodies[2]
      print("MEASURED", share, "of its weight: joints", most.open * 1000, "mm, fastest", most.fast, "m/s, the rod at", last.position, "given again", world.retries)
      return last.position.y < 0.69
    }
    XCTAssertTrue(try snaps(0.95))
    XCTAssertFalse(try snaps(1.05))
  }
  /// Chains that the cloth neither hangs on nor touches go on as if it was not there, to the last bit; and so do they when another one holds it.
  func testWhatIsFarFromItIsLeftAlone() throws {
    let post = Scenes.post([0, 2, 2]), chain = [post] + Scenes.rope((0...12).map { [0.08 * Float($0), 2, 2] }, 0.02, from: post), (held, _) = cord(20, 0.1), ticks = Cloths.isSlow ? 12 : 120
    let alone = try world(chain + held), beside = try world(chain + held, cloths: [Cloths.cloth(Cloths.sheet(0.3, 0.3, gap) { [$0, 0.5, -$1] }, .cotton)])
    var last = curtain(20, .cotton)
    last.pins = last.pins.map { ClothPin($0.point, to: $0.body! + chain.count) }
    let holds = try world(chain + held, cloths: [last])
    for t in [ticks / 4, ticks] {
      let (a, b, c) = try (alone.evaluate(at: t).bodies, beside.evaluate(at: t).bodies, holds.evaluate(at: t).bodies)
      for i in a.indices.prefix(chain.count + held.count) {
        XCTAssertTrue(a[i].position == b[i].position && a[i].rotation == b[i].rotation && a[i].velocity == b[i].velocity && a[i].angular == b[i].angular, "\(i) at \(t)")
        if i < chain.count { XCTAssertTrue(a[i].position == c[i].position && a[i].rotation == c[i].rotation && a[i].velocity == c[i].velocity && a[i].angular == c[i].angular, "\(i) at \(t)") }
      }
    }
  }
  /// What feels the cloth is kept with a tick: so it does not matter whether one plays up to it, jumps to it, or goes back to it.
  func testATickIsTheSameHoweverOneGetsThere() throws {
    let (bodies, height) = cord(20, 0.05, sag: 0.02), ticks = Cloths.isSlow ? 30 : 150, middle = Cloths.isSlow ? 20 : 100
    let cloths = [Cloths.cloth(Cloths.sheet(0.4, 0.4, gap) { [$0, height(0) + 0.03, -$1] }, .wool)]
    let (played, jumped, back) = try (world(bodies, cloths: cloths), world(bodies, cloths: cloths), world(bodies, cloths: cloths))
    for tick in 1...ticks { _ = try played.evaluate(at: tick) }
    let last = try jumped.bits(at: ticks)
    XCTAssertEqual(try played.bits(at: ticks), last)
    _ = try back.bits(at: ticks)
    XCTAssertEqual(try back.bits(at: middle), try played.bits(at: middle))
    XCTAssertEqual(try back.bits(at: ticks), last)
    XCTAssertLessThan(try told(played, bodies, ticks).open, 0.001)
  }
}
