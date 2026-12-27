import XCTest
import simd
@testable import MetalGraphicsEffects

final class ThinWaterTests: XCTestCase {
  private func flat(_ size: SIMD2<Float>, cell: Float = 0.06, uneven: Float = 0, soaks: Float = 0) throws -> ThinWater.Ground {
    .init(tops: try TopMap(middle: .zero, size: size, cell: cell, ground: 0), uneven: uneven, soaks: soaks)
  }

  func testNoWaterIsLost() throws {
    var tops = try TopMap(middle: .zero, size: [4, 3], cell: 0.05, ground: 0)
    tops.cover(AirObstacle(shape: .box(half: [0.4, 0.2, 0.4]), position: [0.5, 0, 0], rotation: simd_quatf(angle: 0.2, axis: [0, 0, 1])))
    let water = try ThinWater(.init(tops: tops, uneven: 8, soaks: 3))
    for _ in 0..<1800 { water.step(1.0 / 30, rain: 100) }
    water.step(120, rain: 50)
    let books = water.litres + water.drained + water.soaked
    print("MEASURED water: \(water.fallen) l fell, \(water.litres) l lie, \(water.drained) l drained, \(water.soaked) l soaked, off by \(abs(books - water.fallen) / water.fallen)")
    XCTAssertGreaterThan(water.drained, 0)
    XCTAssertGreaterThan(water.soaked, 0)
    XCTAssertEqual(books, water.fallen, accuracy: 1e-4 * water.fallen)
    XCTAssertGreaterThanOrEqual(water.depths.min()!, -1e-4)
  }

  func testAFilmRunsDownASlope() throws {
    let cell: Float = 0.05
    // 2 % down along x, and so wide that what runs off at the sides does not reach the middle.
    var tops = try TopMap(middle: [2.5, 0], size: [5, 4], cell: cell, ground: 0)
    for x in 0..<100 { tops.cover(AirObstacle(shape: .box(half: [cell / 2, 0.01, 2]), position: [Float(x) * cell + cell / 2, 0.02 * (5 - Float(x) * cell) - 0.01, 0])) }
    XCTAssertEqual(tops.height(at: [0.025, 0]) - tops.height(at: [4.975, 0]), 0.099, accuracy: 1e-4)
    let water = try ThinWater(.init(tops: tops, uneven: 0, soaks: 0))
    // In steps as short as along a timeline: longer ones let less than the film over at a time.
    for _ in 0..<12_000 { water.step(1.0 / 30, rain: 25) }
    let foot = water.depths[96 + 100 * 40]
    let q = 25.0 / 1000 / 3600 * 4.825
    let film = pow(q * 3e-6 / (9.81 * 0.02), 1.0 / 3) * 1000
    print("MEASURED depth at the foot of the slope: \(foot) mm, by the film law \(film) mm")
    XCTAssertEqual(Double(foot), film, accuracy: 0.1 * film)
  }

  func testAHollowFillsToItsRim() throws {
    var tops = try TopMap(middle: .zero, size: [2, 2], cell: 0.05, ground: 0)
    for (x, z, w, d): (Float, Float, Float, Float) in [(0, 0.5, 0.55, 0.05), (0, -0.5, 0.55, 0.05), (0.5, 0, 0.05, 0.55), (-0.5, 0, 0.05, 0.55)] {
      tops.cover(AirObstacle(shape: .box(half: [w, 0.005, d]), position: [x, 0.005, z]))
    }
    let water = try ThinWater(.init(tops: tops, uneven: 0, soaks: 0))
    water.step(900, rain: 100)
    water.step(900, rain: 0)
    let middle = water.depths[20 + 40 * 20]
    print("MEASURED depth in a hollow with a rim of 10 mm: \(middle) mm")
    XCTAssertGreaterThan(middle, 9.5)
    XCTAssertLessThan(middle, 11)
  }

  func testPuddlesGatherInTheHollows() throws {
    let large = try ThinWater(flat([24, 24], cell: 0.1, uneven: 6))
    XCTAssertEqual(large.bed.min()!, -0.006, accuracy: 0.0003)
    XCTAssertEqual(large.bed.max()!, 0, accuracy: 0.0003)
    // Hollows deeper than all the rain that falls, or it would lie nearly everywhere.
    let water = try ThinWater(flat([8, 8], uneven: 20))
    water.step(600, rain: 25)
    let depths = water.depths, mean = depths.reduce(0, +) / Float(depths.count)
    print("MEASURED puddles: mean \(mean) mm, deepest \(depths.max()!) mm, hollows from \(water.bed.min()! * 1000) to \(water.bed.max()! * 1000) mm")
    XCTAssertGreaterThanOrEqual(depths.max()!, 3 * mean)
  }

