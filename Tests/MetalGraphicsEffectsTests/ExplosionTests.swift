#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// Fireballs against measured ones, and the sparks that fly out of them.
final class ExplosionTests: XCTestCase {
  // MARK: Where the figures come from

  /// How long a small fireball burns, in seconds: t = 1.07 m^0.181, from fires of 0.31 to 6.2 kg of n-pentane (Hasegawa and Sato, 1977). Read as equation 20 of the Health and Safety
  /// Executive's review RR1185, "Fireball mathematical models and experimental data", https://www.hse.gov.uk/research/assets/docs/rr1185.pdf.
  static func burnsOut(_ kilograms: Double) -> Double { 1.07 * pow(kilograms, 0.181) }
  /// The largest diameter, in metres: D = 5.8 m^(1/3), "over a wide range of release sizes and conditions" (Roberts, 1981; equation 10 of the same review).
  static func diameter(_ kilograms: Double) -> Double { 5.8 * cbrt(kilograms) }
  /// 279 kg of propane from a vessel that burst in a fire (T. Roberts, A. Gosse and S. Hawksworth, IChemE Symposium Series 147, tables 5 and 6, https://www.icheme.org/media/10224/xv-paper-09.pdf).
  /// The largest area seen from two sides, in m², within the line where 40 to 45 kW come off a square metre, and how long it was seen from each, in seconds.
  static let trial = (kilograms: 279.0, areas: [1300.0, 960], lasts: [3.0, 3.8])

  /// A flame gives off about a fourth of its heat as light, half of it to each side: where a line of sight burns this many MW on a square metre, some 40 kW of them come out to one side.
  static let line = 0.3

  static func device() throws -> any MTLDevice {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    return found
  }

  struct Ball {
    /// The diameter of a circle with the largest area that is seen from the side, when that was, and the middle of it above the ground.
    var wide = 0.0, at = 0.0, high = 0.0
    /// When nineteen of twenty parts of the fuel had burnt.
    var burnt = 0.0
    var parts = 0, left = 0.0
  }
  /// The burst of an effect's node with so many kilograms, on the ground in still air, in cells of which so many go into the diameter that it should have.
  static func ball(_ kilograms: Double, cells: Double, fuel: String) throws -> Ball {
    let ready = EffectGraph.explosion
    let burst = EffectNode(id: "burst", kind: .burst, settings: ["amount": .number(kilograms), "fuel": .text(fuel), "time": .number(0)])
    let graph = EffectGraph(nodes: ready.nodes.map { $0.id == "burst" ? burst : $0 }, wires: ready.wires)
    let recipe = try graph.recipe(), s = try XCTUnwrap(recipe.sources.first)
    let wide = Float(diameter(kilograms)), box = try AirBox(size: [2.2 * wide, 2.4 * wide, 2.2 * wide], cell: wide / Float(cells))
    let solver = try AirSolver(box, on: try Self.device())
    let source = AirSource(shape: s.shape, position: s.offset, uneven: s.uneven, fuel: s.fuel, thrown: s.thrown), ticks = Int((s.lasts * 120).rounded())
    XCTAssertEqual(Double(s.fuel * s.lasts), 1000 * kilograms, accuracy: kilograms)
    var ball = Ball(), burnt = [Double]()
    let end = Int(2 * burnsOut(kilograms) * 120), every = max(3, end / 40)
    for tick in 1...end {
      try solver.step(sources: tick <= ticks ? [source] : [], fuel: recipe.fuel)
      if tick <= ticks { ball.parts = max(ball.parts, solver.parts) }
      if tick % every == 0 {
        let c = try solver.read(), h = Double(box.cell)
        var area = 0, sum = 0.0
        for y in 0..<c.cells.y { for x in 0..<c.cells.x {
          var column = 0.0
          for z in 0..<c.cells.z { column += Double(c.burning[c.index(x, y, z)]) * h }
          if column > line { area += 1; sum += (Double(y) + 0.5) * h }
        } }
        let seen = (4 * Double(area) / .pi).squareRoot() * h
        if seen > ball.wide { (ball.wide, ball.at, ball.high) = (seen, Double(tick) / 120, sum / Double(area)) }
      }
      burnt += solver.takeBurnt().map(Double.init)
    }
    ball.left = try solver.state().fuel / (1000 * kilograms)
    burnt += solver.takeBurnt().map(Double.init)
    let all = burnt.reduce(0, +)
    var sum = 0.0
    for (i, b) in burnt.enumerated() {
      sum += b
      if sum >= 0.95 * all { ball.burnt = Double(i + 1) / 120; break }
    }
    return ball
  }
  private func check(_ kilograms: Double, _ fuel: String, cells: Double = 32) throws {
    let ball = try Self.ball(kilograms, cells: cells, fuel: fuel), wide = Self.diameter(kilograms), lasts = Self.burnsOut(kilograms)
    print("fireball \(kilograms) kg of \(fuel), \(cells) cells: \(ball), \(ball.wide / wide) of the diameter, \(ball.burnt / lasts) of the time")
    XCTAssertEqual(ball.wide, wide, accuracy: 0.25 * wide)
    XCTAssertEqual(ball.burnt, lasts, accuracy: 0.25 * lasts)
    XCTAssertEqual(ball.parts, 8)
    XCTAssertLessThan(ball.left, 0.05)
  }

