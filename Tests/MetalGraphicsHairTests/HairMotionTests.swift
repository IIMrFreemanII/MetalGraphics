import MetalGraphicsNodes
import XCTest
import simd
@testable import MetalGraphicsHair

/// Guides that move, held against what can be worked out by hand.
final class HairMotionTests: XCTestCase {
  /// Guides that nothing carries, moved on the processor.
  private struct Chains {
    let guides: HairGuides
    var state: [SIMD4<Float>], tick = 0
    var turn: (Int) -> simd_float4x4 = { _ in matrix_identity_float4x4 }

    init(_ places: [SIMD3<Float>], points: Int, gravity: SIMD3<Float>? = nil, turn: ((Int) -> simd_float4x4)? = nil, change: (inout HairSettings) -> Void = { _ in }) {
      var settings = HairSettings()
      (settings.volume, settings.rub) = (0, 0)
      change(&settings)
      let g = SIMD3(0, -HairSettings.gravity * settings.weight, 0)
      guides = HairGuides(places, points: points, settings: settings, gravity: gravity ?? g)
      if let turn { self.turn = turn }
      state = []
      state = HairKernel.begun(guides, moment(0), moment(1), numbers(1))
    }
    func moment(_ tick: Int) -> HairMoment { HairMoment(roots: Array(repeating: HairTurn(turn(tick)), count: guides.count), into: [], out: []) }
    func numbers(_ tick: Int) -> HairNumbers { HairKernel.numbers(guides, tick: tick, from: 0, to: 1, scale: 1, gravity: [0, -HairSettings.gravity * guides.settings.weight, 0]) }
    mutating func go(_ ticks: Int) {
      for _ in 0..<ticks {
        state = HairKernel.move(guides, state, moment(tick), moment(tick + 1), numbers(tick + 1))
        tick += 1
      }
    }
    func place(_ i: Int) -> SIMD3<Float> { HairKernel.at(state[2 * i]) + (i % guides.points == 0 ? .zero : HairKernel.at(state[2 * (i - i % guides.points)])) }
    var tips: [SIMD3<Float>] { (0..<guides.count).map { place(($0 + 1) * guides.points - 1) } }
    func length(_ g: Int) -> Float { (1..<guides.points).reduce(0) { $0 + simd_distance(place(g * guides.points + $1), place(g * guides.points + $1 - 1)) } }
  }
  private static func line(_ from: SIMD3<Float>, _ way: SIMD3<Float>, _ length: Float, _ n: Int) -> [SIMD3<Float>] {
    (0..<n).map { from + way * (length * Float($0) / Float(n - 1)) }
  }

