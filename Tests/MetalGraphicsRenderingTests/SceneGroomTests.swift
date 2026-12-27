import Metal
import MetalGraphicsHair
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Hair as an object of a scene: how it is kept, where it grows on a body, and that it goes along with one.
final class SceneGroomTests: XCTestCase {
  static let device = MTLCreateSystemDefaultDevice()
  static let room = Result { try GroomRoom(on: XCTUnwrap(device)) }

  /// A person as Add makes one, with some of the numbers of its recipe changed.
  static func person(_ change: [String: Double] = [:]) throws -> SceneObject {
    var (g, _) = try CrowdTrack.character.get()
    g.secondary = SecondaryControls(.portrait)
    g.overrides.merge(change) { $1 }
    var object = SceneObject(shape: .mesh, name: "Studio Human")
    object.mesh = try g.definition.geometry.mesh(overrides: g.overrides)
    object.generator = g
    return object
  }
  /// A hairline around the head of the recipe with nothing set, and long hair inside it.
  static func graph(hairs: Double = 20_000, length: Double = 45) throws -> GroomGraph {
    var graph = GroomGraph.standard
    let half: [SIMD3<Double>] = [[0, 0.088, 0.13], [0.085, 0.06, 0.09], [0.112, -0.02, 0.042], [0.114, 0.008, -0.03], [0.07, -0.085, -0.085], [0, -0.097, -0.105]]
    let line = half + half[1..<5].reversed().map { $0 * [-1, 1, 1] }
    let curves = GroomNode(id: "hairline", kind: .curves, settings: ["points": .numbers(line.flatMap { [$0.x, 1.729 + $0.y, $0.z] }), "closed": .flag(true)])
    graph = GroomGraph(nodes: graph.nodes + [curves], wires: graph.wires)
    try graph.connect(.init("hairline", "curves"), .init("scalp", "line"))
    try graph.set("hair", "count", .number(hairs))
    try graph.set("length", "length", .number(length))
    return graph
  }
  private func points(_ strands: HairStrands) throws -> (all: [SIMD4<Float>], stride: Int) {
    let device = try XCTUnwrap(Self.device), from = try strands.buffer(on: device)
    let shared = try XCTUnwrap(device.makeBuffer(length: from.length, options: .storageModeShared))
    let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer()), copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: from, sourceOffset: 0, to: shared, destinationOffset: 0, size: from.length)
    copy.endEncoding(); command.commit(); command.waitUntilCompleted()
    return (Array(UnsafeBufferPointer(start: shared.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: strands.count * strands.stride)), strands.stride)
  }
  /// How far points are above a skin, below 0 inside.
  private func above(_ skin: HairSkin, _ p: SIMD4<Float>) -> Float {
    let at = SIMD3(p.x, p.y, p.z), root = skin.nearest(at)
    return simd_dot(at - skin.place(root), skin.normal(root))
  }

  func testAGroomIsKeptInAFile() throws {
    var scene = RenderScene(objects: [try Self.person()])
    var hair = SceneObject(shape: .cube, name: "Hair")
    hair.groom = SceneGroom(on: scene.objects[0].id, graph: try Self.graph(), look: .blond, pictures: ["Bald": try GroomPicture(width: 2, height: 1, bytes: Data([0, 255]))])
    scene.objects.append(hair)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    try scene.save(to: url)
    struct Header: Decodable { let version: Int }
    XCTAssertEqual(try JSONDecoder().decode(Header.self, from: Data(contentsOf: url)).version, 10)
    XCTAssertEqual(try RenderScene.load(from: url), scene)
    // Hair that moves, and what stops it, need a newer app.
    var moving = scene
    try moving.objects[1].groom!.graph.add(.simulate)
    moving.objects[0].stopsHair = true
    try moving.save(to: url)
    XCTAssertEqual(try JSONDecoder().decode(Header.self, from: Data(contentsOf: url)).version, 11)
    XCTAssertEqual(try RenderScene.load(from: url), moving)
    // Without hair the file is the one it was before there was any.
    scene.objects.removeLast()
    try scene.save(to: url)
    XCTAssertLessThan(try JSONDecoder().decode(Header.self, from: Data(contentsOf: url)).version, 10)
    // Hair grows on something that is there and has a surface.
    hair.groom?.on = UUID()
    scene.objects.append(hair)
    XCTAssertThrowsError(try scene.validate())
    scene.objects[1].groom?.on = hair.id
    XCTAssertThrowsError(try scene.validate())
    XCTAssertNotNil(hair.refusesOperations)
  }

  /// Every hair grows out of the skin, none runs under it, and its place on the body stays while the body changes its form.
  func testHairKeepsItsPlaceWhileTheBodyChanges() throws {
    let room = try Self.room.get()
    var graph = try Self.graph(), before: [HairRoot]?
    // Straight hair, to see the skin's part alone.
    for id in ["clump", "wave", "frizz"] { try graph.turn(id, on: false) }
    for change in [[:], ["Width": 1.2, "Legs": 0.9], ["Head": 1.1, "Torso": 1.2]] as [[String: Double]] {
      let person = try Self.person(change)
      let groom = SceneGroom(on: person.id, graph: graph)
      let order = try XCTUnwrap(GroomRoom.Order(groom, on: person, planted: person.plantedMesh())), hair = try XCTUnwrap(room.cook(order))
      XCTAssertNotEqual(order.planted.id, order.form.id)
      XCTAssertEqual(hair.hairs, 20_000)
      XCTAssertTrue(hair.isKeptOut)
      let mesh = try XCTUnwrap(person.mesh), skin = try HairSkin(positions: mesh.positions, normals: mesh.normals, indices: mesh.indices)
      let (all, stride) = try points(hair.strands)
      var off: Float = 0, deepest: Float = 0, roots = [HairRoot]()
      for i in Swift.stride(from: 0, to: hair.hairs, by: 11) {
        let p = all[i * stride + 1]
        off = max(off, abs(above(skin, p)))
        roots.append(skin.nearest(SIMD3(p.x, p.y, p.z)))
        for q in all[(i * stride + 2)..<(i * stride + 10)] { deepest = min(deepest, above(skin, q)) }
      }
      print("hair on \(change): root off the skin \(off * 1000) mm, deepest \(deepest * 1000) mm, \(hair.area * 10_000) cm², \(hair.milliseconds) ms")
      XCTAssertLessThan(off, 0.00005)
      XCTAssertGreaterThan(deepest, -0.0001)
      if let before {
        // The same triangle, and the same place on it. One that lies on an edge may be found on either side.
        var same = 0
        for (a, b) in zip(before, roots) where a.triangle == b.triangle {
          let off = SIMD2<Float>(a.b - b.b, a.c - b.c)
          if simd_length(off) < 0.01 { same += 1 }
        }
        XCTAssertGreaterThan(same, roots.count * 97 / 100)
      }
      before = roots
    }
  }

  /// A cube, a ball and a plane have no mesh of their own, and hair grows on them all the same.
  func testHairGrowsOnPlainShapes() throws {
    let room = try Self.room.get()
    var graph = GroomGraph.standard
    try graph.set("hair", "count", .number(3000))
    try graph.set("length", "length", .number(20))
    for (shape, closed) in [(SceneShape.sphere, true), (.cube, true), (.plane, false)] {
      let object = SceneObject(shape: shape), order = try XCTUnwrap(GroomRoom.Order(SceneGroom(on: object.id, graph: graph), on: object))
      let hair = try XCTUnwrap(room.cook(order))
      XCTAssertEqual(hair.hairs, 3000)
      XCTAssertEqual(hair.isKeptOut, closed, "\(shape)")
      XCTAssertEqual(order, GroomRoom.Order(SceneGroom(on: object.id, graph: graph), on: SceneObject(shape: shape)))
      XCTAssertTrue(try room.strands(hair, order, on: object) === hair.strands)
    }
    var other = SceneObject(shape: .cube)
    other.groom = SceneGroom(on: UUID())
    XCTAssertNil(GroomRoom.Order(SceneGroom(on: other.id), on: other))
  }

  func testHairTurnsWithAPosedHead() throws {
    let room = try Self.room.get(), person = try Self.person(), animator = try ModelAnimator(person)
    let order = try XCTUnwrap(GroomRoom.Order(SceneGroom(on: person.id, graph: try Self.graph()), on: person, planted: person.plantedMesh()))
    let hair = try XCTUnwrap(room.cook(order))
    XCTAssertTrue(try room.strands(hair, order, on: person) === hair.strands)
    var posed = person
    try animator.apply(&posed, at: 204)
    let moved = try room.strands(hair, order, on: posed)
    XCTAssertFalse(moved === hair.strands)
    var frozen = posed
    try frozen.freezeDeformation()
    let mesh = try XCTUnwrap(frozen.mesh), skin = try HairSkin(positions: mesh.positions, normals: mesh.normals, indices: mesh.indices)
    let (old, stride) = try points(hair.strands), (new, _) = try points(moved)
    var off: Float = 0, went: Float = 0, longer: Float = 0
    func length(_ p: ArraySlice<SIMD4<Float>>) -> Float {
      var sum: Float = 0
      for (a, b) in zip(p, p.dropFirst()) { sum += simd_distance(a, b) }
      return sum
    }
    for i in Swift.stride(from: 0, to: hair.hairs, by: 7) {
      let from = i * stride + 1, to = (i + 1) * stride - 2
      off = max(off, abs(above(skin, new[from])))
      went = max(went, simd_distance(old[to], new[to]))
      let was = length(old[from...to]), now = length(new[from...to])
      longer = max(longer, abs(now / was - 1))
    }
    print("posed: root off the skin \(off * 1000) mm, tips went up to \(went * 100) cm, length off by \(longer * 100) %")
    XCTAssertLessThan(off, 0.00005)
    XCTAssertGreaterThan(went, 0.05)
    XCTAssertLessThan(longer, 0.01)
  }

  /// The object that stands for hair shows no shape and is not picked; hair is hidden by itself or with its owner.
  func testAStandInIsNotSeen() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 0.8, yaw: 0, pitch: 0)
    let ground = HairTracingTests.ground(), ball = SceneObject(shape: .sphere, name: "Ball", transform: .init(scale: SIMD3(repeating: 0.05)))
    var hair = SceneObject(shape: .cube, name: "Hair")
    hair.groom = SceneGroom(on: ball.id)
    var scene = RenderScene(objects: [ground, ball], lights: [HairTracingTests.sun])
    let without = try stage.picture(scene, .realtime)
    scene.objects.append(hair)
    XCTAssertEqual(try stage.picture(scene, .realtime).bytes, without.bytes)
    let bare = try stage.picture(scene, .pathTraced, samples: 8)
    scene.hair = [SceneHair(id: hair.id, strands: try .ball(hairs: 5000))]
    let haired = try stage.picture(scene, .pathTraced, samples: 8)
    XCTAssertNotEqual(haired.bytes, bare.bytes)
    stage.options.hidden = [hair.id]
    XCTAssertEqual(try stage.picture(scene, .pathTraced, samples: 8).bytes, bare.bytes)
    // And back again: a picture that had begun without it starts anew.
    stage.options.hidden = []
    XCTAssertEqual(try stage.picture(scene, .pathTraced, samples: 8).bytes, haired.bytes)
    stage.options.hidden = [ball.id]
    let gone = try stage.picture(scene, .pathTraced, samples: 8)
    scene.hair = []
    XCTAssertEqual(try stage.picture(scene, .pathTraced, samples: 8).bytes, gone.bytes)
  }

  /// One step of a slider at 100,000 hairs, for the nodes near the end and for the one that begins it all.
  func testAStepOfASliderIsQuick() throws {
    let room = try Self.room.get(), person = try Self.person(), planted = try person.plantedMesh()
    var graph = try Self.graph(hairs: 100_000)
    func cook() throws -> Double {
      let order = try XCTUnwrap(GroomRoom.Order(SceneGroom(on: person.id, graph: graph), on: person, planted: planted)), start = Date()
      XCTAssertEqual(try room.cook(order)?.hairs, 100_000)
      return Date().timeIntervalSince(start) * 1000
    }
    let first = try cook()
    for (id, setting, from) in [("wave", "height", 1.0), ("clump", "tight", 0.5), ("length", "length", 40), ("direction", "coat", 2)] {
      var times = [Double]()
      for k in 0..<8 {
        try graph.set(id, setting, .number(from + 0.01 * Double(k)))
        times.append(try cook())
      }
      times.sort()
      print("a step of \(id).\(setting) at 100,000 hairs: \(times[4]) ms, the first of all \(first) ms")
      // 50 ms is the aim on a quiet Mac. Tests share it with others.
      XCTAssertLessThan(times[0], 100)
    }
  }
}
