import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsSound

private let radius = 0.29

/// One tyre alone, a second of it after a tenth of a second to begin. `water` in mm, or nil for a road that is always dry.
private func tyre(
  kmh: Double = 0, load: Double = 3000, use: Double = 0, across: Double = 0, force: Double = 0, water: Double? = nil, seconds: Double = 1
) -> [Float] {
  let memory = SoundMemory()
  var ear = SoundEar()
  let sound = TyreSound(memory, &ear, wheel: 0, radius: radius, water: water == nil ? nil : 0)
  let told: [MachineSign: Double] = [
    .wheel(0, .load): load, .wheel(0, .slipAcross): across, .wheel(0, .forceAcross): force, .wheel(0, .use): use,
    .wheel(0, .speed): kmh / 3.6 / radius, .control(0): water ?? 0,
  ]
  let x = play(memory, ear.signs.map { told[$0] ?? 0 }, samples: 4800 + Int(48_000 * seconds)) { m, span, out in sound.add(m, span, into: out) }
  return Array(x.dropFirst(4800))
}
/// A tyre that slides sideways with all of its grip used.
private func slide(_ speed: Double, use: Double = 1, water: Double? = nil) -> [Float] {
  tyre(use: use, across: speed, force: -3000, water: water)
}
private func octave(_ x: [Float], _ middle: Double) -> Double { SoundMeasure(x).octaves.first { $0.middle == middle }!.level }

final class TyreSoundTests: XCTestCase {
  func testATyreThatRollsMeetsTheTable() {
    let at = [63.0, 125, 250, 500, 1000, 2000, 4000, 8000]
    let a = [79.7, 85.7, 84.5, 90.2, 97.3, 93.9, 84.1, 74.3], b = [30.0, 41.5, 38.9, 25.7, 32.5, 37.2, 39.0, 40.0]
    for v in [50.0, 80] {
      let x = tyre(kmh: v, load: 3200, seconds: 2)
      var text = ""
      for i in 1...6 {
        let want = a[i] + b[i] * log10(v / 70) - 8 - 20 * log10(1.85) - 6.02, got = octave(x, at[i])
        text += " \(at[i]) Hz \(String(format: "%.1f", got)) (table \(String(format: "%.1f", want)))"
        XCTAssertEqual(got, want, accuracy: 3, "\(v) km/h, \(at[i]) Hz")
      }
      measured("rolling \(v) km/h:\(text)")
    }
  }

  func testTenTimesTheSpeedIsThirtyToFortyDecibelsMore() {
    let slow = SoundMeasure(tyre(kmh: 10, load: 3200)).level, fast = SoundMeasure(tyre(kmh: 100, load: 3200)).level
    measured("rolling 10 km/h \(slow) dB, 100 km/h \(fast) dB, \(fast - slow) dB more")
    XCTAssertGreaterThanOrEqual(fast - slow, 30)
    XCTAssertLessThanOrEqual(fast - slow, 40)
  }

  func testATyreThatStandsIsSilent() {
    let x = tyre(load: 3200)
    measured("standing: \(decibels(x)) dB, peak \(peak(x)) Pa")
    XCTAssertLessThan(decibels(x), 0)
  }

  func testATyreThatSlidesSquealsAtItsNote() throws {
    for speed in [1.0, 2, 4] {
      let note = try XCTUnwrap(SoundMeasure(slide(speed)).note(from: 200, to: 4000))
      let low = SoundMeasure(slide(speed, use: 0.5)).note(from: 200, to: 4000)?.level ?? -200
      measured("squeal at \(speed) m/s: \(note.hertz) Hz \(note.level) dB, with half its grip used \(low) dB")
      XCTAssertGreaterThanOrEqual(note.hertz, 500, "\(speed)")
      XCTAssertLessThanOrEqual(note.hertz, 1100, "\(speed)")
      XCTAssertGreaterThanOrEqual(note.level - low, 10, "\(speed)")
    }
  }

