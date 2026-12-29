import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Pictures in materials: read from files, laid onto surfaces, saved with the scene. All of them are
/// drawn here; no scan is kept in the repository.
final class MaterialImageTests: XCTestCase {
  static let lights = ReliefTests.lights

  /// An image file drawn by `draw`, whose y runs up. A `clear` one is see-through where nothing is drawn.
  static func file(_ width: Int, _ height: Int, _ type: UTType = .png, bits: Int = 8, grey: Bool = false, clear: Bool = false, _ draw: (CGContext) -> Void) throws -> Data {
    let space = grey ? CGColorSpace(name: CGColorSpace.linearGray)! : CGColorSpace(name: CGColorSpace.sRGB)!
    let context = try XCTUnwrap(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0, space: space,
      bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0) : (clear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue))
    draw(context)
    let data = NSMutableData()
    let target = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(target))
    return data as Data
  }
  static func fill(_ c: CGContext, _ color: SIMD3<Float>, _ rect: CGRect) {
    c.setFillColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
    c.fill(rect)
  }
  static let red = SIMD3<Float>(0.8, 0.1, 0.1), green = SIMD3<Float>(0.1, 0.6, 0.15), blue = SIMD3<Float>(0.1, 0.2, 0.8), sand = SIMD3<Float>(0.85, 0.75, 0.5)

  /// Red and green below, blue and sand above, so that every turn and mirror looks different.
  static func quarters(_ width: Int = 64, _ height: Int = 64) throws -> SceneImage {
    let w = CGFloat(width) / 2, h = CGFloat(height) / 2
    return try SceneImage(file: file(width, height) { c in
      fill(c, red, .init(x: 0, y: 0, width: w, height: h))
      fill(c, green, .init(x: w, y: 0, width: w, height: h))
      fill(c, blue, .init(x: 0, y: h, width: w, height: h))
      fill(c, sand, .init(x: w, y: h, width: w, height: h))
    }, as: .color)
  }
  /// Rounded bumps in rows, with a letter in the middle.
  static func bumps(_ side: Int = 512, letter: String = "R") throws -> SceneImage {
    try SceneImage(file: file(side, side, bits: 16, grey: true) { c in
      let step = CGFloat(side) / 8, colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray
      let ramp = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.linearGray)!, colors: colors, locations: [0.2, 1])!
      for y in 0..<8 { for x in 0..<8 {
        let p = CGPoint(x: (CGFloat(x) + 0.5) * step, y: (CGFloat(y) + 0.5) * step)
        c.drawRadialGradient(ramp, startCenter: p, startRadius: 0, endCenter: p, endRadius: step * 0.48, options: [])
      } }
      write(letter, c, side: CGFloat(side), height: 0.75)
    }, as: .height)
  }
  static func write(_ text: String, _ c: CGContext, side: CGFloat, height: CGFloat) {
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, side * height, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
      .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
    ]))
    let box = CTLineGetImageBounds(line, c)
    c.textPosition = CGPoint(x: (side - box.width) / 2 - box.minX, y: (side - box.height) / 2 - box.minY)
    CTLineDraw(line, c)
  }

  static func look(_ image: SceneImage, rough: Float = 1, _ lay: (inout SurfaceWriter) -> String) throws -> SceneMaterial {
    var g = SurfaceWriter()
    let id = lay(&g)
    var finish = SurfaceFinish(color: [0.5, 0.5, 0.5], roughness: rough)
    finish.graph = g.graph(["baseColor": id, "roughness": g.number(rough), "metallic": g.number(0)])
    return try SceneMaterial(finish)
  }
  static func raised(_ image: SceneImage, _ depth: Float, size: Float = 0.03, lay: PatternLay = .mapped, around: Float = 2, detail: Float = 0.0003) throws -> SceneMaterial {
    var finish = ReliefTests.finish(depth, color: [0.55, 0.42, 0.3], rough: 0.45) { $0.image(image, size: size, lay: lay, around: around) }
    finish.relief!.detail = detail
    return try SceneMaterial(finish)
  }

  func testSheet() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to draw the sheet.")
    let stage = try SurfaceStage()
    stage.size = [1500, 900]
    stage.options.studio.tone = .filmic
    stage.camera = OrbitCamera(target: [0, 0.0, 0.03], distance: 0.34, yaw: 0, pitch: 0.6)
    let image = try SceneImage(file: Self.file(512, 512) { c in
      Self.fill(c, Self.sand, .init(x: 0, y: 0, width: 512, height: 512))
      Self.fill(c, Self.red, .init(x: 0, y: 0, width: 512, height: 40))
      Self.fill(c, Self.blue, .init(x: 0, y: 0, width: 40, height: 512))
      c.setFillColor(gray: 0.1, alpha: 1)
      let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 380, nil)
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: "R", attributes: [.init(kCTFontAttributeName as String): font]))
      c.textPosition = CGPoint(x: 130, y: 120)
      CTLineDraw(line, c)
    }, as: .color)
    let height = try Self.bumps()
    for relief in [false, true] {
      var objects = [SceneObject(shape: .plane, transform: .init(position: [0, -0.0255, 0], scale: [2, 1, 2]), material: .init(baseColor: [0.5, 0.5, 0.5], roughness: 0.7))]
      for lay in PatternLay.allCases {
        let x = (Float(lay.rawValue) - 2) * 0.062
        let axis: SIMD3<Float> = lay == .flat ? [0, 0, 1] : [0, 1, 0], around: Float = lay == .around || lay == .disc ? 4 : lay == .mapped ? 2 : 1
        let material: SceneMaterial
        if relief {
          var finish = ReliefTests.finish(0.0012, color: [0.55, 0.42, 0.3], rough: 0.45) { $0.image(height, size: 0.03, lay: lay, axis: axis, around: around, once: lay == .flat) }
          finish.relief!.detail = 0.0003
          material = try SceneMaterial(finish)
        } else {
          material = try Self.look(image) { $0.image(image, size: 0.03, lay: lay, axis: axis, around: around, once: lay == .flat) }
        }
        var round = SceneObject(shape: .mesh, transform: .init(position: [x, 0, 0], scale: [0.045, 0.05, 0.045]), material: material)
        round.mesh = try ReliefTests.cylinder(64)
        objects.append(round)
        objects.append(SceneObject(shape: .cube, transform: .init(position: [x, -0.005, 0.065], rotation: [0, 25, 0], scale: SIMD3(repeating: 0.04)), material: material))
      }
      let scene = RenderScene(objects: objects, lights: Self.lights), name = relief ? "images-relief" : "images"
      stage.gpu.reliefPolicy = ReliefPolicy()
      _ = try stage.picture(scene, .realtime, name: name + "-view")
      stage.gpu.reliefPolicy = .still
      _ = try stage.picture(scene, .pathTraced, samples: 96, name: name + "-still")
    }
  }

  // MARK: Reading

  func testFilesAreReadByWhatTheyMean() throws {
    let color = try Self.quarters()
    XCTAssertEqual(color.width, 64)
    XCTAssertTrue(color.pixels.isEmpty)
    XCTAssertLessThan(simd_distance(color.average, (Self.red + Self.green + Self.blue + Self.sand) / 4), 0.01)
    // A ramp of heights is stretched over its whole range, and keeps far more than 256 steps.
    let ramp = try Self.file(1024, 4, bits: 16, grey: true) { c in
      for x in 0..<1024 {
        c.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.linearGray)!, components: [0.4 + 0.1 * CGFloat(x) / 1023, 1])!)
        c.fill(CGRect(x: x, y: 0, width: 1, height: 4))
      }
    }
    let height = try SceneImage(file: ramp, as: .height), pixels = try SceneImage.decode(ramp, .height)
    let row = pixels.bytes.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self).prefix(1024)) }
    XCTAssertEqual(row.first, 0)
    XCTAssertEqual(row.last, 65535)
    XCTAssertEqual(row, row.sorted())
    XCTAssertGreaterThan(Set(row).count, 1000)
    XCTAssertEqual(height.average.x, 0.5, accuracy: 0.01)
    XCTAssertEqual(try SceneImage(file: Self.file(8, 8) { Self.fill($0, [0.5, 0.5, 1], .init(x: 0, y: 0, width: 8, height: 8)) }, as: .normal).average.z, 1, accuracy: 0.01)
  }

  func testAFileThatIsNoPictureIsRefused() throws {
    for role in SceneImage.Role.allCases {
      XCTAssertThrowsError(try SceneImage(file: Data("not a picture".utf8), as: role)) {
        XCTAssertTrue($0.localizedDescription.contains("Unreadable image"), $0.localizedDescription)
      }
    }
    let cut = try Self.file(64, 64) { Self.fill($0, Self.red, .init(x: 0, y: 0, width: 64, height: 64)) }.prefix(40)
    XCTAssertThrowsError(try SceneImage(file: Data(cut), as: .color))
  }

  /// A kind of OpenEXR that the system cannot open, as most scans are.
  func testHeightsComeFromAnyOpenEXR() throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/OpenEXR")
    for name in ["dwaa_half_ya", "zip_half_y", "dwab_float_y"] {
      let image = try SceneImage(file: Data(contentsOf: folder.appendingPathComponent(name + ".exr")), as: .height)
      XCTAssertGreaterThan(image.width, 8)
      XCTAssertGreaterThan(image.average.x, 0.05)
      XCTAssertLessThan(image.average.x, 0.95)
    }
  }

  /// Now and then macOS stops the GPU, and what it was doing is lost (docs/GPUStops.md). What that leaves behind is never taken for the picture.
  func testAPictureLostOnTheGPUIsReadAgain() throws {
    var sky = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 8 +X 16\n".utf8)
    for i in 0..<128 { sky.append(contentsOf: [UInt8(i), 255 - UInt8(i), 90, 130]) }
    for (file, role) in [(try XCTUnwrap(Self.bumps(64).file), SceneImage.Role.height), (sky, .light)] {
      let picture = try SceneImage.decode(file, role).bytes
      for lost in 1...3 {
        var tries = [(at: ContinuousClock.Instant, with: CIContext)]()
        let read = Result {
          try SceneImage.decode(file, role) { image, context, target in
            tries.append((.now, context))
            guard tries.count <= lost else { return try SceneImage.draw(image, context, target) }
            try SceneImage.draw(CIImage(color: .red).cropped(to: image.extent), context, target)
            throw CocoaError(.featureUnsupported)
          }
        }
        XCTAssertEqual(tries.count, min(lost + 1, 3))
        for (one, next) in zip(tries, tries.dropFirst()) {
          XCTAssertGreaterThan(next.at - one.at, .milliseconds(10), "Two tries could fall into one stop.")
          XCTAssertFalse(next.with === one.with)
        }
        if lost < 3 {
          XCTAssertTrue(try read.get().bytes == picture, "\(role), lost \(lost) times")
        } else {
          XCTAssertThrowsError(try read.get()) { XCTAssertEqual($0.localizedDescription, "The GPU could not read this picture in 3 tries.") }
        }
      }
    }
  }

  /// The smaller sizes of a picture are made on the GPU, too.
  func testSmallerSizesLostOnTheGPUAreMadeAgain() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), image = try Self.bumps(64)
    func middle(_ store: PictureStore) throws -> [UInt16] {
      var sizes = [UInt16](repeating: 0, count: 64)
      try store.textures([image], device)[0].getBytes(&sizes, bytesPerRow: 16, from: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 3)
      return sizes
    }
    let whole = try middle(PictureStore())
    XCTAssertGreaterThan(Set(whole).count, 1)
    for lost in 1...3 {
      let store = PictureStore()
      var tries = 0
      store.isDone = { work in
        tries += 1
        return work.status == .completed && tries > lost
      }
      let sizes = Result { try middle(store) }
      XCTAssertEqual(tries, min(lost + 1, 3))
      if lost < 3 {
        XCTAssertEqual(try sizes.get(), whole)
      } else {
        XCTAssertThrowsError(try sizes.get()) { XCTAssertEqual($0.localizedDescription, "The GPU could not read this picture in 3 tries.") }
      }
    }
  }

  func testAPictureIsOnTheGPUOnce() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), image = try Self.quarters(256, 128)
    let first = try PictureStore.shared.textures([image], device)[0], second = try PictureStore.shared.textures([image], device)[0]
    XCTAssertTrue(first === second)
    XCTAssertEqual(first.mipmapLevelCount, 9)
    // A quarter of a plain picture, with everything smaller.
    XCTAssertLessThan(first.allocatedSize, 256 * 128 * 4 / 2)
  }

  // MARK: Looks

  private func front(_ material: SceneMaterial, _ shape: SceneShape = .cube, mesh: SceneMesh? = nil, scale: SIMD3<Float> = .one) -> RenderScene {
    var object = SceneObject(shape: mesh == nil ? shape : .mesh, transform: .init(scale: scale), material: material)
    object.mesh = mesh
    return RenderScene(objects: [object], lights: [SceneLight(kind: .directional, direction: [0.2, 0.3, 1], intensity: 3, castsShadows: false)])
  }
  /// The colour a pixel is closest to.
  private func name(_ c: SIMD3<Float>) -> Character? {
    let n = c / max(c.max(), 0.001)
    guard c.max() > 0.05 else { return nil }
    let known: [(Character, SIMD3<Float>)] = [("R", Self.red), ("G", Self.green), ("B", Self.blue), ("S", Self.sand)]
    let best = known.map { ($0.0, simd_distance(n, $0.1 / $0.1.max())) }.min { $0.1 < $1.1 }!
    return best.1 < 0.45 ? best.0 : nil
  }

  /// One colour from a pattern: the viewport shades plain materials in a simpler way.
  private static func even(_ color: SIMD3<Float>) throws -> SceneMaterial {
    var g = SurfaceWriter()
    var finish = SurfaceFinish(color: color, roughness: 1)
    let speck = g.times(g.noise(scale: 10, detail: 1), g.number(0.00001))
    finish.graph = g.graph(["baseColor": g.plus(g.color(color), speck), "roughness": g.number(1), "metallic": g.number(0)])
    return try SceneMaterial(finish)
  }

  func testAPictureOfOneColourIsThatColour() throws {
    let stage = try SurfaceStage()
    for color in [Self.red, Self.sand, [0.5, 0.5, 0.5]] {
      let image = try SceneImage(file: Self.file(32, 32) { Self.fill($0, color, .init(x: 0, y: 0, width: 32, height: 32)) }, as: .color)
      let pattern = try Self.even(color)
      for mode in [StudioMode.realtime, .pathTraced] {
        let shown = try stage.picture(front(Self.look(image) { $0.image(image) }), mode, samples: 8)
        let plain = try stage.picture(front(pattern), mode, samples: 8)
        XCTAssertLessThan(simd_distance(shown.mean(60..<140, 40..<120), plain.mean(60..<140, 40..<120)), 0.012, "\(color) \(mode)")
      }
    }
  }

  /// The node before a picture is chosen: an even grey, also when it already says where the picture will lie.
  private static func waiting(_ socket: String, once: Bool = false) -> MaterialGraph {
    MaterialGraph(nodes: [
      .init("at", .position),
      .init("picture", .image, inputs: ["position": "at"], settings: ["once": once ? 1 : 0]),
      .init("size", .value, value: SIMD3(repeating: socket == "height" ? 0.001 : 1)),
      .init("scaled", .multiply, inputs: ["a": "picture", "b": "size"]),
      .init("surface", .principled, inputs: [socket: "scaled"]),
      .init("out", .output, inputs: ["surface": "surface"]),
    ])
  }

  func testAPlaceWithoutAPictureIsEvenGrey() throws {
    let stage = try SurfaceStage()
    for once in [false, true] {
      let material = try Self.waiting("baseColor", once: once).resolve(SceneMaterial(roughness: 1))
      XCTAssertEqual(material.baseColor, SIMD3(repeating: 0.5))
      let program = try XCTUnwrap(SurfaceKey(material)).program()
      XCTAssertEqual(program.surface, 0, "nothing runs per pixel for it")
      for mode in [StudioMode.realtime, .pathTraced] {
        let shown = try stage.picture(front(material), mode, samples: 8)
        let plain = try stage.picture(front(Self.even(SIMD3(repeating: 0.5))), mode, samples: 8)
        XCTAssertLessThan(simd_distance(shown.mean(60..<140, 40..<120), plain.mean(60..<140, 40..<120)), 0.012, "\(mode)")
      }
    }
  }

  func testAPlaceWithoutAPictureLeavesTheSurfaceFlat() throws {
    let graph = Self.waiting("height")
    XCTAssertNil(graph.heightSpan)
    var material = try graph.resolve(SceneMaterial(roughness: 1))
    material.relief = MaterialRelief(depth: 0.001, detail: 0.0003)
    let program = try XCTUnwrap(SurfaceKey(material)).program()
    XCTAssertEqual(program.height, 0)
    var round = SceneObject(shape: .mesh, transform: .init(scale: [0.045, 0.05, 0.045]), material: material)
    round.mesh = try ReliefTests.cylinder(192)
    let stage = try SurfaceStage()
    _ = try stage.picture(RenderScene(objects: [round], lights: Self.lights))
    if let cut = stage.gpu.cutSurface(round.id) {
      let r = cut.points.filter { abs($0.y) < 0.4 }.map { simd_length(SIMD2($0.x, $0.z)) * 0.045 }
      XCTAssertLessThan(r.max()! - r.min()!, 1e-5)
    }
  }

  func testEachWayToLieIsTheRightWayRound() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 2.2, yaw: 0, pitch: 0)
    let image = try Self.quarters()
    func corners(_ p: Picture) -> String {
      let x = p.size.x / 2, y = p.size.y / 2, d = 28
      return String([(x - d, y + d), (x + d, y + d), (x - d, y - d), (x + d, y - d)].map { name(p.mean($0.0 - 4..<$0.0 + 4, $0.1 - 4..<$0.1 + 4)) ?? "-" })
    }
    // A square with its texture coordinates as in a file: v runs down.
    let square = try SceneMesh(
      positions: [[-0.5, -0.5, 0], [0.5, -0.5, 0], [0.5, 0.5, 0], [-0.5, 0.5, 0]], normals: Array(repeating: [0, 0, 1], count: 4),
      uv: [[0, 1], [1, 1], [1, 0], [0, 0]], indices: [0, 1, 2, 0, 2, 3])
    let expected = "RGBS"
    XCTAssertEqual(corners(try stage.picture(front(Self.look(image) { $0.image(image, size: 1) }))), expected, "sides")
    XCTAssertEqual(corners(try stage.picture(front(Self.look(image) { $0.image(image, size: 1, lay: .flat, axis: [0, 0, 1]) }))), expected, "flat")
    XCTAssertEqual(corners(try stage.picture(front(Self.look(image) { $0.image(image, lay: .mapped) }, mesh: square))), expected, "mapped")
    var map = SceneMaterial(baseColor: [1, 1, 1], roughness: 0.6)
    map.baseMap = image
    XCTAssertEqual(corners(try stage.picture(front(map, mesh: square))), expected, "as a map of the material")
    XCTAssertEqual(corners(try stage.picture(front(Self.look(image) { $0.image(image, size: 1, angle: 90) }))), "BRSG", "turned to the left")

    // Three stripes, from the left to the right of the picture.
    let stripes = try SceneImage(file: Self.file(96, 32) { c in
      for (i, color) in [Self.red, Self.green, Self.blue].enumerated() { Self.fill(c, color, .init(x: i * 32, y: 0, width: 32, height: 32)) }
    }, as: .color)
    func order(_ letters: [Character?]) -> String {
      var text = ""
      for case let c? in letters where text.last != c && c != "S" { text.append(c) }  // red and green mix to sand
      return text
    }
    let round = try ReliefTests.cylinder(96)
    let wall = try stage.picture(front(Self.look(stripes) { $0.image(stripes, size: 1, lay: .around, around: 4) }, mesh: round))
    let across = order((20..<180).map { name(wall[$0, 80]) })
    XCTAssertTrue(across.contains("RGBRG") || across.contains("GBRGB") || across.contains("BRGBR"), "around: \(across)")
    stage.camera = OrbitCamera(target: .zero, distance: 2.2, yaw: 0, pitch: 1.5)
    let lid = try stage.picture(front(Self.look(stripes) { $0.image(stripes, size: 1, lay: .disc, around: 4) }, mesh: round))
    let clockwise = order((0..<360).map { a in
      let t = Float(a) * .pi / 180
      return name(lid[100 + Int((26 * sin(t)).rounded()), 80 - Int((26 * cos(t)).rounded())])
    })
    XCTAssertTrue(clockwise.contains("RGBRGB"), "disc: \(clockwise)")
  }

  func testASingleMarkingHasNothingBesideIt() throws {
    let stage = try SurfaceStage(), image = try Self.quarters()
    let look = try Self.look(image) { g in
      let mark = g.image(image, size: 0.3, lay: .flat, axis: [0, 0, 1], once: true)
      return mark
    }
    stage.camera = OrbitCamera(target: .zero, distance: 2.2, yaw: 0, pitch: 0)
    let p = try stage.picture(front(look))
    XCTAssertNotNil(name(p.mean(88..<94, 68..<74)))
    let beside = p.mean(60..<70, 40..<50)
    XCTAssertLessThan(beside.max() - beside.min(), 0.04, "Something is beside it: \(beside)")
    stage.camera = OrbitCamera(target: .zero, distance: 2.2, yaw: .pi, pitch: 0)
    let back = try stage.picture(front(look))
    XCTAssertNil(name(back.mean(88..<94, 68..<74)), "It shows on the back too")
  }

  func testATiltLeansTheSurface() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 2.2, yaw: 0, pitch: 0)
    /// Without a `lay` the picture is the material's map.
    func shade(_ tilt: SIMD2<Float>, _ light: SIMD3<Float>, lay: PatternLay?, _ mode: StudioMode = .realtime) throws -> Float {
      let up = (1 - simd_length_squared(tilt)).squareRoot(), c = (SIMD3(tilt.x, tilt.y, up) + 1) / 2
      let image = try SceneImage(file: Self.file(16, 16) { Self.fill($0, c, .init(x: 0, y: 0, width: 16, height: 16)) }, as: .normal)
      var g = SurfaceWriter()
      var finish = SurfaceFinish(color: [0.6, 0.6, 0.6], roughness: 0.9)
      if let lay {
        finish.graph = g.graph(["baseColor": g.color([0.6, 0.6, 0.6]), "roughness": g.number(0.9), "metallic": g.number(0), "normal": g.image(image, lay: lay, axis: [0, 0, 1])])
      }
      let square = try SceneMesh(
        positions: [[-0.5, -0.5, 0], [0.5, -0.5, 0], [0.5, 0.5, 0], [-0.5, 0.5, 0]], normals: Array(repeating: [0, 0, 1], count: 4),
        uv: [[0, 1], [1, 1], [1, 0], [0, 0]], indices: [0, 1, 2, 0, 2, 3])
      var material = try SceneMaterial(finish)
      if lay == nil { material.normalMap = image }
      var scene = try front(material, mesh: square)
      scene.lights = [SceneLight(kind: .directional, direction: light, intensity: 2, castsShadows: false)]
      return try stage.picture(scene, mode).mean(90..<110, 70..<90).y
    }
    for lay in [PatternLay.sides, .flat, .mapped, nil] {
      let flat = try shade(.zero, [1, 0, 1], lay: lay), way = lay.map { "\($0)" } ?? "as a map"
      XCTAssertGreaterThan(try shade([0.5, 0], [1, 0, 1], lay: lay), flat + 0.015, "\(way): red leans to the right")
      XCTAssertLessThan(try shade([-0.5, 0], [1, 0, 1], lay: lay), flat - 0.015, "\(way)")
      XCTAssertGreaterThan(try shade([0, 0.5], [0, 1, 1], lay: lay), flat + 0.015, "\(way): green leans up")
      XCTAssertLessThan(try shade([0, -0.5], [0, 1, 1], lay: lay), flat - 0.015, "\(way)")
    }
    // Rays find the same.
    for tilt in [[0.3, 0.5], [-0.4, -0.2]] as [SIMD2<Float>] {
      XCTAssertEqual(try shade(tilt, [0, 1, 1], lay: nil, .pathTraced), try shade(tilt, [0, 1, 1], lay: .mapped, .pathTraced), accuracy: 0.004)
    }
  }

  func testAPictureFinerThanAPixelIsCalm() throws {
    let stage = try SurfaceStage()
    let image = try SceneImage(file: Self.file(512, 512) { c in
      Self.fill(c, [0.1, 0.1, 0.1], .init(x: 0, y: 0, width: 512, height: 512))
      c.setFillColor(gray: 0.9, alpha: 1)
      for y in 0..<64 { for x in 0..<64 where (x + y) % 2 == 0 { c.fill(CGRect(x: x * 8, y: y * 8, width: 8, height: 8)) } }
    }, as: .color)
    let look = try Self.look(image) { $0.image(image, size: 0.4) }
    for mode in [StudioMode.realtime, .pathTraced] {
      stage.camera = OrbitCamera(target: .zero, distance: 1.1, yaw: 0, pitch: 0)
      XCTAssertGreaterThan(try stage.picture(front(look), mode, samples: 8).grain(70..<130, 60..<100), 0.08, "\(mode) near")
      stage.camera = OrbitCamera(target: .zero, distance: 14, yaw: 0.03, pitch: 0.02)
      let far = try stage.picture(front(look), mode, samples: 8)
      let even = try stage.picture(front(SceneMaterial(baseColor: [0.6, 0.6, 0.6], roughness: 1)), mode, samples: 8)
      XCTAssertLessThan(far.grain(97..<102, 77..<82), even.grain(97..<102, 77..<82) + 0.01, "\(mode) far")
    }
  }

  /// A map from a file looks like the same pixels handed over by hand.
  func testMapsOfFilesMatchRawOnes() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 1.6, yaw: 0.4, pitch: 0.4)
    var half = Data()
    for y in 0..<64 { for x in 0..<64 {
      let c = y >= 32 ? (x < 32 ? Self.red : Self.green) : (x < 32 ? Self.blue : Self.sand)
      let linear = SIMD3<Float>((0..<3).map { c[$0] <= 0.04045 ? c[$0] / 12.92 : pow((c[$0] + 0.055) / 1.055, 2.4) })
      for v in [linear.x, linear.y, linear.z, 1] { withUnsafeBytes(of: Float16(v).bitPattern) { half.append(contentsOf: $0) } }
    } }
    var file = SceneMaterial(baseColor: [1, 1, 1], roughness: 0.5), raw = file
    file.baseMap = try Self.quarters()
    raw.baseMap = try SceneImage(width: 64, height: 64, pixels: half)
    for mode in [StudioMode.realtime, .pathTraced] {
      let a = try stage.picture(front(file), mode, samples: 8), b = try stage.picture(front(raw), mode, samples: 8)
      XCTAssertLessThan(a.difference(b), 0.006, "\(mode)")
    }
  }

  func testASkyOfAFileMatchesARawOne() throws {
    let stage = try SurfaceStage(), light = SIMD3<Float>(0.8, 0.3, 0.1)
    let picture = CIImage(color: CIColor(red: 0.8, green: 0.3, blue: 0.1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 8))
    let file = try CIContext().openEXRRepresentation(of: picture)
    var half = Data()
    for _ in 0..<128 { for v in [light.x, light.y, light.z, 1] { withUnsafeBytes(of: Float16(v).bitPattern) { half.append(contentsOf: $0) } } }
    var skies = [Picture]()
    for image in [try SceneImage(file: file, as: .light), try SceneImage(width: 16, height: 8, pixels: half)] {
      var scene = front(SceneMaterial(baseColor: [0.8, 0.8, 0.8], roughness: 0.4), .sphere)
      scene.world = StudioWorld()
      scene.world!.image = image
      skies.append(try stage.picture(scene, .pathTraced, samples: 4))
    }
    XCTAssertGreaterThan(skies[1].mean(0..<20, 0..<20).x, 0.3)
    XCTAssertLessThan(skies[0].difference(skies[1]), 0.004)
    // In the viewport too, where a floor that faces straight up was black.
    let floors = try [try SceneImage(file: file, as: .light), try SceneImage(width: 16, height: 8, pixels: half)].map { image in
      var scene = front(SceneMaterial(baseColor: [0.8, 0.8, 0.8], roughness: 0.9), .plane)
      scene.objects[0].transform.scale = [20, 1, 20]
      scene.lights = []
      scene.world = StudioWorld(image: image)
      stage.camera = OrbitCamera(target: .zero, distance: 3, yaw: 0.5, pitch: 0.7)
      return try stage.picture(scene)
    }
    for floor in floors { XCTAssertGreaterThan(floor.mean(80..<120, 60..<100).x, 0.3) }
    XCTAssertLessThan(floors[0].difference(floors[1]), 0.004)
    // A raw sky stays itself beside a part with a picture from a file.
    let white = try SceneImage(file: Self.file(8, 8) { Self.fill($0, [1, 1, 1], .init(x: 0, y: 0, width: 8, height: 8)) }, as: .color)
    var scene = front(SceneMaterial(baseColor: [0.8, 0.8, 0.8], roughness: 0.4), .sphere)
    scene.world = StudioWorld()
    scene.world!.image = try SceneImage(width: 16, height: 8, pixels: half)
    scene.objects[0].material.baseMap = white
    XCTAssertLessThan(try stage.picture(scene, .pathTraced, samples: 4).difference(skies[1]), 0.004)
  }

  // MARK: Relief

  func testAHeightPictureMovesTheSurface() throws {
    let stage = try SurfaceStage(), depth: Float = 0.001
    var round = SceneObject(shape: .mesh, transform: .init(scale: [0.045, 0.05, 0.045]), material: try Self.raised(Self.bumps(), depth, lay: .around, around: 4))
    round.mesh = try ReliefTests.cylinder(192)
    _ = try stage.picture(RenderScene(objects: [round], lights: Self.lights))
    let cut = try XCTUnwrap(stage.gpu.cutSurface(round.id))
    let r = cut.points.filter { abs($0.y) < 0.4 }.map { simd_length(SIMD2($0.x, $0.z)) * 0.045 }
    XCTAssertEqual(r.max()! - r.min()!, depth, accuracy: depth * 0.1)
    XCTAssertLessThanOrEqual(r.max()!, 0.0225 + 2e-6)
  }

  /// Both sides of a seam of the texture coordinates take the same height, wherever the seam runs.
  func testSeamsOfTheTextureStayClosed() throws {
    let stage = try SurfaceStage(), image = try Self.bumps()
    stage.camera = OrbitCamera(target: [0, 0.01, 0], distance: 0.09, yaw: -0.2, pitch: 0.5)
    for lay in [PatternLay.mapped, .sides] {
      let look = try Self.raised(image, 0.0012, lay: lay)
      var round = SceneObject(shape: .mesh, transform: .init(scale: [0.045, 0.05, 0.045]), material: look)
      round.mesh = try ReliefTests.cylinder(64)
      let cube = SceneObject(shape: .cube, transform: .init(rotation: [0, 25, 0], scale: SIMD3(repeating: 0.034)), material: look)
      let ball = SceneObject(shape: .sphere, transform: .init(scale: SIMD3(repeating: 0.04)), material: look)
      for (name, object) in [("cylinder", round), ("cube", cube), ("ball", ball)] {
        for policy in [ReliefPolicy(limit: 200_000), ReliefPolicy(limit: 300_000, followsCamera: true)] {
          stage.gpu.reliefPolicy = policy
          _ = try stage.picture(RenderScene(objects: [object], lights: Self.lights))
          let cut = try XCTUnwrap(stage.gpu.cutSurface(object.id)), open = ReliefTests.openSides(cut.points, cut.indices)
          XCTAssertEqual(open.count, 0, "\(lay) \(name) \(policy.followsCamera ? "cut for the camera" : "cut evenly"): \(open.prefix(3))")
        }
      }
    }
  }

  func testAnAppliedPictureIsAMesh() throws {
    let cube = SceneObject(shape: .cube, transform: .init(scale: SIMD3(repeating: 0.03)), material: try Self.raised(Self.bumps(128), 0.001, lay: .sides))
    let applied = try cube.applyingRelief(limit: 40_000)
    XCTAssertGreaterThan(try XCTUnwrap(applied.mesh).positions.count, 5_000)
    XCTAssertNil(applied.material.relief)
  }

  // MARK: Files

  func testLetteringStandsUpAndIsTheSameEachTime() throws {
    let mark = try SceneImage.lettering("CR 750", rows: 96)
    XCTAssertEqual(mark, try SceneImage.lettering("CR 750", rows: 96), "The same letters are the same picture")
    XCTAssertNotEqual(mark, try SceneImage.lettering("CR 751", rows: 96))
    XCTAssertEqual(mark.role, .height)
    let pixels = try mark.pixelsOfFile()
    XCTAssertEqual(SIMD2(mark.width, mark.height), SIMD2(pixels.width, pixels.height))
    XCTAssertEqual(mark.average.x, pixels.average.x, accuracy: 0.002)
    let values = pixels.bytes.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
    func share(_ rows: Range<Int>) -> Float {
      let part = values[rows.lowerBound * mark.width..<rows.upperBound * mark.width]
      return Float(part.filter { $0 > 60000 }.count) / Float(part.count)
    }
    XCTAssertEqual(share(0..<8), 0, "Nothing above the letters")
    XCTAssertEqual(share(88..<96), 0, "Nothing below them")
    XCTAssertTrue((0.2...0.7).contains(share(20..<76)), "The letters fill \(share(20..<76)) of their line")
    XCTAssertGreaterThan(values.filter { (6000..<60000).contains($0) }.count, values.count / 50, "Their walls lean")
    // A picture wider than its text keeps it in the middle; a narrower one shrinks it.
    let long = try SceneImage.lettering("CR 750", aspect: 20, rows: 96)
    XCTAssertEqual(long.width, 1920)
    XCTAssertGreaterThan(long.file!.count, 0)
    XCTAssertEqual(try SceneImage.lettering("CAFE RACER 100/90-18", aspect: 3, rows: 96).width, 288)
    XCTAssertThrowsError(try SceneImage.lettering("  "))
    XCTAssertThrowsError(try SceneImage.lettering("A", aspect: 1000))
  }

  func testAPictureIsSavedOnce() throws {
    // Noise does not pack, as a photograph doesn't.
    var random = SystemRandomNumberGenerator()
    let noise = (0..<256 * 256).map { _ in UInt8.random(in: 0...255, using: &random) }
    let file = try Self.file(256, 256) { c in
      let image = CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: CGDataProvider(data: Data(noise) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
      c.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
    }
    let image = try SceneImage(file: file, as: .color), look = try Self.look(image) { $0.image(image) }
    var map = SceneMaterial()
    map.baseMap = image
    let scene = RenderScene(objects: [SceneObject(shape: .cube, material: look), SceneObject(shape: .sphere, material: look), SceneObject(shape: .sphere, material: map)], lights: Self.lights)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    try scene.save(to: url)
    let data = try Data(contentsOf: url)
    XCTAssertLessThan(data.count, file.count * 4 / 3 + 20_000)
    let top = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(top["version"] as? Int, 5)
    XCTAssertEqual((top["images"] as? [Any])?.count, 1)
    let again = try RenderScene.load(from: url)
    XCTAssertEqual(again, scene)
    XCTAssertEqual(again.objects[1].material.graph?.nodes.compactMap(\.image).first?.file, file)
    XCTAssertEqual(again.objects[2].material.baseMap?.file, file)

    // A material names a picture that is not there.
    var broken = top
    broken["images"] = [Any]()
    try JSONSerialization.data(withJSONObject: broken).write(to: url)
    XCTAssertThrowsError(try RenderScene.load(from: url))
  }

  func testSmallRawPicturesStayInOldFiles() throws {
    var material = SceneMaterial()
    material.baseMap = try SceneImage(width: 4, height: 4, pixels: Data(repeating: 60, count: 128))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    try RenderScene(objects: [SceneObject(shape: .cube, material: material)], lights: Self.lights).save(to: url)
    let top = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    XCTAssertEqual(top["version"] as? Int, 3)
    XCTAssertNil(top["images"])
    XCTAssertEqual(try RenderScene.load(from: url).objects[0].material.baseMap?.pixels, material.baseMap?.pixels)
  }

  /// Without a shared table, as in a clipboard or an undo of one material, the picture goes along whole.
  func testAMaterialAloneCarriesItsPictures() throws {
    let image = try Self.quarters(), look = try Self.look(image) { $0.image(image) }
    let again = try JSONDecoder().decode(SceneMaterial.self, from: JSONEncoder().encode(look))
    XCTAssertEqual(again, look)
    XCTAssertEqual(again.graph?.nodes.compactMap(\.image).first?.file, image.file)
    let table = SceneImages(), encoder = JSONEncoder(), decoder = JSONDecoder()
    encoder.userInfo[SceneImages.key] = table
    decoder.userInfo[SceneImages.key] = table
    let named = try encoder.encode(look)
    XCTAssertFalse(String(decoding: named, as: UTF8.self).contains("\"file\""))
    XCTAssertEqual(try decoder.decode(SceneMaterial.self, from: named).graph?.nodes.compactMap(\.image).first?.file, image.file)
  }

  /// A path tracer elsewhere runs a material by its program. It has the pictures that it says it has.
  func testAProgramForElsewhereHasTheAverageOfAPictureThatIsNotThere() throws {
    XCTAssertNil(try SceneMaterial().program())
    var coated = SceneMaterial()
    coated.coat = 0.5
    let bare = try XCTUnwrap(coated.program())
    XCTAssertEqual([bare.steps.count, Int(bare.surface), Int(bare.height)], [2, 0, 0])
    XCTAssertEqual(bare.steps[0].data, [0.5, 0.03, 0, 0])

    let red = try SceneImage(file: Self.file(8, 8) { Self.fill($0, [1, 0, 0], .init(x: 0, y: 0, width: 8, height: 8)) }, as: .color)
    var material = SceneMaterial()
    func graph(_ picture: MaterialGraph.Node) -> MaterialGraph {
      MaterialGraph(nodes: [
        picture, .init("noise", .noise), .init("both", .multiply, inputs: ["a": "picture", "b": "noise"]),
        .init("surface", .principled, inputs: ["baseColor": "both", "height": "noise"]), .init("output", .output, inputs: ["surface": "surface"]),
      ])
    }
    material.graph = graph(.init("picture", .image, image: red))
    let made = try XCTUnwrap(material.program())
    XCTAssertEqual(made.steps.count, 2 + [made.surface, made.height].reduce(0) { $0 + Int($1 & 0xffff) + Int($1 >> 16) })
    let shown = try XCTUnwrap(material.program(pictures: [red.id: 7, UUID(): 8])), step = try XCTUnwrap(shown.steps.firstIndex { $0.code.x == 22 })
    XCTAssertEqual(shown.steps[step + 1].code.x, 7)
    XCTAssertEqual(try XCTUnwrap(material.program(pictures: [UUID(): 7])).steps, made.steps)
    material.graph = graph(.init("picture", .vector, value: red.average))
    XCTAssertEqual(made.steps, try XCTUnwrap(material.program()).steps)
    XCTAssertGreaterThan(made.height, 0)
    XCTAssertEqual(try red.pixelsOfFile().bytes.prefix(4), [255, 0, 0, 255])
  }
}
