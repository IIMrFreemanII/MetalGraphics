import MetalGraphicsNodes
import XCTest
import simd
@testable import MetalGraphicsHair

/// Hair that follows ready curves, on a flat square of 20 cm: a hair is its curve, moved to its own root.
final class GroomCurvesTests: XCTestCase {
  private static let cook = Result { try GroomCook.new() }
  private static let each = 24

  private func skin(_ turn: simd_quatf = simd_quatf(angle: 0, axis: [0, 1, 0])) throws -> HairSkin {
    let corners: [SIMD3<Float>] = [[-0.1, 0, -0.1], [-0.1, 0, 0.1], [0.1, 0, 0.1], [0.1, 0, -0.1]]
    return try HairSkin(positions: corners.map { turn.act($0) }, uv: [], indices: [0, 1, 2, 0, 2, 3])
  }
  /// 10 by 10 curves, 10 cm up in a spiral that is wider and turned further the further it is to +x.
  private func curves() throws -> GroomCurves {
    try GroomCurves((0..<100).map { i in
      let root = SIMD3<Float>(-0.09 + 0.02 * Float(i % 10), 0, -0.09 + 0.02 * Float(i / 10)), wide = 0.004 + 0.001 * Float(i % 10)
      return (0..<Self.each).map { k in
        let t = Float(k) / Float(Self.each - 1), a = 5 * t + Float(i % 10)
        return root + [wide * t * cos(a), 0.1 * t, wide * t * sin(a)]
      }
    })
  }
  private func graph(_ change: (inout GroomGraph) throws -> Void = { _ in }) throws -> GroomGraph {
    var graph = GroomGraph(nodes: [], wires: [])
    for kind in [GroomNodeKind.guideCurves, .hair, .output] { try graph.add(kind) }
    try graph.set("guideCurves", "set", .text("Spirals"))
    try graph.set("guideCurves", "points", .number(48))
    for (name, value) in [("count", 2000.0), ("points", 32), ("share", 1)] { try graph.set("hair", name, .number(value)) }
    try graph.connect(.init("guideCurves", "guides"), .init("hair", "guides"))
    try graph.connect(.init("hair", "hairs"), .init("output", "hairs"))
    try change(&graph)
    return graph
  }
  private func grow(_ graph: GroomGraph, form: HairSkin? = nil, curves other: GroomCurves? = nil) throws -> [[SIMD3<Float>]] {
    let groomed = try XCTUnwrap(Self.cook.get().cook(GroomOrder(graph, skin: skin(), form: form, curves: ["Spirals": other ?? curves()])))
    return (0..<groomed.hairs).map { groomed.strands.hair($0).map { [$0.x, $0.y, $0.z] } }
  }
  /// The same 100 roots in ten locks, each a pair of rows: every curve of a lock ends in one place, 10 cm up and a little further to +x or −x by turns.
  private func locks() throws -> GroomCurves {
    func lock(_ i: Int) -> Int { i / 10 / 2 * 2 + i % 10 / 5 }
    let tips = (0..<10).map { i -> SIMD3<Float> in
      let side: Float = i % 2 == 0 ? -0.05 : 0.05, row = i / 2, turn: Float = row % 2 == 0 ? 0.02 : -0.02
      return SIMD3(side + turn, 0.1, -0.08 + 0.04 * Float(row))
    }
    return try GroomCurves((0..<100).map { i in
      let root = SIMD3<Float>(-0.09 + 0.02 * Float(i % 10), 0, -0.09 + 0.02 * Float(i / 10))
      return (0..<Self.each).map { k in simd_mix(root, tips[lock(i)], SIMD3(repeating: Float(k) / Float(Self.each - 1))) }
    }, locks: (0..<100).map { 7 * lock($0) })
  }
  private func clumped(_ settings: [(String, Double)], guides: Bool, _ graph: inout GroomGraph) throws {
    try graph.add(.clump)
    try graph.disconnect(.init("hair", "hairs"), .init("output", "hairs"))
    try graph.connect(.init("hair", "hairs"), .init("clump", "hairs"))
    try graph.connect(.init("clump", "hairs"), .init("output", "hairs"))
    for (name, value) in settings { try graph.set("clump", name, .number(value)) }
    try graph.set("clump", "guides", .flag(guides))
  }
  /// How far the points of a hair are from the curve closest to its root, both seen from their roots.
  private func off(_ hair: [SIMD3<Float>], _ all: [SIMD3<Float>]) -> Float {
    let n = Self.each, i = (0..<all.count / n).min { simd_distance(all[$0 * n], hair[0]) < simd_distance(all[$1 * n], hair[0]) }!
    return hair.map { p in
      (0..<n - 1).map { k -> Float in
        let a = all[i * n + k] - all[i * n], d = all[i * n + k + 1] - all[i * n + k], q = p - hair[0]
        return simd_distance(q, a + min(max(simd_dot(q - a, d) / simd_length_squared(d), 0), 1) * d)
      }.min()!
    }.max()!
  }

