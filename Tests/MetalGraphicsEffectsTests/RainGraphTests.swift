import MetalGraphicsNodes
import XCTest
import simd
@testable import MetalGraphicsEffects

final class RainGraphTests: XCTestCase {
  private func assertThrows(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
    XCTAssertThrowsError(try body(), file: file, line: line) { XCTAssertEqual(($0 as? any LocalizedError)?.errorDescription, message, "\($0)", file: file, line: line) }
  }

  func testTheReadyRain() throws {
    let graph = EffectGraph.rain
    try graph.validate()
    XCTAssertEqual(try JSONDecoder().decode(EffectGraph.self, from: JSONEncoder().encode(graph)), graph)
    XCTAssertEqual(Set(graph.nodes.map { "\($0.position)" }).count, graph.nodes.count)
    XCTAssertTrue(graph.isRain)
    XCTAssertFalse(graph.isWater)
    XCTAssertFalse(graph.showsNothing)
    XCTAssertEqual(graph.pushes, [])
    XCTAssertEqual(try graph.rainfall(), RainRecipe(rain: RainFall(rate: 25, wind: [0.8, 0, 0.3]), strength: 1, streak: 0.004, pace: 1, before: 5, uneven: 20, soaks: 0, size: 24, cell: 0.06))
    assertThrows("This effect is rain, and has no air.") { _ = try graph.recipe() }
    assertThrows("This effect has no water.") { _ = try graph.water() }
    assertThrows("This effect has no rain.") { _ = try EffectGraph.smoke.rainfall() }
    XCTAssertFalse(EffectGraph.smoke.isRain)
  }

  func testWhatIsWiredUpCounts() throws {
    var graph = EffectGraph.rain
    try graph.remove("wind")
    XCTAssertEqual(try graph.rainfall().rain.wind, .zero)
    XCTAssertFalse(graph.showsNothing)
    try graph.set("rain", "size", .number(400))
    let recipe = try graph.rainfall()
    XCTAssertEqual(recipe.cell, 400.0 / 512, accuracy: 1e-6)
    XCTAssertNoThrow(try ThinWater(.init(tops: try TopMap(middle: .zero, size: [400, 400], cell: recipe.cell, ground: 0), uneven: 6, soaks: 0)))
    try graph.add(.turbulence)
    try graph.connect(.init("turbulence", "out"), .init("rain", "forces"))
    assertThrows("Turbulence moves only air.") { _ = try graph.rainfall() }
    try graph.disconnect(.init("rain", "look"), .init("output", "looks"))
    XCTAssertTrue(graph.showsNothing)
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.rainfall() }
    assertThrows("An effect has one Air, Water, Rain, Cloud or Cloud File node.") { try graph.add(.air) }
    assertThrows("\"Rain\" takes 0.1 to 200 mm/h.") { try graph.set("rain", "rate", .number(500)) }
  }

  func testWhatFitsRain() {
    XCTAssertEqual(EffectNodeKind.allCases.filter { $0.fits(.rain) }, [.wind, .output, .rain])
    XCTAssertFalse(EffectNodeKind.rain.fits(.air))
    XCTAssertFalse(EffectNodeKind.rain.fits(.water))
    XCTAssertTrue(EffectNodeKind.kept.contains(.rain))
    XCTAssertEqual(EffectNodeKind.rain.definition.group, .solvers)
    XCTAssertEqual(RainFall(rate: 500).rate, 200)
    XCTAssertEqual(RainFall(rate: 36).grams, 10)
  }

  func testTooLargeAMap() {
    assertThrows("That area would have more than a million cells under the rain. Take larger cells or a smaller area.") {
      _ = try TopMap(middle: .zero, size: [20, 20], cell: 0.01, ground: 0)
    }
  }
}
