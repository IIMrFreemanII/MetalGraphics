import Foundation
import simd
import XCTest
@testable import MetalGraphicsRendering

final class LampBeamTests: XCTestCase {
  // MARK: Files

  /// An IES file as text: the values for the first horizontal angle come first.
  private func file(_ vertical: [Float], _ horizontal: [Float], type: Int = 1, factors: (Float, Float, Float) = (1, 1, 1), _ value: (_ v: Float, _ h: Float) -> Float) -> String {
    func line(_ numbers: [Float]) -> String { numbers.map { "\($0)" }.joined(separator: " ") }
    let values = horizontal.map { h in line(vertical.map { value($0, h) }) }.joined(separator: "\n")
    return """
      IESNA:LM-63-2002
      [TEST] made in a test
      TILT=NONE
      1 1000 \(factors.0) \(vertical.count) \(horizontal.count) \(type) 2 0 0 0
      \(factors.1) \(factors.2) 50
      \(line(vertical))
      \(line(horizontal))
      \(values)
      """
  }

  private let down: [Float] = [0, 45, 90]
  private func value(_ v: Float, _ h: Float) -> Float { 100 + h + v / 10 }

  /// The file's own values at its own angles, the mean half way between two, and the mirrored places.
  private func check(_ horizontal: [Float], round: [Float], mirrors: (Float) -> [Float], line: UInt = #line) throws {
    let beam = try LampBeam(ies: file(down, horizontal, value), name: "test")
    let largest = value(90, horizontal.max() ?? 0)
    XCTAssertEqual(beam.away, down, line: line)
    XCTAssertEqual(beam.round, round, line: line)
    XCTAssertEqual(beam.candela ?? 0, largest, accuracy: 1e-3, line: line)
    for h in horizontal {
      for turn in mirrors(h) {
        for v in down { XCTAssertEqual(beam.strength(away: v, round: turn), value(v, h) / largest, accuracy: 1e-5, "v \(v) h \(h) at \(turn)", line: line) }
      }
    }
    for (low, high) in zip(horizontal, horizontal.dropFirst()) {
      let expected = (value(0, low) + value(45, low) + value(0, high) + value(45, high)) / 4 / largest
      for turn in mirrors((low + high) / 2) { XCTAssertEqual(beam.strength(away: 22.5, round: turn), expected, accuracy: 1e-5, "between \(low) and \(high) at \(turn)", line: line) }
    }
  }

  func testOneHorizontalAngleIsTheSameAllRound() throws {
    let beam = try LampBeam(ies: file(down, [0], value), name: "test")
    XCTAssertEqual(beam.round, [0])
    for turn: Float in [0, 13, 180, 359, -40, 725] { XCTAssertEqual(beam.strength(away: 45, round: turn), value(45, 0) / value(90, 0), accuracy: 1e-5) }
    XCTAssertEqual(beam.strength(away: 90.5, round: 0), 0)
  }

  func testQuarterHalfAndOtherHalf() throws {
    try check([0, 30, 90], round: [0, 30, 90, 150, 180, 210, 270, 330]) { [$0, 180 - $0, 180 + $0, 360 - $0] }
    try check([0, 60, 180], round: [0, 60, 180, 300]) { [$0, 360 - $0] }
    try check([90, 150, 210, 270], round: [30, 90, 150, 210, 270, 330]) { [$0, 180 - $0] }
  }

  func testWholeCircle() throws {
    let all: [Float] = [0, 90, 180, 270]
    let beam = try LampBeam(ies: file(down, all, value), name: "test")
    try check(all, round: all) { [$0, $0 + 360, $0 - 360] }
    // Between the last angle and the first it goes round.
    XCTAssertEqual(beam.strength(away: 0, round: 315), (value(0, 270) + value(0, 0)) / 2 / value(90, 270), accuracy: 1e-5)
    let repeated = try LampBeam(ies: file(down, all + [360]) { value($0, $1 == 360 ? 0 : $1) }, name: "test")
    XCTAssertEqual(repeated, beam)
    let some = try LampBeam(ies: file(down, [10, 100], value), name: "test")
    XCTAssertEqual(some.round, [10, 100])
    XCTAssertEqual(some.strength(away: 0, round: 235), (value(0, 10) + value(0, 100)) / 2 / value(90, 100), accuracy: 1e-5)
    XCTAssertEqual(some.strength(away: 0, round: 5), some.strength(away: 0, round: 365), accuracy: 1e-6)
  }

