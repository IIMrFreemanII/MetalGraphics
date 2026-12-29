import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Renders small scenes and reads them back. `SURFACES_OUT=<folder>` also keeps the pictures.
final class SurfaceStage {
  let device: any MTLDevice
  let queue: any MTLCommandQueue
  let gpu: SceneGPU
  var size = SIMD2(200, 160)
  var camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.5, pitch: 0.35)
  var options = SceneDrawOptions(grid: false)
  static let folder = ProcessInfo.processInfo.environment["SURFACES_OUT"]

  init() throws {
    device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    gpu = try SceneGPU(device: device)
    queue = try XCTUnwrap(device.makeCommandQueue())
  }

  func frame(_ scene: RenderScene) throws -> ViewportFrame {
    let frame = try gpu.render(scene: scene, camera: camera, selected: nil, options: options, pixelSize: size)
    let event = try XCTUnwrap(frame.readyEvent)
    XCTAssertTrue(event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 60_000))
    return frame
  }

  func picture(_ scene: RenderScene, _ mode: StudioMode = .realtime, samples: Int = 1, name: String? = nil) throws -> Picture {
    options.studio.mode = mode
    options.studio.samples = samples
    var last = try frame(scene)
    if mode == .pathTraced { for _ in 1..<max(1, samples) { last = try frame(scene) } }
    let row = size.x * 4
    let bytes = try XCTUnwrap(device.makeBuffer(length: row * size.y, options: .storageModeShared))
    let command = try XCTUnwrap(queue.makeCommandBuffer())
    let copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(
      from: last.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
      sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: bytes, destinationOffset: 0,
      destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    let result = Picture(
      size: size,
      bytes: Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length)))
    if let folder = Self.folder, let name { try result.save(URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")) }
    return result
  }

  /// The mean light around the middle of a picture, or in the columns and rows named, without its exposure and tone.
  func light(_ scene: RenderScene, _ mode: StudioMode = .realtime, samples: Int = 1, columns: Range<Int> = 0..<200, rows: Range<Int> = 68..<92) throws -> Float {
    let shown = try picture(scene, mode, samples: samples)
    let still = mode == .pathTraced ? try XCTUnwrap(gpu.linearBuffer).contents().assumingMemoryBound(to: SIMD4<Float>.self) : nil
    var sum: Float = 0
    for y in rows {
      for x in columns {
        if let still { sum += still[y * size.x + x].y; continue }
        let c = shown[x, y].y, linear = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        sum += linear / (1 - linear) / exp2(options.studio.exposure)
      }
    }
    return sum / Float(rows.count * columns.count)
  }
}

struct Picture: Equatable {
  let size: SIMD2<Int>
  let bytes: [UInt8]
  subscript(x: Int, y: Int) -> SIMD3<Float> {
    let i = (y * size.x + x) * 4
    return SIMD3(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2])) / 255
  }
  func mean(_ x: Range<Int>, _ y: Range<Int>) -> SIMD3<Float> {
    var sum = SIMD3<Float>.zero
    for j in y { for i in x { sum += self[i, j] } }
    return sum / Float(x.count * y.count)
  }
  /// How much brightness differs from pixel to pixel.
  func grain(_ x: Range<Int>, _ y: Range<Int>) -> Float {
    var sum: Float = 0
    for j in y { for i in x { sum += simd_reduce_add(simd_abs(self[i, j] - self[i + 1, j])) / 3 } }
    return sum / Float(x.count * y.count)
  }
  func difference(_ other: Picture) -> Float {
    zip(bytes, other.bytes).reduce(Float(0)) { $0 + abs(Float($1.0) - Float($1.1)) } / Float(bytes.count) / 255
  }
  func save(_ url: URL) throws {
    let data = Data(bytes)
    let image = CGImage(
      width: size.x, height: size.y, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.x * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
      provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, image, nil)
    CGImageDestinationFinalize(file)
  }
}

