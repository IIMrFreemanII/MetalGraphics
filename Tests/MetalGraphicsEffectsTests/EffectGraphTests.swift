import XCTest
import MetalGraphicsNodes
import simd
@testable import MetalGraphicsEffects

final class EffectGraphTests: XCTestCase {
  private func assertThrows(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
    XCTAssertThrowsError(try body(), file: file, line: line) {
      XCTAssertEqual(($0 as? any LocalizedError)?.errorDescription, message, "\($0)", file: file, line: line)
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

  func testReadyFireValidatesRoundTripsAndGivesItsNumbers() throws {
    let graph = EffectGraph.fire
    try graph.validate()
    XCTAssertEqual(try read(json(graph)), graph)
    XCTAssertEqual(Set(graph.nodes.map { "\($0.position)" }).count, graph.nodes.count)
    let recipe = try graph.recipe()
    XCTAssertEqual(recipe.cell, 0.02)
    XCTAssertEqual(recipe.fineCell, 0.005)
    XCTAssertEqual(recipe.size, [2.5, 2.5, 2.5])
    XCTAssertTrue(recipe.floor)
    XCTAssertEqual(recipe.sources, [.init(shape: .cylinder(radius: 0.25, half: 0.02), offset: .zero, object: nil, smoke: 0, heat: 0,
                                          speed: .zero, uneven: 0.3, fuel: 50 / 14, isLit: true)])
    XCTAssertEqual(recipe.weather, AirWeather(wind: [0.1, 0, 0], gusts: 0.4, turbulence: 0.5, turbulenceSize: 0.3, swirl: 2, cooling: 0.1))
    XCTAssertEqual(recipe.meets, .all)
    XCTAssertEqual(recipe.fuel, .wood)
    XCTAssertEqual(recipe.look, SmokeLook(color: [0.35, 0.34, 0.33]))
    XCTAssertEqual(recipe.fire, FireLook())
    XCTAssertEqual(recipe.burning, [.init()])
    XCTAssertEqual(recipe.embers, 1)
  }

  func testReadyCampfireValidatesRoundTripsAndGivesItsNumbers() throws {
    let wood = UUID(), graph = EffectGraph.campfire(wood: wood, lighting: [-0.125, 0.03, -0.05])
    try graph.validate()
    XCTAssertEqual(try read(json(graph)), graph)
    XCTAssertEqual(Set(graph.nodes.map { "\($0.position)" }).count, graph.nodes.count)
    let recipe = try graph.recipe()
    XCTAssertEqual([recipe.cell, recipe.fineCell], [0.015, 0.0075])
    XCTAssertEqual(recipe.sources, [.init(shape: .cylinder(radius: 0.045, half: 0.02), offset: [-0.125, 0.03, -0.05], object: nil, smoke: 0, heat: 0, speed: .zero, uneven: 0.3,
                                          fuel: 6 / 14, isLit: true, lasts: 6)])
    XCTAssertEqual(recipe.burning, [.init(object: wood, strength: 2, pace: 25, moisture: 0.12, crackle: 1)])
    XCTAssertEqual(recipe.embers, 1)
    XCTAssertEqual(recipe.meets, .all)
    XCTAssertEqual(recipe.fuel, .wood)
    XCTAssertEqual(recipe.fire, FireLook(blue: 0.06))
    XCTAssertNoThrow(try AirBox(size: recipe.size, cell: recipe.cell))
    XCTAssertEqual(try EffectGraph.campfire(lighting: .zero).recipe().burning.map(\.object), [nil], "all that is marked")
  }

  func testObjectsBurnAsWoodDoes() throws {
    var graph = EffectGraph.smoke
    try graph.add(.burning)
    XCTAssertEqual(try graph.recipe().burning, [], "it counts when it is wired")
    XCTAssertNil(try graph.recipe().fuel)
    try graph.connect(.init("burning", "out"), .init("air", "sources"))
    var recipe = try graph.recipe()
    XCTAssertEqual(recipe.burning, [.init()], "all that are marked")
    XCTAssertEqual(recipe.sources.count, 1)
    XCTAssertEqual(recipe.fuel, .wood)
    XCTAssertEqual(recipe.embers, 0)
    try graph.add(.embers)
    try graph.set("embers", "amount", .number(3))
    try graph.connect(.init("air", "gas"), .init("embers", "gas"))
    try graph.connect(.init("embers", "look"), .init("output", "looks"))
    recipe = try graph.recipe()
    XCTAssertEqual(recipe.embers, 3)
    try graph.add(.burner)
    try graph.set("burner", "fuel", .text("petrol"))
    try graph.connect(.init("burner", "out"), .init("air", "sources"))
    XCTAssertEqual(try graph.recipe().fuel, .petrol, "nothing may be there that burns")
    try graph.set("burning", "object", .text("log"))
    try graph.set("burner", "fuel", .text("wood"))
    assertThrows("\"Object\" of \"burning\" is not the id of an object.") { _ = try graph.recipe() }
    // Embers alone show nothing.
    try graph.set("burning", "object", .text(""))
    try graph.remove("smokeLook")
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.recipe() }
  }

  func testSmokeHasNeitherFuelNorFire() throws {
    let recipe = try EffectGraph.smoke.recipe()
    XCTAssertNil(recipe.fuel)
    XCTAssertNil(recipe.fire)
    XCTAssertEqual(recipe.sources.map(\.fuel), [0])
  }

  func testBurnersGiveTheFuelOfTheirPower() throws {
    var graph = EffectGraph.fire
    try graph.set("burner", "power", .number(100))
    try graph.set("burner", "radius", .number(0.5))
    try graph.set("burner", "offset", .vector([1, 2, 3]))
    try graph.set("burner", "speed", .vector([0, 1, 0]))
    for (word, fuel) in [("wood", Fuel.wood), ("petrol", .petrol), ("propane", .propane)] {
      try graph.set("burner", "fuel", .text(word))
      let recipe = try graph.recipe()
      XCTAssertEqual(recipe.fuel, fuel, word)
      XCTAssertEqual(recipe.sources.first?.fuel, 100 / fuel.heat, word)
      XCTAssertEqual(recipe.sources.first?.shape, .cylinder(radius: 0.5, half: 0.02))
      XCTAssertEqual(recipe.sources.first?.offset, [1, 2, 3])
      XCTAssertEqual(recipe.sources.first?.speed, [0, 1, 0])
    }
    assertThrows("\"Fuel\" takes \"wood\", \"petrol\" or \"propane\".") { try graph.set("burner", "fuel", .text("coal")) }
    assertThrows("\"Power\" takes 0 to 10000 kW.") { try graph.set("burner", "power", .number(-1)) }
  }

  func testAnUnlitBurnerStillGivesItsGas() throws {
    var graph = EffectGraph.fire
    try graph.set("burner", "isLit", .flag(false))
    let source = try XCTUnwrap(graph.recipe().sources.first)
    XCTAssertFalse(source.isLit)
    XCTAssertEqual(source.fuel, 50 / Fuel.wood.heat)
  }

  func testBurnersOfOneAirBurnTheSameFuel() throws {
    var graph = EffectGraph.fire
    try graph.add(.burner)
    try graph.set("burner2", "fuel", .text("petrol"))
    XCTAssertEqual(try graph.recipe().fuel, .wood, "a burner that is not wired does not count")
    try graph.connect(.init("burner2", "out"), .init("air", "sources"))
    assertThrows("All burners and bursts of an effect burn the same fuel.") { _ = try graph.recipe() }
    try graph.set("burner2", "fuel", .text("wood"))
    XCTAssertEqual(try graph.recipe().sources.count, 2)
    try graph.add(.point)
    try graph.connect(.init("point", "out"), .init("air", "sources"))
    XCTAssertEqual(try graph.recipe().fuel, .wood)
  }

  func testFireNeedsNoSmokeLook() throws {
    var graph = EffectGraph.fire
    try graph.set("fireLook", "brightness", .number(3))
    try graph.set("fireLook", "blue", .number(2))
    try graph.remove("smokeLook")
    let recipe = try graph.recipe()
    XCTAssertEqual(recipe.fire, FireLook(brightness: 3, blue: 2))
    XCTAssertEqual(recipe.look, SmokeLook(density: 0))
    try graph.disconnect(.init("air", "gas"), .init("fireLook", "gas"))
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.recipe() }
    try graph.remove("fireLook")
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.recipe() }
  }

  func testSmokeThrowsLightOnwards() throws {
    var graph = EffectGraph.smoke
    XCTAssertEqual(try graph.recipe().look.onwards, 0.5)
    try graph.set("smokeLook", "onwards", .number(0.8))
    XCTAssertEqual(try graph.recipe().look, SmokeLook(onwards: 0.8))
    assertThrows("\"Onwards\" takes 0 to 0.95.") { try graph.set("smokeLook", "onwards", .number(1)) }
  }

  func testAddingFireDoesNotChangeTheSmokeThatIsWritten() throws {
    let written = try json(.smoke)
    XCTAssertEqual(written, #"{"nodes":[{"id":"point","kind":"point"},{"id":"wind","kind":"wind","position":[0,120]},"#
      + #"{"id":"turbulence","kind":"turbulence","position":[0,240]},{"id":"objects","kind":"objects","position":[0,360]},"#
      + #"{"id":"air","kind":"air","position":[220,120]},{"id":"smokeLook","kind":"smokeLook","position":[440,180]},"#
      + #"{"id":"output","kind":"output","position":[660,160]}],"version":1,"wires":[{"from":["point","out"],"to":["air","sources"]},"#
      + #"{"from":["wind","out"],"to":["air","forces"]},{"from":["turbulence","out"],"to":["air","forces"]},"#
      + #"{"from":["objects","out"],"to":["air","forces"]},{"from":["air","gas"],"to":["smokeLook","gas"]},"#
      + #"{"from":["smokeLook","look"],"to":["output","looks"]}]}"#)
  }

  func testEveryDefaultPassesItsOwnCheck() throws {
    for kind in EffectNodeKind.allCases {
      for setting in kind.definition.settings {
        XCTAssertNoThrow(try setting.check(setting.standard), "\(kind) \(setting.name)")
        XCTAssertFalse(setting.help.isEmpty)
      }
    }
  }

  func testChecksSayWhatASettingTakes() {
    var graph = EffectGraph.smoke
    assertThrows("\"Wind\" takes three numbers, −50 to 50 m/s.") { try graph.set("wind", "wind", .vector([0, 51, 0])) }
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
    assertThrows("An effect has one Air, Water, Rain, Cloud or Cloud File node.") { try graph.add(.air) }
    assertThrows("An effect has one Output node.") { try graph.add(.output) }
    while graph.nodes.count < 64 { try graph.add(.point) }
    assertThrows("An effect has at most 64 nodes.") { try graph.add(.point) }
  }

  func testConnectRefusesWhatDoesNotFit() throws {
    var graph = EffectGraph.smoke
    try graph.add(.smokeLook)
    let cases: [(WiredPort, WiredPort, String)] = [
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
    func check(_ message: String, _ nodes: [EffectNode], _ wires: [WiredLink] = []) {
      assertThrows(message) { try EffectGraph(nodes: smoke.nodes + nodes, wires: smoke.wires + wires).validate() }
    }
    check("A node needs an id.", [EffectNode(id: "", kind: .wind)])
    check("Two nodes are called \"wind\".", [EffectNode(id: "wind", kind: .wind)])
    check("\"Wind\" has no setting \"heat\".", [EffectNode(id: "w", kind: .wind, settings: ["heat": .number(1)])])
    check("\"Gusts\" takes 0 to 1.", [EffectNode(id: "w", kind: .wind, settings: ["gusts": .number(2)])])
    check("\"Wind\" already leads to \"Forces\" of \"Air\".", [], [smoke.wires[1]])
    check("There is no node \"wnd\".", [], [WiredLink(.init("wnd", "out"), .init("air", "forces"))])
    check("An effect has one Air, Water, Rain, Cloud or Cloud File node.", [EffectNode(id: "air2", kind: .air)])
    check("An effect has one Output node.", [EffectNode(id: "output2", kind: .output)])
    check("An effect has at most 64 nodes.", (0..<58).map { EffectNode(id: "p\($0)", kind: .point) })
    assertThrows("An effect has one Output node.") { try EffectGraph(nodes: [EffectNode(id: "w", kind: .wind)]).validate() }
    assertThrows("An effect has one Air, Water, Rain, Cloud or Cloud File node.") { try EffectGraph(nodes: [EffectNode(id: "o", kind: .output)]).validate() }
    XCTAssertNoThrow(try EffectGraph().validate())
  }

  // The catalogue's types allow no circle, so only wires that do not fit can make one.
  func testCircleIsRefused() {
    let back = WiredLink(.init("output", "out"), .init("air", "forces"))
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
    XCTAssertFalse(graph.showsNothing)
    try graph.disconnect(.init("air", "gas"), .init("smokeLook", "gas"))
    XCTAssertTrue(graph.showsNothing)
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.recipe() }
    try graph.remove("smokeLook")
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.recipe() }
    assertThrows("Nothing leads to \"Output\".") { _ = try EffectGraph().recipe() }
    XCTAssertTrue(EffectGraph().showsNothing)
    var embers = EffectGraph.fire
    try embers.remove("fireLook")
    XCTAssertFalse(embers.showsNothing, "its smoke")
    try embers.remove("smokeLook")
    XCTAssertTrue(embers.showsNothing, "embers alone do not make an effect")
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
    assertThrows("An effect made by a newer version cannot be read.") { _ = try read(file(#"{"id":"f","kind":"fire"}"#, version: 2)) }
    assertThrows("There is no node kind \"fire\".") { _ = try read(file(#"{"id":"f","kind":"fire"}"#)) }
    assertThrows("\"Wind\" has no setting \"heat\".") { _ = try read(file(#"{"id":"w","kind":"wind","settings":{"heat":1}}"#)) }
    assertThrows("\"Gusts\" takes 0 to 1.") { _ = try read(file(#"{"id":"w","kind":"wind","settings":{"gusts":3}}"#)) }
  }

  /// As a scene kept it before effects were a `WiredGraph`: with settings that say what is the default anyway.
  func testAFileFromBeforeIsReadAsItWas() throws {
    let graph = try read("""
      {"version":1,"nodes":[{"id":"burner","kind":"burner","settings":{"power":6,"radius":0.045,"lasts":6,"offset":[-0.125,0.03,-0.05]}},
      {"id":"burning","kind":"burning","position":[0,120],"settings":{"object":"","pace":25,"strength":2}},
      {"id":"wind","kind":"wind","position":[0,240],"settings":{"gusts":0.4,"wind":[0.05,0,0]}},
      {"id":"turbulence","kind":"turbulence","position":[0,360],"settings":{"size":0.3,"strength":0.6,"swirl":2}},
      {"id":"objects","kind":"objects","position":[0,480]},
      {"id":"air","kind":"air","position":[220,0],"settings":{"cell":0.015,"cooling":0.1,"fine":0.0075,"size":[1.44,1.92,1.44]}},
      {"id":"fireLook","kind":"fireLook","position":[440,0],"settings":{"blue":0.06}},{"id":"embers","kind":"embers","position":[440,120]},
      {"id":"smokeLook","kind":"smokeLook","position":[440,240],"settings":{"color":[0.75,0.75,0.76],"density":0.4}},{"id":"output","kind":"output","position":[660,0]}],
      "wires":[{"from":["burner","out"],"to":["air","sources"]},{"from":["burning","out"],"to":["air","sources"]},{"from":["wind","out"],"to":["air","forces"]},
      {"from":["turbulence","out"],"to":["air","forces"]},{"from":["objects","out"],"to":["air","forces"]},{"from":["air","gas"],"to":["fireLook","gas"]},
      {"from":["air","gas"],"to":["embers","gas"]},{"from":["air","gas"],"to":["smokeLook","gas"]},{"from":["fireLook","look"],"to":["output","looks"]},
      {"from":["embers","look"],"to":["output","looks"]},{"from":["smokeLook","look"],"to":["output","looks"]}]}
      """)
    let campfire = EffectGraph.campfire(lighting: [-0.125, 0.03, -0.05])
    XCTAssertEqual(graph.nodes.map(\.id), campfire.nodes.map(\.id))
    XCTAssertEqual(graph.wires, campfire.wires)
    XCTAssertEqual(graph.node("burning"), campfire.node("burning"), "what is the default leaves no trace")
    XCTAssertEqual(try graph.recipe().burning, try campfire.recipe().burning)
    XCTAssertEqual(try read(json(graph)), graph)
  }

  /// A node of an effect has no name and no switch, so a file that gives it some is read without, and long ids stay.
  func testNodesHaveNoSwitch() throws {
    let long = String(repeating: "w", count: 90)
    var graph = try read(#"{"version":1,"nodes":[{"id":"\#(long)","kind":"wind","off":true,"name":"Breeze"},{"id":"air","kind":"air"},{"id":"output","kind":"output"}],"wires":[]}"#)
    XCTAssertEqual(graph.nodes.first, EffectNode(id: long, kind: .wind))
    let before = graph
    assertThrows("An effect has no nodes that can be named or switched off.") { try graph.turn(long, on: false) }
    assertThrows("An effect has no nodes that can be named or switched off.") { try graph.rename(long, "Breeze") }
    XCTAssertEqual(graph, before)
  }

  // MARK: What moves

  func testReadyTyreSmokeGoesWithItsCar() throws {
    let car = UUID(), graph = EffectGraph.tyreSmoke(of: car)
    try graph.validate()
    XCTAssertEqual(try read(json(graph)), graph)
    XCTAssertEqual(Set(graph.nodes.map { "\($0.position)" }).count, graph.nodes.count)
    let recipe = try graph.recipe()
    XCTAssertEqual([recipe.cell, recipe.fineCell], [0.08, 0.04])
    XCTAssertEqual(recipe.size, [40, 5, 40])
    XCTAssertTrue(recipe.floor)
    XCTAssertEqual(recipe.sources, [])
    XCTAssertEqual(recipe.movers, [.init(kind: .wheels, object: car, amount: 1, heat: 1, uneven: 0.6, mist: 1)])
    XCTAssertEqual(recipe.weather, AirWeather(wind: [0.4, 0, 0.2], gusts: 0.4, turbulence: 0.8, turbulenceSize: 0.9, swirl: 2, cooling: 0.4, fading: 0.25))
    XCTAssertNil(recipe.fuel)
    XCTAssertEqual(recipe.rests, 2400, "20 s after the last of it nothing is left")
    XCTAssertNil(try EffectGraph.tyreSmoke().recipe().movers[0].object, "the first car there is")
  }

  func testReadyExhaustBurnsPetrol() throws {
    let recipe = try EffectGraph.exhaust().recipe()
    XCTAssertEqual(try read(json(.exhaust())), .exhaust())
    XCTAssertEqual(recipe.movers, [.init(kind: .exhaust, amount: 1)])
    XCTAssertEqual(recipe.fuel, .petrol)
    XCTAssertFalse(recipe.floor)
    XCTAssertEqual(recipe.rests, 120)
    XCTAssertNotNil(recipe.fire)
  }

  func testReadyDustSettles() throws {
    let recipe = try EffectGraph.dust.recipe()
    XCTAssertEqual(try read(json(.dust)), .dust)
    XCTAssertEqual(recipe.movers, [.init(kind: .dust, amount: 1, uneven: 0.6)])
    XCTAssertEqual(recipe.weather.settling, 0.15)
    XCTAssertEqual(recipe.rests, 4000)
  }

  /// Air that never clears may not rest.
  func testAirRestsOnlyWhereItClears() throws {
    var graph = EffectGraph.tyreSmoke()
    try graph.set("air", "fading", .number(0))
    XCTAssertNil(try graph.recipe().rests)
    XCTAssertNil(try EffectGraph.smoke.recipe().rests)
  }

  /// The room goes along with what moves, so nothing that stands can share it.
  func testWhatMovesNeedsAnEffectOfItsOwn() throws {
    var graph = EffectGraph.tyreSmoke()
    try graph.add(.point)
    try graph.connect(WiredPort("point", "out"), WiredPort("air", "sources"))
    assertThrows("Wheels, Exhaust and Dust need an effect of their own: their air goes along with what moves.") { _ = try graph.recipe() }
  }
}
