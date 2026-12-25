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
}