  func testCurvesKeepTheirPlacesAndSurviveJSON() throws {
    let curves = try curves(), again = try JSONDecoder().decode(GroomCurves.self, from: JSONEncoder().encode(curves))
    XCTAssertEqual(again, curves)
    XCTAssertNil(again.locks)
    XCTAssertFalse(String(decoding: try JSONEncoder().encode(curves), as: UTF8.self).contains("locks"))
    let sorted = try locks()
    XCTAssertEqual(try JSONDecoder().decode(GroomCurves.self, from: JSONEncoder().encode(sorted)), sorted)
    XCTAssertEqual(Set(sorted.locks ?? []).count, 10)
    XCTAssertEqual(curves.places.count, 100 * Self.each)
    XCTAssertLessThan(simd_distance(curves.places[Self.each - 1], [-0.09 + 0.004 * cos(5), 0.1, -0.09 + 0.004 * sin(5)]), 5e-6)
  }

  func testCurvesThatCannotBeAreRefused() throws {
    let line: [SIMD3<Float>] = [.zero, [0, 0.1, 0]]
    XCTAssertThrowsError(try GroomCurves([line, line]))
    XCTAssertThrowsError(try GroomCurves([line, line, line + line]))
    XCTAssertThrowsError(try GroomCurves([line, line, [.zero, [0, .nan, 0]]]))
    XCTAssertThrowsError(try GroomCurves([line, line, line], locks: [0, 1]))
    XCTAssertThrowsError(try GroomCurves(count: 3, points: 2, low: .zero, step: 1, bytes: Data(count: 35)))
    XCTAssertThrowsError(try GroomCurves(count: 3, points: 2, low: .zero, step: 0, bytes: Data(count: 36)))
  }

  func testEveryHairFollowsTheCurveBesideIt() throws {
    let all = try curves().places, hairs = try grow(graph())
    XCTAssertEqual(hairs.count, 2000)
    for hair in hairs { XCTAssertLessThan(off(hair, all), 0.0006) }
    // To the tip, not only the way there.
    XCTAssertEqual(hairs.map { $0.last!.y }.min()!, 0.1, accuracy: 0.003)
  }

  func testCurvesTurnWithTheSkin() throws {
    let turn = simd_quatf(angle: 0.7, axis: simd_normalize([1, 2, 0.5])), still = try grow(graph()), turned = try grow(graph(), form: skin(turn))
    for (a, b) in zip(still, turned) { for (p, q) in zip(a, b) { XCTAssertLessThan(simd_distance(turn.act(p), q), 2e-5) } }
  }

