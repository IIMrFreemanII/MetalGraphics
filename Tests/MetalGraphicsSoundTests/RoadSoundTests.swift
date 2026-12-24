import Foundation
import MetalGraphicsMachines
import XCTest
import simd

@testable import MetalGraphicsSound

/// A closed box with its faces outwards, from one corner to the other.
func boxGround(_ name: String, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> MachineGround {
  let corners = boxCorners(a, b)
  let quads: [[UInt32]] = [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4], [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]]
  return MachineGround(name, corners: corners, indices: quads.flatMap { [$0[0], $0[1], $0[2], $0[0], $0[2], $0[3]] })
}
func boxCorners(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> [SIMD3<Double>] {
  (0..<8).map { SIMD3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z) }
}

/// Controls of `smallCar`.
let carSteer = 0, carBrake = 1

/// A car of 625 kg on four wheels, forwards is +x, the front axle at x = 0. It has no engine. Its brakes have `front` and `rear` N·m on each
/// wheel for a control of 1.
func smallCar(
  speed: Double = 0, front: Double = 850, rear: Double = 420, brake: Double = 0, drag: Double = 0, ground: [MachineGround] = [],
  loose: [MachineLoose] = []
) -> MachineModel {
  let radius = 0.289, half = 0.68, base = 2.3
  let names = ["front left", "front right", "rear left", "rear right"]
  var wheels = [MachineBody](), lowers = [MachineBody](), uppers = [MachineBody](), corners = [MachineCorner]()
  for i in 0..<4 {
    let ahead = i < 2, s: Double = i % 2 == 0 ? -1 : 1, x = ahead ? 0 : -base, name = names[i]
    let rod = x + (ahead ? -0.11 : 0.12), out = (half - 0.10) * s
    wheels.append(.rotor(name, at: [x, radius, half * s], mass: 20, inertia: 0.75))
    let arm = simd_double3x3(diagonal: [0.02, 0.02, 0.002])
    lowers.append(MachineBody(name + " lower", at: [x, 0.17, 0.30 * s], axis: [1, 0, 0], mass: 3, center: [0, 0, 0.14 * s], inertia: arm))
    uppers.append(MachineBody(name + " upper", at: [x, 0.36, 0.30 * s], axis: [1, 0, 0], mass: 2, center: [0, 0, 0.12 * s], inertia: arm))
    corners.append(MachineCorner(
      wheel: i, lower: 4 + i, upper: 8 + i, lowerBall: [x, 0.17, out], upperBall: [x, 0.36, out], rodOuter: [rod, 0.22, out],
      rodInner: [rod, 0.22, 0.30 * s], steers: ahead, mass: 12, center: [x, radius, (half - 0.03) * s],
      inertia: simd_double3x3(diagonal: [0.1, 0.1, 0.1]),
      spring: MachineCoilover(
        top: [x, 0.52, 0.40 * s], bottom: [x, 0.165, (half - 0.16) * s], rate: ahead ? 42000 : 36000, bump: ahead ? 3200 : 2800,
        rebound: ahead ? 3200 : 2800),
      tyre: MachineTyre(radius: radius), brakes: [MachineWheelBrake(ahead ? front : rear, control: carBrake)]))
  }
  let chassis = MachineChassis(
    mass: 474, center: [-1.2, 0.43, 0], inertia: simd_double3x3(diagonal: [110, 560, 520]), corners: corners,
    bars: [MachineBar(0, 1, rate: 6000), MachineBar(2, 3, rate: 1000)],
    rack: MachineRack(12, control: carSteer, travel: 0.06, reach: 0.0075), drag: drag,
    solids: [boxCorners([-base - 0.4, 0.2, -0.5], [0.45, 0.9, 0.5])], ground: ground, speed: [speed, 0, 0])
  let slide = MachineBody("rack", slides: true, at: [-0.11, 0.22, 0], axis: [0, 0, 1], mass: 3)
  var model = MachineModel(
    chassis: chassis, bodies: wheels + lowers + uppers + [slide], couplings: [],
    controls: [MachineControl("steer", 0), MachineControl("brake", brake)])
  if !loose.isEmpty { model.world = MachineWorld(loose: loose) }
  return model
}