  func testAThirdOfAKilogram() throws { try check(0.31, "petrol") }
  func testAKilogram() throws { try check(1, "petrol") }
  func testAKilogramInFineCells() throws { try check(1, "petrol", cells: 56) }
  func testAKilogramOfPropane() throws { try check(1, "propane") }
  func testSixKilograms() throws { try check(6.2, "petrol") }

  /// The one large release that was filmed and measured is set against its own figures, not a formula.
  func testTheTrialWithPropane() throws {
    let trial = Self.trial, ball = try Self.ball(trial.kilograms, cells: 40, fuel: "propane"), wide = trial.areas.map { (4 * $0 / .pi).squareRoot() }
    print("fireball of the trial: \(ball), measured \(wide) m and \(trial.lasts) s")
    let mean = wide.reduce(0, +) / 2, lasts = trial.lasts.reduce(0, +) / 2
    XCTAssertEqual(ball.wide, mean, accuracy: 0.25 * mean)
    XCTAssertEqual(ball.burnt, lasts, accuracy: 0.25 * lasts)
  }

  // MARK: Sparks

  private func still(_ size: SIMD3<Float> = [8, 6, 8], cell: Float = 0.125) throws -> AirSolver {
    try AirSolver(try AirBox(size: size, cell: cell), on: try Self.device())
  }
  /// What a picture has of them.
  private func flying(_ solver: AirSolver) throws -> [(at: SIMD4<Float>, speed: SIMD4<Float>)] {
    let volume = try solver.volume()
    try solver.wait()
    let all = try XCTUnwrap(volume.embers).contents(), many = all.load(fromByteOffset: 32, as: SIMD4<UInt32>.self)
    return (0..<Int(many.x)).map { i in
      let at = AirVolume.Embers.head + i * AirVolume.Embers.stride
      return (all.load(fromByteOffset: at, as: SIMD4<Float>.self), all.load(fromByteOffset: at + 16, as: SIMD4<Float>.self))
    }
  }

  func testAsManySparksFlyAsAreAskedFor() throws {
    let solver = try still()
    // Half a second of 100 in a second, in steps of which none has a whole one.
    let source = AirSource(shape: .sphere(radius: 0.02), position: [0, 3, 0], sparks: AirSparks(rate: 100, speed: 2, size: 1))
    for _ in 0..<60 { try solver.step(sources: [source]) }
    XCTAssertEqual(try solver.state().embers, 50)
    XCTAssertEqual(try flying(solver).count, 50)
  }

  func testNoSparksMeanNoRoomForThem() throws {
    let solver = try still()
    try solver.step(sources: [AirSource(shape: .sphere(radius: 0.2), position: [0, 1, 0], smoke: 1)])
    XCTAssertNil(try solver.volume().embers)
  }

  /// Thrown level, they fall as things do that the air slows with the square of their speed.
  func testASparkFliesAsItsWeightAndTheAirSay() throws {
    let solver = try still([10, 6, 4])
    let source = AirSource(shape: .sphere(radius: 0.001), position: [-4, 5, 0], sparks: AirSparks(rate: 240, speed: 10, way: [1, 0, 0], spread: 0, size: 0.6))
    for tick in 1...60 { try solver.step(sources: tick <= 10 ? [source] : []) }
    let sparks = try flying(solver)
    XCTAssertEqual(sparks.count, 20)
    for s in sparks {
      // Going back over its flight in small steps leads to where it came from.
      let falls = -s.speed.w
      var p = SIMD2(s.at.x, s.at.y), v = SIMD2(s.speed.x, s.speed.y), steps = 0
      while p.x > -4, steps < 100_000 {
        let dt: Float = 1e-4, a = SIMD2<Float>(0, -9.81) - 9.81 * simd_length(v) / (falls * falls) * v
        v -= dt * a
        p -= dt * v
        steps += 1
      }
      XCTAssertEqual(p.y, 5, accuracy: 0.06)
      XCTAssertTrue((50...60).contains(steps / 83), "It flew for \(Float(steps) * 1e-4) s.")
      XCTAssertTrue((4.5...16).contains(v.x))
      XCTAssertEqual(v.y, 0, accuracy: 0.6)
    }
  }

