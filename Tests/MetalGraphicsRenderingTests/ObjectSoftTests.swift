import CoreImage
import Metal
import MetalGraphicsGeometry
import MetalGraphicsNodes
import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Objects that are soft all through: what is drawn of them, what others meet, by what they are held, and what a scene keeps of them.
final class ObjectSoftTests: XCTestCase {
  typealias V = SIMD3<Float>
  private let scales: [V] = [.one, [0.5, 0.5, 0.5], [1.5, 0.7, 1.1], [-1, 1, 1], [0.6, -0.8, 1], [-0.4, -0.4, -0.4]]

  private func soft(_ shape: SceneShape = .cube, _ transform: SceneTransform = .init(), _ more: (inout RigidSoft) -> Void = { _ in }) -> SceneObject {
    var object = SceneObject(shape: shape, transform: transform)
    object.name = "Pudding"
    var settings = RigidSettings(mass: 1), soft = RigidSoft(material: .foam)
    more(&soft)
    settings.soft = soft
    object.physics = settings
    return object
  }
  /// The points of what is shown in the world, which way each looks, and its triangles.
  private func points(_ object: SceneObject) throws -> (at: [V], normals: [V], indices: [UInt32]) {
    var object = object
    try object.freezeDeformation()
    let mesh = try object.triangleMesh(), m = object.transform.matrix, up = m.inverse.transpose
    return (mesh.positions.map { let q = m * SIMD4($0, 1); return [q.x, q.y, q.z] }, mesh.normals.map { let q = up * SIMD4($0, 0); return normalize([q.x, q.y, q.z]) }, mesh.indices)
  }
  private func volume(_ x: [V], _ triangles: [SIMD3<UInt32>]) -> Float { Float(triangles.reduce(0.0) { $0 + dot(SIMD3<Double>(x[Int($1.x)]), cross(SIMD3<Double>(x[Int($1.y)]), SIMD3<Double>(x[Int($1.z)]))) } / 6) }

  // MARK: What is drawn, and what is met