/// A run and the sound of it up to a tick.
struct Drive {
  let run: MachineRun, track: SoundTrack, ticks: Int
  init(_ model: MachineModel, ticks: Int, controls: MachineRun.Controls? = nil) throws {
    run = try MachineRun(model, controls: controls)
    _ = run.reading(at: ticks + 2)
    track = try XCTUnwrap(SoundTrack(run))
    XCTAssertTrue(track.work(to: ticks))
    self.ticks = ticks
  }
  /// The samples of a source by its name, up to a little before the last tick. Without a timeScale a tick has 400.
  func sound(_ name: String) throws -> [Float] {
    let i = try XCTUnwrap(track.sources.firstIndex { $0.name == name }, "no source \(name) in \(track.sources.map(\.name))")
    return samples(track, i, count: ticks * 400 - 1024)
  }
}

/// The levels of every so many samples, one after another.
func windows(_ x: [Float], _ long: Int) -> [Double] {
  stride(from: 0, to: x.count - long + 1, by: long / 5).map { decibels(x[$0..<($0 + long)]) }
}
func peak(_ x: some Collection<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }

final class RoadSoundTests: XCTestCase {
  /// The wind alone at a speed in km/h, a second of it.
  private func wind(_ kmh: Double, tubes: MachineVoice.Tubes? = nil) -> [Float] {
    let memory = SoundMemory()
    var ear = SoundEar()
    let sound = WindSound(memory, &ear, drag: 0.7, tubes: tubes)
    let row = ear.signs.map { $0 == .frame(0) ? kmh / 3.6 : 0 }
    return play(memory, row, samples: 48_000) { m, span, out in sound.add(m, span, into: out) }
  }

  func testTwiceTheSpeedOfTheWindIsEighteenDecibelsMore() {
    let slow = SoundMeasure(wind(50)).level, fast = SoundMeasure(wind(100)).level
    measured("wind: 50 km/h \(slow) dB, 100 km/h \(fast) dB, \(fast - slow) dB more")
    XCTAssertEqual(fast - slow, 18, accuracy: 1.5)
  }

  func testTubesInTheWindSing() throws {
    let tubes = MachineVoice.Tubes(width: 0.025, length: 1)
    let with = wind(100, tubes: tubes), without = wind(100)
    let note = try XCTUnwrap(SoundMeasure(with).note(from: 100, to: 400))
    let alone = zip(with, without).map { $0 - $1 }
    let tube = try XCTUnwrap(SoundMeasure(alone).note(from: 100, to: 400))
    let want = 0.2 * 100 / 3.6 / 0.025
    measured("tubes: want \(want) Hz; all the wind \(note.hertz) Hz \(note.level) dB; the difference \(tube.hertz) Hz \(tube.level) dB; levels with \(SoundMeasure(with).level), without \(SoundMeasure(without).level)")
    XCTAssertEqual(tube.hertz, want, accuracy: 0.05 * want)
  }

  private static let standing = Result { try Drive(smallCar(), ticks: 240) }
  private static let rolling = Result { try Drive(smallCar(speed: 30 / 3.6), ticks: 240) }
  private static let kerbed = Result {
    try Drive(smallCar(speed: 30 / 3.6, ground: [boxGround("kerb", [6, -0.05, -3], [9, 0.07, 3])]), ticks: 240)
  }

  func testAFrameOnLevelGroundIsQuietAndThumpsOverAKerb() throws {
    var quiet = -Double.infinity
    for (name, drive) in [("standing", try Self.standing.get()), ("rolling", try Self.rolling.get())] {
      let x = try drive.sound("Frame")
      let level = decibels(x), loudest = windows(x, 1200).max()!
      measured("frame \(name): \(level) dB, loudest 25 ms \(loudest) dB")
      XCTAssertLessThan(level, 45, name)
      quiet = max(quiet, level)
    }
    let drive = try Self.kerbed.get()
    let x = try drive.sound("Frame")
    let levels = windows(x, 1200), loud = levels.max()!, at = Double(levels.firstIndex(of: loud)! * 240 + 600) / 48_000
    // The ticks at which a wheel's load jumps, by more than a third of what it carried.
    var jumps = [Double](), last = drive.run.reading(at: 0).reading.vehicle!.corners.map(\.load)
    for tick in 1..<drive.ticks {
      let now = drive.run.reading(at: tick).reading.vehicle!.corners.map(\.load)
      if zip(now, last).contains(where: { abs($0 - $1) > 0.33 * max($1, 1000) }) { jumps.append(Double(tick) / 120) }
      last = now
    }
    let near = jumps.map { abs($0 - at) }.min() ?? .infinity
    measured("frame over a 70 mm kerb: loudest 25 ms \(loud) dB at \(at) s, \(loud - quiet) dB over level ground; nearest jump of a load \(near) s off, first jump \(jumps.first ?? -1) s")
    // Against the bound of level ground, which asks more than the quiet found there.
    XCTAssertGreaterThanOrEqual(loud - 45, 30)
    XCTAssertLessThanOrEqual(near, 0.05)
  }

