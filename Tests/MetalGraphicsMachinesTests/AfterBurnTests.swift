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
    var puffs = [SmokePuff]()
    for tick in stride(from: 0, through: 420, by: 1) {
      let a = asked.reading(at: tick).reading
      _ = asked.told(from: tick)
      asked.flames(at: tick, into: &puffs)
      XCTAssertEqual(a, alone.reading(at: tick).reading, "tick \(tick)")
    }
    XCTAssertFalse(puffs.isEmpty)
  }

  // MARK: Flames

  private static let pipe = MachineVoice.Engine(
    header: .init(length: 0.5, bore: 0.038), pipes: [.init(length: 0.4, bore: 0.044), .init(length: 0.3, bore: 0.044, can: 0.11)],
    mouth: [0, 0, 3], silencer: 2, end: [0, 0, 1], way: [0, 0, 1], runner: .init(length: 0.28, bore: 0.032), volume: 0.003,
    throat: .init(length: 0.1, bore: 0.04), inlet: [0, 0.3, 0])

  /// A first bang of a pipe that is fed well.
  private func banged() throws -> AfterBurn {
    var burn = AfterBurn(warmth: AfterBurn.warm)
    for tick in 0..<1200 {
      burn = burn.after(Flow(out: 0.02, unburnt: 0.8).spent(1.0 / 120), 1.0 / 120, seed: tick)
      if burn.begins(within: 1.0 / 120) { return burn }
    }
    throw XCTSkip("no bang")
  }

  func testAFlameComesAfterThePipeAndIsGoneSoon() throws {
    let burn = try banged()
    for (silenced, long, mouth) in [(false, Float(0.4), Float(1)), (true, 0.7, 3)] {
      let shown = (0..<2000).map { Float($0) * 1e-4 }.filter { age in
        var puffs = [SmokePuff]()
        burn.flame(age, Self.pipe, silenced: silenced, seed: 1, into: &puffs)
        XCTAssertTrue(puffs.allSatisfy { $0.glow >= 0 && $0.depth == 0 && $0.ball.w > 0 })
        return puffs.contains { $0.glow > 0 }
      }
      let first = try XCTUnwrap(shown.first), last = try XCTUnwrap(shown.last)
      var puffs = [SmokePuff]()
      burn.flame(long / 400 + 0.02, Self.pipe, silenced: silenced, seed: 1, into: &puffs)
      let near = puffs.map { $0.ball.z }.min() ?? 0, size = puffs.map { $0.ball.w }.max() ?? 0
      measured("flame silenced \(silenced): from \(first) s to \(last) s, \(puffs.count) puffs from z \(near), the widest \(size) m, bang \(burn.burnt) kg")
      XCTAssertEqual(first, long / 400, accuracy: 3e-4)
      XCTAssertLessThanOrEqual(last - first, 0.06)
      XCTAssertEqual(near, mouth, accuracy: 0.1)
    }
    func widest(_ silenced: Bool) -> Float {
      var puffs = [SmokePuff]()
      burn.flame(0.023, Self.pipe, silenced: silenced, seed: 1, into: &puffs)
      return puffs.map(\.ball.w).max() ?? 0
    }
    XCTAssertLessThan(widest(true), widest(false), "smaller with the silencer")
  }

  func testAMachineShowsFlamesOnlyAfterBangs() throws {
    let run = try cutting(silenced: false), found = bangs(run, ticks: 420)
    var seen = [Int]()
    for tick in 0...420 {
      var puffs = [SmokePuff]()
      run.flames(at: tick, into: &puffs)
      if !puffs.isEmpty {
        seen.append(tick)
        XCTAssertTrue(found.contains { (0...8).contains(tick - $0.tick) }, "tick \(tick) has a flame and no bang before it")
      }
    }
    measured("flames in ticks \(seen.count) after \(found.count) bangs")
    XCTAssertFalse(seen.isEmpty)
  }

  /// The delay and life of a flame are of the machine's time: slowed a hundred times it takes 5 s to watch.
  func testSlowedDownAFlameLivesAsLongInTheMachine() throws {
    func longest(_ scale: Double) throws -> Double {
      let run = try cutting(scale: scale, silenced: false)
      // The first second and a half of the machine's time has the first cuts.
      let ticks = Int(1.8 * 120 / scale)
      let found = bangs(run, ticks: ticks, scale: scale)
      var longest = 0
      for (i, bang) in found.enumerated() {
        let next = i + 1 < found.count ? found[i + 1].tick : ticks
        var puffs = [SmokePuff](), shown = [Int]()
        for tick in bang.tick..<min(next, bang.tick + Int(0.1 * 120 / scale)) {
          puffs.removeAll()
          run.flames(at: tick, into: &puffs)
          if !puffs.isEmpty { shown.append(tick) }
        }
        longest = max(longest, shown.count)
      }
      return Double(longest) * scale / 120
    }
    let whole = try longest(1), slow = try longest(0.02)
    measured("longest flame: \(whole) s of the machine at scale 1, \(slow) s at 0.02")
    XCTAssertEqual(slow, whole, accuracy: 0.012)
    let slowest = try longest(0.01)
    measured("longest flame: \(slowest) s at 0.01")
    XCTAssertEqual(slowest, whole, accuracy: 0.012)
  }
}

private struct SystemRandom {
  var state: UInt64
  mutating func next() -> Double {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Double(state >> 11) * 0x1p-53
  }
}