  func testSparksBounceAndStayOnTheFloorAndOutOfAWall() throws {
    let solver = try AirSolver(try AirBox(size: [6, 4, 6], cell: 0.125, closed: .floor), on: try Self.device())
    let wall = AirObstacle(shape: .box(half: [0.05, 2, 3]), position: [1, 2, 0])
    let source = AirSource(shape: .sphere(radius: 0.02), position: [0, 0.5, 0], sparks: AirSparks(rate: 2400, speed: 15, way: [1, 0.2, 0], spread: 0.2, size: 1))
    var back = false
    for tick in 1...90 {
      try solver.step(sources: tick <= 10 ? [source] : [], obstacles: [wall])
      guard tick % 10 == 0 else { continue }
      let sparks = try flying(solver)
      XCTAssertFalse(sparks.contains { $0.at.y < 0 }, "One went through the floor.")
      XCTAssertFalse(sparks.contains { $0.at.x > 1 && $0.at.y < 3.9 }, "One went through the wall.")
      back = back || sparks.contains { $0.speed.x < -0.5 }
    }
    XCTAssertTrue(back)
  }

  func testSparksCoolAndGoOutTheLargerTheLater() throws {
    func lasts(_ size: Float) throws -> Int {
      let solver = try still([8, 10, 8], cell: 0.25), source = AirSource(shape: .sphere(radius: 0.02), position: [0, 7, 0], sparks: AirSparks(rate: 2400, speed: 1, size: size))
      var hottest: Float = 3
      for tick in 1...720 {
        try solver.step(sources: tick <= 5 ? [source] : [])
        guard tick % 20 == 0 else { continue }
        let sparks = try flying(solver)
        if sparks.isEmpty { return tick }
        let now = sparks.map(\.at.w).max()!
        XCTAssertLessThan(now, hottest)
        XCTAssertGreaterThan(sparks.map(\.at.w).min()!, 0.8)
        hottest = now
      }
      return 720
    }
    let small = try lasts(0.1), large = try lasts(0.6)
    XCTAssertLessThan(small, large)
    XCTAssertTrue((60...600).contains(large), "\(large) ticks")
  }

  /// Going back to air that was kept goes on bit for bit, also to a time before the first spark.
  func testAMomentKeepsSparksAndHowManyThereWere() throws {
    let solver = try still([4, 4, 4]), source = AirSource(shape: .sphere(radius: 0.1), position: [0, 1, 0], smoke: 1, heat: 5, sparks: AirSparks(rate: 500, speed: 6))
    let plain = AirSource(shape: .sphere(radius: 0.1), position: [0, 1, 0], smoke: 1, heat: 5)
    func run(_ from: Int, _ to: Int) throws { for tick in from...to { try solver.step(sources: [tick > 20 ? source : plain]) } }
    try run(1, 10)
    let before = try solver.save()
    try run(11, 40)
    let during = try solver.save()
    try run(41, 60)
    let end = try flying(solver)
    XCTAssertGreaterThan(end.count, 50)
    for moment in [during, before] {
      try solver.restore(moment)
      if moment === before { XCTAssertNil(try solver.volume().embers) }
      try run(moment.steps + 1, 60)
      let again = try flying(solver)
      XCTAssertEqual(again.map(\.at), end.map(\.at))
      XCTAssertEqual(again.map(\.speed), end.map(\.speed))
    }
  }

