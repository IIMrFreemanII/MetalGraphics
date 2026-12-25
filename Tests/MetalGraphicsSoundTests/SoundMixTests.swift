import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsSound

/// The mixer, the level of every group, the columns of the spectrum and the notes that the speeds give.
final class SoundMixTests: XCTestCase {
  func testAMixIsAsItReallyIsUntilItIsSet() throws {
    var mix = SoundMix()
    XCTAssertEqual(SoundGroup.allCases.map(mix.gain), [Float](repeating: 1, count: SoundGroup.allCases.count))
    mix[.exhaust].level = -6
    mix[.wind].muted = true
    mix[.gears].level = 40
    XCTAssertEqual(mix.gain(.exhaust), 0.501, accuracy: 0.001)
    XCTAssertEqual(mix.gain(.wind), 0)
    XCTAssertEqual(mix[.gears].level, 12, "no more than the most")
    mix[.gears].level = .nan
    XCTAssertEqual(mix[.gears], SoundMix.Strip())
    let saved = try JSONEncoder().encode(mix)
    XCTAssertEqual(try JSONDecoder().decode(SoundMix.self, from: saved), mix)
    XCTAssertEqual(String(decoding: try JSONEncoder().encode(SoundMix()), as: UTF8.self), "{}")
    // What a later version adds takes nothing away here, and what is set back is as if it had never been set.
    let later = try JSONDecoder().decode(SoundMix.self, from: Data(#"{"horn": {"level": 3}, "exhaust": {"level": -6}, "wind": {"muted": true}}"#.utf8))
    XCTAssertEqual(later, mix)
    mix[.exhaust] = .init()
    mix[.wind].muted = false
    XCTAssertEqual(mix, SoundMix())
  }

  func testAStreamThatMeasuresSoundsTheSameAndAddsUp() throws {
    let drive = try Drive(smallCar(speed: 20, front: 3000, rear: 100, brake: 1, drag: 0.7), ticks: 150)
    var player = SoundPlayer(drive.track, ground: 0)
    for s in player.gains.indices where drive.track.sources[s].group == .brakes { player.gains[s] = 0 }
    let listener = SoundListener([8, 1.2, 4], right: [0, 0, 1])
    var plain = SoundStream(), exact = SoundStream()
    exact.measures = true
    var sums = [SoundGroup: Double](), all = 0.0
    for k in 0..<180 {
      let at = 20 + Double(k) * SoundStream.step
      let a = plain.next(at, [player], listener: listener), b = exact.next(at, [player], listener: listener)
      for c in 0..<2 { for i in a[c].indices { XCTAssertEqual(a[c][i], b[c][i], accuracy: 1e-4) } }
      XCTAssertTrue(plain.groups.isEmpty)
      XCTAssertNil(exact.groups[.brakes], "its gains are 0")
      for (g, power) in exact.groups { sums[g, default: 0] += power }
      all += b.reduce(0) { $0 + $1.reduce(0) { $0 + Double($1 * $1) } } / Double(2 * SoundStream.piece)
    }
    XCTAssertEqual(Set(sums.keys), [.tyres, .wind, .road])
    // Sounds of different origin add up by their power.
    XCTAssertEqual(10 * log10(sums.values.reduce(0, +) / all), 0, accuracy: 0.5)
    XCTAssertGreaterThan(sums[.tyres]!, 100 * sums[.wind]!, "locked wheels")
    _ = exact.next(nil, [player], listener: listener)
    XCTAssertTrue(exact.groups.isEmpty)
  }

  func testASpectrumShowsANoteInItsRowWithItsLevel() {
    let spectrum = SoundSpectrum()
    for hertz in [40.0, 141, 1000, 8000] {
      spectrum.reset()
      let sine = (0..<24_000).map { Float(sin(2 * .pi * hertz * Double($0) / Air.rate)) }
      var columns = [[Float]]()
      // In pieces of another length than its own.
      for from in stride(from: 0, to: sine.count, by: 256) {
        let part = Array(sine[from..<min(sine.count, from + 256)])
        spectrum.add([part, part]) { columns.append($0) }
      }
      XCTAssertEqual(columns.count, 20, "forty a second")
      let last = columns.last!, top = last.indices.max { last[$0] < last[$1] }!
      XCTAssertEqual(Double(top), SoundSpectrum.row(hertz), accuracy: hertz < 100 ? 3 : 1, "\(hertz) Hz")
      // A sine of 1 Pa has 91 dB. Between two bins the window gives up to 1.4 dB less.
      XCTAssertEqual(Double(last[top]), 90.97, accuracy: 1.6, "\(hertz) Hz")
      let far = last.indices.filter { abs($0 - top) > 40 }.map { last[$0] }.max()!
      XCTAssertLessThan(far, last[top] - 60, "\(hertz) Hz")
    }
    var silent = [Float]()
    spectrum.reset()
    spectrum.add([[Float](repeating: 0, count: 1200)]) { silent = $0 }
    XCTAssertLessThan(silent.max()!, 0)
  }
}
