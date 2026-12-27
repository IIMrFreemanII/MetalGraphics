#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// The water solver against what was measured, and what physics gives without it.
final class WaterTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }

  // MARK: Helpers

  private func note(_ line: String) { print("MEASURED \(name): \(line)") }
  /// A tank with water up to `depth` metres in it.
  private func tank(_ size: SIMD3<Float>, _ cell: Float, depth: Float, closed: AirSides = .all) throws -> WaterSolver {
    let water = try WaterSolver(WaterBox(size: size, cell: cell, closed: closed), on: device)
    if depth > 0 { try water.fill([WaterFill(shape: .box(half: [size.x, depth, size.z]))]) }
    return water
  }
  /// How full the cells are in which water is, well under its surface, with 1 for full: the mean, and how far they are from it.
  private func fullness(_ water: WaterSolver) throws -> (mean: Float, spread: Float) {
    let n = water.box.cells
    var counts = [Float](repeating: 0, count: n.x * n.y * n.z)
    for p in try water.read().positions {
      let c = SIMD3<Int>((p - water.box.origin) / water.box.cell)
      counts[c.x + n.x * (c.y + n.y * c.z)] += 1 / Float(WaterSolver.full)
    }
    var sum: Float = 0, squares: Float = 0, count: Float = 0
    // Blocks of 3 cells a side, as far as all around them is water as well.
    for z in 2..<n.z - 2 { for y in 2..<n.y - 4 { for x in 2..<n.x - 2 {
      var block: Float = 0, over: Float = 0
      for k in 0..<27 { block += counts[x + k % 3 - 1 + n.x * (y + k / 3 % 3 - 1 + n.y * (z + k / 9 - 1))] / 27 }
      for k in 0..<9 { over += counts[x + k % 3 - 1 + n.x * (y + 3 + n.y * (z + k / 3 - 1))] / 9 }
      guard over > 0.7 else { continue }
      sum += block
      squares += block * block
      count += 1
    } } }
    let mean = sum / max(count, 1)
    return (mean, max(0, squares / max(count, 1) - mean * mean).squareRoot())
  }

  // MARK: Rest and motion

  func testStillWaterStaysStill() throws {
    let water = try tank([0.64, 0.48, 0.64], 0.02, depth: 0.21)
    let before = try water.read().positions.map(\.y)
    for _ in 0..<240 { try water.step() }
    let s = try water.state(), full = try fullness(water)
    note("\(s.particles) particles, \(s.motion * 1000) mJ, full \(full.mean) ± \(full.spread), \(s.milliseconds) ms")
    XCTAssertEqual(s.particles, before.count)
    // 86 kg of water that would go 4 mm/s if all of it did.
    XCTAssertLessThan(s.motion, 0.0007)
    XCTAssertEqual(s.height, 0.105, accuracy: 0.0015)
    XCTAssertEqual(full.mean, 1, accuracy: 0.01)
  }

  /// Of a ball only the lower part is filled up to a height.
  func testFilledUpToAHeight() throws {
    let water = try WaterSolver(WaterBox(size: [0.4, 0.4, 0.4], cell: 0.01), on: device)
    try water.fill([WaterFill(shape: .sphere(radius: 0.15), position: [0, 0.2, 0], top: 0.2)])
    let half = 2 / 3 * Double.pi * pow(0.15, 3) * 1000
    XCTAssertEqual(try water.state().litres, half, accuracy: 0.01 * half)
    XCTAssertLessThan(try water.read().positions.map(\.y).max()!, 0.2)
  }

  func testFreeFall() throws {
    let water = try WaterSolver(WaterBox(size: [0.4, 1.6, 0.4], cell: 0.02, closed: .all), on: device)
    try water.fill([WaterFill(shape: .sphere(radius: 0.08), position: [0, 1.4, 0], velocity: [0.2, 0, 0])])
    let before = try water.read().positions.reduce(.zero, +), count = Float(try water.state().particles)
    for _ in 0..<54 { try water.step() }
    let fell = try (water.read().positions.reduce(.zero, +) - before) / count, t = 54 * WaterSolver.tick
    note("fell \(fell.y) m in \(t) s, and went \(fell.x) m")
    XCTAssertEqual(fell.y, -9.81 / 2 * t * t, accuracy: 0.01 * 9.81 * t * t + 0.005)
    XCTAssertEqual(fell.x, 0.2 * t, accuracy: 0.002)
  }

  /// Water that stands a little higher on one side goes to and fro. How long that takes is known from the size of the tank alone: ω² = gk tanh(kh) with k = π/L.
  func testSloshing() throws {
    let long: Float = 0.8, depth: Float = 0.24
    let water = try WaterSolver(WaterBox(size: [long, 0.48, 0.12], cell: 0.01, closed: .all), on: device)
    // A turned box whose upper side leans by 1 in 12.
    let lean = simd_quatf(angle: atan(1 / 12), axis: [0, 0, 1])
    try water.fill([WaterFill(shape: .box(half: [2, 1, 1]), position: [0, depth, 0] - lean.act([0, 1, 0]), rotation: lean)])
    var middles = [Float]()
    for _ in 0..<300 {
      try water.step()
      let p = try water.read().positions
      middles.append(p.reduce(0) { $0 + $1.x } / Float(p.count))
    }
    // From one passing of the middle to the next but one.
    var passes = [Float]()
    for i in 1..<middles.count where middles[i - 1] > 0 && middles[i] <= 0 { passes.append(Float(i) - middles[i] / (middles[i] - middles[i - 1])) }
    let k = Float.pi / long, wanted = 2 * .pi / (9.81 * k * tanh(k * depth)).squareRoot()
    XCTAssertGreaterThanOrEqual(passes.count, 2)
    let found = (passes[passes.count - 1] - passes[0]) / Float(passes.count - 1) * WaterSolver.tick
    note("to and fro in \(found) s, wanted \(wanted) s")
    XCTAssertEqual(found, wanted, accuracy: 0.02 * wanted)
  }

  /// A column of water, twice as high as wide, that falls over the floor (Martin and Moyce 1952, "An Experimental Study of the Collapse of Liquid Columns on a Rigid Horizontal Plane",
  /// table 2: how far its front has got, in widths, and when, the mean of nine records). They could not see when it began to move, so they set all their records to the same time where the
  /// front is at 1.44, and so does this.
  func testDam() throws {
    let measured: [(time: Float, front: Float)] = [(1.19, 1.44), (1.43, 1.67), (1.63, 1.89), (1.83, 2.11), (1.98, 2.33), (2.20, 2.56), (2.32, 2.78), (2.51, 3.00), (2.65, 3.22), (2.83, 3.44), (2.97, 3.67), (3.11, 3.89), (3.33, 4.11)]
    let wide: Float = 0.05715, cell = wide / 32
    let water = try WaterSolver(WaterBox(size: [5 * wide, 2.5 * wide, 8 * cell], cell: cell, closed: .all), on: device), left = water.box.origin
    try water.fill([WaterFill(shape: .box(half: [wide / 2, wide, 1]), position: left + [wide / 2, wide, 0])])
    // Their time: n·t·√(g/a) with n² = 2.
    let unit = (2 * 9.81 / wide).squareRoot(), step = 0.04 / unit
    var fronts: [(time: Float, front: Float)] = [(0, 1)]
    while fronts.last!.front < 4.4, fronts.count < 200 {
      try water.step(step)
      let p = try water.read().positions.map(\.x).sorted()
      fronts.append((fronts.last!.time + 0.04, (p[p.count - 1 - p.count / 2000] - left.x) / wide))
    }
    func when(_ front: Float) -> Float {
      guard let i = fronts.firstIndex(where: { $0.front >= front }), i > 0 else { return .infinity }
      let a = fronts[i - 1], b = fronts[i]
      return a.time + (b.time - a.time) * (front - a.front) / (b.front - a.front)
    }
    let began = when(1.44) - 1.19
    var worst: Float = 0
    for m in measured {
      let time = m.time + began, i = Int(time / 0.04), a = fronts[i], b = fronts[min(i + 1, fronts.count - 1)]
      let front = a.front + (b.front - a.front) * (time - a.time) / 0.04
      worst = max(worst, abs(front / m.front - 1))
      XCTAssertEqual(front, m.front, accuracy: 0.05 * m.front, "at \(m.time)")
    }
    note("the front is within \(worst * 100) % of what was measured, set to their time by \(-began)")
  }

  /// After ten seconds of falling and sloshing it still takes the room it should.
  func testKeepsItsVolume() throws {
    let water = try WaterSolver(WaterBox(size: [0.96, 0.96, 0.48], cell: 0.02, closed: .all), on: device), left = water.box.origin
    try water.fill([WaterFill(shape: .box(half: [0.24, 0.4, 1]), position: left + [0.24, 0.4, 0])])
    let before = try water.state().particles
    var worst: Float = 0
    for t in 1...1200 {
      try water.step()
      // While it falls there is hardly any place that is well under the surface.
      if t % 60 == 0, t >= 240 { worst = try max(worst, abs(fullness(water).mean - 1)) }
    }
    let s = try water.state()
    note("\(s.litres) l, full to within \(worst * 100) %, the middle at \(s.height)")
    XCTAssertEqual(s.particles, before)
    XCTAssertEqual(s.litres, 184.32, accuracy: 0.1)
    XCTAssertLessThan(worst, 0.01)
  }

  // MARK: What floats

  /// A body in the tank for so many steps, as a solver for rigid bodies would move it. Gives how high it was in each of them.
  @discardableResult
  private func float(_ water: WaterSolver, _ body: inout WaterBody, steps: Int) throws -> [Float] {
    let dt = WaterSolver.tick
    return try (0..<steps).map { _ in
      try water.step(dt, WaterInput(bodies: [body]))
      let push = try water.pushes()[0]
      body.obstacle.velocity += push.velocity + [0, -9.81, 0] * dt
      body.obstacle.spin += push.spin
      body.obstacle.position += body.obstacle.velocity * dt
      let w = simd_length(body.obstacle.spin)
      if w > 0 { body.obstacle.rotation = (simd_quatf(angle: w * dt, axis: body.obstacle.spin / w) * body.obstacle.rotation).normalized }
      return body.obstacle.position.y
    }
  }

  func testFloatsAsDeepAsItShould() throws {
    for (density, cell) in [(Float(500), Float(0.04)), (500, 0.02), (250, 0.02), (800, 0.02)] {
      let half = SIMD3<Float>(0.24, 0.1, 0.24), wide: Float = 1.28, depth: Float = 0.4
      let under = 2 * half.y * density / 1000, raised = 4 * half.x * half.z * under / (wide * wide)
      let water = try WaterSolver(WaterBox(size: [wide, 0.8, wide], cell: cell, closed: .all), on: device)
      var crate = WaterBody(AirObstacle(shape: .box(half: half), position: [0, depth + raised + half.y - under, 0], rotation: simd_quatf(angle: 0.3, axis: [0, 1, 0])), density: density)
      try water.fill([WaterFill(shape: .box(half: [2, depth + raised, 2]))], obstacles: [crate.obstacle])
      // Particles come in whole layers, so it is a little more or less water than that.
      let level = try Float(water.state().litres) / 1000 / (wide * wide) + raised, wanted = level + half.y - under
      let heights = try float(water, &crate, steps: 360)
      let mean = heights[120...].reduce(0, +) / 240
      note("\(density) kg/m³ in cells of \(cell): \((level + half.y - mean) / (2 * half.y) * 100) % under water, wanted \(density / 10); upright \(crate.obstacle.rotation.act([0, 1, 0]).y)")
      XCTAssertEqual(mean, wanted, accuracy: 0.02 * 2 * half.y)
      XCTAssertGreaterThan(crate.obstacle.rotation.act([0, 1, 0]).y, 0.995)
    }
  }
  func testSinksAndRises() throws {
    let water = try tank([0.64, 1.28, 0.64], 0.02, depth: 0.96)
    var stone = WaterBody(AirObstacle(shape: .sphere(radius: 0.08), position: [0, 0.6, 0]), density: 2600)
    let fell = try float(water, &stone, steps: 12)
    // It has to move half of its own volume of water along: (ρ - 1000)/(ρ + 500) of g.
    let t = 12 * WaterSolver.tick, slower: Float = 1600 / 3100
    note("a stone of 2600 kg/m³ falls \(0.6 - fell.last!) m in \(t) s, wanted \(slower * 9.81 / 2 * t * (t + WaterSolver.tick)) m")
    XCTAssertEqual(0.6 - fell.last!, slower * 9.81 / 2 * t * (t + WaterSolver.tick), accuracy: 0.1 * slower * 9.81 / 2 * t * t)
    let other = try tank([0.64, 1.28, 0.64], 0.02, depth: 0.96)
    var cork = WaterBody(AirObstacle(shape: .sphere(radius: 0.08), position: [0, 0.4, 0]), density: 200)
    let rose = try float(other, &cork, steps: 240)
    note("a cork of 200 kg/m³ comes up to \(rose.max()!) m and stays at \(rose.last!) m")
    XCTAssertGreaterThan(rose.last!, 0.95)
  }

  // MARK: Where it comes from and goes to

  func testJet() throws {
    let water = try WaterSolver(WaterBox(size: [0.6, 1.2, 0.6], cell: 0.02, closed: .all), on: device)
    let jet = WaterJet(position: [0, 1.1, 0], velocity: [0, -1, 0], radius: 0.02)
    for _ in 0..<120 { try water.step(WaterSolver.tick, WaterInput(jets: [jet])) }
    let s = try water.state(), p = try water.read()
    note("\(s.litres) l in a second out of \(jet.flow * 1000) l/s")
    XCTAssertEqual(Float(s.litres), jet.flow * 1000, accuracy: 0.002)
    // Half a metre below it is as fast as anything that falls so far.
    let passing = p.positions.indices.filter { abs(p.positions[$0].y - 0.6) < 0.05 && abs(p.positions[$0].x) < 0.04 && abs(p.positions[$0].z) < 0.04 }.map { p.velocities[$0].y }
    let fast = passing.reduce(0, +) / Float(max(1, passing.count))
    note("\(passing.count) particles pass at \(fast) m/s")
    XCTAssertEqual(fast, -Float(1 + 2 * 9.81 * 0.5).squareRoot(), accuracy: 0.1)
  }
  func testLeavesThroughOpenSides() throws {
    let water = try tank([0.48, 0.48, 0.48], 0.02, depth: 0.24, closed: .floor)
    let before = try water.state().particles
    for _ in 0..<240 { try water.step() }
    let after = try water.state().particles
    note("\(before) particles, then \(after)")
    XCTAssertLessThan(after, before / 10)
    XCTAssertEqual(try water.read().positions.count, after)
  }
  /// Water that leaves between stones, out of a room after which the grid has a single row of cells. The cells of that row have none beside them, so no water may count as in them:
  /// a kernel would then read past the end of its memory, which an NVIDIA GPU stops for. Metal says so only when asked, with MTL_SHADER_VALIDATION=1.
  func testLeavesPastThingsAtTheLastCell() throws {
    let box = try WaterBox(size: [0.44, 0.44, 0.44], cell: 0.02, closed: .floor)
    XCTAssertEqual(box.grid, box.cells &+ 2)
    let water = try WaterSolver(box, on: device)
    try water.fill([WaterFill(shape: .box(half: [1, 0.2, 1]))])
    let before = try water.state().particles, stones = (0..<12).map { k in
      let a = Float(k) * .pi / 6, r = 0.22 / max(abs(cos(a)), abs(sin(a)))
      return AirObstacle(shape: .sphere(radius: 0.045), position: [r * cos(a), 0.03 + 0.05 * Float(k % 3), r * sin(a)])
    }
    for _ in 0..<240 { try water.step(WaterSolver.tick, WaterInput(obstacles: stones)) }
    let after = try water.state().particles
    note("\(before) particles, then \(after)")
    XCTAssertLessThan(after, before / 5)
    for v in try water.read().velocities { XCTAssertLessThan(simd_length(v), 4) }
  }
  func testStaysOutOfThings() throws {
    let ball = AirObstacle(shape: .sphere(radius: 0.12), position: [0, 0.12, 0]), wall = AirObstacle(shape: .box(half: [0.02, 0.2, 0.4]), position: [0.25, 0.2, 0])
    let water = try WaterSolver(WaterBox(size: [0.8, 0.8, 0.4], cell: 0.02, closed: .all), on: device)
    try water.fill([WaterFill(shape: .box(half: [0.1, 0.3, 1]), position: water.box.origin + [0.1, 0.3, 0])])
    var deepest: Float = 0
    for t in 0..<360 {
      try water.step(WaterSolver.tick, WaterInput(obstacles: [ball, wall]))
      guard t % 20 == 0 else { continue }
      for p in try water.read().positions {
        deepest = min(deepest, ball.shape.distance(p - ball.position), wall.shape.distance(p - wall.position))
      }
    }
    note("at most \(-deepest * 1000) mm inside of something")
    // A quarter of a cell, at the corners of the wall, which cells do not show as sharp as they are.
    XCTAssertGreaterThan(deepest, -0.005)
  }
  /// A paddle through still water pushes it along.
  func testThingsThatMoveTakeItAlong() throws {
    let water = try tank([1.28, 0.48, 0.32], 0.02, depth: 0.24)
    var paddle = AirObstacle(shape: .box(half: [0.02, 0.3, 0.3]), position: [-0.4, 0.2, 0], velocity: [0.5, 0, 0])
    for _ in 0..<60 {
      try water.step(WaterSolver.tick, WaterInput(obstacles: [paddle]))
      paddle.position += paddle.velocity * WaterSolver.tick
    }
    let p = try water.read(), near = p.positions.indices.filter { p.positions[$0].x > paddle.position.x && p.positions[$0].x < paddle.position.x + 0.1 }
    let fast = near.map { p.velocities[$0].x }.reduce(0, +) / Float(near.count), behind = p.positions.filter { $0.x < paddle.position.x }.count
    note("it goes \(fast) m/s before a paddle with 0.5 m/s, and \(behind) of \(p.positions.count) particles are behind it")
    XCTAssertEqual(fast, 0.5, accuracy: 0.1)
    // As many as were there when it began: none has got through.
    XCTAssertEqual(Float(behind) / Float(p.positions.count), 0.24 / 1.28, accuracy: 0.03)
  }

  // MARK: The same again

  private func scene(_ late: Bool, _ steps: Int, _ water: WaterSolver) throws {
    let jet = WaterJet(position: [0.2, 0.8, 0], velocity: [0, -2, 0], radius: 0.04), ball = WaterBody(AirObstacle(shape: .sphere(radius: 0.1), position: [0.3, 0.2, 0]), density: 300)
    for t in 0..<steps {
      try water.step(WaterSolver.tick, WaterInput(jets: [jet], obstacles: [AirObstacle(shape: .box(half: [0.1, 0.1, 0.1]), position: [-0.2, 0.1, 0])], bodies: [ball]))
      if late, t % 7 == 0 { try water.finish() }
    }
  }
  private func room() throws -> WaterSolver {
    let water = try WaterSolver(WaterBox(size: [0.96, 0.96, 0.48], cell: 0.03, closed: .floor), on: device)
    try water.fill([WaterFill(shape: .box(half: [0.2, 0.4, 1]), position: water.box.origin + [0.2, 0.4, 0])])
    return water
  }
  func testSameStepsGiveTheSame() throws {
    let a = try room(), b = try room()
    // Taking times changes nothing either.
    b.measuresPasses = true
    try scene(false, 150, a)
    try scene(true, 150, b)
    let one = try a.read(), two = try b.read()
    XCTAssertGreaterThan(one.numbers.count, 500)
    XCTAssertEqual(one, two)
  }
  func testGoesBack() throws {
    let water = try room()
    try scene(false, 60, water)
    let kept = try water.save()
    try scene(false, 60, water)
    let one = try water.read(), first = try water.picture().read()
    try water.restore(kept)
    try scene(false, 60, water)
    let two = try water.read(), second = try water.picture().read()
    XCTAssertEqual(one, two)
    XCTAssertEqual(first.map(\.position), second.map(\.position))
    // A picture is as exact as it says: 1/2048 of a cell.
    let byHeight = first.map(\.position.y).sorted(), wanted = one.positions.map(\.y).sorted()
    XCTAssertEqual(byHeight.count, wanted.count)
    XCTAssertLessThan(zip(byHeight, wanted).map { abs($0 - $1) }.max()!, 0.03 / 2048 * 1.01)
    XCTAssertGreaterThan(kept.bytes, 0)
  }
  func testNothingCostsNothing() throws {
    let water = try WaterSolver(WaterBox(size: [1, 1, 1], cell: 0.05), on: device)
    for _ in 0..<10 { try water.step() }
    XCTAssertEqual(water.pieces.sent, 1)
    XCTAssertEqual(try water.state().particles, 0)
    XCTAssertEqual(try water.picture().count, 0)
    XCTAssertThrowsError(try WaterBox(size: [100, 100, 100], cell: 0.1))
  }
}
