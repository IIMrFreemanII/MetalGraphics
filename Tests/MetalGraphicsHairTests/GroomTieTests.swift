import MetalGraphicsNodes
import XCTest
import simd
@testable import MetalGraphicsHair

/// Hair of a ball the size of a head, tied together at its back.
final class GroomTieTests: XCTestCase {
  private static let radius: Float = 0.1
  private static func ball(rows: Int = 48, columns: Int = 96) throws -> HairSkin {
    var points = [SIMD3<Float>](), indices = [UInt32]()
    for r in 0...rows { for c in 0...columns {
      let a = Float(r) / Float(rows) * .pi, b = Float(c) / Float(columns) * 2 * .pi
      points.append(radius * SIMD3(sin(a) * sin(b), cos(a), sin(a) * cos(b)))
    } }
    for r in 0..<rows { for c in 0..<columns {
      let i = UInt32(r * (columns + 1) + c), j = i + UInt32(columns + 1)
      if r > 0 { indices += [i, j + 1, i + 1] }
      if r < rows - 1 { indices += [i, j, j + 1] }
    } }
    return try HairSkin(positions: points, indices: indices)
  }
  private static func body() -> HairBody {
    let n = 61, cell: Float = 0.005, origin = SIMD3<Float>(repeating: -0.15)
    var all = [Float]()
    for z in 0..<n { for y in 0..<n { for x in 0..<n { all.append(simd_length(origin + cell * SIMD3(Float(x), Float(y), Float(z))) - radius) } } }
    return HairBody(origin: origin, cell: cell, count: [n, n, n], distances: all)
  }
  /// Where the hair is held: high at the back, or in the nape.
  private static let crown = SIMD3<Float>(0, 0.1 * sin(0.6), -0.1 * cos(0.6)), nape = SIMD3<Float>(0, 0.1 * sin(-0.25), -0.1 * cos(-0.25))

  /// Hair above a level line, all of it in a Tie or a Braid, without what makes hairs uneven.
  static func graph(_ kind: GroomNodeKind, hairs: Double = 3000, guides: Double = 400, moves: Bool = false, _ change: (inout GroomGraph) throws -> Void = { _ in }) throws -> GroomGraph {
    var graph = GroomGraph.standard
    try graph.set("hair", "count", .number(hairs))
    try graph.set("hair", "points", .number(64))
    try graph.set("guides", "count", .number(guides))
    try graph.set("guides", "points", .number(48))
    for one in ["clump", "wave", "frizz"] { try graph.turn(one, on: false) }
    let ring = try graph.add(.curves), line = try graph.add(.curves), tie = try graph.add(kind)
    try graph.set(ring, "points", .numbers((0..<16).flatMap { i -> [Double] in let a = Double(i) / 8 * .pi; return [0.1 * sin(a), 0.02, 0.1 * cos(a)] }))
    try graph.set(ring, "closed", .flag(true))
    try graph.connect(.init(ring, "curves"), .init("scalp", "line"))
    let from = kind == .tie ? crown : nape, way: SIMD3<Float> = kind == .tie ? simd_normalize([0, 0.3, -1]) : [0, -1, 0]
    let points = [from, from + 0.01 * way, from + 0.03 * way].flatMap { [Double($0.x), Double($0.y), Double($0.z)] }
    try graph.set(line, "points", .numbers(points))
    try graph.set(line, "onSkin", .flag(false))
    let last = try XCTUnwrap(graph.source(of: "hair", "guides"))
    try graph.disconnect(last, .init("hair", "guides"))
    try graph.connect(last, .init(tie, "guides"))
    try graph.connect(.init(line, "curves"), .init(tie, "line"))
    if moves {
      try graph.add(.simulate)
      try graph.connect(.init(tie, "guides"), .init("simulate", "guides"))
      try graph.connect(.init("simulate", "guides"), .init("hair", "guides"))
    } else { try graph.connect(.init(tie, "guides"), .init("hair", "guides")) }
    try change(&graph)
    return graph
  }
  private static let cook = Result { try GroomCook.new() }
  private static func cook(_ graph: GroomGraph) throws -> Groomed { try XCTUnwrap(cook.get().cook(GroomOrder(graph, skin: ball(), body: body()))) }
  private static func at(_ p: SIMD4<Float>) -> SIMD3<Float> { [p.x, p.y, p.z] }

