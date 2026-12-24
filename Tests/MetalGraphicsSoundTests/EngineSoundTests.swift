import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsMachines
@testable import MetalGraphicsSound

/// By tick: ignition, silencer and throttle, each from 0 to 1.
private typealias Hand = @Sendable (Int) -> (ignition: Double, silencer: Double, throttle: Double)

/// `firingEngine` at another speed, with a throttle as its fourth control.
private func engine(rpm: Double) -> MachineModel {
  var model = firingEngine()
  let w = rpm * .pi / 30
  model.bodies[0].speed = w
  for cam in [3, 5] { model.bodies[cam].speed = w / 2 }
  for i in model.couplings.indices {
    if case .governor(let body, let torque, _, let control) = model.couplings[i] {
      model.couplings[i] = .governor(body, torque: torque, gain: body == 0 ? w : w / 2, control: control)
    } else if case .cylinder(var c) = model.couplings[i] {
      c.throttle = 3
      model.couplings[i] = .cylinder(c)
    }
  }
  model.controls.append(MachineControl("throttle", 1))
  return model
}
private func controls(_ hand: @escaping Hand) -> MachineRun.Controls {
  { tick, out in
    let h = hand(tick)
    (out[0], out[1], out[2], out[3]) = (1, h.ignition, h.silencer, h.throttle)
  }
}
private func steady(ignition: Double = 1, silencer: Double = 1, throttle: Double = 1) -> Hand { { _ in (ignition, silencer, throttle) } }

/// What the three sources give over some seconds, once it has settled.
private struct Sounds {
  var track: SoundTrack, exhaust: [Float], intake: [Float], engine: [Float]
  var all: [[Float]] { [exhaust, intake, engine] }
  /// dB(A) of each, and of all together.
  var weighted: [Double] { all.map { SoundMeasure($0).weighted } }
  var together: Double { 10 * log10(weighted.reduce(0) { $0 + pow(10, $1 / 10) }) }
}
private func sounds(_ rpm: Double, _ hand: @escaping Hand, ticks: Int = 240, from: Int = 36_000) throws -> Sounds {
  let run = try MachineRun(engine(rpm: rpm), controls: controls(hand))
  _ = run.reading(at: ticks + 2)
  let track = try XCTUnwrap(SoundTrack(run))
  XCTAssertTrue(track.work(to: ticks))
  let count = ticks * 400 - from
  func one(_ name: String) throws -> [Float] { samples(track, try XCTUnwrap(track.sources.firstIndex { $0.name == name }), from: from, count: count) }
  return Sounds(track: track, exhaust: try one("Exhaust"), intake: try one("Intake"), engine: try one("Engine"))
}

private func noise(_ count: Int) -> [Double] {
  var state: UInt64 = 1
  return (0..<count).map { _ in
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Double(state >> 11) * 0x1p-52 - 1
  }
}

final class EngineSoundTests: XCTestCase {
  // MARK: Parts

  func testAQuietLineDelaysByExactlyItsDelay() {
    for delay in [7.3, 101.62] {
      for hertz in [200.0, 1000, 4000] {
        let memory = SoundMemory(), line = QuietLine(memory, longest: 128), w = 2 * Double.pi * hertz / 48_000
        let m = memory.values
        let out = (0..<9600).map { n in
          let out = line.arrives(m, delay: delay)
          line.send(m, sin(w * Double(n)))
          return Float(out)
        }
        let found = fit(out.dropFirst(4800), hertz)
        var late = -(found.phase + w * -4800) / w
        // What is found is off by whole waves.
        let wave = 48_000 / hertz
        late -= wave * ((late - delay) / wave).rounded()
        measured("quiet line \(delay) at \(hertz) Hz: delayed \(late), amplitude \(found.amplitude)")
        XCTAssertEqual(late, delay, accuracy: 0.02, "\(hertz) Hz")
        XCTAssertEqual(found.amplitude, 1, accuracy: 0.01, "\(hertz) Hz, \(delay)")
      }
    }
  }

  func testARampedDelayGivesNoSteps() {
    let memory = SoundMemory(), line = QuietLine(memory, longest: 128), w = 2 * Double.pi * 1000 / 48_000
    let m = memory.values
    let out = (0..<14_400).map { n -> Double in
      let out = line.arrives(m, delay: 40 + 30 * min(1, max(0, Double(n - 4800) / 4800)))
      line.send(m, sin(w * Double(n)))
      return out
    }
    let worst = zip(out.dropFirst(100), out.dropFirst(101)).map { abs($0 - $1) }.max()!
    measured("ramped delay: largest step \(worst), of the steady sine \(2 * sin(w / 2))")
    XCTAssertLessThan(worst, 2 * sin(w / 2) * 1.02)
  }

