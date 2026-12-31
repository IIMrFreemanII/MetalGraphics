#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

final class RainFallTests: XCTestCase {
  private let all = RainFall.View(forward: [0, 0, 1], cosine: -1, most: 10_000_000, reach: 4, near: 4)

  func testDropsOfEachSizeAreAsManyAsMeasured() {
    let rain = RainFall(rate: 25)
    var found = [Float](repeating: 0, count: 6)
    let moments = 4
    for moment in 0..<moments {
      for drop in rain.drops(near: .zero, at: Double(moment) * 7.3, view: all, tops: nil).drops where drop.diameter >= 1 && drop.diameter < 4 {
        found[Int((drop.diameter - 1) / 0.6)] += 1
      }
    }
    let volume = 4 / 3 * Float.pi * (4 * 4 * 4 - 0.125)
    for bin in 0..<5 {
      let from = 1 + 0.6 * Float(bin), expected = rain.count(from: from, to: from + 0.6) * volume * Float(moments)
      print("MEASURED drops of \(from)…\(from + 0.6) mm: \(found[bin]) found, \(expected) by the law")
      XCTAssertEqual(found[bin], expected, accuracy: 0.05 * expected)
    }
  }

  func testDropsFallAsFastAsMeasured() {
    let drops = RainFall(rate: 25).drops(near: .zero, at: 1, view: all, tops: nil).drops
    for (diameter, speed) in [(Float(1), Float(4.00)), (2, 6.55), (3, 7.95)] {
      XCTAssertEqual(RainFall.speed(diameter), speed, accuracy: 0.01)
    }
    // The drops of a class all fall with its mean speed, which lies within what the law gives.
    for drop in drops {
      XCTAssertGreaterThan(-drop.velocity.y, RainFall.speed(0.6) - 0.01)
      XCTAssertLessThan(-drop.velocity.y, RainFall.speed(RainFall.largest))
    }
  }

  func testTheWaterThatFallsIsTheRain() {
    for rate: Float in [5, 25, 100] {
      let rain = RainFall(rate: rate)
      // Millimetres an hour from the drops of each size: each holds π/6 D³ mm³.
      var all: Double = 0, drawn: Double = 0
      for i in 0..<6000 {
        let d = (Float(i) + 0.5) / 1000
        let water = Double(rain.count(from: d - 0.0005, to: d + 0.0005)) * Double.pi / 6 * pow(Double(d), 3) * Double(RainFall.speed(d)) * 1e-6 * 3600
        all += water
        if d > 0.6 { drawn += water }
      }
      print("MEASURED water that falls at \(rate) mm/h: \(drawn) mm/h in drops from 0.6 mm on, \(all) mm/h in all")
      XCTAssertEqual(drawn, Double(rate), accuracy: 0.15 * Double(rate))
    }
  }

  func testADropGoesOn() {
    let rain = RainFall(rate: 25, wind: [0.8, 0, 0.3]), view = RainFall.View(forward: [0, 0, 1], cosine: -1, most: 10_000_000, reach: 3, near: 3)
    for start in [0.5, 3600.0] {
      let first = rain.drops(near: [1, 1.7, 2], at: start, view: view, tops: nil).drops
      XCTAssertEqual(first, rain.drops(near: [1, 1.7, 2], at: start, view: view, tops: nil).drops)
      let next = rain.drops(near: [1, 1.7, 2], at: start + 0.01, view: view, tops: nil).drops
      var cells = [SIMD3<Int32>: [SIMD3<Float>]]()
      for drop in next { cells[SIMD3<Int32>((drop.position * 4).rounded(.down)), default: []].append(drop.position) }
      var inside = 0, found = 0
      for drop in first {
        let far = simd_distance(drop.position, [1, 1.7, 2])
        guard far > 0.8, far < 2.7 else { continue }
        inside += 1
        let there = drop.position + drop.velocity * 0.01, cell = SIMD3<Int32>((there * 4).rounded(.down))
        search: for x in -1...1 { for y in -1...1 { for z in -1...1 {
          if cells[cell &+ SIMD3(Int32(x), Int32(y), Int32(z))]?.contains(where: { simd_distance($0, there) < 1e-4 }) == true {
            found += 1
            break search
          }
        } } }
      }
      print("MEASURED drops that go on at \(start) s: \(found) of \(inside)")
      XCTAssertGreaterThan(inside, 1000)
      XCTAssertGreaterThanOrEqual(Float(found), 0.95 * Float(inside))
    }
  }

