import XCTest
import simd
@testable import MetalGraphicsSound

/// The sound of water, from the air that it caught and the drops that hit.
final class WaterVoiceTests: XCTestCase {
  private func voice(_ noises: [WaterNoise], seed: Int = 0) -> WaterVoice {
    let voice = WaterVoice(seed: seed)
    voice.add(noises, from: 0)
    return voice
  }
  /// Ticks of water that does the same all the time.
  private func even(seconds: Double, _ noise: WaterNoise) -> [WaterNoise] { [WaterNoise](repeating: noise, count: Int(seconds * 120)) }
  /// Ticks that change, with bubbles and drops in them.
  private func splashing(seconds: Double) -> [WaterNoise] {
    (0..<Int(seconds * 120)).map { i in
      let t = Float(i) / 120
      return WaterNoise(air: max(0, 2e-4 + 3e-4 * sin(3 * t)), speed: 2 + sin(t), drops: 1.5 + sin(5 * t), size: 3, hits: 4)
    }
  }
  private func samples(_ voice: WaterVoice, from: Int, _ count: Int) -> [Float] {
    var out = [Float]()
    voice.read { _ = $0.samples(0, from: from, into: &out, count: count) }
    return Array(out.prefix(count))
  }
  /// One bubble from its first sample on.
  private func bubble(_ radius: Double, rise: Double, _ count: Int) -> [Float] {
    let voice = WaterVoice()
    voice.rise = rise
    voice.add(bubble: radius, speed: 1.5)
    return samples(voice, from: 0, count)
  }

  func testABubbleRingsAtTheNoteOfItsSize() {
    for radius in [0.001, 0.003, 0.01] {
      XCTAssertEqual(WaterVoice.pitch(radius: radius), 3.26 / radius, accuracy: 0.0326 / radius)
      let length = Int(2 / WaterVoice.damping(radius: radius) * Air.rate), heard = pitches(bubble(radius, rise: 0, length), cycles: 4)
      let mean = heard.reduce(0, +) / Double(heard.count)
      XCTAssertEqual(mean, WaterVoice.pitch(radius: radius), accuracy: 0.01 * WaterVoice.pitch(radius: radius), "\(radius) m")
      measured("bubble of \(radius * 1000) mm: \(mean) Hz, pitch \(WaterVoice.pitch(radius: radius))")
    }
  }

  func testABubbleDiesAwayAndRises() throws {
    for radius in [0.001, 0.003, 0.01] {
      let damping = WaterVoice.damping(radius: radius), pitch = WaterVoice.pitch(radius: radius)
      // The top of every half wave, and a straight line through their logarithms.
      let still = bubble(radius, rise: 0, Int(3 / damping * Air.rate)), ends = crossings(still).map { Int($0.rounded(.up)) }
      let tops = zip(ends, ends.dropFirst()).map { a, b in (a..<b).max { abs(still[$0]) < abs(still[$1]) }! }
      let points = tops.map { (Double($0) / Air.rate, log(Double(abs(still[$0])))) }
      let n = Double(points.count), x = points.reduce(0) { $0 + $1.0 } / n, y = points.reduce(0) { $0 + $1.1 } / n
      let slope = points.reduce(0) { $0 + ($1.0 - x) * ($1.1 - y) } / points.reduce(0) { $0 + ($1.0 - x) * ($1.0 - x) }
      XCTAssertEqual(-slope, damping, accuracy: 0.03 * damping, "\(radius) m")

      // The four waves whose middle lies nearest to 1/d.
      let at = crossings(bubble(radius, rise: 0.1, Int(2 / damping * Air.rate)))
      let middle = (4..<at.count).min { abs((at[$0] + at[$0 - 4]) / 2 - Air.rate / damping) < abs((at[$1] + at[$1 - 4]) / 2 - Air.rate / damping) }
      let i = try XCTUnwrap(middle), risen = 4 * Air.rate / (at[i] - at[i - 4]) / pitch
      XCTAssertEqual(risen, 1.1, accuracy: 0.02, "\(radius) m")
      measured("bubble of \(radius * 1000) mm: dies with \(-slope) of \(damping) 1/s, pitch after 1/d \(risen)")
    }
  }

