import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsMachines
@testable import MetalGraphicsSound

private let turn = Double.pi / 180
/// Teeth of the first gear, and teeth of the second for each of them.
private let teeth = 30.0, ratio = 1.5

/// Two gears in one case: the first held at so many turns a second, the second braked with so many N·m.
private func pair(turns: Double = 40, load: Double = 20, overlap: Double = 0, timeScale: Double? = nil) -> MachineModel {
  let w = turns * 2 * .pi, pitch = 0.006, r = pitch * teeth / (2 * .pi)
  var one = MachineBody.rotor("one", inertia: 0.02, speed: w)
  var two = MachineBody.rotor("two", at: [r * (1 + ratio), 0, 0], inertia: 0.02, speed: -w / ratio)
  (one.speed, two.speed) = (w, -w / ratio)
  var couplings: [MachineCoupling] = [
    .governor(0, torque: 400, gain: w, control: 0),
    .gears(GearMesh(0, 1, radii: [r, r * ratio], backlash: 5e-5, stiffness: 2e8, pitch: pitch, contactRatio: 1.6, overlap: overlap, approach: 0.004, span: 0.02)),
  ]
  if load > 0 { couplings.append(.brake(1, torque: load, control: nil, grounded: false)) }
  var model = MachineModel(bodies: [one, two], couplings: couplings, controls: [MachineControl("speed", 1)], gravity: .zero)
  if let timeScale {
    model.controls.append(MachineControl("time", timeScale))
    model.timeScale = 1
  }
  model.voice = MachineVoice(cases: [.init("box", place: .zero, works: [1])])
  return model
}

/// A gear that turns at 60 rad/s past its standing shaft. A control of 1 pushes the slide of its dogs in with 100 N.
private func dogs(speed: Double) -> MachineModel {
  var model = MachineModel(
    bodies: [.rotor("gear", inertia: 0.5), .rotor("shaft", inertia: 5), MachineBody("slide", slides: true, axis: [0, 0, 1], mass: 0.5)],
    couplings: [
      .dogs(MachineDogs(0, on: 1, slide: 2, count: 5, play: 20 * turn, radius: 0.025, from: 0.002, number: 1)),
      .stop(2, limit: 0.006, above: true, stiffness: 1e7, damping: 300), .motor(2, torque: 100, speed: 1e6, control: 0),
    ], controls: [MachineControl("push", 0)], gravity: .zero)
  model.bodies[0].speed = speed
  model.voice = MachineVoice(cases: [.init("box", place: .zero, works: [0])])
  return model
}

/// A shaft held at 100 rad/s and a clutch of 100 N·m to a second one, braked with so many.
private func clutch(brake: Double) -> MachineModel {
  var model = MachineModel(
    bodies: [.rotor("in", inertia: 0.05, speed: 100), .rotor("out", inertia: 0.05, speed: brake > 100 ? 0 : 100)],
    couplings: [
      .governor(0, torque: 400, gain: 100, control: 0), .clutch(0, 1, torque: 100, control: nil), .brake(1, torque: brake, control: nil, grounded: false),
    ], controls: [MachineControl("speed", 1)], gravity: .zero)
  model.voice = MachineVoice(cases: [.init("box", place: .zero, works: [1])])
  return model
}

/// What the case gives, and the run it comes from, up to a tick.
private func heard(_ model: MachineModel, ticks: Int, controls: MachineRun.Controls? = nil) throws -> (sound: [Float], run: MachineRun) {
  let run = try MachineRun(model, controls: controls)
  _ = run.reading(at: ticks + 2)
  let track = try XCTUnwrap(SoundTrack(run))
  XCTAssertTrue(track.work(to: ticks))
  XCTAssertEqual(track.sources.map(\.name), ["box"])
  let count = track.reading { Int($0.time(at: Double(ticks)) * 48_000) - 1024 }
  return (samples(track, count: count), run)
}
/// The second second of the machine's time.
private func second(_ x: [Float]) -> [Float] { Array(x[48_000..<96_000]) }
/// The strongest note near the one the teeth should give.
private func hum(_ x: [Float], _ hertz: Double) throws -> SoundMeasure.Note { try XCTUnwrap(SoundMeasure(x).note(from: 0.9 * hertz, to: 1.1 * hertz)) }

