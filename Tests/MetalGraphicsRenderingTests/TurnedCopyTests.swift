import Metal
import MetalGraphicsEffects
import MetalGraphicsGeometry
import MetalGraphicsNodes
import XCTest
import simd

@_spi(MeshletTesting) @testable import MetalGraphicsRendering

/// Copies that each have a turn and a size look, shade and are met by rays as the same objects one by one.
final class TurnedCopyTests: ScenePixelsTestCase {
  /// Four corners, no two alike, so that every turn shows.
  private func stone(_ copies: PointCloud? = nil) throws -> SceneMesh {
    let p: [SIMD3<Float>] = [[-0.3, -0.2, -0.3], [0.5, -0.2, -0.1], [-0.1, -0.2, 0.5], [0, 0.5, 0]]
    let faces: [[Int]] = [[0, 1, 2], [0, 3, 1], [1, 3, 2], [2, 3, 0]]
    let corners = faces.flatMap { $0.map { p[$0] } }
    return try SceneMesh(positions: corners, uv: corners.map { [$0.x, $0.z] }, indices: (0..<12).map(UInt32.init), copies: copies)
  }

  private let transforms = [SceneTransform(position: [-1, 0, 0], rotation: [20, 50, -70], scale: .init(repeating: 0.7)),
                            SceneTransform(position: [0.1, 0.3, 0.4], rotation: [160, -20, 30], scale: .init(repeating: 1.1)),
                            SceneTransform(position: [1.1, -0.2, -0.3], rotation: [-60, 10, 200], scale: .init(repeating: 1.4))]

  private func places(_ transforms: [SceneTransform]) -> CopyPlaces {
    var places = CopyPlaces()
    for t in transforms {
      let m = t.matrix
      let axes = simd_float3x3(columns: (normalize(m.columns.0.xyz), normalize(m.columns.1.xyz), normalize(m.columns.2.xyz)))
      places.add(t.position, simd_quatf(axes), size: t.scale.x)
    }
    return places
  }

  private func scenes(_ material: SceneMaterial = SceneMaterial(baseColor: [0.7, 0.4, 0.2]), under owner: SceneTransform? = nil) throws -> (copies: RenderScene, single: RenderScene) {
    let floor = SceneObject(shape: .plane, transform: .init(position: [0, -0.9, 0], scale: [6, 1, 6]))
    var many = SceneObject(shape: .mesh, transform: owner ?? SceneTransform(), material: material)
    many.mesh = try stone(.placed(places(transforms)))
    let mesh = try stone()
    let single = transforms.map { t in
      var object = SceneObject(shape: .mesh, transform: t, material: material)
      object.mesh = mesh
      return object
    }
    // One plain object and one with places without a turn, before and after.
    var row = SceneObject(shape: .mesh, transform: .init(position: [0, 0.9, 0], scale: .init(repeating: 0.4)))
    row.mesh = try stone(.points([[-1, 0, 0], [1, 0, 0]]))
    return (RenderScene(objects: [floor, many, row]), RenderScene(objects: [floor] + single + [row]))
  }

  func testDrawnAsOneByOne() throws {
    let gpu = try gpu(), (copies, single) = try scenes()
    for (mode, shading) in [(StudioMode.classic, SceneShading.lit), (.realtime, .lit), (.pathTraced, .lit), (.classic, .normals), (.realtime, .wireframe), (.classic, .xray)] {
      let a = try pixels(gpu, copies, mode, shading), b = try pixels(gpu, single, mode, shading)
      XCTAssertLessThan(different(a, b), 12, "\(mode) \(shading)")
      XCTAssertGreaterThan(Set(a).count, 8)
    }
  }

