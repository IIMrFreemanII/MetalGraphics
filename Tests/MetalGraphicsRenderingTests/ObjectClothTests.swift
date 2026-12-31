import MetalGraphicsGeometry
import MetalGraphicsNodes
import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Objects that are cloth: what is drawn of them, by what they are held, and what a scene keeps of them.
final class ObjectClothTests: XCTestCase {
  typealias V = SIMD3<Float>
  private let scales: [V] = [.one, [0.8, 0.8, 0.8], [1.5, 0.7, 1.1], [-1, 1, 1], [1.2, -0.8, 1]]

  /// An object in even triangles, as cloth.
  private func cloth(_ shape: SceneShape = .plane, _ transform: SceneTransform = .init(), edge: Double = 0.05, _ more: (inout RigidCloth) -> Void = { _ in }) throws -> SceneObject {
    var object = SceneObject(shape: shape, transform: transform)
    object.name = "Sheet"
    var graph = GeometryGraph.list(from: .object)
    let step = try graph.insert(.triangles)
    try graph.set(step, "edge", .number(edge))
    try object.setOperations(graph)
    try object.workOut()
    var settings = RigidSettings(mass: 1), cloth = RigidCloth()
    more(&cloth)
    settings.cloth = cloth
    object.physics = settings
    return object
  }
  /// Where all points of an object are in the world, which way they look, and its triangles.
  private func points(_ object: SceneObject) throws -> (at: [V], normals: [V], indices: [UInt32]) {
    var object = object
    try object.freezeDeformation()
    let mesh = try XCTUnwrap(object.mesh), m = object.transform.matrix, up = m.inverse.transpose
    return (mesh.positions.map { let q = m * SIMD4($0, 1); return [q.x, q.y, q.z] }, mesh.normals.map { let q = up * SIMD4($0, 0); return normalize([q.x, q.y, q.z]) }, mesh.indices)
  }

