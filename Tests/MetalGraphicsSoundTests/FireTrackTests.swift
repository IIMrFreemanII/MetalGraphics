import XCTest
import simd
@testable import MetalGraphicsSound

/// The roar of a fire, from the heat it gives.
final class FireTrackTests: XCTestCase {
  /// The kilowatts of every tick of a fire whose heat swings by itself.
  private func heats(seconds: Double, _ heat: (Double) -> Double) -> [Float] { (0..<Int(seconds * 120)).map { Float(heat((Double($0) + 0.5) / 120)) } }
  private func track(_ heats: [Float], seed: Int = 0) -> FireTrack {
    let track = FireTrack(seed: seed)
    track.add(heats, from: 0)
    return track
  }
  private func samples(_ track: FireTrack, from: Int, _ count: Int) -> [Float] {
    var out = [Float]()
    track.read { _ = $0.samples(0, from: from, into: &out, count: count) }
    return out
  }
  /// A fire whose dQ/dt has a power for each Hz that falls with f^−5/2 and is `density` (kW/s)²/Hz at 15 Hz.
  private func turbulent(seconds: Double, density: Double) -> [Float] {
    var random = Seeded(7)
    let step = 0.05, waves = stride(from: 1.0, to: 55, by: step).map { hertz in
      (hertz, (2 * density * pow(hertz / 15, -2.5) * step).squareRoot() / (2 * .pi * hertz), Double.random(in: 0..<2 * .pi, using: &random))
    }
    return heats(seconds: seconds) { t in 50 + waves.reduce(0) { $0 + $1.1 * sin(2 * .pi * $1.0 * t + $1.2) } }
  }

  func testASwingingFireGivesThePressureOfItsHeat() throws {
    // 10 kW up and down at 24 Hz.
    let sound = samples(track(heats(seconds: 20) { 50 + 10 * sin(2 * .pi * 24 * $0) }), from: 48_000, 18 * 48_000)
    let note = try XCTUnwrap(SoundMeasure(sound).note(from: 20, to: 28)), pressure = 0.4 / (4 * .pi * Air.speed * Air.speed) * 10_000 * 2 * .pi * 24
    XCTAssertEqual(note.hertz, 24, accuracy: 0.05)
    // Less what a curve through five ticks a swing loses, and what the cut at 16 Hz takes.
    XCTAssertEqual(note.level, 20 * log10(pressure / 2.0.squareRoot() / Air.quiet) - 2.5, accuracy: 1)
  }

  /// A flame half a metre wide puffs twice a second, louder than all that is heard of it.
  func testPuffsThatNoEarHearsAreLeftOut() {
    let puffs = SoundMeasure(samples(track(heats(seconds: 20) { 50 + 7 * sin(2 * .pi * 2 * $0) }), from: 48_000, 18 * 48_000))
    let pressure = 0.4 / (4 * .pi * Air.speed * Air.speed) * 7000 * 2 * .pi * 2
    XCTAssertLessThan(puffs.level(from: 1, to: 3), 20 * log10(pressure / 2.0.squareRoot() / Air.quiet) - 34)
  }

  func testAnEvenFireIsSilent() {
    XCTAssertEqual(samples(track(heats(seconds: 4) { _ in 50 }), from: 3 * 48_000, 48_000).map(abs).max()!, 0, accuracy: 1e-6)
    XCTAssertEqual(samples(track([]), from: 0, 480).map(abs).max(), 0)
  }

  /// One line goes through what the ticks hold and the noise above: the power falls with f^−5/2 from where one hears it to 11 kHz.
  func testTheNoiseGoesOnWhereTheTicksEnd() {
    let density = 9.0, meter = SoundMeasure(samples(track(turbulent(seconds: 40, density: density)), from: 48_000, 38 * 48_000)), push = 0.4 / (4 * .pi * Air.speed * Air.speed) * 1000
    func line(_ low: Double, _ high: Double) -> Double {
      let square = density * pow(15, 2.5) * (pow(low, -1.5) - pow(high, -1.5)) / 1.5
      return 10 * log10(square * push * push / (Air.quiet * Air.quiet))
    }
    for (low, high) in [(24.0, 34.0), (34, 45), (45, 90), (90, 180), (180, 355), (355, 710), (710, 1400), (1400, 2800), (2800, 5600), (5600, 11_000)] {
      XCTAssertEqual(meter.level(from: low, to: high), line(low, high), accuracy: 1.5, "\(low) to \(high) Hz")
    }
  }

