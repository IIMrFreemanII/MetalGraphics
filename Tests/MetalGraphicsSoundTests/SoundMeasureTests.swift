import XCTest

@testable import MetalGraphicsSound

final class SoundMeasureTests: XCTestCase {
  /// A sine of so many Pa rms.
  private func sine(_ hertz: Double, rms: Double = 1, seconds: Double = 1, rate: Double = Air.rate) -> [Float] {
    (0..<Int(seconds * rate)).map { Float(rms * 2.0.squareRoot() * sin(2 * .pi * hertz * Double($0) / rate + 0.3)) }
  }
  /// White noise that is the same every time.
  private func noise(_ count: Int) -> [Float] {
    var seed: UInt64 = 42
    return (0..<count).map { _ in
      seed &+= 0x9E37_79B9_7F4A_7C15
      var z = seed
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return Float(Double((z ^ (z >> 31)) >> 11) / Double(1 << 53) - 0.5)
    }
  }
  private let weights: [(hertz: Double, db: Double)] = [(63, -26.2), (125, -16.1), (250, -8.6), (1000, 0), (4000, 1.0), (8000, -1.1)]

  func testAPascalIs94DecibelsInLevel() {
    XCTAssertEqual(SoundMeasure(sine(1000)).level, 93.98, accuracy: 0.05)
  }
  func testAPascalIs94DecibelsInItsOctave() {
    let band = SoundMeasure(sine(1000)).octaves[5]
    XCTAssertEqual(band.middle, 1000)
    XCTAssertEqual(band.level, 93.98, accuracy: 0.05)
  }
  func testAPascalIs94DecibelsAsANote() throws {
    let note = try XCTUnwrap(SoundMeasure(sine(1000)).note(from: 900, to: 1100))
    XCTAssertEqual(note.level, 93.98, accuracy: 0.05)
  }
  func testTheLevelLeavesOutTheMean() {
    XCTAssertEqual(SoundMeasure(sine(1000).map { $0 + 5 }).level, 93.98, accuracy: 0.05)
  }

  func testWeightedFollowsTheAWeighting() {
    for w in weights { XCTAssertEqual(SoundMeasure(sine(w.hertz)).weighted - 93.98, w.db, accuracy: 0.15, "\(w.hertz) Hz") }
  }
  func testFastSettlesOnTheAWeighting() throws {
    for w in weights where w.hertz <= 4000 {
      let last = try XCTUnwrap(SoundMeasure(sine(w.hertz)).fast.last)
      XCTAssertEqual(last - 93.98, w.db, accuracy: 0.3, "\(w.hertz) Hz")
    }
  }

  func testOctavesOfWhiteNoiseRiseThreeDecibels() {
    let bands = SoundMeasure(noise(192_000), rate: 44_100).octaves
    for i in 4...8 { XCTAssertEqual(bands[i].level - bands[i - 1].level, 3.0, accuracy: 0.7, "\(bands[i].middle) Hz") }
  }
  func testOctavesSumToTheWholeLevel() {
    // At this rate the octaves reach up to half of it.
    let measure = SoundMeasure(noise(176_400), rate: 44_100)
    let sum = measure.octaves.reduce(0) { $0 + pow(10, $1.level / 10) }
    XCTAssertEqual(10 * log10(sum), measure.level, accuracy: 0.2)
  }
  func testABandOfAllFrequenciesHoldsTheWholeLevel() {
    let measure = SoundMeasure(noise(48_000))
    XCTAssertEqual(measure.level(from: 0, to: 24_000), measure.level, accuracy: 0.1)
  }
  func testABandAwayFromANoteIsQuiet() {
    XCTAssertLessThan(SoundMeasure(sine(1000)).level(from: 4000, to: 8000), 0)
  }

