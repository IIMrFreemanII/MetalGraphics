import MetalGraphicsEffects
import XCTest
import simd
@testable import MetalGraphicsRendering

/// Coloured varnish, flakes, films and the rest that only the path tracer on NVIDIA GPUs draws: how a material holds them, and what its program says of them.
final class SurfaceLayersTests: XCTestCase {
  private func finish(_ change: (inout SurfaceLayers) -> Void) -> SurfaceFinish {
    var finish = SurfaceFinish(color: [0.4, 0.05, 0.04], roughness: 0.4), layers = SurfaceLayers()
    finish.coat = 1
    change(&layers)
    finish.layers = layers
    return finish
  }

  func testTheStepsOfAProgramKnowSocketsByNumbers() {
    for (name, number) in ["baseColor": 0, "roughness": 1, "metallic": 2, "emission": 3, "strength": 4] { XCTAssertEqual(SceneMaterial.step(for: name), number, name) }
    for socket in SurfaceLayers.sockets { XCTAssertEqual(SceneMaterial.step(for: socket.name), socket.isInRows ? socket.number : nil, socket.name) }
    XCTAssertNil(SceneMaterial.step(for: "nothing"))
  }

  func testEverySocketHasItsNumberAndItsName() throws {
    XCTAssertEqual(SurfaceLayers.sockets.map(\.number), Array(16..<39))
    XCTAssertEqual(Set(SurfaceLayers.sockets.map(\.name)).count, 23)
    XCTAssertEqual(SurfaceLayers.sockets.filter { !$0.takesNodes }.map(\.name), ["transmissionDepth", "dispersion", "thin", "rank", "opacityCut", "scatterDepth", "scatterColor", "scatterOnwards"])
    XCTAssertEqual(SurfaceLayers.sockets.filter(\.isColor).map(\.name), ["edgeColor", "coatColor", "flakeColor", "scatterColor"])
    XCTAssertTrue(Set(MaterialGraph.Node.Kind.surfaceSockets).isDisjoint(with: MaterialGraph.Node.Kind.layerSockets))
    for socket in SurfaceLayers.sockets {
      var layers = SurfaceLayers()
      XCTAssertNil(layers[socket.name], socket.name)
      XCTAssertEqual(layers.value(of: socket.name), socket.value)
      let some = SIMD3<Float>(repeating: (socket.range.lowerBound + socket.range.upperBound) / 2)
      layers[socket.name] = some
      XCTAssertEqual(layers[socket.name], some, socket.name)
      XCTAssertTrue(layers.isValid, socket.name)
      layers[socket.name] = SIMD3(repeating: socket.range.upperBound * 1.1)
      XCTAssertFalse(layers.isValid, socket.name)
      layers[socket.name] = SIMD3(repeating: .nan)
      XCTAssertFalse(layers.isValid, socket.name)
    }
  }

  func testTheProgramEndsWithThem() throws {
    let material = try SceneMaterial(finish { $0.coatColor = [0.5, 1, 1]; $0.film = 0.5; $0.filmThickness = 420; $0.flakes = 0.2; $0.flakeSize = 0.0004 })
    let program = try XCTUnwrap(material.program())
    XCTAssertEqual(program.steps.count, 7)
    XCTAssertEqual(program.steps[0].code.y & 16, 16)
    XCTAssertEqual(program.steps[2].data, [0, 0, 0.5, 1.5])
    XCTAssertEqual(program.steps[3].data, [1, 1, 1, 0])
    XCTAssertEqual(program.steps[4].data.x, 0.2140, accuracy: 0.0001)
    XCTAssertEqual(program.steps[4].data.w, 0.5)
    XCTAssertEqual(program.steps[5].data, [420, 1.4, 0.2, 0.0004])
    XCTAssertEqual(program.steps[6].data.w, 0.3)
    // Metal has the same material without them.
    let plain = try XCTUnwrap(SurfaceKey(material))
    XCTAssertEqual(try plain.program().steps.count, 2)
    XCTAssertEqual(try plain.program().steps[0].code.y, 0)
    XCTAssertEqual(plain, try SurfaceKey(SceneMaterial(finish { _ in })))
  }