  func testMoreSlidingIsLouder() {
    let levels = [0.1, 0.3, 1].map { SoundMeasure(slide($0)).level }
    measured("sliding 0.1, 0.3 and 1 m/s: \(levels) dB")
    XCTAssertLessThan(levels[0], levels[1])
    XCTAssertLessThan(levels[1], levels[2])
  }

  func testWaterStopsTheSquealAndHisses() {
    for speed in [1.0, 2, 4] {
      let dry = slide(speed), wet = slide(speed, water: 3)
      let octaves = [500.0, 1000].map { (octave(dry, $0), octave(wet, $0)) }
      measured("sliding \(speed) m/s, octaves 500 and 1000 Hz dry and with 3 mm: \(octaves)")
      for (d, w) in octaves { XCTAssertGreaterThanOrEqual(d - w, 6, "\(speed) m/s") }
    }
    let dry = octave(tyre(kmh: 80, load: 3200), 4000), wet = octave(tyre(kmh: 80, load: 3200, water: 3), 4000)
    measured("rolling 80 km/h, 4 kHz: dry \(dry) dB, with 3 mm \(wet) dB")
    XCTAssertGreaterThanOrEqual(wet - dry, 6)
  }

  func testTheSameToldGivesTheSameSamples() {
    let a = tyre(kmh: 40, use: 1, across: 2, force: -3000, water: 0.2), b = tyre(kmh: 40, use: 1, across: 2, force: -3000, water: 0.2)
    XCTAssertGreaterThan(peak(a), 0)
    XCTAssertEqual(a, b)
  }

  private static let corners = ["Front left", "Front right", "Rear left", "Rear right"]
  /// Front brakes far stronger than the tyres hold, rear ones weak, at 20 m/s.
  private static let locking = Result { try Drive(smallCar(speed: 20, front: 3000, rear: 100, brake: 1), ticks: 150) }

  func testOnlyTheWheelsThatLockSqueal() throws {
    let drive = try Self.locking.get()
    let turns = drive.run.reading(at: 120).reading.speeds[0..<4].map { $0 }
    let uses = drive.run.reading(at: 120).reading.vehicle!.corners.map(\.use)
    let levels = try Self.corners.map { decibels(try drive.sound("\($0) tyre")[24_000..<48_000]) }
    measured("braking from 20 m/s: wheels turn at \(turns) rad/s, use \(uses), tyres \(levels) dB")
    XCTAssertLessThan(abs(turns[0]) + abs(turns[1]), 1, "the front wheels lock")
    XCTAssertGreaterThan(min(abs(turns[2]), abs(turns[3])), 20, "the rear wheels roll")
    XCTAssertGreaterThanOrEqual(min(levels[0], levels[1]) - max(levels[2], levels[3]), 15)
  }

  func testABrakeIsHeardAtItsWheelWhileItRubs() throws {
    // Brakes that do not lock: on until tick 90, then off; on again from tick 180 until long after it stands.
    let drive = try Drive(smallCar(speed: 4, front: 150, rear: 150), ticks: 600, controls: { tick, out in
      (out[carSteer], out[carBrake]) = (0, tick < 90 || tick >= 180 ? 1 : 0)
    })
    let readings = (0..<drive.ticks).map { drive.run.reading(at: $0).reading }
    let stands = try XCTUnwrap((180..<drive.ticks).first { t in readings[t...].allSatisfy { abs($0.speeds[0]) < 1e-3 && abs($0.speeds[2]) < 1e-3 } }, "never stands")
    XCTAssertGreaterThan(readings[89].speeds[0].magnitude, 5, "it rolls while it brakes")
    for name in Self.corners {
      let x = try drive.sound("\(name) brake")
      let on = x[4800..<36_000], off = x[(100 * 400)..<(180 * 400)], still = x[((stands + 60) * 400)...]
      measured("\(name) brake: rubbing \(decibels(on)) dB; off: peak \(peak(off)) Pa; standing from tick \(stands): peak \(peak(still)) Pa")
      XCTAssertGreaterThan(decibels(on), 30, name)
      XCTAssertEqual(peak(off), 0, "\(name), brake off")
      XCTAssertEqual(peak(still), 0, "\(name), standing")
    }
  }
}
