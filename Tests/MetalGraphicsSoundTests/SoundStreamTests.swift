import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsSound

/// The sound piece by piece. The tone is 440 Hz, the listener 2 m from it.
final class SoundStreamTests: XCTestCase {
  private static let step = Double(SoundStream.piece) / 400
  private let near = SoundListener([2, 0, 0])

  private func step(_ x: ArraySlice<Float>) -> Float { zip(x, x.dropFirst()).map { abs($0 - $1) }.max()! }

  func testAnEvenClockGivesACleanSine() throws {
    let player = SoundPlayer(try toneTrack(to: 320))
    var stream = SoundStream(), out = [Float]()
    for i in 0..<375 { out += stream.next(30 + Double(i) * Self.step, [player], listener: near)[0] }
    let found = fit(out.dropFirst(4800), 440)
    measured("even clock: amplitude \(found.amplitude) Pa, residue \(found.residue) dB below")
    XCTAssertGreaterThan(found.residue, 50)
  }

  /// A listener without a way to its right ear is a single microphone: 1 Pa at 1 m is 0.5 Pa at 2 m, the same on both channels.
  func testAListenerWithoutEarsIsAMicrophone() throws {
    let player = SoundPlayer(try toneTrack(to: 200))
    var stream = SoundStream(), out = [[Float]]([[], []])
    for i in 0..<100 {
      let piece = stream.next(30 + Double(i) * Self.step, [player], listener: near)
      for c in 0..<2 { out[c] += piece[c] }
    }
    let left = fit(out[0].dropFirst(4800), 440).amplitude, right = fit(out[1].dropFirst(4800), 440).amplitude
    measured("microphone in the stream at 2 m: left \(left) Pa, right \(right) Pa")
    XCTAssertEqual(left, 0.5, accuracy: 0.01)
    XCTAssertEqual(right, 0.5, accuracy: 0.01)
  }

  func testJumpsDoNotClick() throws {
    let player = SoundPlayer(try toneTrack(to: 600))
    var stream = SoundStream(), out = [Float](), clock = 60.0, listener = near
    func play(_ pieces: Int) {
      for _ in 0..<pieces {
        out += stream.next(clock, [player], listener: listener)[0]
        clock += Self.step
      }
    }
    play(100)
    let steady = step(out[9600...])
    clock += 60
    play(50)
    clock = 0
    play(100)
    listener = SoundListener([52, 0, 0])
    play(100)
    listener = near
    play(100)
    let worst = step(out[...])
    measured("jumps: largest step \(worst), of the steady tone \(steady), \(worst / steady) times")
    XCTAssertLessThanOrEqual(worst, 2 * steady)
    XCTAssertGreaterThan(out.suffix(4800).map { abs($0) }.max()!, 0.4)
  }

  func testKeepsUpWithAFasterClock() throws {
    let player = SoundPlayer(try toneTrack(to: 2500))
    var stream = SoundStream(), out = [Float](), worst = 0.0, last = 0.0
    for i in 0..<3750 {
      let wanted = 30 + Double(i) * Self.step * 1.001
      out += stream.next(wanted, [player], listener: near)[0]
      // Where it is now is where the next piece begins.
      last = abs(try XCTUnwrap(stream.at) - (wanted + Self.step * 1.001))
      worst = max(worst, last)
    }
    let found = pitches(Array(out.dropFirst(4800)), cycles: 10)
    let low = found.min()!, high = found.max()!
    measured("fast clock: \(last) ticks behind after 20 s (at most \(worst)), pitch \(low) to \(high) Hz (\((low / 440 - 1) * 100) %, \((high / 440 - 1) * 100) %)")
    XCTAssertLessThan(last, 0.5)
    XCTAssertGreaterThan(low, 440 * (1 - 0.0035))
    XCTAssertLessThan(high, 440 * (1 + 0.0035))
  }

  func testAStoppedClockFadesToSilence() throws {
    let player = SoundPlayer(try toneTrack(to: 200))
    var stream = SoundStream()
    for i in 0..<60 { _ = stream.next(30 + Double(i) * Self.step, [player], listener: near) }
    let fade = stream.next(nil, [player], listener: near)[0]
    let after = stream.next(nil, [player], listener: near)
    let head = fade.prefix(48).map { abs($0) }.max()!, tail = fade.suffix(16).map { abs($0) }.max()!
    measured("stop: fading piece begins at \(head), ends at \(tail) Pa")
    XCTAssertGreaterThan(fade.map { abs($0) }.max()!, 0.1)
    XCTAssertLessThan(tail, 0.02)
    XCTAssertTrue(after.allSatisfy { $0.allSatisfy { $0 == 0 } })
    XCTAssertFalse(stream.rings)
    XCTAssertNil(stream.at)
  }

  func testSilentUntilTheTrackIsWorkedOut() throws {
    let run = try MachineRun(wheel())
    _ = run.reading(at: 300)
    let track = try XCTUnwrap(SoundTrack(run, tone: 440))
    XCTAssertTrue(track.work(to: 20))
    var stream = SoundStream()
    for i in 0..<3 {
      let out = stream.next(100 + Double(i) * Self.step, [SoundPlayer(track)], listener: near)
      XCTAssertTrue(out.allSatisfy { $0.allSatisfy { $0 == 0 } })
      XCTAssertEqual(stream.missing, 1)
    }
    var loud: Float = 0
    for i in 3..<13 {
      let wanted = 100 + Double(i) * Self.step
      XCTAssertTrue(track.work(to: stream.needs(wanted)))
      loud = stream.next(wanted, [SoundPlayer(track)], listener: near)[0].map { abs($0) }.max()!
      XCTAssertEqual(stream.missing, 0, "worked as far as it needs")
    }
    measured("missing: back at \(loud) Pa")
    XCTAssertGreaterThan(loud, 0.1)
  }

  func testAListenerMovedInStepsSoundsEven() throws {
    let player = SoundPlayer(try toneTrack(to: 500))
    var stream = SoundStream(), out = [Float]()
    for i in 0..<560 {
      let place = 2 + 0.25 * Double(i * SoundStream.piece / 800)
      out += stream.next(60 + Double(i) * Self.step, [player], listener: SoundListener([place, 0, 0]))[0]
    }
    let even = 440 * (1 - 15.0 / 340.3), running = Array(out.dropFirst(14_400))
    func worst(_ cycles: Int) -> Double { pitches(running, cycles: cycles).map { abs($0 / even - 1) }.max()! }
    let found = pitches(running, cycles: 4)
    measured(
      "stepping listener: want \(even) Hz, mean \(found.reduce(0, +) / Double(found.count)) Hz, worst over 1 cycle \(worst(1) * 100) %, "
        + "over 4 cycles \(worst(4) * 100) %, over 10 cycles \(worst(10) * 100) %")
    XCTAssertLessThan(worst(4), 0.007)
  }
}
