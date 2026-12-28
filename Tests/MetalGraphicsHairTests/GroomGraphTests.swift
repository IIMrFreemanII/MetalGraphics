import XCTest
import MetalGraphicsNodes
import simd
@testable import MetalGraphicsHair

final class GroomGraphTests: XCTestCase {
  private func assertThrows(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
    XCTAssertThrowsError(try body(), file: file, line: line) {
      XCTAssertEqual(($0 as? any LocalizedError)?.errorDescription, message, "\($0)", file: file, line: line)
    }
  }

  func testEveryKindHasSoundSettings() {
    for kind in GroomNodeKind.allCases {
      let definition = kind.definition
      XCTAssertFalse(definition.title.isEmpty, "\(kind)")
      XCTAssertEqual(Set(definition.settings.map(\.name)).count, definition.settings.count, "\(kind)")
      for setting in definition.settings {
        XCTAssertNoThrow(try setting.check(setting.standard), "\(kind) \(setting.name)")
        XCTAssertTrue(setting.help.hasSuffix("."), "\(kind) \(setting.name)")
        XCTAssertFalse(setting.help.dropLast().contains(". "), "\(kind) \(setting.name)")
      }
    }
  }

  func testRawValuesAreThoseInFiles() {
    XCTAssertEqual(GroomNodeKind.allCases.map(\.rawValue), [
      "scalp", "curves", "guides", "guideCurves", "length", "part", "direction", "lift", "bend", "smooth", "tie", "braid", "simulate", "hair",
      "clump", "wave", "frizz", "strays", "trim", "thickness", "noise", "random", "along", "picture", "output",
    ])
  }

  func testAWireThatDoesNotFitIsRefused() {
    var graph = GroomGraph.standard
    assertThrows("\"Hairs\" of \"Clump\" takes hairs, not guides.") { try graph.connect(.init("length", "guides"), .init("clump", "hairs")) }
    XCTAssertEqual(graph, .standard)
  }

  func testGiverGoesPastWhatIsSwitchedOff() throws {
    var graph = GroomGraph.standard
    XCTAssertEqual(graph.giver(of: "hair", "guides")?.id, "direction")
    try graph.turn("direction", on: false)
    try graph.turn("length", on: false)
    XCTAssertEqual(graph.giver(of: "hair", "guides")?.id, "guides")
    XCTAssertNil(graph.giver(of: "hair", "mask"))
    try graph.turn("guides", on: false)
    XCTAssertNil(graph.giver(of: "hair", "guides"))
  }

  func testGiverLetsAMaskThroughASwitchedOffMaskAndScalp() throws {
    var graph = GroomGraph.standard
    try graph.add(.noise)
    try graph.add(.random)
    try graph.connect(.init("noise", "mask"), .init("random", "mask"))
    try graph.connect(.init("random", "mask"), .init("scalp", "mask"))
    try graph.turn("random", on: false)
    try graph.turn("scalp", on: false)
    XCTAssertEqual(graph.giver(of: "guides", "skin")?.id, "noise")
  }

  func testGiverGivesNothingPastASwitchedOffHair() throws {
    var graph = GroomGraph.standard
    try graph.turn("hair", on: false)
    XCTAssertNil(graph.giver(of: "clump", "hairs"))
    try graph.turn("clump", on: false)
    XCTAssertNil(graph.giver(of: "wave", "hairs"))
  }

  func testWorkingLeavesOutWhatIsOffOrLeadsNowhere() throws {
    var graph = GroomGraph.standard
    try graph.add(.curves)
    try graph.add(.part)
    try graph.connect(.init("curves", "curves"), .init("part", "line"))
    try graph.turn("wave", on: false)
    XCTAssertEqual(graph.working.map(\.id), ["scalp", "guides", "length", "direction", "hair", "clump", "frizz", "thickness", "output"])
    try graph.turn("hair", on: false)
    XCTAssertEqual(graph.working.map(\.id), ["clump", "frizz", "thickness", "output"])
    try graph.turn("output", on: false)
    XCTAssertEqual(graph.working, [])
  }

  func testWorkingPutsEveryNodeAfterWhatItTakesFrom() {
    let graph = GroomGraph(nodes: GroomGraph.standard.nodes.reversed(), wires: GroomGraph.standard.wires)
    XCTAssertEqual(graph.working.map(\.id), GroomGraph.standard.nodes.map(\.id))
  }

  func testStandardIsValidAndSurvivesJSON() throws {
    let graph = GroomGraph.standard
    try graph.validate()
    XCTAssertEqual(graph.nodes.map(\.id), ["scalp", "guides", "length", "direction", "hair", "clump", "wave", "frizz", "thickness", "output"])
    XCTAssertEqual(graph.nodes.map(\.position.x), (0..<10).map { Float($0) * 220 })
    XCTAssertTrue(graph.nodes.allSatisfy(\.settings.isEmpty))
    XCTAssertEqual(graph.wires.count, 9)
    XCTAssertEqual(try JSONDecoder().decode(GroomGraph.self, from: JSONEncoder().encode(graph)), graph)
  }

  func testAGraphWithoutAnOutputIsRefused() {
    assertThrows("A groom has one Output node.") { try GroomGraph(nodes: [GroomNode(id: "hair", kind: .hair)]).validate() }
  }

  /// Two places a side: black and white above, grey and black below.
  private func picture() throws -> GroomPicture { try GroomPicture(width: 2, height: 2, bytes: Data([0, 255, 102, 0])) }

  func testPictureAtTheMiddleOfAPlace() throws {
    let picture = try picture()
    XCTAssertEqual(picture.value([0.25, 0.25]), 0)
    XCTAssertEqual(picture.value([0.75, 0.25]), 1)
    XCTAssertEqual(picture.value([0.25, 0.75]), 0.4, accuracy: 1e-6)
  }

  func testPictureHalfWayBetweenPlaces() throws {
    let picture = try picture()
    XCTAssertEqual(picture.value([0.5, 0.25]), 0.5, accuracy: 1e-6)
    XCTAssertEqual(picture.value([0.25, 0.5]), 0.2, accuracy: 1e-6)
    XCTAssertEqual(picture.value([0.5, 0.5]), 0.35, accuracy: 1e-6)
  }

  func testPictureRepeatsAcrossItsEdge() throws {
    let picture = try picture()
    XCTAssertEqual(picture.value([0, 0.25]), 0.5, accuracy: 1e-6)
    XCTAssertEqual(picture.value([0.25, 1]), 0.2, accuracy: 1e-6)
    XCTAssertEqual(picture.value([1.75, -0.75]), 1, accuracy: 1e-6)
  }

  func testPictureOfAWrongSizeIsRefused() throws {
    for (width, height) in [(0, 1), (1, 0), (1025, 1), (1, 1025)] {
      assertThrows("A picture has 1 to 1024 places a side.") { _ = try GroomPicture(width: width, height: height, bytes: Data(count: width * height)) }
    }
    assertThrows("A picture has one byte for each of its places.") { _ = try GroomPicture(width: 2, height: 2, bytes: Data(count: 3)) }
    let written = Data(#"{"width":2,"height":2,"bytes":"AAAA"}"#.utf8)
    assertThrows("A picture has one byte for each of its places.") { _ = try JSONDecoder().decode(GroomPicture.self, from: written) }
    let picture = try picture()
    XCTAssertEqual(try JSONDecoder().decode(GroomPicture.self, from: JSONEncoder().encode(picture)), picture)
  }
}
