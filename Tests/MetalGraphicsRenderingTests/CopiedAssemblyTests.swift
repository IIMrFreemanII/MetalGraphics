import Metal
import MetalGraphicsGeometry
import MetalGraphicsNodes
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Copies of whole assemblies, and of things that have copies on them.
final class CopiedAssemblyTests: XCTestCase {
  private let tetrahedron: [SIMD3<Float>] = [[-0.3, -0.2, -0.3], [0.5, -0.2, -0.1], [-0.1, -0.2, 0.5], [0, 0.5, 0]]
  private let faces = [[0, 1, 2], [0, 3, 1], [1, 3, 2], [2, 3, 0]]

  private func stone() throws -> SceneMesh {
    let corners = faces.flatMap { $0.map { tetrahedron[$0] } }
    return try SceneMesh(positions: corners, uv: corners.map { [$0.x, $0.z] }, indices: (0..<12).map(UInt32.init))
  }

  /// A box that is turned, studs in a grid of their own, and a ball on a joint that a control turns.
  private func cart() throws -> AssemblyDefinition {
    try AssemblyDefinition(source: "", recipe: Assembly("Cart") {
      RigControl("Turn", 30, in: -90...90)
      Joint("base")
      Joint("arm", parent: "base", at: [0, 0.4, 0], axis: [0, 0, 1], drive: Drive("Turn"))
      Prototype("stud", Geometry(surface: PolygonSurface(points: tetrahedron.map { $0 * 0.3 }, primitives: faces), copyTo: .grid(columns: 2, rows: 1, spacing: 0.5)))
      Part("body", .box, on: "base", at: [0.1, 0.2, 0], rotation: [10, 20, 30], size: [0.6, 0.2, 0.3])
      Part("studs", .mesh("stud"), on: "base", at: [0, 0.6, 0.1])
      Part("flag", .sphere, on: "arm", at: [0.3, 0, 0], size: .init(repeating: 0.2))
    })
  }

  private func placed(_ positions: [SIMD3<Float>], sizes: [Float]? = nil) -> CopyPlaces {
    var places = CopyPlaces()
    for (i, p) in positions.enumerated() {
      places.add(p, simd_quatf(angle: Float(i) * 0.7 + 0.2, axis: normalize([0.1, 1, 0.05 * Float(i)])), size: sizes?[i] ?? 0.6 + 0.2 * Float(i))
    }
    return places
  }

  private var five: CopyPlaces { placed([[-1.2, 0, 0], [-0.5, 0.1, 0.8], [0.4, 0, -0.6], [1.1, 0.2, 0.3], [0, 0.3, 0]], sizes: [0.5, 0.6, 0.7, 0.4, 0.8]) }

  private func ground(_ of: UUID, _ places: CopyPlaces) -> SceneObject {
    var ground = SceneObject(shape: .plane, name: "Ground", transform: .init(position: [0.1, -0.5, 0], rotation: [0, 25, 0], scale: [6, 1, 6]))
    ground.copies = [ObjectCopies(of: of, places: places)]
    return ground
  }

  private func root(_ overrides: [String: Float] = [:]) throws -> SceneObject {
    var object = SceneObject(shape: .cube, name: "Cart", transform: .init(position: [3, 0.2, -2], rotation: [0, 40, 0], scale: .init(repeating: 1.5)))
    object.assembly = try AssemblyInstance(cart(), overrides: overrides)
    return object
  }

  /// What an app does with a scene: each assembly is taken out and its parts are put in its place.
  private func posed(_ scene: RenderScene) throws -> RenderScene {
    var out = scene
    out.objects = []
    for object in scene.objects {
      guard let instance = object.assembly else { out.objects.append(object); continue }
      let pose = try AssemblyPose(instance, root: object)
      pose.evaluate(object.transform, tick: 0)
      out.objects += pose.displayedObjects
      out.roots[object.id] = object.transform
    }
    return out
  }

  /// The assembly as it would really be posed where the copy at place `i` of `owner` stands.
  private func really(_ cart: SceneObject, at i: Int, _ places: CopyPlaces, on owner: SceneObject) throws -> [SceneObject] {
    let base = SceneTransform(position: owner.transform.position, rotation: owner.transform.rotation)
    let at = base.matrix * SIMD4(places.positions[i], 1)
    var stand = cart
    stand.transform = SceneTransform(position: [at.x, at.y, at.z], rotation: euler(base.turn * places.turn(i)), scale: cart.transform.scale * places.size(i))
    let pose = try AssemblyPose(try XCTUnwrap(stand.assembly), root: stand)
    pose.evaluate(stand.transform, tick: 0)
    return pose.displayedObjects
  }

