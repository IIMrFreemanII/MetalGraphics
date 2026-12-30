#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// The air solver against results that physics gives without it.
final class AirSolverTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }

  // MARK: Helpers

  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  private func run(_ solver: AirSolver, _ count: Int, weather: AirWeather = AirWeather(), sources: [AirSource] = [],
                   obstacles: [AirObstacle] = []) throws {
    for _ in 0..<count { try solver.step(weather: weather, sources: sources, obstacles: obstacles) }
  }

  private func middle(_ box: AirBox, _ x: Int, _ y: Int, _ z: Int) -> SIMD3<Float> {
    box.origin + box.cell * (SIMD3<Float>(Float(x), Float(y), Float(z)) + 0.5)
  }

  private func forEachCell(_ box: AirBox, _ body: (_ x: Int, _ y: Int, _ z: Int) -> Void) {
    for z in 0..<box.cells.z {
      for y in 0..<box.cells.y {
        for x in 0..<box.cells.x { body(x, y, z) }
      }
    }
  }

  /// The middle of the smoke, weighted by how much there is.
  private func smokeCentre(_ box: AirBox, _ cells: AirSolver.Cells) -> SIMD3<Double> {
    var sum = SIMD3<Double>.zero, weight = 0.0
    forEachCell(box) { x, y, z in
      let smoke = Double(cells.smoke[cells.index(x, y, z)])
      guard smoke != 0 else { return }
      sum += smoke * SIMD3<Double>(middle(box, x, y, z))
      weight += smoke
    }
    return weight > 0 ? sum / weight : SIMD3<Double>(repeating: .nan)
  }

  private func assertSameBits(_ a: AirSolver.Cells, _ b: AirSolver.Cells, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.smoke.count, b.smoke.count, what, file: file, line: line)
    let smoke = zip(a.smoke, b.smoke).filter { $0.bitPattern != $1.bitPattern }.count
    let warmth = zip(a.warmth, b.warmth).filter { $0.bitPattern != $1.bitPattern }.count
    let speed = zip(a.speed, b.speed).filter { p, q in
      p.x.bitPattern != q.x.bitPattern || p.y.bitPattern != q.y.bitPattern || p.z.bitPattern != q.z.bitPattern
    }.count
    XCTAssertEqual([smoke, warmth, speed], [0, 0, 0], "\(what): cells that differ in smoke, warmth, speed", file: file, line: line)
  }

  // MARK: Tests

  func testStillAirAboveAFloorStaysExactlyStill() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    XCTAssertEqual(box.cells, [64, 64, 64])
    let solver = try AirSolver(box, on: device, all: true)
    try run(solver, 1200)
    let state = try solver.state()
    note("motion \(state.motion) J, fastest \(state.fastest) m/s")
    XCTAssertEqual(Double(state.motion), 0, "motion \(state.motion) J")
    XCTAssertEqual(Double(state.fastest), 0, "fastest \(state.fastest) m/s")
    XCTAssertTrue(try solver.read().speed.allSatisfy { $0 == .zero })
  }

  func testTaylorGreenEddiesKeepTheirEnergyForASecond() throws {
    let box = try AirBox(size: [1, 1, 1], cell: 1.0 / 128, closed: .all)
    XCTAssertEqual(box.cells, [128, 128, 128])
    var cells = AirSolver.Cells(box.cells)
    let h = box.cell, turn = 2 * Float.pi
    forEachCell(box) { x, y, z in
      let low = SIMD2<Float>(Float(x), Float(y)) * h, mid = low + h / 2
      cells.speed[cells.index(x, y, z)] = [sin(turn * low.x) * cos(turn * mid.y), -cos(turn * mid.x) * sin(turn * low.y), 0]
    }
    func energy(_ c: AirSolver.Cells) -> Double {
      c.speed.reduce(0.0) { $0 + Double(simd_length_squared($1)) } * 0.5 * 1.2 * pow(Double(h), 3)
    }
    XCTAssertEqual(energy(cells), 0.3, accuracy: 0.0003)
    let solver = try AirSolver(box, on: device, all: true)
    try solver.fill(cells)
    // The state before the first step is only noted: nothing says that it counts what was filled in.
    let start = Double(try solver.state().motion), filled = energy(try solver.read())
    note("just after fill: state \(start) J, from read() \(filled) J")
    XCTAssertEqual(filled, 0.3, accuracy: 0.003, "energy from read() just after fill \(filled) J")
    try run(solver, 120)
    let reported = Double(try solver.state().motion), counted = energy(try solver.read())
    note("energy at start \(start) J, after 1 s: state \(reported) J, from read() \(counted) J, exact 0.3 J")
    XCTAssertEqual(reported, 0.3, accuracy: 0.015, "state().motion after 1 s \(reported) J")
    XCTAssertEqual(counted, 0.3, accuracy: 0.015, "energy from read() after 1 s \(counted) J")
  }

  func testSmokeAndHeatAreKeptInACalmClosedBox() throws {
    try smokeAndHeatAreKept(AirWeather(), "calm")
  }

  func testSmokeAndHeatAreKeptInAStirredClosedBox() throws {
    try smokeAndHeatAreKept(AirWeather(turbulence: 3, swirl: 5), "turbulence 3, swirl 5")
  }

  private func smokeAndHeatAreKept(_ weather: AirWeather, _ what: String) throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64, closed: .all)
    let solver = try AirSolver(box, on: device)
    let source = AirSource(shape: .sphere(radius: 0.15), position: [0, 0.4, 0], smoke: 1, heat: 2)
    try run(solver, 240, weather: weather, sources: [source])
    let came = try solver.state()
    try run(solver, 1200, weather: weather)
    let left = try solver.state()
    note("\(what): came \(came.smoke) g, \(came.heat) kJ; 10 s later \(left.smoke) g, \(left.heat) kJ")
    XCTAssertEqual(Double(came.smoke), 2, accuracy: 0.01, "\(what): smoke that came \(came.smoke) g")
    XCTAssertEqual(Double(came.heat), 4, accuracy: 0.02, "\(what): heat that came \(came.heat) kJ")
    XCTAssertEqual(Double(left.smoke), Double(came.smoke), accuracy: 0.02, "\(what): smoke after 10 s \(left.smoke) g")
    XCTAssertEqual(Double(left.heat), Double(came.heat), accuracy: 0.04, "\(what): heat after 10 s \(left.heat) kJ")
  }

  private let besideABall = (
    source: AirSource(shape: .sphere(radius: 0.15), position: [-0.3, 0.3, 0], smoke: 0.5, heat: 5),
    ball: AirObstacle(shape: .sphere(radius: 0.25), position: [0.1, 0.55, 0]),
    weather: AirWeather(wind: [0.5, 0, 0], turbulence: 1.5))

  func testAirStaysSqueezedBelowAFifthOfAPercentWithAllBlocks() throws {
    for count in [64, 128] {
      let box = try AirBox(size: [2, 2, 2], cell: 2 / Float(count))
      let solver = try AirSolver(box, on: device, all: true)
      try run(solver, 60, weather: besideABall.weather, sources: [besideABall.source], obstacles: [besideABall.ball])
      let state = try solver.state()
      note("\(count) cells, all blocks, step 60: squeezed \(state.squeezed)")
      XCTAssertLessThan(Double(state.squeezed), 0.002, "\(count) cells: squeezed \(state.squeezed)")
    }
  }

  func testAirStaysSqueezedBelowAFifthOfAPercentWithUsedBlocks() throws {
    for count in [64, 128] {
      let box = try AirBox(size: [2, 2, 2], cell: 2 / Float(count))
      let solver = try AirSolver(box, on: device)
      var measured: [String] = []
      for step in 1...60 {
        try run(solver, 1, weather: besideABall.weather, sources: [besideABall.source], obstacles: [besideABall.ball])
        guard step.isMultiple(of: 10) else { continue }
        let state = try solver.state()
        measured.append("\(step): \(state.squeezed) (\(state.used)/\(state.cells))")
        XCTAssertLessThan(Double(state.squeezed), 0.002, "\(count) cells, step \(step): squeezed \(state.squeezed)")
      }
      note("\(count) cells, used blocks, step: squeezed (used cells) \(measured.joined(separator: ", "))")
    }
  }

  func testNoSmokeIsInsideABallThatMovesThroughAPlume() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    let solver = try AirSolver(box, on: device)
    let source = AirSource(shape: .sphere(radius: 0.15), position: [0, 0.25, 0], smoke: 1, heat: 3)
    let radius: Float = 0.25
    func ball(_ step: Int) -> AirObstacle {
      let time = Float(step) * AirSolver.tick, rate = 2 * Float.pi / 1.5
      return AirObstacle(shape: .sphere(radius: radius), position: [0.5 * sin(rate * time), 0.9, 0], velocity: [0.5 * rate * cos(rate * time), 0, 0])
    }
    var worst: Float = 0, inside = 0, around: Float = 0
    for step in 1...360 {
      try run(solver, 1, sources: [source], obstacles: [ball(step)])
      guard step.isMultiple(of: 9) else { continue }
      let cells = try solver.read(), centre = ball(step).position
      forEachCell(box) { x, y, z in
        let far = simd_distance(middle(box, x, y, z), centre), smoke = cells.smoke[cells.index(x, y, z)]
        if far < radius - box.cell {
          if smoke != 0 { inside += 1 }
          worst = max(worst, abs(smoke))
        } else if far > radius, far < radius + 2 * box.cell {
          around = max(around, smoke)
        }
      }
    }
    note("cells with smoke deep inside the ball \(inside), most \(worst) g/m³; most just around it \(around) g/m³")
    XCTAssertGreaterThan(around, 0.01, "the plume never reached the ball")
    XCTAssertEqual(inside, 0, "cells with smoke deep inside the ball, the densest \(worst) g/m³")
  }

  func testUsedBlocksAgreeWithTheFullBox() throws {
    let box = try AirBox(size: [6, 4, 4], cell: 4.0 / 96)
    let source = AirSource(shape: .sphere(radius: 0.2), position: [-1.5, 0.4, 0], smoke: 0.5, heat: 3)
    let weather = AirWeather(wind: [0.5, 0, 0], cooling: 0.2)
    let full = try AirSolver(box, on: device, all: true), used = try AirSolver(box, on: device)
    try run(full, 300, weather: weather, sources: [source])
    try run(used, 300, weather: weather, sources: [source])
    let a = try full.state(), b = try used.state()
    let exact = try full.read().smoke, saved = try used.read().smoke
    let difference = zip(exact, saved).reduce(0.0) { $0 + Double(abs($1.0 - $1.1)) } / exact.reduce(0.0) { $0 + Double($1) }
    let part = Double(b.used) / Double(b.cells)
    note("used \(b.used)/\(b.cells) = \(part), difference of smoke \(difference); full/used: smoke \(a.smoke)/\(b.smoke) g, "
      + "heat \(a.heat)/\(b.heat) kJ, motion \(a.motion)/\(b.motion) J, full \(a.isFull) used \(b.isFull)")
    XCTAssertLessThan(part, 0.5, "used \(b.used) of \(b.cells) cells")
    XCTAssertLessThan(difference, 0.01, "difference of smoke \(difference) of all smoke")
    XCTAssertEqual(Double(b.smoke), Double(a.smoke), accuracy: 0.01 * Double(a.smoke), "smoke \(b.smoke) g, full box \(a.smoke) g")
    XCTAssertEqual(Double(b.heat), Double(a.heat), accuracy: 0.01 * Double(a.heat), "heat \(b.heat) kJ, full box \(a.heat) kJ")
    XCTAssertEqual(Double(b.motion), Double(a.motion), accuracy: 0.01 * Double(a.motion), "motion \(b.motion) J, full box \(a.motion) J")
  }

  private func stirred(_ box: AirBox, all: Bool, sparse: Bool?) throws -> AirSolver.Cells {
    let solver = try AirSolver(box, on: device, all: all, sparse: sparse)
    let weather = AirWeather(wind: [0.4, 0, 0.1], gusts: 0.7, turbulence: 2, swirl: 4, cooling: 0.1, fading: 0.1)
    let source = AirSource(shape: .sphere(radius: 0.15), position: [-0.4, 0.3, 0], smoke: 1, heat: 3, uneven: 0.8)
    let ball = AirObstacle(shape: .sphere(radius: 0.2), position: [0, 0.6, 0], spin: [0, 3, 0])
    try run(solver, 60, weather: weather, sources: [source], obstacles: [ball])
    let cells = try solver.read()
    XCTAssertGreaterThan(cells.smoke.max() ?? 0, 0)
    return cells
  }

  func testTheSameStepsGiveTheSameBits() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    for all in [false, true] {
      assertSameBits(try stirred(box, all: all, sparse: nil), try stirred(box, all: all, sparse: nil), "all \(all), twice")
    }
    if CellStore.hasTiles(device) { assertSameBits(try stirred(box, all: true, sparse: true), try stirred(box, all: true, sparse: false), "sparse against dense") }
  }

  /// However uneven it is, a source gives as much as it says: over a while, and in every tenth of a second.
  func testAnUnevenSourceGivesWhatItSays() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64, closed: .all)
    for shape in [AirShape.sphere(radius: 0.15), .box(half: [0.3, 0.1, 0.2])] {
      let solver = try AirSolver(box, on: device), source = AirSource(shape: shape, position: [0.13, 0.51, -0.07], smoke: 0.4, heat: 1, uneven: 1)
      var before = 0.0, worst = 0.0
      for _ in 0..<10 {
        try run(solver, 12, sources: [source])
        let now = try solver.state().smoke
        worst = max(worst, abs(now - before - 0.04) / 0.04)
        before = now
      }
      note("\(shape): \(before) g of 0.4 g after a second, at worst \(100 * worst)% off in a tenth of it")
      XCTAssertEqual(before, 0.4, accuracy: 0.004)
      XCTAssertLessThan(worst, 0.03)
    }
  }

  /// The times of the passes go into something that the system has only a few of. Many effects at once must not need it.
  func testManySolversWorkAtOnceAndEachCanBeTimed() throws {
    let box = try AirBox(size: [1, 1, 1], cell: 1.0 / 32), source = AirSource(shape: .sphere(radius: 0.15), position: [0, 0.3, 0], smoke: 1, heat: 3)
    let solvers = try (0..<100).map { _ in try AirSolver(box, on: device) }
    for solver in solvers { try run(solver, 2, sources: [source]) }
    XCTAssertTrue(try solvers.allSatisfy { try $0.state().smoke > 0 })
    XCTAssertEqual(try solvers[0].state().passes, [:])
    solvers[0].measuresPasses = true
    try run(solvers[0], 2, sources: [source])
    XCTAssertEqual(Set(try solvers[0].state().passes.keys), ["skin", "move speed", "move smoke", "push", "pressure", "measure"])
  }

  func testCoolingAndFadingTakeAnExponentialPart() throws {
    let box = try AirBox(size: [1, 1, 1], cell: 1.0 / 32, closed: .all)
    var cells = AirSolver.Cells(box.cells)
    var smoke = 0.0, warmth = 0.0
    forEachCell(box) { x, y, z in
      let part = max(0, 1 - simd_length_squared(middle(box, x, y, z) - [0, 0.4, 0]) / (0.25 * 0.25))
      cells.smoke[cells.index(x, y, z)] = 2 * part
      cells.warmth[cells.index(x, y, z)] = 10 * part
      smoke += Double(2 * part)
      warmth += Double(10 * part)
    }
    let volume = pow(Double(box.cell), 3)
    let grams = smoke * volume, kilojoules = warmth * volume * 1.206
    for (cooling, fading) in [(Float(0.3), Float(0.2)), (0.02, 0.02)] {
      let solver = try AirSolver(box, on: device)
      try solver.fill(cells)
      try run(solver, 360, weather: AirWeather(cooling: cooling, fading: fading))
      let state = try solver.state()
      let heat = kilojoules * exp(-3 * Double(cooling)), left = grams * exp(-3 * Double(fading))
      note("cooling \(cooling), fading \(fading): heat \(state.heat) kJ (exact \(heat)), smoke \(state.smoke) g (exact \(left))")
      XCTAssertEqual(Double(state.heat), heat, accuracy: 0.01 * heat, "cooling \(cooling): heat \(state.heat) kJ, exact \(heat)")
      XCTAssertEqual(Double(state.smoke), left, accuracy: 0.01 * left, "fading \(fading): smoke \(state.smoke) g, exact \(left)")
    }
  }

  private let plumeFoot = SIMD3<Float>(-0.4, 0.2, 0)

  private func plume(heat: Float, wind: Float) throws -> SIMD3<Double> {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    let solver = try AirSolver(box, on: device)
    let source = AirSource(shape: .sphere(radius: 0.15), position: plumeFoot, smoke: 0.5, heat: heat)
    try run(solver, 120, weather: AirWeather(wind: [wind, 0, 0]), sources: [source])
    return smokeCentre(box, try solver.read())
  }

  func testAWarmPlumeRisesFasterWithMoreHeatAndLeansDownwind() throws {
    let weak = try plume(heat: 1, wind: 0), strong = try plume(heat: 4, wind: 0)
    let breeze = try plume(heat: 1, wind: 0.2), wind = try plume(heat: 1, wind: 0.5)
    note("middle of smoke: 1 kW \(weak), 4 kW \(strong), 0.2 m/s \(breeze), 0.5 m/s \(wind)")
    XCTAssertGreaterThan(weak.y, Double(plumeFoot.y) + 0.1, "height with 1 kW \(weak.y) m")
    XCTAssertGreaterThan(strong.y, weak.y + 0.05, "height with 4 kW \(strong.y) m, with 1 kW \(weak.y) m")
    XCTAssertEqual(weak.x, Double(plumeFoot.x), accuracy: 0.05, "without wind the middle is at x \(weak.x) m")
    XCTAssertGreaterThan(breeze.x, weak.x + 0.05, "x in 0.2 m/s \(breeze.x) m, calm \(weak.x) m")
    XCTAssertGreaterThan(wind.x, breeze.x + 0.05, "x in 0.5 m/s \(wind.x) m, in 0.2 m/s \(breeze.x) m")
    let lean = { (c: SIMD3<Double>) in (c.x - Double(self.plumeFoot.x)) / (c.y - Double(self.plumeFoot.y)) }
    XCTAssertGreaterThan(lean(wind), lean(breeze), "lean in 0.5 m/s \(lean(wind)), in 0.2 m/s \(lean(breeze))")
  }

  func testAnEvenWindCarriesAPuffAndOutThroughAnOpenSide() throws {
    for direction in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, -1)] {
      let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64, closed: [])
      let start = SIMD3<Float>(0, 1, 0) - 0.5 * direction
      var cells = AirSolver.Cells(box.cells)
      var filled = 0.0
      forEachCell(box) { x, y, z in
        let smoke = max(0, 1 - simd_length_squared(middle(box, x, y, z) - start) / (0.25 * 0.25))
        cells.smoke[cells.index(x, y, z)] = smoke
        filled += Double(smoke)
      }
      let solver = try AirSolver(box, on: device)
      try solver.fill(cells)
      let before = smokeCentre(box, cells), came = filled * pow(Double(box.cell), 3)
      let weather = AirWeather(wind: direction)
      try run(solver, 120, weather: weather)
      let moved = smokeCentre(box, try solver.read()) - before
      let error = simd_distance(moved, SIMD3<Double>(direction))
      note("wind \(direction): moved \(moved) m, off by \(error) m (half a cell is \(box.cell / 2) m)")
      XCTAssertLessThanOrEqual(error, Double(box.cell) / 2, "wind \(direction): the puff moved \(moved) m")
      try run(solver, 240, weather: weather)
      let left = Double(try solver.state().smoke)
      note("wind \(direction): \(left) g of \(came) g left after 3 s")
      XCTAssertLessThan(left, came * 0.001, "wind \(direction): \(left) g of \(came) g left")
    }
  }

  /// By the time that anybody has looked, four steps on, smoke is past the block next to its own.
  func testAStormCarriesSmokeElevenCellsInAStep() throws {
    let box = try AirBox(size: [2.56, 0.32, 0.32], cell: 0.01, closed: [])
    for (speed, parts) in [(Float(13), 1), (-13, 1), (30, 3)] {
      let solver = try AirSolver(box, on: device), steps = Int(1.7 * 120 / abs(speed)), begin: Float = speed > 0 ? -1.1 : 1.1
      try run(solver, steps, weather: AirWeather(wind: [speed, 0, 0]), sources: [AirSource(shape: .sphere(radius: 0.06), position: [begin, 0.16, 0], smoke: 1)])
      let middle = smokeCentre(box, try solver.read()).x - Double(begin), left = Double(try solver.state().smoke), came = Double(steps) / 120
      // What came in the first step has gone all the way, what came in the last one is still there.
      let far = Double(speed) * (Double(steps) - 1 / Double(parts)) / 240
      note("\(speed) m/s, \(solver.parts) steps a tick: its middle has moved \(middle) m of \(far), \(left) g of \(came) g are there")
      XCTAssertEqual(solver.parts, parts, "\(speed) m/s")
      XCTAssertEqual(middle, far, accuracy: 0.01, "\(speed) m/s")
      XCTAssertEqual(left, came, accuracy: 0.01 * came, "\(speed) m/s: the smoke that came in")
    }
  }

  func testASourceWithSpeedBlowsSideways() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    var centres: [Double] = []
    for speed in [SIMD3<Float>.zero, [2, 0, 0]] {
      let solver = try AirSolver(box, on: device)
      let source = AirSource(shape: .sphere(radius: 0.15), position: [-0.4, 1, 0], smoke: 1, speed: speed)
      try run(solver, 120, sources: [source])
      centres.append(smokeCentre(box, try solver.read()).x)
    }
    note("middle of smoke x: still \(centres[0]) m, blown \(centres[1]) m")
    XCTAssertEqual(centres[0], -0.4, accuracy: 0.03, "still source: x \(centres[0]) m")
    XCTAssertGreaterThan(centres[1], centres[0] + 0.2, "blown source: x \(centres[1]) m")
  }

  func testASpinningBallDragsAirAround() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    let solver = try AirSolver(box, on: device, all: true)
    let centre = SIMD3<Float>(0, 1, 0)
    try run(solver, 60, obstacles: [AirObstacle(shape: .sphere(radius: 0.3), position: centre, spin: [0, 10, 0])])
    let motion = Double(try solver.state().motion), cells = try solver.read()
    var turning = 0.0
    forEachCell(box) { x, y, z in
      let out = middle(box, x, y, z) - centre
      guard simd_length(out) > 0.3 + box.cell, simd_length(out) < 0.45 else { return }
      turning += Double(simd_cross(out, cells.speed[cells.index(x, y, z)]).y)
    }
    note("spinning ball: motion \(motion) J, turning around y just outside it \(turning)")
    XCTAssertGreaterThan(motion, 0, "a spinning ball left the air still")
    XCTAssertGreaterThan(turning, 0, "the air around does not turn with the ball")
  }

  func testAMovingBallDragsAirAlong() throws {
    let box = try AirBox(size: [2, 2, 2], cell: 2.0 / 64)
    let solver = try AirSolver(box, on: device, all: true)
    var centre = SIMD3<Float>(-0.4, 1, 0)
    for _ in 0..<60 {
      centre.x += AirSolver.tick
      try run(solver, 1, obstacles: [AirObstacle(shape: .sphere(radius: 0.25), position: centre, velocity: [1, 0, 0])])
    }
    let motion = Double(try solver.state().motion), cells = try solver.read()
    var along = 0.0, count = 0
    forEachCell(box) { x, y, z in
      let out = middle(box, x, y, z) - centre
      // In front of the ball, on its way.
      guard out.x > 0.25 + box.cell, out.x < 0.35, simd_length(SIMD2(out.y, out.z)) < 0.1 else { return }
      along += Double(cells.speed[cells.index(x, y, z)].x)
      count += 1
    }
    note("moving ball: motion \(motion) J, mean speed in front of it \(along / Double(count)) m/s")
    XCTAssertGreaterThan(motion, 0, "a moving ball left the air still")
    XCTAssertGreaterThan(along / Double(count), 0.1, "speed in front of the ball \(along / Double(count)) m/s")
  }

  func testRefusesWhatItCannotDo() throws {
    let box = try AirBox(size: [1, 1, 1], cell: 1.0 / 32)
    let solver = try AirSolver(box, on: device)
    let source = AirSource(shape: .sphere(radius: 0.1), position: [0, 0.5, 0], smoke: 0.1)
    let obstacle = AirObstacle(shape: .sphere(radius: 0.1), position: [0, 0.5, 0])
    func refuses(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
      XCTAssertThrowsError(try body(), what, file: file, line: line) { XCTAssertTrue($0 is EffectError, "\(what): \($0)", file: file, line: line) }
    }
    refuses("33 sources") { try solver.step(sources: Array(repeating: source, count: 33)) }
    refuses("33 obstacles") { try solver.step(obstacles: Array(repeating: obstacle, count: 33)) }
    refuses("a step of 0") { try solver.step(0) }
    refuses("a step of 0.2 s") { try solver.step(0.2) }
    refuses("a box of more than 256 million cells") { _ = try AirBox(size: [10, 10, 10], cell: 0.01) }
    refuses("cells below 1 mm") { _ = try AirBox(size: [0.1, 0.1, 0.1], cell: 0.0005) }
    XCTAssertNoThrow(try solver.step(sources: Array(repeating: source, count: 32), obstacles: Array(repeating: obstacle, count: 32)))
    refuses("fill after a step") { try solver.fill(AirSolver.Cells(box.cells)) }
  }

  func testALargeBoxTakesMemoryOnlyForWhatItUses() throws {
    try XCTSkipUnless(CellStore.hasTiles(device), "This GPU has no textures in tiles.")
    let box = try AirBox(size: [12, 8, 12], cell: 0.04)
    let all = box.cells.x * box.cells.y * box.cells.z
    XCTAssertGreaterThan(all, 4_000_000)
    let solver = try AirSolver(box, on: device)
    try run(solver, 30, sources: [AirSource(shape: .sphere(radius: 0.2), position: [0, 0.4, 0], smoke: 0.5, heat: 3)])
    let state = try solver.state()
    let part = Double(state.bytes) / (40 * Double(all))
    note("\(state.bytes) bytes, \(part) of 40 bytes for each of \(all) cells; smoke \(state.smoke) g, used \(state.used), full \(state.isFull)")
    XCTAssertEqual(Double(state.smoke), 0.125, accuracy: 0.00125, "smoke \(state.smoke) g")
    XCTAssertLessThan(part, 1.0 / 3, "\(state.bytes) bytes, \(part) of the dense size")
  }

  /// Whatever else is done with it before that finds still air, and leaves no trace.
  func testABoxTakesItsMemoryWithItsFirstStep() throws {
    let box = try AirBox(size: [3, 3, 4], cell: 1.0 / 32), all = 40 * box.cells.x * box.cells.y * box.cells.z
    let puff = AirSource(shape: .sphere(radius: 0.2), position: [0, 0.4, 0], smoke: 0.5, heat: 3)
    let solver = try AirSolver(box, on: device, sparse: false), start = try solver.save()
    try solver.restore(start)
    XCTAssertEqual(try solver.volume(moves: true).count, 0)
    XCTAssertEqual(try solver.sample([[0, 1, 0]]), [AirSolver.Sample()])
    let still = try solver.read()
    XCTAssertEqual(still.smoke.count, all / 40)
    for (what, cells) in [("smoke", still.smoke), ("warmth", still.warmth), ("fuel", still.fuel)] { XCTAssertTrue(cells.allSatisfy { $0 == 0 }, what) }
    XCTAssertTrue(still.speed.allSatisfy { $0 == .zero })
    XCTAssertLessThan(try solver.state().bytes, all / 100, "nothing has happened in it yet")

    try run(solver, 30, sources: [puff])
    XCTAssertGreaterThanOrEqual(try solver.state().bytes, all)
    let straight = try AirSolver(box, on: device, sparse: false)
    try run(straight, 30, sources: [puff])
    assertSameBits(try solver.read(), try straight.read(), "looked at before its first step")
    // One that has done nothing yet can take over all the same, and one may be moved before its first step.
    let kept = try solver.save(), other = try AirSolver(box, on: device, sparse: false), moved = try AirSolver(box, on: device, sparse: false)
    try solver.finish()
    try other.restore(kept)
    assertSameBits(try other.read(), try straight.read(), "from where another one was")
    try moved.follow([4, 0, 0])
    XCTAssertGreaterThan(moved.box.origin.x, box.origin.x)
    XCTAssertLessThan(try moved.state().bytes, all / 100)
    try run(moved, 2, sources: [AirSource(shape: .sphere(radius: 0.2), position: [4, 0.4, 0], smoke: 0.5)])
    XCTAssertGreaterThan(try moved.state().smoke, 0)
  }
}