  func testTheSizesFollowDeaneAndStokes() {
    let water = voice([WaterNoise](repeating: WaterNoise(air: 1, speed: 1), count: 5000))
    let radii = (0..<5000).flatMap { water.bubbles(of: $0).map { Double($0.radius) } }
    XCTAssertEqual(radii.count, 5000 * WaterVoice.most)
    XCTAssertGreaterThanOrEqual(radii.min()!, 0.999 * WaterVoice.smallest)
    XCTAssertLessThanOrEqual(radii.max()!, 1.001 * WaterVoice.largest)
    /// The slope of the number for each metre of radius against the radius, both as logarithms, over bins that are even in the logarithm.
    func slope(_ low: Double, _ high: Double) -> Double {
      let bins = 8, step = log(high / low) / Double(bins)
      var counts = [Int](repeating: 0, count: bins)
      for r in radii where r >= low && r < high { counts[min(bins - 1, Int(log(r / low) / step))] += 1 }
      let points = counts.enumerated().map { i, count -> (Double, Double) in
        let a = low * exp(step * Double(i)), b = low * exp(step * Double(i + 1))
        return (log((a * b).squareRoot()), log(Double(count) / (b - a)))
      }
      let x = points.reduce(0) { $0 + $1.0 } / Double(bins), y = points.reduce(0) { $0 + $1.1 } / Double(bins)
      return points.reduce(0) { $0 + ($1.0 - x) * ($1.1 - y) } / points.reduce(0) { $0 + ($1.0 - x) * ($1.0 - x) }
    }
    let small = slope(WaterVoice.smallest, 0.001), large = slope(0.001, 0.009)
    measured("slopes \(small) below 1 mm, \(large) above")
    XCTAssertEqual(small, -1.5, accuracy: 0.15)
    XCTAssertEqual(large, -10.0 / 3, accuracy: 0.25)
  }

  func testFewBubblesHoldTheAirOfTheirTicks() {
    for air: Float in [1e-6, 5e-6] {
      let ticks = 40_000, water = voice([WaterNoise](repeating: WaterNoise(air: air, speed: 1), count: ticks))
      var held = 0.0, fullest = 0
      for tick in 0..<ticks {
        let bubbles = water.bubbles(of: tick)
        fullest = max(fullest, bubbles.count)
        held += bubbles.reduce(0) { $0 + 4 * .pi / 3 * pow(Double($1.radius), 3) * 1000 }
      }
      XCTAssertLessThan(fullest, WaterVoice.most)
      XCTAssertEqual(held / Double(ticks), Double(air), accuracy: 0.05 * Double(air))
      measured("\(air) l a tick: held \(held / Double(ticks)), at most \(fullest) bubbles")
    }
  }

  func testAnyStretchIsTheSameHoweverOneGetsThere() {
    let noises = splashing(seconds: 4), whole = samples(voice(noises), from: 0, 5 * 48_000)
    XCTAssertGreaterThan(whole.map(abs).max()!, 0)
    let other = WaterVoice()
    // Asked before anything is known, and as far as it is known while it is told tick by tick.
    XCTAssertEqual(samples(other, from: 0, 480).map(abs).max(), 0)
    for (tick, noise) in noises.enumerated() {
      other.add([noise], from: tick)
      // Told twice, and after a gap: both change nothing.
      other.add([WaterNoise(air: 1, speed: 9)], from: tick)
      other.add([WaterNoise(air: 1, speed: 9)], from: tick + 5)
      if tick % 97 == 0 { _ = samples(other, from: tick * 400 + 7, 1000) }
    }
    XCTAssertEqual(other.known, noises.count)
    for from in [4 * 48_000 + 13, 2 * 48_000 + 399, 48_000 + 63, 400, 399, 77, 0] { XCTAssertEqual(samples(other, from: from, 5000), Array(whole[from..<from + 5000]), "from \(from)") }
    // In pieces of odd lengths, the last ones first.
    var cuts = [0]
    while cuts.last! < whole.count { cuts.append(min(whole.count, cuts.last! + 1 + (cuts.count * 977) % 1301)) }
    for (from, to) in zip(cuts, cuts.dropFirst()).reversed() { XCTAssertEqual(samples(other, from: from, to - from), Array(whole[from..<to]), "from \(from)") }
    XCTAssertEqual(samples(other, from: -100, 1000), [Float](repeating: 0, count: 100) + whole[0..<900])
    XCTAssertNotEqual(samples(voice(noises, seed: 5), from: 48_000, 5000), Array(whole[48_000..<53_000]))
  }

  func testTwiceTheAirIsTwiceThePower() {
    func level(_ air: Float) -> (level: Double, bubbles: Int) {
      let water = voice(even(seconds: 60, WaterNoise(air: air, speed: 2)))
      return (decibels(samples(water, from: 48_000, 59 * 48_000)), (0..<7200).map { water.bubbles(of: $0).count }.max()!)
    }
    let few = (level(2.5e-6), level(5e-6)), many = (level(2e-3), level(4e-3))
    XCTAssertLessThan(few.1.bubbles, WaterVoice.most)
    XCTAssertEqual(many.0.bubbles, WaterVoice.most)
    measured("twice the air: \(few.1.level - few.0.level) dB below the most (\(few.0.level) dB), \(many.1.level - many.0.level) dB above (\(many.0.level) dB)")
    XCTAssertEqual(few.1.level - few.0.level, 3, accuracy: 1)
    XCTAssertEqual(many.1.level - many.0.level, 3, accuracy: 1)
  }