  func testDirectionsAsVectors() throws {
    let beam = try LampBeam(ies: file(down, [0, 90, 180, 270], value), name: "test")
    XCTAssertEqual(beam.strength(SIMD3(5, 0, 0)), beam.strength(away: 90, round: 0), accuracy: 1e-5)
    XCTAssertEqual(beam.strength(SIMD3(0, 0.1, 0.1)), beam.strength(away: 45, round: 90), accuracy: 1e-5)
    XCTAssertEqual(beam.strength(SIMD3(0, -2, 0)), beam.strength(away: 90, round: 270), accuracy: 1e-5)
    XCTAssertEqual(beam.strength(SIMD3(0, 0, 3)), beam.strength(away: 0, round: 0))
    XCTAssertEqual(beam.strength(.zero), beam.strength(away: 0, round: 0))
    XCTAssertEqual(beam.strength(SIMD3(0, 0, -1)), 0)
    XCTAssertEqual(beam.strength(away: -20, round: 0), beam.strength(away: 0, round: 0))
  }

  func testWaysOfWriting() throws {
    let plain = try LampBeam(ies: "TILT=NONE\n1 1000 1 3 1 1 2 0 0 0\n1 1 50\n0 45 90\n0\n3 2 1\n", name: "a")
    XCTAssertEqual(plain.light, [1, Float(2.0 / 3), Float(1.0 / 3)])
    XCTAssertEqual(plain.candela, 3)
    let others = [
      "IESNA:LM-63-1995\r\n[MANUFAC] x, y\r\ntilt=none\r\n1,1000,1,3,1,1,2,0,0,0\r\n1,1,50\r\n0,45,90\r\n0\r\n3,2,1\r\n",
      "  TILT=NONE\r1 1000 1 3 1 1 2 0 0 0 1 1 50 0 45 90 0 3 2 1 and what follows does not matter",
      "[A]\nTILT=INCLUDE\n1\n3\n0 45 90\n1 .9 .8\n1 1000 1 3 1 1 2 0 0 0\n1 1 50\n0 45 90\n0\n3 2 1",
      "\u{FEFF}TILT=lamp.tlt\n\n1 -1 1.0 3.0 1.0 1.0 1.0 0 0 0\n1.0 1 50\n-0 +45 9e1\n0\n  3   +2.0  1e0",
    ]
    for text in others { XCTAssertEqual(try LampBeam(ies: text, name: "a"), plain, text) }
    let latin = Data("[LUMINAIRE] caf".utf8) + Data([0xE9, 0x0A]) + Data("TILT=NONE\n1 1000 1 3 1 1 2 0 0 0\n1 1 50\n0 45 90\n0\n3 2 1\n".utf8)
    XCTAssertEqual(try LampBeam(ies: latin, name: "a"), plain)
  }

  func testFactorsAndValuesBelowZero() throws {
    let beam = try LampBeam(ies: file(down, [0], factors: (2, 3, 0.5)) { v, _ in v == 90 ? -5 : 100 - v }, name: "a")
    XCTAssertEqual(beam.candela, 300)
    XCTAssertEqual(beam.light, [1, 0.55, 0])
    let none = try LampBeam(ies: file(down, [0], factors: (0, -1, 0)) { v, _ in 100 - v }, name: "a")
    XCTAssertEqual(none.candela, 100)
  }

  // MARK: Types A and B

  /// Where the file's (V, H) is, as a direction of ours.
  private func way(type: Int, v: Float, h: Float) -> SIMD3<Float> {
    let v = v * .pi / 180, h = h * .pi / 180
    let r = type == 3 ? cos(v) * sin(h) : sin(h), u = type == 3 ? sin(v) : cos(h) * sin(v), a = cos(v) * cos(h)
    return SIMD3(-r, u, a)
  }

  private func range(_ from: Float, _ to: Float, _ step: Float) -> [Float] { Array(stride(from: from, through: to, by: step)) }