  /// Every matrix under which an object is shown.
  private func matrices(_ object: SceneObject) -> [simd_float4x4] {
    let model = object.transform.matrix
    guard let copies = object.mesh?.copies else { return [model] }
    return (0..<copies.count).map { model * copies.matrix($0) }
  }

  private func close(_ a: simd_float4x4, _ b: simd_float4x4, _ accuracy: Float = 1e-4, file: StaticString = #filePath, line: UInt = #line) {
    for c in 0..<4 { XCTAssertLessThan(simd_reduce_max(simd_abs(a[c] - b[c])), accuracy, "column \(c)", file: file, line: line) }
  }

  /// The points of a shown object in the scene, one copy after the other.
  private func points(_ object: SceneObject) -> [SIMD3<Float>] {
    let local = object.mesh?.positions ?? PrimitiveMeshes.shared.shapes[object.shape]?.vertices.map { SIMD3($0.p.x, $0.p.y, $0.p.z) } ?? []
    return matrices(object).flatMap { m in local.map { p in let q = m * SIMD4(p, 1); return SIMD3(q.x, q.y, q.z) } }
  }

  func testCopiesOfPlaces() {
    let outer = placed([[1, 2, 3], [-1, 0, 2]]), inner = placed([[0.5, 0, 0], [0, 1, -1], [2, 2, 2]])
    let both = outer.with(inner)
    XCTAssertEqual(both.count, 6)
    for i in 0..<2 {
      for j in 0..<3 {
        close(both.matrix(i * 3 + j), outer.matrix(i) * inner.matrix(j), 1e-5)
        XCTAssertEqual(both.name(i * 3 + j), outer.name(i) ^ CopyPlaces.spread(inner.name(j)))
      }
    }
    let identity = CopyPlaces(positions: [.zero], turns: [[0, 0, 0, 1]])
    let same = outer.with(identity)
    XCTAssertEqual(same.positions.map { $0.x.bitPattern }, outer.positions.map { $0.x.bitPattern })
    XCTAssertEqual(same.turns, outer.turns)
    XCTAssertEqual(same.names, [])
    let (first, rest) = both.split(at: 4)
    XCTAssertEqual(first.count, 4)
    XCTAssertEqual(rest.count, 2)
    XCTAssertEqual((0..<2).map(rest.name), [both.name(4), both.name(5)])
    XCTAssertEqual(outer.split(at: 1).rest.names, [1], "it goes on with its own names")
    XCTAssertEqual(outer.split(at: 9).first, outer)
  }

  func testCopiesStandAsReallyPosedOnesAndFollow() throws {
    for turn: Float in [30, -60] {
      let cart = try root(["Turn": turn]), places = five, ground = ground(cart.id, places)
      let scene = try posed(RenderScene(objects: [cart, ground]))
      let group = try XCTUnwrap(scene.copyGroups().first)
      XCTAssertEqual(scene.copyGroups().count, 1)
      XCTAssertEqual(group.owner, ground.id)
      XCTAssertEqual(group.objects.count, 3)
      XCTAssertEqual(group.objects.map(\.body), [nil, nil, nil])
      let made = scene.withCopies().scene.objects.suffix(3)
      for i in 0..<places.count {
        let real = try really(cart, at: i, places, on: ground)
        for (k, part) in group.objects.enumerated() {
          let own = part.mesh?.copies?.count ?? 1, expected = matrices(real[k])
          let found = matrices(part).map { group.base * group.places.matrix(i) * $0 }
          XCTAssertEqual(found.count, own)
          for (a, b) in zip(found, expected) { close(a, b) }
          // And multiplied out, point by point.
          let all = points(made[made.startIndex + k]), mine = points(real[k]), n = mine.count
          for (a, b) in zip(all[i * n..<(i + 1) * n], mine) { XCTAssertLessThan(distance(a, b), 1e-3) }
        }
      }
    }
  }