  /// The pieces of a wall and strewn stones, thousands of them: at each place it is as high as the highest one that a line from above meets there.
  func testManyBoxesAtOnce() throws {
    var some = Dice(5), halves = [SIMD3<Float>](), middles = [SIMD4<Float>](), turns = [SIMD4<Float>]()
    func any(_ range: ClosedRange<Float>) -> Float { Float.random(in: range, using: &some) }
    for k in 0..<300 {
      halves.append([any(0.02...0.5), any(0.02...0.3), any(0.02...0.4)])
      // Some lie beyond the edge, and every fourth one is straight.
      middles.append([any(-5...5), any(0.2...2), any(-5...5), 1])
      turns.append(k % 4 == 0 ? [0, 0, 0, 1] : simd_quatf(angle: any(0...6), axis: normalize([any(-1...1), any(-1...1), any(-1...1)])).vector)
    }
    let empty = try TopMap(middle: .zero, size: [8, 8], cell: 0.2, ground: 0)
    var all = empty
    all.cover(boxes: halves, middles, turns)
    let back = turns.map { simd_quatf(vector: $0).inverse }, downs = back.map { $0.act([0, -1, 0]) }
    var other = 0
    for z in 0..<Int(all.count.y) {
      for x in 0..<Int(all.count.x) {
        let at = all.origin + (SIMD2(Float(x), Float(z)) + 0.5) * all.cell, from = SIMD3<Float>(at.x, 5, at.y)
        var top: Float = 0
        for i in halves.indices {
          let p = back[i].act(from - SIMD3(middles[i].x, middles[i].y, middles[i].z)), way = downs[i], a = (-halves[i] - p) / way, b = (halves[i] - p) / way
          let enters = simd_min(a, b).max(), leaves = simd_max(a, b).min()
          if enters <= leaves { top = max(top, 5 - enters) }
        }
        if abs(top - all.heights[x + Int(all.count.x) * z]) > 1e-3 { other += 1 }
      }
    }
    XCTAssertGreaterThan(all.heights.count { $0 > 0 }, 800)
    // Only a line that just grazes an edge can be on either side of it.
    print("MEASURED \(other) of \(all.heights.count) cells differ")
    XCTAssertLessThanOrEqual(other, 2)
    var none = empty
    none.cover(boxes: [], [], [])
    XCTAssertEqual(none, empty)
    // As many as a scene can have, small ones.
    let n = 65_536, small = [SIMD3<Float>](repeating: [0.1, 0.06, 0.08], count: n), places = (0..<n).map { SIMD4<Float>(Float($0 % 256) / 32 - 4, 0.1, Float($0 / 256) / 32 - 4, 1) }
    let turned = (0..<n).map { simd_quatf(angle: Float($0), axis: [0.6, 0, 0.8]).vector }
    var best = Double.infinity
    for _ in 0..<3 {
      var map = empty
      let start = Date()
      map.cover(boxes: small, places, turned)
      best = min(best, Date().timeIntervalSince(start))
    }
    print("MEASURED \(n) boxes in \(best * 1000) ms")
  }

  func testARoofKeepsTheRainOff() throws {
    var tops = try TopMap(middle: .zero, size: [12, 12], cell: 0.05, ground: 0)
    tops.cover(AirObstacle(shape: .box(half: [1, 0.05, 1]), position: [0, 2, 0]))
    XCTAssertEqual(tops.height(at: [0, 0]), 2.05, accuracy: 1e-4)
    XCTAssertEqual(tops.height(at: [0.99, -0.99]), 2.05, accuracy: 1e-4)
    XCTAssertEqual(tops.height(at: [1.5, 0]), 0, accuracy: 1e-4)
    let view = RainFall.View(forward: [0, 0, 1], cosine: -1, most: 1_000_000, reach: 4, near: 4)
    var roof = 0, ground = 0
    for moment in 0..<5 {
      let rain = RainFall(rate: 50).drops(near: [0, 1.5, 0], at: Double(moment) * 0.37, view: view, tops: tops)
      for drop in rain.drops {
        XCTAssertGreaterThanOrEqual(drop.position.y, tops.height(at: [drop.position.x, drop.position.z]))
        if abs(drop.position.x) < 0.95 && abs(drop.position.z) < 0.95 { XCTAssertGreaterThan(drop.position.y, 2.05 - 1e-4) }
      }
      for splash in rain.splashes {
        XCTAssertGreaterThanOrEqual(splash.y, tops.height(at: [splash.x, splash.z]) - 1e-4)
        XCTAssertGreaterThan(splash.w, 0)
        if abs(splash.x) < 0.8 && abs(splash.z) < 0.8 {
          XCTAssertGreaterThan(splash.y, 2.04)
          roof += 1
        }
        if abs(splash.x) > 1.3 || abs(splash.z) > 1.3 { ground += 1; XCTAssertLessThan(splash.y, 0.2) }
      }
    }
    print("MEASURED splash balls: \(roof) on the roof, \(ground) on the ground")
    XCTAssertGreaterThan(roof, 100)
    XCTAssertGreaterThan(ground, 100)
  }