  /// How far a place is from a line, and how far along it that is.
  private func along(_ p: SIMD3<Float>, _ line: [SIMD3<Float>]) -> (off: Float, x: Float) {
    var best = (off: Float.infinity, x: Float(0)), passed: Float = 0
    for (a, b) in zip(line, line.dropFirst()) {
      let d = b - a, l = simd_length(d), t = min(max(simd_dot(p - a, d) / (l * l), 0), 1), far = simd_distance(p, a + t * d)
      if far < best.off { best = (far, passed + t * l) }
      passed += l
    }
    return best
  }
  private func length(_ hair: [SIMD4<Float>]) -> Float { zip(hair, hair.dropFirst()).reduce(0) { $0 + simd_distance(Self.at($1.0), Self.at($1.1)) } }

  func testAllHairGoesThroughTheBand() throws {
    let hair = try Self.cook(Self.graph(.tie)), band = try XCTUnwrap(hair.bands.first)
    XCTAssertEqual(hair.bands.count, 1)
    XCTAssertEqual(band.hair.strands.count, 3)
    // The middle of the loops, and the way through them.
    let all = (0..<3).map { band.hair.strands.hair($0).map(Self.at) }, middles = all.map { $0.dropLast(3).reduce(.zero, +) / Float($0.count - 3) }
    let middle = middles[1], way = simd_normalize(middles[2] - middles[0])
    XCTAssertLessThan(simd_distance(middle, Self.crown), 0.02)
    XCTAssertGreaterThan(simd_dot(way, simd_normalize([0, 0.3, -1])), 0.95)
    for h in 0..<hair.hairs {
      let p = hair.strands.hair(h).map(Self.at)
      // Where it goes through the plane of the band.
      let k = try XCTUnwrap(p.indices.dropLast().first { simd_dot(p[$0] - middle, way) <= 0 && simd_dot(p[$0 + 1] - middle, way) > 0 && simd_distance(p[$0], middle) < 0.04 }, "hair \(h) goes past the band")
      let a = simd_dot(p[k] - middle, way), b = simd_dot(p[k + 1] - middle, way), there = p[k] + a / (a - b) * (p[k + 1] - p[k])
      XCTAssertLessThan(simd_distance(there, middle), 0.015)
    }
  }

  func testATailFallsAndTiedHairStaysOutOfTheHead() throws {
    let own = try Self.cook(Self.graph(.tie)), long = try Self.cook(Self.graph(.tie) { try $0.set("tie", "tail", .number(40)) })
    for hair in [own, long] {
      var deepest: Float = 1
      for h in 0..<hair.hairs { for p in hair.strands.hair(h).dropFirst() { deepest = min(deepest, simd_length(Self.at(p)) - Self.radius) } }
      XCTAssertGreaterThan(deepest, -0.0001)
    }
    // What hangs from the band is as long as was asked for, and by itself each hair keeps its length.
    let end = (0..<long.hairs).map { Self.at(long.strands.hair($0).last!) }, mean = end.reduce(.zero, +) / Float(end.count)
    // On the outside of the bend a little longer.
    let tails = (0..<long.hairs).map { length(long.strands.hair($0)) - long.follow.seats[$0].weights.w }
    XCTAssertGreaterThan(tails.min()!, 0.35)
    XCTAssertLessThan(tails.max()!, 0.46)
    // It goes up and over before it falls.
    XCTAssertEqual(mean.y, Self.crown.y - 0.3, accuracy: 0.03)
    XCTAssertEqual(mean.x, 0, accuracy: 0.005)
    XCTAssertLessThan(end.map { simd_distance($0, mean) }.max()!, 0.03)
    XCTAssertEqual(own.lengths.y, try Self.cook(Self.graph(.tie) { try $0.turn("tie", on: false) }).lengths.y, accuracy: 0.03)
  }

