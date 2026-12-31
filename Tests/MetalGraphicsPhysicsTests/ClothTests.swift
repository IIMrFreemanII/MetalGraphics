import XCTest
import simd
@testable import MetalGraphicsPhysics

/// Cloth: how it hangs, bends, folds, falls and lies on things (docs/Physics.md ▸ Cloth).
final class ClothTests: XCTestCase {
  private let plain = ClothSettings(weight: 0.2, stretch: 5000, shear: 100, bend: 1e-5, thickness: 0.001)
  /// What a cloth does at a tick.
  private func told(_ world: BodyWorld, _ cloth: BodyCloth, _ k: Int = 0, at tick: Int) throws -> (points: [V], told: ClothTold) {
    let x = try world.points(of: k, at: tick)
    return (x, ClothTold(cloth, x, try world.speeds(of: k, at: tick)))
  }

  // MARK: How it hangs and bends

  func testItsPinsBearWhatItWeighs() throws {
    let sheet = Cloths.sheet(1, 1, 0.025) { [$0, -$1, 0.002 * sin(40 * $0)] }
    let pins = sheet.points.indices.filter { i in let p = sheet.points[i], u = (p.x + 0.5) / 0.2; return p.y > 0.4999 && abs(u - u.rounded()) < 0.06 }.map { ClothPin($0) }
    let cloth = Cloths.cloth(sheet, plain, pins: pins), world = try world([], cloths: [cloth])
    let (points, told) = try told(world, cloth, at: 480)
    XCTAssertEqual(pins.count, 6)
    XCTAssertEqual(told.borne, [0, -told.weight, 0], accuracy: 0.01 * told.weight)
    XCTAssertEqual(told.weight, 0.2 * 9.81, accuracy: 0.01)
    XCTAssertLessThan(told.fastest, 0.02)
    XCTAssertEqual(Cloths.crossings(points, cloth.triangles), 0)
    for pin in pins { XCTAssertEqual(points[pin.point], sheet.points[pin.point], accuracy: 1e-6) }
  }
  /// A strip over an edge, as fabrics are measured: clamped flat, it hangs down as the bow of a rod does that bends by its own weight.
  func testAStripBendsAsFabricsDo() throws {
    // The last row that is held bends over half the way to the next, so there the rod begins.
    let free: Float = 0.06, gap: Float = 0.0025, settings = ClothSettings(weight: 0.2, stretch: 1000, bend: 5e-5), weight = settings.weight * 9.81, long = free + gap / 2, rod = bow(long, weight, settings.bend)
    for even in [false, true] {
      let flat = Cloths.sheet(free + 2 * gap, 0.01, gap, even: even) { [$0 + free / 2 - gap, 0, -$1] }, pins = flat.points.indices.filter { flat.points[$0].x < 1e-5 }, ends = flat.points.indices.filter { flat.points[$0].x > free - 1e-5 }
      // It begins as the rod hangs, so that it swings little.
      let hung = flat.points.map { p -> V in p.x <= 0 ? p : V(rod[Int((p.x + gap / 2) / long * Float(rod.count - 1))] - [gap / 2, 0], p.z) }
      let cloth = Cloths.cloth((hung, flat.triangles), settings, pins: pins.map { ClothPin($0) }, made: flat.points), world = try world([], cloths: [cloth])
      var angles = [Float]()
      for tick in stride(from: 240, through: 720, by: 8) {
        let x = try world.points(of: 0, at: tick), end = ends.reduce(V.zero) { $0 + x[$1] } / Float(ends.count) + [gap / 2, 0, 0]
        angles.append(atan2(-end.y, end.x))
      }
      XCTAssertLessThan(angles.max()! - angles.min()!, 0.05)
      // What bends as far as that by its own weight.
      let found = angles.reduce(0, +) / Float(angles.count)
      var low: Float = 1e-5, high: Float = 1e-3
      for _ in 0..<30 { let mid = (low * high).squareRoot(), end = bow(long, weight, mid).last!; if atan2(-end.y, end.x) > found { low = mid } else { high = mid } }
      XCTAssertEqual(low, settings.bend, accuracy: 0.05 * settings.bend, "\(even ? "even" : "square") triangles: \(found * 180 / .pi)°")
    }
  }
  /// Where a rod is all along when it is clamped flat at one end and bends by its own weight.
  private func bow(_ long: Float, _ weight: Float, _ bend: Float) -> [SIMD2<Float>] {
    let n = 2000, step = Double(long) / Double(n), w = Double(weight) / Double(bend), l = Double(long)
    func shoot(_ from: Double, _ each: (SIMD2<Double>) -> Void = { _ in }) -> Double {
      var a = 0.0, k = from, p = SIMD2<Double>.zero
      each(p)
      for i in 0..<n {
        let s = Double(i) * step, mid = a + k * step / 2, bent = k - w * (l - s) * cos(a) * step / 2
        k -= w * (l - s - step / 2) * cos(mid) * step
        p += SIMD2(cos(mid), -sin(mid)) * step
        a += bent * step
        each(p)
      }
      return k
    }
    var low = 0.0, high = 2 * w * l * l
    for _ in 0..<60 { let mid = (low + high) / 2; if shoot(mid) > 0 { high = mid } else { low = mid } }
    var all = [SIMD2<Float>]()
    _ = shoot(low) { all.append(SIMD2<Float>($0)) }
    return all
  }
  /// How stiff it is does not go by how its triangles lie.
  func testItBendsTheSameOnEveryGrid() {
    let r: Float = 0.2
    for (even, angle, shaken) in [(false, Float(0), false), (false, .pi / 4, false), (false, .pi / 4, true), (true, 0, false), (true, .pi / 2, false), (true, 0.4, true)] {
      let turn = simd_quatf(angle: angle, axis: [0, 1, 0])
      var seed: UInt64 = 7
      func next() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) - 0.5 }
      let sheet = Cloths.sheet(0.3, 0.3, 0.01, even: even) { u, v in turn.act(shaken ? [u + 0.005 * next(), 0, -v + 0.005 * next()] : [u, 0, -v]) }
      let rolled = sheet.points.map { V(r * sin($0.x / r), r * (1 - cos($0.x / r)), $0.z) }
      let cloth = Cloths.cloth((rolled, sheet.triangles), ClothSettings(weight: 0.2, stretch: 1000, bend: 1e-3), made: sheet.points)
      let told = ClothTold(cloth, rolled, Array(repeating: .zero, count: rolled.count)), whole = 0.5 * 1e-3 / (r * r) * 0.09
      XCTAssertEqual(Float(told.bending), whole, accuracy: 0.05 * whole, "\(even) \(angle) \(shaken)")
    }
  }
  /// Air pushes with 0.72 N on each square metre at 1 m/s, by the square of how fast it goes, and a little more, so that slow things come to rest.
  func testItFallsAsFastAsTheAirLetsIt() throws {
    let cloth = Cloths.cloth(Cloths.sheet(0.4, 0.4, 0.02) { [$0, 0, -$1] }, plain), world = try world([], cloths: [cloth]), v = try world.speeds(of: 0, at: 200).map { -$0.y }
    let still: Float = 0.1, fast = (0.2 * 9.81 / 0.72 + still * still / 4).squareRoot() - still / 2
    XCTAssertEqual(v.min()!, fast, accuracy: 0.005)
    XCTAssertEqual(v.max()!, fast, accuracy: 0.005)
  }
  func testWhatWasNotMadeFlatKeepsItsShape() throws {
    let hat = Cloths.turned([[0, 0.13], [0.035, 0.127], [0.06, 0.118], [0.08, 0.098], [0.09, 0.07], [0.093, 0.04], [0.1, 0.014], [0.125, 0.002], [0.155, 0]], 24)
    var high = [Float]()
    for settings in [ClothSettings.leather, .cotton] {
      let cloth = Cloths.cloth((hat.points.map { $0 + [0, 0.002, 0] }, hat.triangles), settings, made: hat.points), world = try world([Scenes.floor], cloths: [cloth]), (x, told) = try told(world, cloth, at: 360)
      XCTAssertLessThan(told.fastest, 0.01)
      high.append(x.map(\.y).max()! - x.map(\.y).min()!)
    }
    XCTAssertGreaterThan(high[0], 0.1265, "Leather stands by itself.")
    XCTAssertLessThan(high[1], 0.1245, "Cotton gives a little.")
    XCTAssertGreaterThan(high[1], 0.11)
    // Left alone it flies on and goes on turning, but for the air.
    let spin: V = [1, 2, 3], speeds = hat.points.map { cross(spin, $0) + [0.1, 0.2, 0.3] }
    let cloth = BodyCloth(points: hat.points, triangles: hat.triangles, speeds: speeds, settings: .leather), world = try world([], gravity: .zero, cloths: [cloth])
    func moves(_ tick: Int) throws -> (goes: V, turns: V) {
      let told = try told(world, cloth, at: tick), m = told.told.weight / 9.81, x = told.points, mass = ClothMesh(cloth, held: [], most: (1e9, 1e9))
      let mid = zip(mass.patches.points, mass.mass).reduce(V.zero) { $0 + x[$1.0] * $1.1 } / m
      return (told.told.goes, told.told.turns - cross(mid, told.told.goes))
    }
    let (first, last) = try (moves(0), moves(60))
    XCTAssertLessThan(length(last.goes - first.goes), 0.12 * length(first.goes))
    XCTAssertLessThan(length(last.turns - first.turns), 0.12 * length(first.turns))
  }

  // MARK: What it touches

  /// From 50 g to 50 kg, on a sheet that is held all round.
  func testASheetCatchesWhatFallsOnIt() throws {
    let sheet = Cloths.sheet(0.94, 0.94, 0.02) { [$0, 0, -$1] }, pins = sheet.points.indices.filter { max(abs(sheet.points[$0].x), abs(sheet.points[$0].z)) > 0.4699 }.map { ClothPin($0) }, cloth = Cloths.cloth(sheet, plain, pins: pins)
    for mass: Float in Cloths.isSlow ? [1] : [0.05, 1, 50] {
      // The heaviest swings on it for eight seconds.
      let end = mass > 10 ? 960 : 720, world = try world([Scenes.body(.sphere(0.12), [0.013, 0.4, 0.007], mass)], duration: end, cloths: [cloth])
      let (x, told) = try told(world, cloth, at: end), ball = try world.body(0, at: end)
      let own = ClothMesh(cloth, held: Set(pins.map(\.point)), most: (1e9, 1e9)).mass.reduce(0, +) * 9.81, held = own - told.weight
      XCTAssertEqual(told.borne.y, -(told.weight + mass * 9.81), accuracy: 0.01 * (told.weight + mass * 9.81), "\(mass) kg")
      XCTAssertLessThan(held, 0.2)
      XCTAssertLessThan(length(ball.velocity), 0.02)
      XCTAssertGreaterThan(ball.position.y - 0.12, x.map(\.y).min()! - 0.001, "\(mass) kg")
      XCTAssertEqual(Cloths.crossings(x, cloth.triangles), 0)
    }
  }
  /// Whoever draws it is told what its points lie on: the way out of the slope that a sheet lies on with most of itself, and nothing for what hangs down beyond that.
  func testWhatItLiesOn() throws {
    let turn = simd_quatf(angle: 0.3, axis: normalize([1, 0, 2])), up = turn.act([0, 1, 0]), slope = Scenes.body(.box(half: [0.2, 0.05, 0.2]), [0, 0.5, 0], 0, turned: turn) { $0.friction = 4 }
    let cloth = Cloths.cloth(Cloths.sheet(0.7, 0.7, 0.02) { turn.act([$0, 0.052, -$1]) + [0, 0.5, 0] }, ClothSettings(grip: 4)), world = try world([slope], cloths: [cloth])
    XCTAssertEqual(try world.lying(0, at: 0), Array(repeating: .zero, count: cloth.points.count), "Nothing is known before the first tick.")
    let lies = try world.lying(0, at: 240), x = try world.points(of: 0, at: 240).map { turn.inverse.act($0 - [0, 0.5, 0]) }
    // How high its middle is above the slope. It lies on it with half of its thickness, and rises a little where it bends over the edge.
    var (on, off) = (0, 0)
    for (p, lie) in zip(x, lies) {
      if max(abs(p.x), abs(p.z)) < 0.2, abs(p.y - 0.05) < 0.0007 {
        on += 1
        XCTAssertLessThan(distance(V(lie.x, lie.y, lie.z), up), 0.003)
        XCTAssertGreaterThan(lie.w, 0.9)
      } else if max(abs(p.x), abs(p.z)) > 0.22 || p.y - 0.05 > 0.0016 {
        off += 1
        XCTAssertEqual(lie, .zero)
      }
    }
    XCTAssertGreaterThan(on, 200)
    XCTAssertGreaterThan(off, 400)
  }
  /// A sheet that stands on its edge and falls in folds.
  func testASheetThatFallsInFoldsDoesNotGoThroughItself() throws {
    let cloth = Cloths.cloth(Cloths.sheet(0.5, 1, 0.02) { [$0, $1 + 0.55, 0.004 * sin(9 * $1) + 0.002 * sin(14 * $0)] }, plain), world = try world([Scenes.floor], cloths: [cloth])
    for tick in stride(from: 40, through: 400, by: 40) { XCTAssertEqual(Cloths.crossings(try world.points(of: 0, at: tick), cloth.triangles), 0, "tick \(tick)") }
    guard !Cloths.isSlow else { return }
    let (x, told) = try told(world, cloth, at: 720)
    XCTAssertLessThan(told.fastest, 0.02)
    XCTAssertGreaterThan(x.map(\.y).min()!, 0.0002)
    XCTAssertLessThan(x.map(\.y).max()!, 0.2)
  }
  /// Ten sheets that fall on each other, each turned another way: none gets through another, and they lie in the order in which they fell.
  func testTenLayersLieInOrder() throws {
    let cloths = (0..<10).map { k in
      let turn = simd_quatf(angle: 0.7 * Float(k), axis: [0, 1, 0])
      return Cloths.cloth(Cloths.sheet(0.4, 0.4, 0.02) { turn.act([$0, 0, -$1]) + [0, 0.02 + 0.02 * Float(k), 0] }, plain)
    }
    let world = try world([Scenes.floor], cloths: cloths)
    for tick in [90, 180, 360] {
      let layers = try cloths.indices.map { try world.points(of: $0, at: tick) }
      var all = [V](), triangles = [SIMD3<UInt32>]()
      for (k, x) in layers.enumerated() { triangles += cloths[k].triangles.map { $0 &+ UInt32(all.count) }; all += x }
      XCTAssertEqual(Cloths.crossings(all, triangles), 0, "tick \(tick)")
      for k in 1..<10 {
        for p in layers[k] where abs(p.x) < 0.12 && abs(p.z) < 0.12 {
          guard let under = Cloths.height(layers[k - 1], cloths[k - 1].triangles, p.x, p.z) else { continue }
          XCTAssertGreaterThan(p.y, under, "layer \(k) at tick \(tick)")
        }
      }
    }
    for k in cloths.indices { XCTAssertLessThan(try told(world, cloths[k], k, at: 360).told.fastest, 0.05) }
  }
  /// Crates that fall on a sheet which hangs by its corners, begun in several ways: all together they never have more energy than before, they come to rest, and the sheet lies on them everywhere.
  func testCratesOnASheetGainNothing() throws {
    let sheet = Cloths.sheet(1, 1, 0.025) { [$0, 0.4, -$1] }, cloth = Cloths.cloth(sheet, plain, pins: Cloths.corners(1, 1, 0.025).map { ClothPin($0) }), half: V = [0.05, 0.04, 0.06], mass: Float = 0.4
    let I: V = mass / 3 * (V(repeating: length_squared(half)) - half * half)
    for start in Cloths.isSlow ? [5] : [2, 5, 11] {
      let crates = (0..<6).map { k -> RigidBody in
        let at = V(0.19 * Float(k % 3 - 1), 0.6 + 0.19 * Float(k / 3), 0.05 * Float(k % 2)), turn = simd_quatf(angle: 0.7 * Float(k) + 0.37 * Float(start), axis: normalize([1, 0.4 + 0.1 * Float(start % 7), 0.2]))
        return Scenes.body(.box(half: half), at, mass, turned: turn)
      }
      let world = try world([Scenes.floor] + crates, duration: 1200, cloths: [cloth])
      func energy(_ tick: Int) throws -> (all: Double, fastest: Float) {
        let own = try told(world, cloth, at: tick).told
        var all = own.energy, fastest = own.fastest
        for k in 1...6 {
          let b = try world.body(k, at: tick), w = b.rotation.inverse.act(b.angular)
          let high: Float = mass * 9.81 * b.position.y, goes: Float = mass / 2 * length_squared(b.velocity), turns: Float = dot(I * w, w) / 2
          all += Double(high + goes + turns)
          fastest = max(fastest, length(b.velocity))
          XCTAssertGreaterThan(b.position.y, 0.05, "start \(start), crate \(k) at tick \(tick)")
        }
        return (all, fastest)
      }
      let first = try energy(0).all
      var before = first
      for tick in stride(from: 10, through: 600, by: 10) {
        let now = try energy(tick).all
        XCTAssertLessThan(now, before + 0.002 * first, "start \(start), tick \(tick)")
        before = min(before, now)
      }
      XCTAssertLessThan(try energy(1200).fastest, 0.05, "start \(start)")
      // Nowhere in its triangles does it lie in a crate.
      let x = try world.points(of: 0, at: 1200)
      for k in 1...6 {
        let b = try world.body(k, at: 1200), own = x.map { b.rotation.inverse.act($0 - b.position) }
        var deepest: Float = 0
        for t in cloth.triangles {
          let (p, q, r) = (own[Int(t.x)], own[Int(t.y)], own[Int(t.z)])
          if (simd_min(p, simd_min(q, r)) - half).max() > 0 || (-simd_max(p, simd_max(q, r)) - half).max() > 0 { continue }
          for i in 0...16 {
            for j in 0...(16 - i) {
              let s = Float(i) / 16, e = Float(j) / 16, place: V = (1 - s - e) * p + s * q + e * r
              deepest = max(deepest, (half - abs(place)).min())
            }
          }
        }
        XCTAssertLessThan(deepest, 0.0002, "start \(start), crate \(k)")
      }
    }
  }
  /// What the cloth takes, the thing has lost: all but what the points under it are heavier for a while than they weigh.
  func testABallThatFliesIntoItLosesWhatItGives() throws {
    let cloth = Cloths.cloth(Cloths.sheet(0.3, 0.3, 0.02) { [$0, -$1, 0] }, ClothSettings(weight: 1, stretch: 5000, bend: 1e-4, thickness: 0.001))
    let world = try world([Scenes.body(.sphere(0.05), [0.01, 0.02, 0.06], 1) { $0.velocity = [0, 0, -1] }], gravity: .zero, cloths: [cloth])
    let (_, told) = try told(world, cloth, at: 12), ball = try world.body(0, at: 12)
    XCTAssertGreaterThan(-told.goes.z, 0.03, "It takes the cloth along.")
    XCTAssertEqual(ball.velocity + told.goes, [0, 0, -1], accuracy: 0.015)
  }
  /// Things that are smaller than its triangles.
  func testWhatIsSmallStaysOnIt() throws {
    let sheet = Cloths.sheet(0.6, 0.6, 0.02) { [$0, 0.4, -$1] }, cloth = Cloths.cloth(sheet, plain, pins: Cloths.corners(0.6, 0.6, 0.02).map { ClothPin($0) }), r: Float = 0.006
    let things = (0..<9).map { k -> RigidBody in
      let at: V = [0.04 * Float(k % 3) - 0.043, 0.45, 0.04 * Float(k / 3) - 0.037], turn = simd_quatf(angle: Float(k), axis: normalize([1, 0.4, 0.2]))
      return Scenes.body(k % 3 == 0 ? .sphere(r) : k % 3 == 1 ? .box(half: [r, r, r]) : .capsule(radius: r / 2, halfLength: 2 * r), at, 0.005, turned: turn)
    }
    let world = try world(things, cloths: [cloth]), x = try world.points(of: 0, at: 300)
    for k in things.indices {
      let p = try world.body(k, at: 300).position, under = try XCTUnwrap(Cloths.height(x, cloth.triangles, p.x, p.z), "thing \(k) is beside it")
      XCTAssertGreaterThan(p.y, under, "thing \(k)")
      XCTAssertLessThan(p.y - under, 0.02, "thing \(k)")
    }
  }
  func testItOnlyTouchesWhatItMay() throws {
    let sheet = Cloths.sheet(0.4, 0.4, 0.02) { [$0, 0.3, -$1] }
    var cloth = Cloths.cloth(sheet, plain, pins: Cloths.corners(0.4, 0.4, 0.02).map { ClothPin($0) })
    cloth.mask = 1
    let world = try world([Scenes.body(.sphere(0.04), [-0.08, 0.4, 0], 0.1), Scenes.body(.sphere(0.04), [0.08, 0.4, 0], 0.1) { $0.group = 2 }], cloths: [cloth])
    XCTAssertGreaterThan(try world.body(0, at: 120).position.y, 0.15)
    XCTAssertLessThan(try world.body(1, at: 120).position.y, -1)
  }

  // MARK: What holds it

  /// A crate that hangs on a strip: that bears both, and its points go exactly where the crate has them.
  func testWhatHangsOnItPullsAtItsPins() throws {
    let sheet = Cloths.sheet(0.3, 0.5, 0.02) { [$0, 1.25 - $1, 0] }, top = sheet.points.indices.filter { sheet.points[$0].y > 1.4999 }, low = sheet.points.indices.filter { sheet.points[$0].y < 1.0001 }
    let cloth = Cloths.cloth(sheet, plain, pins: top.map { ClothPin($0) } + low.map { ClothPin($0, to: 0) })
    for mass: Float in Cloths.isSlow ? [5] : [0.05, 5] {
      let world = try world([Scenes.body(.box(half: [0.15, 0.02, 0.03]), [0, 0.98, 0], mass)], cloths: [cloth]), (x, told) = try told(world, cloth, at: 600), crate = try world.body(0, at: 600)
      let own = ClothMesh(cloth, held: Set(top + low), most: (1e9, 1e9))
      var above = V.zero, held: Float = 0
      for i in top { above += told.pulls[i]! }
      for i in low { held += own.mass[Int(own.patches.number[i])] }
      let weight: Float = told.weight + 9.81 * (mass + held)
      XCTAssertEqual(above, V(0, -weight, 0), accuracy: 0.01 * weight)
      for i in low { XCTAssertEqual(x[i], crate.position + crate.rotation.act(sheet.points[i] - [0, 0.98, 0]), accuracy: 1e-5) }
    }
  }
  /// A flag whose pole is carried around, and the wind in it.
  func testItGoesWhereWhatHoldsItGoes() throws {
    var settings = plain
    settings.wind = [4, 0, 0]
    let sheet = Cloths.sheet(0.4, 0.3, 0.02) { [$0 + 0.215, 1 - $1, 0] }, held = sheet.points.indices.filter { sheet.points[$0].x < 0.0151 }
    func pole(_ tick: Int) -> BodyPlace {
      let t = Float(tick) / 120, at = V(0.3 * sin(2 * t), 0.9, 0.3 * (1 - cos(2 * t))), turn = simd_quatf(angle: t, axis: [0, 1, 0]), tilt = simd_quatf(angle: 0.3 * sin(3 * t), axis: [1, 0, 0])
      return BodyPlace(at, turn * tilt)
    }
    let cloth = Cloths.cloth(sheet, settings, pins: held.map { ClothPin($0, to: 0) }), world = try world([Scenes.body(.capsule(radius: 0.015, halfLength: 0.4), [0, 0.9, 0], 0)], ways: [pole], cloths: [cloth])
    var flown: Float = 0
    for tick in stride(from: 30, through: 360, by: 30) {
      let x = try world.points(of: 0, at: tick), at = pole(tick)
      flown += (x.reduce(V.zero, +) / Float(x.count) - at.position).x / 12
      for i in held { XCTAssertEqual(x[i], at.position + at.rotation.act(sheet.points[i] - [0, 0.9, 0]), accuracy: 2e-5) }
      XCTAssertEqual(Cloths.crossings(x, cloth.triangles), 0)
      XCTAssertLessThan(try told(world, cloth, at: tick).told.most, 0.05)
    }
    XCTAssertGreaterThan(flown, 0.1, "It flies with the wind.")
  }
  /// What holds it is elsewhere at once, as a figure is that begins its walk again: all that hangs on that and on nothing else goes along, cloth, ropes and what they carry.
  func testItGoesAlongWhenItsHolderJumps() throws {
    let begins = BodyPlace([0, 2, 0], simd_quatf(angle: .pi / 2, axis: [0, 0, 1])), after = BodyPlace([3, 2.4, 1], simd_quatf(angle: 1.2, axis: [0, 1, 0]) * begins.rotation, jumps: true)
    func pole(_ jumps: Int) -> (Int) -> BodyPlace { { $0 < jumps ? begins : $0 == jumps ? after : BodyPlace(after.position, after.rotation) } }
    let stands = Scenes.body(.capsule(radius: 0.02, halfLength: 0.5), begins.position, 0, turned: begins.rotation), sheet = Cloths.sheet(0.4, 0.4, 0.02) { [$0 + 0.25, 1.8 - $1, 0.01 * sin(12 * $0 + 1) * (0.2 + $1)] }
    let upper = sheet.points.indices.filter { sheet.points[$0].y > 1.999 }, corner = sheet.points.indices.min { distance(sheet.points[$0], [0.05, 1.6, 0]) < distance(sheet.points[$1], [0.05, 1.6, 0]) }!
    let weight = Scenes.body(.box(half: V(repeating: 0.02)), [0.05, 1.58, 0], 0.05), crate = Scenes.body(.box(half: V(repeating: 0.05)), [-0.3, 1.45, 0], 1)
    let rope = Scenes.rope((0...8).map { [-0.3, 2 - 0.0625 * Float($0), 0] }, 0.01, radius: 0.005, from: stands, to: crate), bodies = [weight, crate] + rope + [stands], last = bodies.count - 1
    let pins = upper.map { ClothPin($0, to: last) } + [ClothPin(corner, to: 0)]
    func world(_ pins: [ClothPin], _ way: @escaping (Int) -> BodyPlace) throws -> BodyWorld { try self.world(bodies, ways: [way], cloths: [Cloths.cloth(sheet, .cotton, pins: pins)]) }
    /// All of it as the pole sees it.
    func seen(_ world: BodyWorld, _ tick: Int, _ pole: BodyPlace) throws -> [V] {
      let state = try world.evaluate(at: tick).bodies
      return try (state.prefix(last).map(\.position) + world.points(of: 0, at: tick)).map { pole.rotation.inverse.act($0 - pole.position) }
    }
    let one = try world(pins, pole(481)), still = try world(pins) { _ in begins }
    XCTAssertEqual(try one.bits(at: 480), try still.bits(at: 480), "Until then nothing is different.")
    var most: Float = 0
    for tick in [481, 482, 490, 520, 600] {
      let now = try seen(one, tick, after), there = try seen(still, tick, begins)
      most = max(most, zip(now, there).map { distance($0, $1) }.max()!)
    }
    print("MEASURED what hangs there is up to \(most * 1000) mm from where it hangs on one that stands")
    // Not to the last bit: rounded otherwise, it swings a little otherwise.
    XCTAssertLessThan(most, 1e-3)
    XCTAssertEqual(Cloths.crossings(try one.points(of: 0, at: 600), sheet.triangles), 0)
    if !Cloths.isSlow {
      // However one gets there.
      let two = try world(pins, pole(481)), three = try world(pins, pole(481))
      XCTAssertEqual(try two.bits(at: 600), try one.bits(at: 600))
      var tick = 0
      while tick < 600 { tick = max(tick, try three.advance(to: 600, within: 0.002)) }
      XCTAssertEqual(try three.bits(at: 600), try one.bits(at: 600))
      XCTAssertEqual(try one.bits(at: 481), try two.bits(at: 481))
    }
    // Held in the world as well it does not go there, and is pulled.
    let held = try world(pins + [ClothPin(sheet.points.count - 1)], pole(481)), x = try held.points(of: 0, at: 481)
    XCTAssertEqual(x[sheet.points.count - 1], sheet.points[sheet.points.count - 1], accuracy: 1e-5)
  }

  // MARK: The same every time

  /// Before the timeline begins a cloth does what it would do while all else stands still, and one that is not to settle stays as it is.
  func testItHangsThereAsItBegins() throws {
    let sheet = Cloths.sheet(0.6, 0.6, 0.025) { [$0, 0.4, -$1] }, other = Cloths.sheet(0.2, 0.2, 0.05) { [$0 + 1, 0.5, -$1] }
    var cloth = Cloths.cloth(sheet, .cotton)
    let thrown = Cloths.cloth(other, .silk, speed: [0, 2, 0])
    func bodies(_ mass: Float) -> [RigidBody] { [Scenes.floor, Scenes.body(.sphere(0.12), [0, 0.2, 0], 2 * mass), Scenes.body(.box(half: [0.05, 0.05, 0.05]), [0.2, 0.6, 0.1], 0.3 * mass)] }
    let still = try world(bodies(0), cloths: [cloth])
    cloth.settles = 240
    let (one, two) = try (world(bodies(1), cloths: [cloth, thrown]), world(bodies(1), cloths: [cloth, thrown]))
    XCTAssertFalse(one.isSettled)
    XCTAssertEqual(try one.advance(to: 30, within: 0), 0)
    XCTAssertEqual(try one.settling(0)?.count, sheet.points.count)
    let begins = try one.points(of: 0, at: 0)
    XCTAssertTrue(one.isSettled)
    XCTAssertNil(try one.settling(0))
    XCTAssertEqual(begins, try still.points(of: 0, at: 240))
    XCTAssertEqual(try one.speeds(of: 0, at: 0), try still.speeds(of: 0, at: 240))
    XCTAssertGreaterThan(begins.map(\.y).max()! - begins.map(\.y).min()!, 0.15, "It lies over the ball.")
    for (i, p) in try one.points(of: 1, at: 0).enumerated() { XCTAssertEqual(p, other.points[i], accuracy: 1e-6) }
    XCTAssertTrue(try one.speeds(of: 1, at: 0).allSatisfy { distance($0, [0, 2, 0]) < 0.0011 })
    XCTAssertEqual(try one.body(1, at: 0).position, [0, 0.2, 0])
    let last = try two.bits(at: 120)
    XCTAssertEqual(try one.bits(at: 120), last)
    XCTAssertEqual(try two.points(of: 0, at: 0), begins)
    XCTAssertLessThan(try one.body(2, at: 60).position.y, 0.45, "The crate falls only when the timeline begins.")
  }
  /// Played in small pieces, jumped to, and gone back to, with crates on it, one that hangs from it, and folds that make ticks be given again.
  func testATickIsTheSameHoweverOneGetsThere() throws {
    let sheet = Cloths.sheet(0.6, 0.6, 0.025) { [$0, 0.5, -$1] }, low = Cloths.sheet(0.5, 0.5, 0.025) { [$0 + 0.03, 0.42, -$1 + 0.02] }, corner = Cloths.corners(0.6, 0.6, 0.025)
    let cloths = [Cloths.cloth(sheet, plain, pins: [ClothPin(corner[0]), ClothPin(corner[1]), ClothPin(corner[2], to: 1)]), Cloths.cloth(low, .cotton, speed: [0, -20, 0])]
    let bodies = [Scenes.floor, Scenes.body(.box(half: [0.04, 0.04, 0.04]), [-0.3, 0.46, 0.3], 0.3), Scenes.body(.box(half: [0.15, 0.1, 0.1]), [0, 0.1, 0], 0), Scenes.body(.sphere(0.05), [0, 0.6, 0], 0.5)]
    let (played, jumped, back) = try (world(bodies, cloths: cloths), world(bodies, cloths: cloths), world(bodies, cloths: cloths))
    for tick in stride(from: 3, through: 180, by: 3) { _ = try played.body(0, at: tick) }
    let last = try jumped.bits(at: 180)
    XCTAssertGreaterThan(jumped.retries, 0, "It should also be tried where ticks are given again.")
    XCTAssertEqual(try played.bits(at: 180), last)
    _ = try back.bits(at: 180)
    XCTAssertEqual(try back.bits(at: 70), try played.bits(at: 70))
    XCTAssertEqual(try back.bits(at: 180), last)
  }
  func testFabricsAreKeptAsTheyAre() throws {
    for fabric in [ClothSettings.silk, .cotton, .denim, .wool, .leather, .rubber] {
      XCTAssertTrue(fabric.isValid)
      XCTAssertEqual(try JSONDecoder().decode(ClothSettings.self, from: JSONEncoder().encode(fabric)), fabric)
    }
  }
  func testWrongClothIsRefused() throws {
    let sheet = Cloths.sheet(0.2, 0.2, 0.05) { [$0, 1, -$1] }
    func refused(_ words: String? = nil, _ change: (inout BodyCloth) -> Void, line: UInt = #line) {
      var cloth = Cloths.cloth(sheet)
      change(&cloth)
      XCTAssertThrowsError(try world([Scenes.floor], cloths: [cloth]), line: line) { if let words { XCTAssertTrue("\($0)".contains(words), "\($0)", line: line) } }
    }
    refused { $0.settings.weight = 0 }
    refused { $0.settings.stretch = .nan }
    refused { $0.threads = .zero }
    refused("needs a surface") { $0.triangles = [] }
    refused { $0.triangles[3].x = 1000 }
    refused { $0.triangles[3].x = $0.triangles[3].y }
    refused { $0.made = [.zero] }
    refused { $0.speeds = [.zero] }
    refused("within 8 km") { $0.points[2].x = 9000 }
    refused { $0.settles = -1 }
    refused { $0.pins = [ClothPin(-1)] }
    refused { $0.pins = [ClothPin(1), ClothPin(1)] }
    refused { $0.pins = [ClothPin(1, to: 1)] }
    XCTAssertNoThrow(try world([Scenes.floor], cloths: [Cloths.cloth(sheet)]).points(of: 0, at: 1))
  }
}
