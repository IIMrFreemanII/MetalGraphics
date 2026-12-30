#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// Air in a room that goes along with a car, dust that sinks in it, and what it costs while nothing smokes.
final class AirFollowTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }
  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  /// Smoke behind a block that drives along x at 6 m/s.
  private func input(_ tick: Int, follows: Bool = true) -> AirInput {
    let x = Float(tick) / 20
    let source = AirSource(shape: .sphere(radius: 0.15), position: [x - 0.6, 0.2, 0], smoke: 2, heat: 1, speed: [3, 0.5, 0], uneven: 0.5)
    let car = AirObstacle(shape: .box(half: [0.4, 0.2, 0.3]), position: [x, 0.3, 0], velocity: [6, 0, 0])
    var input = AirInput(weather: AirWeather(wind: [0, 0, 0.3], turbulence: 1, swirl: 2), sources: [source], obstacles: [car])
    if follows { input.follows = [x, 0, 0] }
    return input
  }
  private func step(_ air: AirSolver, _ tick: Int, follows: Bool = true) throws {
    let next = input(tick, follows: follows)
    if let place = next.follows { try air.follow(place) }
    try air.step(weather: next.weather, sources: next.sources, obstacles: next.obstacles)
  }
  /// Grams, their middle, and how far they are spread along each axis, from a place along x on.
  private func cloud(_ air: AirSolver, from left: Float = -.infinity) throws -> (grams: Float, middle: SIMD3<Float>, wide: SIMD3<Float>) {
    let cells = try air.read(), box = air.box, volume = box.cell * box.cell * box.cell
    var all: Float = 0, middle = SIMD3<Float>.zero, wide = middle
    for pass in 0..<2 {
      var i = 0
      for z in 0..<box.cells.z {
        for y in 0..<box.cells.y {
          for x in 0..<box.cells.x {
            let much = cells.smoke[i] * volume, at = box.origin + box.cell * (SIMD3<Float>(SIMD3(x, y, z)) + 0.5)
            if much > 0, at.x > left { if pass == 0 { (all, middle) = (all + much, middle + much * at) } else { wide += much * (at - middle) * (at - middle) } }
            i += 1
          }
        }
      }
      if pass == 0 { middle /= max(all, 1e-9) }
    }
    return (all, middle, SIMD3((wide.x / all).squareRoot(), (wide.y / all).squareRoot(), (wide.z / all).squareRoot()))
  }

  func testARoomThatGoesAlongHoldsTheSameSmoke() throws {
    for sparse in [false, true] {
      try XCTSkipUnless(!sparse || CellStore.hasTiles(device), "This GPU has no textures in tiles.")
      let cell: Float = 1.0 / 16, small = try AirSolver(AirBox(size: [10, 4, 6], cell: cell), on: device, sparse: sparse)
      let large = try AirSolver(AirBox(middle: [4, 0], size: [18, 4, 6], cell: cell), on: device, sparse: sparse)
      for tick in 1...150 {
        try step(small, tick)
        try step(large, tick, follows: false)
      }
      XCTAssertEqual(small.box.start, try AirBox(size: [10, 4, 6], cell: cell).origin)
      XCTAssertEqual(small.box.moves.y, 0, "it stays on its floor")
      XCTAssertGreaterThanOrEqual(small.box.moves.x, 2)
      // What was left behind is not in the room any more.
      let a = try cloud(small, from: 3.5), b = try cloud(large, from: 3.5)
      note("\(sparse ? "sparse" : "whole"): \(a) against \(b), moved by \(small.box.moves)")
      XCTAssertGreaterThan(a.grams, 2)
      XCTAssertEqual(a.grams, b.grams, accuracy: 0.03)
      XCTAssertLessThan(simd_distance(a.middle, b.middle), 0.12)
      XCTAssertLessThan(simd_distance(a.wide, b.wide), 0.12)
    }
  }

  func testKeptAirGoesOnInARoomThatMoved() throws {
    for sparse in [false, true] {
      try XCTSkipUnless(!sparse || CellStore.hasTiles(device), "This GPU has no textures in tiles.")
      let box = try AirBox(size: [10, 4, 6], cell: 1.0 / 16), air = try AirSolver(box, on: device, sparse: sparse)
      let start = try air.save()
      for tick in 1...90 { try step(air, tick) }
      let kept = try air.save(), there = air.box
      for tick in 91...170 { try step(air, tick) }
      let end = try air.read(), last = air.box
      XCTAssertNotEqual(there, last)
      try air.restore(kept)
      XCTAssertEqual(air.box, there)
      for tick in 91...170 { try step(air, tick) }
      XCTAssertEqual(air.box, last)
      XCTAssertEqual(try air.read().smoke, end.smoke)
      XCTAssertEqual(try air.read().speed, end.speed)
      try air.restore(start)
      XCTAssertEqual(air.box, box)
      for tick in 1...170 { try step(air, tick) }
      XCTAssertEqual(try air.read().smoke, end.smoke, "from the start")
    }
  }

  func testDustSinksAndIsGone() throws {
    let air = try AirSolver(AirBox(size: [2, 2, 2], cell: 1.0 / 32), on: device)
    var weather = AirWeather()
    weather.settling = 0.5
    for tick in 1...12 { try air.step(weather: weather, sources: tick <= 6 ? [AirSource(shape: .sphere(radius: 0.2), position: [0, 1.4, 0], smoke: 2)] : []) }
    let high = try cloud(air)
    for _ in 1...120 { try air.step(weather: weather) }
    let low = try cloud(air)
    note("\(high) then \(low)")
    XCTAssertEqual(high.grams, 0.1, accuracy: 0.005)
    XCTAssertEqual(low.grams, high.grams, accuracy: 0.005)
    XCTAssertEqual(high.middle.y - low.middle.y, 0.5, accuracy: 0.05)
    for _ in 1...300 { try air.step(weather: weather) }
    XCTAssertLessThan(try air.state().smoke, 0.003, "it lies on the floor")
  }

  /// Times cut a step in pieces, and the pieces must still wait for each other.
  func testThinSmokeFadesOutAndThickSmokeStays() throws {
    try XCTSkipUnless(CellStore.hasTiles(device), "This GPU has no textures in tiles.")
    /// A thick puff on the right and a thin one on the left, some seconds later.
    func puffs(_ thinning: Float) throws -> (thick: Float, thin: Float, used: Int) {
      let air = try AirSolver(AirBox(size: [8, 4, 4], cell: 1.0 / 16), on: device)
      (air.quiet, air.thinning) = (1000, thinning)
      let puffs = [(Float(2), Float(3)), (-2, 0.002)].map { AirSource(shape: .sphere(radius: 0.4), position: [$0.0, 1, 0], smoke: $0.1) }
      for tick in 1...300 { try air.step(weather: AirWeather(), sources: tick < 40 ? puffs : []) }
      return (try cloud(air, from: 0).grams, try cloud(air).grams - cloud(air, from: 0).grams, try air.state().used)
    }
    let plain = try puffs(0), thinned = try puffs(0.001)
    note("thick \(plain.thick) and \(thinned.thick) g, thin \(plain.thin) and \(thinned.thin) g, \(plain.used) and \(thinned.used) cells")
    XCTAssertEqual(thinned.thick, plain.thick, accuracy: 0.01 * plain.thick)
    XCTAssertLessThan(thinned.thin, 0.1 * plain.thin)
    XCTAssertLessThan(thinned.used, plain.used)
  }

  func testTimesChangeNothing() throws {
    try XCTSkipUnless(CellStore.hasTiles(device), "This GPU has no textures in tiles.")
    let results = try [false, true].map { times in
      let air = try AirSolver(AirBox(size: [10, 4, 6], cell: 1.0 / 16), on: device, sparse: true)
      air.measuresPasses = times
      for tick in 1...90 { try step(air, tick) }
      return try air.read()
    }
    XCTAssertEqual(results[0].smoke, results[1].smoke)
    XCTAssertEqual(results[0].speed, results[1].speed)
  }

  /// Nothing smokes until tick 200 and after tick 260 for long: then nothing is worked out, and there it begins anew.
  func testNothingIsWorkedOutWhileItRests() throws {
    let box = try AirBox(size: [10, 4, 6], cell: 1.0 / 16), memory = EffectMemory()
    let told: EffectTrack.Input = { [self] tick in
      var next = input(tick)
      if !(200...260).contains(tick) { next.sources = [] }
      next.rests = tick < 200 || (400..<500).contains(tick)
      return next
    }
    let track = try EffectTrack(box, fading: 0.5, pace: 2, isLean: true, on: device, memory: memory)
    XCTAssertTrue(try track.go(to: 199, input: told))
    XCTAssertEqual([track.steps, track.tick], [0, 199])
    XCTAssertNil(track.shown)
    XCTAssertTrue(track.isKept(150))
    XCTAssertTrue(try track.prepare(120, input: told))
    XCTAssertLessThan(try track.state().bytes, 1 << 20, "a room without smoke takes no memory")
    XCTAssertTrue(try track.go(to: 230, input: told))
    XCTAssertEqual(track.steps, 16, "two ticks for each")
    XCTAssertEqual(track.shown?.tick, 230)
    XCTAssertGreaterThan(try track.state().smoke, 0.3)
    XCTAssertTrue(try track.go(to: 231, input: told))
    XCTAssertEqual([track.steps, track.tick], [16, 231], "the picture of the tick before")
    XCTAssertTrue(try track.go(to: 450, input: told))
    XCTAssertNil(track.shown)
    XCTAssertEqual(track.tick, 450)
    XCTAssertTrue(try track.go(to: 520, input: told))
    XCTAssertEqual(track.solver.steps, 11, "it began anew")
    XCTAssertEqual(track.burnt(from: 1).count, 231, "what was passed over is not known")
    // Straight there it is the same.
    let other = try EffectTrack(box, fading: 0.5, pace: 2, isLean: true, on: device, memory: EffectMemory())
    XCTAssertTrue(try other.go(to: 230, whole: true, input: told))
    XCTAssertTrue(try track.go(to: 230, whole: true, input: told))
    XCTAssertEqual(try other.solver.read().smoke, try track.solver.read().smoke)
    XCTAssertEqual(other.name(at: 230), track.name(at: 230))
    XCTAssertNotEqual(try EffectTrack(box, on: device, memory: memory).name(at: 0), track.name(at: 0))
  }
}