  func testABraidIsThreeStrandsThatTakeTurns() throws {
    let hair = try Self.cook(Self.graph(.braid))
    // All of it goes along with the one thick guide.
    XCTAssertTrue(hair.follow.seats.allSatisfy { $0.guides.w == 1 })
    // Cut level, on the way down: how the hair lies from side to side, and how often a side changes who is on it.
    var last = [Int](), changes = 0, widths = [Float]()
    for step in 0..<56 {
      let y = Self.nape.y - 0.04 - 0.24 * Float(step) / 55
      var there = [(hair: Int, place: SIMD3<Float>)]()
      for h in 0..<hair.hairs {
        let p = hair.strands.hair(h).map(Self.at)
        if let k = p.indices.dropLast().last(where: { p[$0].y > y && p[$0 + 1].y <= y }) { there.append((h, simd_mix(p[k], p[k + 1], SIMD3(repeating: (p[k].y - y) / (p[k].y - p[k + 1].y))))) }
      }
      XCTAssertGreaterThan(there.count, hair.hairs * 99 / 100)
      there.sort { $0.place.x < $1.place.x }
      widths.append(there[there.count * 99 / 100].place.x - there[there.count / 100].place.x)
      let side = there.prefix(there.count / 6).map(\.hair).sorted()
      if last.isEmpty { last = side } else if Set(side).intersection(last).count < side.count / 4 { (last, changes) = (side, changes + 1) }
    }
    // Wide at the top, narrower below.
    XCTAssertEqual(widths[4], 0.055, accuracy: 0.012)
    XCTAssertEqual(widths[50], 0.034, accuracy: 0.01)
    XCTAssertGreaterThanOrEqual(changes, 5)
    XCTAssertEqual(try XCTUnwrap(hair.bands.first).hair.strands.count, 3)
  }

  func testHairOutsideOfTheMaskHangsLoose() throws {
    let plain = try Self.cook(Self.graph(.tie) { try $0.turn("tie", on: false) })
    let hair = try Self.cook(Self.graph(.tie) {
      let ring = try $0.add(.curves), some = try $0.add(.scalp)
      // Hair around a place at the front stays as it was.
      try $0.set(ring, "points", .numbers((0..<12).flatMap { i -> [Double] in let a = Double(i) / 6 * .pi, p = simd_normalize(SIMD3(0.25 * sin(a), 0.5 + 0.25 * cos(a), 0.9)); return [0.1 * p.x, 0.1 * p.y, 0.1 * p.z] }))
      try $0.set(ring, "closed", .flag(true))
      try $0.connect(.init(ring, "curves"), .init(some, "line"))
      try $0.set(some, "other", .flag(true))
      try $0.connect(.init(some, "skin"), .init("tie", "mask"))
    })
    var loose = 0
    for h in 0..<hair.hairs where hair.follow.seats[h].normal.w == 0 {
      loose += 1
      if h % 5 == 0 { for (p, q) in zip(hair.strands.hair(h), plain.strands.hair(h)) { XCTAssertLessThan(simd_distance(Self.at(p), Self.at(q)), 0.03) } }
    }
    XCTAssertGreaterThan(loose, 60)
    XCTAssertLessThan(loose, 500)
  }