final class MaterialSurfaceTests: XCTestCase {
  private let lights = [
    SceneLight(kind: .directional, direction: [0.5, 0.9, 0.6], intensity: 2.2),
    SceneLight(kind: .directional, direction: [-0.8, 0.4, 0.3], intensity: 0.7, castsShadows: false),
  ]
  /// A car drives hundreds of metres in a minute. Rays that lose the camera's place among the digits
  /// show it there in blocks, some pixels wide.
  func testFarFromTheOriginAPictureIsAsSharp() throws {
    let stage = try SurfaceStage()
    let brushed = try SceneMaterial(SurfacePreset.brushed.finish(wear: 0.3, dust: 0))
    for (label, material) in [("plain", SceneMaterial(baseColor: [0.8, 0.8, 0.8], roughness: 0.6)), ("brushed", brushed)] {
      func scene(_ far: SIMD3<Float>) -> RenderScene {
        let box = SceneObject(shape: .cube, transform: .init(position: far, rotation: [20, 30, 0]), material: material)
        return RenderScene(objects: [box], lights: [SceneLight(kind: .directional, direction: [0.5, 0.9, 0.6], intensity: 2.2)])
      }
      for mode in [StudioMode.classic, .realtime, .pathTraced] {
        stage.camera = OrbitCamera(target: .zero, distance: 1.6, yaw: 0.9, pitch: 0.4)
        let near = try stage.picture(scene(.zero), mode, samples: 16)
        let place = SIMD3<Float>(300, 0, 256)
        stage.camera = OrbitCamera(target: place, distance: 1.6, yaw: 0.9, pitch: 0.4)
        let far = try stage.picture(scene(place), mode, samples: 16, name: "far \(label) \(mode)")
        XCTAssertLessThan(near.difference(far), 0.0001, "\(label) \(mode)")
      }
    }
  }

  private func scene(_ finish: SurfaceFinish, _ shape: SceneShape = .sphere, scale: Float = 1) throws -> RenderScene {
    RenderScene(
      objects: [SceneObject(shape: shape, transform: .init(scale: SIMD3(repeating: scale)), material: try SceneMaterial(finish))],
      lights: lights)
  }