  func testDrawnByMetalAsPosedOnes() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let cart = try root(), places = five, ground = ground(cart.id, places)
    let copies = try posed(RenderScene(objects: [cart, ground]))
    var plain = ground
    plain.copies = []
    var single = try posed(RenderScene(objects: [cart, plain]))
    single.roots = [:]
    for i in 0..<places.count { single.objects += try really(cart, at: i, places, on: ground).enumerated().map { k, part in
      var part = part
      part.id = UUID()
      part.body = nil
      return part
    } }
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let a = try pixels(gpu, copies, mode), b = try pixels(gpu, single, mode)
      let different = stride(from: 0, to: a.count, by: 4).count { i in (0..<3).contains { abs(Int(a[i + $0]) - Int(b[i + $0])) > 6 } }
      XCTAssertLessThan(different, 40, "\(mode)")
      XCTAssertGreaterThan(Set(a).count, 8)
    }
  }

  private func pixels(_ gpu: SceneGPU, _ scene: RenderScene, _ mode: StudioMode) throws -> [UInt8] {
    var options = SceneDrawOptions(shading: .lit, grid: false)
    options.studio.mode = mode
    options.studio.samples = 4
    var frame: ViewportFrame!
    for _ in 0..<(mode == .pathTraced ? 4 : 1) {
      frame = try gpu.render(scene: scene, camera: OrbitCamera(target: .zero, distance: 5, yaw: 0.4, pitch: 0.5), selected: nil, options: options, pixelSize: [200, 150])
      XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 10000))
    }
    let texture = frame.texture, device = texture.device
    let bytes = try XCTUnwrap(device.makeBuffer(length: texture.width * texture.height * 4, options: .storageModeShared))
    let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer()), copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
              to: bytes, destinationOffset: 0, destinationBytesPerRow: texture.width * 4, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
  }

  private func leaves() throws -> (leaf: SceneObject, tree: SceneObject, ground: SceneObject, leafPlaces: CopyPlaces, treePlaces: CopyPlaces) {
    var leaf = SceneObject(shape: .mesh, name: "Leaf", transform: .init(position: [20, 0, 0], scale: [0.2, 0.3, 0.4]), material: SceneMaterial(baseColor: [0.2, 0.6, 0.2]))
    leaf.mesh = try stone()
    let leafPlaces = placed([[0, 1, 0], [0.4, 1.2, 0], [-0.3, 1.4, 0.2]]), treePlaces = placed([[1, 0, 0], [-1, 0, 1]])
    var tree = SceneObject(shape: .cube, name: "Tree", transform: .init(position: [-20, 0, 0], scale: [0.2, 2, 0.2]))
    tree.copies = [ObjectCopies(of: leaf.id, places: leafPlaces)]
    return (leaf, tree, ground(tree.id, treePlaces), leafPlaces, treePlaces)
  }

  func testCopiesOfCopies() throws {
    let (leaf, tree, ground, leafPlaces, treePlaces) = try leaves()
    let lamp = SceneLight(kind: .point, position: [0.5, 0, 0], intensity: 1)
    var mounted = lamp
    mounted.mount = LampMount(leaf.id)
    let scene = RenderScene(objects: [leaf, tree, ground], lights: [mounted])
    let groups = scene.copyGroups()
    XCTAssertEqual(groups.map(\.owner), [tree.id, ground.id])
    let group = groups[1]
    XCTAssertEqual(group.objects.map(\.name), ["Tree", "Leaf"])
    XCTAssertEqual(group.objects.map(\.kin), [[tree.id, ground.id], [leaf.id, tree.id, ground.id]])
    XCTAssertEqual(group.objects[1].mesh?.copies?.count, 3)
    XCTAssertEqual(Set(groups.flatMap(\.objects).map(\.id)).count, 3)
    XCTAssertEqual(scene.copyGroups().flatMap(\.objects).map(\.id), groups.flatMap(\.objects).map(\.id))

    let (all, owners) = scene.withCopies()
    let made = try XCTUnwrap(all.objects.last)
    XCTAssertEqual(owners[made.id], ground.id)
    guard case .placed(let out) = try XCTUnwrap(made.mesh?.copies) else { return XCTFail("placed") }
    XCTAssertEqual(out.count, 6)
    let home = SceneTransform(position: ground.transform.position, rotation: ground.transform.rotation).matrix
    for i in 0..<2 {
      for j in 0..<3 { close(made.transform.matrix * out.matrix(i * 3 + j), home * treePlaces.matrix(i) * leafPlaces.matrix(j)) }
    }
    // What a renderer that keeps one copy works out, against the multiplied out object.
    let salts = group.objects[1].variedSalts
    XCTAssertEqual(salts.count, 3)
    XCTAssertEqual(made.variedNumbers, (0..<2).flatMap { i in salts.map { CopyPlaces.spread($0 ^ group.places.name(i)) } })

    // The leaf itself, its three on the tree and six on the ground.
    XCTAssertEqual(scene.lampPlaces().count, 1 + 3 + 6)
    let size = simd_float4x4(diagonal: SIMD4(leaf.transform.scale, 1))
    let at = home * treePlaces.matrix(1) * leafPlaces.matrix(2) * size * SIMD4<Float>(0.5, 0, 0, 1)
    XCTAssertLessThan(distance(try XCTUnwrap(scene.lampPlaces().last).position, [at.x, at.y, at.z]), 1e-4)

    // Metal picks the leaves of the copied trees, and they belong to the ground.
    var back = scene
    back.objects[1].copies.append(ObjectCopies(of: ground.id, places: leafPlaces))
    XCTAssertEqual(back.copyGroups().map(\.owner), [tree.id, tree.id, ground.id], "what comes a second time on the way down stops")
  }

  /// A plate with a wheel that is turned, so that its lowest point is a corner.
  private func scattered(_ turn: Float = 0, hide: Bool = true) throws -> (scene: RenderScene, cart: SceneObject, ground: SceneObject) {
    var cart = SceneObject(shape: .cube, name: "Wheeled", transform: .init(position: [5, 3, 2]))
    cart.assembly = try AssemblyInstance(AssemblyDefinition(source: "", recipe: Assembly("Wheeled") {
      RigControl("Turn", 0, in: -90...90)
      Joint("base")
      Joint("arm", parent: "base", at: [0, 1, 0], axis: [0, 0, 1], drive: Drive("Turn"))
      Part("wheel", .box, on: "base", rotation: [0, 0, 45], size: [1, 1, 0.2])
      Part("flag", .box, on: "arm", at: [0.3, 0, 0], size: [0.1, 0.1, 0.1])
    }), overrides: ["Turn": turn])
    var ground = SceneObject(shape: .plane, name: "Ground", transform: .init(scale: [20, 1, 20]))
    var graph = GeometryGraph.list()
    let step = try graph.insert(.scatter)
    for (name, value) in ["with": .text(cart.id.uuidString), "number": .number(6), "sink": .number(0), "tilt": .number(0), "align": .number(0),
                          "hide": .flag(hide)] as [String: WiredValue] { try graph.set(step, name, value) }
    try ground.setOperations(graph)
    try ground.workOut(GeometryCook(), among: [ground, cart])
    return (RenderScene(objects: [cart, ground]), cart, ground)
  }

  func testScatterStandsAssembliesOnTheGround() throws {
    let (scene, cart, ground) = try scattered()
    XCTAssertEqual(ground.copies.map(\.places.count), [6])
    let (all, owners) = try posed(scene).withCopies()
    let wheel = try XCTUnwrap(all.objects.first { owners[$0.id] != nil && $0.name.hasSuffix("wheel") })
    let n = points(wheel).count / 6
    for i in 0..<6 { XCTAssertEqual(points(wheel)[i * n..<(i + 1) * n].map(\.y).min()!, 0, accuracy: 1e-4) }

    let word = ground.links(among: scene.objects)
    XCTAssertNotNil(word)
    XCTAssertEqual(ground.links(among: scene.objects), word)
    var changed = scene.objects
    changed[0].assembly = try AssemblyInstance(try XCTUnwrap(cart.assembly).definition, overrides: ["Turn": 45])
    XCTAssertNotEqual(ground.links(among: changed), word)
    changed = scene.objects
    changed[0].transform.position.x += 1
    XCTAssertEqual(ground.links(among: changed), word, "where it is does not matter")
    // Neither does what it does later on.
    func keyed(_ values: [Float]) throws -> String? {
      let keys = ["Turn": values.enumerated().map { RigKey(Float($0.offset), $0.element) }]
      changed[0].assembly = try AssemblyInstance(try XCTUnwrap(cart.assembly).definition, keys: keys)
      return ground.links(among: changed)
    }
    let start = try keyed([10, 20])
    XCTAssertNotEqual(start, word)
    XCTAssertEqual(try keyed([10, 50]), start)
    XCTAssertNotEqual(try keyed([11, 20]), start)
  }

  /// Only the document has them: how it is saved says that an older app cannot draw it.
  func testSavedAndLoaded() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    func version(_ scene: RenderScene) throws -> String? {
      try scene.save(to: file)
      return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").last { $0.hasPrefix("  \"version\"") }.map(String.init)
    }
    let (scene, cart, ground) = try scattered()
    XCTAssertEqual(try version(scene), "  \"version\" : 17")
    let loaded = try RenderScene.load(from: file)
    XCTAssertEqual(loaded.objects.map(\.copies), scene.objects.map(\.copies))
    XCTAssertEqual(try posed(loaded).copyGroups().map(\.objects.count), [2])
    XCTAssertEqual(loaded.hiddenByOperations, [cart.id])

    let (leaf, tree, woods, _, _) = try leaves()
    XCTAssertEqual(try version(RenderScene(objects: [leaf, tree, woods])), "  \"version\" : 17")
    XCTAssertNotEqual(try version(RenderScene(objects: [leaf, tree])), "  \"version\" : 17")
    XCTAssertEqual(try version(RenderScene(objects: [cart])), "  \"version\" : 3")
    XCTAssertNotNil(ground.operations)
  }

  func testHiddenKeptAndBaked() throws {
    let (scene, cart, ground) = try scattered()
    let first = try posed(scene)
    XCTAssertEqual(first.hiddenByOperations, Set([cart.id] + first.objects.filter { $0.body?.root == cart.id }.map(\.id)))
    XCTAssertEqual(first.hiddenByOperations.count, 3)
    let a = first.withCopies(), b = try posed(scene).withCopies()
    XCTAssertEqual(a.scene.objects.map(\.id), b.scene.objects.map(\.id))
    XCTAssertEqual(a.scene.objects.suffix(2).map { $0.mesh?.id }, b.scene.objects.suffix(2).map { $0.mesh?.id })
    XCTAssertEqual(Set(a.scene.objects.map(\.id)).count, a.scene.objects.count)
    XCTAssertEqual(Set(a.owners.values), [ground.id])

    var varied = first
    var g = SurfaceWriter()
    let material = try g.graph(["baseColor": g.ramp(g.varied(), [.init(0, [0.2, 0.4, 0.6]), .init(1, [0.4, 0.8, 1])])]).resolve(SceneMaterial())
    for i in varied.objects.indices where varied.objects[i].body != nil { varied.objects[i].material = material }
    let drawn = varied.withCopies().scene.objects.suffix(2).map(\.variedNumbers)
    XCTAssertEqual(drawn[0], drawn[1], "the parts of one have one number")
    let made = varied.bakeOperations(of: ground.id)
    XCTAssertEqual(made.count, 2)
    let baked = varied.objects.filter { made.contains($0.id) }
    XCTAssertEqual(baked.map { $0.mesh?.copies?.count }, [6, 6])
    XCTAssertEqual(baked.map(\.variedNumbers), drawn)
    XCTAssertEqual(baked.map(\.kin), [[], []])
    XCTAssertNil(baked[0].family)

    // A scene that is edited has the assembly itself, and needs to be told how it stands.
    var edited = scene
    XCTAssertEqual(edited.bakeOperations(of: ground.id, posed: first).count, 2)
    XCTAssertEqual(edited.objects.map(\.name), ["Wheeled", "Ground", "Wheeled / wheel", "Wheeled / flag"])
    XCTAssertEqual(edited.objects.dropFirst(2).map { points($0) }, baked.map { points($0) })
    XCTAssertNotNil(edited.objects[0].assembly)
    XCTAssertTrue(edited.roots.isEmpty)
    XCTAssertNil(edited.objects[1].operations)
  }

  func testWhatIsBeyondTheLimitsIsBoxes() throws {
    var stone = SceneObject(shape: .mesh, name: "Stone", transform: .init(position: [9, 0, 0]), material: SceneMaterial(baseColor: [1, 0, 0]))
    stone.mesh = try self.stone()
    var places = CopyPlaces()
    for i in 0..<10 { places.add([Float(i), 0, 0], simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: 1) }
    let ground = ground(stone.id, places)
    let scene = RenderScene(objects: [stone, ground])
    XCTAssertTrue(scene.boxedCopies.isEmpty)
    XCTAssertEqual(scene.withCopies().scene.objects.count, 3)
    for limits in [CopyLimits(clusters: 4), CopyLimits(allClusters: 4), CopyLimits(places: 6)] {
      let (all, owners) = scene.withCopies(limits)
      XCTAssertEqual(all.objects.count, 4)
      let whole = all.objects[2], box = all.objects[3]
      XCTAssertEqual(whole.mesh?.copies?.count, 4)
      XCTAssertEqual(box.mesh?.copies?.count, 6)
      XCTAssertEqual(box.mesh?.indices.count, 36)
      XCTAssertEqual(box.material, stone.material)
      XCTAssertEqual(owners[box.id], ground.id)
      XCTAssertNotEqual(box.id, whole.id)
      XCTAssertEqual(scene.boxedCopies(limits).map(\.name), ["Stone"])
      XCTAssertEqual(scene.boxedCopies(limits).map(\.count), [6])
      XCTAssertEqual(scene.withCopies(limits).scene.objects[3].mesh?.id, box.mesh?.id)
      // The box stands where the copy would.
      let base = SceneTransform(position: ground.transform.position, rotation: ground.transform.rotation).matrix
      let middle = box.transform.matrix * box.mesh!.copies!.matrix(0) * SIMD4<Float>(0, 0, 0, 1)
      let at = base * SIMD4<Float>(4 + 0.1, 0.15, 0.1, 1)
      XCTAssertLessThan(distance(middle, at), 1e-4)
    }
  }

  func testManyCopiesGoWithoutTheirRelief() throws {
    var stone = SceneObject(shape: .mesh, name: "Stone", transform: .init(position: [9, 0, 0], scale: [2, 2, 2]))
    stone.mesh = try self.stone()
    stone.material.relief = MaterialRelief(depth: 0.001, detail: 0.01)
    let places = placed((0..<10).map { [Float($0), 0, 0] }, sizes: Array(repeating: 1, count: 10)), ground = ground(stone.id, places)
    let scene = RenderScene(objects: [stone, ground])
    XCTAssertEqual(scene.withCopies().scene.objects.map(\.material.relief), [stone.material.relief, nil, stone.material.relief])
    var graph = GeometryGraph.list(), used = scene
    try graph.set(graph.insert(.scatter), "with", .text(stone.id.uuidString))
    try used.objects[1].setOperations(graph)
    used.objects[1].copies = ground.copies
    XCTAssertEqual(used.hiddenByOperations, [stone.id])
    XCTAssertEqual(used.withCopies().scene.objects.map(\.material.relief), [nil, nil, stone.material.relief], "nothing is cut for what is used up")
    XCTAssertTrue(scene.flatCopies.isEmpty)
    // Four times the surface of the mesh, in triangles with sides of a centimetre, 32 of them in a cluster.
    let area = faces.map { f in simd_length(simd_cross(tetrahedron[f[1]] - tetrahedron[f[0]], tetrahedron[f[2]] - tetrahedron[f[0]])) / 2 }.reduce(0, +)
    let cost = 1 + Int(4 * area / (0.433 * 0.0001) / 32)
    XCTAssertGreaterThan(cost, 1000)
    XCTAssertTrue(scene.flatCopies(CopyLimits(clusters: 10 * cost)).isEmpty)
    XCTAssertTrue(scene.flatCopies(CopyLimits(clusters: 10 * cost - 1, relief: 1000)).isEmpty, "the cut is never finer than there is room for")
    for (limits, shown) in [(CopyLimits(clusters: 10 * cost - 1), 10), (CopyLimits(clusters: 4), 4)] {
      XCTAssertEqual(scene.flatCopies(limits), ["Stone"])
      let made = scene.withCopies(limits).scene.objects.dropFirst(2)
      XCTAssertEqual(made.first?.mesh?.copies?.count, shown)
      XCTAssertEqual(made.map(\.material.relief), shown == 10 ? [nil] : [nil, nil], "neither has a box")
      XCTAssertEqual(scene.boxedCopies(limits).map(\.count), shown == 10 ? [] : [6])
    }
    XCTAssertEqual(scene.copyGroups()[0].objects[0].material.relief, stone.material.relief, "for a renderer that keeps them once")
  }
}
