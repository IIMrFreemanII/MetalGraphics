import Metal
import MetalGraphicsNodes
import XCTest
import simd
@testable import MetalGraphicsHair

/// Hair on a ball the size of a head: every number can be worked out by hand.
final class GroomCookTests: XCTestCase {
  private static let radius: Float = 0.1
  private static func ball(_ scale: SIMD3<Float> = .one, rows: Int = 48, columns: Int = 96) throws -> HairSkin {
    var points = [SIMD3<Float>](), uv = [SIMD2<Float>](), indices = [UInt32]()
    for r in 0...rows { for c in 0...columns {
      let a = Float(r) / Float(rows) * .pi, b = Float(c) / Float(columns) * 2 * .pi
      points.append(scale * radius * SIMD3(sin(a) * sin(b), cos(a), sin(a) * cos(b)))
      uv.append([Float(c) / Float(columns), Float(r) / Float(rows)])
    } }
    for r in 0..<rows { for c in 0..<columns {
      let i = UInt32(r * (columns + 1) + c), j = i + UInt32(columns + 1)
      if r > 0 { indices += [i, j + 1, i + 1] }
      if r < rows - 1 { indices += [i, j, j + 1] }
    } }
    return try HairSkin(positions: points, uv: uv, indices: indices)
  }
  private static func body() -> HairBody {
    let n = 61, cell: Float = 0.005, origin = SIMD3<Float>(repeating: -0.15)
    var all = [Float]()
    for z in 0..<n { for y in 0..<n { for x in 0..<n { all.append(simd_length(origin + cell * SIMD3(Float(x), Float(y), Float(z))) - radius) } } }
    return HairBody(origin: origin, cell: cell, count: [n, n, n], distances: all)
  }
  /// Standard hair above a level line, 4,000 of them.
  private static func graph(_ change: (inout GroomGraph) throws -> Void = { _ in }) throws -> GroomGraph {
    var graph = GroomGraph.standard
    try graph.set("hair", "count", .number(4000))
    try graph.set("guides", "count", .number(300))
    try graph.add(.curves)
    let ring = (0..<16).flatMap { i -> [Double] in let a = Double(i) / 8 * .pi; return [0.1 * sin(a), 0.02, 0.1 * cos(a)] }
    try graph.set("curves", "points", .numbers(ring))
    try graph.set("curves", "closed", .flag(true))
    try graph.connect(.init("curves", "curves"), .init("scalp", "line"))
    try change(&graph)
    return graph
  }
  private static let cook = Result { try GroomCook(on: XCTUnwrap(MTLCreateSystemDefaultDevice())) }
  private func cook(_ order: GroomOrder) throws -> Groomed {
    let hair = try Self.cook.get().cook(order)
    return try XCTUnwrap(hair)
  }
  private func at(_ p: SIMD4<Float>) -> SIMD3<Float> { [p.x, p.y, p.z] }
  private func length(_ hair: [SIMD4<Float>]) -> Float { zip(hair, hair.dropFirst()).reduce(0) { $0 + simd_distance(at($1.0), at($1.1)) } }

  func testRootsAreOnTheSkinInsideTheHairlineAndAsManyAsAskedFor() throws {
    let skin = try Self.ball(), hair = try cook(GroomOrder(Self.graph(), skin: skin, body: Self.body()))
    XCTAssertEqual(hair.hairs, 4000)
    XCTAssertEqual(hair.guides, 300)
    for i in 0..<hair.hairs {
      let root = at(hair.strands.hair(i)[0]), on = skin.place(skin.nearest(root))
      XCTAssertLessThan(simd_distance(root, on), 0.00005)
      XCTAssertGreaterThan(root.y, 0.0145)
    }
    // A cap down to y = 1.5 cm or so, a little less for the soft edge.
    XCTAssertEqual(hair.area, 2 * .pi * 0.1 * 0.08, accuracy: 0.006)
  }

  func testRootsAreSpreadEvenly() throws {
    let skin = try Self.ball(), hair = try cook(GroomOrder(Self.graph { try $0.set("scalp", "soft", .number(0)) }, skin: skin))
    let roots = (0..<hair.hairs).map { at(hair.strands.hair($0)[0]) }
    // The cap in eight slices of the same area, each in quarters.
    var counts = [Int](repeating: 0, count: 32)
    let low = roots.map(\.y).min()!
    for p in roots { counts[min(Int((p.y - low) / (0.1 - low) * 8), 7) * 4 + (p.x > 0 ? 1 : 0) + (p.z > 0 ? 2 : 0)] += 1 }
    for n in counts { XCTAssertEqual(Double(n), 125, accuracy: 40) }
    let guides = HairRoots.spread(roots, keep: 200, area: hair.area), places = guides.map { roots[$0] }
    let near = places.indices.map { i in places.indices.filter { $0 != i }.map { simd_distance(places[i], places[$0]) }.min()! }
    XCTAssertGreaterThan(near.min()!, 0.6 * (2 * hair.area / (Float(3).squareRoot() * 200)).squareRoot())
  }