  /// With very many copies rays find what shows. That gives the same picture, and the same depth for what is drawn over it.
  func testSeenByRaysAsDrawn() throws {
    let gpu = try gpu(), (copies, _) = try scenes()
    gpu.storeDepthForComparison = true
    func shown(_ crowd: Int, _ mode: StudioMode) throws -> (picture: [UInt8], depth: [Float]) {
      gpu.crowd = crowd
      let picture = try pixels(gpu, copies, mode, .lit)
      XCTAssertEqual(gpu.backend == "traced", crowd == 0)
      return (picture, try depths(try XCTUnwrap(gpu.comparisonDepth)))
    }
    for mode in [StudioMode.classic, .realtime] {
      let drawn = try shown(.max, mode), traced = try shown(0, mode)
      XCTAssertLessThan(different(drawn.picture, traced.picture), 40, "\(mode)")
      XCTAssertLessThan(zip(drawn.depth, traced.depth).count { abs($0 - $1) > 1e-3 }, 40, "\(mode)")
      XCTAssertGreaterThan(drawn.depth.count { $0 < 1 }, 5000)
      XCTAssertGreaterThan(drawn.depth.count { $0 == 1 }, 1000)
    }
  }

  func testPatternsAndBumpsLieOnEachCopy() throws {
    let gpu = try gpu()
    for bumps in [false, true] {
      var g = SurfaceWriter()
      let bands = g.bands(scale: 9, angle: 20, fill: 0.5, softness: bumps ? 1 : 0, lay: .flat, axis: [0, 1, 0])
      var finish = SurfaceFinish(color: [0.6, 0.6, 0.6], roughness: 0.6, metallic: 0)
      finish.graph = g.graph(bumps
        ? ["baseColor": g.color([0.6, 0.6, 0.6]), "roughness": g.number(0.6), "height": g.times(bands, g.number(0.03))]
        : ["baseColor": g.mixed(g.color([0.05, 0.05, 0.05]), g.color([0.9, 0.9, 0.9]), bands), "roughness": g.number(0.6)])
      let (copies, single) = try scenes(try SceneMaterial(finish))
      for mode in [StudioMode.classic, .realtime, .pathTraced] {
        gpu.crowd = 20_000
        let a = try pixels(gpu, copies, mode, .lit), b = try pixels(gpu, single, mode, .lit)
        XCTAssertLessThan(different(a, b), 60, "\(mode) \(bumps)")
        gpu.crowd = 0
        XCTAssertLessThan(different(try pixels(gpu, copies, mode, .lit), b), 60, "\(mode) \(bumps) by rays")
      }
    }
  }

  func testPickedAsOneByOne() throws {
    let gpu = try gpu(), (copies, single) = try scenes()
    let camera = OrbitCamera(target: .zero, distance: 4, yaw: 0.4, pitch: 0.3), size = SIMD2<Float>(200, 150)
    let many = copies.objects[1].id, ones = Set(single.objects[1...3].map(\.id))
    var met = 0
    for y in stride(from: Float(5), to: 150, by: 10) {
      for x in stride(from: Float(5), to: 200, by: 10) {
        let a = camera.hit(at: [x, y], viewportSize: size, scene: copies), b = camera.hit(at: [x, y], viewportSize: size, scene: single)
        XCTAssertEqual(a?.id == many, b.map { ones.contains($0.id) } ?? false)
        if let a, let b { XCTAssertLessThan(distance(a.point, b.point), 1e-3) }
        if a?.id == many { met += 1 }
        if (Int(x) + Int(y)) % 50 == 0 {
          let through = try gpu.selectThrough(scene: copies, camera: camera, viewportSize: size, from: [x, y], to: [x + 1, y + 1])
          let alone = try gpu.selectThrough(scene: single, camera: camera, viewportSize: size, from: [x, y], to: [x + 1, y + 1])
          XCTAssertEqual(through.contains(many), !ones.isDisjoint(with: alone))
        }
      }
    }
    XCTAssertGreaterThan(met, 20)
  }

