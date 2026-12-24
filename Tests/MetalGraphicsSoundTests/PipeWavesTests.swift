import XCTest
@testable import MetalGraphicsSound

private let rate = 48_000.0

/// Speed of sound in the pipes' gas: c = sqrt(κ·R·T), with κ = 1.35 and R = 287.
private func speed(_ kelvin: Double) -> Double { (1.35 * 287 * kelvin).squareRoot() }

/// The same random numbers every run.
private struct Dice: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// What a line without losses gives out for what goes in, then silence.
private func through(line input: [Double], delay: Double, steep: Double, count: Int) -> [Double] {
  let memory = SoundMemory()
  let line = WaveLine(memory, longest: delay)
  let m = memory.values
  return (0..<count).map { n in
    let out = line.arrives(m)
    line.send(m, n < input.count ? input[n] : 0, delay: delay, steep: steep)
    return out
  }
}

/// The transform at one frequency, in radians a sample: real and imaginary part.
private func transform(_ x: [Double], _ w: Double) -> (re: Double, im: Double) {
  var re = 0.0, im = 0.0
  for (n, v) in x.enumerated() {
    re += v * cos(w * Double(n))
    im -= v * sin(w * Double(n))
  }
  return (re, im)
}

private func energy(_ x: [Double]) -> Double { x.reduce(0) { $0 + $1 * $1 } }

final class PipeWavesTests: XCTestCase {
  // MARK: Notes of a pipe shut at one end

  /// f(n) = (2n − 1)·c / (4·(L + 0.6133·r))
  private func checkNotes(length: Double, bore: Double, kelvin: Double) {
    let memory = SoundMemory()
    var pipe = WavePipe(memory, length: length, bore: bore)
    var open = OpenEnd(memory)
    pipe.fill(PipeGas(kelvin))
    open.fit(pipe, jets: false)
    let m = memory.values
    // The knock comes after a second of silence, so that the measuring window is at its widest while the pipe rings.
    let knock = 48_000
    var pressure = [Float](repeating: 0, count: 2 * knock)
    for n in 0..<pressure.count {
      let far = pipe.atEnd(m), near = pipe.atStart(m)
      let start = near + (n == knock ? 10 : 0)
      pipe.send(m, start: start, end: open.meet(m, far).back)
      pressure[n] = Float(near + start)
    }
    let measure = SoundMeasure(pressure, rate: rate)
    let first = speed(kelvin) / (4 * (length + 0.6133 * bore / 2))
    var report: [String] = [], worst = 0.0
    for n in 1...4 {
      let expected = Double(2 * n - 1) * first
      guard let note = measure.note(from: 0.85 * expected, to: 1.15 * expected) else {
        XCTFail("no peak near \(expected) Hz")
        continue
      }
      let off = note.hertz / expected - 1
      worst = max(worst, abs(off))
      report.append(String(format: "%d: %.2f Hz expected %.2f (%+.3f %%)", n, note.hertz, expected, 100 * off))
    }
    XCTAssertLessThan(worst, 0.01, "L \(length): " + report.joined(separator: "; "))
  }
  func testNotesOfAShortHotPipe() { checkNotes(length: 0.55, bore: 0.038, kelvin: 900) }
  func testNotesOfALongWarmPipe() { checkNotes(length: 1.3, bore: 0.044, kelvin: 600) }
  func testNotesOfAShortColdPipe() { checkNotes(length: 0.3, bore: 0.05, kelvin: 293) }

  // MARK: The open end

