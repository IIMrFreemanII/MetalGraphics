import MetalGraphicsGeometry
import MetalGraphicsNodes
@testable import MetalGraphicsRendering
import simd
import XCTest

final class ObjectOperationsTests: XCTestCase {
  /// A box of triangles, as an imported mesh is.
  func lump() throws -> SceneObject {
    let made = PrimitiveMeshes(), span = made.spans[.cube]!
    var object = SceneObject(shape: .mesh, name: "Lump")
    object.mesh = try SceneMesh(positions: made.vertices[span].map { [$0.position.x, $0.position.y, $0.position.z] },
                                normals: made.vertices[span].map { [$0.normal.x, $0.normal.y, $0.normal.z] },
                                indices: span.map { UInt32($0) }, inner: made.innerSides(.cube))
    return object
  }

  func list(_ kinds: OperationKind...) throws -> GeometryGraph {
    var graph = GeometryGraph.list()
    for kind in kinds { try graph.insert(kind) }
    return graph
  }

  func testAMeshIsWorkedOnAndComesBack() throws {
    var object = try lump()
    let own = object.mesh
    try object.setOperations(list(.subdivide, .mirror))
    let result = try XCTUnwrap(object.workOut(GeometryCook()))
    XCTAssertEqual(result.steps["object"]?.faces, 6)
    XCTAssertEqual(result.steps["subdivide"]?.faces, 24)
    XCTAssertNotEqual(object.mesh, own)
    XCTAssertEqual(object.startMesh, own)
    var off = object
    var graph = object.operations!.graph
    for row in ["subdivide", "mirror"] { try graph.turn(row, on: false) }
    try off.setOperations(graph)
    XCTAssertNil(try off.workOut(GeometryCook()))
    XCTAssertEqual(off.mesh, own, "every step off is the object's own mesh, bit for bit")
    try off.setOperations(nil)
    XCTAssertEqual(off, try { var o = object; try o.setOperations(nil); return o }())
    object.bakeOperations()
    XCTAssertNil(object.operations)
    XCTAssertEqual(object.mesh?.indices.count, 24 * 6)
  }

  func testAnObjectShowsItselfUpToAStep() throws {
    var object = SceneObject(shape: .cube), graph = GeometryGraph.list()
    try graph.insert(.subdivide)
    let first = try graph.insert(.quads)
    try object.setOperations(graph)
    let result = try XCTUnwrap(object.workOut(GeometryCook(), at: "subdivide"))
    XCTAssertNil(result.steps[first])
    XCTAssertEqual(result.mesh.faceCount, 24)
    XCTAssertEqual(object.mesh?.indices.count, 24 * 6)
    XCTAssertEqual(object.operations?.graph, graph, "the list is what it was")
  }

  func testAnObjectThatIsOnlyACurve() throws {
    let cook = GeometryCook()
    var line = SceneObject(shape: .cube, name: "Line")
    var graph = GeometryGraph.list(from: .curve)
    try line.setOperations(graph)
    XCTAssertTrue(try XCTUnwrap(line.workOut(cook)).mesh.isCurve)
    XCTAssertEqual(line.shape, .cube)
    let first = try XCTUnwrap(line.operations?.curve)
    XCTAssertTrue(RenderScene(objects: [line]).hiddenByOperations.contains(line.id), "nothing to draw")
    XCTAssertEqual(try JSONDecoder().decode(SceneObject.self, from: JSONEncoder().encode(line)), line)
    var kept = line
    kept.bakeOperations()
    XCTAssertEqual(kept, line, "there is no mesh to keep")

    // Another object goes along it, or draws it along its own.
    var star = SceneObject(shape: .cube, name: "Star")
    try star.setOperations(.list(from: .curve))
    var sweep = GeometryGraph.list(from: .other)
    try sweep.set("other", "with", .text(line.id.uuidString))
    try sweep.insert(.sweep)
    try star.setOperations(sweep)
    try star.workOut(cook, among: [line, star])
    XCTAssertNil(star.operations?.curve)
    XCTAssertNotNil(star.mesh)
    let links = star.links(among: [line, star])
    try graph.set("curve", "closed", .flag(true))
    try line.setOperations(graph)
    try line.workOut(cook)
    XCTAssertNotEqual(line.operations?.curve, first)
    XCTAssertNotEqual(star.links(among: [line, star]), links, "who uses it has to be worked out again")

    let steps = graph
    graph = steps
    try graph.insert(.sweep)
    try line.setOperations(graph)
    try line.workOut(cook)
    XCTAssertNil(line.operations?.curve)
    XCTAssertFalse(RenderScene(objects: [line]).hiddenByOperations.contains(line.id))
    // One with a mesh of its own cannot use a curve as if it were a shape.
    try line.setOperations(steps)
    try line.workOut(cook)
    var block = SceneObject(shape: .cube, name: "Block"), cut = GeometryGraph.list()
    try cut.insert(.subtract)
    try cut.set("subtract", "with", .text(line.id.uuidString))
    try block.setOperations(cut)
    XCTAssertThrowsError(try block.workOut(cook, among: [line, block])) { XCTAssertTrue($0.localizedDescription.contains("only a curve"), $0.localizedDescription) }
  }

