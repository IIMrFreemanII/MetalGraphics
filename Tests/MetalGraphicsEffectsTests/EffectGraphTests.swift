import XCTest
import simd
@testable import MetalGraphicsEffects

final class EffectGraphTests: XCTestCase {
  private func assertThrows(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
    XCTAssertThrowsError(try body(), file: file, line: line) {
      XCTAssertEqual(($0 as? EffectError)?.message, message, "\($0)", file: file, line: line)
    }
  }

  private func read(_ json: String) throws -> EffectGraph { try JSONDecoder().decode(EffectGraph.self, from: Data(json.utf8)) }

  private func json(_ graph: EffectGraph) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(graph), as: UTF8.self)
  }

  func testReadyEffectValidatesRoundTripsAndGivesTheDefaults() throws {
    let graph = EffectGraph.smoke
    try graph.validate()
    XCTAssertEqual(try read(json(graph)), graph)
    XCTAssertEqual(Set(graph.nodes.map { "\($0.position)" }).count, graph.nodes.count)
    let recipe = try graph.recipe()
    XCTAssertEqual(recipe.cell, 0.04)
    XCTAssertEqual(recipe.fineCell, 0.015)
    XCTAssertEqual(recipe.size, [4, 6, 4])
    XCTAssertTrue(recipe.floor)
    XCTAssertEqual(recipe.sources, [.init(shape: .sphere(radius: 0.15), offset: .zero, object: nil, smoke: 0.15, heat: 2,
                                          speed: [0, 0.3, 0], uneven: 0.5)])
    var weather = AirWeather()
    weather.wind = [0.6, 0, 0]
    weather.gusts = 0.3
    weather.turbulence = 1.5
    weather.turbulenceSize = 0.6
    weather.swirl = 3
    weather.cooling = 0.25
    XCTAssertEqual(recipe.weather, weather)
    XCTAssertEqual(recipe.meets, .all)
    XCTAssertEqual(recipe.look, SmokeLook())
  }

  func testEveryDefaultPassesItsOwnCheck() throws {
    for kind in EffectNodeKind.allCases {
      XCTAssertEqual(kind.definition.kind, kind)
      for setting in kind.definition.settings {
        XCTAssertNoThrow(try setting.check(setting.standard), "\(kind) \(setting.name)")
        XCTAssertFalse(setting.help.isEmpty)
      }
    }
  }

  func testChecksSayWhatASettingTakes() {
    var graph = EffectGraph.smoke
    assertThrows("\"Wind\" takes −50 to 50 m/s.") { try graph.set("wind", "wind", .vector([0, 51, 0])) }
    assertThrows("\"Density\" takes 0 to 20.") { try graph.set("smokeLook", "density", .number(.nan)) }
    assertThrows("\"Heat\" takes 0 to 10000 kW.") { try graph.set("point", "heat", .text("hot")) }
    assertThrows("\"Colour\" takes three numbers, 0 to 1.") { try graph.set("smokeLook", "color", .vector([2, 0, 0])) }
    assertThrows("\"Meets\" takes \"all\" or \"marked\".") { try graph.set("objects", "meets", .text("none")) }
    assertThrows("\"Floor\" takes true or false.") { try graph.set("air", "floor", .number(1)) }
    assertThrows("\"Wind\" has no setting \"heat\".") { try graph.set("wind", "heat", .number(1)) }
    assertThrows("\"Wind\" has no setting \"heat\".") { _ = try graph.value("wind", "heat") }
    assertThrows("There is no node \"wnd\".") { try graph.set("wnd", "wind", .number(1)) }
    XCTAssertEqual(graph, .smoke)
  }

  func testEditing() throws {
    var graph = EffectGraph.smoke
    XCTAssertEqual(try graph.add(.wind, at: [1, 2]), "wind2")
    XCTAssertEqual(try graph.add(.wind), "wind3")
    XCTAssertEqual(graph.node("wind2")?.position, [1, 2])
    try graph.move("wind2", to: [3, 4])
    XCTAssertEqual(graph.node("wind2")?.position, [3, 4])
    try graph.connect(.init("wind2", "out"), .init("air", "forces"))
    try graph.disconnect(.init("wind2", "out"), .init("air", "forces"))
    assertThrows("There is no wire from \"wind2\" to \"air\".") { try graph.disconnect(.init("wind2", "out"), .init("air", "forces")) }
    try graph.remove("wind")
    XCTAssertNil(graph.node("wind"))
    XCTAssertFalse(graph.wires.contains { $0.from.node == "wind" })
    assertThrows("There is no node \"wind\".") { try graph.remove("wind") }
    assertThrows("There is no node \"wind\".") { try graph.move("wind", to: .zero) }
    assertThrows("An effect has one Air node.") { try graph.add(.air) }
    assertThrows("An effect has one Output node.") { try graph.add(.output) }
    while graph.nodes.count < 64 { try graph.add(.point) }
    assertThrows("An effect has at most 64 nodes.") { try graph.add(.point) }
  }

  func testConnectRefusesWhatDoesNotFit() throws {
    var graph = EffectGraph.smoke
    try graph.add(.smokeLook)
    let cases: [(EffectPort, EffectPort, String)] = [
      (.init("wnd", "out"), .init("air", "forces"), "There is no node \"wnd\"."),
      (.init("wind", "out"), .init("wnd", "forces"), "There is no node \"wnd\"."),
      (.init("air", "sources"), .init("smokeLook2", "gas"), "\"Air\" gives no \"sources\"."),
      (.init("wind", "out"), .init("air", "gas"), "\"Air\" takes no \"gas\"."),
      (.init("wind", "out"), .init("air", "sources"), "\"Sources\" of \"Air\" takes a source, not a force."),
      (.init("wind", "out"), .init("air", "forces"), "\"Wind\" already leads to \"Forces\" of \"Air\"."),
    ]
    let before = graph
    for (from, to, message) in cases { assertThrows(message) { try graph.connect(from, to) } }
    XCTAssertEqual(graph, before)
    try graph.connect(.init("air", "gas"), .init("smokeLook2", "gas"))
    try graph.disconnect(.init("air", "gas"), .init("smokeLook2", "gas"))
    var full = graph
    try full.remove("air")
    try full.add(.air)
    try full.connect(.init("air", "gas"), .init("smokeLook", "gas"))
    var other = EffectGraph(nodes: full.nodes + [EffectNode(id: "air2", kind: .air)], wires: full.wires)
    assertThrows("\"Gas\" of \"Smoke Look\" already has a wire.") { try other.connect(.init("air2", "gas"), .init("smokeLook", "gas")) }
  }

  func testValidateSaysWhatIsWrong() {
    let smoke = EffectGraph.smoke
    func check(_ message: String, _ nodes: [EffectNode], _ wires: [EffectWire] = []) {
      assertThrows(message) { try EffectGraph(nodes: smoke.nodes + nodes, wires: smoke.wires + wires).validate() }
    }
    check("A node needs an id.", [EffectNode(id: "", kind: .wind)])
    check("Two nodes are called \"wind\".", [EffectNode(id: "wind", kind: .wind)])
    check("\"Wind\" has no setting \"heat\".", [EffectNode(id: "w", kind: .wind, settings: ["heat": .number(1)])])
    check("\"Gusts\" takes 0 to 1.", [EffectNode(id: "w", kind: .wind, settings: ["gusts": .number(2)])])
    check("\"Wind\" already leads to \"Forces\" of \"Air\".", [], [smoke.wires[1]])
    check("There is no node \"wnd\".", [], [EffectWire(.init("wnd", "out"), .init("air", "forces"))])
    check("An effect has one Air node.", [EffectNode(id: "air2", kind: .air)])
    check("An effect has one Output node.", [EffectNode(id: "output2", kind: .output)])
    check("An effect has at most 64 nodes.", (0..<58).map { EffectNode(id: "p\($0)", kind: .point) })
    assertThrows("An effect has one Air node.") { try EffectGraph(nodes: [EffectNode(id: "w", kind: .wind)]).validate() }
    XCTAssertNoThrow(try EffectGraph().validate())
  }

  // The catalogue's types allow no circle, so only wires that do not fit can make one.
  func testCircleIsRefused() {
    let back = EffectWire(.init("output", "out"), .init("air", "forces"))
    let graph = EffectGraph(nodes: EffectGraph.smoke.nodes, wires: EffectGraph.smoke.wires + [back])
    assertThrows("The wires go in a circle.") { _ = try graph.order() }
  }

  func testOrderPutsEveryNodeAfterWhatItTakesFrom() throws {
    let smoke = EffectGraph.smoke
    let reversed = EffectGraph(nodes: smoke.nodes.reversed(), wires: smoke.wires)
    XCTAssertEqual(try reversed.order().map(\.id), ["objects", "turbulence", "wind", "point", "air", "smokeLook", "output"])
    for _ in 0..<10 {
      let order = try EffectGraph(nodes: smoke.nodes.shuffled(), wires: smoke.wires).order().map(\.id)
      XCTAssertEqual(order.suffix(3), ["air", "smokeLook", "output"])
    }
  }

  func testRecipeTakesOnlyWhatIsWired() throws {
    var graph = EffectGraph.smoke
    let plain = try graph.recipe()
    try graph.add(.point)
    try graph.add(.wind)
    try graph.add(.turbulence)
    try graph.add(.smokeLook)
    try graph.set("smokeLook2", "density", .number(5))
    XCTAssertEqual(try graph.recipe(), plain)
    try graph.remove("point")
    try graph.remove("objects")
    XCTAssertEqual(try graph.recipe().sources, [])
    XCTAssertEqual(try graph.recipe().meets, .none)
    try graph.disconnect(.init("air", "gas"), .init("smokeLook", "gas"))
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.recipe() }
    try graph.remove("smokeLook")
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.recipe() }
    assertThrows("Nothing leads to \"Output\".") { _ = try EffectGraph().recipe() }
  }

  func testForcesAndLooksAddUp() throws {
    var graph = EffectGraph.smoke
    try graph.add(.wind)
    try graph.set("wind2", "wind", .vector([0, 0, 2]))
    try graph.set("wind2", "gusts", .number(0.8))
    try graph.add(.turbulence)
    try graph.set("turbulence2", "strength", .number(4))
    try graph.set("turbulence2", "size", .number(2))
    try graph.add(.objects)
    try graph.set("objects2", "meets", .text("marked"))
    for id in ["wind2", "turbulence2", "objects2"] { try graph.connect(.init(id, "out"), .init("air", "forces")) }
    try graph.add(.smokeLook)
    try graph.set("smokeLook2", "density", .number(5))
    try graph.connect(.init("air", "gas"), .init("smokeLook2", "gas"))
    try graph.connect(.init("smokeLook2", "look"), .init("output", "looks"))
    let recipe = try graph.recipe()
    XCTAssertEqual(recipe.weather.wind, [0.6, 0, 2])
    XCTAssertEqual(recipe.weather.gusts, 0.8)
    XCTAssertEqual(recipe.weather.turbulence, 5.5)
    XCTAssertEqual(recipe.weather.swirl, 6)
    XCTAssertEqual(recipe.weather.turbulenceSize, 2)
    XCTAssertEqual(recipe.meets, .all)
    XCTAssertEqual(recipe.look.density, 1)
    try graph.remove("objects")
    XCTAssertEqual(try graph.recipe().meets, .marked)
  }

  func testShapeSources() throws {
    var graph = EffectGraph.smoke
    try graph.add(.shape)
    try graph.connect(.init("shape", "out"), .init("air", "sources"))
    try graph.set("shape", "size", .vector([2, 4, 6]))
    XCTAssertEqual(try graph.recipe().sources.last?.shape, .box(half: [1, 2, 3]))
    try graph.set("shape", "shape", .text("sphere"))
    XCTAssertEqual(try graph.recipe().sources.last?.shape, .sphere(radius: 1))
    try graph.set("shape", "shape", .text("cylinder"))
    XCTAssertEqual(try graph.recipe().sources.last?.shape, .cylinder(radius: 1, half: 2))
    let id = UUID()
    try graph.set("shape", "object", .text(id.uuidString))
    XCTAssertEqual(try graph.recipe().sources.last?.object, id)
    try graph.set("shape", "object", .text("chimney"))
    assertThrows("\"Object\" of \"shape\" is not the id of an object.") { _ = try graph.recipe() }
  }

  func testDefaultsLeaveNoTraceInTheFile() throws {
    var graph = EffectGraph.smoke
    let plain = try json(graph)
    XCTAssertFalse(plain.contains("settings"))
    try graph.set("point", "heat", .number(3))
    XCTAssertTrue(try json(graph).contains(#""settings":{"heat":3}"#))
    XCTAssertEqual(try graph.value("point", "heat"), .number(3))
    try graph.set("point", "heat", .number(2))
    XCTAssertEqual(try json(graph), plain)
    XCTAssertEqual(try graph.value("point", "heat"), .number(2))
  }

  func testWrittenFormAndItsKindsOfValue() throws {
    let graph = try read("""
      {"version":1,"nodes":[{"id":"point","kind":"point","settings":{"heat":3,"speed":[1,2,3]}},
      {"id":"air","kind":"air","position":[220,0],"settings":{"floor":false}},{"id":"output","kind":"output"}],
      "wires":[{"from":["point","out"],"to":["air","sources"]}]}
      """)
    XCTAssertEqual(graph.node("point")?.settings, ["heat": .number(3), "speed": .vector([1, 2, 3])])
    XCTAssertEqual(graph.node("air")?.settings, ["floor": .flag(false)])
    XCTAssertEqual(graph.node("point")?.position, .zero)
    XCTAssertTrue(try json(graph).contains(#""wires":[{"from":["point","out"],"to":["air","sources"]}]"#))
  }

  func testReadingRefusesWhatIsWrong() {
    func file(_ node: String, version: Int = 1) -> String {
      #"{"version":\#(version),"nodes":[\#(node),{"id":"air","kind":"air"},{"id":"output","kind":"output"}],"wires":[]}"#
    }
    assertThrows("This effect was made by a newer version.") { _ = try read(file(#"{"id":"f","kind":"fire"}"#, version: 2)) }
    assertThrows("There is no node kind \"fire\".") { _ = try read(file(#"{"id":"f","kind":"fire"}"#)) }
    assertThrows("\"Wind\" has no setting \"heat\".") { _ = try read(file(#"{"id":"w","kind":"wind","settings":{"heat":1}}"#)) }
    assertThrows("\"Gusts\" takes 0 to 1.") { _ = try read(file(#"{"id":"w","kind":"wind","settings":{"gusts":3}}"#)) }
  }
}