  /// Silva and others 2009: R(ka) = −(1 + 0.167jka) / (1 + 1.393jka − 0.457(ka)²), end correction = −arg(−R) / 2k.
  func testTheOpenEndSendsBackWhatSilvaSays() {
    let memory = SoundMemory()
    var pipe = WavePipe(memory, length: 0.5, bore: 0.044)
    var open = OpenEnd(memory)
    pipe.fill(PipeGas(293))
    open.fit(pipe, jets: false)
    let m = memory.values
    let back = (0..<48_000).map { open.meet(m, $0 == 0 ? 1 : 0).back }
    let a = 0.022, c = speed(293)
    for hertz in [200.0, 500, 1000, 2000, 3000, 4000] {
      let ka = 2 * .pi * hertz / c * a
      let top = hypot(1, 0.167 * ka), bottom = hypot(1 - 0.457 * ka * ka, 1.393 * ka)
      let phase = atan(0.167 * ka) - atan2(1.393 * ka, 1 - 0.457 * ka * ka)
      let size = top / bottom, correction = -phase * c / (4 * .pi * hertz)
      let got = transform(back, 2 * .pi * hertz / rate)
      let gotSize = hypot(got.re, got.im), gotCorrection = -atan2(-got.im, -got.re) * c / (4 * .pi * hertz)
      XCTAssertEqual(gotSize, size, accuracy: 0.02 * size, "size at \(hertz) Hz")
      XCTAssertEqual(gotCorrection, correction, accuracy: 0.03 * correction, "end correction at \(hertz) Hz")
    }
  }

  // MARK: A line without losses

  /// Noise below 2 kHz, made by a windowed sinc low pass, between silence.
  private func noise() -> [Double] {
    var dice = Dice(state: 7)
    let white = (0..<4000).map { _ in Double.random(in: -100...100, using: &dice) }
    let cut = 1800 / rate, half = 200
    let taps = (-half...half).map { i -> Double in
      let sinc = i == 0 ? 2 * cut : sin(2 * .pi * cut * Double(i)) / (.pi * Double(i))
      return sinc * (0.5 + 0.5 * cos(.pi * Double(i) / Double(half + 1)))
    }
    var out = [Double](repeating: 0, count: white.count + taps.count)
    for (i, v) in white.enumerated() {
      for (j, t) in taps.enumerated() { out[i + j] += v * t }
    }
    return out
  }

  func testALineWithoutLossesKeepsTheEnergy() {
    let input = noise()
    let output = through(line: input, delay: 43.37, steep: 0, count: input.count + 200)
    XCTAssertEqual(energy(output) / energy(input), 1, accuracy: 0.01)
  }

  /// out(n) = in(n − delay)
  func testALineShiftsASineByItsDelay() {
    let w = 2 * Double.pi * 1000 / rate, delay = 43.37
    let input = (0..<9600).map { 100 * sin(w * Double($0)) }
    let output = through(line: input, delay: delay, steep: 0, count: input.count)
    // A hundred whole periods after the start has passed.
    let range = 480..<5280
    let had = transform(Array(input[range]), w), got = transform(Array(output[range]), w)
    var turn = atan2(had.im, had.re) - atan2(got.im, got.re) - w * delay
    turn = atan2(sin(turn), cos(turn))
    XCTAssertEqual(turn / w, 0, accuracy: 0.01)
    XCTAssertEqual(hypot(got.re, got.im) / hypot(had.re, had.im), 1, accuracy: 0.01)
  }

  // MARK: Losses