  func testSparksComeBackFromDisk() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sparks-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let solver = try still([4, 4, 4]), store = try EffectStore(folder, spare: 0)
    for _ in 1...10 { try solver.step(sources: [AirSource(shape: .sphere(radius: 0.1), position: [0, 1, 0], sparks: AirSparks(rate: 2400, speed: 6))]) }
    let volume = try solver.volume()
    try solver.wait()
    store.save("a", volume, info: Data())
    store.wait()
    let loaded = try XCTUnwrap(try EffectStore(folder, spare: 0).load("a", on: try Self.device())).volume, length = AirVolume.Embers.bytes
    XCTAssertEqual(memcmp(try XCTUnwrap(volume.embers).contents(), try XCTUnwrap(loaded.embers).contents(), length), 0)
    XCTAssertEqual(volume.embers?.contents().load(fromByteOffset: 32, as: UInt32.self), 200)
  }

  // MARK: The nodes

  func testAnExplosionIsOneBurst() throws {
    let recipe = try EffectGraph.explosion.recipe(), burst = try XCTUnwrap(recipe.sources.first)
    XCTAssertEqual(recipe.sources.count, 1)
    XCTAssertEqual([burst.starts, burst.thrown, burst.lasts], [0.5, 25, 2 * AirSolver.tick])
    XCTAssertEqual(recipe.fuel, .petrol)
    XCTAssertEqual(recipe.sparks, .init(amount: 600, speed: 18, size: 0.6, spread: 0.3, way: .zero))
    XCTAssertEqual(recipe.meets, .all)
  }
  /// Loose things are thrown from the ground under the fireball, by what is wired up and has a Push.
  func testABurstPushes() throws {
    let ready = EffectGraph.explosion
    XCTAssertEqual(ready.pushes, [.init(time: 0.5, offset: .zero, speed: 20, reach: 8)])
    XCTAssertEqual(try ready.recipe().pushes, ready.pushes)
    var graph = ready
    try graph.set("burst", "amount", .number(8))
    try graph.set("burst", "offset", .vector([1, 0, 0]))
    XCTAssertEqual(graph.pushes, [.init(time: 0.5, offset: [1, 0, 0], speed: 20, reach: 16)])
    try graph.set("burst", "push", .number(0))
    XCTAssertEqual(graph.pushes, [])
    XCTAssertEqual(EffectGraph(nodes: ready.nodes, wires: ready.wires.filter { $0.from.node != "burst" }).pushes, [], "It does not go off.")
    XCTAssertEqual(EffectGraph(nodes: ready.nodes, wires: ready.wires.filter { $0.to.node != "output" }).pushes, [], "There is nothing to be seen of it yet.")
    for other in [EffectGraph.smoke, .fire, .sparks] { XCTAssertEqual(other.pushes, []) }
  }
  /// The room and its cells grow alike for a fireball that would not fit, and stay as they are for one that does.
  func testTheRoomGrowsWithTheFireball() throws {
    func recipe(_ kilograms: Double) throws -> EffectRecipe {
      let ready = EffectGraph.explosion, burst = EffectNode(id: "burst", kind: .burst, settings: ["amount": .number(kilograms)])
      return try EffectGraph(nodes: ready.nodes.map { $0.id == "burst" ? burst : $0 }, wires: ready.wires).recipe()
    }
    let small = try recipe(0.1), one = try recipe(1), large = try recipe(64)
    XCTAssertEqual([small.size, one.size], [[12, 14, 12], [12, 14, 12]])
    XCTAssertEqual(one.cell, 0.1)
    XCTAssertEqual(large.size.x, 46.4, accuracy: 0.01)
    XCTAssertEqual(large.size.x / large.cell, 120, accuracy: 0.01)
    XCTAssertEqual(large.cell / large.fineCell, 2.5, accuracy: 0.01)
    XCTAssertLessThanOrEqual(try recipe(1000).cell, 1)
  }
  func testSparksNeedNoOtherLook() throws {
    let ready = EffectGraph.sparks
    let graph = EffectGraph(nodes: ready.nodes.filter { $0.kind != .smokeLook }, wires: ready.wires.filter { $0.from.node != "smokeLook" && $0.to.node != "smokeLook" })
    XCTAssertFalse(graph.showsNothing)
    XCTAssertEqual(try graph.recipe().look.density, 0)
    XCTAssertEqual(try graph.recipe().sparks?.way, [1, 0.35, 0])
  }
  func testNamesOfStepsTellSparksAndThrowsApart() throws {
    let start = AirName(EffectGraphNames.box, fading: 0, cells: 0, on: try Self.device())
    var source = AirSource(shape: .sphere(radius: 1), fuel: 10)
    var names = Set<String>()
    func add() { names.insert(start.after(AirInput(sources: [source], fuel: .petrol)).text) }
    add()
    source.thrown = 10
    add()
    source.sparks = AirSparks(rate: 10)
    add()
    source.sparks?.way = [1, 0, 0]
    add()
    source.sparks?.size = 2
    add()
    XCTAssertEqual(names.count, 5)
  }
}
private enum EffectGraphNames { static let box = try! AirBox(size: [1, 1, 1], cell: 0.1) }