  func testAnotherStart() throws {
    var object = try lump()
    try object.setOperations(list(.subdivide))
    try object.workOut(GeometryCook())
    let small = object.mesh!.bounds.max.x
    object.setStart(try SceneMesh(positions: object.startMesh!.positions.map { $0 * 2 }, indices: object.startMesh!.indices, inner: object.startMesh!.inner))
    try object.workOut(GeometryCook())
    XCTAssertEqual(object.mesh!.bounds.max.x, small * 2, accuracy: 1e-6)
  }

  func testAnErrorLeavesTheObject() throws {
    var object = try lump()
    var graph = try list(.mirror)
    try graph.set("mirror", "at", .number(5))
    try object.setOperations(graph)
    let before = object
    XCTAssertThrowsError(try object.workOut(GeometryCook())) { XCTAssertEqual(($0 as? StepFault)?.node, "mirror") }
    XCTAssertEqual(object, before)
  }

  func testWhoCannotHaveThem() throws {
    var object = try lump()
    object.effect = .smoke
    XCTAssertEqual(object.refusesOperations, "An effect has no mesh to work on.")
    XCTAssertThrowsError(try object.setOperations(.list()))
    object.effect = nil
    object.mesh = try SceneMesh(positions: object.mesh!.positions, indices: object.mesh!.indices, copies: .points([.zero, .one]))
    XCTAssertEqual(object.refusesOperations, "Lump is one mesh shown many times. Bake it first.")
    var arm = SceneObject(shape: .mesh, name: "Arm")
    var instance = GeneratorInstance(GeneratorDefinition(source: "", geometry: .arm()))
    instance.driven = true
    arm.generator = instance
    XCTAssertEqual(arm.refusesOperations, "Arm moves by joints. Bake it first.")
    var played = try lump()
    played.clip = try AnimationClip(played, fps: 30, first: 0)
    XCTAssertEqual(played.refusesOperations, "\(played.name) is played from a track. Freeze the track first.")
    XCTAssertThrowsError(try played.setOperations(list(.subdivide)))
  }

