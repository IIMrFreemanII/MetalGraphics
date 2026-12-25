import Foundation
import XCTest

@testable import MetalGraphicsSound

/// From Pa to samples. A 1 kHz sine in pieces of 256.
final class SoundLevelTests: XCTestCase {
  private var at = 0

  /// So many seconds of a sine of a level in dB, through the level. `clicks` in Pa are put on the samples it names.
  private func play(_ level: inout SoundLevel, _ decibel: Double, seconds: Double, clicks: [Int: Float] = [:]) -> [Float] {
    let amplitude = 2.0.squareRoot() * 2e-5 * pow(10, decibel / 20)
    let wave = (0..<48).map { Float(amplitude * sin(2 * .pi * Double($0) / 48)) }
    var out = [Float]()
    var n = 0
    for _ in 0..<Int((seconds * 48_000 / 256).rounded()) {
      var piece = [Float](repeating: 0, count: 256)
      for i in 0..<256 {
        piece[i] = wave[(at + i) % 48] + (clicks[n + i] ?? 0)
      }
      at += 256
      n += 256
      var sound = [piece, piece]
      level.play(&sound)
      XCTAssertEqual(sound[0], sound[1])
      out += sound[0]
    }
    return out
  }
  /// rms in dB below full.
  private func full(_ x: some Collection<Float>) -> Double { 10 * log10(x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count)) }
  private func peak(_ x: [Float]) -> Float { x.map { abs($0) }.max()! }

  func testLoudnessIsBroughtToTheMiddle() {
    for (input, want, allowed) in [(85.0, -20.0, 1.0), (95, -20, 1), (105, -20, 1), (60, -20, 1), (30, -20, 1), (120, -10, 1.5)] {
      var level = SoundLevel()
      let got = full(play(&level, input, seconds: 12).suffix(24_000))
      measured("level \(input) dB: out \(got) dBFS, want \(want)")
      XCTAssertEqual(got, want, accuracy: allowed, "\(input) dB")
    }
  }

  func testWithoutAutomatic() {
    for (input, want) in [(100.0, -20.0), (80, -40)] {
      var level = SoundLevel()
      level.automatic = false
      let got = full(play(&level, input, seconds: 2).suffix(24_000))
      measured("fixed level \(input) dB: out \(got) dBFS, want \(want)")
      XCTAssertEqual(got, want, accuracy: 0.5)
    }
  }

  func testASuddenLoudSoundIsHeldAndFollowed() {
    var level = SoundLevel()
    let before = play(&level, 80, seconds: 10), after = play(&level, 110, seconds: 2)
    let settled = full(after[67_200..<72_000])
    measured("80 to 110 dB: peak \(peak(after)), \(settled) dBFS from 1.4 to 1.5 s, before \(full(before.suffix(24_000)))")
    XCTAssertLessThanOrEqual(peak(after), 0.9)
    XCTAssertEqual(settled, -20, accuracy: 2)
  }

  /// An engine that stops does not leave its last whisper behind as loud as it was. A fire that goes on alone comes up in the end.
  func testWhatIsLeftBehindComesUpSlowly() {
    var level = SoundLevel()
    _ = play(&level, 95, seconds: 3)
    let soon = full(play(&level, 45, seconds: 4).suffix(24_000)), late = full(play(&level, 45, seconds: 50).suffix(24_000))
    measured("95 to 45 dB: \(soon) dBFS after 4 s, \(late) after 54 s")
    XCTAssertLessThan(soon, -42)
    XCTAssertEqual(late, -20, accuracy: 1)
  }

  func testSingleClicksAreHeld() {
    var level = SoundLevel()
    _ = play(&level, 90, seconds: 3)
    var worst: Float = 0
    // At the beginning, the middle and the end of a piece, one after another and two close together.
    for place in [0, 100, 255, 256 * 3 + 47, 256 * 5 + 208] {
      let out = play(&level, 90, seconds: 1, clicks: [place: 200])
      worst = max(worst, peak(out))
      measured("click at \(place): peak \(peak(out))")
    }
    let two = play(&level, 90, seconds: 1, clicks: [1000: 200, 1030: -200, 5000: -200, 5048: 200])
    worst = max(worst, peak(two))
    measured("four clicks: peak \(peak(two))")
    XCTAssertLessThanOrEqual(worst, 0.9)
  }

  func testVolume() {
    var whole = SoundLevel(), half = SoundLevel(), none = SoundLevel()
    half.volume = 0.5
    none.volume = 0
    let a = play(&whole, 95, seconds: 1)
    at = 0
    let b = play(&half, 95, seconds: 1)
    at = 0
    let c = play(&none, 95, seconds: 1)
    measured("volume 0.5: \(full(a) - full(b)) dB less")
    XCTAssertGreaterThan(peak(a), 0.05)
    XCTAssertEqual(b, a.map { $0 * 0.5 })
    XCTAssertTrue(c.allSatisfy { $0 == 0 })
  }

  func testSilenceStaysSilent() {
    for automatic in [true, false] {
      var level = SoundLevel()
      level.automatic = automatic
      for _ in 0..<1000 {
        var sound = [[Float]](repeating: [Float](repeating: 0, count: 256), count: 2)
        level.play(&sound)
        XCTAssertTrue(sound.allSatisfy { $0.allSatisfy { $0 == 0 } })
        XCTAssertTrue(level.gain.isFinite)
        XCTAssertTrue(level.loudness.isFinite)
      }
      measured("silence, automatic \(automatic): gain \(level.gain), loudness \(level.loudness)")
    }
  }
}
