import MetalGraphicsGeometry
import MetalGraphicsNodes
@testable import MetalGraphicsRendering
import simd
import XCTest

/// The node `varied` and pictures in patches: each copy, object and part has a number of its own, and Metal's pictures are what they were.
final class VariedCopiesTests: XCTestCase {
  private func varied(_ seed: Int = 0) throws -> SceneMaterial {
    var g = SurfaceWriter()
    return try g.graph(["baseColor": g.ramp(g.varied(seed: seed), [.init(0, [0.2, 0.4, 0.6]), .init(1, [0.4, 0.8, 1])])]).resolve(SceneMaterial())
  }

  private func stone(_ material: SceneMaterial? = nil) throws -> SceneObject {
    var object = SceneObject(shape: .cube, name: "Stone", transform: .init(scale: [0.1, 0.1, 0.1]))
    object.material = try material ?? varied()
    return object
  }

  private func ground(_ stone: SceneObject, number: Int = 200, distance: Double = 0, steps: Int = 1) throws -> SceneObject {
    var ground = SceneObject(shape: .plane, name: "Ground", transform: .init(scale: [10, 1, 10])), graph = GeometryGraph.list()
    for _ in 0..<steps {
      let step = try graph.insert(.scatter)
      try graph.set(step, "with", .text(stone.id.uuidString))
      try graph.set(step, "number", .number(Double(number)))
      try graph.set(step, "distance", .number(distance))
    }
    try ground.setOperations(graph)
    try ground.workOut(GeometryCook(), among: [ground, stone])
    return ground
  }

  private func places(_ object: SceneObject) throws -> CopyPlaces {
    guard case .placed(let places) = try XCTUnwrap(object.mesh?.copies) else { throw StudioError.invalid("Not placed.") }
    return places
  }

  /// The number of each copy by where it stands.
  private func numbers(_ object: SceneObject) throws -> [SIMD3<Float>: UInt32] {
    Dictionary(uniqueKeysWithValues: zip(try places(object).positions, object.variedNumbers))
  }

  /// Those of the objects that the copies of the scene make for a picture.
  private func drawn(_ scene: RenderScene) throws -> [[SIMD3<Float>: UInt32]] {
    let (all, owners) = scene.withCopies()
    return try all.objects.filter { owners[$0.id] != nil }.map(numbers)
  }

  private func assertSameWhereBoth(_ a: [SIMD3<Float>: UInt32], _ b: [SIMD3<Float>: UInt32], atLeast: Int, file: StaticString = #filePath, line: UInt = #line) {
    let both = a.keys.filter { b[$0] != nil }
    XCTAssertGreaterThanOrEqual(both.count, atLeast, file: file, line: line)
    XCTAssertEqual(both.filter { a[$0] != b[$0] }.count, 0, "numbers that changed", file: file, line: line)
  }

  private func temporary() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("varied-\(UUID().uuidString).rscene")
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  private func saved(_ scene: RenderScene) throws -> RenderScene {
    let url = temporary()
    try scene.save(to: url)
    return try RenderScene.load(from: url)
  }