  private static let crate = MachineLoose("crate", .hull(boxCorners([-0.25, -0.25, -0.25], [0.25, 0.25, 0.25])), at: [3.5, 0.25, 0], mass: 12)
  private static let crashing = Result {
    try Drive(smallCar(speed: 8, loose: [crate]), ticks: 720, controls: { tick, out in (out[carSteer], out[carBrake]) = (0, tick >= 60 ? 1 : 0) })
  }

  func testACrateIsHeardOnlyOnceItIsHit() throws {
    let drive = try Self.crashing.get()
    let x = try drive.sound("crate")
    let places = (0..<drive.ticks).map { drive.run.reading(at: $0).reading.loose[0] }
    let hit = try XCTUnwrap(places.indices.first { simd_distance(places[$0].position, places[0].position) > 1e-3 }, "not hit")
    let still = try XCTUnwrap(
      (hit..<(drive.ticks - 1)).first { from in (from..<(drive.ticks - 1)).allSatisfy { places[$0] == places[$0 + 1] } }, "never lies still")
    let before = peak(x[0..<((hit - 2) * 400)]), most = peak(x)
    let after = still * 400 + 24_000
    XCTAssertLessThan(after, x.count, "it lies still too late")
    let left = x[min(after, x.count - 1)...]
    measured("crate: moves from tick \(hit), lies still from tick \(still); before \(before) Pa, loudest \(most) Pa, 0.5 s after still \(decibels(left)) dB, peak \(peak(left)) Pa over \(left.count) samples")
    let first = x.firstIndex { $0 != 0 }.map { "first sound at sample \($0)" } ?? "never sounds"
    measured("crate: \(first), before the hit \(20 * log10(Double(before) / 2e-5)) dB peak")
    XCTAssertEqual(before, 0)
    XCTAssertGreaterThanOrEqual(most, 1)
    XCTAssertLessThanOrEqual(most, 40)
    XCTAssertLessThan(decibels(left), 0)
  }

  /// A thing that a push of 1 ms hits, half a second of it.
  private func knocked(size: Double, mass: Double) -> [Float] {
    let memory = SoundMemory()
    var ear = SoundEar()
    let sound = ThingSound(memory, &ear, thing: 0, size: size, mass: mass)
    XCTAssertEqual(ear.signs, [.knock(0)])
    let hit = play(memory, [200], samples: 48) { m, span, out in sound.add(m, span, into: out) }
    return hit + play(memory, [0], samples: 23_952) { m, span, out in sound.add(m, span, into: out) }
  }
  /// The mean frequency, each counted by its energy.
  private func middle(_ x: [Float]) -> Double {
    let measure = SoundMeasure(x)
    var all = 0.0, sum = 0.0
    for low in stride(from: 10.0, to: 20_000, by: 10) {
      let energy = pow(10, measure.level(from: low, to: low + 10) / 10)
      all += energy
      sum += energy * (low + 5)
    }
    return sum / all
  }

  func testSmallerThingsRingHigher() {
    let large = knocked(size: 0.5, mass: 12), small = knocked(size: 0.15, mass: 0.5)
    let a = middle(large), b = middle(small)
    measured("things: 0.5 m 12 kg middle \(a) Hz, peak \(peak(large)) Pa; 0.15 m 0.5 kg middle \(b) Hz, peak \(peak(small)) Pa; \(b / a) times")
    XCTAssertGreaterThanOrEqual(b / a, 1.5)
  }

  func testListeningChangesNothing() throws {
    let model = smallCar(speed: 8, loose: [Self.crate])
    let heard = try MachineRun(model), alone = try MachineRun(model)
    let track = try XCTUnwrap(SoundTrack(heard))
    var last = alone.reading(at: 0).reading
    for tick in stride(from: 0, through: 160, by: 20) {
      let a = heard.reading(at: tick + 2).reading
      XCTAssertTrue(track.work(to: tick))
      last = alone.reading(at: tick + 2).reading
      XCTAssertEqual(a.base, last.base, "tick \(tick)")
      XCTAssertEqual(a.positions, last.positions, "tick \(tick)")
      XCTAssertEqual(a.loose, last.loose, "tick \(tick)")
    }
    measured("listening: car at \(last.base!.position), crate at \(last.loose[0].position)")
  }