  func testAMouthSendsWhatItsFlowChanges() {
    let bore = 0.044, corner = 4 * 340.3 / (2 * .pi * bore)
    func off(_ hertz: Double) -> Double {
      let memory = SoundMemory()
      var mouth = MouthSound(memory)
      mouth.fit(bore: bore)
      let m = memory.values, w = 2 * Double.pi * hertz / 48_000
      let out = (0..<48_000).map { Float(mouth.hear(m, 1e-3 * sin(w * Double($0)))) }
      let rule = 1.225 * 2 * .pi * hertz * 1e-3 / (4 * .pi)
      return 20 * log10(fit(out.dropFirst(4800), hertz).amplitude / rule)
    }
    let low = off(100), high = off(corner)
    measured("mouth: at 100 Hz \(low) dB from the rule, at \(corner) Hz \(high) dB")
    XCTAssertEqual(pow(10, low / 20), 1, accuracy: 0.01)
    XCTAssertEqual(high, -6, accuracy: 1)
  }

  func testTheCaseRingsAsBlocksDo() {
    let gain = 2.0, input = noise(4 * 48_000)
    func ring(_ push: [Double]) -> [Float] {
      let memory = SoundMemory(), block = CaseSound(memory, size: 1, gain: gain)
      let m = memory.values
      return push.map { Float(block.ring(m, CaseSound.Notes(repeating: Float($0)))) }
    }
    let force = SoundMeasure(input.map { Float($0) }), out = SoundMeasure(ring(input))
    func band(_ middle: Double) -> Double {
      out.level(from: middle / 2.0.squareRoot(), to: middle * 2.0.squareRoot()) - force.level(from: middle / 2.0.squareRoot(), to: middle * 2.0.squareRoot())
    }
    let two = band(2000), half = band(500), four = band(4000), asked = 20 * log10(gain)
    measured("case: 2 kHz octave \(two - asked) dB from the gain, 500 Hz \(half - two) dB from it, 4 kHz \(four - two) dB")
    XCTAssertEqual(two, asked, accuracy: 3)
    // A block of iron lets the bangs in it out best from 1 to 3 kHz.
    XCTAssertEqual(two - half, 36, accuracy: 3)
    XCTAssertEqual(four, two, accuracy: 2)

    var click = [Double](repeating: 0, count: 24_000)
    click[0] = 1
    let tail = ring(click), peak = tail.map { abs($0) }.max()!
    let gone = Double((tail.lastIndex { abs($0) > peak / 1000 } ?? 0) + 1) / 48_000
    measured("case: 60 dB down after \(gone) s")
    XCTAssertLessThan(gone, 0.1)
    XCTAssertGreaterThan(peak, 0)
    XCTAssertTrue(ring([Double](repeating: 0, count: 4800)).allSatisfy { $0 == 0 })
  }

  // MARK: The engine

  func testTheBlockIsLouderFiredAndFaster() throws {
    let slow = try sounds(1500, steady()).weighted[2], fast = try sounds(4000, steady()).weighted[2]
    let fired = try sounds(3000, steady()).weighted[2], motored = try sounds(3000, steady(ignition: 0)).weighted[2]
    measured("block dB(A): 1500 rpm \(slow), 4000 rpm \(fast); at 3000 rpm fired \(fired), motored \(motored)")
    XCTAssertGreaterThan(fired, motored)
    XCTAssertGreaterThan(fast, slow)
  }

  func testItsTurnsAndItsFiringAreKnown() throws {
    let s = try sounds(3000, steady())
    let notes = s.track.notes(at: 200)
    XCTAssertEqual(notes.map(\.kind), [.turns, .firing])
    let turns = abs(s.track.run.reading(at: 200).reading.speeds[0]) / (2 * .pi)
    XCTAssertEqual(turns, 50, accuracy: 2)
    XCTAssertEqual(notes[0].hertz, turns, accuracy: 0.01)
    XCTAssertEqual(notes[1].hertz, turns * Double(s.track.run.model.couplings.filter { if case .cylinder = $0 { true } else { false } }.count) / 2, accuracy: 0.01)
  }