  func testHollowsStayInTheirPlaceInTheWorld() throws {
    let one = try ThinWater(flat([4, 4], cell: 0.5, uneven: 6))
    let two = try ThinWater(.init(tops: try TopMap(middle: [1, 0.5], size: [4, 4], cell: 0.5, ground: 0), uneven: 6, soaks: 0))
    for z in 1..<8 { for x in 2..<8 { XCTAssertEqual(one.bed[x + 8 * z], two.bed[x - 2 + 8 * (z - 1)], accuracy: 1e-7) } }
  }

  func testTheSameStepsGiveTheSameBitsAndCanBeGoneBackTo() throws {
    let one = try ThinWater(flat([3, 3], uneven: 6)), two = try ThinWater(flat([3, 3], uneven: 6))
    for water in [one, two] { for _ in 0..<100 { water.step(1.0 / 30, rain: 300) } }
    XCTAssertEqual(one.depths.map(\.bitPattern), two.depths.map(\.bitPattern))
    let moment = one.save()
    for _ in 0..<50 { one.step(1.0 / 30, rain: 300) }
    let later = one.depths, drained = one.drained
    one.restore(moment)
    XCTAssertEqual(one.depths, two.depths)
    for _ in 0..<50 { one.step(1.0 / 30, rain: 300) }
    XCTAssertEqual(one.depths.map(\.bitPattern), later.map(\.bitPattern))
    XCTAssertEqual(one.drained, drained)
  }

  func testAWheelPushesTheWaterAside() throws {
    let water = try ThinWater(flat([4, 4], cell: 0.05))
    water.step(60, rain: 200)
    let before = water.litres + water.drained, depths = water.depths
    water.roll(from: [-1, 0.01], to: [1, 0.01], width: 0.2, left: 0.2)
    XCTAssertEqual(water.litres + water.drained, before, accuracy: 1e-4 * before)
    var most: Float = 0, raised = 0
    for z in 0..<80 {
      for x in 0..<80 {
        let p = SIMD2(Float(x) + 0.5, Float(z) + 0.5) * 0.05 - 2, now = water.depths[x + 80 * z]
        if abs(p.y - 0.01) <= 0.1 && abs(p.x) <= 1 { most = max(most, now) } else if now > depths[x + 80 * z] + 0.01 { raised += 1 }
      }
    }
    print("MEASURED under a wheel: \(most) mm left, \(raised) cells beside it got deeper")
    XCTAssertLessThanOrEqual(most, 0.2 + 1e-5)
    XCTAssertGreaterThan(raised, 30)
  }

  func testTheTimeOfAStep() throws {
    let water = try ThinWater(flat([30.72, 30.72], uneven: 6))
    XCTAssertEqual(water.depths.count, 512 * 512)
    water.step(120, rain: 100)
    var best = Double.infinity
    for _ in 0..<20 {
      let start = Date()
      water.step(1.0 / 30, rain: 25)
      best = min(best, Date().timeIntervalSince(start))
    }
    print("MEASURED one part over 512 × 512 cells: \(best * 1000) ms")
    XCTAssertLessThan(best, 0.003)
  }

  func testTheSameTickIsTheSameHoweverOneGotThere() throws {
    let setup = ThinTrack.Setup(ground: try flat([3, 3], uneven: 6, soaks: 1), rate: 25, pace: 30, before: 5)
    let direct = try ThinTrack(setup).depths(at: 700)
    let walked = try ThinTrack(setup)
    var last = [Float]()
    for tick in 0...700 { last = walked.depths(at: tick) }
    XCTAssertEqual(last.map(\.bitPattern), direct.map(\.bitPattern))
    _ = walked.depths(at: 1500)
    XCTAssertEqual(walked.depths(at: 700).map(\.bitPattern), direct.map(\.bitPattern))
    XCTAssertEqual(walked.depths(at: 703), direct)
    XCTAssertNotEqual(walked.depths(at: 704), direct)
    // With so many moments that every other one is dropped.
    _ = walked.depths(at: 240 * 70)
    XCTAssertEqual(walked.depths(at: 700).map(\.bitPattern), direct.map(\.bitPattern))
  }