final class GearSoundTests: XCTestCase {
  func testTheStiffnessSwingsAsTheTeethAreCut() {
    for k in 0..<8 {
      XCTAssertEqual(GearSound.waves(2, 0)[k], 0, accuracy: 1e-12, "two pairs always, \(k + 1)")
      XCTAssertEqual(GearSound.waves(1.6, 1)[k], 0, accuracy: 1e-12, "a whole pitch along the width, \(k + 1)")
    }
    XCTAssertEqual(GearSound.waves(1.6, 0)[0], 2 * sin(1.6 * .pi) / (1.6 * .pi), accuracy: 1e-12)
  }

  func testGearsHumAtTheRateOfTheirTeeth() throws {
    for turns in [20.0, 40, 60] {
      let (sound, run) = try heard(pair(turns: turns), ticks: 250)
      let angles = [120, 240].map { run.reading(at: $0).reading.positions[0] }
      let real = (angles[1] - angles[0]) / (2 * .pi), want = teeth * real
      XCTAssertEqual(real, turns, accuracy: 0.02 * turns)
      let note = try hum(second(sound), want), all = try XCTUnwrap(SoundMeasure(second(sound)).notes(1).first)
      measured("gears at \(real) turns/s: note \(note.hertz) Hz at \(note.level) dB, expected \(want); strongest of all \(all.hertz) Hz at \(all.level) dB")
      XCTAssertEqual(note.hertz, want, accuracy: 1e-3 * want, "\(turns)")
    }
  }

  func testTheNoteOfTheTeethIsKnownFromTheSpeeds() throws {
    for (scale, want) in [(nil, 1200.0), (0.25, 300)] as [(Double?, Double)] {
      let run = try MachineRun(pair(timeScale: scale))
      _ = run.reading(at: 125)
      let track = try XCTUnwrap(SoundTrack(run))
      XCTAssertTrue(track.work(to: 122))
      let notes = track.notes(at: 120)
      XCTAssertEqual(notes.map(\.name), ["box teeth"])
      XCTAssertEqual(notes.first?.kind, .teeth)
      XCTAssertEqual(notes.first?.hertz ?? 0, want, accuracy: 0.02 * want, "as it is heard")
      XCTAssertEqual(track.notes(at: 4000), [], "not known yet")
    }
    let idle = try MachineRun(pair(load: 0))
    _ = idle.reading(at: 125)
    let track = try XCTUnwrap(SoundTrack(idle))
    XCTAssertTrue(track.work(to: 122))
    XCTAssertEqual(track.notes(at: 120), [], "teeth that pass nothing on")
  }

  func testTwiceTheTorqueIsSixDecibelsLouder() throws {
    let levels = try [20.0, 40].map { try hum(second(heard(pair(load: $0), ticks: 250).sound), teeth * 40).level }
    measured("gears with 20 and 40 N·m: \(levels) dB, \(levels[1] - levels[0]) dB more")
    XCTAssertEqual(levels[1] - levels[0], 6, accuracy: 1)
  }

  func testSlantedTeethAreQuieter() throws {
    let levels = try [0.0, 1.2].map { try hum(second(heard(pair(overlap: $0), ticks: 250).sound), teeth * 40).level }
    measured("straight and slanted teeth: \(levels) dB, \(levels[0] - levels[1]) dB quieter")
    XCTAssertGreaterThanOrEqual(levels[0] - levels[1], 10)
  }

  func testGearsThatPassNothingOnAreSilent() throws {
    let (sound, run) = try heard(pair(load: 0), ticks: 250)
    let most = sound.map { abs($0) }.max()!, speeds = run.reading(at: 240).reading.speeds
    measured("gears without load: most \(most) Pa, speeds \(speeds)")
    XCTAssertEqual(speeds[1], -speeds[0] / ratio, accuracy: 0.01)
    XCTAssertEqual(most, 0)
  }