  /// Where nothing has moved yet it lies as the object does, however that stands and whatever its size is, with corners on its faces between which it can bend.
  func testAtTheBeginningItIsTheObject() throws {
    for shape in [SceneShape.cube, .sphere] {
      for scale in scales {
        var object = soft(shape, .init(position: [0.3, 1, -0.2], rotation: [20, 35, -10], scale: scale))
        let plain = try ObjectSoft(object), before = try points(object)
        // With a mesh of its own it keeps the order of its points, so that each can be found again.
        object.mesh = try object.triangleMesh()
        object.shape = .mesh
        let made = try ObjectSoft(object)
        XCTAssertEqual(plain.volume, made.volume, accuracy: 1e-5 * made.volume)
        XCTAssertEqual(plain.boxes, made.boxes)
        var shown = object
        made.show(on: &shown, made.places(of: object))
        let now = try points(shown)
        XCTAssertGreaterThanOrEqual(now.at.count, before.at.count, "\(shape) \(scale)")
        for i in before.at.indices {
          XCTAssertLessThan(distance(now.at[i], before.at[i]), 5e-6, "\(shape) \(scale)")
          XCTAssertGreaterThan(dot(now.normals[i], before.normals[i]), 0.9999, "\(shape) \(scale)")
        }
        var longest: Float = 0
        for t in stride(from: 0, to: now.indices.count, by: 3) { for k in 0..<3 { longest = max(longest, distance(now.at[Int(now.indices[t + k])], now.at[Int(now.indices[t + (k + 1) % 3])])) } }
        XCTAssertLessThanOrEqual(longest, 1.001 * made.cell, "\(shape) \(scale)")
      }
    }
  }
  /// What others meet is closed, looks outwards, and lies half a millimetre within what is drawn.
  func testWhatIsMetLiesJustWithin() throws {
    for shape in [SceneShape.cube, .sphere] {
      for scale in scales {
        let object = soft(shape, .init(position: [0.3, 1, -0.2], rotation: [20, 35, -10], scale: scale)), made = try ObjectSoft(object), body = made.body(of: object), filling = try XCTUnwrap(body.filling)
        let size = abs(scale.x * scale.y * scale.z), whole = shape == .cube ? size : made.volume, inner = volume(body.points, body.triangles)
        XCTAssertEqual(made.volume, shape == .cube ? size : .pi / 6 * size, accuracy: (shape == .cube ? 1e-4 : 0.03) * size)
        XCTAssertGreaterThan(inner, 0.96 * whole, "\(shape) \(scale)")
        XCTAssertLessThan(inner, whole - 0.9 * 0.0005 * 6 * size / max(abs(scale.x), abs(scale.y), abs(scale.z)) * 0.5, "\(shape) \(scale)")
        if shape == .cube {
          let back = object.transform.turn.inverse, half = simd_abs(scale) / 2
          for p in body.points { XCTAssertEqual(simd_reduce_min(half - simd_abs(back.act(p - object.transform.position))), 0.0005, accuracy: 2e-5, "\(scale)") }
        }
        // Its boxes are as they were made, and none is inside out.
        for (k, cell) in filling.cells.enumerated() where k % 97 == 0 {
          let a = filling.nodes[Int(cell[0])], x = filling.nodes[Int(cell[1])] - a, y = filling.nodes[Int(cell[2])] - a, z = filling.nodes[Int(cell[4])] - a
          XCTAssertEqual(dot(x, cross(y, z)), filling.size.x * filling.size.y * filling.size.z, accuracy: 1e-3 * filling.size.x * filling.size.y * filling.size.z, "\(scale)")
        }
        XCTAssertEqual(Float(made.boxes), RigidSoft.usual, accuracy: 0.45 * RigidSoft.usual, "\(shape) \(scale)")
        XCTAssertFalse(made.grain.isUneven)
        XCTAssertEqual(made.grain.side, made.cell, accuracy: 0.12 * made.cell)
      }
    }
  }
  /// Squeezed to half its height a ball is an egg, and light falls on it as on one.
  func testLightFallsOnItAsItIsSquashed() throws {
    let object = soft(.sphere, .init(position: [0, 1, 0], rotation: [0, 30, 0], scale: [2, 2, 2])), made = try ObjectSoft(object), flat = V(1.3, 0.5, 1.3)
    var shown = object
    made.show(on: &shown, made.places(of: object).map { [0, 1, 0] + ($0 - [0, 1, 0]) * flat })
    let now = try points(shown)
    for (p, n) in zip(now.at, now.normals) {
      let out = normalize((p - [0, 1, 0]) / (flat * flat))
      XCTAssertGreaterThan(dot(out, n), 0.9995)
    }
    // Askew too.
    made.show(on: &shown, made.places(of: object).map { [$0.x + 0.8 * ($0.y - 1), $0.y, $0.z] })
    let askew = try points(shown)
    for (p, n) in zip(askew.at, askew.normals) {
      let up = p.y - 1, side = p.x - 0.8 * up
      XCTAssertGreaterThan(dot(normalize(V(side, up - 0.8 * side, p.z)), n), 0.9995)
    }
  }
  /// The GPU bends it as the processor does.
  func testItIsDrawnAsItIsFrozen() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device), context = CIContext(mtlDevice: device), space = CGColorSpace(name: CGColorSpace.sRGB)!, size = SIMD2(192, 128)
    let object = soft(.sphere, .init(scale: [2, 2, 2])), made = try ObjectSoft(object)
    var shown = object
    made.show(on: &shown, made.places(of: object).map { [1.4 * $0.x + 0.5 * $0.y, 0.5 * $0.y, 1.2 * $0.z] })
    var frozen = shown
    try frozen.freezeDeformation()
    func picture(_ object: SceneObject) throws -> [SIMD4<UInt8>] {
      var options = SceneDrawOptions(grid: false)
      options.studio.mode = .realtime
      let frame = try gpu.render(scene: RenderScene(objects: [object]), camera: OrbitCamera(target: .zero, distance: 5, yaw: 0.4, pitch: 0.3), selected: nil, options: options, pixelSize: size)
      XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 10_000))
      let image = try XCTUnwrap(CIImage(mtlTexture: frame.texture, options: [.colorSpace: space]))
      var pixels = [SIMD4<UInt8>](repeating: .zero, count: size.x * size.y)
      context.render(image, toBitmap: &pixels, rowBytes: 4 * size.x, bounds: image.extent, format: .RGBA8, colorSpace: space)
      return pixels
    }
    let live = try picture(shown), still = try picture(frozen)
    let apart = zip(live, still).map { a, b in (0..<3).map { abs(Int(a[$0]) - Int(b[$0])) }.max()! }
    XCTAssertGreaterThan(Set(live.map(\.x)).count, 40, "It is there, with light and shade.")
    XCTAssertLessThan(apart.filter { $0 > 2 }.count, 40)
    // Turned by its matrices alone, as cloth is, its light would be another one.
    var plain = shown
    plain.deformation = VertexMotion(weights: shown.deformation!.weights.map { SkinWeight($0.joints, $0.factors, 0) }, matrices: shown.deformation!.matrices)
    let other = try picture(plain)
    XCTAssertGreaterThan(zip(live, other).filter { a, b in abs(Int(a.x) - Int(b.x)) > 8 }.count, 500)
  }
  /// A mesh of one's own is drawn with all that belongs to its points, also between them.
  func testItKeepsWhatBelongsToItsPoints() throws {
    var own = SceneObject(shape: .mesh)
    let cube = try SceneObject(shape: .cube).triangleMesh()
    own.mesh = try SceneMesh(positions: cube.positions, normals: cube.normals, uv: cube.positions.map { [$0.x, $0.y] }, indices: cube.indices, uv2: cube.positions.map { [$0.z, 3 * $0.x] }, colors: cube.positions.map { $0 + 0.5 })
    own.physics = RigidSettings(mass: 1)
    own.physics?.soft = RigidSoft()
    let made = try ObjectSoft(own)
    made.show(on: &own, made.places(of: own))
    let mesh = try XCTUnwrap(own.mesh)
    XCTAssertGreaterThan(mesh.positions.count, 10 * cube.positions.count)
    for (i, p) in mesh.positions.enumerated() {
      XCTAssertLessThan(distance(mesh.colors[i], p + 0.5), 1e-6)
      XCTAssertLessThan(distance(mesh.uv[i], [p.x, p.y]), 1e-6)
      XCTAssertLessThan(distance(mesh.uv2[i], [p.z, 3 * p.x]), 1e-6)
    }
  }

  // MARK: What holds it

  func testItIsHeldByItsSidesAndByWhatIsNear() throws {
    let object = soft(.cube, .init(position: [0, 1, 0], rotation: [0, 90, 0], scale: [2, 1, 0.5])), made = try ObjectSoft(object), x = made.places(of: object)
    func held(_ name: String, within: Float? = nil, near: (([V], Float) -> [Int])? = nil) throws -> [V] { try made.nodes(of: .init(name, within: within), on: object) { near?($0, $1) ?? [] }.map { x[$0] } }
    let top = try held("top"), front = try held("front"), left = try held("left")
    // All the nodes on that face, and no others.
    XCTAssertEqual(top.count, x.filter { $0.y > 1.4999 }.count)
    XCTAssertTrue(top.allSatisfy { $0.y > 1.4999 })
    XCTAssertEqual(front.count, x.filter { $0.z > 0.9999 }.count)
    XCTAssertEqual(left.count, x.filter { $0.x < -0.2499 }.count)
    let near = try held("near", within: 0.3) { places, within in places.indices.filter { distance(places[$0], [0, 1.5, 1]) < within } }
    XCTAssertGreaterThan(near.count, 4)
    XCTAssertTrue(near.allSatisfy { distance($0, [0, 1.5, 1]) < 0.3 + made.cell })
    func said(_ name: String) -> String? { do { _ = try held(name); return nil } catch { return error.localizedDescription } }
    XCTAssertEqual(said("rim"), "Pudding is closed all around, so it has no rim to hold it at, nor the corners of one.")
    XCTAssertEqual(said("handle")?.hasPrefix("Pudding has no group “handle”."), true)
    // Of a ball only what lies at its top.
    let ball = soft(.sphere), round = try ObjectSoft(ball), nodes = try round.nodes(of: .init("top"), on: ball) { _, _ in [] }, y = round.places(of: ball)
    XCTAssertGreaterThan(nodes.count, 3)
    XCTAssertTrue(nodes.allSatisfy { y[$0].y > 0.5 - 1.5 * round.cell })
  }
  /// A group of the points that its operations give holds what lies between these points too.
  func testItIsHeldByAGroup() throws {
    var object = soft(.cube), graph = GeometryGraph.list(from: .object)
    let step = try graph.add(.group)
    try graph.rename(step, "handle")
    try graph.set(step, "rule", .text("inside"))
    try graph.set(step, "of", .text("points"))
    try graph.set(step, "center", .vector([0.5, 0, 0]))
    try graph.set(step, "size", .vector([0.2, 2, 2]))
    try object.setOperations(graph)
    try object.workOut()
    let made = try ObjectSoft(object), x = made.places(of: object), held = try made.nodes(of: .init("handle"), on: object) { _, _ in [] }
    XCTAssertEqual(held.count, x.filter { $0.x > 0.4999 }.count)
    XCTAssertTrue(held.allSatisfy { x[$0].x > 0.4999 })
  }

  // MARK: As a body, and in a scene

  func testItIsTheBodyThatItsSettingsSay() throws {
    var object = soft(.cube, .init(position: [0, 1, 0], rotation: [0, 90, 0], scale: [0.4, 0.4, -0.4])) { soft in
      soft.material = .jelly
      soft.settles = 1.5
      soft.cell = 0.1
    }
    object.physics?.velocity = [1, 0, 0]
    object.physics?.angular = [0, 2, 0]
    object.physics?.group = 4
    object.physics?.mask = 7
    let made = try ObjectSoft(object), body = made.body(of: object, pins: [ClothPin(3)]), filling = try XCTUnwrap(body.filling)
    XCTAssertEqual(made.boxes, 64)
    XCTAssertEqual(filling.settings, .jelly)
    XCTAssertEqual(body.settles, 180)
    XCTAssertEqual([body.group, body.mask], [4, 7])
    XCTAssertEqual(body.pins, [ClothPin(3)])
    XCTAssertEqual(made.volume, 0.064, accuracy: 1e-5)
    for (x, v) in zip(filling.nodes, try XCTUnwrap(filling.speeds)) { XCTAssertLessThan(distance(v, [1 + 2 * x.z, 0, -2 * x.x]), 1e-4) }
    // It goes among the others as it is, here without falling for as long as it settles first.
    var falling = made.body(of: object)
    falling.settles = 0
    let world = try BodyWorld([], cloths: [falling])
    _ = try world.evaluate(at: 30)
    let low = try world.nodes(of: 0, at: 30).map(\.y).min()!
    XCTAssertEqual(low, 0.8 - 0.306, accuracy: 0.02)
    XCTAssertEqual(world.retries, 0)
  }
  /// One that is seen in a mirror lies there as quietly as another one.
  func testAMirroredOneLiesStill() throws {
    for scale in [V(0.3, 0.3, 0.3), [-0.3, 0.3, 0.3], [0.3, -0.2, 0.4]] {
      let object = soft(.cube, .init(position: [0, abs(scale.y) / 2, 0], scale: scale)) { $0.cell = 0.05 }, made = try ObjectSoft(object)
      let floor = RigidBody(shape: .plane, settings: RigidSettings(mass: 0)), world = try BodyWorld([floor], cloths: [made.body(of: object)])
      _ = try world.evaluate(at: 120)
      let now = try world.nodes(of: 0, at: 120), before = try world.nodes(of: 0, at: 119)
      XCTAssertLessThan(zip(now, before).map { 120 * distance($0, $1) }.max()!, 0.01, "\(scale)")
      XCTAssertEqual(now.map(\.y).max()!, abs(scale.y), accuracy: 0.01, "\(scale)")
    }
  }
  func testWhatCannotBeSoftSaysWhy() throws {
    func said(_ object: SceneObject) -> String? { do { _ = try ObjectSoft(object); return nil } catch { return error.localizedDescription } }
    let open = "Pudding is not closed, so nothing is in it that could be soft. Close it with Fill, give it a thickness with Shell, or make it cloth."
    XCTAssertEqual(said(soft(.plane)), open)
    // A box without its lid.
    var box = soft(.mesh)
    let cube = try SceneObject(shape: .cube).triangleMesh()
    box.mesh = try SceneMesh(positions: cube.positions, normals: cube.normals, indices: stride(from: 0, to: cube.indices.count, by: 3).filter { cube.normals[Int(cube.indices[$0])].y < 0.5 }.flatMap { cube.indices[$0..<$0 + 3] })
    XCTAssertEqual(said(box), open)
    var line = soft(.cube)
    try line.setOperations(GeometryGraph.list(from: .curve))
    XCTAssertEqual(said(line), "Pudding is a curve, and there is nothing in it that could be soft.")
    XCTAssertEqual(said(soft(.cube, .init(scale: [1, 0, 1]))), "Pudding is flat: one of its scales is 0.")
    XCTAssertEqual(said(soft { $0.cell = 0.002 }), "Pudding would take 125000000 boxes that are 0.2 cm long: make them larger.")
    XCTAssertNil(said(soft()))
  }
  func testASceneKeepsIt() throws {
    var scene = RenderScene(), pole = SceneObject(shape: .cube)
    pole.physics = RigidSettings(mass: 0)
    let bar = soft(.cube) { soft in
      soft.material = .rubber
      soft.cell = 0.05
      soft.pins = [.init("left", to: pole.id), .init("near", to: pole.id, within: 0.1)]
      soft.settles = 2
    }
    var ball = SceneObject(shape: .sphere)
    ball.physics = RigidSettings(mass: 1)
    ball.physics?.cloth = RigidCloth(fabric: .latex, gas: ClothGas(pressure: 900, weight: ClothGas.helium))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    func saved(_ objects: [SceneObject]) throws -> (version: String, scene: RenderScene) {
      scene.objects = objects
      try scene.save(to: url)
      let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: " ", with: ""), at = try XCTUnwrap(text.range(of: "\"version\":"))
      return (String(text[at.upperBound...].prefix { $0.isNumber }), try RenderScene.load(from: url))
    }
    let both = try saved([pole, bar, ball])
    XCTAssertEqual(both.version, "24")
    XCTAssertEqual(both.scene.objects[1].physics?.soft, bar.physics?.soft)
    XCTAssertEqual(both.scene.objects[1].physics?.soft?.material.name, "rubber")
    XCTAssertEqual(both.scene.objects[2].physics?.cloth, ball.physics?.cloth)
    XCTAssertEqual(try saved([pole, bar]).version, "24")
    // What holds neither is saved as it was before.
    ball.physics?.cloth?.gas = nil
    XCTAssertEqual(try saved([pole, ball]).version, "23")
    XCTAssertNotEqual(try saved([pole]).version, "23")

    func refused(_ change: (inout SceneObject) -> Void) -> Bool {
      var other = bar
      change(&other)
      scene.objects = [pole, other]
      do { try scene.validate(); return false } catch { return true }
    }
    XCTAssertFalse(refused { _ in })
    XCTAssertTrue(refused { $0.physics?.soft?.pins = [.init("top", to: UUID())] })
    XCTAssertTrue(refused { $0.physics?.soft?.pins = [.init("top", to: bar.id)] })
    XCTAssertTrue(refused { $0.physics?.soft?.material.thins = 0.5 })
    XCTAssertTrue(refused { $0.physics?.soft?.cell = 0 })
    XCTAssertTrue(refused { $0.physics?.soft?.settles = 61 })
    XCTAssertTrue(refused { $0.physics?.cloth = RigidCloth() })
    XCTAssertTrue(refused { $0.physics?.mass = 0 })
  }
  func testMaterialsHaveNames() {
    XCTAssertEqual(SoftSettings.ready.map(\.material.name), SoftSettings.ready.map { Optional($0.name) })
    XCTAssertTrue(SoftSettings.ready.allSatisfy(\.material.isValid))
    var own = SoftSettings.jelly
    own.weight = 900
    XCTAssertNil(own.name)
  }
}
