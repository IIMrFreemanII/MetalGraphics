import Foundation
@testable import MetalGraphicsRendering
import XCTest

/// Scenes that are written in pieces: what stands for shapes, and that they are found again.
final class SceneShapesTests: XCTestCase {
  private func coders(_ shapes: SceneShapes) -> (JSONEncoder, JSONDecoder) {
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    encoder.userInfo[SceneShapes.key] = shapes
    decoder.userInfo[SceneShapes.key] = shapes
    return (encoder, decoder)
  }
  private func mesh(_ side: Float) throws -> SceneMesh {
    try SceneMesh(positions: (0..<3000).map { [side * Float($0 % 60), Float($0 / 60), 0] }, indices: (0..<2900).flatMap { [UInt32($0), UInt32($0 + 1), UInt32($0 + 61)] })
  }

  func testAMeshGoesByItsNumber() throws {
    let shapes = SceneShapes(), (encoder, decoder) = coders(shapes)
    var object = SceneObject(shape: .mesh, name: "Imported")
    object.mesh = try mesh(1)
    let data = try encoder.encode(object)
    XCTAssertLessThan(data.count, 1000)
    XCTAssertEqual(shapes.usedMeshes, [object.mesh!.id])
    XCTAssertEqual(try decoder.decode(SceneObject.self, from: data), object)
    XCTAssertEqual(shapes.missing, [])

    // Under its number there may be another one, that was made there.
    let made = try mesh(1)
    shapes.meshes = [object.mesh!.id: made]
    XCTAssertEqual(try decoder.decode(SceneObject.self, from: data).mesh?.id, made.id)

    // Without it the object is there all the same, and it is known what it lacks.
    shapes.meshes = [:]
    let bare = try decoder.decode(SceneObject.self, from: data)
    XCTAssertEqual(bare.mesh, SceneShapes.standIn)
    XCTAssertEqual(shapes.missing, [object.mesh!.id])

    // As a file has it, nothing is another.
    XCTAssertEqual(try JSONDecoder().decode(SceneObject.self, from: JSONEncoder().encode(object)), object)
  }

  func testAnAssemblyGoesByItsNumberAndItsAttachmentsByTheirs() throws {
    let recipe = Assembly("Stand") {
      Joint("base")
      RigControl("Turn", 0, in: -90...90)
      Socket("Top", on: "base", at: [0, 1, 0])
      Prototype("rod", Geometry { Extrude(.circle(radius: 0.1), height: 1) })
      Part("Rod", .mesh("rod"), on: "base", at: [0, 0.5, 0])
    }
    let definition = try AssemblyDefinition(source: "the recipe", recipe: recipe), held = try mesh(0.01)
    var object = SceneObject(shape: .cube, name: "Stand")
    object.assembly = try AssemblyInstance(definition, overrides: ["Turn": 30], attachments: ["Top": SocketMesh(mesh: held, material: SceneMaterial())], keys: ["Turn": []])
    let shapes = SceneShapes(), (encoder, decoder) = coders(shapes)
    let data = try encoder.encode(object)
    XCTAssertLessThan(data.count, 2000)
    XCTAssertEqual(shapes.usedMeshes, [held.id])
    let number = try XCTUnwrap(shapes.usedAssemblies.first)
    XCTAssertEqual(number, shapes.number(of: definition), "it keeps its number")
    let again = try decoder.decode(SceneObject.self, from: data)
    XCTAssertEqual(again, object)
    XCTAssertTrue(again.assembly?.definition === definition)

    // A changed recipe keeps its id, and is another one all the same.
    let next = try AssemblyDefinition(updating: definition, source: "the recipe, changed", recipe: recipe)
    XCTAssertEqual(next.id, definition.id)
    XCTAssertNotEqual(shapes.number(of: next), number)

    shapes.set(nil, for: number)
    XCTAssertThrowsError(try decoder.decode(SceneObject.self, from: data))
    // Made again elsewhere, with one of its shapes from here.
    let rod = try XCTUnwrap(definition.meshes["rod"]), made = try AssemblyDefinition(source: "the recipe", recipe: recipe)
    let other = try AssemblyDefinition(made, with: ["rod": rod])
    XCTAssertNotEqual(made.meshes["rod"]?.id, rod.id)
    XCTAssertEqual(other.meshes["rod"]?.id, rod.id)
    shapes.set(other, for: number)
    XCTAssertTrue(try decoder.decode(SceneObject.self, from: data).assembly?.definition === other)

    XCTAssertEqual(try JSONDecoder().decode(SceneObject.self, from: JSONEncoder().encode(object)), object, "as a file has it")
  }