  func testAStiffHairBendsAsABeamDoes() {
    for (length, stiffness) in [(Float(0.04), Float(1)), (0.1, 60)] {
      // Styled without weight, so that nothing makes up for it.
      var hair = Chains(Self.line(.zero, [1, 0, 0], length, 32), points: 32, gravity: .zero, change: { $0.stiffness = stiffness; $0.hold = 0; $0.air = 0.3 })
      hair.go(600)
      let wanted = HairSettings.gravity * pow(length, 4) / (8 * stiffness * HairSettings.bend)
      XCTAssertEqual(-hair.tips[0].y, wanted, accuracy: 0.05 * wanted)
    }
  }
  private static func curl(_ n: Int = 48) -> [SIMD3<Float>] {
    (0..<n).map { i in let a = Float(i) / Float(n - 1) * 3 * 2 * .pi; return [0.01 * cos(a) - 0.01, -0.16 * Float(i) / Float(n - 1), 0.01 * sin(a)] }
  }
  func testACurlKeepsItsFormWithoutWeight() {
    let form = Self.curl()
    var hair = Chains(form, points: form.count, change: { $0.weight = 0 })
    hair.go(600)
    let most = form.indices.map { simd_distance(hair.place($0), form[$0]) }.max()!
    XCTAssertLessThan(most, 0.0001)
  }
  private static func arc(_ length: Float, _ n: Int, _ side: Float) -> [SIMD3<Float>] {
    // Off the head to one side, over, and down.
    var p = [SIMD3<Float>.zero], at = SIMD3<Float>.zero
    for i in 0..<n - 1 {
      let s = Float(i) / Float(n - 2), a = Float.pi / 2 * (1 - min(s * 3, 1.97) )
      at += length / Float(n - 1) * SIMD3(side * cos(a * 0.98), sin(a * 0.98), 0.1)/simd_length(SIMD3(side * cos(a * 0.98), sin(a * 0.98), 0.1))
      p.append(at)
    }
    return p
  }
  func testTheStyleIsWhatHairComesToRestIn() {
    let styles = [Self.arc(0.4, 32, 1), Self.arc(0.4, 32, -1), Self.line(.zero, [0, 1, 0], 0.3, 32), Self.line(.zero, [1, 0, 0], 0.3, 32), Self.line(.zero, [0, -1, 0], 0.4, 32),
                  Array(Self.curl(32))]
    var hair = Chains(styles.flatMap { $0 }, points: 32)
    hair.go(600)
    for (tip, style) in zip(hair.tips, styles) { XCTAssertLessThan(simd_distance(tip, style.last!), 0.003) }
  }
  /// A head that turns by 80° in 0.35 s and stops.
  private static func shake(_ tick: Int) -> simd_float4x4 {
    let t = min(max((Float(tick) - 30) / 42, 0), 1), a = t * t * (3 - 2 * t) * 80 * Float.pi / 180
    return simd_float4x4(simd_quatf(angle: a, axis: [0, 1, 0]))
  }
  func testHairHardlyStretchesInAFastTurn() {
    let styles = [Self.arc(0.4, 32, 1), Self.arc(0.4, 32, -1), Self.arc(0.15, 32, 1), Self.arc(0.8, 32, 1)].map { $0.map { $0 + SIMD3(0.08, 0, 0) } }
    var hair = Chains(styles.flatMap { $0 }, points: 32, turn: Self.shake), most: Float = 0
    let rest = (0..<styles.count).map { hair.length($0) }
    for _ in 0..<40 {
      hair.go(6)
      for g in 0..<styles.count { most = max(most, abs(hair.length(g) / rest[g] - 1)) }
    }
    XCTAssertLessThan(most, 0.01)
  }

  // MARK: on a ball the size of a head

  private static let radius: Float = 0.1
  private static func ball(rows: Int = 32, columns: Int = 64) throws -> HairSkin {
    var points = [SIMD3<Float>](), uv = [SIMD2<Float>](), indices = [UInt32]()
    for r in 0...rows { for c in 0...columns {
      let a = Float(r) / Float(rows) * .pi, b = Float(c) / Float(columns) * 2 * .pi
      points.append(radius * SIMD3(sin(a) * sin(b), cos(a), sin(a) * cos(b)))
      uv.append([Float(c) / Float(columns), Float(r) / Float(rows)])
    } }
    for r in 0..<rows { for c in 0..<columns {
      let i = UInt32(r * (columns + 1) + c), j = i + UInt32(columns + 1)
      if r > 0 { indices += [i, j + 1, i + 1] }
      if r < rows - 1 { indices += [i, j, j + 1] }
    } }
    return try HairSkin(positions: points, uv: uv, indices: indices)
  }
  private static func body(_ radius: Float = radius, reach: Float = 0.15) -> HairBody {
    let n = 61, cell = 2 * reach / 60, origin = SIMD3<Float>(repeating: -reach)
    var all = [Float]()
    for z in 0..<n { for y in 0..<n { for x in 0..<n { all.append(simd_length(origin + cell * SIMD3(Float(x), Float(y), Float(z))) - radius) } } }
    return HairBody(origin: origin, cell: cell, count: [n, n, n], distances: all)
  }
  private static func groom(hairs: Double = 3000, guides: Double = 200, _ change: (inout GroomGraph) throws -> Void = { _ in }) throws -> GroomGraph {
    var graph = GroomGraph.standard
    try graph.set("hair", "count", .number(hairs))
    try graph.set("guides", "count", .number(guides))
    try graph.add(.curves)
    let ring = (0..<16).flatMap { i -> [Double] in let a = Double(i) / 8 * .pi; return [0.1 * sin(a), 0.02, 0.1 * cos(a)] }
    try graph.set("curves", "points", .numbers(ring))
    try graph.set("curves", "closed", .flag(true))
    try graph.connect(.init("curves", "curves"), .init("scalp", "line"))
    let last = try XCTUnwrap(graph.source(of: "hair", "guides"))
    try graph.add(.simulate)
    try graph.disconnect(last, .init("hair", "guides"))
    try graph.connect(last, .init("simulate", "guides"))
    try graph.connect(.init("simulate", "guides"), .init("hair", "guides"))
    try change(&graph)
    return graph
  }
  private static let cook = Result { try GroomCook.new() }