  func testTwoLooseWispsHaveNothingToDoWithEachOther() throws {
    let hair = try Self.cook(Self.graph(.tie, hairs: 6000, guides: 800) {
      var mask: WiredPort?
      for side in [-1.0, 1] {
        let ring = try $0.add(.curves), some = try $0.add(.scalp)
        try $0.set(ring, "points", .numbers((0..<12).flatMap { i -> [Double] in let a = Double(i) / 6 * .pi, p = simd_normalize(SIMD3(side, 0.5 + 0.2 * cos(a), 0.2 * sin(a))); return [0.1 * p.x, 0.1 * p.y, 0.1 * p.z] }))
        try $0.set(ring, "closed", .flag(true))
        try $0.connect(.init(ring, "curves"), .init(some, "line"))
        try $0.set(some, "other", .flag(true))
        if let mask { try $0.connect(mask, .init(some, "mask")) }
        mask = .init(some, "skin")
      }
      try $0.connect(XCTUnwrap(mask), .init("tie", "mask"))
      // A clump as big as the head: each wisp is one, but not both together.
      try $0.turn("clump", on: true)
      try $0.set("clump", "size", .number(5))
      try $0.set("clump", "tight", .number(1))
    })
    var sides = [0, 0]
    for h in 0..<hair.hairs where hair.follow.seats[h].normal.w == 0 {
      let points = hair.strands.hair(h).map(Self.at), side: Float = points[0].x < 0 ? -1 : 1
      sides[side < 0 ? 0 : 1] += 1
      for p in points { XCTAssertGreaterThan(side * p.x, 0.03, "hair \(h) goes over to the other side") }
    }
    XCTAssertGreaterThan(sides.min()!, 20)
  }

  func testNothingSticksOutFromUnderTheBand() throws {
    let hair = try Self.cook(Self.graph(.tie, hairs: 4000) {
      try $0.turn("frizz", on: true)
      try $0.set("tie", "tail", .number(20))
      try $0.set("frizz", "height", .number(1))
      try $0.set("frizz", "length", .number(3))
      try $0.set("frizz", "start", .number(0))
      try $0.add(.strays)
      try $0.set("strays", "share", .number(1))
      let last = try XCTUnwrap($0.source(of: "frizz", "hairs"))
      try $0.disconnect(last, .init("frizz", "hairs"))
      try $0.connect(last, .init("strays", "hairs"))
      try $0.connect(.init("strays", "hairs"), .init("frizz", "hairs"))
    })
    let band = try XCTUnwrap(hair.bands.first).hair.strands.hair(1).dropLast(3), loop = band.map(Self.at), middle = loop.reduce(.zero, +) / Float(loop.count)
    let outside = loop.map { simd_distance($0, middle) }.max()! + band.first!.w, way = simd_normalize(SIMD3<Float>(0, 0.3, -1))
    var out: Float = 0, wide: Float = 0
    for h in 0..<hair.hairs {
      let off = hair.strands.hair(h).map { Self.at($0) - middle }
      out = max(out, off.map(simd_length).min()!)
      wide = max(wide, off.filter { abs(simd_dot($0, way) - 0.02) < 0.003 && simd_length($0) < 0.04 }.map { simd_length($0 - simd_dot($0, way) * way) }.max() ?? 0)
    }
    XCTAssertLessThan(out, outside)
    XCTAssertGreaterThan(wide, outside + 0.004, "further on they do")
  }

  func testATailCanBeFlat() throws {
    for flat in [0, 0.5] {
      let hair = try Self.cook(Self.graph(.tie) {
        try $0.set("tie", "tail", .number(30))
        try $0.set("tie", "full", .number(10))
        try $0.set("tie", "flat", .number(flat))
      })
      // Cut level where it is widest.
      let y = Self.crown.y - 0.05, there = (0..<hair.hairs).compactMap { h -> SIMD3<Float>? in
        let p = hair.strands.hair(h).map(Self.at)
        return p.indices.dropLast().last { p[$0].y > y && p[$0 + 1].y <= y }.map { simd_mix(p[$0], p[$0 + 1], SIMD3(repeating: (p[$0].y - y) / (p[$0].y - p[$0 + 1].y))) }
      }
      func across(_ e: Int) -> Float { let all = there.map { $0[e] }.sorted(); return all[all.count * 98 / 100] - all[all.count * 2 / 100] }
      XCTAssertEqual(across(0), 0.093, accuracy: 0.008)
      XCTAssertEqual(across(2) / across(0), 1 - Float(flat), accuracy: 0.08)
    }
  }