  func testFarDropsAreFewerAndLarger() {
    let rain = RainFall(rate: 25), open: Float = 0.004
    var thinned: Float = 0, whole: Float = 0
    for moment in 0..<5 {
      for near: Float in [3, 14] {
        let view = RainFall.View(forward: [0, 0, 1], cosine: 0.8, most: near == 3 ? 40_000 : 100_000_000, reach: 14, near: near)
        // With all drops there, from the same smallest size on.
        var both = view
        if near == 14 { both.most = Int(Float(100_000_000)) }
        let drops = rain.drops(near: .zero, at: Double(moment) * 0.91, view: view, tops: nil).drops
        let least = rain.least(RainFall.View(forward: [0, 0, 1], cosine: 0.8, most: 40_000, reach: 14, near: 3))
        var covered: Float = 0
        for drop in drops where drop.diameter >= least {
          let long = max(simd_length(drop.velocity) * open, drop.diameter / 1000) * drop.shown
          covered += drop.diameter / 1000 * drop.shown * long / simd_length_squared(drop.position)
        }
        if near == 3 {
          thinned += covered
          XCTAssertLessThanOrEqual(Float(drops.count), 40_000 * 1.15)
          print("MEASURED drops drawn: \(drops.count), from \(least) mm on")
        } else {
          whole += covered
        }
      }
    }
    print("MEASURED picture covered, thinned to whole: \(thinned / whole)")
    var best = Double.infinity
    let tops = try? TopMap(middle: .zero, size: [24, 24], cell: 0.06, ground: -1.7)
    for moment in 0..<5 {
      let start = Date()
      _ = rain.drops(near: .zero, at: Double(moment), view: RainFall.View(forward: [0, 0, 1], cosine: 0.8), tops: tops)
      best = min(best, Date().timeIntervalSince(start))
    }
    print("MEASURED drops and splashes of one moment at 25 mm/h: \(best * 1000) ms")
    XCTAssertEqual(thinned, whole, accuracy: 0.1 * whole)
  }

  /// Those that are too small to be drawn give the light that they bend to the others.
  func testTheDropsThatAreDrawnBendTheLightOfAll() {
    let rain = RainFall(rate: 25)
    XCTAssertEqual(rain.bends(from: 0), 1, accuracy: 1e-6)
    // N(D) D² from 1.5 mm on, as a part of all of it.
    var all: Double = 0, larger: Double = 0
    for i in 0..<20_000 {
      let d = (Double(i) + 0.5) / 1000, much = exp(-Double(rain.steepness) * d) * d * d
      all += much
      if d > 1.5 { larger += much }
    }
    XCTAssertEqual(Double(rain.bends(from: 1.5)), larger / all, accuracy: 0.001)
    let few = RainFall.View(forward: [0, 0, 1], cosine: 0.8, most: 2000), drops = rain.drops(near: .zero, at: 1, view: few, tops: nil).drops
    XCTAssertGreaterThan(rain.least(few), 0.6)
    XCTAssertEqual(drops[0].more, 1 / rain.bends(from: rain.least(few)), accuracy: 1e-4)
  }

  /// Looking only where the eye looks finds the same drops as looking everywhere.
  func testWhatIsInViewIsAllOfIt() throws {
    let rain = RainFall(rate: 50, wind: [3, 0, 1]), eye = SIMD3<Float>(0.3, 1.7, -0.4)
    for forward in [SIMD3<Float>(1, 0, 0), [-1, 0, 0], [0, 0, 1], [0, -1, 0], [0.7, 0.1, -0.7], [-0.3, -0.9, 0.2], [0.95, 0.2, 0.1]].map(simd_normalize) {
      for cosine in [Float(0.97), 0.8, 0.5, 0.2] {
        func drops(_ cosine: Float) -> [RainFall.Drop] { rain.drops(near: eye, at: 3.21, view: .init(forward: forward, cosine: cosine, most: 10_000_000, reach: 4, near: 2), tops: nil).drops }
        let all = drops(-1).filter { simd_dot($0.position - eye, forward) >= cosine * simd_length($0.position - eye) }, seen = drops(cosine)
        XCTAssertGreaterThan(seen.count, 100)
        XCTAssertEqual(seen, all, "\(forward), \(cosine)")
      }
    }
  }