  func testANoteBetweenBinsIsRightWithinTwoInTenThousand() throws {
    for hertz in [50, 50.37, 61.3, 99.91, 440.4, 1000.18, 2345.67, 7777.7, 9999.9] {
      let note = try XCTUnwrap(SoundMeasure(sine(hertz, seconds: 0.5)).note(from: hertz * 0.9, to: hertz * 1.1))
      XCTAssertEqual(note.hertz, hertz, accuracy: hertz * 0.0002, "\(hertz) Hz")
      XCTAssertEqual(note.level, 93.98, accuracy: 0.1, "\(hertz) Hz")
    }
  }
  func testANoteIsRightWhenTheStretchIsPaddedTheLeast() throws {
    for tenth in 0..<10 {
      let hertz = 50 + Double(tenth) * 0.137
      let note = try XCTUnwrap(SoundMeasure(sine(hertz, seconds: 32_768 / 48_000)).note(from: 40, to: 60))
      XCTAssertEqual(note.hertz, hertz, accuracy: hertz * 0.0002, "\(hertz) Hz")
    }
  }
  func testTwoNotesTwentyDecibelsApartAreBothFoundInOrder() {
    let notes = SoundMeasure(zip(sine(3150, rms: 0.1), sine(1000)).map(+)).notes(2)
    XCTAssertEqual(notes.count, 2)
    XCTAssertEqual(notes.first?.hertz ?? 0, 1000, accuracy: 0.2)
    XCTAssertEqual(notes.first?.level ?? 0, 93.98, accuracy: 0.1)
    XCTAssertEqual(notes.last?.hertz ?? 0, 3150, accuracy: 0.6)
    XCTAssertEqual(notes.last?.level ?? 0, 73.98, accuracy: 0.1)
  }
  func testTheSpillOfALowNoteIsNoNoteOfItsOwn() {
    let notes = SoundMeasure(sine(50.4, seconds: 0.5)).notes(3)
    XCTAssertTrue(notes.dropFirst().allSatisfy { $0.level < 93.98 - 60 }, "\(notes)")
  }
  func testNotesStayThreePercentApart() {
    let notes = SoundMeasure(zip(sine(1000), sine(1020, rms: 0.5)).map(+)).notes(2)
    XCTAssertGreaterThanOrEqual(abs((notes.last?.hertz ?? 0) - (notes.first?.hertz ?? 0)), 0.03 * (notes.last?.hertz ?? 0))
  }

  func testFastStartsAtNothingAndHasAValueEveryTenMilliseconds() {
    let fast = SoundMeasure(sine(1000)).fast
    XCTAssertEqual(fast.count, 100)
    XCTAssertLessThan(fast[0], 60)
  }
  func testFastRisesWithinADecibelInThreeTenthsOfASecond() {
    let fast = SoundMeasure(sine(1000, seconds: 2)).fast
    XCTAssertEqual(fast[30], fast[199], accuracy: 1)
  }
  func testFastFallsThirtyFiveDecibelsASecond() {
    let fast = SoundMeasure(sine(1000) + [Float](repeating: 0, count: 48_000)).fast
    XCTAssertEqual((fast[110] - fast[160]) / 0.5, 34.74, accuracy: 1.5)
  }

  func testEmptySoundHasNoLevelAndNoNotes() {
    let measure = SoundMeasure([])
    XCTAssertEqual(measure.level, -200)
    XCTAssertEqual(measure.weighted, -200)
    XCTAssertEqual(measure.level(from: 20, to: 20_000), -200)
    XCTAssertEqual(measure.octaves.map(\.level), [Double](repeating: -200, count: 10))
    XCTAssertEqual(measure.fast, [])
    XCTAssertEqual(measure.notes(3), [])
    XCTAssertNil(measure.note(from: 20, to: 20_000))
  }
  func testSilenceHasTheLowestLevelAndNoNotes() {
    let measure = SoundMeasure([Float](repeating: 0, count: 4800))
    XCTAssertEqual(measure.level, -200)
    XCTAssertEqual(measure.weighted, -200)
    XCTAssertEqual(measure.octaves.map(\.level), [Double](repeating: -200, count: 10))
    XCTAssertEqual(measure.fast, [Double](repeating: -200, count: 10))
    XCTAssertEqual(measure.notes(3), [])
    XCTAssertNil(measure.note(from: 20, to: 20_000))
  }
  func testASingleSampleIsNothing() {
    let measure = SoundMeasure([1])
    XCTAssertEqual(measure.level, -200)
    XCTAssertEqual(measure.weighted, -200)
    XCTAssertEqual(measure.notes(1), [])
  }
}