  /// The simulation goes in steps far longer than a sample. Four times as many change nothing that one hears.
  func testMoreStepsSoundTheSame() throws {
    var model = engine(rpm: 3000)
    let steps = [model.longestStep, model.longestStep / 4]
    let octaves = try steps.map { step -> [[(middle: Double, level: Double)]] in
      model.longestStep = step
      let run = try MachineRun(model, controls: controls(steady()))
      _ = run.reading(at: 242)
      let track = try XCTUnwrap(SoundTrack(run))
      XCTAssertTrue(track.work(to: 240))
      return track.sources.indices.map { s in SoundMeasure(samples(track, s, from: 36_000, count: 60_000)).octaves.map { ($0.middle, $0.level) } }
    }
    for s in octaves[0].indices {
      for (a, b) in zip(octaves[0][s], octaves[1][s]) where (120...8100).contains(a.middle) {
        measured("source \(s), \(a.middle) Hz: \(a.level) and \(b.level) dB")
        XCTAssertEqual(a.level, b.level, accuracy: 2, "source \(s), \(a.middle) Hz")
      }
    }
  }

  func testWithoutASilencerTheExhaustIsLouder() throws {
    let with = try sounds(3000, steady()).weighted[0], without = try sounds(3000, steady(silencer: 0)).weighted[0]
    measured("exhaust dB(A) at 3000 rpm: silenced \(with), without \(without), \(without - with) dB more")
    XCTAssertGreaterThanOrEqual(without - with, 10)
  }

  func testAShutThrottleIsQuieter() throws {
    let open = try sounds(4000, steady()), shut = try sounds(4000, steady(throttle: 0))
    measured("4000 rpm dB(A) [exhaust, intake, engine]: open \(open.weighted) together \(open.together); shut \(shut.weighted) together \(shut.together)")
    // This engine's short pipe rings by itself. A car's has to be 8 dB quieter: that is a test of the app's.
    XCTAssertGreaterThanOrEqual(open.together - shut.together, 2)
    XCTAssertGreaterThanOrEqual(open.weighted[1] - shut.weighted[1], 20)
    XCTAssertGreaterThanOrEqual(open.weighted[2] - shut.weighted[2], 5)
  }

  func testTheIntakeHissesAtIdle() throws {
    let idle = try sounds(1200, steady(throttle: 0)), intake = SoundMeasure(idle.intake)
    let high = intake.level(from: 4000, to: 20_000), low = intake.level(from: 20, to: 1000)
    measured("idle intake: \(intake.weighted) dB(A), 4 kHz up \(high) dB, below 1 kHz \(low) dB; all \(idle.weighted)")
    XCTAssertGreaterThanOrEqual(intake.weighted, 50)
    XCTAssertLessThanOrEqual(intake.weighted, 65)
    XCTAssertGreaterThan(high, low)
  }

  // MARK: Bangs

  /// Fires for a second, then the ignition is cut and given back again and again for two, then fires.
  private static let cutting: Hand = { tick in (tick >= 120 && tick < 360 && (tick / 12) % 2 == 0 ? 0 : 1, 1, 1) }

  func testBangsAreToldAndHeard() throws {
    let model = engine(rpm: 3000), last = 420
    let loud = MachineSounds(model), quiet = MachineSounds(model)
    let run = try MachineRun(model, controls: controls(Self.cutting))
    run.listen(for: loud.signs)
    _ = run.reading(at: last + 2)
    let column = try XCTUnwrap(loud.signs.firstIndex(of: .afterBurn))
    let exhaust = try XCTUnwrap(loud.sources.firstIndex { $0.name == "Exhaust" })
    var begin = 0.0, told = 0.0, with = [Float](), without = [Float]()
    for tick in 0..<last {
      let t = try XCTUnwrap(run.told(from: tick))
      var before = 0.0, zeroed = t.values
      for (r, time) in t.times.enumerated() {
        told += t.values[r * t.width + column] * (time - before)
        before = time
        zeroed[r * t.width + column] = 0
      }
      loud.play(t, from: begin) { n, p in with += UnsafeBufferPointer(start: p + exhaust * MachineSounds.most, count: n).map { Float($0) } }
      quiet.play(MachineTold(seconds: t.seconds, times: t.times, width: t.width, frame: t.frame, things: t.things, values: zeroed), from: begin) { n, p in
        without += UnsafeBufferPointer(start: p + exhaust * MachineSounds.most, count: n).map { Float($0) }
      }
      begin += t.seconds
    }
    let bangs = (1...last).filter { run.burnt($0).new }
    let burnt = bangs.reduce(0.0) { $0 + Double(run.burnt($1).kg) }
    XCTAssertGreaterThan(bangs.count, 0, "there are bangs")
    XCTAssertEqual(told, burnt, accuracy: burnt * 0.02)
    var gains = [Double](), after = Set<Int>()
    for tick in bangs {
      let from = max(0, (tick - 1) * 400), to = min(with.count, from + 2400)
      gains.append(decibels(with[from..<to]) - decibels(without[from..<to]))
      after.formUnion(from..<to)
    }
    let all = after.sorted()
    let more = decibels(all.map { with[$0] }[...]) - decibels(all.map { without[$0] }[...])
    measured("bangs: \(bangs.count) at ticks \(bangs), told \(told) kg, burnt \(burnt) kg; in the 50 ms of each \(gains.map { ($0 * 10).rounded() / 10 }) dB louder, of all together \(more)")
    XCTAssertGreaterThan(more, 0, "louder in the 50 ms after the bangs")
  }