  func testHairOfOneLengthEndsUnevenly() throws {
    let hair = try Self.cook(Self.graph(.tie) {
      try $0.set("tie", "tail", .number(40))
      try $0.set("tie", "uneven", .number(1))
      // Thin, or hair on the outside goes a longer way round where the tail turns down.
      try $0.set("tie", "full", .number(2.4))
    })
    // How long each is, from its root to its end: the head takes its part, and the tail has the rest.
    let whole = (0..<hair.hairs).map { length(hair.strands.hair($0)) }.sorted(), tails = (0..<hair.hairs).map { length(hair.strands.hair($0)) - hair.follow.seats[$0].weights.w }.sorted()
    let n = hair.hairs
    XCTAssertGreaterThan(tails[n * 95 / 100] - tails[n * 5 / 100], 0.08)
    XCTAssertLessThan(whole[n * 95 / 100] - whole[n * 5 / 100], 0.05)
  }

  func testCombedStrandsRunOverTheHead() throws {
    func hair(_ head: Double) throws -> Groomed {
      try Self.cook(Self.graph(.tie) {
        try $0.set("tie", "tail", .number(30))
        try $0.turn("clump", on: true)
        for (key, value) in ["size": 1, "tight": 0, "repeats": 1, "strays": 0, "head": head] { try $0.set("clump", key, .number(value)) }
      })
    }
    let loose = try hair(0), combed = try hair(0.7), last = loose.strands.points - 1
    // How far each is from the nearest other one, halfway over the head and on the tail.
    func apart(_ hair: Groomed, _ part: Float) -> Float {
      let places = (0..<hair.hairs).map { h -> SIMD3<Float> in Self.at(hair.strands.hair(h)[Int((part * hair.follow.seats[h].weights.w / hair.follow.seats[h].place.w * Float(last)).rounded())]) }
      let near = places.indices.map { i in places.indices.reduce(Float.infinity) { $1 == i ? $0 : min($0, simd_distance_squared(places[i], places[$1])) }.squareRoot() }
      return near.sorted()[near.count / 2]
    }
    XCTAssertLessThan(apart(combed, 0.5), 0.8 * apart(loose, 0.5))
    for h in 0..<loose.hairs {
      let a = loose.strands.hair(h).map(Self.at), b = combed.strands.hair(h).map(Self.at)
      XCTAssertEqual(a[0], b[0])
      XCTAssertLessThan(simd_distance(a[last], b[last]), 0.004, "the tail stays as it was")
    }
    // Behind where it is tied each hair of a braid stays on its way, if a little further along it.
    let braids = try [0, 0.8].map { head in
      try Self.cook(Self.graph(.braid) {
        try $0.turn("clump", on: true)
        for (key, value) in ["size": 1, "tight": 0, "repeats": 1, "strays": 0, "head": head] { try $0.set("clump", key, .number(value)) }
      })
    }
    var moved = [Float]()
    for h in stride(from: 0, to: braids[0].hairs, by: 5) {
      let seat = braids[0].follow.seats[h], from = Int((seat.normal.w / seat.place.w * Float(last)).rounded(.up)) + 1, line = braids[0].strands.hair(h).map(Self.at)
      XCTAssertLessThan(seat.normal.w, seat.weights.w)
      moved.append(braids[1].strands.hair(h)[from...Int((seat.weights.w - 0.02) / seat.place.w * Float(last))].map { along(Self.at($0), line).off }.max()!)
    }
    XCTAssertLessThan(moved.sorted()[moved.count * 98 / 100], 0.002)
  }