  func testFilesKeepThem() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("operations.rscene")
    defer { try? FileManager.default.removeItem(at: url) }
    var object = try lump()
    var scene = RenderScene(objects: [object], lights: [], shadowsEnabled: true)
    try scene.save(to: url)
    let plain = try String(contentsOf: url, encoding: .utf8)
    XCTAssertFalse(plain.contains("operations"))
    XCTAssertTrue(plain.contains("\"version\" : 3"), "without operations a file is what it was")
    try object.setOperations(list(.subdivide))
    try object.workOut(GeometryCook())
    scene.objects = [object]
    try scene.save(to: url)
    let back = try RenderScene.load(from: url)
    XCTAssertEqual(back, scene)
    XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("\"version\" : 7"))
    var again = back.objects[0]
    try again.workOut(GeometryCook())
    XCTAssertEqual(again.mesh!.positions, object.mesh!.positions)
    XCTAssertEqual(again.mesh!.normals, object.mesh!.normals)
    XCTAssertEqual(again.mesh!.indices, object.mesh!.indices)
  }

  func testARecipesNamesGoAlong() throws {
    let geometry = Geometry.organic(), model = try geometry.buildModel(), mesh = PolyMesh(model)
    try mesh.check()
    XCTAssertEqual(mesh.faceCount, model.surface.primitives.count)
    for name in model.data.scalars.keys { XCTAssertEqual(mesh.columns[name]?.domain, .point) }
    for name in model.data.groups.keys { XCTAssertNotNil(mesh.groups[name]) }
    XCTAssertEqual(Set(mesh.pointIDs).subtracting(model.data.pointIDs), [])
    // Split along its creases and whole again.
    var cube = try SurfaceModel(PolygonSurface(points: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]],
      primitives: [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [0, 4, 7, 3]]))
    cube = try cube.creased(30)
    XCTAssertEqual(cube.surface.points.count, 24)
    let whole = PolyMesh(cube)
    XCTAssertEqual(whole.pointCount, 8)
    XCTAssertTrue(PolyTopology(whole).isClosed)
    XCTAssertEqual(whole.columns[PolyMesh.hard]?.values, Array(repeating: 1, count: 12))
  }

  /// A cube, a pin through its side, and a step of the cube that names the pin.
  private func pair(_ kind: OperationKind = .subtract) throws -> [SceneObject] {
    var cube = SceneObject(shape: .cube, name: "Cube"), pin = SceneObject(shape: .cube, name: "Pin")
    pin.transform = SceneTransform(position: [0.5, 0, 0], scale: [0.5, 0.5, 0.5])
    var graph = GeometryGraph.list()
    let step = try graph.insert(kind)
    try graph.set(step, "with", .text(pin.id.uuidString))
    try cube.setOperations(graph)
    return [cube, pin]
  }

  func testAStepUsesAnotherObjectWhereItIs() throws {
    var scene = try pair()
    let cook = GeometryCook()
    XCTAssertEqual(try XCTUnwrap(scene[0].workOut(cook, among: scene)).mesh.volume, 1 - 0.5 * 0.5 * 0.25, accuracy: 1e-6)
    let links = scene[0].links(among: scene)
    XCTAssertNotNil(links)
    // Both moved together: nothing to work out.
    for i in 0..<2 { scene[i].transform.position += [0, 2, 0] }
    XCTAssertEqual(scene[0].links(among: scene), links)
    scene[1].transform.position.x = 0.25
    XCTAssertNotEqual(scene[0].links(among: scene), links)
    XCTAssertEqual(try scene[0].result(cook, among: scene).mesh.volume, 1 - 0.125, accuracy: 1e-6)
    // Mirrored, turned and larger is still a solid.
    scene[1].transform = SceneTransform(position: [0.3, 2.1, 0], rotation: [10, 20, 30], scale: [-0.4, 0.5, 0.6])
    scene[0].transform.scale = [2, 1, 1]
    let result = try scene[0].result(cook, among: scene).mesh
    XCTAssertTrue(PolyTopology(result).isClosed)
    XCTAssertLessThan(result.volume, 1)
    XCTAssertGreaterThan(result.volume, 0.8)
    // Its own steps count.
    let before = scene[0].links(among: scene)
    try scene[1].setOperations(list(.subdivide))
    try scene[1].workOut(cook, among: scene)
    XCTAssertNotEqual(scene[0].links(among: scene), before)
  }

  func testWhatIsUsedUpIsHidden() throws {
    var scene = RenderScene.starter
    scene.objects = try pair()
    XCTAssertEqual(scene.hiddenByOperations, [scene.objects[1].id])
    XCTAssertEqual(scene.objects[0].usedObjects, [scene.objects[1].id])
    var graph = scene.objects[0].operations!.graph
    try graph.set("subtract", "hide", .flag(false))
    try scene.objects[0].setOperations(graph)
    XCTAssertEqual(scene.hiddenByOperations, [])
    try graph.set("subtract", "hide", .flag(true))
    try graph.turn("subtract", on: false)
    try scene.objects[0].setOperations(graph)
    XCTAssertEqual(scene.hiddenByOperations, [])
  }

  func testWhatCannotBeUsed() throws {
    var scene = try pair()
    func message(_ body: () throws -> Void) -> String {
      do { try body() } catch { return (error as? StepFault)?.fault.message ?? "\(error)" }
      return "no error"
    }
    XCTAssertEqual(message { _ = try scene[0].result(GeometryCook(), among: [scene[0]]) }, "The other object is gone. Choose another one.")
    var graph = GeometryGraph.list()
    let step = try graph.insert(.union)
    try graph.set(step, "with", .text(scene[0].id.uuidString))
    try scene[1].setOperations(graph)
    XCTAssertTrue(scene[0].needs(scene[0].id, among: scene))
    // The pin cannot be made: what is shown of it is used.
    XCTAssertEqual(try scene[0].result(GeometryCook(), among: scene).mesh.volume, 1 - 0.5 * 0.5 * 0.25, accuracy: 1e-6)
    try graph.set(step, "with", .text(scene[1].id.uuidString))
    try scene[1].setOperations(graph)
    XCTAssertEqual(message { _ = try scene[1].result(GeometryCook(), among: scene) }, "Pin cannot use itself.")
  }
}