  func testSourcesGoWithTheCarAndTheCrate() throws {
    let drive = try Self.crashing.get()
    let tyre = try XCTUnwrap(drive.track.sources.firstIndex { $0.name == "Front left tyre" })
    let crate = try XCTUnwrap(drive.track.sources.firstIndex { $0.name == "crate" })
    func place(_ source: Int, _ tick: Int) -> SIMD3<Double> {
      drive.track.reading { $0.place(source, at: $0.time(at: Double(tick)), tick: tick) }
    }
    for tick in [0, 100, 200] {
      let now = drive.run.reading(at: tick).reading, frame = now.base!
      let spot = frame.turn.inverse.act(place(tyre, tick) - frame.position)
      XCTAssertEqual(simd_distance(spot, [0, 0.05, -0.68]), 0, accuracy: 0.01, "tyre at tick \(tick): \(spot)")
      XCTAssertEqual(simd_distance(place(crate, tick), now.loose[0].position), 0, accuracy: 0.01, "crate at tick \(tick)")
    }
    let moved = (place(tyre, 200).x - place(tyre, 0).x, place(crate, 200).x - place(crate, 0).x)
    measured("places: in 200 ticks the tyre went \(moved.0) m and the crate \(moved.1) m")
    XCTAssertGreaterThan(moved.0, 2)
    XCTAssertGreaterThan(moved.1, 0.5)
  }

  func testSteeringInThePastIsAsIfItHadAlwaysBeenSo() throws {
    // Without brakes at the rear wheels, their brakes are silent all along.
    let model = smallCar(speed: 8, rear: 0, loose: [Self.crate])
    func controls(_ from: Int) -> MachineRun.Controls {
      { tick, out in (out[carSteer], out[carBrake]) = tick >= from ? (0.3, 1) : (0, 0) }
    }
    func all(_ track: SoundTrack) -> [[Float]] { track.sources.indices.map { samples(track, $0, count: 200 * 400) } }
    func fresh(_ from: Int) throws -> [[Float]] {
      let run = try MachineRun(model, controls: controls(from))
      _ = run.reading(at: 202)
      let track = try XCTUnwrap(SoundTrack(run))
      XCTAssertTrue(track.work(to: 200))
      return all(track)
    }
    let run = try MachineRun(model, controls: controls(1000))
    _ = run.reading(at: 202)
    let track = try XCTUnwrap(SoundTrack(run))
    XCTAssertTrue(track.work(to: 200))
    var before = all(track)
    XCTAssertTrue(track.sources.indices.contains { peak(before[$0]) == 0 }, "some source is silent")
    // One change in the last ticks, one far back in what is finished.
    for from in [195, 70] {
      run.steer(controls(from))
      _ = run.reading(at: 202)
      XCTAssertTrue(track.work(to: 200))
      let got = all(track), want = try fresh(from)
      var differ = [String]()
      for s in got.indices where got[s] != want[s] {
        let i = got[s].indices.first { got[s][$0] != want[s][$0] }!
        differ.append("\(track.sources[s].name) from sample \(i), at most \(zip(got[s], want[s]).map { abs($0 - $1) }.max()!) Pa")
      }
      let silent = track.sources.indices.filter { peak(want[$0]) == 0 }.map { track.sources[$0].name }
      measured("steer at \(from): silent \(silent); differ \(differ)")
      XCTAssertFalse(silent.isEmpty, "some source is silent")
      XCTAssertNotEqual(before, want, "the change at \(from) is to be heard")
      XCTAssertEqual(differ, [], "steered at \(from)")
      before = got
    }
  }
}

/// Plays one sound alone, told the same row all the time, in spans of 12 samples.
func play(
  _ memory: SoundMemory, _ row: [Double], samples: Int, _ add: (UnsafeMutablePointer<Double>, SoundSpan, UnsafeMutablePointer<Double>) -> Void
) -> [Float] {
  var out = [Double](repeating: 0, count: samples)
  let weights = [SIMD4<Double>](repeating: [0, 0, 1, 0], count: 12)
  row.withUnsafeBufferPointer { row in
    weights.withUnsafeBufferPointer { weights in
      out.withUnsafeMutableBufferPointer { out in
        let p = row.baseAddress!
        for from in stride(from: 0, to: samples, by: 12) {
          let span = SoundSpan(rows: (p, p, p, p), times: [0, 2.5e-4, 5e-4, 7.5e-4], weights: weights.baseAddress!, count: min(12, samples - from))
          add(memory.values, span, out.baseAddress! + from)
        }
      }
    }
  }
  return out.map { Float($0) }
}
