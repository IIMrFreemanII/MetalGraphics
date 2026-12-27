#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// Water in a fire: what it takes from the flames, the steam that it turns to, and coals that go out.
final class WetFireTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }
  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  /// Drops that hang in hot gas: it cools as fast as they take heat from it, never below the heat of water that boils, and the steam is as much as that heat makes.
  func testHotGasGivesItsHeatToWater() throws {
    let box = try AirBox(size: [0.64, 0.64, 0.64], cell: 0.02), room = try WaterBox(size: [0.64, 0.64, 0.64], cell: 0.02, closed: .all)
    var hot = AirSolver.Cells(box.cells)
    for i in hot.warmth.indices { hot.warmth[i] = AirSolver.Cells.warmth(at: 1100) }
    // A thousandth of it is water, 1 g for each litre of gas. One particle is a cubic centimetre.
    let side = 6, drops = (0..<side * side * side).map { i -> SIMD3<Float> in
      0.64 * ((SIMD3(Float(i % side), Float(i / side % side), Float(i / (side * side))) + 0.5) / Float(side)) + [-0.32, 0, -0.32]
    }
    let water = try WaterPicture(room, positions: drops, on: device)
    func cool(_ water: [WaterPicture], _ steps: Int) throws -> (heat: Double, boiled: Float, hottest: Float, smoke: Double) {
      let air = try AirSolver(box, on: device, all: true)
      try air.fill(hot)
      var boiled: Float = 0
      for _ in 0..<steps {
        try air.step(1 / 480, fuel: .wood, water: water)
        boiled += air.takeStates().map(\.boiled).reduce(0, +)
      }
      let state = try air.state()
      return (state.heat, boiled + air.takeStates().map(\.boiled).reduce(0, +), state.hottest, state.smoke)
    }
    let dry = try cool([], 24), wet = try cool([water], 24)
    note(String(format: "in 0.05 s %.1f of %.1f kJ, %.1f g of steam, which take %.1f kJ, %.2f g of soot as steam", dry.heat - wet.heat, dry.heat, wet.boiled, wet.boiled * 2.595, wet.smoke))
    XCTAssertEqual(dry.boiled, 0)
    XCTAssertEqual(Double(wet.boiled * 2.595) / (dry.heat - wet.heat), 1, accuracy: 0.05)
    // 6 square metres of drops in a cubic metre of gas, 150 watts for each of them and each kelvin, and a gas that holds 0.32 kJ for each kelvin.
    let gone = 1 - (wet.heat / dry.heat)
    XCTAssertEqual(gone, 0.026, accuracy: 0.012)
    // A cubic centimetre in each cell cools all of it within a tenth of a second.
    let corner = SIMD3<Float>(-0.32, 0, -0.32)
    let all = (0..<32 * 32 * 32).map { i -> SIMD3<Float> in
      let at = SIMD3<Float>(Float(i % 32), Float(i / 32 % 32), Float(i / 1024)) + 0.5
      return corner + 0.02 * at
    }
    let long = try cool([WaterPicture(room, positions: all, on: device)], 60)
    note("after 0.13 s in a cloud of drops: \(long.hottest) K")
    XCTAssert((330...400).contains(long.hottest), "\(long.hottest) K")
  }

  /// Coals under water go black at once and stay so. Where a fire beside them goes on they dry, and glow again.
  func testWetCoalsGoBlack() throws {
    let plate = Form.box([0.05, 0.02, 0.05]), skin = try BurningSkin(SolidField(positions: plate.positions, indices: plate.indices, cell: 0.005)), id = UUID()
    let air = try AirSolver(AirBox(size: [0.6, 0.6, 0.6], cell: 0.6 / 32), on: device)
    func body(_ warmed: Float) -> AirBurning { AirBurning(id: id, skin: skin, position: [0, 0.2, 0], pace: 10, warmed: warmed) }
    for _ in 0..<960 { try air.step(fuel: .wood, burning: [body(60)]) }
    let before = try air.state(), hot = try air.save()
    XCTAssertGreaterThan(before.hottestSkin, 1000)
    let room = try WaterBox(size: [0.3, 0.4, 0.3], cell: 0.02)
    var drops = [SIMD3<Float>]()
    for x in -8...8 { for z in -8...8 { for y in 0..<18 where abs(x) > 5 || abs(z) > 5 || y < 6 || y > 11 { drops.append([Float(x) * 0.01, 0.12 + Float(y) * 0.01, Float(z) * 0.01]) } } }
    let water = try WaterPicture(room, positions: drops, on: device)
    /// So many ticks under water, and the hottest that it is in the 8 seconds after that.
    func after(_ ticks: Int, warmed: Float) throws -> (wet: AirSolver.State, boiled: Float, hottest: Float) {
      try air.restore(hot)
      _ = air.takeStates()
      for _ in 0..<ticks { try air.step(fuel: .wood, burning: [body(warmed)], water: [water]) }
      let wet = try air.state(), boiled = air.takeStates().map(\.boiled).reduce(0, +)
      var hottest: Float = 0
      for _ in 0..<16 {
        for _ in 0..<60 { try air.step(fuel: .wood, burning: [body(warmed)]) }
        hottest = max(hottest, try air.state().hottestSkin)
      }
      return (wet, boiled, hottest)
    }
    let alone = try after(120, warmed: 0), heated = try after(120, warmed: 60), splash = try after(12, warmed: 0)
    for (name, a) in [("alone, a second", alone), ("beside a fire, a second", heated), ("alone, a tenth", splash)] {
      note("\(before.hottestSkin) K, \(name) under water: \(a.wet.hottestSkin) K and \(a.boiled) g of steam, then up to \(a.hottest) K")
    }
    XCTAssertEqual(splash.wet.glowing, 0)
    XCTAssertLessThan(splash.wet.hottestSkin, 500)
    XCTAssertLessThan(alone.wet.hottestSkin, 380)
    XCTAssertLessThan(alone.hottest, 380)
    XCTAssertGreaterThan(alone.boiled, splash.boiled)
    XCTAssertLessThan(heated.wet.hottestSkin, 700)
    XCTAssertGreaterThan(heated.boiled, 2 * alone.boiled)
    XCTAssertGreaterThan(heated.hottest, 1000)
  }

  /// A tap over something that burns, which has not opened yet, is no water.
  func testATapThatIsStillShutChangesNothing() throws {
    let plate = Form.box([0.05, 0.02, 0.05]), skin = try BurningSkin(SolidField(positions: plate.positions, indices: plate.indices, cell: 0.005)), id = UUID()
    let tap = try WaterSolver(WaterBox(size: [0.3, 0.4, 0.3], cell: 0.02), on: device)
    func burnt(_ water: [WaterPicture]) throws -> AirSolver.State {
      let air = try AirSolver(AirBox(size: [0.6, 0.6, 0.6], cell: 0.6 / 32), on: device)
      for _ in 0..<60 { try air.step(fuel: .wood, burning: [AirBurning(id: id, skin: skin, position: [0, 0.2, 0], pace: 10, warmed: 60)], water: water) }
      return try air.state()
    }
    try tap.step(WaterSolver.tick, WaterInput())
    let shut = try burnt([tap.picture()]), dry = try burnt([])
    XCTAssertGreaterThan(dry.hottestSkin, 400)
    XCTAssertEqual([shut.heat, Double(shut.hottestSkin), shut.smoke], [dry.heat, Double(dry.hottestSkin), dry.smoke])
  }

  /// A pile that burns by itself. So many litres fall on it from a metre up. Which coal stays dry is luck, and a coal is most of what glows on: a pour a few millimetres beside
  /// another leaves up to three times as much. So each amount is poured three times, and the means count.
  func testABucketPutsAFireOutAndHalfOfItDoesNot() throws {
    let skin = try BurningTests.pile(cell: 0.006), body = AirBurning(id: UUID(), skin: skin, pace: 10, strength: 2), weather = AirWeather(turbulence: 0.5)
    let air = try AirSolver(AirBox(size: [1.4, 1.9, 1.4], cell: 0.02), on: device)
    let lighter = AirSource(shape: .cylinder(radius: 0.04, half: 0.01), position: [0.09, 0.02, 0.03], fuel: 6 / 14)
    for t in 0..<2400 { try air.step(weather: weather, sources: t < 960 ? [lighter] : [], fuel: .wood, burning: [body]) }
    let burns = try air.state(), moment = try air.save()
    note(String(format: "after 20 s: %.1f kW, glow %.3f m², wood %.2f", burns.burning, burns.glowing, burns.wood))
    XCTAssertGreaterThan(burns.burning, 5)
    var burning = [Float: Double](), glowing = [Float: Double]()
    for (litres, beside) in [(Float(0), Float(0))] + [5, 10].flatMap({ l in [0, 0.006, 0.012].map { (l, $0) } }) {
      try air.restore(moment)
      let room = try WaterBox(size: [1.4, 1.3, 1.4], cell: 0.02), water = try WaterSolver(room, on: device)
      let high = litres * 1e-3 / (.pi * 0.0169)
      if litres > 0 { try water.fill([WaterFill(shape: .cylinder(radius: 0.13, half: high / 2), position: [beside, 1 + high / 2, -beside / 2], velocity: [0, -1, 0])]) }
      _ = air.takeStates()
      var line = "\(Int(litres)) l:", boiled: Float = 0, last = burns
      for second in 1...(litres > 0 ? 12 : 6) {
        for _ in 0..<120 {
          try water.step(WaterSolver.tick, WaterInput(obstacles: [body.obstacle]))
          try air.step(weather: weather, fuel: .wood, burning: [body], water: litres > 0 ? [water.picture()] : [])
        }
        let state = try air.state()
        boiled += air.takeStates().map(\.boiled).reduce(0, +)
        if second % 4 == 0 || second == 1 { line += String(format: "  %d s %.1f kW %.3f m² %.0f K %.2f g smoke", second, state.burning, state.glowing, state.hottestSkin, state.smoke) }
        last = state
      }
      burning[litres, default: 0] += Double(last.burning) / (litres > 0 ? 3 : 1)
      glowing[litres, default: 0] += Double(last.glowing) / (litres > 0 ? 3 : 1)
      note(line + String(format: ", %.0f g of steam, %.2f ms a step", boiled, last.milliseconds))
    }
    XCTAssertGreaterThan(burning[0]!, 20)
    XCTAssertLessThan(burning[10]!, 0.02 * Double(burns.burning))
    XCTAssertLessThan(glowing[10]!, 0.02 * Double(burns.glowing))
    XCTAssertGreaterThan(glowing[5]!, 0.02 * Double(burns.glowing))
  }

  /// A fire that water is poured on is the same at the same tick, however one gets there, and part of its smoke is steam.
  func testATickIsTheSameHoweverOneGetsThere() throws {
    let box = try AirBox(size: [1.2, 1.2, 1.2], cell: 0.03), room = try WaterBox(size: [1.2, 1.2, 1.2], cell: 0.03)
    let burner = AirSource(shape: .cylinder(radius: 0.12, half: 0.015), position: [0, 0.1, 0], uneven: 0.5, fuel: 1), plate = burner.plate(cell: box.cell)
    /// A track of the fire with water of its own, which it asks for as it needs it.
    func fire(jet: Float = 0.03, each: Bool = true) throws -> (track: EffectTrack, input: EffectTrack.Input, water: WaterTrack) {
      nonisolated(unsafe) let water = try WaterTrack(room, on: device)
      water.showsEach = each
      nonisolated(unsafe) let pours: WaterTrack.Input = { WaterInput(jets: $0 > 60 ? [WaterJet(position: [0.03, 1, 0], velocity: [0, -2, 0], radius: jet)] : [], obstacles: [plate]) }
      return (try EffectTrack(box, on: device, memory: EffectMemory()), { tick in
        // As with a timeline of 60 pictures a second.
        try water.prepare((tick + 1) / 2 * 2, input: pours)
        return AirInput(sources: [burner], obstacles: [plate], fuel: .wood, water: [AirWater(name: try XCTUnwrap(water.name(at: tick))) { try water.picture(at: tick, input: pours) }])
      }, water)
    }
    var seen = [Int: (name: AirName?, steam: Float, count: Int)]()
    let played = try fire()
    for tick in stride(from: 2, through: 180, by: 2) {
      XCTAssertTrue(try played.track.go(to: tick, input: played.input))
      if [60, 120, 180].contains(tick), let shown = played.track.shown { seen[tick] = (played.track.name(at: tick), shown.volume.steam, shown.volume.count) }
    }
    try played.track.finish()
    XCTAssertEqual(played.water.steps, 180, "it has to go nowhere twice")
    let heat = played.track.burnt(from: 1), state = try played.track.state()
    XCTAssertEqual(heat.count, 180)
    guard heat.count == 180 else { return }
    note("steam \(seen[60]!.steam), \(seen[120]!.steam), \(seen[180]!.steam) of what is seen; \(heat[59]), \(heat[119]) and \(heat[179]) kW")
    XCTAssertEqual(seen[60]!.steam, 0)
    XCTAssertGreaterThan(seen[180]!.steam, 0.3)
    let jumped = try fire(each: false)
    for tick in [180, 60, 120] {
      XCTAssertTrue(try jumped.track.go(to: tick, input: jumped.input))
      let shown = try XCTUnwrap(jumped.track.shown).volume
      XCTAssertEqual(jumped.track.name(at: tick), seen[tick]!.name)
      XCTAssertEqual([shown.steam, Float(shown.count)], [seen[tick]!.steam, Float(seen[tick]!.count)], "\(tick)")
      if tick == 180 {
        try jumped.track.finish()
        XCTAssertEqual(jumped.track.burnt(from: 1), heat)
        XCTAssertEqual(try jumped.track.state().heat, state.heat)
      }
    }
    // Other water makes another fire of it.
    let other = try fire(jet: 0.02)
    XCTAssertTrue(try other.track.go(to: 120, input: other.input))
    XCTAssertNotEqual(other.track.name(at: 120), seen[120]!.name)
    XCTAssertEqual(other.track.name(at: 60), seen[60]!.name)
  }
}
