@testable import MetalGraphicsRendering
import simd
import XCTest

/// Colours at the points of a mesh with the node `painted`, and a second set of texture coordinates with a picture's `second`: what a file keeps, what the programs say, and Metal's pictures without them.
final class PaintedMeshTests: XCTestCase {
  private let corners: [SIMD3<Float>] = [[0, 0, 0], [1, 0, 0], [0, 1, 0]]

  private func triangle(uv2: [SIMD2<Float>] = [], colors: [SIMD3<Float>] = [], many: Int = 1) throws -> SceneMesh {
    func all<T>(_ values: [T]) -> [T] { (0..<many).flatMap { _ in values } }
    return try SceneMesh(positions: all(corners), indices: (0..<UInt32(3 * many)).map { $0 }, uv2: all(uv2), colors: all(colors))
  }
  private func object(_ mesh: SceneMesh, _ material: SceneMaterial = SceneMaterial()) -> SceneObject {
    var object = SceneObject(shape: .mesh, name: "Triangle", material: material)
    object.mesh = mesh
    return object
  }
  private func image() throws -> SceneImage {
    var pixels = Data()
    for i in 0..<16 { for half in [Float16(i % 4) / 4, Float16(i / 4) / 4, 0.5, 1] { withUnsafeBytes(of: half) { pixels.append(contentsOf: $0) } } }
    return try SceneImage(width: 4, height: 4, pixels: pixels)
  }
  private func material(_ sockets: (inout SurfaceWriter) throws -> [String: String]) throws -> SceneMaterial {
    var g = SurfaceWriter()
    let inputs = try sockets(&g)
    return try g.graph(inputs).resolve(SceneMaterial())
  }