  /// With no source the energy on its way can only fall. It is read by letting the pipe run empty, and then putting it back. Which samples
  /// a shock lies between makes one look differ a little from the next, so ten of them count together.
  private func checkOnlyTakes(kelvin: Double, loud: Double) {
    let memory = SoundMemory()
    var pipe = WavePipe(memory, length: 0.8, bore: 0.04)
    pipe.fill(PipeGas(kelvin))
    let m = memory.values
    let drain = Int(3 * pipe.delay) + 100
    var put = 0.0, last = Double.infinity, worstRise = 0.0, most = 0.0, looks = 0.0
    for n in 0..<24_000 {
      let far = pipe.atEnd(m), near = pipe.atStart(m)
      // Half a sine up and a shorter one down, 80 samples in all.
      let pulse = n < 48 ? loud * sin(.pi * Double(n) / 48) : n < 80 ? -0.5 * loud * sin(.pi * Double(n - 48) / 32) : 0
      put += pulse * pulse
      pipe.send(m, start: near + pulse, end: far)
      guard n >= 100, n % 60 == 40 else { continue }
      let kept = memory.snapshot
      var inside = 0.0
      for _ in 0..<drain {
        let a = pipe.atEnd(m), b = pipe.atStart(m)
        inside += a * a + b * b
        pipe.send(m, start: 0, end: 0)
      }
      memory.snapshot = kept
      most = max(most, inside / put)
      looks += inside / 10
      guard n % 600 == 40 else { continue }
      if n > 700 { worstRise = max(worstRise, (looks - last) / put) }
      (last, looks) = (looks, 0)
    }
    XCTAssertLessThanOrEqual(most, 1, "more than was put in")
    XCTAssertLessThanOrEqual(worstRise, 1e-6, "rose between two looks, as a share of what was put in")
  }
  func testAShutColdPipeOnlyTakesFromAQuietPulse() { checkOnlyTakes(kelvin: 300, loud: 10) }
  func testAShutColdPipeOnlyTakesFromALoudPulse() { checkOnlyTakes(kelvin: 300, loud: 60_000) }
  func testAShutHotPipeOnlyTakesFromAQuietPulse() { checkOnlyTakes(kelvin: 1100, loud: 10) }
  func testAShutHotPipeOnlyTakesFromALoudPulse() { checkOnlyTakes(kelvin: 1100, loud: 60_000) }

  // MARK: Steep waves

  private let period = 480
  private var omega: Double { 2 * .pi / Double(period) }

  /// p(t) = P·sin(ω(t − delay + s·p)), good while s·P·ω < 1.
  func testALoudSineLeansForwardBeforeTheShock() {
    let loud = 1000.0, delay = 200.0, steep = 0.6 / (loud * omega)
    let input = (0..<4800).map { loud * sin(omega * Double($0)) }
    let output = through(line: input, delay: delay, steep: steep, count: input.count)
    var worst = 0.0
    for n in 960..<3840 {
      var p = 0.0
      for _ in 0..<80 { p = loud * sin(omega * (Double(n) - delay + steep * p)) }
      worst = max(worst, abs(output[n] - p))
    }
    XCTAssertLessThan(worst, 0.02 * loud)
  }

  /// Far past the shock: a sawtooth of height P·π / (1 + s·P·ω), with no mean.
  func testALoudSineBecomesASawtoothPastTheShock() {
    let loud = 1000.0, delay = 600.0, steep = 5 / (loud * omega)
    let input = (0..<9600).map { loud * sin(omega * Double($0)) }
    let output = through(line: input, delay: delay, steep: steep, count: input.count)
    let whole = output[2400..<(2400 + 12 * period)]
    let expected = loud * .pi / (1 + 5), high = whole.max()!, low = whole.min()!
    let mean = whole.reduce(0, +) / Double(whole.count)
    XCTAssertEqual(high, expected, accuracy: 0.06 * expected)
    XCTAssertEqual(low, -expected, accuracy: 0.06 * expected)
    XCTAssertEqual(mean, 0, accuracy: 0.001 * loud)
  }

  // MARK: Sums

  /// Σ out = Σ in, also where shocks have formed.
  func testALineKeepsTheSumOfLoudPulses() {
    var dice = Dice(state: 11)
    var input: [Double] = []
    for _ in 0..<60 {
      let width = Int.random(in: 10...90, using: &dice), top = Double.random(in: -5000...8000, using: &dice)
      input += (0..<width).map { top * sin(.pi * Double($0) / Double(width)) }
      input += Array(repeating: 0, count: Int.random(in: 0...40, using: &dice))
    }
    let output = through(line: input, delay: 120, steep: 0.012, count: input.count + 1000)
    let size = input.reduce(0) { $0 + abs($1) }
    XCTAssertEqual(output.reduce(0, +), input.reduce(0, +), accuracy: 1e-6 * size)
  }

  // MARK: Flow through a resistance

  /// p = r·q + k·q·|q|
  func testThroughSolvesForTheFlow() {
    for p in [-50_000.0, -3, 0, 3, 50_000] {
      for k in [0.0, 0.5, 4e7] {
        let r = 3000.0, q = MetalGraphicsSound.through(p, r, k)
        XCTAssertEqual(r * q + k * q * abs(q), p, accuracy: 1e-9 * max(1, abs(p)), "p \(p), k \(k)")
        XCTAssertGreaterThanOrEqual(q * p, 0)
      }
    }
  }