  /// Not a check: the sheet of presets to look at, viewport above and still below.
  func testSheet() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to draw the sheet.")
    let stage = try SurfaceStage()
    stage.size = [1600, 420]
    stage.options.studio.tone = .filmic
    stage.camera = OrbitCamera(target: [0, 0.02, 0], distance: 1.9, yaw: 0, pitch: 0.28)
    for (name, wear, dust) in [("clean", Float(0), Float(0)), ("worn", 0.6, 0.6)] {
      var objects = [SceneObject(shape: .plane, transform: .init(position: [0, -0.1, 0], scale: [4, 1, 4]), material: .init(baseColor: [0.6, 0.6, 0.6], roughness: 0.7))]
      for (i, preset) in SurfacePreset.allCases.prefix(8).enumerated() {
        let x = (Float(i) - 3.5) * 0.26
        let finish = preset.finish(wear: wear, dust: dust)
        objects.append(SceneObject(shape: .sphere, transform: .init(position: [x, 0.02, 0], scale: SIMD3(repeating: 0.2)), material: try SceneMaterial(finish)))
        objects.append(SceneObject(shape: .cube, transform: .init(position: [x, -0.05, 0.26], rotation: [0, 25, 0], scale: [0.14, 0.1, 0.14]), material: try SceneMaterial(finish)))
      }
      let scene = RenderScene(objects: objects, lights: lights)
      _ = try stage.picture(scene, .realtime, name: name + "-view")
      _ = try stage.picture(scene, .pathTraced, samples: 128, name: name + "-still")
    }
  }

  // MARK: The graph

  func testPresetsResolveAndSurviveSaving() throws {
    for preset in SurfacePreset.allCases {
      let finish = preset.finish(wear: 0.4, dust: 0.3)
      let material = try SceneMaterial(finish)
      XCTAssertEqual(SurfaceKey(material) == nil, preset.isLiquid, preset.rawValue)
      let graph = try XCTUnwrap(material.graph)
      // Nothing rubs off a liquid, and no dust lies on it.
      XCTAssertEqual(Set(graph.controls.compactMap(\.label)), Set(["Color", preset.control.name] + (preset.isLiquid ? [] : ["Wear", "Dust"])), preset.rawValue)
      XCTAssertEqual(try JSONDecoder().decode(SceneMaterial.self, from: JSONEncoder().encode(material)), material)
      XCTAssertEqual(try JSONDecoder().decode(SurfaceFinish.self, from: JSONEncoder().encode(finish)), finish)
      // The strongest settings still fit the shader.
      XCTAssertNoThrow(try SceneMaterial(preset.finish(wear: 1, dust: 1, amount: 1)))
    }
  }

  func testAMaterialSavedBeforeLayersIsStillPlain() throws {
    let old = Data(#"{"baseColor":[0.2,0.3,0.4],"roughness":0.4,"metallic":0,"emission":[0,0,0],"emissionStrength":0}"#.utf8)
    let material = try JSONDecoder().decode(SceneMaterial.self, from: old)
    XCTAssertFalse(material.isLayered)
    XCTAssertNil(material.coat)
    XCTAssertNil(SurfaceKey(material))
  }

  func testBadGraphsAreRefused() throws {
    typealias Node = MaterialGraph.Node
    func resolve(_ nodes: [Node], roughness: String) throws {
      _ = try MaterialGraph(nodes: nodes + [.init("s", .principled, inputs: ["roughness": roughness]), .init("o", .output, inputs: ["surface": "s"])])
        .resolve(SceneMaterial())
    }
    XCTAssertNoThrow(try resolve([.init("n", .noise, settings: ["scale": 30])], roughness: "n"))
    XCTAssertThrowsError(try resolve([.init("n", .noise, settings: ["scale": -1])], roughness: "n"))
    XCTAssertThrowsError(try resolve([.init("n", .noise, settings: ["size": 3])], roughness: "n"))
    XCTAssertThrowsError(try resolve([.init("n", .noise), .init("r", .ramp, inputs: ["value": "n"], stops: [.init(0, .one)])], roughness: "r"))
    XCTAssertThrowsError(try resolve([.init("n", .noise), .init("r", .ramp, inputs: ["value": "n"], stops: [.init(1, .one), .init(0, .zero)])], roughness: "r"))
    XCTAssertThrowsError(try resolve([.init("a", .add, inputs: ["a": "b", "b": "b"]), .init("b", .add, inputs: ["a": "a", "b": "a"])], roughness: "a"))
    XCTAssertThrowsError(try resolve([.init("n", .noise), .init("lost", .noise)], roughness: "n"), "an unused node")
  }

  func testMorePatternsThanTheShaderHoldsAreRefused() throws {
    // A sum nested on both sides needs one register more for each level.
    var nodes = [MaterialGraph.Node](), level = [String]()
    for i in 0..<(1 << 5) {
      nodes.append(.init("n\(i)", .noise, settings: ["scale": Float(i + 1)]))
      level.append("n\(i)")
    }
    func material() throws -> SceneMaterial {
      try MaterialGraph(nodes: nodes + [.init("s", .principled, inputs: ["roughness": level[0]]), .init("o", .output, inputs: ["surface": "s"])]).resolve(SceneMaterial())
    }
    var n = 0
    while level.count > 1 {
      level = stride(from: 0, to: level.count, by: 2).map { i in
        n += 1
        nodes.append(.init("a\(n)", .maximum, inputs: ["a": level[i], "b": level[i + 1]]))
        return "a\(n)"
      }
    }
    XCTAssertNoThrow(try material(), "five levels")
    let wide = SurfacePreset.allCases.map { $0.finish(wear: 0.5, dust: 0.5) }
    for finish in wide { XCTAssertNoThrow(try SceneMaterial(finish)) }
    // Thirteen patterns that all have to wait for one another.
    nodes = (0..<13).map { .init("p\($0)", .noise, settings: ["scale": Float($0 + 1)]) }
    nodes.append(.init("first", .add, inputs: ["a": "p0", "b": "p1"]))
    var last = "first"
    for i in 2..<13 { nodes.append(.init("c\(i)", .add, inputs: ["a": last, "b": "p\(i)"])); last = "c\(i)" }
    for i in 0..<13 { nodes.append(.init("d\(i)", .add, inputs: ["a": last, "b": "p\(i)"])); last = "d\(i)" }
    level = [last]
    XCTAssertThrowsError(try material()) { XCTAssertTrue($0.localizedDescription.contains("too many patterns"), $0.localizedDescription) }
  }

  // MARK: The picture

  private func finish(_ color: SIMD3<Float>, roughness: Float, metallic: Float = 0, _ change: (inout SurfaceFinish) -> Void = { _ in }) -> SurfaceFinish {
    var f = SurfaceFinish(color: color, roughness: roughness, metallic: metallic)
    change(&f)
    return f
  }

  func testACoatAddsASharpReflectionOverSoftPaint() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 2, yaw: 0.2, pitch: 0.2)
    let soft = finish([0.05, 0.15, 0.1], roughness: 0.7)
    var coated = soft
    coated.coat = 1
    coated.coatRoughness = 0.03
    for (mode, samples) in [(StudioMode.classic, 1), (.realtime, 1), (.pathTraced, 48)] {
      let a = try stage.picture(scene(soft), mode, samples: samples), b = try stage.picture(scene(coated), mode, samples: samples)
      func brightest(_ p: Picture) -> Float {
        var best: Float = 0
        for y in 0..<p.size.y { for x in 0..<p.size.x { best = max(best, p[x, y].y) } }
        return best
      }
      XCTAssertGreaterThan(brightest(b), brightest(a) + 0.15, "\(mode)")
      XCTAssertLessThan(a.difference(b), 0.08, "\(mode): the paint beneath stays")
    }
  }

  func testTheViewportAndTheStillAgree() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 2, yaw: 0.2, pitch: 0.2)
    for preset in [SurfacePreset.clearCoat, .cast, .rubber, .leather] {
      let s = try scene(preset.finish(wear: 0.5, dust: 0.5))
      let view = try stage.picture(s, .realtime, name: "agree-\(preset)-view"), still = try stage.picture(s, .pathTraced, samples: 64, name: "agree-\(preset)-still")
      let a = view.mean(80..<120, 60..<100), b = still.mean(80..<120, 60..<100)
      XCTAssertLessThan(simd_abs(a - b).max(), 0.06, "\(preset.rawValue): \(a) \(b)")
    }
  }

  /// The mean light in the middle of a picture, without its exposure and tone.
  private func light(_ picture: Picture, exposure: Float) -> Float {
    var sum: Float = 0
    for y in 76..<84 {
      for x in 60..<140 {
        let c = picture[x, y].y, linear = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        sum += linear / (1 - linear)
      }
    }
    return sum / 640 / exp2(exposure)
  }

  /// What a floor under nothing but a sky sends to the viewer from above, aslant and at a flat angle: the light in the viewport over that in a still.
  private func skyFloor(_ stage: SurfaceStage, _ floor: SceneObject, _ world: StudioWorld) throws -> [(String, Float)] {
    var scene = RenderScene(objects: [floor], lights: [])
    scene.world = world
    return try [("from above", Float(1.4)), ("aslant", 0.5), ("flat", 0.15)].map { angle, pitch in
      stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: pitch)
      let view = try stage.picture(scene), still = try stage.picture(scene, .pathTraced, samples: 128), exposure = stage.options.studio.exposure
      return (angle, light(view, exposure: exposure) / light(still, exposure: exposure))
    }
  }

  /// The rougher a floor, the less of the sky it mirrors, above all at a flat angle, where a matt black one was up to 12 times as bright as in a still.
  func testARoughFloorMirrorsAsMuchSkyAsInAStill() throws {
    let stage = try SurfaceStage()
    stage.options.studio.exposure = 2
    let looks = [("black", SIMD3<Float>(repeating: 0.001), Float(0)), ("grey", SIMD3<Float>(repeating: 0.5), 0), ("metal", SIMD3<Float>(repeating: 0.9), 1)]
    for (sky, world) in [("even", try HairTracingTests.evenWorld(0.5)), ("brighter above", StudioWorld(strength: 0.5))] {
      for (what, color, metallic) in looks {
        for roughness in [Float(0.2), 0.5, 0.93] {
          var floor = SceneObject(shape: .plane, transform: .init(scale: [60, 1, 60]), color: color)
          floor.material.roughness = roughness
          floor.material.metallic = metallic
          for (angle, ratio) in try skyFloor(stage, floor, world) {
            XCTAssertEqual(ratio, 1, accuracy: 0.1, "\(what), roughness \(roughness), \(angle), sky \(sky)")
          }
        }
      }
    }
  }

  /// Glass lets through what it does not mirror, however rough the rest of its material is.
  func testClearGlassLosesNoLight() throws {
    let stage = try SurfaceStage()
    for roughness in [Float(0.05), 0.5] {
      var pane = SceneObject(shape: .cube, transform: .init(scale: [60, 0.02, 60]), color: .one)
      pane.material.roughness = roughness
      pane.material.transmission = 1
      pane.material.coat = 0.0001
      for (angle, ratio) in try skyFloor(stage, pane, HairTracingTests.evenWorld(0.5)) {
        XCTAssertEqual(ratio, 1, accuracy: 0.02, "roughness \(roughness), \(angle)")
      }
    }
  }

  func testAPatternMovesWithItsPart() throws {
    let stage = try SurfaceStage()
    var graph = SurfaceWriter()
    let look = ["baseColor": graph.noise(scale: 6, detail: 2), "roughness": graph.number(1), "metallic": graph.number(0)]
    var f = finish(.one, roughness: 1)
    f.graph = graph.graph(look)
    var s = try scene(f, .cube)
    s.lights = []
    s.world = StudioWorld(strength: 1)
    let before = try stage.picture(s)
    XCTAssertGreaterThan(before.grain(80..<120, 60..<100), 0.002, "the pattern shows")
    // The part and the camera turn together, so nothing changes in the picture.
    s.objects[0].transform.rotation = [0, 40, 0]
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.5 + 40 * .pi / 180, pitch: 0.35)
    XCTAssertLessThan(before.difference(try stage.picture(s)), 0.01)
    // The part alone turns under the camera.
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.5, pitch: 0.35)
    XCTAssertGreaterThan(before.difference(try stage.picture(s)), 0.01)
  }

  func testAPatternFinerThanAPixelFades() throws {
    let stage = try SurfaceStage()
    var graph = SurfaceWriter()
    let look = ["baseColor": graph.noise(scale: 400, detail: 1), "roughness": graph.number(1), "metallic": graph.number(0)]
    var f = finish(.one, roughness: 1)
    f.graph = graph.graph(look)
    var s = try scene(f, .cube)
    s.lights = []
    s.world = StudioWorld(strength: 1)
    XCTAssertLessThan(try stage.picture(s).grain(80..<120, 60..<100), 0.004)
  }

  func testDirtGathersInACorner() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: [0, 0, 0], distance: 3, yaw: 0, pitch: 0.9)
    var graph = SurfaceWriter()
    let closed = graph.corners(within: 0.3)
    var f = finish(.zero, roughness: 1)
    f.graph = graph.graph(["emission": closed, "strength": graph.number(1), "baseColor": graph.color(.zero)])
    let material = try SceneMaterial(f)
    var s = RenderScene(objects: [
      SceneObject(shape: .cube, transform: .init(position: [0, -0.05, 0], scale: [3, 0.1, 3]), material: material),
      SceneObject(shape: .cube, transform: .init(position: [0, 0.5, -0.6], scale: [3, 1, 0.1]), material: material),
    ], lights: [])
    for (mode, samples) in [(StudioMode.realtime, 1), (.pathTraced, 48)] {
      let picture = try stage.picture(s, mode, samples: samples, name: "corner-\(mode)")
      let column = (0..<picture.size.y).map { picture.mean(95..<105, $0..<($0 + 1)).x }
      let peak = try XCTUnwrap(column.indices.max { column[$0] < column[$1] })
      XCTAssertGreaterThan(column[peak], 0.3, "\(mode): where floor and wall meet")
      XCTAssertTrue((20..<120).contains(peak), "\(mode): \(peak)")
      XCTAssertLessThan(column[picture.size.y - 30], column[peak] * 0.6, "\(mode): the open floor")
    }
    // The viewport remembers its dirt until something moves.
    let before = try stage.picture(s)
    s.objects[1].transform.position.z = -1.6
    XCTAssertGreaterThan(before.difference(try stage.picture(s)), 0.01)
    s.objects[1].transform.position.z = -0.6
    XCTAssertLessThan(before.difference(try stage.picture(s)), 0.003)
  }

  func testFrostBlursWhatIsBehind() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0)
    func behind(_ frost: Float) throws -> Picture {
      let glass = finish([1, 1, 1], roughness: 0.02) { $0.transmission = 1; $0.transmissionRoughness = frost; $0.ior = 1.5 }
      var objects = [SceneObject(shape: .cube, transform: .init(scale: [1.6, 1.2, 0.05]), material: try SceneMaterial(glass))]
      for i in -4...4 {
        objects.append(SceneObject(shape: .cube, transform: .init(position: [Float(i) * 0.22, 0, -0.7], scale: [0.11, 2, 0.05]), material: .init(baseColor: .one, roughness: 1)))
      }
      return try stage.picture(RenderScene(objects: objects, lights: lights), .pathTraced, samples: 128, name: "frost-\(frost)")
    }
    func contrast(_ p: Picture) -> Float {
      let row = (70..<130).map { p.mean($0..<($0 + 1), 60..<100).y }
      return row.max()! - row.min()!
    }
    XCTAssertGreaterThan(contrast(try behind(0)), 2 * contrast(try behind(0.6)))
  }

  func testTheFilmicCurveKeepsColourInHighlights() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 2, yaw: 0, pitch: 0)
    let glow = finish([0.9, 0.12, 0.05], roughness: 1) { $0.emission = [0.9, 0.12, 0.05]; $0.strength = 5 }
    let s = try scene(glow)
    func saturation(_ tone: ToneCurve) throws -> Float {
      stage.options.studio.tone = tone
      let c = try stage.picture(s, .realtime).mean(95..<105, 75..<85)
      return (c.max() - c.min()) / c.max()
    }
    XCTAssertEqual(StudioSettings().tone, .classic, "a saved scene keeps its look")
    XCTAssertGreaterThan(try saturation(.filmic), 0.2)
    let dim = finish([0.3, 0.3, 0.3], roughness: 1)
    stage.options.studio.tone = .classic
    let a = try stage.picture(scene(dim))
    stage.options.studio.tone = .filmic
    XCTAssertNotEqual(a, try stage.picture(scene(dim)))
  }

  func testTheDenoiserKeepsEdgesSmooth() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0, pitch: 0)
    // A leaning bright bar on black: its edge has every step between the two only when it is smooth.
    let bar = SceneObject(
      shape: .cube, transform: .init(rotation: [0, 0, 12], scale: [0.4, 1.4, 0.4]),
      material: .init(baseColor: .zero, roughness: 1, emission: .one, emissionStrength: 1))
    var s = RenderScene(objects: [bar], lights: [])
    s.world = StudioWorld(strength: 0)
    func steps(_ denoise: Bool) throws -> Int {
      stage.options.studio.denoise = denoise
      let p = try stage.picture(s, .pathTraced, samples: 32, name: "edge-\(denoise)")
      let low = p[5, 80].x, high = p[100, 80].x
      var n = 0
      for y in 50..<110 { for x in 60..<140 { let v = (p[x, y].x - low) / (high - low); if v > 0.15 && v < 0.85 { n += 1 } } }
      return n
    }
    let plain = try steps(false)
    XCTAssertGreaterThan(plain, 50)
    XCTAssertGreaterThan(try steps(true), plain / 2)
    XCTAssertNil(stage.gpu.fallbackReason)
  }

  /// What a scene without layers costs and shows does not depend on this code: it has shaders of its own.
  func testAnUnchangedPatternedFrameIsSteady() throws {
    let stage = try SurfaceStage()
    let s = try scene(SurfacePreset.cast.finish(wear: 0.5, dust: 0.5))
    let first = try stage.picture(s)
    XCTAssertEqual(first, try stage.picture(s))
    XCTAssertEqual(first, try stage.picture(s))
  }

  /// The points that come into view while the camera moves are worked out apart from the ones that find
  /// them. Each must end up where it is looked for, in the surface and in its mirror image.
  func testAMovingCameraLeavesNoSpecks() throws {
    var g = SurfaceWriter()
    var finish = SurfaceFinish(color: [0.9, 0.6, 0.2], roughness: 0.6)
    finish.graph = g.graph([
      "baseColor": g.mixed(g.color([0.9, 0.6, 0.2]), g.color([0.8, 0.5, 0.2]), g.noise(scale: 4, detail: 2)),
      "roughness": g.number(0.6), "metallic": g.number(0),
    ])
    var ball = SceneObject(shape: .sphere, name: "Ball")
    ball.material = try SceneMaterial(finish)
    var mirror = SceneObject(shape: .cube, name: "Mirror")
    mirror.transform.position = [0, -0.7, 0]
    mirror.transform.scale = [4, 0.2, 4]
    mirror.material = SceneMaterial(baseColor: [0.9, 0.9, 0.9], roughness: 0.05, metallic: 1)
    let scene = RenderScene(objects: [ball, mirror], lights: [SceneLight(kind: .directional, direction: [0.4, 0.8, 0.5], intensity: 2)])
    let moved = try SurfaceStage(), fresh = try SurfaceStage()
    for k in 0..<40 {
      moved.camera = OrbitCamera(target: [0, -0.2, 0], distance: 2.4, yaw: 0.5 + Float(k) * 0.004, pitch: 0.3)
      if k < 39 { _ = try moved.frame(scene) }
    }
    fresh.camera = moved.camera
    for _ in 0..<5 { _ = try moved.frame(scene); _ = try fresh.frame(scene) }
    let a = try moved.picture(scene, name: "moved"), b = try fresh.picture(scene, name: "fresh")
    var specks = 0
    for y in 0..<a.size.y { for x in 0..<a.size.x where simd_reduce_max(abs(a[x, y] - b[x, y])) > 0.12 { specks += 1 } }
    XCTAssertLessThan(specks, 12, "of \(a.size.x * a.size.y) pixels")
  }

  func testACoatReflectsLikeAMirrorAtItsRim() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 2, yaw: 0, pitch: 0)
    var coat = finish(.zero, roughness: 1)
    coat.coat = 1
    coat.coatRoughness = 0.03
    var a = try scene(coat), b = try scene(finish(.one, roughness: 0.035, metallic: 1))
    a.lights = []
    b.lights = []
    let p = try stage.picture(a, .pathTraced, samples: 128), mirror = try stage.picture(b, .pathTraced, samples: 128), view = try stage.picture(a, .realtime)
    // The ball's left edge is at 50, its middle at 100.
    for (name, picture) in [("still", p), ("viewport", view)] {
      let rim = picture.mean(50..<51, 78..<82).y, middle = picture.mean(95..<105, 78..<82).y
      XCTAssertGreaterThan(rim, mirror.mean(50..<51, 78..<82).y * 0.75, name)
      XCTAssertLessThan(middle, mirror.mean(95..<105, 78..<82).y * 0.45, name)
    }
  }

  // MARK: Recipes

  func testPartsShareANamedMaterial() throws {
    func definition(_ use: String) throws -> AssemblyDefinition {
      try AssemblyDefinition(source: "", recipe: Assembly("Two") {
        Joint("root")
        PartMaterial("paint", .clearCoat, color: [0.1, 0.3, 0.2], wear: 0.3)
        Part("paint", .box, on: "root", material: use)
        Part("b", .box, on: "root", at: [1, 0, 0], material: use)
      })
    }
    var root = SceneObject(shape: .cube)
    let made = try definition("paint")
    root.assembly = try AssemblyInstance(made)
    let pose = try AssemblyPose(root.assembly!, root: root)
    let materials = pose.objects.filter { $0.name.contains(" / ") }.map(\.material)
    XCTAssertEqual(materials.count, 2)
    XCTAssertEqual(materials.first, try SceneMaterial(SurfacePreset.clearCoat.finish(color: [0.1, 0.3, 0.2], wear: 0.3)))
    XCTAssertEqual(materials.first, materials.last)
    XCTAssertEqual(try JSONDecoder().decode(Assembly.self, from: JSONEncoder().encode(made.recipe)), made.recipe)
    XCTAssertThrowsError(try definition("pant")) { XCTAssertTrue($0.localizedDescription.contains("pant"), $0.localizedDescription) }
  }

  func testAPlacementChangesANamedMaterialWithoutRebuildingItsPose() throws {
    let made = try AssemblyDefinition(source: "", recipe: Assembly("Two") {
      Joint("root")
      PartMaterial("paint", .clearCoat)
      PartMaterial("steel", .brushed)
      Part("a", .box, on: "root", material: "paint")
      Part("b", .box, on: "root", at: [1, 0, 0], material: "steel")
      Part("c", .box, on: "root", at: [2, 0, 0], color: [1, 0, 0])
    })
    XCTAssertEqual(made.materialIDs, ["paint", "steel"])
    XCTAssertEqual(made.partMaterials, ["a": "paint", "b": "steel"])
    let plain = try AssemblyInstance(made)
    var root = SceneObject(shape: .cube)
    root.assembly = plain
    let pose = try AssemblyPose(plain, root: root)
    pose.evaluate(root.transform, tick: 0)
    let chrome = try SceneMaterial(SurfacePreset.chrome.finish())
    let changed = try plain.wearing(["paint": chrome])
    XCTAssertTrue(try pose.updateBinding(changed))
    XCTAssertEqual(pose.objects.map(\.material), [chrome, made.materials["steel"], pose.objects[2].material])
    XCTAssertEqual(pose.objects.map(\.material), try AssemblyPose(changed, root: root).objects.map(\.material))
    XCTAssertEqual(try JSONDecoder().decode(AssemblyInstance.self, from: JSONEncoder().encode(changed)), changed)
    XCTAssertTrue(try pose.updateBinding(changed.wearing([:])))
    XCTAssertEqual(pose.objects[0].material, made.materials["paint"])
    XCTAssertThrowsError(try plain.wearing(["pant": chrome]))
  }
}