  // MARK: Digests

  /// The same mesh, `id` and all, but for what `change` does to it as a file has it.
  private func changed(_ mesh: SceneMesh, _ change: (inout [String: Any]) -> Void) throws -> SceneMesh {
    var file = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(mesh)) as? [String: Any])
    change(&file)
    return try JSONDecoder().decode(SceneMesh.self, from: JSONSerialization.data(withJSONObject: file))
  }

  func testADigestIsThatOfTheSameSceneOnly() throws {
    let sail = PolygonSurface(points: [[0, 0, 0], [0.4, 0, 0], [0.4, 0.3, 0], [0, 0.3, 0], [0.2, 0.5, 0]], primitives: [[0, 1, 2, 3], [3, 2, 4]])
    func recipe(_ sail: PolygonSurface) -> Assembly {
      Assembly("Stand") {
        Joint("base")
        RigControl("Turn", 0, in: -90...90)
        Socket("Top", on: "base", at: [0, 1, 0])
        Prototype("rod", Geometry { Extrude(.circle(radius: 0.1), height: 1) })
        Prototype("sail", Geometry(surface: sail))
        Part("Rod", .mesh("rod"), on: "base", at: [0, 0.5, 0])
        Part("Sail", .mesh("sail"), on: "base", at: [0, 0.5, 0])
      }
    }
    let definition = try AssemblyDefinition(source: "the recipe", recipe: recipe(sail)), held = try self.mesh(0.01)
    var stand = SceneObject(shape: .cube, name: "Stand")
    stand.assembly = try AssemblyInstance(definition, attachments: ["Top": SocketMesh(mesh: held, material: SceneMaterial())])
    var imported = SceneObject(shape: .mesh, name: "Imported")
    // Zero with a minus is another number than zero, and stays one in a file.
    let points: [SIMD3<Float>] = [[-0.0, 0, 0], [0.1, 0, 0], [0, 1 / 3, 0], [1e-20, 7, 5]]
    imported.mesh = try SceneMesh(
      positions: points, indices: [0, 1, 2, 1, 3, 2], copies: .points([.zero, [0, 2, 0]]), inner: [1, 0], uv2: [[0, 0], [1, 0], [0, 1], [0.1, 0.7]], colors: [.one, .zero, [0.2, 0.4, 0.9], .one])
    imported.material.baseMap = try SceneImage(width: 1, height: 1, pixels: Data([1, 2, 3, 25, 4, 5, 6, 7]))
    let scene = RenderScene(objects: [stand, imported], lights: [SceneLight(kind: .directional, direction: [1, 0.3, 0.4], intensity: 1)], shadowsEnabled: true), digest = try scene.digest()
    XCTAssertEqual(digest.count, 32)
    XCTAssertEqual(try scene.digest(), digest)

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).rscene")
    defer { try? FileManager.default.removeItem(at: url) }
    try scene.save(to: url)
    let opened = try RenderScene.load(from: url)
    XCTAssertEqual(opened, scene)
    XCTAssertEqual(try opened.digest(), digest)

    // Another stand is made of the same recipe, or of one that was read by itself: that changes nothing of the first.
    var second = stand, both = scene
    second.id = UUID()
    both.objects.append(second)
    let shared = try both.digest()
    second.assembly = try AssemblyInstance(JSONDecoder().decode(AssemblyDefinition.self, from: JSONEncoder().encode(definition)), attachments: ["Top": SocketMesh(mesh: held, material: SceneMaterial())])
    both.objects[2] = second
    XCTAssertEqual(try both.digest(), shared)

    var seen = [digest: "the scene", shared: "with another stand"]
    func check(_ what: String, _ change: (inout RenderScene) throws -> Void) throws {
      var other = scene
      try change(&other)
      let found = try other.digest()
      XCTAssertNil(seen[found], "\(what) is the same as \(seen[found] ?? "")")
      seen[found] = what
    }
    func shape(_ what: String, _ change: @escaping (inout [String: Any]) -> Void) throws {
      try check(what) { $0.objects[1].mesh = try changed($0.objects[1].mesh!, change) }
    }
    try shape("a point") { $0["positions"] = [[0.001, 0, 0], [0.1, 0, 0], [0, 1.0 / 3, 0], [0, 7, 5]] }
    try shape("a normal") { $0["normals"] = [[Float]](repeating: [0, 1, 0], count: 4) }
    try shape("a coordinate") { $0["uv"] = [[0, 0], [0, 0], [0.5, 0], [0, 0]] }
    try shape("a corner") { $0["indices"] = [0, 1, 2, 1, 3, 0] }
    try shape("a side") { $0["inner"] = Data([1, 1]).base64EncodedString() }
    try shape("without a second set of coordinates") { $0["uv2"] = nil }
    try shape("without colours") { $0["colors"] = nil }
    try shape("without copies") { $0["copies"] = nil }
    try check("a name") { $0.objects[1].name = "Another" }
    try check("a lamp") { $0.lights[0].intensity *= 2 }
    try check("a picture") { $0.objects[1].material.baseMap = SceneImage(id: $0.objects[1].material.baseMap!.id, width: 1, height: 1, pixels: Data([1, 2, 3, 25, 4, 5, 7, 7])) }
    try check("a control") { $0.objects[0].assembly = try AssemblyInstance(definition, overrides: ["Turn": 30], attachments: stand.assembly!.attachments) }
    try check("a recipe") { $0.objects[0].assembly = try AssemblyInstance(AssemblyDefinition(updating: definition, source: "the recipe, changed", recipe: recipe(sail)), attachments: stand.assembly!.attachments) }
    for (what, points, primitives) in [("a point of its surface", sail.points.dropLast() + [[0.21, 0.5, 0]], sail.primitives), ("a face of it", sail.points, [[0, 1, 2, 3], [2, 4, 3]])] {
      try check(what) {
        // The parts are as before, so only the recipe says it.
        let next = try AssemblyDefinition(updating: definition, source: "the recipe", recipe: recipe(PolygonSurface(points: points, primitives: primitives)))
        $0.objects[0].assembly = try AssemblyInstance(AssemblyDefinition(next, with: definition.meshes), attachments: stand.assembly!.attachments)
      }
    }
    try check("a part's shape") {
      let rod = try self.changed(definition.meshes["rod"]!) { file in file["uv"] = ((file["uv"] as? [Any]) ?? []).map { _ in [0.25, 0.75] } }
      $0.objects[0].assembly = try AssemblyInstance(AssemblyDefinition(definition, with: ["rod": rod]), attachments: stand.assembly!.attachments)
    }
    try check("what is held") {
      let other = try self.changed(held) { file in file["normals"] = ((file["normals"] as? [Any]) ?? []).map { _ in [0, 1, 0] } }
      $0.objects[0].assembly = try AssemblyInstance(definition, attachments: ["Top": SocketMesh(mesh: other, material: SceneMaterial())])
    }
    XCTAssertEqual(seen.count, 19)
  }
}