  func testADropIsWhereItIsDrawnOnlyForAPartOfTheTime() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU") }
    // 32 mm long and 2 mm wide.
    let drop = RainFall.Drop(position: [1, 2, 3], velocity: [0, -8, 0], diameter: 2)
    func there(_ drop: RainFall.Drop, open: Float = 0.004, strength: Float = 1) throws -> Float {
      let mesh = try WaterMesh.rain([drop], splashes: [], open: open, strength: strength, on: device)
      return mesh.vertices.contents().assumingMemoryBound(to: SIMD4<Float>.self)[0].w
    }
    XCTAssertEqual(try there(drop), 1.75 / 16, accuracy: 1e-5)
    XCTAssertEqual(try there(drop, open: 0.008), 1.75 / 32, accuracy: 1e-5)
    XCTAssertEqual(try there(drop, strength: 2), 3.5 / 16, accuracy: 1e-5)
    XCTAssertEqual(try there(drop, open: 0), 1)
    var more = drop
    more.more = 3
    XCTAssertEqual(try there(more), 5.25 / 16, accuracy: 1e-5)

    // In groups of those that are there for about as long, each with its own points.
    let mesh = try WaterMesh.rain([drop, more, drop], splashes: [[0, 0, 0, 0.001]], open: 0.004, on: device), groups = mesh.falling()
    XCTAssertEqual(groups.map(\.points.count).sorted(), [6, 6, 12])
    XCTAssertEqual(groups.map(\.there).max(), 1)
    for group in groups {
      XCTAssertEqual(group.triangles.count, 4 * group.points.count)
      XCTAssertEqual(Set(group.triangles), Set(0..<UInt32(group.points.count)))
    }
    let two = try XCTUnwrap(groups.first { $0.points.count == 12 })
    XCTAssertEqual(two.there, 1.75 / 16, accuracy: 1e-5)
    XCTAssertEqual(two.points, Array(mesh.read().points[0..<6] + mesh.read().points[12..<18]))
  }

  func testTheMeshOfDrops() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU") }
    let drop = RainFall.Drop(position: [1, 2, 3], velocity: [0, -8, 0], diameter: 2)
    let mesh = try WaterMesh.rain([drop], splashes: [[0, 0, 0, 0.001]], open: 0.004, on: device)
    let (points, normals, triangles) = mesh.read()
    XCTAssertEqual(points.count, 12)
    XCTAssertEqual(triangles.count, 48)
    XCTAssertEqual(points[0].y, 2 - 0.016, accuracy: 1e-6)
    XCTAssertEqual(points[1].y, 2 + 0.016, accuracy: 1e-6)
    XCTAssertEqual(simd_distance(points[2], points[4]), 0.002, accuracy: 1e-6)
    for i in stride(from: 0, to: triangles.count, by: 3) {
      let (a, b, c) = (Int(triangles[i]), Int(triangles[i + 1]), Int(triangles[i + 2]))
      let out = simd_cross(points[b] - points[a], points[c] - points[a])
      XCTAssertGreaterThan(simd_dot(out, normals[a] + normals[b] + normals[c]), 0)
      let middle: SIMD3<Float> = a < 6 ? [1, 2, 3] : .zero
      XCTAssertGreaterThan(simd_dot(out, points[a] - middle), 0)
    }
    XCTAssertNoThrow(try WaterMesh.rain([], splashes: [], open: 0.004, on: device))
    let many = [RainFall.Drop](repeating: drop, count: 40_000)
    var best = Double.infinity
    for _ in 0..<5 {
      let start = Date()
      _ = try WaterMesh.rain(many, splashes: [], open: 0.004, on: device)
      best = min(best, Date().timeIntervalSince(start))
    }
    print("MEASURED mesh of 40000 drops: \(best * 1000) ms")
    #if !METAL_STAND_IN  // The limit is an M4 Max's; a rented machine's processor took 30 ms.
    XCTAssertLessThan(best, 0.004)
    #endif
  }
}

/// The same numbers every time.
private struct Dice: RandomNumberGenerator {
  var state: UInt64
  init(_ seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