  func testTypesAAndBPutTheirLightWhereTheFormulasDo() throws {
    for type in [2, 3] {
      let angles = range(-40, 40, 5)
      let beam = try LampBeam(ies: file(angles, angles, type: type) { v, h in v == 20 && h == 10 ? 500 : 0 }, name: "spot")
      XCTAssertEqual(beam.away, range(0, 90, 1))
      XCTAssertEqual(beam.round, range(0, 355, 5))
      let at = way(type: type, v: 20, h: 10)
      XCTAssertGreaterThan(beam.strength(at), 0.6, "type \(type)")
      XCTAssertLessThan(at.x, 0, "H is to the right")
      XCTAssertEqual(beam.strength(at * SIMD3(-1, 1, 1)), 0, "type \(type)")
      XCTAssertEqual(beam.strength(at * SIMD3(1, -1, 1)), 0, "type \(type)")
      // From 0 on, the angles stand for both sides.
      let half = range(0, 40, 5)
      let both = try LampBeam(ies: file(half, half, type: type) { v, h in v == 20 && h == 10 ? 500 : 0 }, name: "spots")
      for flip: SIMD3<Float> in [SIMD3(1, 1, 1), SIMD3(-1, 1, 1), SIMD3(1, -1, 1), SIMD3(-1, -1, 1)] { XCTAssertGreaterThan(both.strength(at * flip), 0.6, "type \(type)") }
    }
  }

  func testRoundBeamOfTypesAAndBStaysRound() throws {
    func expected(_ away: Float) -> Float { exp(-(away / 30) * (away / 30)) }
    for type in [2, 3] {
      for angles in [range(-90, 90, 2.5), range(0, 90, 2.5)] {
        let beam = try LampBeam(ies: file(angles, angles, type: type) { v, h in 1000 * expected(acos(min(cos(v * .pi / 180) * cos(h * .pi / 180), 1)) * 180 / .pi) }, name: "round")
        for away: Float in [0, 7, 20, 30.5, 45, 60, 80] {
          for turn in range(0, 353, 7) { XCTAssertEqual(beam.strength(away: away, round: turn), expected(away), accuracy: 0.01, "type \(type), \(away), \(turn)") }
        }
      }
    }
  }

  func testFineStepsAndNarrowFiles() throws {
    let fine = try LampBeam(ies: file([-1, -0.5, 0, 0.5, 1], [-5, 0, 5], type: 2) { _, _ in 10 }, name: "fine")
    XCTAssertEqual(fine.away, range(0, 90, 0.5))
    XCTAssertEqual(fine.strength(away: 0, round: 0), 1)
    XCTAssertEqual(fine.strength(away: 30, round: 0), 0)
  }

  // MARK: Failures

  private func fails(_ text: String, _ message: String, line: UInt = #line) {
    XCTAssertThrowsError(try LampBeam(ies: text, name: "a"), line: line) { error in
      XCTAssertEqual((error as? LampBeam.Failure)?.message, message, line: line)
      XCTAssertEqual(error.localizedDescription, message, line: line)
    }
  }

  private func body(_ numbers: String) -> String { "TILT=NONE\n" + numbers }