  func testAFireThatFluttersMoreIsLouder() {
    func level(_ density: Double) -> Double { SoundMeasure(samples(track(turbulent(seconds: 10, density: density)), from: 48_000, 9 * 48_000)).level(from: 100, to: 1000) }
    XCTAssertEqual(level(36) - level(9), 6, accuracy: 0.1)
  }

  func testAnyStretchIsTheSameHoweverOneGetsThere() {
    let heat = turbulent(seconds: 12, density: 9), whole = samples(track(heat), from: 0, 11 * 48_000)
    let other = FireTrack()
    // Told in pieces, some of it twice.
    for first in stride(from: 0, to: heat.count, by: 7) { other.add(Array(heat[max(0, first - 3)..<min(heat.count, first + 7)]), from: max(0, first - 3)) }
    XCTAssertEqual(other.known, heat.count)
    for from in [9 * 48_000 + 13, 77, 5 * 48_000 + 399, 399, 400] { XCTAssertEqual(samples(other, from: from, 5000), Array(whole[from..<from + 5000]), "from \(from)") }
    XCTAssertNotEqual(samples(track(heat, seed: 5), from: 48_000, 500), Array(whole[48_000..<48_500]))
  }

  /// While the timeline plays the last ticks are not known: it goes on as loud as it was.
  func testItGoesOnBeyondWhatIsKnown() {
    let heat = turbulent(seconds: 6, density: 9), short = track(Array(heat[..<360])), long = track(heat)
    func level(_ t: FireTrack, _ from: Int) -> Double { SoundMeasure(samples(t, from: from, 24_000)).level(from: 200, to: 2000) }
    XCTAssertEqual(samples(short, from: 400 * 300, 400 * 50), samples(long, from: 400 * 300, 400 * 50))
    XCTAssertEqual(level(short, 400 * 362), level(short, 400 * 362 + 24_000), accuracy: 1.5)
    XCTAssertGreaterThan(level(short, 400 * 362), level(long, 400 * 300) - 6)
    var stream = SoundStream(), player = SoundPlayer(short)
    player.late = 8
    for i in 0..<40 { _ = stream.next(400 + Double(i) * SoundStream.step, [player], listener: SoundListener([0, 0, 2])) }
    XCTAssertEqual(stream.missing, 0)
  }

  /// Pops sound in their own tick, as loud as they are, between 1 and 10 kHz, and the same from wherever one listens.
  func testItCrackles() {
    let still = [Float](repeating: 50, count: 1200)
    var pops = [Float](repeating: 0, count: 1200)
    for i in 0..<60 { pops[20 * i] = [0.2, 1, 2][i % 3] }
    let track = FireTrack(seed: 3)
    track.add(still, pops: pops, from: 0)
    let whole = samples(track, from: 0, 1200 * 400), quiet = samples(self.track(still, seed: 3), from: 0, 1200 * 400)
    let sound = zip(whole, quiet).map(-)
    for i in 1..<60 {
      let own = sound[(20 * i * 400)..<(20 * i * 400 + 800)].map(abs).max()!, loud = pops[20 * i] * FireTrack.pop
      XCTAssert((0.3 * loud...1.05 * loud).contains(own), "pop \(i): \(own) of \(loud) Pa")
      XCTAssertEqual(sound[((20 * i - 1) * 400)..<(20 * i * 400)].map(abs).max()!, 0, "silent before pop \(i)")
    }
    let measure = SoundMeasure(sound)
    XCTAssertGreaterThan(measure.level(from: 1000, to: 10_000), measure.level(from: 20, to: 700) + 6)
    print("MEASURED six pops a second: \(measure.level) dB")
    for from in [8000, 8011, 160_450, 163_199] { XCTAssertEqual(samples(track, from: from, 5000), Array(whole[from..<from + 5000]), "from \(from)") }
  }

  func testItIsHeardLateAndQuieterFarAway() {
    let heat = turbulent(seconds: 6, density: 9)
    func heard(_ far: Double, late: Double = 0, from: Double = 240) -> [Float] {
      var out = [[Float](repeating: 0, count: 24_000)], player = SoundPlayer(track(heat))
      player.late = late
      SoundScene.add(player, from: from, to: from + 60, listener: (SoundListener([far, 0, 0]), SoundListener([far, 0, 0])), into: &out)
      return out[0]
    }
    XCTAssertEqual(SoundMeasure(heard(2)).level - SoundMeasure(heard(8)).level, 12, accuracy: 0.5)
    for (a, b) in zip(heard(2, late: 8), heard(2, from: 232)) { XCTAssertEqual(a, b, accuracy: 1e-6) }
  }
}

/// The same numbers in every run.
private struct Seeded: RandomNumberGenerator {
  var state: UInt64
  init(_ seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