  func testWhatChangesNothingIsNotThere() throws {
    var finish = SurfaceFinish(color: [0.5, 0.5, 0.5])
    finish.layers = SurfaceLayers()
    finish.layers?.film = 0
    finish.layers?.filmThickness = 300
    finish.layers?.coatIor = 1.5
    let material = try SceneMaterial(finish)
    XCTAssertFalse(material.hasLayers)
    XCTAssertNil(try material.program())
  }

  func testAPatternFeedsThem() throws {
    var g = SurfaceWriter()
    let thick = g.plus(g.number(200), g.times(g.noise(scale: 30, detail: 3), g.number(600)))
    let graph = g.graph(["baseColor": g.color([0.2, 0.2, 0.2]), "roughness": g.noise(scale: 9, detail: 2), "film": g.number(1), "filmThickness": thick])
    let material = try graph.resolve(SceneMaterial())
    // A pattern stands at its average where nothing varies, and what is even is a number of the material.
    XCTAssertEqual(material.layers?.filmThickness ?? 0, 500, accuracy: 0.1)
    XCTAssertEqual(material.layers?.film, 1)
    XCTAssertTrue(material.hasLayers)
    let program = try XCTUnwrap(material.program()), rows = 2 + Int(program.surface & 0xffff) + Int(program.surface >> 16)
    XCTAssertEqual(program.steps.count, rows + 5)
    let stores = program.steps[..<rows].filter { $0.code.x == 18 }.map(\.code.w)
    XCTAssertEqual(Set(stores), [1, 24])
    // Metal has a pattern less.
    let metal = try XCTUnwrap(SurfaceKey(material)).program()
    XCTAssertEqual(metal.steps.filter { $0.code.x == 18 }.map(\.code.w), [1])
    XCTAssertEqual(metal.steps[0].code.y & 16, 0)
  }

  func testOnlyWhatPatternsFeedIsLayeredToo() throws {
    var g = SurfaceWriter()
    let graph = g.graph(["baseColor": g.color([0.2, 0.2, 0.2]), "flakes": g.noise(scale: 9, detail: 2)])
    let material = try graph.resolve(SceneMaterial())
    XCTAssertTrue(material.hasLayers)
    XCTAssertEqual(try XCTUnwrap(material.program()).steps[0].code.y & 16, 16)
  }

  func testTheyAreKeptInAFileOfTheirOwnVersion() throws {
    var scene = RenderScene(objects: [SceneObject(shape: .sphere, name: "Ball")], lights: [])
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try scene.save(to: file)
    let before = try String(contentsOf: file, encoding: .utf8)
    XCTAssertFalse(before.contains("layers"))
    scene.objects[0].material = try SceneMaterial(finish { $0.flakes = 0.3; $0.flakeColor = [1, 0.8, 0.4] })
    try scene.save(to: file)
    XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\"version\" : 12"))
    XCTAssertEqual(try RenderScene.load(from: file).objects[0].material, scene.objects[0].material)
  }
}

/// What is in glass, and where a surface is not there: no layers, so a material with nothing but these needs no program for them.
final class FilledAndHoledTests: XCTestCase {
  private func material(_ sockets: [String: String] = [:], _ g: SurfaceWriter = SurfaceWriter(), _ change: (inout SurfaceLayers) -> Void = { _ in }) throws -> SceneMaterial {
    var base = SceneMaterial(baseColor: [0.2, 0.3, 0.4], roughness: 0.3), g = g, layers = SurfaceLayers()
    change(&layers)
    base.layers = layers
    guard !sockets.isEmpty else { return base }
    return try g.graph(["baseColor": g.color([0.2, 0.2, 0.2])].merging(sockets) { $1 }).resolve(base)
  }