  /// Hair on the ball, which turns as `turn` says.
  private struct Head {
    let skin: HairSkin, hair: Groomed, motion: HairMotion, beside: [HairObstacle]
    let turn: (Int) -> simd_float4x4
    init(_ graph: GroomGraph, beside: [HairObstacle] = [], place: [simd_float4x4] = [], turn: @escaping (Int) -> simd_float4x4 = HairMotionTests.shake) throws {
      skin = try HairMotionTests.ball()
      let body = HairMotionTests.body(), cook = try HairMotionTests.cook.get()
      hair = try XCTUnwrap(cook.cook(GroomOrder(graph, skin: skin, body: body)))
      motion = try XCTUnwrap(HairMotion(hair, by: cook, place: turn(0), obstacles: [HairObstacle(body)] + beside, bones: 1))
      (self.turn, self.beside, places) = (turn, beside, place)
    }
    private let places: [simd_float4x4]
    func pose(_ tick: Int) -> HairPose { HairPose(skin: hair.led.map { skin.positions[Int($0)] }, place: turn(tick), obstacles: [turn(tick)] + places) }
    func go(_ tick: Int, step: Int = 5) throws { try motion.go(to: tick, step: step) { pose($0) } }
    func strands(_ tick: Int) throws -> HairStrands { try motion.strands(pose(tick)) }
  }
  private static func at(_ p: SIMD4<Float>) -> SIMD3<Float> { [p.x, p.y, p.z] }

  func testTheGPUMovesHairAsTheSwiftDoes() throws {
    let wall = HairObstacle(Self.body(0.05, reach: 0.12)), aside = simd_float4x4([1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0.17, -0.1, 0.05, 1])
    let head = try Head(Self.groom { try $0.set("simulate", "wind", .vector([3, 0, 1])) }, beside: [wall], place: [aside]), cook = try Self.cook.get(), guides = head.motion.guides
    func numbers(_ ticks: ClosedRange<Int>, _ step: Int) -> [HairNumbers] {
      ticks.map { let low = ($0 - 1) / step * step; return HairKernel.numbers(guides, tick: $0, from: Float($0 - 1 - low) / Float(step), to: Float($0 - low) / Float(step), scale: 1, gravity: [0, -9.81, 0]) }
    }
    var swift = HairKernel.begun(guides, head.motion.moment(head.pose(0)), head.motion.moment(head.pose(4)), numbers(1...1, 4)[0]), gpu = try cook.begin(guides, head.motion.moment(head.pose(0)), head.motion.moment(head.pose(4)), numbers(1...1, 4)[0])
    for from in stride(from: 0, to: 60, by: 4) {
      // From the same state each time: which side of the ball a hair takes may hang on its last digit.
      swift = gpu.read(swift.count) { Array($0) }
      let a = head.motion.moment(head.pose(from)), b = head.motion.moment(head.pose(from + 4)), ticks = numbers(from + 1...from + 4, 4)
      swift = ticks.reduce(swift) { HairKernel.move(guides, $0, a, b, $1) }
      (gpu, _) = try cook.move(guides, gpu, a, b, ticks)
      var far = gpu.read(swift.count) { all in (0..<guides.beads.count).map { simd_distance(Self.at(all[2 * $0]), Self.at(swift[2 * $0])) } }
      far.sort()
      XCTAssertLessThan(far[far.count * 99 / 100], 0.00005)
      XCTAssertLessThan(far.last!, 0.002)
    }
    // And all hairs along with them, from the same state.
    let now = head.motion.moment(head.pose(60)), skin = head.hair.watched.map { p -> SIMD3<Float> in Self.at(head.turn(60) * SIMD4(head.skin.positions[Int(p)], 1)) }
    let into = HairTurn(matrix_identity_float4x4), out = HairTurn(head.turn(60).inverse)
    let state = gpu.read(swift.count) { Array($0) }
    let mine = HairKernel.carry(head.hair.strands, head.hair.follow, guides, HairKernel.turns(guides, state, now), now, skin, into, out)
    let strands = try cook.carry(head.hair, guides, gpu, now, skin, into, out)
    var worst: Float = 0, low = SIMD3<Float>(repeating: .infinity), high = -low
    for h in 0..<strands.count { for (k, p) in strands.hair(h).enumerated() {
      worst = max(worst, simd_distance(Self.at(p), Self.at(mine[h * strands.points + k])))
      (low, high) = (simd_min(low, Self.at(p)), simd_max(high, Self.at(p)))
    } }
    XCTAssertLessThan(worst, 0.00002)
    XCTAssertEqual(strands.low, low)
    XCTAssertEqual(strands.high, high)
    // The point before the root and the one after the tip.
    strands.read { all in
      XCTAssertEqual(all[0], HairStrands.beyond(all[1], all[2]))
      XCTAssertEqual(all[strands.stride - 1], HairStrands.beyond(all[strands.stride - 2], all[strands.stride - 3]))
    }
  }