  // MARK: The jet

  /// The wave that comes back from an open end that is fed one wave sample after another.
  private func back(jets: Bool, _ waves: [Double]) -> [(back: Double, flow: Double)] {
    let memory = SoundMemory()
    let pipe = WavePipe(memory, length: 0.5, bore: 0.044)
    var open = OpenEnd(memory)
    open.fit(pipe, jets: jets)
    let m = memory.values
    return waves.map { open.meet(m, $0) }
  }
  private func sine(_ loud: Double) -> [Double] { (0..<4800).map { loud * sin(2 * .pi * 200 * Double($0) / rate) } }

  func testTheJetTakesFromALoudWave() {
    let waves = sine(20_000)
    let with = energy(back(jets: true, waves).map(\.back)), without = energy(back(jets: false, waves).map(\.back))
    XCTAssertLessThan(with.squareRoot(), 0.99 * without.squareRoot())
  }

  func testTheJetLeavesAQuietWaveAlone() {
    let waves = sine(1)
    let with = back(jets: true, waves).map(\.back), without = back(jets: false, waves).map(\.back)
    let apart = zip(with, without).map { $0 - $1 }
    XCTAssertLessThan((energy(apart) / energy(without)).squareRoot(), 0.001)
  }

  /// Steady flow out: the pressure left at the end is the jet's ρ/2·(q/A)².
  func testInSteadyFlowTheEndHoldsTheJetsPressure() {
    let wave = 5000.0
    let last = back(jets: true, Array(repeating: wave, count: 48_000)).last!
    let area = Double.pi * 0.022 * 0.022, density = 1.013e5 / (287 * 600)
    let expected = density / 2 * pow(last.flow / area, 2)
    XCTAssertGreaterThan(last.flow, 0)
    XCTAssertEqual(wave + last.back, expected, accuracy: 0.01 * expected)
  }

  // MARK: The same again

  func testASnapshotGivesTheSameAgain() {
    let memory = SoundMemory()
    let pipe = WavePipe(memory, length: 0.7, bore: 0.04, packing: .init(from: 200, leaves: 0.05))
    var open = OpenEnd(memory)
    open.fit(pipe)
    let m = memory.values
    func run(_ range: Range<Int>) -> [UInt64] {
      range.map { n in
        let far = pipe.atEnd(m), near = pipe.atStart(m)
        let out = open.meet(m, far)
        pipe.send(m, start: near + 20_000 * sin(0.031 * Double(n)) * sin(0.0047 * Double(n)), end: out.back)
        return out.flow.bitPattern
      }
    }
    _ = run(0..<1000)
    let kept = memory.snapshot
    let first = run(1000..<2000)
    memory.snapshot = kept
    XCTAssertEqual(run(1000..<2000), first)
    XCTAssertTrue(first.contains { $0 != 0 })
  }

  // MARK: Packing

  /// The share of a sine that gets through, after it has settled.
  private func passes(_ hertz: Double) -> Double {
    let memory = SoundMemory()
    let packing = Packing(memory, .init(from: 200, leaves: 0.05))
    let m = memory.values
    var into = 0.0, out = 0.0
    for n in 0..<48_000 {
      let x = sin(2 * .pi * hertz * Double(n) / rate), y = packing.pass(m, 0, x)
      if n >= 24_000 {
        into += x * x
        out += y * y
      }
    }
    return (out / into).squareRoot()
  }

  func testPackingLetsLowNotesPassAndTakesHighOnes() {
    XCTAssertEqual(passes(20), 1, accuracy: 0.02)
    XCTAssertEqual(passes(10_000), 0.05, accuracy: 0.1 * 0.05)
    let shares = [20.0, 50, 100, 200, 400, 800, 1600, 3200, 6400, 10_000].map(passes)
    for (low, high) in zip(shares, shares.dropFirst()) { XCTAssertLessThan(high, low) }
  }
}