  func testHairFillsTheShapeItIsGiven() throws {
    // Low over the middle of the head and high at its sides, by short curves that stand on it.
    func height(_ d: SIMD3<Float>) -> Float { 0.004 + 0.010 * abs(d.x) }
    let ways = (0..<1200).map { i -> SIMD3<Float> in
      let y = 1 - (Float(i) + 0.5) / 600, r = (1 - y * y).squareRoot(), a = Float(i) * 2.399963
      return [r * sin(a), y, r * cos(a)]
    }
    let shape = try GroomCurves(ways.map { [Self.radius * $0, (Self.radius + height($0)) * $0] })
    let graph = try Self.graph(.tie, hairs: 6000, guides: 1500) {
      let node = try $0.add(.guideCurves)
      try $0.set(node, "set", .text("Shape"))
      try $0.connect(.init(node, "guides"), .init("tie", "shape"))
      try $0.set("tie", "lift", .number(0))
    }
    let hair = try XCTUnwrap(Self.cook.get().cook(GroomOrder(graph, skin: Self.ball(), body: Self.body(), curves: ["Shape": shape])))
    // The outermost hair in each patch of the head, away from the hairline, where hair only begins, and from the band.
    var top = [Float](repeating: 0, count: ways.count), highest: Float = -1
    for h in 0..<hair.hairs {
      for p in hair.strands.hair(h).map(Self.at) where simd_distance(p, Self.crown) > 0.06 && simd_length(p) < 0.12 {
        let d = simd_normalize(p), i = ways.indices.max { simd_dot(ways[$0], d) < simd_dot(ways[$1], d) }!, out = simd_length(p) - Self.radius - height(d)
        if p.y > 0.05 { top[i] = max(top[i], simd_length(p) - Self.radius) }
        highest = max(highest, out)
      }
    }
    XCTAssertLessThan(highest, 0.003)
    let off = ways.indices.filter { top[$0] > 0 && ways[$0].y > 0.6 && ways[$0].z < 0.4 }.map { abs(top[$0] - height(ways[$0])) }.sorted()
    XCTAssertGreaterThan(off.count, 60)
    XCTAssertLessThan(off[off.count / 2], 0.0012)
    XCTAssertLessThan(off[off.count * 9 / 10], 0.003)
  }

  func testATieWithoutACurveSaysSo() throws {
    let graph = try Self.graph(.tie) { try $0.disconnect(.init("curves2", "curves"), .init("tie", "line")) }
    XCTAssertThrowsError(try Self.cook.get().cook(GroomOrder(graph, skin: Self.ball(), body: Self.body()))) { XCTAssertTrue("\($0)".contains("needs a curve"), $0.localizedDescription) }
  }

  // MARK: moving

  /// Turned a third of a turn to the left within half a second, and held there.
  private static func turn(_ tick: Int) -> simd_float4x4 {
    let t = min(max(Float(tick) / 60, 0), 1), angle = 2 * t * t * (3 - 2 * t)
    return simd_float4x4(simd_quatf(angle: angle, axis: [0, 1, 0]))
  }
  private struct Head {
    let skin: HairSkin, hair: Groomed, motion: HairMotion, turn: (Int) -> simd_float4x4
    init(_ graph: GroomGraph, turn: @escaping (Int) -> simd_float4x4 = GroomTieTests.turn) throws {
      let cook = try GroomTieTests.cook.get(), body = GroomTieTests.body()
      skin = try GroomTieTests.ball()
      hair = try XCTUnwrap(cook.cook(GroomOrder(graph, skin: skin, body: body)))
      motion = try XCTUnwrap(HairMotion(hair, by: cook, place: turn(0), obstacles: [HairObstacle(body)], bones: 1))
      self.turn = turn
    }
    func pose(_ tick: Int) -> HairPose { HairPose(skin: hair.led.map { skin.positions[Int($0)] }, place: turn(tick), obstacles: [turn(tick)]) }
    /// At a moment, seen from the head.
    func at(_ tick: Int, of band: Groomed.Band? = nil) throws -> HairStrands {
      if tick > 0 { try motion.go(to: tick, step: 5) { pose($0) } }
      let points = hair.watched.map { skin.positions[Int($0)] }
      return try motion.strands(pose(tick), skin: points, of: band)
    }
  }