  /// Where nothing has moved yet it lies as the object does, however that stands and whatever its size is, with a front, a back and a wall around, half of its thickness to either side, and four
  /// triangles where the object has one.
  func testAtTheBeginningItIsTheObject() throws {
    for scale in scales {
      let object = try cloth(.plane, .init(position: [0.3, 1, -0.2], rotation: [20, 35, -10], scale: scale), edge: 0.1) { $0.fabric.thickness = 0.01 }
      let made = try ObjectCloth(object), before = try points(object)
      var shown = object
      made.show(on: &shown, made.places(of: object))
      let now = try points(shown), topology = PolyTopology(try object.result(among: []).mesh), rim = topology.faces.count { $0 == 1 }
      XCTAssertEqual(now.indices.count, 2 * 4 * before.indices.count + 3 * 2 * 2 * rim)
      XCTAssertEqual(now.at.count, 2 * (before.at.count + topology.edges.count) + 2 * 2 * rim)
      for i in before.at.indices {
        XCTAssertLessThan(distance(now.at[i], before.at[i] + 0.005 * before.normals[i]), 1e-5, "\(scale)")
        XCTAssertLessThan(distance(now.normals[i], before.normals[i]), 1e-3)
      }
      // Every triangle looks out, of a mirrored object the other way round.
      let side: Float = scale.x * scale.y * scale.z < 0 ? -1 : 1
      for t in stride(from: 0, to: now.indices.count, by: 3) {
        let v = (0..<3).map { Int(now.indices[t + $0]) }, n = normalize(cross(now.at[v[1]] - now.at[v[0]], now.at[v[2]] - now.at[v[0]])) * side
        for i in v { XCTAssertGreaterThan(dot(n, now.normals[i]), 0.5, "\(scale)") }
      }
    }
  }
  /// Triangles are asked for in the object's own measure, and are as large and as even in the scene as was wanted, also where the object is stretched. Then its steps count as other ones.
  func testTrianglesOfASizeInMetres() throws {
    for (shape, scale) in [(SceneShape.plane, V(2, 1, 1.2)), (.plane, [0.3, 1, 2]), (.plane, [3, 3, 3]), (.cube, [1, 0.4, 2]), (.sphere, [0.5, -0.5, 0.5])] {
      let rough = try cloth(shape, .init(rotation: [10, 20, 30], scale: scale), edge: 0.1), size = try ObjectCloth(rough).size, wanted: Float = 0.06
      let fine = try cloth(shape, .init(rotation: [10, 20, 30], scale: scale), edge: Double(wanted / size)), grain = try ObjectCloth(fine).grain
      print("MEASURED \(shape) \(scale): one of its units shows \(size) m, sides of \(grain.side) m for \(wanted) m, \(grain.points) points")
      XCTAssertEqual(grain.side, wanted, accuracy: 0.08 * wanted, "\(shape) \(scale)")
      XCTAssertFalse(grain.isUneven, "\(shape) \(scale)")
    }
    var sheet = try cloth(.plane, .init(scale: [1, 1, 2]))
    let word = try XCTUnwrap(sheet.links(among: [sheet]))
    sheet.transform = .init(position: [1, 2, 3], rotation: [0, 90, 0], scale: [2, 2, 4])
    XCTAssertEqual(sheet.links(among: [sheet]), word)
    sheet.transform.scale = [1, 1, 1]
    XCTAssertNotEqual(sheet.links(among: [sheet]), word)
    XCTAssertNotNil(sheet.links(among: [sheet]), "Else nobody would see that it is no longer stretched.")
    try sheet.changeOperations { try $0.graph.turn(XCTUnwrap($0.graph.rows.last).id, on: false) }
    XCTAssertNil(sheet.links(among: [sheet]))
  }
  /// What is closed gets no thickness, and a mesh of one's own is drawn with all that belongs to its points.
  func testAThingThatIsClosedKeepsItsSurface() throws {
    let cube = try cloth(.cube, edge: 0.2), made = try ObjectCloth(cube)
    var shown = cube
    made.show(on: &shown, made.places(of: cube))
    let old = try XCTUnwrap(cube.mesh), new = try XCTUnwrap(shown.mesh)
    XCTAssertEqual(Array(new.positions.prefix(old.positions.count)), old.positions)
    XCTAssertEqual(new.indices.count, 4 * old.indices.count)
    XCTAssertFalse(made.grain.isUneven)

    // Two squares that share the places of their middle line, but none of their vertices there.
    let at: [V] = [[0, 0, 0], [0, 0, 1], [1, 0, 1], [1, 0, 0], [1, 0, 0], [1, 0, 1], [2, 0, 1], [2, 0, 0]], uv = at.map { SIMD2($0.x / 2, $0.z) }
    var own = SceneObject(shape: .mesh)
    own.mesh = try SceneMesh(positions: at, uv: uv, indices: [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7], uv2: uv.map { $0 * 3 }, colors: at.map { $0 / 2 })
    own.physics = RigidSettings(mass: 1)
    own.physics?.cloth = RigidCloth()
    let joined = try ObjectCloth(own), body = joined.body(of: own)
    XCTAssertEqual(body.points.count, 6)
    XCTAssertEqual(body.triangles.count, 4)
    joined.show(on: &own, body.points)
    let mesh = try XCTUnwrap(own.mesh)
    // 8 of its own and 10 between them, that many again behind, and for the wall those on its rim, front and back: its 8 and 6 between them.
    XCTAssertEqual(mesh.positions.count, 2 * (8 + 10) + 2 * (8 + 6))
    XCTAssertEqual(mesh.uv2.count, mesh.positions.count)
    for (p, color) in zip(mesh.positions, mesh.colors) { XCTAssertEqual(color.x, p.x / 2, accuracy: 1e-6) }
  }
  /// Hung over a rod it shows folds that light falls on as it should: every normal of what is shown is that of the triangles around.
  func testItIsShownWhereItsPointsAre() throws {
    let object = try cloth(.plane, .init(position: [0, 2, 0], rotation: [0, 20, 0], scale: [2, 1, 1]), edge: 0.04), made = try ObjectCloth(object), flat = made.places(of: object)
    let middle = V(0, 2, 0), bent = flat.map { p -> V in
      let a = (p.x - middle.x) / 0.4
      return abs(a) < .pi / 2 ? [0.4 * sin(a), 2 + 0.4 * (cos(a) - 1), p.z] : [a < 0 ? -0.4 : 0.4, 2 - 0.4 - 0.4 * (abs(a) - .pi / 2), p.z]
    }
    var shown = object
    made.show(on: &shown, bent)
    let now = try points(shown)
    var least: Float = 1
    for t in stride(from: 0, to: now.indices.count, by: 3) {
      let v = (0..<3).map { Int(now.indices[t + $0]) }, n = normalize(cross(now.at[v[1]] - now.at[v[0]], now.at[v[2]] - now.at[v[0]]))
      for i in v { least = min(least, dot(n, now.normals[i])) }
    }
    // At its four corners the wall around it goes in two ways, and light falls on it half way between them.
    XCTAssertGreaterThan(least, 0.69)
  }