  /// A slab with stones that Scatter set on it, and the stone.
  private func scattered(_ settings: [String: WiredValue] = [:]) throws -> RenderScene {
    var slab = SceneObject(shape: .cube, name: "Slab", transform: .init(position: [0.1, -0.4, 0], rotation: [0, 30, 10], scale: [2, 0.2, 1.6]))
    var stone = SceneObject(shape: .mesh, name: "Stone", transform: .init(position: [9, 0, 0], rotation: [15, 0, 40], scale: [0.5, 0.35, -0.4]),
                            material: SceneMaterial(baseColor: [0.7, 0.4, 0.2]))
    stone.mesh = try stone_()
    var graph = GeometryGraph.list()
    let step = try graph.insert(.scatter)
    for (name, value) in ["with": .text(stone.id.uuidString), "number": .number(12), "seed": .number(3)].merging(settings, uniquingKeysWith: { $1 }) { try graph.set(step, name, value) }
    try slab.setOperations(graph)
    try slab.workOut(GeometryCook(), among: [slab, stone])
    return RenderScene(objects: [slab, stone])
  }
  private func stone_() throws -> SceneMesh { try stone() }

  /// Every copy as an object of its own.
  private func apart(_ scene: RenderScene) throws -> RenderScene {
    var out = scene
    let slab = scene.objects[0], stone = scene.objects[1], places = try XCTUnwrap(slab.copies.first).places
    let mesh = try XCTUnwrap(stone.scaledMesh())
    out.objects[0].bakeOperations()
    out.objects.remove(at: 1)
    let home = simd_float4x4(translationOf: slab.transform.position) * simd_float4x4(slab.transform.turn)
    for i in 0..<places.count {
      let m = home * places.matrix(i)
      var one = SceneObject(shape: .mesh, material: stone.material)
      one.mesh = try SceneMesh(positions: mesh.positions.map { p in let q = m * SIMD4(p, 1); return q.xyz },
                               normals: mesh.normals.map { n in normalize((m * SIMD4(n, 0)).xyz) }, uv: mesh.uv, indices: mesh.indices)
      out.objects.append(one)
    }
    return out
  }