  func testADropPushesWithItsMomentum() {
    let water = WaterVoice()
    water.add(drop: 3, speed: 8)
    var force = 0.0, momentum = 0.0
    for p in samples(water, from: 0, 400) {
      force += Double(p) * 4 * .pi * Air.speed / Air.rate
      momentum += force / Air.rate
    }
    let expected = 1000 * Double.pi * pow(0.003, 3) / 6 * 8
    XCTAssertEqual(momentum, expected, accuracy: 0.03 * expected)
    measured("drop of 3 mm at 8 m/s: momentum \(momentum) of \(expected) kg m/s, highest \(samples(water, from: 0, 400).map(abs).max()!) Pa")
  }

  func testWithNothingToHearItIsSilent() {
    XCTAssertEqual(samples(WaterVoice(), from: 0, 4800), [Float](repeating: 0, count: 4800))
    let still = voice(even(seconds: 1, WaterNoise(speed: 3, size: 3, hits: 5)))
    XCTAssertEqual(samples(still, from: 0, 96_000), [Float](repeating: 0, count: 96_000))
    let wrong = voice(even(seconds: 1, WaterNoise(air: .nan, speed: -1, drops: -5, size: .nan, hits: -2)))
    XCTAssertEqual(samples(wrong, from: 0, 48_000), [Float](repeating: 0, count: 48_000))
    let most = voice([WaterNoise(air: .infinity, speed: .infinity, drops: .infinity, size: .infinity, hits: .infinity)])
    XCTAssert(samples(most, from: 0, 48_000).allSatisfy(\.isFinite))
  }

  /// While the timeline plays the last ticks are not known: it goes on as loud as it was.
  func testItGoesOnBeyondWhatIsKnown() {
    let noise = WaterNoise(air: 4e-4, speed: 1.5, drops: 2, size: 2, hits: 3)
    let short = voice(even(seconds: 3, noise)), long = voice(even(seconds: 8, noise))
    XCTAssertEqual(samples(short, from: 400 * 700, 400 * 50), samples(long, from: 400 * 700, 400 * 50))
    let before = decibels(samples(short, from: 48_000, 96_000)), after = decibels(samples(short, from: 400 * 600, 96_000))
    measured("known \(before) dB, beyond \(after) dB")
    XCTAssertEqual(before, after, accuracy: 2)
    var stream = SoundStream(), player = SoundPlayer(short)
    player.late = 8
    for i in 0..<40 { _ = stream.next(400 + Double(i) * SoundStream.step, [player], listener: SoundListener([0, 0, 2])) }
    XCTAssertEqual(stream.missing, 0)
  }

  func testItIsHeardLateAndQuieterFarAway() {
    let noises = splashing(seconds: 6)
    func heard(_ far: Double, late: Double = 0, from: Double = 240) -> [Float] {
      var out = [[Float](repeating: 0, count: 24_000)], player = SoundPlayer(voice(noises))
      player.late = late
      SoundScene.add(player, from: from, to: from + 60, listener: (SoundListener([far, 0, 0]), SoundListener([far, 0, 0])), into: &out)
      return out[0]
    }
    XCTAssertEqual(SoundMeasure(heard(2)).level - SoundMeasure(heard(8)).level, 12, accuracy: 0.5)
    for (a, b) in zip(heard(2, late: 8), heard(2, from: 232)) { XCTAssertEqual(a, b, accuracy: 1e-6) }
  }

  /// The levels that docs/Sound.md gives.
  func testHowLoudItIs() {
    for radius in [0.001, 0.005] {
      let top = bubble(radius, rise: 0.1, 4800).map(abs).max()!
      measured("bubble of \(radius * 1000) mm at 1.5 m/s: \(top) Pa, \(sineDecibels(Double(top))) dB at its first wave")
    }
    let tap = SoundMeasure(samples(voice(even(seconds: 31, WaterNoise(air: 0.05 / 120, speed: 1.5))), from: 48_000, 30 * 48_000))
    measured("tap with 0.05 l of air a second at 1.5 m/s: \(tap.level) dB, \(tap.weighted) dB(A)")
    XCTAssert((20...70).contains(tap.level))
  }

  func testASecondIsQuickToMake() {
    let noises = even(seconds: 1, WaterNoise(air: 1, speed: 3, drops: 100, size: 3, hits: 5))
    let clock = ContinuousClock()
    var water = WaterVoice(), out = [Float]()
    let told = clock.measure { water = voice(noises) }, played = clock.measure { out = samples(water, from: 0, 48_000) }
    let ahead = clock.measure { _ = samples(water, from: 48_000, 48_000) }
    XCTAssertGreaterThan(out.map(abs).max()!, 0)
    measured("1 s with \(WaterVoice.most) bubbles and \(WaterVoice.mostDrops) drops a tick: add \(told), play \(played), play beyond what is known \(ahead)")
    XCTAssertLessThan(told + played, .milliseconds(250))
    XCTAssertLessThan(ahead, .milliseconds(250))
  }
}
