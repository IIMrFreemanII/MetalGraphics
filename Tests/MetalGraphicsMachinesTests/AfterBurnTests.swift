import XCTest
import simd

@testable import MetalGraphicsMachines

/// One cylinder that fires: crank, rod, piston, and a cam at half speed for each valve. Controls: speed, ignition, silencer.
private func firingEngine(timeScale: Bool = false) -> MachineModel {
  var bodies = [
    MachineBody("crank", mass: 4, inertia: simd_double3x3(diagonal: [0.02, 0.02, 0.06]), speed: 314),
    MachineBody("rod", on: 0, at: [0, 0.0336, 0], mass: 0.35, center: [0, 0.035, 0], inertia: simd_double3x3(diagonal: [9e-4, 1e-4, 1e-3])),
    MachineBody("piston", slides: true, at: [0, 0.1571, 0], axis: [0, 1, 0], mass: 0.32),
  ]
  var couplings: [MachineCoupling] = [.rod(1, crank: 0, piston: 2, length: 0.1235)]
  let turn = Double.pi / 180
  for (i, times) in [(330.0, 640.0), (115.0, 390.0)].enumerated() {
    bodies.append(.rotor("cam \(i)", inertia: 1e-3, speed: 157))
    bodies.append(MachineBody("valve \(i)", slides: true, axis: [0, -1, 0], mass: 0.05))
    let cam = 3 + 2 * i, valve = cam + 1
    couplings += [
      .governor(cam, torque: 1000, gain: 157, control: 0),
      .cam(cam, follower: valve, lift: CamLift(height: 0.009, center: (times.0 + times.1) / 4 * turn, duration: (times.1 - times.0) / 2 * turn), stiffness: 3e7, damping: 300),
      .stop(valve, limit: 0, above: false, stiffness: 6e7, damping: 900), .spring(valve, rate: 34_000, preload: 300, damping: 4),
    ]
  }
  var cylinder = MachineCylinder(crank: 0, piston: 2, bore: 0.087, compression: 8.5)
  (cylinder.intake, cylinder.exhaust, cylinder.ignition) = (4, 6, 1)
  couplings += [.governor(0, torque: 400, gain: 314, control: 0), .cylinder(cylinder)]
  var controls = [MachineControl("speed", 1), MachineControl("ignition", 1), MachineControl("silencer", 1)]
  if timeScale { controls.append(MachineControl("time", 0.5)) }
  var model = MachineModel(bodies: bodies, couplings: couplings, controls: controls, gravity: .zero, drawn: [2])
  if timeScale { model.timeScale = 3 }
  model.voice = MachineVoice(
    engine: .init(
      header: .init(length: 0.5, bore: 0.038),
      pipes: [.init(length: 0.6, bore: 0.044), .init(length: 0.5, bore: 0.044, can: 0.11), .init(length: 0.06, bore: 0.04)],
      mouth: [0, 0, 1], silencer: 2, end: [0, 0, 0.4], runner: .init(length: 0.28, bore: 0.032), volume: 0.003,
      throat: .init(length: 0.1, bore: 0.04), inlet: [0, 0.3, 0]))
  return model
}

private typealias Spent = AfterBurn.Spent

private func measured(_ text: String) { print("MEASURE", text) }

/// What an engine sends out, the same every tick: kg of gas in a second, how much of that is unburnt, how hot, and whether that is hot
/// enough to light mixture.
private struct Flow {
  var out = 0.02, unburnt = 0.0, kelvin = 1000.0
  func spent(_ seconds: Double) -> Spent {
    let kg = out * seconds
    return Spent(kg, kg * unburnt, kg * kelvin, kelvin > AfterBurn.lights ? kg : 0)
  }
}

/// Bangs in a second of the machine's time, over `seconds` of it, in ticks of `step`.
private func rate(_ flow: Flow, warmth: Float = AfterBurn.warm, seconds: Double = 60, step: Double = 1.0 / 120) -> Double {
  var burn = AfterBurn(warmth: warmth), bangs = 0
  for tick in 0..<Int((seconds / step).rounded()) {
    burn = burn.after(flow.spent(step), step, seed: tick)
    if burn.begins(within: step) { bangs += 1 }
  }
  return Double(bangs) / seconds
}

/// Runs `firingEngine` with its time scaled. From the first to the third second of the machine's time the ignition is cut and given back
/// every tenth of a second.
private func cutting(scale: Double = 1, cuts: Bool = true, silenced: Bool = true) throws -> MachineRun {
  var model = firingEngine(timeScale: true)
  model.controls[3].value = scale
  let value = scale, open = silenced ? 1.0 : 0
  return try MachineRun(model, controls: { tick, out in
    let time = Double(tick) * value / 120
    let cut = cuts && time >= 1 && time < 3 && Int((time * 10).rounded(.down)) % 2 == 0
    (out[0], out[1], out[2], out[3]) = (1, cut ? 0 : 1, open, value)
  })
}
/// The ticks in which a bang begins, and the kg of each.
private func bangs(_ run: MachineRun, ticks: Int, scale: Double = 1) -> [(tick: Int, kg: Float)] {
  _ = run.reading(at: ticks + 2)
  var found = [(tick: Int, kg: Float)](), before: Float = 0
  for tick in 1...ticks {
    let kg = run.burnt(tick).kg
    // A bang keeps its kg until the next one.
    if kg != before, kg > 0 { found.append((tick, kg)) }
    before = kg
  }
  return found
}