  func testCurvesCarriedToAnotherFormGoWhereTheSkinHasGone() throws {
    let turn = simd_quatf(angle: 0.7, axis: simd_normalize([1, 2, 0.5])), curves = try locks(), turned = try skin(turn)
    let carried = try curves.carried(from: skin(), to: turned)
    XCTAssertEqual(carried.locks, curves.locks)
    for (p, q) in zip(curves.places, carried.places) { XCTAssertLessThan(simd_distance(turn.act(p), q), 1e-5) }
    // Hair planted there follows them. Its roots are others than on the first form, so it is not compared hair by hair.
    let groomed = try XCTUnwrap(Self.cook.get().cook(GroomOrder(graph(), skin: turned, curves: ["Spirals": carried]))), all = carried.places
    XCTAssertEqual(groomed.hairs, 2000)
    for i in 0..<groomed.hairs { XCTAssertLessThan(off(groomed.strands.hair(i).map { [$0.x, $0.y, $0.z] }, all), 0.0006) }
    let other = try HairSkin(positions: [[0, 0, 0], [0, 0, 1], [1, 0, 0]], uv: [], indices: [0, 1, 2])
    XCTAssertThrowsError(try curves.carried(from: skin(), to: other))
  }

  func testAClumpGathersTheHairsOfEachCurve() throws {
    let hairs = try grow(graph { try clumped([("tight", 1.0), ("start", 0), ("repeats", 1), ("strays", 0)], guides: true, &$0) })
    let tips = Set(hairs.map { SIMD3<Int>(SIMD3<Float>(($0.last! / 0.003).rounded(.down))) })
    // 20 hairs to a curve, and a tip may be at the edge of a cell.
    XCTAssertLessThan(tips.count, 400)
    XCTAssertGreaterThan(tips.count, 90)
  }

  func testGatherBringsHairsOntoTheirCurve() throws {
    let curves = try curves(), all = curves.places, n = Self.each, loose = try grow(graph())
    let hairs = try grow(graph { for (name, value) in [("gather", 1.0), ("within", 3)] { try $0.set("hair", name, .number(value)) } })
    for (hair, free) in zip(hairs, loose) {
      let i = (0..<100).min { simd_distance(all[$0 * n], hair[0]) < simd_distance(all[$1 * n], hair[0]) }!
      XCTAssertEqual(hair[0], free[0], "the root stays")
      // One whose way to the tip is longer than it is itself ends before it, by a part of what its root is beside that of the curve.
      XCTAssertLessThan(simd_distance(hair.last!, all[i * n + n - 1]), 0.4 * simd_distance(hair[0], all[i * n]) + 0.0005)
    }
    // Free hairs are as far from the curve at the tip as at the root: up to 14 mm on this grid of 2 cm.
    XCTAssertGreaterThan(loose.map { hair in (0..<100).map { simd_distance(hair.last!, all[$0 * n + n - 1]) }.min()! }.max()!, 0.008)
  }

  func testAHairFollowsTheGuidesOfOneLock() throws {
    let curves = try locks(), all = curves.places, n = Self.each, tips = (0..<100).map { all[$0 * n + n - 1] }
    let hairs = try grow(graph { for (name, value) in [("share", 3.0), ("gather", 1), ("within", 5)] { try $0.set("hair", name, .number(value)) } }, curves: curves)
    var counts = [Int: Int]()
    for hair in hairs {
      // Its nearest root says which lock it is in, and it ends where all of that lock does, or a little before: the tips of two locks are 4 cm apart.
      let i = (0..<100).min { simd_distance(all[$0 * n], hair[0]) < simd_distance(all[$1 * n], hair[0]) }!
      XCTAssertLessThan(simd_distance(hair.last!, tips[i]), 0.01)
      counts[curves.locks![i], default: 0] += 1
    }
    XCTAssertEqual(counts.count, 10)
    // Without the locks those between two of them end between their tips.
    let mixed = try grow(graph { for (name, value) in [("share", 3.0), ("gather", 1), ("within", 5)] { try $0.set("hair", name, .number(value)) } },
                         curves: GroomCurves((0..<100).map { Array(all[$0 * n..<($0 + 1) * n]) }))
    XCTAssertGreaterThan(mixed.filter { hair in tips.allSatisfy { simd_distance($0, hair.last!) > 0.01 } }.count, 100)
  }