  func testNoHairIsInTheHeadAndAllKeepTheirLength() throws {
    let skin = try Self.ball(), body = Self.body()
    let plain = try cook(GroomOrder(Self.graph { for one in ["clump", "wave", "frizz"] { try $0.turn(one, on: false) } }, skin: skin, body: body))
    let styled = try cook(GroomOrder(Self.graph(), skin: skin, body: body))
    var deepest: Float = 1
    for i in 0..<styled.hairs {
      let a = plain.strands.hair(i), b = styled.strands.hair(i)
      XCTAssertEqual(a[0], b[0])
      XCTAssertEqual(length(b), length(a), accuracy: 0.01 * length(a))
      for p in b.dropFirst() { deepest = min(deepest, simd_length(at(p)) - Self.radius) }
    }
    XCTAssertGreaterThan(deepest, -0.0001)
    XCTAssertEqual(styled.lengths.z, 0.38, accuracy: 0.001)
    XCTAssertEqual(styled.lengths.x, 0.38 * 0.85, accuracy: 0.002)
  }

  func testTheGPUDoesWhatTheSwiftDoes() throws {
    let graph = try Self.graph {
      try $0.set("hair", "count", .number(1500))
      for (kind, before, after) in [(GroomNodeKind.strays, "frizz", "thickness"), (.trim, "strays", "thickness")] {
        let id = try $0.add(kind)
        try $0.disconnect(.init(before, "hairs"), .init(after, "hairs"))
        try $0.connect(.init(before, "hairs"), .init(id, "hairs"))
        try $0.connect(.init(id, "hairs"), .init(after, "hairs"))
      }
      try $0.set("strays", "share", .number(0.3))
      try $0.set("trim", "longest", .number(30))
      try $0.set("trim", "uneven", .number(0.4))
      try $0.set("trim", "level", .number(25))
      try $0.add(.noise)
      try $0.add(.along)
      try $0.connect(.init("noise", "mask"), .init("along", "mask"))
      try $0.connect(.init("along", "mask"), .init("wave", "mask"))
      try $0.connect(.init("noise", "mask"), .init("trim", "mask"))
    }
    let order = GroomOrder(graph, skin: try Self.ball(), body: Self.body()), cook = try Self.cook.get()
    let job = try XCTUnwrap(cook.plan(order)).job, swift = GroomKernel.run(job), hair = try self.cook(order)
    XCTAssertEqual(job.steps.map(\.kind), [.fill, .clump, .clump, .wave, .frizz, .strays, .trim, .thickness, .finish])
    var worst: Float = 0, thick: Float = 0
    for i in 0..<hair.hairs {
      for (k, p) in hair.strands.hair(i).enumerated() {
        let q = swift[i * job.points + k]
        worst = max(worst, simd_distance(at(p), at(q)))
        thick = max(thick, abs(p.w - q.w))
      }
    }
    XCTAssertLessThan(worst, 0.00001)
    XCTAssertLessThan(thick, 1e-9)
  }

  func testALevelCutEndsAllHairAtOneHeight() throws {
    func made(_ level: Double) throws -> Groomed {
      try cook(GroomOrder(Self.graph {
        try $0.add(.trim)
        try $0.disconnect(.init("frizz", "hairs"), .init("thickness", "hairs"))
        try $0.connect(.init("frizz", "hairs"), .init("trim", "hairs"))
        try $0.connect(.init("trim", "hairs"), .init("thickness", "hairs"))
        try $0.set("trim", "longest", .number(300))
        try $0.set("trim", "uneven", .number(0))
        try $0.set("trim", "level", .number(level))
      }, skin: Self.ball(), body: Self.body()))
    }
    func lowest(_ hair: Groomed) -> Float { (0..<hair.hairs).reduce(.infinity) { min($0, hair.strands.hair($1).map(\.y).min()!) } }
    let long = try made(0), cut = try made(25), top = (0..<cut.hairs).reduce(-Float.infinity) { max($0, cut.strands.hair($1)[0].y) }
    XCTAssertLessThan(lowest(long), top - 0.27)
    // A cut hair has its points anew, and its waves a little flatter for it.
    XCTAssertEqual(lowest(cut), top - 0.25, accuracy: 0.006)
    XCTAssertEqual(cut.hairs, long.hairs)
    XCTAssertEqual(long.lengths.z, 0.38, accuracy: 0.001)
    XCTAssertEqual(try made(5).lengths.x, 0.01, accuracy: 0.0005, "what grows under the cut is stubble")
    XCTAssertLessThan(cut.lengths.y, long.lengths.y - 0.05)
  }