  func testTheSameHoweverOneGetsThere() throws {
    let model = engine(rpm: 3000)
    let hand: Hand = { tick in (tick >= 60 && (tick / 12) % 2 == 0 ? 0 : 1, tick < 150 ? 1 : 0, tick < 180 ? 1 : 0.2) }
    func made(_ room: Int) throws -> (run: MachineRun, track: SoundTrack) {
      let run = try MachineRun(model, controls: controls(hand))
      _ = run.reading(at: 242)
      let track = try XCTUnwrap(SoundTrack(run, room: room))
      XCTAssertTrue(track.work(to: 240))
      return (run, track)
    }
    func all(_ track: SoundTrack) -> [[Float]] { track.sources.indices.map { samples(track, $0, count: 96_000) } }
    let one = try made(100_000_000), other = try made(1)
    let want = all(one.track)
    XCTAssertGreaterThan((1...240).filter { one.run.burnt($0).new }.count, 0, "there are bangs to repeat")
    XCTAssertEqual(all(other.track), want, "made anew, with little room")
    XCTAssertEqual(all(other.track), want, "asked again")
    one.run.steer(controls { tick in tick >= 100 ? (1, 1, 0.5) : hand(tick) })
    _ = one.run.reading(at: 242)
    XCTAssertTrue(one.track.work(to: 240))
    XCTAssertNotEqual(all(one.track), want)
    one.run.steer(controls(hand))
    _ = one.run.reading(at: 242)
    XCTAssertTrue(one.track.work(to: 240))
    XCTAssertEqual(all(one.track), want, "steered back to tick 100")
  }

  /// A wave that steepens is kept in a ring, where each sample is due once. One that came in late came in again when the ring went round, as a step out of
  /// nowhere. The pipe is shut at both ends by half of what arrives, turned over, with a slow push at one. No step may be larger than one and a half
  /// times the largest of its first 5,000 samples after the 2,000 in which it fills, which are the steep fronts it makes itself. It takes more than some
  /// 110 kPa for a sample to be sent off with the fewest samples there are, which is where it came late: 40 kPa alone never does.
  func testALoudWaveNeverComesInTwice() {
    for push in [40_000.0, 120_000, 150_000] {
      var worst = [String]()
      for kelvin in [350.0, 420, 500, 580, 660, 740, 820, 900, 980, 1060, 1140, 1220, 1300] {
        let memory = SoundMemory()
        var pipe = WavePipe(memory, length: 0.5, bore: 0.044, steepens: true)
        pipe.fill(PipeGas(kelvin))
        let m = memory.values
        var was = 0.0, bound = 0.0, most = 0.0
        for n in 0..<200_000 {
          let far = pipe.atEnd(m), near = pipe.atStart(m)
          pipe.send(m, start: -0.5 * near + push * sin(2 * .pi * 130 * Double(n) / 48_000), end: -0.5 * far)
          let step = abs(far - was)
          was = far
          if n >= 2000, n < 7000 { bound = max(bound, step) } else if n >= 7000 { most = max(most, step) }
        }
        XCTAssertGreaterThan(bound, 0)
        worst.append("\(Int(kelvin)): \((most / bound * 100).rounded() / 100)")
        XCTAssertLessThanOrEqual(most, 1.5 * bound, "\(push) Pa, \(kelvin) K: a step of \(most) Pa, its own are up to \(bound)")
      }
      measured("loud wave, push \(push) Pa: largest later step over the largest early one, by K: \(worst.joined(separator: ", "))")
    }
  }
}