  func testTiedHairAtRestIsItsStyle() throws {
    for kind in [GroomNodeKind.tie, .braid] {
      let head = try Head(Self.graph(kind, hairs: 1500, guides: 200, moves: true), turn: { _ in matrix_identity_float4x4 })
      let now = try head.at(480), band = try XCTUnwrap(head.hair.bands.first), loops = try head.at(480, of: band)
      XCTAssertEqual(head.motion.guides.count, kind == .tie ? 200 : 1, "a braid is one thick hair")
      var far: Float = 0
      for h in 0..<now.count { for (p, q) in zip(now.hair(h), head.hair.strands.hair(h)) { far = max(far, simd_distance(Self.at(p), Self.at(q))) } }
      XCTAssertLessThan(far, 0.006, "\(kind)")
      for h in 0..<loops.count { for (p, q) in zip(loops.hair(h), band.hair.strands.hair(h)) { XCTAssertLessThan(simd_distance(Self.at(p), Self.at(q)), 0.003, "\(kind)") } }
    }
  }

  func testAThickTailWithASharpBendRestsStill() throws {
    // Held 30 mm wide it turns down within 9 mm, and further down hair is 5 cm off its middle: folded hair would fling itself about.
    let head = try Head(Self.graph(.tie, hairs: 1500, moves: true) {
      for (key, value) in ["width": 3, "bend": 0.9, "tail": 41, "full": 10.5, "uneven": 0.4] { try $0.set("tie", key, .number(value)) }
      for one in ["guides", "hair"] { try $0.set(one, "points", .number(96)) }
    }, turn: { _ in matrix_identity_float4x4 })
    let now = try head.at(24)
    var far: Float = 0, turn: Float = 1
    for h in 0..<now.count {
      let p = now.hair(h).map(Self.at), q = head.hair.strands.hair(h).map(Self.at)
      far = max(far, zip(p, q).map(simd_distance).max()!)
      for k in 1..<q.count - 1 { turn = min(turn, simd_dot(simd_normalize(q[k] - q[k - 1]), simd_normalize(q[k + 1] - q[k]))) }
    }
    XCTAssertLessThan(far, 0.003)
    XCTAssertGreaterThan(turn, -0.5, "no hair turns back")
  }

  func testOnlyWhatHangsFromATieSwings() throws {
    for kind in [GroomNodeKind.tie, .braid] {
      let head = try Head(Self.graph(kind, hairs: 1500, guides: 200, moves: true)), style = head.hair.strands
      var swing: Float = 0, held: Float = 0, step: Float = 0, stretch: Float = 0
      for tick in stride(from: 5, through: 120, by: 5) {
        let now = try head.at(tick)
        for h in 0..<now.count {
          let p = now.hair(h).map(Self.at), q = style.hair(h).map(Self.at), tie = head.hair.follow.seats[h].normal.w
          var x: Float = 0
          for k in 1..<p.count {
            x += simd_distance(q[k], q[k - 1])
            if x < tie { held = max(held, simd_distance(p[k], q[k])) }
            // Nothing tears where it is tied.
            step = max(step, simd_distance(p[k], p[k - 1]) / simd_distance(q[k], q[k - 1]))
          }
          swing = max(swing, simd_distance(p.last!, q.last!))
          stretch = max(stretch, abs(length(now.hair(h)) / length(style.hair(h)) - 1))
        }
      }
      XCTAssertLessThan(held, 0.0005, "\(kind)")
      XCTAssertGreaterThan(swing, 0.08, "\(kind)")
      XCTAssertLessThan(step, 2.2, "\(kind)")
      XCTAssertLessThan(stretch, 0.12, "\(kind)")
    }
  }