  func testAClumpGathersALockAndSplitsItWithoutMixing() throws {
    let curves = try locks(), all = curves.places, n = Self.each, loose = try grow(graph { try $0.set("hair", "share", .number(3)) }, curves: curves)
    let lock = loose.map { hair in curves.locks![(0..<100).min { simd_distance(all[$0 * n], hair[0]) < simd_distance(all[$1 * n], hair[0]) }!] }
    func ends(_ settings: [(String, Double)], guides: Bool) throws -> [[SIMD3<Float>]] {
      let hairs = try grow(graph {
        try $0.set("hair", "share", .number(3))
        try clumped(settings + [("tight", 1), ("start", 0), ("strays", 0)], guides: guides, &$0)
      }, curves: curves)
      XCTAssertEqual(hairs.map(\.first), loose.map(\.first))
      return Set(lock).sorted().map { one in zip(hairs, lock).filter { $1 == one }.map { $0.0.last! } }
    }
    // Every lock to one tip, near its guides' own. Hairs from its edge have the longest way there and end up to 8 mm before it.
    for (i, tips) in try ends([("repeats", 1)], guides: true).enumerated() {
      let own = all[curves.locks!.firstIndex(of: 7 * i)! * n + n - 1]
      for p in tips { XCTAssertLessThan(simd_distance(p, tips[0]), 0.01); XCTAssertLessThan(simd_distance(p, own), 0.025) }
    }
    // A clump as wide as the skin is still only one lock, and small ones share a lock between them.
    for tips in try ends([("size", 20), ("repeats", 1)], guides: false) { for p in tips { XCTAssertLessThan(simd_distance(p, tips[0]), 0.01) } }
    for tips in try ends([("size", 2), ("repeats", 1)], guides: false) {
      let places = Set(tips.map { SIMD3<Int>(SIMD3<Float>(($0 / 0.004).rounded(.down))) })
      XCTAssertGreaterThan(places.count, 5)
      XCTAssertLessThan(places.count, 60)
    }
  }

  func testTheGPUDoesWithLocksWhatTheSwiftDoes() throws {
    let graph = try graph {
      try $0.set("hair", "share", .number(2))
      try $0.set("hair", "gather", .number(0.7))
      try $0.set("hair", "within", .number(6))
      try clumped([("repeats", 3), ("size", 3), ("tight", 0.8), ("start", 0.3), ("strays", 0.1)], guides: true, &$0)
    }
    let order = GroomOrder(graph, skin: try skin(), curves: ["Spirals": try locks()]), cook = try Self.cook.get()
    let job = try XCTUnwrap(cook.plan(order)).job, swift = GroomKernel.run(job), hair = try XCTUnwrap(cook.cook(order))
    XCTAssertEqual(job.steps.map(\.kind), [.fill, .clump, .clump, .clump, .finish])
    var worst: Float = 0
    for i in 0..<hair.hairs {
      for (k, p) in hair.strands.hair(i).enumerated() {
        let q = swift[i * job.points + k]
        worst = max(worst, simd_distance(SIMD3(p.x, p.y, p.z), SIMD3(q.x, q.y, q.z)))
      }
    }
    XCTAssertLessThan(worst, 0.00001)
  }

  func testASetThatIsNotThereIsNamed() throws {
    XCTAssertThrowsError(try Self.cook.get().cook(GroomOrder(graph(), skin: skin()))) {
      XCTAssertTrue($0.localizedDescription.contains("Spirals"), $0.localizedDescription)
    }
  }

  func testHairKeepsToItsSideOfAParting() throws {
    let hairs = try grow(graph {
      try $0.add(.curves)
      try $0.set("curves", "points", .numbers([0.013, 0, -0.1, 0.013, 0, 0.1]))
      try $0.connect(.init("curves", "curves"), .init("guideCurves", "line"))
    }), all = try curves().places, n = Self.each
    // The curves right of the line start at x = 3 cm: hairs between it and the line follow those, though others are closer.
    for hair in hairs where hair[0].x > 0.0135 && hair[0].x < 0.018 {
      let right = (0..<100).filter { all[$0 * n].x > 0.013 }.flatMap { Array(all[$0 * n..<($0 + 1) * n]) }
      XCTAssertLessThan(off(hair, right), 0.0006)
    }
  }
}