  func testWhatIsInGlassIsNoLayer() throws {
    var glass = try material { $0.transmissionDepth = 0.02; $0.rank = 1 }
    // Of a surface that nothing goes through it says nothing.
    XCTAssertFalse(glass.fillsGlass)
    glass.transmission = 1
    XCTAssertTrue(glass.fillsGlass)
    XCTAssertFalse(glass.hasLayers)
    XCTAssertFalse(glass.hasHoles)
    XCTAssertNil(try glass.program())
    glass.layers?.transmissionDepth = nil
    glass.layers?.rank = nil
    XCTAssertFalse(glass.fillsGlass)
    glass.layers?.thin = 0.4
    XCTAssertFalse(glass.fillsGlass)
    glass.layers?.thin = 1
    XCTAssertTrue(glass.fillsGlass)
  }

  func testGlassThatThrowsLightAboutIsCloudy() throws {
    var milk = try material { $0.scatterDepth = 0.0003 }
    XCTAssertFalse(milk.isCloudy, "nothing goes into it")
    milk.transmission = 1
    XCTAssertTrue(milk.isCloudy)
    XCTAssertFalse(milk.fillsGlass)
    XCTAssertFalse(milk.hasLayers)
    XCTAssertNil(try milk.program())
    milk.layers?.thin = 1
    XCTAssertFalse(milk.isCloudy, "a sheet has no inside")
    milk.layers?.thin = nil
    milk.layers?.scatterColor = .zero
    XCTAssertFalse(milk.isCloudy)
  }

  func testCloudyGlassAndCloudsHaveAFileVersionOfTheirOwn() throws {
    var glass = SceneObject(shape: .sphere, name: "Glass"), cloud = SceneObject(shape: .sphere, name: "Cloud")
    glass.material = try material { $0.transmissionDepth = 0.01 }
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    func version(_ objects: [SceneObject]) throws -> Int {
      let scene = RenderScene(objects: objects, lights: [])
      try scene.save(to: file)
      XCTAssertEqual(try RenderScene.load(from: file).objects, objects)
      struct Header: Decodable { let version: Int }
      return try JSONDecoder().decode(Header.self, from: Data(contentsOf: file)).version
    }
    XCTAssertEqual(try version([glass]), 12)
    glass.material.layers?.scatterDepth = 0.0003
    glass.material.layers?.scatterColor = [0.5, 0.7, 1]
    XCTAssertEqual(try version([glass]), 18)
    cloud.effect = .smoke
    XCTAssertEqual(try version([cloud]), 6)
    for graph in [EffectGraph.cloud, .fog, .cloud(file: "/a.vdb")] {
      cloud.effect = graph
      XCTAssertEqual(try version([cloud]), 18)
    }
  }

  func testAnEvenOpacityNeedsNoProgram() throws {
    XCTAssertFalse(try material().hasHoles)
    let gauze = try material { $0.opacity = 0.4 }
    XCTAssertTrue(gauze.hasHoles)
    XCTAssertFalse(gauze.hasLayers)
    XCTAssertNil(try gauze.program())
    var g = SurfaceWriter()
    let even = try material(["opacity": g.number(0.25), "roughness": g.noise(scale: 9, detail: 2)], g)
    XCTAssertEqual(even.layers?.opacity, 0.25)
    XCTAssertEqual(try XCTUnwrap(even.program()).steps[0].code.y & 48, 0)
  }