  // MARK: What holds it

  func testItIsHeldByItsSidesAndCorners() throws {
    // A curtain, a metre high and two wide.
    let object = try cloth(.plane, .init(position: [0, 1, 0], rotation: [90, 0, 0], scale: [2, 1, 1])), made = try ObjectCloth(object), x = made.places(of: object)
    func held(_ name: String) throws -> [V] { try made.points(of: .init(name), on: object) { _, _ in [] }.map { x[$0] } }
    let high = x.map(\.y).max()!, wide = x.map(\.x).max()!
    let top = try held("top"), left = try held("left")
    XCTAssertGreaterThan(top.count, 15)
    XCTAssertTrue(top.allSatisfy { abs($0.y - high) < 1e-4 })
    XCTAssertTrue(left.allSatisfy { abs($0.x + wide) < 1e-4 })
    XCTAssertEqual(try held("corners").count, 4)
    let ends = try held("top corners")
    XCTAssertEqual(ends.count, 2)
    XCTAssertTrue(ends.allSatisfy { abs($0.y - high) < 1e-4 })
    XCTAssertEqual(try held("rim").count, top.count + left.count + (try held("right").count) + (try held("bottom").count) - 4)
    XCTAssertEqual(try made.points(of: .init("near", within: 0.3), on: object) { at, within in at.indices.filter { at[$0].x > wide - within } }.map { x[$0] }.allSatisfy { $0.x > wide - 0.3 }, true)
    // Turned on its side its top is another one.
    var turned = object
    turned.transform.rotation = [90, 0, 90]
    let there = made.places(of: turned), side = try made.points(of: .init("top"), on: turned) { _, _ in [] }.map { x[$0] }
    XCTAssertEqual(there.map(\.y).max()!, 2, accuracy: 1e-4)
    XCTAssertTrue(side.allSatisfy { abs(abs($0.x) - wide) < 1e-4 })

    func said(_ name: String, _ object: SceneObject, _ made: ObjectCloth) -> String? {
      do { _ = try made.points(of: .init(name), on: object) { _, _ in [] }; return nil } catch { return error.localizedDescription }
    }
    XCTAssertEqual(said("front", object, made)?.contains("lies across"), true)
    XCTAssertEqual(said("hem", object, made)?.contains("no group “hem”"), true)
    let cube = try cloth(.cube, edge: 0.2)
    XCTAssertEqual(said("rim", cube, try ObjectCloth(cube))?.contains("closed"), true)
    XCTAssertEqual(said("corners", cube, try ObjectCloth(cube))?.contains("closed"), true)
  }
  /// A group that an operation has made, as points that somebody picked are.
  func testItIsHeldByAGroup() throws {
    var object = try cloth()
    var graph = try XCTUnwrap(object.operations).graph
    let step = try graph.add(.group)
    try graph.rename(step, "hem")
    try graph.set(step, "rule", .text("inside"))
    try graph.set(step, "of", .text("points"))
    try graph.set(step, "center", .vector([0.5, 0, 0]))
    try graph.set(step, "size", .vector([0.2, 1, 1]))
    try object.setOperations(graph)
    try object.workOut()
    let made = try ObjectCloth(object), x = made.places(of: object), held = try made.points(of: .init("hem"), on: object) { _, _ in [] }
    XCTAssertGreaterThan(held.count, 10)
    XCTAssertTrue(held.allSatisfy { x[$0].x > 0.39 })
  }

  // MARK: As a body, and in a scene