  func testFailures() {
    fails("IESNA:LM-63-2002\n1 1000 1", "It has no TILT line, so it is no IES file.")
    fails("", "It has no TILT line, so it is no IES file.")
    fails(body("1 1000 1 3"), "Its numbers end too early: 4 of 13 numbers before its angles are there.")
    fails(body("1 1000 1 3 1 1 2 0 0 0 1 1 50 0 45"), "Its numbers end too early: 2 of 3 vertical angles are there.")
    fails(body("1 1000 1 37 2 1 2 0 0 0 1 1 50 " + range(0, 36, 1).map { "\($0)" }.joined(separator: " ") + " 0 90" + String(repeating: " 1", count: 37)),
          "Its numbers end too early: 37 of 74 values are there.")
    fails("TILT=INCLUDE\n1 3 0 45", "Its numbers end too early: 2 of 6 numbers of its tilt table are there.")
    fails("TILT=INCLUDE\n1 -1", "Its tilt table cannot have -1 angles.")
    fails(body("1 1000 one 3 1 1 2 0 0 0 1 1 50"), "“one” stands where a number should be.")
    fails(body("1 1000 nan 3 1 1 2 0 0 0 1 1 50"), "“nan” stands where a number should be.")
    fails(body("1 1000 1 3 1 4 2 0 0 0 1 1 50"), "The photometric type 4 is not known.")
    fails(body("1 1000 1 1 1 1 2 0 0 0 1 1 50"), "It says that it has 1 vertical angles, and it can have 2 to 1440.")
    fails(body("1 1000 1 3 0 1 2 0 0 0 1 1 50"), "It says that it has 0 horizontal angles, and it can have 1 to 1440.")
    fails(body("1 1000 1 3 1441 1 2 0 0 0 1 1 50"), "It says that it has 1441 horizontal angles, and it can have 1 to 1440.")
    fails(file([0, 90, 45], [0]) { _, _ in 1 }, "Its vertical angles do not ascend.")
    fails(file(down, [0, 90, 90]) { _, _ in 1 }, "Its horizontal angles do not ascend.")
    fails(file([0, 90, 200], [0]) { _, _ in 1 }, "Its vertical angles do not lie between 0 and 180 degrees.")
    fails(file(down, [-90, 90]) { _, _ in 1 }, "Its horizontal angles do not lie between 0 and 360 degrees.")
    fails(file(down, [10, 360]) { _, _ in 1 }, "Its horizontal angles do not lie between 0 and 360 degrees.")
    fails(file(down, [0, 200], type: 2) { _, _ in 1 }, "Its angles do not lie between -180 and 180 degrees.")
    fails(file(down, range(0, 1200, 1).map { $0 * 0.075 }) { _, _ in 1 }, "Its horizontal angles make more than 1440 round the lamp.")
    fails(file(down, [0]) { _, _ in 0 }, "It gives no light.")
    fails(file(down, [0]) { _, _ in -3 }, "It gives no light.")
    fails(file(down, [0], factors: (1e30, 1e30, 1)) { _, _ in 1e30 }, "Its values are too large or too small to be candela.")
  }

  // MARK: Ours

  private func formula(_ made: LampBeam.Made, _ kind: LampBeam.Kind, _ away: Float, _ round: Float) -> Float {
    Float(LampBeam.formula(kind, away: Double(away), round: Double(round)) / made.largest)
  }

  /// The largest difference between the straight lines and the formula, and where it is.
  private func worst(_ kind: LampBeam.Kind, _ places: [SIMD2<Float>]) -> (Float, SIMD2<Float>) {
    let made = LampBeam.made(kind)
    var worst: (Float, SIMD2<Float>) = (0, .zero)
    for at in places {
      let off = abs(made.beam.strength(away: at.x, round: at.y) - formula(made, kind, at.x, at.y))
      if off > worst.0 { worst = (off, at) }
    }
    return worst
  }

  func testOursAreFullAtTheirBrightest() {
    for kind in LampBeam.Kind.allCases {
      let beam = LampBeam(kind)
      XCTAssertEqual(beam.kind, kind)
      XCTAssertNil(beam.candela)
      XCTAssertEqual(beam.light.max(), 1, "\(kind)")
      XCTAssertGreaterThanOrEqual(beam.light.min() ?? -1, 0, "\(kind)")
      XCTAssertEqual(beam.light.count, beam.away.count * beam.round.count)
      XCTAssertLessThanOrEqual(beam.light.count, 60_000, "\(kind)")
      XCTAssert(zip(beam.away, beam.away.dropFirst()).allSatisfy { $0 < $1 } && zip(beam.round, beam.round.dropFirst()).allSatisfy { $0 < $1 }, "\(kind)")
      XCTAssert(beam.round.first == 0 && (beam.round.last ?? 360) < 360, "\(kind)")
    }
    XCTAssertEqual(LampBeam.Kind.allCases.map { LampBeam($0).name }, ["Downlight", "Pin Spot", "Flood", "Wall Washer", "Street Lamp", "Low Beam", "High Beam", "Shade"])
  }

  func testOursFollowTheirFormulasOverTheSphere() {
    // Spread evenly: equal steps of height and the golden angle round.
    let count = 20_000
    let places = (0..<count).map { at in
      SIMD2(acos(1 - 2 * (Float(at) + 0.5) / Float(count)) * 180 / .pi, (Float(at) * 137.50776).truncatingRemainder(dividingBy: 360))
    }
    for kind in LampBeam.Kind.allCases {
      let (off, at) = worst(kind, places)
      XCTAssertLessThan(off, 0.01, "\(kind) at \(at)")
    }
  }