  func testDogsKnockAsTheyEngage() throws {
    let (sound, run) = try heard(dogs(speed: 60), ticks: 720, controls: { tick, out in out[0] = tick >= 60 ? 1 : 0 })
    var loudest = (at: 0, level: -Double.infinity)
    for from in stride(from: 0, to: sound.count - 240, by: 48) {
      let level = decibels(sound[from..<from + 240])
      if level > loudest.level { loudest = (from, level) }
    }
    let later = decibels(sound[(loudest.at + 24_000)..<(loudest.at + 24_240)])
    let before = decibels(sound[0..<23_000]), long = decibels(sound[(sound.count - 24_000)...])
    let reading = run.reading(at: 720).reading
    measured("dogs: loudest 5 ms \(loudest.level) dB at \(Double(loudest.at) / 48_000) s, 0.5 s later \(later) dB; before \(before) dB, the last half second \(long) dB; gear \(reading.gear ?? -1), speeds \(reading.speeds)")
    XCTAssertEqual(reading.gear, 1)
    XCTAssertGreaterThan(Double(loudest.at) / 48_000, 0.49)
    XCTAssertGreaterThanOrEqual(loudest.level - later, 15)
    XCTAssertLessThan(before, 20)
    XCTAssertLessThan(long, 20)
  }

  func testASlippingClutchHissesAndALockedOneDoesNot() throws {
    let slipping = try heard(clutch(brake: 1000), ticks: 250), locked = try heard(clutch(brake: 50), ticks: 250)
    XCTAssertEqual(slipping.run.reading(at: 240).reading.speeds[1], 0, accuracy: 1e-3)
    XCTAssertEqual(locked.run.reading(at: 240).reading.speeds[1], 100, accuracy: 1)
    let octaves = SoundMeasure(second(slipping.sound)).octaves.filter { [2000, 4000].contains($0.middle) }.map(\.level)
    let levels = [slipping, locked].map { SoundMeasure(second($0.sound)).level }
    measured("clutch: slipping \(levels[0]) dB, octaves 2 and 4 kHz \(octaves); locked \(levels[1]) dB")
    // The lowest note of so small a case is at 1.3 kHz: below that it lets next to nothing out.
    XCTAssertEqual(octaves.count, 2)
    XCTAssertLessThanOrEqual(octaves.max()! - octaves.min()!, 15)
    XCTAssertGreaterThan(levels[0], 20)
    XCTAssertLessThan(levels[1], levels[0] - 20)
  }

  func testSlowedDownTheTapeIsTheSameInTheMachinesTime() throws {
    let whole = try heard(pair(timeScale: 1), ticks: 250).sound, slow = try heard(pair(timeScale: 0.25), ticks: 1000).sound
    let a = try hum(second(whole), teeth * 40), b = try hum(second(slow), teeth * 40)
    let levels = [whole, slow].map { SoundMeasure(second($0)).level }
    measured("time scale 1 and 0.25: \(a.hertz) and \(b.hertz) Hz, note \(a.level) and \(b.level) dB, all \(levels[0]) and \(levels[1]) dB, samples \(whole.count) and \(slow.count)")
    XCTAssertEqual(b.hertz, a.hertz, accuracy: 1e-3 * a.hertz)
    XCTAssertEqual(b.level, a.level, accuracy: 0.5)
    XCTAssertEqual(levels[1], levels[0], accuracy: 0.5)
  }

  func testListeningChangesNothing() throws {
    let heardRun = try MachineRun(pair()), alone = try MachineRun(pair())
    let track = try XCTUnwrap(SoundTrack(heardRun))
    for tick in 0...240 {
      let a = heardRun.reading(at: tick).reading
      // As far as is known by now.
      track.work(to: tick)
      XCTAssertEqual(a.positions, alone.reading(at: tick).reading.positions, "tick \(tick)")
    }
    XCTAssertGreaterThanOrEqual(track.known, 230, "it did listen")
  }
}