  func testABraidMovesAsOneAndItsBandWithIt() throws {
    let head = try Head(Self.graph(.braid, hairs: 1500, guides: 200, moves: true)), band = try XCTUnwrap(head.hair.bands.first), style = head.hair.strands
    // Points around the end of the braid, from the band's middle.
    func middle(_ loops: HairStrands) -> SIMD3<Float> { let all = loops.hair(1).map(Self.at); return all.dropLast(3).reduce(.zero, +) / Float(all.count - 3) }
    let rest = middle(band.hair.strands)
    let near = (0..<style.count).flatMap { h in style.hair(h).indices.filter { simd_distance(Self.at(style.hair(h)[$0]), rest) < 0.015 }.map { (h, $0) } }
    XCTAssertGreaterThan(near.count, 500)
    var moved: Float = 0
    for tick in stride(from: 10, through: 90, by: 20) {
      let now = try head.at(tick), there = middle(try head.at(tick, of: band))
      moved = max(moved, simd_distance(there, rest))
      for (h, k) in near.prefix(400) { XCTAssertEqual(simd_distance(Self.at(now.hair(h)[k]), there), simd_distance(Self.at(style.hair(h)[k]), rest), accuracy: 0.004) }
    }
    XCTAssertGreaterThan(moved, 0.04)
  }

  func testWhatIsFixedStaysWithTheHead() throws {
    let head = try Head(Self.graph(.tie, hairs: 1000, guides: 200, moves: true) { try $0.set("tie", "fixed", .flag(true)) })
    var far: Float = 0
    for tick in stride(from: 10, through: 90, by: 20) {
      let now = try head.at(tick)
      for h in 0..<now.count { far = max(far, simd_distance(Self.at(now.hair(h).last!), Self.at(head.hair.strands.hair(h).last!))) }
    }
    XCTAssertLessThan(far, 0.02)
  }

  func testTheGPUTiesAndMovesHairAsTheSwiftDoes() throws {
    let cook = try Self.cook.get()
    for kind in [GroomNodeKind.tie, .braid] {
      let graph = try Self.graph(kind, hairs: 1500, guides: 200, moves: true) {
        for one in ["clump", "wave", "frizz"] { try $0.turn(one, on: true) }
        try $0.set("clump", "head", .number(0.6))
      }
      let order = GroomOrder(graph, skin: try Self.ball(), body: Self.body()), job = try XCTUnwrap(cook.plan(order)).job, swift = GroomKernel.run(job), head = try Head(graph)
      var worst: Float = 0
      for h in 0..<head.hair.hairs { for (k, p) in head.hair.strands.hair(h).enumerated() { worst = max(worst, simd_distance(Self.at(p), Self.at(swift[h * job.points + k]))) } }
      // Rounding grows with every step along a braid's turns: half as thick as a hair.
      XCTAssertLessThan(worst, 0.00005, "\(kind)")
      // Moved, and carried along by the same state.
      _ = try head.at(40)
      let pose = head.pose(40), now = head.motion.moment(pose), guides = head.motion.guides, state = try XCTUnwrap(head.motion.state), values = state.read(guides.beads.count * 2) { Array($0) }
      let into = HairTurn(matrix_identity_float4x4), out = HairTurn(head.turn(40).inverse), skin = head.hair.watched.map { p in Self.at(head.turn(40) * SIMD4(head.skin.positions[Int(p)], 1)) }
      for one in [head.hair] + head.hair.bands.map(\.hair) {
        let mine = HairKernel.carry(one.strands, one.follow, guides, HairKernel.turns(guides, values, now), now, skin, into, out), gpu = try cook.carry(one, guides, state, now, skin, into, out)
        worst = 0
        for h in 0..<gpu.count { for (k, p) in gpu.hair(h).enumerated() { worst = max(worst, simd_distance(Self.at(p), Self.at(mine[h * gpu.points + k]))) } }
        XCTAssertLessThan(worst, 0.00005, "\(kind)")
      }
      // Without moving by itself: along with the skin only.
      let turned = head.hair.watched.map { p in Self.at(head.turn(40) * SIMD4(head.skin.positions[Int(p)], 1)) }
      for one in [head.hair] + head.hair.bands.map(\.hair) {
        let gone = try cook.follow(one, turned)
        for h in stride(from: 0, to: gone.count, by: 7) { for (p, q) in zip(gone.hair(h), one.strands.hair(h)) { XCTAssertLessThan(simd_distance(Self.at(p), Self.at(head.turn(40) * SIMD4(Self.at(q), 1))), 0.00002) } }
      }
    }
  }
}