  func testOursFollowTheirFormulasInsideEveryCell() {
    for kind in LampBeam.Kind.allCases {
      let beam = LampBeam(kind), turns = beam.round.count > 1 ? beam.round + [360] : [0, 360]
      var places: [SIMD2<Float>] = []
      for (low, high) in zip(beam.away, beam.away.dropFirst()) {
        for (from, to) in zip(turns, turns.dropFirst()) {
          let a = (low + high) / 2, p = (from + to) / 2
          places += [SIMD2(a, p), SIMD2(a, from), SIMD2(low, p)]
        }
      }
      let (off, at) = worst(kind, places)
      XCTAssertLessThan(off, 0.01, "\(kind) at \(at)")
    }
  }

  /// A direction so many degrees to the right and up.
  private func seen(_ h: Float, _ v: Float) -> SIMD3<Float> { SIMD3(-tan(h * .pi / 180), tan(v * .pi / 180), 1) }

  func testLowBeamHasASharpEdge() {
    let beam = LampBeam(.lowBeam), edge: Float = -0.57
    for h: Float in [-10, -5, -2] {
      XCTAssertLessThan(beam.strength(seen(h, edge + 1)), 0.02, "\(h)")
      XCTAssertGreaterThan(beam.strength(seen(h, edge - 1)), 0.5, "\(h)")
    }
    XCTAssertGreaterThan(beam.strength(seen(8, edge + 1)), 0.5, "the edge rises on the right")
    XCTAssertEqual(beam.strength(away: 60, round: 270), 0)
  }

  func testStreetAndShade() {
    let street = LampBeam(.street)
    XCTAssertGreaterThan(street.strength(away: 62, round: 18), street.strength(away: 0, round: 0))
    XCTAssertGreaterThan(street.strength(away: 62, round: 162), street.strength(away: 0, round: 0))
    for away: Float in [88, 89, 120, 180] {
      for turn: Float in [0, 18, 90, 162, 270] { XCTAssertEqual(street.strength(away: away, round: turn), 0) }
    }
    let shade = LampBeam(.shade)
    XCTAssertEqual(shade.strength(away: 90, round: 0), 0.08, accuracy: 1e-5)
    XCTAssertEqual(shade.strength(away: 180, round: 0), 0.63, accuracy: 1e-5)
  }

  func testReach() {
    for kind in LampBeam.Kind.allCases {
      let beam = LampBeam(kind), reach = beam.reach
      let row = beam.away.lastIndex { $0 < reach } ?? 0
      var before: Float = 0, beyond: Float = 0
      for turn in beam.round {
        before = max(before, beam.strength(away: beam.away[reach < 180 ? row : beam.away.count - 1], round: turn))
        for away in beam.away where away >= reach && reach < 180 { beyond = max(beyond, beam.strength(away: away, round: turn)) }
      }
      XCTAssertGreaterThan(before, 0.002, "\(kind)")
      XCTAssertLessThanOrEqual(beyond, 0.002, "\(kind)")
    }
    XCTAssertEqual(LampBeam(.shade).reach, 180)
    // Its faint ring falls to a 500th near 35 degrees.
    XCTAssertEqual(LampBeam(.pinSpot).reach, 36)
  }

  // MARK: Codable