  func testAPatternCutsHoles() throws {
    var g = SurfaceWriter()
    let net = try material(["opacity": g.weave(scale: 200)], g)
    XCTAssertTrue(net.hasHoles)
    XCTAssertFalse(net.hasLayers)
    let program = try XCTUnwrap(net.program()), metal = try XCTUnwrap(SurfaceKey(net)).program()
    XCTAssertEqual(program.steps[0].code.y & 48, 32)
    // Everything before the part is what Metal has, and the part says how long it is.
    XCTAssertEqual(Array(program.steps[1..<metal.steps.count]), Array(metal.steps[1...]))
    XCTAssertEqual(metal.steps[0].code.y & 48, 0)
    let counts = program.steps[metal.steps.count].code.x
    XCTAssertEqual(program.steps.count, metal.steps.count + 1 + Int(counts & 0xffff) + Int(counts >> 16))
    XCTAssertEqual(program.steps.last?.code.x, 18)
    XCTAssertEqual(program.surface, metal.surface)
  }

  func testLayersComeBeforeTheHoles() throws {
    var g = SurfaceWriter()
    let both = try material(["opacity": g.weave(scale: 200)], g) { $0.flakes = 0.3 }, program = try XCTUnwrap(both.program())
    XCTAssertEqual(program.steps[0].code.y & 48, 48)
    XCTAssertEqual(program.steps[2 + 3].data.z, 0.3, "Five rows of layers, and then the part")
    XCTAssertEqual(program.steps[7].code.x >> 16, 3)
  }

  func testAControlOpensThem() throws {
    var g = SurfaceWriter()
    let open = g.driven("Open", 1)
    let door = try material(["opacity": open], g)
    let whole = try XCTUnwrap(door.program(driven: ["Open": 1])), gone = try XCTUnwrap(door.program(driven: ["Open": 0]))
    // The program keeps its length whatever the control says.
    XCTAssertEqual(whole.steps.count, gone.steps.count)
    XCTAssertEqual(whole.steps[0].code.y & 32, 32)
    XCTAssertNotEqual(whole.steps, gone.steps)
  }

  func testAPictureSaysWhereItIs() throws {
    // Red at the left, half of it there, and nothing at the right.
    let leaf = try MaterialImageTests.file(3, 1, clear: true) { c in
      for (x, alpha) in [(0, 1.0), (1, 0.5)] {
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: alpha))
        c.fill(CGRect(x: x, y: 0, width: 1, height: 1))
      }
    }
    XCTAssertTrue(SceneImage.isClear(leaf))
    let picture = try SceneImage(file: leaf, as: .opacity), pixels = try picture.pixelsOfFile()
    XCTAssertEqual(pixels.layout, .single)
    XCTAssertEqual(pixels.bytes[0], 255)
    XCTAssertEqual(Float(pixels.bytes[1]), 128, accuracy: 1)
    XCTAssertEqual(pixels.bytes[2], 0)
    // A mask is solid itself: there what is bright is there.
    let mask = try MaterialImageTests.file(2, 1, grey: true) { c in
      c.setFillColor(gray: 0, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
      c.setFillColor(gray: 1, alpha: 1)
      c.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
    }
    XCTAssertFalse(SceneImage.isClear(mask))
    XCTAssertEqual(try SceneImage(file: mask, as: .opacity).pixelsOfFile().bytes, [0, 255])

    var scene = RenderScene(objects: [SceneObject(shape: .plane, name: "Leaf")], lights: [])
    scene.objects[0].material.opacityMap = picture
    XCTAssertTrue(scene.objects[0].material.hasHoles)
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try scene.save(to: file)
    XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\"version\" : 12"))
    let back = try RenderScene.load(from: file).objects[0].material.opacityMap
    XCTAssertEqual(back, picture)
    XCTAssertEqual(back?.role, .opacity)
  }
}

/// The ready materials that have them.
final class LayeredPresetTests: XCTestCase {
  static let layered: [SurfacePreset] = [.skin, .carPaint, .candyPaint, .chameleon, .varnishedWood, .oilFilm, .anodized, .clay, .lacquer, .pebbles, .bricks]