  /// In a shower water stands in the hollows, and between them there is only what is on its way there. Faster than in truth it comes to the same.
  func testPuddlesStandInTheHollows() throws {
    let ground = try flat([12, 12], uneven: 20)
    func puddles(_ track: ThinTrack, _ tick: Int) -> (part: Float, mean: Float) {
      let depths = track.depths(at: tick)
      return (Float(depths.count { $0 > 1 }) / Float(depths.count), depths.reduce(0, +) / Float(depths.count))
    }
    let truth = try ThinTrack(.init(ground: ground, rate: 25, pace: 1, before: 5)), start = puddles(truth, 0), later = puddles(truth, 1200)
    print("MEASURED puddles after 5 min of 25 mm/h: \(start.part) of the ground, \(start.mean) mm on average; ten seconds later \(later.part), \(later.mean) mm")
    XCTAssert((0.2...0.8).contains(start.part), "\(start.part)")
    XCTAssertEqual(later.part, start.part, accuracy: 0.05)
    let fast = puddles(try ThinTrack(.init(ground: ground, rate: 25, pace: 30, before: 0)), 1200), slow = puddles(try ThinTrack(.init(ground: ground, rate: 25, pace: 1, before: 0)), 36_000)
    print("MEASURED five minutes in ten seconds: \(fast.part) of the ground, \(fast.mean) mm; as they are \(slow.part), \(slow.mean) mm")
    // Its steps are longer, which holds the water back a little.
    XCTAssertEqual(fast.part, slow.part, accuracy: 0.08)
    XCTAssertEqual(fast.mean, slow.mean, accuracy: 0.1 * slow.mean)
  }

  func testWheelTracksAlongATimelineAndTheFilm() throws {
    let setup = ThinTrack.Setup(ground: try flat([3, 3]), rate: 30, pace: 10, before: 0.5)
    let dry = try ThinTrack(setup).depths(at: 480)
    let track = try ThinTrack(setup)
    var asked = [Int]()
    var under = [Float]()
    track.wheels = { tick, depth in
      asked.append(tick)
      under.append(depth([0, 0]) ?? -1)
      XCTAssertNil(depth([1.6, 0]), "beside the map")
      return [([-1, 0], [1, 0], 0.2)]
    }
    let rolled = track.depths(at: 480)
    XCTAssertEqual(asked, Array(stride(from: 4, through: 480, by: 4)))
    let middle = 25 + 50 * 25
    XCTAssertLessThan(rolled[middle], dry[middle])
    // What stood there before the first wheel, and then no more than has gathered since the last one.
    XCTAssertEqual(under[0], 0.25, accuracy: 0.02)
    XCTAssertLessThan(under[1], 0.22)
    XCTAssertEqual(track.film(at: 0), 0.25, accuracy: 1e-6)
    XCTAssertEqual(track.film(at: 120), 0.25 + 300.0 / 3600, accuracy: 1e-6)
    XCTAssertEqual(track.film(at: 1_000_000), 0.4)
  }

  /// The tops of a mesh are where its triangles are, and a mesh and a form of the same size give the same map.
  func testAMeshIsInTheMapOfTops() throws {
    let box = Form.box([0.5, 0.4, 0.3]), turn = simd_quatf(angle: 0.5, axis: [0, 1, 0])
    var form = try TopMap(middle: .zero, size: [2, 2], cell: 0.04, ground: 0), mesh = form
    form.cover(AirObstacle(shape: .box(half: [0.5, 0.4, 0.3]), position: [0.2, 0.5, 0.1], rotation: turn))
    mesh.cover(box.positions.map { turn.act($0) + [0.2, 0.5, 0.1] }, corners: box.indices)
    let off = zip(form.heights, mesh.heights).count { abs($0 - $1) > 0.002 }
    XCTAssertLessThan(off, 40, "cells along the edge")
    XCTAssertEqual(mesh.height(at: [0.2, 0.1]), 0.9, accuracy: 1e-4)
    XCTAssertEqual(mesh.height(at: [-0.9, -0.9]), 0)
    // A slope is a slope.
    var slope = try TopMap(middle: .zero, size: [2, 2], cell: 0.04, ground: nil)
    slope.cover([[-1, 0, -1], [1, 1, -1], [1, 1, 1], [-1, 0, 1]], corners: [0, 1, 2, 0, 2, 3])
    XCTAssertEqual(slope.height(at: [0.5, 0.3]), 0.75, accuracy: 1e-3)
    XCTAssertEqual(slope.height(at: [-0.5, 0.3]), 0.25, accuracy: 1e-3)
  }
}