  func testHairAtRestIsItsStyle() throws {
    let head = try Head(Self.groom(), turn: { _ in matrix_identity_float4x4 })
    try head.go(600)
    let now = try head.strands(600)
    var far = [Float]()
    for h in 0..<now.count { far.append(simd_distance(Self.at(now.hair(h).last!), Self.at(head.hair.strands.hair(h).last!))) }
    far.sort()
    XCTAssertLessThan(far.last!, 0.003)
  }

  func testATickIsTheSameHoweverOneGetsThere() throws {
    let graph = try Self.groom(), a = try Head(graph), b = try Head(graph)
    for tick in stride(from: 5, through: 150, by: 5) { try a.go(tick) }
    let played = try a.strands(150)
    try b.go(200)
    try b.go(150)
    try b.go(20)
    try b.go(150)
    let sought = try b.strands(150)
    for h in stride(from: 0, to: played.count, by: 11) { XCTAssertEqual(played.hair(h), sought.hair(h)) }
    XCTAssertLessThanOrEqual(b.motion.worked, 200 + 30 + 20 + 130)
  }

  func testNoHairGoesIntoTheHeadAndItStaysFull() throws {
    let head = try Head(Self.groom(hairs: 1500, guides: 120))
    func volume(_ hair: HairStrands) -> Float {
      var cells = Set<SIMD3<Int32>>()
      for h in 0..<hair.count { for p in hair.hair(h) { cells.insert(SIMD3<Int32>((Self.at(p) / 0.01).rounded(.down))) } }
      return Float(cells.count)
    }
    func length(_ p: ArraySlice<SIMD4<Float>>) -> Float { zip(p, p.dropFirst()).reduce(0) { $0 + simd_distance(Self.at($1.0), Self.at($1.1)) } }
    var deepest: Float = 1, stretched = [Float]()
    let rest = (0..<head.hair.hairs).map { length(ArraySlice(head.hair.strands.hair($0))) }
    for tick in stride(from: 10, through: 312, by: 10) + [312] {
      try head.go(tick)
      let now = try head.strands(tick)
      for h in 0..<now.count {
        let p = now.hair(h)
        for q in p.dropFirst() { deepest = min(deepest, simd_length(Self.at(q)) - Self.radius) }
        stretched.append(abs(length(ArraySlice(p)) / rest[h] - 1))
      }
    }
    XCTAssertGreaterThan(deepest, -0.001)
    // A hair far from its guide grows longer where that bends, as it turns along: here one guide leads a dozen hairs.
    stretched.sort()
    XCTAssertLessThan(stretched[stretched.count * 99 / 100], 0.05)
    XCTAssertEqual(volume(try head.strands(312)) / volume(head.hair.strands), 1, accuracy: 0.1)
  }

  func testHairStaysOutOfAnObjectThatIsMarked() throws {
    let ball = HairObstacle(Self.body(0.05, reach: 0.12)), aside = simd_float4x4([1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0.17, -0.1, 0.05, 1])
    let head = try Head(Self.groom(hairs: 1000, guides: 100), beside: [ball], place: [aside])
    for tick in stride(from: 10, through: 150, by: 10) {
      try head.go(tick)
      let now = try head.strands(tick), turn = head.turn(tick)
      for h in 0..<now.count { for q in now.hair(h).dropFirst() {
        XCTAssertGreaterThan(simd_length(Self.at(turn * SIMD4(Self.at(q), 1)) - Self.at(aside.columns.3)), 0.049)
      } }
    }
  }
}
