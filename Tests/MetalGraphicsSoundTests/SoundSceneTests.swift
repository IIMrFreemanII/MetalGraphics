import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsSound

/// What reaches a listener. The speed of sound at 15 °C is 340.3 m/s, 400 samples are a tick.
final class SoundSceneTests: XCTestCase {
  private func heard(
    _ player: SoundPlayer, from tick: Double, count: Int, _ a: SoundListener, _ b: SoundListener? = nil, ears: Bool = false
  ) -> [[Float]] {
    var out = [[Float]](repeating: [Float](repeating: 0, count: count), count: ears ? 2 : 1)
    SoundScene.add(player, from: tick, to: tick + Double(count) / 400, listener: (a, b ?? a), into: &out)
    return out
  }

  func testLevelFallsWithDistance() throws {
    let player = SoundPlayer(try toneTrack(to: 250))
    let levels = [1.0, 5, 10].map { decibels(heard(player, from: 100, count: 48_000, SoundListener([$0, 0, 0]))[0]) }
    measured("distance: 1 m \(levels[0]) dB, 5 m \(levels[1]) dB, 10 m \(levels[2]) dB, 5 to 10: \(levels[1] - levels[2]) dB")
    XCTAssertEqual(levels[0], 90.97, accuracy: 0.2)
    XCTAssertEqual(levels[1] - levels[2], 6.0, accuracy: 0.2)
  }

  func testPitchOfAMicrophoneThatGoesPast() throws {
    let player = SoundPlayer(try toneTrack(to: 320))
    // Half a second at 30 m/s, about 150 m before and after it passes.
    func pitch(_ x: Double) throws -> Double {
      let out = heard(player, from: 180, count: 24_000, SoundListener([x - 7.5, 0, 7.5]), SoundListener([x + 7.5, 0, 7.5]))[0]
      return try XCTUnwrap(SoundMeasure(out).note(from: 300, to: 600)).hertz
    }
    let coming = try pitch(-150), going = try pitch(150)
    let want = (1 + 30.0 / 340.3) / (1 - 30.0 / 340.3)
    measured("doppler: coming \(coming) Hz, going \(going) Hz, ratio \(coming / going), want \(want)")
    XCTAssertEqual(coming / going, want, accuracy: want * 0.005)
  }

  func testSoundArrivesLaterByTheWay() throws {
    let player = SoundPlayer(try toneTrack(to: 80))
    let out = heard(player, from: 0, count: 12_000, SoundListener([34.3, 0, 0]))[0]
    let first = try XCTUnwrap(out.firstIndex { abs($0) > 1e-4 / 34.3 })
    measured("delay at 34.3 m: first sound at sample \(first) = \(Double(first) / 48_000) s")
    XCTAssertEqual(Double(first) / 48_000, 0.1, accuracy: 0.001)
  }

  func testTwoEars() throws {
    let player = SoundPlayer(try toneTrack(to: 200))
    func ears(_ place: SIMD3<Double>) -> (l: (amplitude: Double, phase: Double, residue: Double), r: (amplitude: Double, phase: Double, residue: Double)) {
      let out = heard(player, from: 100, count: 24_000, SoundListener(place, right: [1, 0, 0]), ears: true)
      return (fit(out[0], 440), fit(out[1], 440))
    }
    // The machine is to the right of a head at -x, ahead of one at +z.
    let side = ears([-3, 0, 0]), front = ears([0, 0, 3])
    var lead = side.r.phase - side.l.phase
    lead -= 2 * .pi * (lead / (2 * .pi)).rounded()
    let seconds = lead / (2 * .pi * 440)
    let louder = 20 * log10(side.r.amplitude / side.l.amplitude), even = 20 * log10(front.r.amplitude / front.l.amplitude)
    measured("ears: from the right, right earlier by \(seconds * 1000) ms and louder by \(louder) dB; from the front \(even) dB")
    XCTAssertGreaterThan(seconds, 0.0002)
    XCTAssertLessThan(seconds, 0.000515)
    XCTAssertGreaterThan(louder, 0.5)
    XCTAssertEqual(even, 0, accuracy: 0.1)
  }

  func testGroundAddsASecondPath() throws {
    let direct = (7.5 * 7.5 + 0.7 * 0.7).squareRoot(), bounced = (7.5 * 7.5 + 1.7 * 1.7).squareRoot()
    var place = matrix_identity_double4x4
    place.columns.3.y = 0.5
    for hertz in [200.0, 500, 1000, 2000] {
      let player = SoundPlayer(try toneTrack(hertz, to: 250), place: place, ground: 0)
      let out = heard(player, from: 100, count: 48_000, SoundListener([7.5, 1.2, 0]))[0]
      let phase = 2 * Double.pi * hertz * (bounced - direct) / 340.3, a = 1 / direct, b = 0.85 / bounced
      let want = sineDecibels((a * a + b * b + 2 * a * b * cos(phase)).squareRoot()), got = decibels(out)
      measured("ground \(hertz) Hz: \(got) dB, want \(want) dB, off \(got - want)")
      XCTAssertEqual(got, want, accuracy: 0.5, "\(hertz) Hz")
    }
  }

  func testPiecesJoinToTheWhole() throws {
    let player = SoundPlayer(try toneTrack(to: 250), ground: -0.5)
    func listener(_ part: Double) -> SoundListener { SoundListener([-15 + 30 * part, 1, 7.5], right: [1, 0, 0]) }
    let whole = heard(player, from: 100, count: 48_000, listener(0), listener(1), ears: true)
    var joined = [[Float]]([[], []])
    for i in 0..<100 {
      let out = heard(player, from: 100 + 1.2 * Double(i), count: 480, listener(Double(i) / 100), listener(Double(i + 1) / 100), ears: true)
      for c in 0..<2 { joined[c] += out[c] }
    }
    let worst = (0..<2).map { c in zip(whole[c], joined[c]).map { abs($0 - $1) }.max()! }.max()!
    measured("pieces: at most \(worst) Pa apart")
    XCTAssertGreaterThan(whole[0].map { abs($0) }.max()!, 0.05)
    XCTAssertEqual(joined[0].count, 48_000)
    XCTAssertLessThan(worst, 1e-4)
  }

  /// A place so little before a sample that its distance is rounded to a whole one: it takes one entry more of the table, which once lay behind its end.
  func testAPlaceJustBeforeASampleIsThatSample() {
    let sound = (0..<32).map { Float(sin(Double($0))) }
    for i in 8..<20 {
      XCTAssertEqual(Float(1 - 1e-12), 1)
      XCTAssertEqual(SoundTaps.read(sound, Double(i) - 1e-12), sound[i], accuracy: 1e-6)
    }
    XCTAssertEqual(SoundTaps.table[SoundTaps.parts + 1], SoundTaps.table[SoundTaps.parts])
  }

  func testGains() throws {
    let track = try toneTrack(to: 200), listener = SoundListener([3, 0, 0])
    let full = heard(SoundPlayer(track), from: 100, count: 24_000, listener)[0]
    let none = heard(SoundPlayer(track, gains: [0]), from: 100, count: 24_000, listener)[0]
    let half = heard(SoundPlayer(track, gains: [0.5]), from: 100, count: 24_000, listener)[0]
    measured("gains: half is \(decibels(full) - decibels(half)) dB less")
    XCTAssertTrue(none.allSatisfy { $0 == 0 })
    XCTAssertEqual(decibels(full) - decibels(half), 6.02, accuracy: 0.01)
  }
}