  func testTenThousandNumbersAreSpreadEvenly() throws {
    var grid = try stone()
    grid.mesh = try SceneMesh(positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2], copies: .grid(columns: 100, rows: 100, spacing: 2))
    let pebble = try stone()
    let scattered = try drawn(RenderScene(objects: [pebble, ground(pebble, number: 10_000)]))
    XCTAssertEqual(scattered.count, 1)
    for numbers in [grid.variedNumbers, Array(scattered[0].values)] {
      XCTAssertEqual(numbers.count, 10_000)
      XCTAssertEqual(Set(numbers).count, 10_000)
      let values = numbers.map { Float($0 >> 8) / 16_777_216 }, mean = values.reduce(0, +) / 10_000
      XCTAssertEqual(mean, 0.5, accuracy: 0.012, "four standard deviations of the mean of even numbers")
      var tenths = [Int](repeating: 0, count: 10)
      for v in values { tenths[Int(v * 10)] += 1 }
      for count in tenths { XCTAssertEqual(Double(count), 1000, accuracy: 120) }
    }
    // In the order of the copies, which the dictionary above loses.
    let values = grid.variedNumbers.map { Double($0 >> 8) / 16_777_216 }, mean = values.reduce(0, +) / 10_000
    let spread = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
    let next = zip(values, values.dropFirst()).reduce(0) { $0 + ($1.0 - mean) * ($1.1 - mean) }
    XCTAssertEqual(next / spread, 0, accuracy: 0.04, "one says nothing of the next")
  }

  func testACopyKeepsItsNumber() throws {
    let stone = try stone(), first = try ground(stone)
    let scene = RenderScene(objects: [stone, first])
    let numbers = try XCTUnwrap(drawn(scene).first)
    XCTAssertEqual(numbers.count, 200)
    // Another ground has other numbers, so more stones and a larger distance are asked of this one.
    func again(number: Int = 200, distance: Double = 0) throws -> [SIMD3<Float>: UInt32] {
      var object = first
      var graph = try XCTUnwrap(object.operations).graph
      let step = try XCTUnwrap(graph.nodes.first { $0.kind == .scatter }).id
      try graph.set(step, "number", .number(Double(number)))
      try graph.set(step, "distance", .number(distance))
      try object.setOperations(graph)
      try object.workOut(GeometryCook(), among: [object, stone])
      return try XCTUnwrap(drawn(RenderScene(objects: [stone, object])).first)
    }
    let more = try again(number: 300)
    XCTAssertEqual(more.count, 300)
    assertSameWhereBoth(numbers, more, atLeast: 200)
    assertSameWhereBoth(numbers, try again(distance: 0.4), atLeast: 50)
    let back = try saved(scene)
    assertSameWhereBoth(numbers, try XCTUnwrap(drawn(back).first), atLeast: 200)
    var worked = back.objects[1]
    try worked.workOut(GeometryCook(), among: back.objects)
    assertSameWhereBoth(numbers, try XCTUnwrap(drawn(RenderScene(objects: [back.objects[0], worked])).first), atLeast: 200)
    var laid = scene
    let made = laid.layOutCopies(of: first.id)
    XCTAssertEqual(made.count, 1)
    assertSameWhereBoth(numbers, try self.numbers(try XCTUnwrap(laid.objects.first { $0.id == made[0] })), atLeast: 200)
  }

  func testOtherStepsAndGroundsHaveOtherNumbers() throws {
    let stone = try stone()
    let two = try drawn(RenderScene(objects: [stone, ground(stone, steps: 2)]))
    XCTAssertEqual(two.map(\.count), [200, 200])
    XCTAssertEqual(Set(two[0].keys), Set(two[1].keys), "both stand at the same places")
    XCTAssertTrue(Set(two[0].values).isDisjoint(with: two[1].values))
    let grounds = try drawn(RenderScene(objects: [stone, ground(stone), ground(stone)]))
    XCTAssertEqual(grounds.map(\.count), [200, 200])
    XCTAssertTrue(Set(grounds[0].values).isDisjoint(with: grounds[1].values))
  }

  func testBakedCopiesKeepTheirNumbers() throws {
    let stone = try stone(), ground = try ground(stone)
    var scene = RenderScene(objects: [stone, ground])
    let numbers = try XCTUnwrap(drawn(scene).first)
    var copied = scene.withCopies().scene.objects.last!
    copied.kin = [UUID(), UUID(), UUID()]
    assertSameWhereBoth(numbers, try self.numbers(copied), atLeast: 200)
    let made = scene.bakeOperations(of: ground.id)
    let baked = try XCTUnwrap(scene.objects.first { $0.id == made.first })
    XCTAssertNil(baked.family)
    XCTAssertEqual(baked.kin, [])
    assertSameWhereBoth(numbers, try self.numbers(baked), atLeast: 200)
    let back = try saved(scene)
    assertSameWhereBoth(numbers, try self.numbers(try XCTUnwrap(back.objects.first { $0.id == made[0] })), atLeast: 200)
  }

  func testEachPartHasItsNumberInEveryPose() throws {
    let definition = try AssemblyDefinition(source: "", recipe: Assembly("Arm") {
      Joint("shoulder")
      Joint("elbow", parent: "shoulder", at: [0, -0.3, 0])
      Part("shell", .box, on: "shoulder")
      Part("palm", .box, on: "elbow", size: [0.1, 0.2, 0.3])
      Part("strap", .sphere, on: "elbow")
    })
    var root = SceneObject(shape: .cube)
    let pose = try AssemblyPose(AssemblyInstance(definition), root: root)
    pose.evaluate(.init(), tick: 0)
    let numbers = pose.objects.map(\.variedNumbers)
    XCTAssertEqual(numbers.map(\.count), [1, 1, 1])
    XCTAssertEqual(Set(numbers.flatMap { $0 }).count, 3)
    pose.evaluate(.init(), tick: 120)
    XCTAssertEqual(pose.objects.map(\.variedNumbers), numbers)
    root.transform = .init(position: [3, 0, 0], rotation: [0, 40, 0])
    let moved = try AssemblyPose(AssemblyInstance(definition), root: root)
    moved.evaluate(.init(), tick: 0)
    XCTAssertEqual(moved.objects.map(\.variedNumbers), numbers)
  }

  func testWhatAFileSays() throws {
    func text(_ scene: RenderScene) throws -> String {
      let url = temporary()
      try scene.save(to: url)
      XCTAssertNoThrow(try RenderScene.load(from: url))
      return try String(contentsOf: url, encoding: .utf8)
    }
    let pebble = try stone(), varied = try text(RenderScene(objects: [pebble, ground(pebble)]))
    XCTAssertTrue(varied.contains("\"version\" : 15"))
    XCTAssertTrue(varied.contains("\"names\""))

    var g = SurfaceWriter()
    let picture = try SceneImage(width: 2, height: 2, pixels: Data(count: 32))
    let patched = try stone(g.graph(["baseColor": g.image(picture, patches: true)]).resolve(SceneMaterial()))
    let patches = try text(RenderScene(objects: [patched, ground(patched)]))
    XCTAssertTrue(patches.contains("\"version\" : 15"))
    XCTAssertFalse(patches.contains("\"names\""))

    let plain = try stone(SceneMaterial()), scattered = try ground(plain)
    XCTAssertFalse(try places(try XCTUnwrap(RenderScene(objects: [plain, scattered]).withCopies().scene.objects.last)).names.isEmpty)
    var unnamed = scattered
    unnamed.copies = unnamed.copies.map { ObjectCopies(of: $0.of, places: CopyPlaces(positions: $0.places.positions, turns: $0.places.turns)) }
    // Without lights of its own a scene makes one with a new id each time.
    let named = try text(RenderScene(objects: [plain, scattered], lights: [], shadowsEnabled: true))
    XCTAssertEqual(named, try text(RenderScene(objects: [plain, unnamed], lights: [], shadowsEnabled: true)))
    XCTAssertTrue(named.contains("\"version\" : 7"))
  }

  /// A file from before the stone was varied says nothing of names, and nothing has changed by that. When the stone becomes varied its copies need them.
  func testCopiesGetTheirNamesWhenAMaterialAsks() throws {
    let plain = try stone(SceneMaterial()), scene = try RenderScene(objects: [plain, ground(plain)], lights: [])
    var back = try saved(scene)
    XCTAssertEqual(back.objects, scene.objects)
    XCTAssertEqual(back.objects[1].copies.map(\.places.names), [[]])
    let links = back.objects[1].links(among: back.objects)
    XCTAssertEqual(links, scene.objects[1].links(among: scene.objects))
    back.objects[0].material = try varied()
    XCTAssertNotEqual(back.objects[1].links(among: back.objects), links)
    try back.objects[1].workOut(GeometryCook(), among: back.objects)
    XCTAssertEqual(back.objects[1].copies.map(\.places.names), scene.objects[1].copies.map(\.places.names))
    // Another colour of it changes nothing for them.
    let named = back.objects[1].links(among: back.objects)
    back.objects[0].material.baseColor = [1, 0, 0]
    XCTAssertEqual(back.objects[1].links(among: back.objects), named)
  }

  /// A number that Metal draws as a constant takes room in the program for NVIDIA GPUs: there is none for fourteen at once.
  func testAGraphThatHoldsTooManyNumbersIsRefused() throws {
    func graph(_ count: Int) -> MaterialGraph {
      var g = SurfaceWriter()
      let numbers = (0..<count).map { g.varied(seed: $0) }
      // Each is needed twice, the second time when all of them have been worked out.
      var all = numbers[0]
      for number in numbers.dropFirst() { all = g.plus(all, number) }
      for number in numbers { all = g.times(all, number) }
      return g.graph(["roughness": all])
    }
    XCTAssertNoThrow(try graph(8).resolve(SceneMaterial()))
    XCTAssertThrowsError(try graph(14).resolve(SceneMaterial()))
  }

  func testThePrograms() throws {
    var g = SurfaceWriter()
    let three = g.graph(["roughness": g.varied(seed: 3)])
    let program = try XCTUnwrap(three.resolve(SceneMaterial()).program())
    let steps = program.steps.filter { $0.code.x == 24 }
    XCTAssertEqual(steps.count, 1)
    XCTAssertEqual(steps.first?.code.z, 0)
    XCTAssertEqual(steps.first?.code.w, 0)
    XCTAssertEqual(steps.first?.data, [3, 0, 0, 0])
    let store = try XCTUnwrap(program.steps.first { $0.code.x == 18 })
    XCTAssertEqual(store.code.z, steps.first?.code.y, "what is stored is the register of the step")

    let picture = try SceneImage(width: 2, height: 2, pixels: Data(count: 32))
    for (lay, once, patched) in [(PatternLay.sides, false, true), (.flat, false, true), (.mapped, false, true), (.around, false, false), (.disc, false, false), (.sides, true, false)] {
      var g = SurfaceWriter()
      let material = try g.graph(["baseColor": g.image(picture, lay: lay, once: once, patches: true), "roughness": g.varied()]).resolve(SceneMaterial())
      XCTAssertEqual(material.isPatched, patched, "\(lay) \(once)")
      let elsewhere = try XCTUnwrap(material.program(pictures: [picture.id: 1]))
      XCTAssertEqual(try XCTUnwrap(elsewhere.steps.first { $0.code.x == 22 }).code.w & 512 != 0, patched, "\(lay) \(once)")
      let metal = try XCTUnwrap(SurfaceKey(material)).program([picture.id: 1])
      XCTAssertEqual(try XCTUnwrap(metal.steps.first { $0.code.x == 22 }).code.w & 512, 0)
      XCTAssertFalse(metal.steps.contains { $0.code.x == 24 })
    }
    // Half way between the two colours of the ramp.
    XCTAssertEqual(simd_distance(try varied().baseColor, [0.3, 0.6, 0.8]), 0, accuracy: 1e-6)
    for seed in [-1, 10_000] { XCTAssertThrowsError(try varied(seed), "\(seed)") }
  }

  func testMetalDrawsAHalfAndNoPatches() throws {
    let stage = try SurfaceStage()
    func picture(_ material: SceneMaterial) throws -> Picture {
      let cube = SceneObject(shape: .cube, transform: .init(rotation: [20, 30, 0]), material: material)
      return try stage.picture(RenderScene(objects: [cube], lights: [SceneLight(kind: .directional, direction: [0.5, 0.9, 0.6], intensity: 2.2)]))
    }
    func look(_ relief: Bool, _ number: (inout SurfaceWriter) -> String) throws -> SceneMaterial {
      var g = SurfaceWriter()
      let n = number(&g)
      var material = try g.graph([
        "baseColor": g.ramp(n, [.init(0, [0.9, 0.2, 0.1]), .init(1, [0.1, 0.3, 0.9])]), "height": g.times(n, g.number(0.002)),
      ]).resolve(SceneMaterial())
      if relief { material.relief = MaterialRelief(depth: 0.001) }
      return material
    }
    for relief in [false, true] {
      let half = try picture(look(relief) { $0.number(0.5) })
      XCTAssertEqual(try picture(look(relief) { $0.varied() }), half, "relief \(relief)")
      XCTAssertNotEqual(try picture(look(relief) { $0.number(0.9) }), half, "the number shows")
    }
    var pixels = Data()
    for i in 0..<16 {
      for half in [Float16(i % 4) / 4, Float16(i / 4) / 4, 0.5, 1] { withUnsafeBytes(of: half) { pixels.append(contentsOf: $0) } }
    }
    let image = try SceneImage(width: 4, height: 4, pixels: pixels)
    func pictured(_ patches: Bool) throws -> SceneMaterial {
      var g = SurfaceWriter()
      return try g.graph(["baseColor": g.image(image, size: 0.3, patches: patches)]).resolve(SceneMaterial())
    }
    XCTAssertTrue(try pictured(true).isPatched)
    XCTAssertEqual(try picture(pictured(true)), try picture(pictured(false)))
  }

  func testTheFourReadyMaterialsVary() throws {
    let new: [SurfacePreset] = [.pebbles, .autumnLeaves, .bricks, .planks]
    XCTAssertEqual(Array(SurfacePreset.allCases.suffix(4)), new)
    for preset in new {
      let material = try SceneMaterial(preset.finish())
      XCTAssertTrue(material.isVaried, preset.title)
      XCTAssertTrue(try XCTUnwrap(material.program()).steps.contains { $0.code.x == 24 }, preset.title)
      let metal = try XCTUnwrap(SurfaceKey(material), preset.title).program()
      XCTAssertFalse(metal.steps.contains { $0.code.x == 24 }, preset.title)
    }
  }

  /// The number is from the code before the node was there: an FNV-1a hash over the graphs of the presets as JSON with sorted keys.
  func testTheOtherPresetsAreWhatTheyWere() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let old = SurfacePreset.allCases.dropLast(4)
    XCTAssertEqual(old.count, 26)
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for preset in old {
      for byte in try encoder.encode(preset.finish().graph) { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
    }
    XCTAssertEqual(hash, 7298469212642595511)
  }
}
