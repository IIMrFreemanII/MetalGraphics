import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsSound

/// Numbers for the report.
func measured(_ text: String) { print("MEASURE " + text) }

/// A level in dB of a stretch of sound in Pa, by its mean square.
func decibels(_ x: some Collection<Float>) -> Double {
  let mean = x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)
  return 10 * log10(mean / 4e-10)
}
/// The level of a sine of this amplitude.
func sineDecibels(_ amplitude: Double) -> Double { 20 * log10(amplitude / 2.0.squareRoot() / 2e-5) }

/// The sine at a frequency that lies closest to a stretch: amplitude, phase, and how much is left when it is taken out, in dB below it.
func fit(_ x: some Collection<Float>, _ hertz: Double) -> (amplitude: Double, phase: Double, residue: Double) {
  let w = 2 * Double.pi * hertz / 48_000
  var ss = 0.0, cc = 0.0, sc = 0.0, xs = 0.0, xc = 0.0
  for (n, v) in x.enumerated() {
    let s = sin(w * Double(n)), c = cos(w * Double(n))
    ss += s * s
    cc += c * c
    sc += s * c
    xs += Double(v) * s
    xc += Double(v) * c
  }
  let d = ss * cc - sc * sc, a = (xs * cc - xc * sc) / d, b = (xc * ss - xs * sc) / d
  var left = 0.0, all = 0.0
  for (n, v) in x.enumerated() {
    let r = Double(v) - a * sin(w * Double(n)) - b * cos(w * Double(n))
    left += r * r
    all += Double(v) * Double(v)
  }
  return (hypot(a, b), atan2(b, a), 10 * log10(all / max(left, 1e-30)))
}

/// Where the sound goes up through zero, in samples.
func crossings(_ x: [Float]) -> [Double] {
  x.indices.dropFirst().compactMap { i in x[i - 1] < 0 && x[i] >= 0 ? Double(i - 1) + Double(x[i - 1] / (x[i - 1] - x[i])) : nil }
}
/// The pitch over every run of so many cycles.
func pitches(_ x: [Float], cycles: Int) -> [Double] {
  let c = crossings(x)
  guard c.count > cycles else { return [] }
  return (cycles..<c.count).map { Double(cycles) * 48_000 / (c[$0] - c[$0 - cycles]) }
}

/// A machine that only turns. With a tone it sounds a sine of 1 Pa at 1 m from its middle.
func wheel() -> MachineModel { MachineModel(bodies: [.rotor("wheel", inertia: 0.02, speed: 10)], couplings: []) }

/// A tone track that is worked out up to a tick.
func toneTrack(_ hertz: Double = 440, to tick: Int) throws -> SoundTrack {
  let run = try MachineRun(wheel())
  _ = run.reading(at: tick + 2)
  let track = try XCTUnwrap(SoundTrack(run, tone: hertz))
  XCTAssertTrue(track.work(to: tick))
  return track
}

/// The samples of a source from the first on.
func samples(_ track: SoundTrack, _ source: Int = 0, from: Int = 0, count: Int) -> [Float] {
  track.reading { tape in
    var out = [Float]()
    tape.samples(source, from: from, into: &out, count: count)
    return Array(out.prefix(count))
  }
}

/// One cylinder that fires: crank, rod, piston, and a cam at half speed for each valve. Controls: speed, ignition, silencer.
func firingEngine(timeScale: Bool = false) -> MachineModel {
  var bodies = [
    MachineBody("crank", mass: 4, inertia: simd_double3x3(diagonal: [0.02, 0.02, 0.06]), speed: 314),
    MachineBody("rod", on: 0, at: [0, 0.0336, 0], mass: 0.35, center: [0, 0.035, 0], inertia: simd_double3x3(diagonal: [9e-4, 1e-4, 1e-3])),
    MachineBody("piston", slides: true, at: [0, 0.1571, 0], axis: [0, 1, 0], mass: 0.32),
  ]
  var couplings: [MachineCoupling] = [.rod(1, crank: 0, piston: 2, length: 0.1235)]
  let turn = Double.pi / 180
  for (i, times) in [(330.0, 640.0), (115.0, 390.0)].enumerated() {
    bodies.append(.rotor("cam \(i)", inertia: 1e-3, speed: 157))
    bodies.append(MachineBody("valve \(i)", slides: true, axis: [0, -1, 0], mass: 0.05))
    let cam = 3 + 2 * i, valve = cam + 1
    couplings += [
      .governor(cam, torque: 1000, gain: 157, control: 0),
      .cam(cam, follower: valve, lift: CamLift(height: 0.009, center: (times.0 + times.1) / 4 * turn, duration: (times.1 - times.0) / 2 * turn), stiffness: 3e7, damping: 300),
      .stop(valve, limit: 0, above: false, stiffness: 6e7, damping: 900), .spring(valve, rate: 34_000, preload: 300, damping: 4),
    ]
  }
  var cylinder = MachineCylinder(crank: 0, piston: 2, bore: 0.087, compression: 8.5)
  (cylinder.intake, cylinder.exhaust, cylinder.ignition) = (4, 6, 1)
  couplings += [.governor(0, torque: 400, gain: 314, control: 0), .cylinder(cylinder)]
  var controls = [MachineControl("speed", 1), MachineControl("ignition", 1), MachineControl("silencer", 1)]
  if timeScale { controls.append(MachineControl("time", 0.5)) }
  var model = MachineModel(bodies: bodies, couplings: couplings, controls: controls, gravity: .zero, drawn: [2])
  if timeScale { model.timeScale = 3 }
  model.voice = MachineVoice(
    engine: .init(
      header: .init(length: 0.5, bore: 0.038),
      pipes: [.init(length: 0.6, bore: 0.044), .init(length: 0.5, bore: 0.044, can: 0.11), .init(length: 0.06, bore: 0.04)],
      mouth: [0, 0, 1], silencer: 2, end: [0, 0, 0.4], runner: .init(length: 0.28, bore: 0.032), volume: 0.003,
      throat: .init(length: 0.1, bore: 0.04), inlet: [0, 0.3, 0]))
  return model
}

/// Controls as they are, but for some that change from a tick on.
func changing(_ changes: [(from: Int, control: Int, value: Double)]) -> MachineRun.Controls {
  { tick, out in
    (out[0], out[1], out[2]) = (1, 1, 1)
    for c in changes where tick >= c.from { out[c.control] = c.value }
  }
}
