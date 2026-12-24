import Foundation
import MetalGraphicsMachines
import XCTest

@testable import MetalGraphicsSound

/// The sound along a time line.
final class SoundTrackTests: XCTestCase {
  private static let last = 200
  /// More than the samples of the ticks that are worked.
  private static let count = 82_000

  private func all(_ track: SoundTrack, count: Int = SoundTrackTests.count) -> [[Float]] {
    track.sources.indices.map { samples(track, $0, count: count) }
  }
  /// Where two tracks differ first, and by how much at most. Nil: nowhere.
  private func apart(_ a: [[Float]], _ b: [[Float]]) -> String? {
    for s in a.indices {
      if let i = a[s].indices.first(where: { a[s][$0] != b[s][$0] }) {
        let worst = zip(a[s], b[s]).map { abs($0 - $1) }.max()!, many = zip(a[s], b[s]).filter { $0 != $1 }.count
        return "source \(s) from sample \(i) (tick \(i / 400)), \(many) samples, at most \(worst) Pa, peak \(a[s].map { abs($0) }.max()!)"
      }
    }
    return nil
  }
  private func fresh(_ controls: MachineRun.Controls? = nil) throws -> [[Float]] {
    let run = try MachineRun(firingEngine(), controls: controls ?? changing([]))
    _ = run.reading(at: Self.last + 2)
    let track = try XCTUnwrap(SoundTrack(run))
    XCTAssertTrue(track.work(to: Self.last))
    return all(track)
  }

  func testOneByOneAsItRunsOrAllAtOnceIsTheSame() throws {
    let run = try MachineRun(firingEngine())
    let track = try XCTUnwrap(SoundTrack(run))
    for tick in 0...Self.last {
      _ = run.reading(at: tick + 1)
      XCTAssertTrue(track.work(to: tick))
    }
    let one = all(track), whole = try fresh()
    XCTAssertEqual(track.known, Self.last + 1)
    for (s, x) in one.enumerated() { measured("track1 \(track.sources[s].name): level \(decibels(x.dropFirst(24_000).prefix(48_000))) dB") }
    XCTAssertGreaterThan(one[0].map { abs($0) }.max()!, 0.01)
    XCTAssertNil(apart(one, whole))
  }

  func testWhatWasGivenUpComesBackTheSame() throws {
    let run = try MachineRun(firingEngine())
    _ = run.reading(at: Self.last + 2)
    let track = try XCTUnwrap(SoundTrack(run, room: 1))
    XCTAssertTrue(track.work(to: Self.last))
    let whole = try fresh()
    XCTAssertNil(apart(all(track), whole), "first time")
    XCTAssertNil(apart(all(track), whole), "asked again from the beginning")
    for from in [50_000, 100, 30_000] {
      XCTAssertEqual(samples(track, from: from, count: 5000), Array(whole[0][from..<(from + 5000)]), "from \(from)")
    }
  }

  private func steered(_ name: String, _ steps: [[(from: Int, control: Int, value: Double)]], room: Int = 100_000_000) throws {
    let run = try MachineRun(firingEngine(), controls: changing([]))
    _ = run.reading(at: Self.last + 2)
    let track = try XCTUnwrap(SoundTrack(run, room: room))
    XCTAssertTrue(track.work(to: Self.last))
    let before = all(track)
    var changes = [(from: Int, control: Int, value: Double)]()
    for step in steps {
      changes += step
      run.steer(changing(changes))
      _ = run.reading(at: Self.last + 2)
      XCTAssertTrue(track.work(to: Self.last))
    }
    let want = try fresh(changing(changes))
    XCTAssertNotNil(apart(before, want), "\(name): the change is not to be heard")
    let got = all(track)
    measured("steer \(name): \(apart(got, want) ?? "identical")")
    XCTAssertNil(apart(got, want), name)
    XCTAssertNil(apart(all(track), want), "\(name), asked again")
  }