final class AfterBurnTests: XCTestCase {
  func testWithoutUnburntMixtureThereIsNoBang() {
    for kelvin in [500.0, 900, 1500] {
      XCTAssertEqual(rate(Flow(kelvin: kelvin)), 0, "\(kelvin) K")
    }
  }

  func testAColdPipeWithoutHotGasNeverBangs() {
    XCTAssertEqual(rate(Flow(unburnt: 0.5, kelvin: 350), warmth: AfterBurn.cold), 0)
  }

  func testAHotPipeBangsSomeTimesASecond() {
    let often = rate(Flow(unburnt: 0.5))
    measured("bangs a second with a hot pipe and half of the gas unburnt: \(often)")
    XCTAssertGreaterThanOrEqual(often, 3)
    XCTAssertLessThanOrEqual(often, 15)
  }

  func testTheSameTicksGiveTheSameBangs() {
    var one = AfterBurn(warmth: AfterBurn.warm), other = one
    for tick in 0..<1200 {
      let flow = Flow(unburnt: 0.5).spent(1.0 / 120)
      one = one.after(flow, 1.0 / 120, seed: tick)
      other = other.after(flow, 1.0 / 120, seed: tick)
      XCTAssertEqual(one, other)
    }
  }

  func testSlowedDownThereAreAsManyBangsInASecondOfTheMachine() {
    for scale in [0.5, 0.1, 0.01] {
      let whole = rate(Flow(unburnt: 0.5), seconds: 30), slow = rate(Flow(unburnt: 0.5), seconds: 30, step: scale / 120)
      measured("hot pipe: \(whole) bangs a second at scale 1, \(slow) at \(scale)")
      XCTAssertEqual(slow, whole, accuracy: whole * 0.25, "scale \(scale)")
    }
  }

  /// A pipe below 700 K, where only the hot gas of a cylinder that did fire lights the mixture: 1.8 g of it in a second.
  func testHotGasLightsAColdPipeHoweverLongATickIs() {
    // Both flows as one: 6 g a second of unburnt mixture at 300 K and 1.8 g of gas at 1600 K.
    func bangsASecond(_ scale: Double) -> Double {
      let step = scale / 120
      var burn = AfterBurn(warmth: AfterBurn.cold), bangs = 0
      for tick in 0..<Int((30 / step).rounded()) {
        let cold = 0.006 * step, hot = 0.0018 * step
        burn = burn.after(Spent(cold + hot, cold, cold * 300 + hot * 1600, hot), step, seed: tick)
        if burn.begins(within: step) { bangs += 1 }
      }
      XCTAssertLessThan(burn.warmth, 700)
      return Double(bangs) / 30
    }
    let whole = bangsASecond(1), half = bangsASecond(0.5), tenth = bangsASecond(0.1)
    measured("cold pipe with hot gas: bangs a second at scale 1 \(whole), 0.5 \(half), 0.1 \(tenth)")
    XCTAssertGreaterThan(whole, 1)
    XCTAssertEqual(half, whole, accuracy: whole * 0.25)
    XCTAssertEqual(tenth, whole, accuracy: whole * 0.25)
  }

  func testNeverMoreBurnsThanCameIn() {
    var random = SystemRandom(state: 7)
    for start in 0..<20 {
      var burn = AfterBurn(warmth: AfterBurn.warm), came = 0.0, burnt = 0.0
      for tick in 0..<2400 {
        let out = random.next() < 0.3 ? 0 : random.next() * 3e-4, unburnt = random.next() < 0.5 ? 0 : out * random.next()
        burn = burn.after(Spent(out, unburnt, out * (300 + 1500 * random.next()), random.next() < 0.1 ? out : 0), 1.0 / 120, seed: start * 10_000 + tick)
        came += unburnt
        if burn.begins(within: 1.0 / 120) { burnt += Double(burn.burnt) }
        XCTAssertGreaterThanOrEqual(burn.waits, 0)
        XCTAssertGreaterThanOrEqual(burn.burnt, 0)
        XCTAssertLessThanOrEqual(burnt + Double(burn.waits), came * (1 + 1e-4) + 1e-9, "tick \(tick) of \(start)")
      }
    }
  }

  // MARK: In a machine

