import MetalGraphicsNodes
import XCTest
import simd
@testable import MetalGraphicsEffects

final class WaterGraphTests: XCTestCase {
  private func assertThrows(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
    XCTAssertThrowsError(try body(), file: file, line: line) { XCTAssertEqual(($0 as? any LocalizedError)?.errorDescription, message, "\($0)", file: file, line: line) }
  }

  func testReadyEffectsValidateRoundTripAndGiveTheirNumbers() throws {
    let vessel = UUID()
    for graph in [EffectGraph.tap, .tank, .filled(vessel, size: [0.1, 0.12, 0.1])] {
      try graph.validate()
      XCTAssertEqual(try JSONDecoder().decode(EffectGraph.self, from: JSONEncoder().encode(graph)), graph)
      XCTAssertEqual(Set(graph.nodes.map { "\($0.position)" }).count, graph.nodes.count)
      XCTAssertTrue(graph.isWater)
      XCTAssertFalse(graph.showsNothing)
      let water = try graph.water()
      XCTAssertEqual(water.meets, .all)
      XCTAssertEqual(water.spray, WaterSpray())
      XCTAssertEqual(water.look, WaterLook())
      XCTAssertNoThrow(try WaterBox(size: water.size, cell: water.cell))
      XCTAssertNoThrow(try WaterBox(size: water.size, cell: water.fineCell))
      XCTAssertEqual(graph.pushes, [])
      assertThrows("This effect is water, and has no air.") { _ = try graph.recipe() }
    }
    let tap = try EffectGraph.tap.water()
    XCTAssertEqual(tap.taps[0].flow, 0.0002, accuracy: 1e-9)
    XCTAssertEqual(tap.taps[0].speed, 0.6366, accuracy: 1e-4)
    XCTAssertEqual(tap.taps[0].way, [0, -1, 0])
    XCTAssertEqual(tap.taps[0].steps, 1...(.max))
    XCTAssertEqual(tap.closed(standing: true), .floor)
    XCTAssertEqual(tap.closed(standing: false), [])
    let tank = try EffectGraph.tank.water()
    XCTAssertEqual(tank.fills, [.init(form: .tank, level: 0.5, offset: .zero)])
    XCTAssertEqual(tank.closed(standing: true), [.left, .right, .back, .front, .floor])
    XCTAssertTrue(tank.floats)
    let glass = try EffectGraph.filled(vessel, size: [0.1, 0.12, 0.1]).water()
    XCTAssertEqual(glass.fills, [.init(form: .vessel(vessel), level: 0.9, offset: .zero)])
    XCTAssertEqual(glass.size, [0.26, 0.3, 0.26])
    XCTAssertEqual([glass.cell, glass.fineCell], [0.002, 0.0013])
    for size: SIMD3<Float> in [[0.05, 0.02, 0.05], [0.3, 0.3, 0.3], [2, 0.6, 1], [40, 3, 20]] {
      let one = try EffectGraph.filled(vessel, size: size).water()
      XCTAssertNoThrow(try WaterBox(size: one.size, cell: one.fineCell), "\(size)")
      XCTAssertLessThanOrEqual(one.fineCell, one.cell)
    }
    XCTAssertFalse(try EffectGraph.smoke.recipe().sources.isEmpty)
    XCTAssertFalse(EffectGraph.smoke.isWater)
    assertThrows("This effect has no water.") { _ = try EffectGraph.smoke.water() }
  }

  func testWhatIsWiredUpCounts() throws {
    var graph = EffectGraph.tank
    try graph.set("filled", "shape", .text("sphere"))
    try graph.set("filled", "size", .vector([0.4, 1, 1]))
    try graph.set("filled", "offset", .vector([0, 2, 0]))
    XCTAssertEqual(try graph.water().fills, [.init(form: .shape(.sphere(radius: 0.2)), level: 0.5, offset: [0, 2, 0])])
    try graph.add(.tap)
    XCTAssertEqual(try graph.water().taps, [])
    try graph.connect(.init("tap", "out"), .init("water", "sources"))
    try graph.set("tap", "starts", .number(1))
    try graph.set("tap", "lasts", .number(0.5))
    try graph.set("tap", "way", .vector([1, 0, 1]))
    let tap = try XCTUnwrap(graph.water().taps.first)
    XCTAssertEqual(tap.steps, 121...180)
    XCTAssertEqual(simd_length(tap.way), 1, accuracy: 1e-6)
    try graph.set("tap", "way", .vector(.zero))
    assertThrows("\"Way\" of \"tap\" has to lead somewhere.") { _ = try graph.water() }
    try graph.set("tap", "way", .vector([0, 1, 0]))
    try graph.add(.wind)
    try graph.set("wind", "wind", .vector([3, 0, 0]))
    try graph.connect(.init("wind", "out"), .init("water", "forces"))
    XCTAssertEqual(try graph.water().wind, [3, 0, 0])
    try graph.remove("spray")
    XCTAssertNil(try graph.water().spray)
    try graph.remove("waterLook")
    XCTAssertTrue(graph.showsNothing)
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.water() }
  }

  func testAirAndWaterDoNotMix() throws {
    var graph = EffectGraph.tank
    assertThrows("An effect has one Air, Water, Rain, Cloud or Cloud File node.") { try graph.add(.air) }
    assertThrows("An effect has one Air, Water, Rain, Cloud or Cloud File node.") { try EffectGraph(nodes: graph.nodes.filter { $0.kind != .water }).validate() }
    assertThrows("\"Sources\" of \"Water\" takes a stream, not a source.") {
      try graph.add(.point)
      try graph.connect(.init("point", "out"), .init("water", "sources"))
    }
    try graph.add(.turbulence)
    try graph.connect(.init("turbulence", "out"), .init("water", "forces"))
    assertThrows("Turbulence moves only air.") { _ = try graph.water() }

    let water = EffectNodeKind.allCases.filter { $0.fits(.water) }, air = EffectNodeKind.allCases.filter { $0.fits(.air) }
    XCTAssertEqual(water, [.wind, .objects, .output, .tap, .filled, .water, .spray, .waterLook])
    XCTAssertEqual(Set(water).intersection(air), [.wind, .objects, .output])
    XCTAssertEqual(Set(water).union(air), Set(EffectNodeKind.allCases).subtracting([.rain, .cloud, .cloudFile]))
    XCTAssertEqual(EffectNodeKind.kept, [.air, .water, .rain, .cloud, .cloudFile, .output])
  }
}