  func testSteeringAtTick130() throws { try steered("at 130", [[(130, 1, 0), (130, 0, 0.8)]]) }
  func testSteeringAtTick195() throws { try steered("at 195", [[(195, 1, 0), (195, 0, 0.8)]]) }
  func testSteeringTwice() throws { try steered("130 then 160", [[(130, 0, 0.8)], [(160, 1, 0)]]) }
  func testSteeringTwiceTheSecondEarlier() throws { try steered("195 then 100", [[(195, 0, 0.8)], [(100, 1, 0)]]) }
  func testTakingTheSilencerOff() throws { try steered("silencer off at 130", [[(130, 2, 0)]]) }
  func testSteeringWithLittleRoom() throws { try steered("130, little room", [[(130, 1, 0), (130, 0, 0.8)]], room: 1) }

  func testListeningLeavesTheMachineAlone() throws {
    let heard = try MachineRun(firingEngine()), alone = try MachineRun(firingEngine())
    let track = try XCTUnwrap(SoundTrack(heard))
    for tick in [1, 40, 90, 150, 202] {
      _ = heard.reading(at: tick)
      XCTAssertTrue(track.work(to: tick - 2) || tick < 2)
      XCTAssertEqual(heard.reading(at: tick).reading, alone.reading(at: tick).reading, "tick \(tick)")
    }
    _ = samples(track, count: 20_000)
    for tick in [0, 17, 33, 100, 202] { XCTAssertEqual(heard.reading(at: tick).reading, alone.reading(at: tick).reading, "tick \(tick) afterwards") }
    XCTAssertEqual(heard.reading(at: 260).reading, alone.reading(at: 260).reading)
    measured("listening: speed at 260 \(alone.reading(at: 260).reading.speeds[0]) rad/s")
  }

  func testHalfTheTimeScaleHoldsHalfAsManySamples() throws {
    func made(_ slow: Bool) throws -> [Float] {
      var model = wheel()
      if slow {
        model.controls = [MachineControl("time", 0.5)]
        model.timeScale = 0
      }
      let run = try MachineRun(model)
      _ = run.reading(at: 122)
      let track = try XCTUnwrap(SoundTrack(run, tone: 440))
      XCTAssertTrue(track.work(to: 119))
      XCTAssertEqual(track.known, 120)
      return samples(track, count: 60_000)
    }
    let full = try made(false), half = try made(true)
    func length(_ x: [Float]) -> Int { (x.lastIndex { abs($0) > 1e-3 } ?? -1) + 1 }
    measured("time scale: \(length(full)) samples at full speed, \(length(half)) at half, for 120 ticks")
    XCTAssertEqual(Double(length(full)), 48_000, accuracy: 100)
    XCTAssertEqual(Double(length(half)), 24_000, accuracy: 100)
    XCTAssertEqual(Array(full.prefix(23_800)), Array(half.prefix(23_800)))
  }

  func testFiringNoteOfTheExhaust() throws {
    let run = try MachineRun(firingEngine())
    _ = run.reading(at: 362)
    let track = try XCTUnwrap(SoundTrack(run))
    XCTAssertTrue(track.work(to: 360))
    let source = try XCTUnwrap(track.sources.firstIndex { $0.group == .exhaust })
    // From tick 120 to 360: two seconds.
    let x = samples(track, source, from: 48_000, count: 96_000)
    let turned = run.reading(at: 360).reading.positions[0] - run.reading(at: 120).reading.positions[0]
    let rpm = abs(turned) / 2 / (2 * .pi) * 60, firing = rpm / 120
    let note = try XCTUnwrap(SoundMeasure(x).note(from: 10, to: 200))
    let times = (note.hertz / firing).rounded()
    measured("firing: \(rpm) rpm, rpm/120 = \(firing) Hz, strongest low note \(note.hertz) Hz = \(note.hertz / firing) times, \(note.level) dB")
    XCTAssertGreaterThanOrEqual(times, 1)
    XCTAssertEqual(note.hertz, times * firing, accuracy: times * firing * 0.005)
  }
}