  func testAnEngineThatFiresDoesNotBangOnceItRuns() throws {
    let run = try cutting(cuts: false), found = bangs(run, ticks: 480)
    measured("never cut: bangs at \(found.map(\.tick)), kg \(found.map(\.kg)); waits at ticks 1, 4, 120: \([1, 4, 120].map { run.burnt($0).waits })")
    // The first turns start from a charge that nothing has lit, so the first half second is left out.
    XCTAssertEqual(found.map(\.tick).filter { $0 > 60 }, [])
  }

  func testAnEngineWhoseIgnitionIsCutBangsTheSameEveryTime() throws {
    let one = bangs(try cutting(), ticks: 420), other = bangs(try cutting(), ticks: 420)
    let during = one.filter { $0.tick >= 120 && $0.tick < 420 }
    measured("cut: \(during.count) bangs in 2.5 s from the first cut at \(during.map(\.tick))")
    XCTAssertEqual(one.map(\.tick), other.map(\.tick))
    XCTAssertEqual(one.map(\.kg), other.map(\.kg))
    XCTAssertGreaterThanOrEqual(Double(during.count) / 2.5, 3)
    XCTAssertLessThanOrEqual(Double(during.count) / 2.5, 15)
  }

  func testAnEngineSlowedDownBangsAsOften() throws {
    let whole = bangs(try cutting(), ticks: 420).filter { $0.tick >= 120 }.count
    let half = bangs(try cutting(scale: 0.5), ticks: 840, scale: 0.5).filter { $0.tick >= 240 }.count
    measured("cut: \(whole) bangs at scale 1, \(half) at 0.5, over the same time of the machine")
    XCTAssertEqual(Double(half), Double(whole), accuracy: Double(whole) * 0.4)
  }

  /// `new` marks the tick in which a bang begins, so counting it counts the bangs, slowed down too.
  func testABangIsNewInOneTickHoweverSlowTheMachine() throws {
    let run = try cutting(scale: 0.25), found = bangs(run, ticks: 1680, scale: 0.25)
    let new = (1...1680).filter { run.burnt($0).new }.count
    measured("scale 0.25: \(found.count) bangs, \(new) ticks that say new")
    XCTAssertGreaterThan(found.count, 0)
    XCTAssertEqual(new, found.count)
  }

  func testAskingChangesNothing() throws {
    let asked = try cutting(), alone = try cutting()
    asked.listen(for: [.afterBurn])
    for tick in stride(from: 0, through: 420, by: 1) {
      let a = asked.reading(at: tick).reading
      _ = asked.told(from: tick)
      XCTAssertEqual(a, alone.reading(at: tick).reading, "tick \(tick)")
    }
  }

  // MARK: Out of the open end

  /// What leaves the pipe is part of what burnt in it, a moment later, and nothing between the bangs.
  func testABangLeavesThePipeAsAJet() throws {
    func jets(silenced: Bool) throws -> (grams: Double, burnt: Double, ticks: [Int], last: [Int], places: Set<SIMD3<Float>>) {
      let run = try cutting(silenced: silenced), found = bangs(run, ticks: 430)
      var all = (grams: 0.0, ticks: [Int](), places: Set<SIMD3<Float>>())
      for tick in 1...420 {
        guard let jet = run.stir(at: tick)?.jet else { continue }
        XCTAssertEqual(simd_length(jet.way), 1, accuracy: 1e-5)
        XCTAssertTrue(found.contains { ($0.tick...$0.tick + 10).contains(tick) }, "gas follows a bang only for a moment, not at tick \(tick)")
        all.places.insert(jet.place)
        guard jet.grams > 0 else { continue }
        all.grams += Double(jet.grams)
        all.ticks.append(tick)
      }
      return (all.grams, found.reduce(0) { $0 + 1000 * Double($1.kg) }, all.ticks, found.map(\.tick), all.places)
    }
    let quiet = try jets(silenced: true), open = try jets(silenced: false)
    measured("jets: \(open.grams) g of \(open.burnt) g burnt with an open pipe, in \(open.ticks.count) ticks after \(open.last.count) bangs; \(quiet.grams) g of \(quiet.burnt) g through the silencer")
    XCTAssertGreaterThan(open.ticks.count, 3)
    for one in [quiet, open] {
      XCTAssertLessThan(one.grams, one.burnt)
      for tick in one.ticks { XCTAssertTrue(one.last.contains { ($0...$0 + 4).contains(tick) }, "a flame at tick \(tick) without a bang") }
    }
    XCTAssertLessThan(quiet.grams / quiet.burnt, 0.6 * open.grams / open.burnt, "the silencer keeps most of it")
    XCTAssertTrue(open.places == [[0, 0, 0.4]] && quiet.places.isSubset(of: [[0, 0, 1]]), "\(open.places) \(quiet.places)")
  }
}

private struct SystemRandom {
  var state: UInt64
  mutating func next() -> Double {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Double(state >> 11) * 0x1p-53
  }
}