  func testWhatScatterMakesIsDrawnPickedAndHiddenWithItsObject() throws {
    let gpu = try gpu(), scene = try scattered(), single = try apart(scene), slab = scene.objects[0].id
    XCTAssertEqual(scene.objects[0].copies.map(\.places.count), [12])
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      XCTAssertLessThan(different(try pixels(gpu, scene, mode, .lit), try pixels(gpu, single, mode, .lit)), 25, "\(mode)")
    }
    let camera = OrbitCamera(target: .zero, distance: 4, yaw: 0.4, pitch: 0.3), size = SIMD2<Float>(200, 150)
    var above = 0
    for y in stride(from: Float(5), to: 150, by: 6) {
      for x in stride(from: Float(5), to: 200, by: 6) {
        let a = camera.hit(at: [x, y], viewportSize: size, scene: scene), b = camera.hit(at: [x, y], viewportSize: size, scene: single)
        XCTAssertEqual(a == nil, b == nil)
        if let a { XCTAssertEqual(a.id, slab) }
        if let a, let b { XCTAssertLessThan(distance(a.point, b.point), 1e-3) }
        if b != nil, b?.id != slab { above += 1 }
      }
    }
    XCTAssertGreaterThan(above, 10)
    XCTAssertEqual(try gpu.selectThrough(scene: scene, camera: camera, viewportSize: size, from: .zero, to: size), [slab])
    var options = SceneDrawOptions(grid: false)
    options.hidden = [slab]
    let empty = try gpu.render(scene: scene, camera: camera, selected: nil, options: options, pixelSize: [64, 48])
    XCTAssertTrue(try XCTUnwrap(empty.readyEvent).wait(untilSignaledValue: empty.readyValue, timeoutMS: 10000))
    XCTAssertEqual(Set(stride(from: 0, to: 64 * 48 * 4, by: 4).map { try! picture(empty.texture)[$0] }.prefix(3)).count, 1)
    // The outline goes around the copies too.
    let marked = different(try pixels(gpu, scene, .classic, .lit, selected: slab), try pixels(gpu, scene, .classic, .lit))
    let alone = different(try pixels(gpu, single, .classic, .lit, selected: slab), try pixels(gpu, single, .classic, .lit))
    XCTAssertGreaterThan(marked, alone + 50)
  }

  /// Where stones from `places` are after a while, each on a way of its own.
  private func fallen(_ places: CopyPlaces, _ t: Float) -> CopyPlaces {
    var out = CopyPlaces()
    for i in 0..<places.count {
      let way = simd_quatf(angle: Float(i % 7) * t, axis: normalize([Float(i % 3) - 1, 1, 0.3]))
      out.add(places.positions[i] + [0, t * Float(1 + i % 4), t * Float(i % 5 - 2) * 0.4], way * places.turn(i), size: places.size(i), name: places.names.isEmpty ? nil : places.name(i))
    }
    return out
  }

  /// What moves copies does not make anything of them anew, and shows, picks and marks them where they are by then.
  func testCopiesThatFallAreWhereTheyFell() throws {
    let gpu = try gpu(), other = try self.gpu()
    var scene = try scattered(["number": .number(40)])
    // Beside places without a turn, one after the other and in a grid that the GPU works out.
    var row = SceneObject(shape: .mesh, transform: .init(position: [0, 1.1, 0], scale: .init(repeating: 0.3)))
    row.mesh = try stone(.points([[-2, 0, 0], [2, 0, 0]]))
    var grid = SceneObject(shape: .mesh, transform: .init(position: [0, -0.9, 0], scale: .init(repeating: 0.3)))
    grid.mesh = try stone(.grid(columns: 5, rows: 3, spacing: 1.5))
    scene.objects += [row, grid]
    let slab = scene.objects[0].id, set = try XCTUnwrap(scene.objects[0].copies.first)
    let ways: [Float] = [0.1, 0.25]
    let falling = ways.map { t in
      var now = scene
      now.objects[0].copies = [set.moved(to: fallen(set.places, t))]
      return now
    }
    let made = ways.map { t in
      var there = scene
      there.objects[0].copies = [ObjectCopies(of: set.of, places: fallen(set.places, t))]
      return there
    }
    for (mode, shading, crowd) in [(StudioMode.classic, SceneShading.lit, 20_000), (.realtime, .lit, 20_000), (.realtime, .lit, 0), (.pathTraced, .lit, 20_000), (.classic, .normals, 20_000)] {
      (gpu.crowd, other.crowd) = (crowd, crowd)
      let first = try pixels(gpu, scene, mode, shading, selected: slab), builds = gpu.geometryBuilds
      // Often enough that every one of the frames that are on their way has had its turn.
      for round in 0..<3 {
        for k in ways.indices {
          let now = try pixels(gpu, falling[k], mode, shading, selected: slab)
          if round < 2 { continue }
          let there = try pixels(other, made[k], mode, shading, selected: slab)
          XCTAssertLessThan(different(now, there), 12, "\(mode) \(shading) \(crowd)")
          XCTAssertGreaterThan(different(now, first), 400, "\(mode) \(shading) \(crowd)")
        }
      }
      XCTAssertEqual(try pixels(gpu, scene, mode, shading, selected: slab), first, "\(mode) \(shading) \(crowd)")
      XCTAssertEqual(gpu.geometryBuilds, builds)
    }
    let camera = OrbitCamera(target: .zero, distance: 4, yaw: 0.4, pitch: 0.3), size = SIMD2<Float>(200, 150)
    for y in stride(from: Float(5), to: 150, by: 6) {
      for x in stride(from: Float(5), to: 200, by: 6) {
        let a = camera.hit(at: [x, y], viewportSize: size, scene: falling[1]), b = camera.hit(at: [x, y], viewportSize: size, scene: made[1])
        XCTAssertEqual(a?.id, b?.id)
        if let a, let b { XCTAssertLessThan(distance(a.point, b.point), 1e-3) }
      }
    }
    // Those that rose the highest are met by themselves, after a frame that showed them there and after one that did not.
    _ = try pixels(gpu, falling[1], .realtime)
    for scene in [falling[1], falling[0]] {
      let top = SIMD2<Float>(70, 5), through = try gpu.selectThrough(scene: scene, camera: camera, viewportSize: size, from: top, to: [130, 40])
      let there = try other.selectThrough(scene: scene == falling[1] ? made[1] : made[0], camera: camera, viewportSize: size, from: top, to: [130, 40])
      XCTAssertEqual(through, there)
    }
  }

  /// A renderer that sees them for the first time while they fall has them at rest afterwards, too.
  func testCopiesSeenFirstWhileTheyFall() throws {
    let gpu = try gpu(), scene = try scattered(["number": .number(40)]), set = try XCTUnwrap(scene.objects[0].copies.first)
    var now = scene
    now.objects[0].copies = [set.moved(to: fallen(set.places, 0.25))]
    _ = try pixels(gpu, now, .realtime)
    let builds = gpu.geometryBuilds, still = try pixels(gpu, scene, .realtime)
    XCTAssertEqual(gpu.geometryBuilds, builds)
    XCTAssertLessThan(different(still, try pixels(try self.gpu(), scene, .realtime)), 12)
  }

  /// Only what is drawn knows that something fell.
  func testAFileHasCopiesWhereTheyWerePut() throws {
    let scene = try scattered(), set = try XCTUnwrap(scene.objects[0].copies.first)
    let moved = set.moved(to: fallen(set.places, 0.25))
    XCTAssertNotEqual(moved, set)
    XCTAssertEqual(moved.atRest, set)
    XCTAssertEqual(moved.moved(to: set.places), set)
    XCTAssertEqual(moved.moved(to: fallen(set.places, 0.1)).atRest, set)
    XCTAssertEqual(try JSONDecoder().decode(ObjectCopies.self, from: JSONEncoder().encode(moved)).places, set.places)
    XCTAssertEqual(moved.moved(to: moved.places), moved)
  }

  func testScatterFollowsAndIsKeptAndBaked() throws {
    let cook = GeometryCook()
    var scene = try scattered()
    let slab = scene.objects[0].id, links = scene.objects[0].links(among: scene.objects)
    XCTAssertNotNil(links)
    XCTAssertEqual(scene.hiddenByOperations, [scene.objects[1].id])
    XCTAssertEqual(scene.objects[0].usedObjects, [scene.objects[1].id])
    // Moving either changes nothing; the size of the stone does, and that of the slab.
    var moved = scene.objects
    moved[1].transform.position = [1, 2, 3]
    moved[0].transform.position = [3, 2, 1]
    XCTAssertEqual(moved[0].links(among: moved), links)
    moved[1].transform.scale.y = 2
    XCTAssertNotEqual(moved[0].links(among: moved), links)
    moved[1].transform = scene.objects[1].transform
    moved[0].transform.scale.x = 3
    XCTAssertNotEqual(moved[0].links(among: moved), links)
    // The same places stay the same for the renderer.
    let before = scene.withCopies().scene.objects.last
    try scene.objects[0].workOut(cook, among: scene.objects)
    XCTAssertEqual(scene.withCopies().scene.objects.last?.mesh?.id, before?.mesh?.id)
    XCTAssertEqual(scene.withCopies().scene.objects.last?.id, before?.id)
    scene.objects[1].material.baseColor = [0, 1, 0]
    XCTAssertEqual(scene.withCopies().scene.objects.last?.material.baseColor, [0, 1, 0])
    // In a file, and as a mesh of its own.
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).scene")
    defer { try? FileManager.default.removeItem(at: url) }
    try scene.save(to: url)
    let loaded = try RenderScene.load(from: url)
    XCTAssertEqual(loaded.objects[0].copies, scene.objects[0].copies)
    let made = scene.bakeOperations(of: slab)
    XCTAssertEqual(made.count, 1)
    XCTAssertEqual(scene.objects.map(\.name), ["Slab", "Stone", "Stone"])
    XCTAssertNil(scene.objects[0].operations)
    XCTAssertEqual(scene.objects[0].copies, [])
    XCTAssertEqual(scene.objects[1].mesh?.copies?.count, 12)
    XCTAssertEqual(scene.objects[1].transform.scale, .one)
    try scene.save(to: url)
    XCTAssertEqual(try RenderScene.load(from: url).objects[1].mesh?.copies, scene.objects[1].mesh?.copies)
    XCTAssertEqual(scene.withCopies().owners, [:])
  }

  func testWhatCannotBeCopied() throws {
    var scene = try scattered()
    var graph = GeometryGraph.list()
    let step = try graph.insert(.scatter)
    try graph.set(step, "with", .text(scene.objects[0].id.uuidString))
    var third = SceneObject(shape: .cube)
    try third.setOperations(graph)
    scene.objects.append(third)
    // What has copies on it is copied with them; only what has no mesh of its own is not.
    XCTAssertEqual(try scene.objects[2].result(GeometryCook(), among: scene.objects).copies.map(\.places.count), [200])
    scene.objects[0].effect = EffectGraph()
    XCTAssertThrowsError(try scene.objects[2].result(GeometryCook(), among: scene.objects)) {
      XCTAssertEqual(($0 as? StepFault)?.fault.message, "An effect has no mesh to work on.")
    }
    // An object that is gone takes its copies with it.
    scene.objects.remove(at: 1)
    XCTAssertEqual(scene.withCopies().scene.objects.count, 2)
  }

  /// COPY_BENCH=1: what a frame costs with 100,000 stones of three kinds.
  func testBench() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["COPY_BENCH"] != nil)
    let gpu = try gpu()
    var hill = SceneObject(shape: .mesh, name: "Hill", material: SceneMaterial(baseColor: [0.3, 0.4, 0.2]))
    var ground = try PolyMesh.made(.grid, ["width": .number(60), "depth": .number(60), "columns": .number(200), "rows": .number(200)])
    for i in ground.positions.indices { let p = ground.positions[i]; ground.positions[i].y = 6 * exp(-(p.x * p.x + p.z * p.z) / 200) + 0.3 * sin(p.x) * cos(p.z * 0.7) }
    hill.mesh = try SceneMesh(ground)
    let rough = Int(ProcessInfo.processInfo.environment["COPY_LEVEL"] ?? "8")!
    let stones = try (0..<3).map { k in
      var ball = try PolyMesh.made(.sphere, ["segments": .number(Double(2 * rough)), "rings": .number(Double(rough))])
      for i in ball.positions.indices { let p = ball.positions[i]; ball.positions[i] *= 1 + 0.2 * sin(p.x * 9 + Float(k)) * cos(p.y * 7 - p.z * 5) }
      var stone = SceneObject(shape: .mesh, name: "Stone \(k)", transform: .init(position: [40, 0, 0], scale: [0.18, 0.11, 0.14]), material: SceneMaterial(baseColor: [0.5, 0.45, 0.4]))
      stone.mesh = try SceneMesh(ball)
      return stone
    }
    var graph = GeometryGraph.list()
    let step = try graph.insert(.scatter)
    for (name, value) in ["with": .text(stones[0].id.uuidString), "second": .text(stones[1].id.uuidString), "third": .text(stones[2].id.uuidString),
                          "number": .number(100_000), "distance": .number(0.06)] as [String: WiredValue] { try graph.set(step, name, value) }
    try hill.setOperations(graph)
    let clock = ContinuousClock()
    var note: String?
    print("COPY work", try clock.measure { note = try hill.workOut(GeometryCook(), among: [hill] + stones)?.steps[step]?.note }, note ?? "", hill.copies.map(\.places.count))
    let scene = RenderScene(objects: [hill] + stones)
    for mode in [StudioMode.classic, .realtime] {
      for far in [Float(70), 25, 8] {
        var options = SceneDrawOptions(grid: false)
        options.studio.mode = mode
        var cpu = [Double](), times = [Double]()
        for i in 0..<40 {
          let camera = OrbitCamera(target: [0, 4, 0], distance: far, yaw: Float(i) * 0.02, pitch: 0.4)
          let t = clock.now
          let frame = try gpu.render(scene: scene, camera: camera, selected: nil, options: options, pixelSize: [1920, 1080])
          cpu.append(Double((clock.now - t).components.attoseconds) * 1e-15 + Double((clock.now - t).components.seconds) * 1000)
          XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 20000))
          usleep(2000)
          if i > 5, let ms = gpu.lastGPUTimeMilliseconds { times.append(ms) }
        }
        let first = cpu[0]
        cpu.removeFirst(6)
        print("COPY", mode, far, "gpu", times.sorted()[times.count / 2], "worst", times.max()!, "cpu", cpu.sorted()[cpu.count / 2], "first", first, gpu.backend)
        XCTAssertLessThan(times.sorted()[times.count / 2] + cpu.sorted()[cpu.count / 2], 16.6, "60 frames a second")
      }
    }
    // The hill goes somewhere else in every frame, and all the stones with it.
    var moved = scene, cpu = [Double](), times = [Double]()
    for i in 0..<20 {
      moved.objects[0].transform.position.x = Float(i) * 0.1
      let t = clock.now
      let frame = try gpu.render(scene: moved, camera: OrbitCamera(target: [0, 4, 0], distance: 25, yaw: 0, pitch: 0.4), selected: moved.objects[0].id,
                                 options: SceneDrawOptions(grid: false), pixelSize: [1920, 1080])
      cpu.append(Double((clock.now - t).components.attoseconds) * 1e-15)
      XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 20000))
      usleep(2000)
      if let ms = gpu.lastGPUTimeMilliseconds { times.append(ms) }
    }
    print("COPY moving", "gpu", times.sorted()[times.count / 2], "cpu", cpu.sorted()[cpu.count / 2])
  }

  func testRaysFindTheSameCopyAsALookAtEach() {
    var places = CopyPlaces()
    // The same rays every time: one that only grazes a ball is a matter of rounding.
    struct Same: RandomNumberGenerator {
      var state: UInt64 = 5
      mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        let mixed = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
        return mixed ^ (mixed >> 27)
      }
    }
    var random = Same()
    for _ in 0..<3000 {
      let q = simd_quatf(angle: .random(in: 0...6, using: &random), axis: normalize(SIMD3(Float.random(in: -1...1, using: &random), 0.3, .random(in: -1...1, using: &random))))
      places.add([.random(in: -20...20, using: &random), .random(in: -1...1, using: &random), .random(in: -20...20, using: &random)], q, size: .random(in: 0.2...2, using: &random))
    }
    func ball(_ o: SIMD3<Float>, _ d: SIMD3<Float>) -> Float? {
      let a = dot(d, d), b = dot(o, d), root = b * b - a * (dot(o, o) - 0.01)
      return root < 0 || (-b - root.squareRoot()) / a < 0 ? nil : (-b - root.squareRoot()) / a
    }
    let rays = CopyRays(places, .init(repeating: -0.1), .init(repeating: 0.1)), low = SIMD3<Float>(repeating: -0.1)
    var met = 0
    for _ in 0..<300 {
      let o = SIMD3<Float>(.random(in: -20...20, using: &random), 10, .random(in: -20...20, using: &random))
      let d = normalize(SIMD3<Float>(.random(in: -1...1, using: &random), -1, .random(in: -1...1, using: &random)))
      let each = (0..<places.count).compactMap { i -> Float? in
        let back = places.matrix(i).inverse, a = back * SIMD4(o, 1), b = back * SIMD4(d, 0)
        return ball([a.x, a.y, a.z], [b.x, b.y, b.z])
      }.min()
      let found = rays.hit(o, d, ball)
      XCTAssertEqual(found == nil, each == nil)
      XCTAssertEqual(places.hit(o, d, low, -low, ball), found)
      if let found, let each { XCTAssertEqual(found, each, accuracy: 1e-3); met += 1 }
    }
    XCTAssertGreaterThan(met, 5)
  }
}

private extension SIMD4<Float> { var xyz: SIMD3<Float> { [x, y, z] } }

private extension simd_float4x4 {
  init(translationOf p: SIMD3<Float>) { self = matrix_identity_float4x4; columns.3 = SIMD4(p, 1) }
}