  func testAFileKeepsThem() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "painted-\(UUID()).rscene")
    defer { try? FileManager.default.removeItem(at: file) }
    func version(_ objects: [SceneObject]) throws -> Int {
      try RenderScene(objects: objects, lights: []).save(to: file)
      let back = try RenderScene.load(from: file).objects
      XCTAssertEqual(back, objects)
      for (a, b) in zip(back, objects) {
        XCTAssertEqual(a.mesh?.uv2, b.mesh?.uv2)
        XCTAssertEqual(a.mesh?.colors, b.mesh?.colors)
      }
      struct Header: Decodable { let version: Int }
      return try JSONDecoder().decode(Header.self, from: Data(contentsOf: file)).version
    }
    let uv2: [SIMD2<Float>] = [[0, 0.25], [-3, 1e-7], [0.1, 1 / 3]], colors: [SIMD3<Float>] = [[1, 0, 0], [0.1, 0.2, 0.3], [0, 7, 0.7]]
    XCTAssertLessThan(try version([object(triangle())]), 19)
    XCTAssertEqual(try version([object(triangle(uv2: uv2))]), 19)
    XCTAssertEqual(try version([object(triangle(colors: colors))]), 19)
    // So many points are kept as bytes.
    XCTAssertEqual(try version([object(triangle(uv2: uv2, colors: colors, many: 40_000))]), 19)
    XCTAssertEqual(try version([object(triangle(), material { ["baseColor": $0.painted()] })]), 19)
    let image = try image()
    XCTAssertEqual(try version([object(triangle(), material { ["baseColor": $0.image(image, lay: .mapped, second: true)] })]), 19)
    XCTAssertLessThan(try version([object(triangle(), material { ["baseColor": $0.image(image, lay: .mapped)] })]), 19)
  }

  func testTheyHaveToFitThePoints() throws {
    XCTAssertNoThrow(try triangle(uv2: [.zero, .zero, .zero], colors: [.zero, .one, [5, 5, 5]]).validate())
    XCTAssertThrowsError(try triangle(uv2: [.zero, .zero]).validate())
    XCTAssertThrowsError(try triangle(uv2: [.zero, .zero, [.nan, 0]]).validate())
    XCTAssertThrowsError(try triangle(colors: [.one]).validate())
    XCTAssertThrowsError(try triangle(colors: [.one, .one, [-0.1, 0, 0]]).validate(), "less than no light")
    XCTAssertThrowsError(try triangle(colors: [.one, .one, [.infinity, 0, 0]]).validate())
  }

  func testCopiesOfAMeshKeepThem() throws {
    let mesh = try triangle(uv2: [.zero, .one, .zero], colors: [.zero, .one, .zero])
    let many = SceneMesh(mesh, copies: .grid(columns: 2, rows: 2, spacing: 1))
    XCTAssertEqual(many.uv2, mesh.uv2)
    XCTAssertEqual(many.colors, mesh.colors)
  }

  func testThePrograms() throws {
    // Half of the light as a display shows it, which is what a tint has.
    let tint = SIMD3<Float>(0.7354, 1, 0), painted = try material { ["baseColor": $0.painted(tint)] }
    XCTAssertTrue(painted.isPainted)
    XCTAssertFalse(painted.isSecond)
    XCTAssertEqual(painted.baseColor, tint, "what is seen without the colours")
    let program = try XCTUnwrap(painted.program()), step = try XCTUnwrap(program.steps.first { $0.code.x == 25 })
    XCTAssertLessThan(simd_distance(step.data, [0.5, 1, 0, 0]), 1e-4)
    XCTAssertEqual(try XCTUnwrap(program.steps.first { $0.code.x == 18 }).code.z, step.code.y, "what is stored is the register of the step")
    XCTAssertNil(SurfaceKey(painted), "for Metal it is one even colour")

    var g = SurfaceWriter()
    XCTAssertEqual(g.painted(), g.painted(), "one node for all that ask")
    XCTAssertNotEqual(g.painted(), g.painted([1, 0, 0]))

    let image = try image()
    for (lay, second) in [(PatternLay.mapped, true), (.mapped, false), (.sides, true), (.around, true)] {
      let material = try material { ["baseColor": $0.image(image, lay: lay, second: second), "roughness": $0.noise(scale: 9, detail: 2)] }
      let isSecond = lay == .mapped && second
      XCTAssertEqual(material.isSecond, isSecond, "\(lay) \(second)")
      let own = try XCTUnwrap(material.program(pictures: [image.id: 1])), metal = try XCTUnwrap(SurfaceKey(material)).program([image.id: 1])
      XCTAssertEqual(try XCTUnwrap(own.steps.first { $0.code.x == 22 }).code.w & 1024 != 0, isSecond, "\(lay) \(second)")
      XCTAssertEqual(try XCTUnwrap(metal.steps.first { $0.code.x == 22 }).code.w & 1024, 0)
    }
  }

  func testMetalDrawsTheTintAndTheFirstCoordinates() throws {
    let stage = try SurfaceStage(), image = try image()
    func picture(_ material: SceneMaterial, _ mesh: SceneMesh) throws -> Picture {
      var object = object(mesh, material)
      object.transform.scale = [2, 2, 2]
      object.transform.position = [-0.6, -0.6, 0]
      return try stage.picture(RenderScene(objects: [object], lights: [SceneLight(kind: .directional, direction: [0.5, 0.9, 0.6], intensity: 2.2)]))
    }
    let uv: [SIMD2<Float>] = [[0, 0], [1, 0], [0, 1]]
    let plain = try SceneMesh(positions: corners, uv: uv, indices: [0, 1, 2])
    let painted = try SceneMesh(positions: corners, uv: uv, indices: [0, 1, 2], uv2: [[5, 5], [6, 5], [5, 7]], colors: [[1, 0, 0], [0, 1, 0], [0, 0, 1]])
    let tint = SIMD3<Float>(0.8, 0.4, 0.2)
    let even = try picture(material { ["baseColor": $0.color(tint)] }, plain)
    XCTAssertEqual(try picture(material { ["baseColor": $0.painted(tint)] }, painted), even)
    XCTAssertNotEqual(try picture(material { ["baseColor": $0.painted()] }, painted), even)
    let first = try picture(material { ["baseColor": $0.image(image, lay: .mapped)] }, plain)
    XCTAssertEqual(try picture(material { ["baseColor": $0.image(image, lay: .mapped, second: true)] }, painted), first)
    XCTAssertNotEqual(first, even)
  }
}