  func testTheSameGroomIsTheSameBitForBit() throws {
    let order = GroomOrder(try Self.graph(), skin: try Self.ball(), body: Self.body()), device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let one = try XCTUnwrap(GroomCook(on: device).cook(order)), two = try XCTUnwrap(GroomCook(on: device).cook(order)), three = try XCTUnwrap(Self.cook.get().cook(order))
    let first = one.strands.read { Array($0) }
    XCTAssertTrue(first == two.strands.read { Array($0) })
    XCTAssertTrue(first == three.strands.read { Array($0) })
  }

  func testAPartingSendsHairToBothSides() throws {
    let graph = try Self.graph {
      let line = try $0.add(.curves), part = try $0.add(.part)
      try $0.set(line, "points", .numbers([0, 0.08, 0.06, 0, 0.1, 0, 0, 0.09, -0.04]))
      try $0.connect(.init(line, "curves"), .init(part, "line"))
      try $0.disconnect(.init("length", "guides"), .init("direction", "guides"))
      try $0.connect(.init("length", "guides"), .init(part, "guides"))
      try $0.connect(.init(part, "guides"), .init("direction", "guides"))
      try $0.set("direction", "whirl", .number(0))
    }
    let hair = try cook(GroomOrder(graph, skin: Self.ball(), body: Self.body()))
    var checked = 0
    for i in 0..<hair.hairs {
      let one = hair.strands.hair(i), root = at(one[0])
      guard abs(root.x) < 0.02, root.z > -0.02, root.z < 0.05, abs(root.x) > 0.0005 else { continue }
      checked += 1
      XCTAssertGreaterThan(one[12].x * root.x, 0, "a hair at \(root) goes across the parting")
    }
    XCTAssertGreaterThan(checked, 200)
  }

  func testHairGoesAlongWithItsSkin() throws {
    let skin = try Self.ball(), hair = try cook(GroomOrder(Self.graph(), skin: skin, body: Self.body()))
    let turn = simd_quatf(angle: 1.1, axis: simd_normalize([1, 2, -0.5])), off = SIMD3<Float>(0.3, -0.2, 0.1)
    let moved = try Self.cook.get().follow(hair, hair.watched.map { turn.act(skin.positions[Int($0)]) + off })
    var worst: Float = 0
    for i in stride(from: 0, to: hair.hairs, by: 7) {
      for (p, q) in zip(hair.strands.hair(i), moved.hair(i)) { worst = max(worst, simd_distance(turn.act(at(p)) + off, at(q))); XCTAssertEqual(p.w, q.w) }
    }
    XCTAssertLessThan(worst, 0.00001)
  }

  func testHairStaysAtItsPlaceWhenTheBodyChangesItsForm() throws {
    let skin = try Self.ball(), wide = try Self.ball([1.2, 0.9, 1.1]), graph = try Self.graph()
    let one = try cook(GroomOrder(graph, skin: skin)), two = try cook(GroomOrder(graph, skin: skin, form: wide))
    for i in 0..<one.hairs {
      let a = at(one.strands.hair(i)[0]), b = at(two.strands.hair(i)[0])
      XCTAssertLessThan(simd_distance(a * [1.2, 0.9, 1.1], b), 0.00001)
    }
    let other = try Self.ball(rows: 20, columns: 40)
    XCTAssertThrowsError(try cook(GroomOrder(graph, skin: skin, form: other)))
  }

  func testAMaskThinsAndAPictureIsRead() throws {
    let picture = try GroomPicture(width: 2, height: 1, bytes: Data([0, 255]))
    let graph = try Self.graph {
      try $0.add(.picture)
      try $0.set("picture", "picture", .text("half"))
      try $0.connect(.init("picture", "mask"), .init("scalp", "mask"))
    }
    let skin = try Self.ball(), hair = try cook(GroomOrder(graph, skin: skin, pictures: ["half": picture]))
    // u goes around: the white half is fullest at three quarters of the way, where x is lowest.
    let left = (0..<hair.hairs).count { hair.strands.hair($0)[0].x < 0 }
    XCTAssertGreaterThan(left, 2900)
    XCTAssertThrowsError(try cook(GroomOrder(graph, skin: skin))) { XCTAssertEqual($0.localizedDescription, "The groom has no picture \"half\".") }
  }

  func testNothingGrowsWhereNothingReachesOutput() throws {
    let skin = try Self.ball(), cook = try Self.cook.get()
    XCTAssertNil(try cook.cook(GroomOrder(Self.graph { try $0.turn("hair", on: false) }, skin: skin)))
    XCTAssertNil(try cook.cook(GroomOrder(Self.graph { try $0.turn("output", on: false) }, skin: skin)))
    let open = try Self.graph { try $0.set("curves", "closed", .flag(false)) }
    XCTAssertThrowsError(try cook.cook(GroomOrder(open, skin: skin))) { XCTAssertEqual($0.localizedDescription, "A hairline has to be a closed line.") }
  }
}