  func testItIsTheBodyThatItsSettingsSay() throws {
    var object = try cloth(.plane, .init(position: [0, 1, 0], rotation: [0, 90, 0])) { cloth in
      cloth.fabric = .wool
      cloth.settles = 1.5
    }
    object.physics?.velocity = [1, 0, 0]
    object.physics?.angular = [0, 2, 0]
    object.physics?.group = 4
    object.physics?.mask = 7
    let made = try ObjectCloth(object), body = made.body(of: object, pins: [ClothPin(3)])
    XCTAssertEqual(body.settings, .wool)
    XCTAssertEqual(body.settles, 180)
    XCTAssertEqual([body.group, body.mask], [4, 7])
    XCTAssertEqual(body.pins, [ClothPin(3)])
    XCTAssertLessThan(distance(body.threads, [0, 0, -1]), 1e-6)
    let speeds = try XCTUnwrap(body.speeds), middle = body.points.reduce(V.zero, +) / Float(body.points.count)
    for (x, v) in zip(body.points, speeds) { XCTAssertLessThan(distance(v, [1 + 2 * (x.z - middle.z), 0, -2 * (x.x - middle.x)]), 0.02) }
    // It goes among the others as it is.
    let world = try BodyWorld([], cloths: [body])
    _ = try world.evaluate(at: 30)
    XCTAssertLessThan(try world.points(of: 0, at: 30).map(\.y).min()!, 0.9)
  }
  func testWhatIsNoClothSaysWhy() throws {
    var line = SceneObject(shape: .cube)
    line.name = "Line"
    try line.setOperations(GeometryGraph.list(from: .curve))
    XCTAssertThrowsError(try ObjectCloth(line)) { XCTAssertEqual($0.localizedDescription, "Line is a curve, and cloth needs a surface.") }
    var flat = try cloth()
    flat.transform.scale = [1, 0, 1]
    XCTAssertThrowsError(try ObjectCloth(flat)) { XCTAssertEqual($0.localizedDescription, "Sheet is flat: one of its scales is 0.") }
    // One quad is too coarse to fold.
    XCTAssertTrue(try ObjectCloth(SceneObject(shape: .plane)).grain.isCoarse)
    XCTAssertFalse(try ObjectCloth(cloth(edge: 0.03)).grain.isCoarse)
  }
  func testASceneKeepsIt() throws {
    var scene = RenderScene(), pole = SceneObject(shape: .cube)
    pole.physics = RigidSettings(mass: 0)
    let flag = try cloth(.plane) { cloth in
      cloth.fabric = .silk
      cloth.fabric.wind = [3, 0, 1]
      cloth.pins = [.init("left", to: pole.id), .init("near", to: pole.id, within: 0.1), .init("top corners")]
      cloth.settles = 2
    }
    scene.objects = [pole, flag]
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try scene.save(to: url)
    let text = try String(contentsOf: url, encoding: .utf8), again = try RenderScene.load(from: url)
    XCTAssertTrue(text.replacingOccurrences(of: " ", with: "").contains("\"version\":23"))
    XCTAssertEqual(again.objects[1].physics?.cloth, flag.physics?.cloth)
    XCTAssertEqual(again.objects[1].physics?.cloth?.fabric.name, "silk")
    // What a scene without cloth is saved as stays as it was.
    scene.objects = [pole]
    try scene.save(to: url)
    XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: " ", with: "").contains("\"version\":23"))

    func refused(_ change: (inout SceneObject) -> Void) -> Bool {
      var other = flag
      change(&other)
      scene.objects = [pole, other]
      do { try scene.validate(); return false } catch { return true }
    }
    XCTAssertFalse(refused { _ in })
    XCTAssertTrue(refused { $0.physics?.cloth?.pins = [.init("top", to: UUID())] })
    XCTAssertTrue(refused { $0.physics?.cloth?.pins = [.init("top", to: flag.id)] })
    XCTAssertTrue(refused { $0.physics?.cloth?.pins = [.init("")] })
    XCTAssertTrue(refused { $0.physics?.cloth?.settles = 61 })
    XCTAssertTrue(refused { $0.physics?.cloth?.fabric.weight = 0 })
    XCTAssertTrue(refused { $0.physics?.rope = RigidRope() })
    XCTAssertTrue(refused { $0.physics?.mass = 0 })
  }
  /// A fabric is known by its numbers, whatever the wind is.
  func testFabricsHaveNames() throws {
    XCTAssertEqual(ClothSettings.ready.map(\.fabric.name), ClothSettings.ready.map { Optional($0.name) })
    var own = ClothSettings.denim
    own.wind = [1, 2, 3]
    XCTAssertEqual(own.name, "denim")
    own.weight = 0.5
    XCTAssertNil(own.name)
    XCTAssertTrue(ClothSettings.ready.allSatisfy(\.fabric.isValid))
  }
}