  func testEachHasAProgramWithAndWithoutThem() throws {
    for preset in SurfacePreset.allCases {
      for wear: Float in [0, 1] {
        let material = try SceneMaterial(preset.finish(wear: wear, dust: wear))
        XCTAssertTrue(material.isValid, preset.rawValue)
        XCTAssertEqual(material.hasLayers, Self.layered.contains(preset), preset.rawValue)
        // Liquids are the same all over, and need none.
        guard !preset.isLiquid else {
          XCTAssertNil(try material.program(), preset.rawValue)
          continue
        }
        let program = try XCTUnwrap(material.program(), preset.rawValue)
        XCTAssertEqual(program.steps[0].code.y & 16 != 0, material.hasLayers, preset.rawValue)
        XCTAssertFalse(try XCTUnwrap(SurfaceKey(material)).program().steps.contains { $0.code.x == 18 && $0.code.w > 15 }, preset.rawValue)
      }
    }
  }

  func testMilkJadeAndDirtyWaterAreCloudy() throws {
    XCTAssertEqual(try SurfacePreset.allCases.filter { try SceneMaterial($0.finish()).isCloudy }, [.milk, .jade, .dirtyWater])
    func color(_ preset: SurfacePreset, _ amount: Float?, dust: Float = 0.1) throws -> SIMD3<Float> { try SceneMaterial(preset.finish(wear: dust, dust: dust, amount: amount)).baseColor }
    // Cream takes blue, and without any of it nothing is taken.
    XCTAssertEqual(try color(.milk, 0), .one)
    XCTAssertEqual(simd_distance(try color(.milk, nil), [0.995, 0.99, 0.94]), 0, accuracy: 1e-5)
    // What lies on jade does not get into it.
    XCTAssertEqual(try color(.jade, nil, dust: 1), SurfacePreset.jade.color)
    // The numbers of whole milk: how much a metre throws aside of red, green and blue, and how much it takes.
    let layers = try XCTUnwrap(SurfacePreset.milk.finish().layers), far = try XCTUnwrap(layers.scatterDepth), tint = try XCTUnwrap(layers.scatterColor)
    func light(_ v: Float) -> Float { pow((v + 0.055) / 1.055, 2.4) }
    let numbers: [(aside: Float, taken: Float)] = [(2550, 1.1), (3210, 2.4), (3770, 14)]
    for (i, (aside, taken)) in numbers.enumerated() {
      XCTAssertEqual(light(tint[i]) / far, aside, accuracy: aside * 0.02)
      XCTAssertEqual(-log(light(try color(.milk, nil)[i])) / (layers.transmissionDepth ?? 0), taken, accuracy: taken * 0.1)
    }
  }

  func testWearTakesThemOffWithTheVarnish() throws {
    // Below dirt, which is a pattern that the plain numbers know nothing of.
    let stores = try XCTUnwrap(SceneMaterial(SurfacePreset.carPaint.finish(wear: 1)).program()).steps.filter { $0.code.x == 18 }.map(\.code.w)
    XCTAssertTrue(Set(stores).isSuperset(of: [7, 26]))
  }

  func testSmudgesOnlyChangeHowRoughItIs() throws {
    func stores(_ smudges: Float) throws -> Set<UInt32> {
      Set(try XCTUnwrap(SceneMaterial(SurfacePreset.lacquer.finish(wear: 0, dust: 0, amount: smudges)).program()).steps.filter { $0.code.x == 18 }.map(\.code.w))
    }
    XCTAssertTrue(try stores(1).contains(8))
    let clean = try SceneMaterial(SurfacePreset.lacquer.finish(wear: 0, dust: 0, amount: 0)), used = try SceneMaterial(SurfacePreset.lacquer.finish(wear: 0, dust: 0, amount: 1))
    XCTAssertEqual(try XCTUnwrap(clean.coatRoughness), 0.02, accuracy: 0.001)
    XCTAssertGreaterThan(try XCTUnwrap(used.coatRoughness), 0.05)
    XCTAssertEqual(clean.baseColor, used.baseColor)
    XCTAssertEqual(clean.coat, used.coat)
  }
}