  func testCodableThereAndBack() throws {
    for kind in LampBeam.Kind.allCases {
      let data = try JSONEncoder().encode(LampBeam(kind))
      XCTAssertEqual(String(decoding: data, as: UTF8.self), "{\"kind\":\"\(kind.rawValue)\"}")
      XCTAssertEqual(try JSONDecoder().decode(LampBeam.self, from: data), LampBeam(kind))
    }
    let measured = try LampBeam(ies: file(down, [0, 90, 180, 270], value), name: "Lamp")
    let back = try JSONDecoder().decode(LampBeam.self, from: JSONEncoder().encode(measured))
    XCTAssertEqual(back, measured)
    let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(measured)) as? [String: Any]).keys
    XCTAssertEqual(keys.sorted(), ["away", "candela", "light", "name", "round"])
  }

  func testBrokenInputIsRefused() {
    func json(away: String = "[0,90]", round: String = "[0]", light: String = "[1,0]", candela: String = "5") -> String {
      "{\"name\":\"a\",\"away\":\(away),\"round\":\(round),\"light\":\(light),\"candela\":\(candela)}"
    }
    let many = "[" + (0...1440).map { "\(Double($0) / 10)" }.joined(separator: ",") + "]"
    let broken = [
      "{\"kind\":\"torch\"}", json(away: "[0]", light: "[1]"), json(round: "[]", light: "[]"), json(away: many), json(round: many), json(away: "[90,0]"), json(away: "[0,0]"),
      json(away: "[0,181]"), json(away: "[-1,90]"), json(round: "[360]"), json(round: "[10,5]", light: "[1,0,1,0]"), json(light: "[1]"), json(light: "[1,2]"), json(light: "[1,-0.5]"),
      json(light: "[0,0]"), json(light: "[1,\"nan\"]"), json(away: "[0,\"inf\"]"), json(candela: "-1"), json(candela: "\"inf\""),
    ]
    let decoder = JSONDecoder()
    decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
    XCTAssertNoThrow(try decoder.decode(LampBeam.self, from: Data(json().utf8)))
    for text in broken {
      XCTAssertThrowsError(try decoder.decode(LampBeam.self, from: Data(text.utf8)), String(text.prefix(80))) { error in
        guard case DecodingError.dataCorrupted(let context) = error else { return XCTFail("\(error)") }
        XCTAssert(context.debugDescription.hasSuffix("."), context.debugDescription)
      }
    }
  }

  // MARK: Colour

  func testColourFollowsTheCurveOfGlowingBodies() {
    let curve: [(Double, SIMD2<Double>)] = [(1500, SIMD2(0.5857, 0.3931)), (2700, SIMD2(0.4599, 0.4106)), (4000, SIMD2(0.3805, 0.3768))]
    for (kelvin, expected) in curve {
      let at = LampColor.chromaticity(kelvin: kelvin)
      XCTAssertEqual(at.x, expected.x, accuracy: 0.002, "\(kelvin)")
      XCTAssertEqual(at.y, expected.y, accuracy: 0.002, "\(kelvin)")
    }
    // The light itself has them too, where Rec. 709 can show the colour: at 1500 K its blue would be below 0.
    let toRGB = simd_double3x3(rows: [SIMD3(3.2409699, -1.5373832, -0.4986108), SIMD3(-0.9692436, 1.8759675, 0.0415551), SIMD3(0.0556301, -0.2039770, 1.0569715)])
    for (kelvin, expected) in curve.dropFirst() {
      let xyz = toRGB.inverse * SIMD3<Double>(LampColor.light(kelvin: Float(kelvin)))
      XCTAssertEqual(xyz.x / xyz.sum(), expected.x, accuracy: 0.002, "\(kelvin)")
      XCTAssertEqual(xyz.y / xyz.sum(), expected.y, accuracy: 0.002, "\(kelvin)")
    }
    XCTAssertEqual(LampColor.light(kelvin: 1500).z, 0)
  }

  func testColourIsWhiteAt6504AndAlwaysAsBright() {
    let white = LampColor.light(kelvin: 6504)
    for channel in 0..<3 { XCTAssertEqual(white[channel], 1, accuracy: 0.001) }
    var before = LampColor.light(kelvin: 1000)
    for kelvin in stride(from: Float(1000), through: 12000, by: 50) {
      let light = LampColor.light(kelvin: kelvin)
      XCTAssertEqual(simd_dot(light, SIMD3(0.2126, 0.7152, 0.0722)), 1, accuracy: 1e-5, "\(kelvin)")
      XCTAssertGreaterThanOrEqual(light.min(), 0, "\(kelvin)")
      XCTAssertLessThanOrEqual(light.x, before.x + 1e-5, "\(kelvin)")
      XCTAssertGreaterThanOrEqual(light.z, before.z - 1e-5, "\(kelvin)")
      before = light
    }
    XCTAssertGreaterThan(LampColor.light(kelvin: 1000).x, LampColor.light(kelvin: 12000).x + 1)
    XCTAssertGreaterThan(before.z, 1)
  }
}
