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
}
