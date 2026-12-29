import Metal
import MetalGraphicsGeometry
import MetalGraphicsNodes
@testable import MetalGraphicsRendering
import XCTest
import simd

final class SceneLampsTests: XCTestCase {
  private func turned(_ degrees: Float, _ axis: SIMD3<Float>) -> simd_quatf { simd_quatf(angle: degrees * .pi / 180, axis: axis) }

  /// As `SceneTransform` says it turns: around X, then Y, then Z.
  private func euler(_ degrees: SIMD3<Float>) -> simd_quatf { turned(degrees.z, [0, 0, 1]) * turned(degrees.y, [0, 1, 0]) * turned(degrees.x, [1, 0, 0]) }

  private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float = 1e-4, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThan(simd_distance(a, b), tolerance, "\(a) is not \(b)", file: file, line: line)
  }

  private func lamp(_ kind: SceneLightKind = .spot, position: SIMD3<Float> = [1, 0, 0], direction: SIMD3<Float> = [0, 0, -1], intensity: Float = 20,
                    on mount: LampMount? = nil) -> SceneLight {
    var light = SceneLight(kind: kind, direction: direction, position: position, color: [1, 1, 1], intensity: intensity)
    light.mount = mount
    return light
  }

  // MARK: Where lamps stand

  func testALampOnAnObjectIsMovedTurnedAndScaledWithIt() throws {
    let cube = SceneObject(shape: .cube, transform: .init(position: [1, 2, 3], rotation: [0, 90, 0], scale: .init(repeating: 2)))
    let scene = RenderScene(objects: [cube], lights: [lamp(on: LampMount(cube.id))])
    let place = try XCTUnwrap(scene.lampPlaces().first)
    // Round y by 90 degrees x goes to -z and z to x.
    close(place.position, [1, 2, 1])
    close(place.direction, [-1, 0, 0])
    XCTAssertEqual(simd_length(place.direction), 1, accuracy: 1e-5)
  }

  func testALampOnNothingKeepsItsNumbers() {
    let scene = RenderScene(objects: [SceneObject(shape: .cube, transform: .init(position: [5, 5, 5]))], lights: [lamp(position: [1, 2, 3], direction: [0, -1, 0])])
    XCTAssertEqual(scene.lampPlaces().map(\.position), [[1, 2, 3]])
    XCTAssertEqual(scene.lampPlaces().map(\.direction), [[0, -1, 0]])
    XCTAssertEqual(scene.lampPlaces().map(\.light), [0])
  }

  func testALampOnAStretchedThingIsOnlyTurned() throws {
    let transform = SceneTransform(position: [1, -2, 0.5], rotation: [30, -40, 55], scale: [3, 0.5, 2])
    let cube = SceneObject(shape: .cube, transform: transform)
    var light = lamp(direction: [1, 2, -1], on: LampMount(cube.id))
    light.roll = 25
    let place = try XCTUnwrap(RenderScene(objects: [cube], lights: [light]).lampPlaces().first)
    close(place.direction, simd_normalize(euler(transform.rotation).act(transform.scale * simd_normalize([1, 2, -1]))))
    XCTAssertEqual(simd_length(place.direction), 1, accuracy: 1e-5)
    XCTAssertEqual(simd_length(place.left), 1, accuracy: 1e-5)
    XCTAssertEqual(simd_dot(place.left, place.direction), 0, accuracy: 1e-5)
  }

  private func arm() throws -> AssemblyDefinition {
    try AssemblyDefinition(source: "", recipe: Assembly("Arm") {
      Joint("shoulder")
      Joint("elbow", parent: "shoulder", at: [0, -0.3, 0])
      Part("palm", .box, on: "elbow", size: [0.1, 0.2, 0.3])
    })
  }

  func testALampOnAPartGoesWithIt() throws {
    var root = SceneObject(shape: .cube, transform: .init(position: [1, 2, 3], rotation: [0, 0, 90]))
    root.assembly = try AssemblyInstance(arm())
    let pose = try AssemblyPose(try XCTUnwrap(root.assembly), root: root)
    func place(_ transform: SceneTransform) throws -> LampPlace {
      pose.evaluate(transform, tick: 0)
      XCTAssertEqual(pose.objects.map(\.id), [AssemblyDefinition.objectID(of: "palm", in: root.id)])
      let scene = RenderScene(objects: pose.objects, lights: [lamp(direction: [1, 0, 0], on: LampMount(root.id, part: "palm"))])
      return try XCTUnwrap(scene.lampPlaces().first)
    }
    // Round z by 90 degrees x goes to y and -y to x. The palm hangs 0.3 under the root and is 0.1 wide, which its lamp's place is scaled by.
    let first = try place(root.transform)
    close(first.position, [1.3, 2.1, 3])
    close(first.direction, [0, 1, 0])
    var moved = root.transform
    moved.position.x += 4
    close(try place(moved).position, [5.3, 2.1, 3])
  }

  func testAPartThatIsNotThereHasNoLampAndTheOthersKeepTheirs() throws {
    let root = SceneObject(shape: .cube)
    let pose = try AssemblyPose(AssemblyInstance(arm()), root: root)
    pose.evaluate(root.transform, tick: 0)
    let scene = RenderScene(objects: pose.objects, lights: [lamp(on: LampMount(root.id, part: "thumb")), lamp(on: LampMount(root.id, part: "palm")), lamp()])
    XCTAssertEqual(scene.lampPlaces().map(\.light), [1, 2])
  }

  // MARK: Copies

  /// Four corners, no two alike, so that every turn shows.
  private func stone(_ copies: PointCloud? = nil) throws -> SceneMesh {
    let p: [SIMD3<Float>] = [[-0.3, -0.2, -0.3], [0.5, -0.2, -0.1], [-0.1, -0.2, 0.5], [0, 0.5, 0]]
    let faces: [[Int]] = [[0, 1, 2], [0, 3, 1], [1, 3, 2], [2, 3, 0]]
    let corners = faces.flatMap { $0.map { p[$0] } }
    return try SceneMesh(positions: corners, uv: corners.map { [$0.x, $0.z] }, indices: (0..<12).map(UInt32.init), copies: copies)
  }

  func testALampOnAMeshWithCopiesIsOnEveryCopy() throws {
    let at: [SIMD3<Float>] = [[-1, 0, 0], [0.1, 0.3, 0.4], [1.1, -0.2, -0.3]], sizes: [Float] = [0.5, 1, 2]
    let turns = [turned(50, [0, 1, 0]), turned(-70, simd_normalize([1, 1, 0])), turned(160, [0, 0, 1])]
    var places = CopyPlaces()
    for i in 0..<3 { places.add(at[i], turns[i], size: sizes[i]) }
    var many = SceneObject(shape: .mesh, transform: .init(position: [1, 2, 3], rotation: [0, 90, 0], scale: .init(repeating: 2)))
    many.mesh = try stone(.placed(places))
    let point: SIMD3<Float> = [0.5, -0.2, -0.1]
    let found = RenderScene(objects: [many], lights: [lamp(position: point, on: LampMount(many.id))]).lampPlaces()
    XCTAssertEqual(found.map(\.light), [0, 0, 0])
    guard found.count == 3 else { return }
    let home = turned(90, [0, 1, 0])
    for i in 0..<3 {
      close(found[i].position, [1, 2, 3] + home.act(2 * (at[i] + turns[i].act(point * sizes[i]))))
      close(found[i].direction, home.act(turns[i].act([0, 0, -1])))
    }
  }

  /// A slab with stones that Scatter set on it, and the stone.
  private func scattered(hide: Bool) throws -> RenderScene {
    var slab = SceneObject(shape: .cube, name: "Slab", transform: .init(position: [0.1, -0.4, 0], rotation: [0, 30, 10], scale: [2, 0.2, 1.6]))
    var rock = SceneObject(shape: .mesh, name: "Stone", transform: .init(position: [9, 0, 0], rotation: [15, 0, 40], scale: [0.5, 0.35, -0.4]))
    rock.mesh = try stone()
    var graph = GeometryGraph.list()
    let step = try graph.insert(.scatter)
    for (name, value) in ["with": .text(rock.id.uuidString), "number": .number(12), "seed": .number(3), "hide": .flag(hide)] as [String: WiredValue] {
      try graph.set(step, name, value)
    }
    try slab.setOperations(graph)
    try slab.workOut(GeometryCook(), among: [slab, rock])
    return RenderScene(objects: [slab, rock])
  }

  /// Where a point of the stone's mesh, and a way from it, lie on each copy of the scene laid out.
  private func laidOut(_ scene: RenderScene, corner: Int, way: SIMD3<Float>) throws -> [(position: SIMD3<Float>, direction: SIMD3<Float>)] {
    let laid = scene.withCopies().scene
    XCTAssertEqual(laid.objects.count, 3)
    let made = laid.objects[2], mesh = try XCTUnwrap(made.mesh), copies = try XCTUnwrap(mesh.copies)
    return (0..<copies.count).map { i in
      let m = made.transform.matrix * copies.matrix(i), p = m * SIMD4(mesh.positions[corner], 1), d = m * SIMD4(way * scene.objects[1].transform.scale, 0)
      return ([p.x, p.y, p.z], simd_normalize([d.x, d.y, d.z]))
    }
  }

  private func onStone(_ scene: RenderScene) throws -> [LampPlace] {
    var scene = scene
    let point = try XCTUnwrap(scene.objects[1].mesh).positions[1]
    scene.lights = [lamp(position: point, on: LampMount(scene.objects[1].id))]
    return scene.lampPlaces()
  }

  func testALampOnWhatOperationsCopyIsOnEveryCopy() throws {
    let scene = try scattered(hide: true), expected = try laidOut(scene, corner: 1, way: [0, 0, -1]), found = try onStone(scene)
    XCTAssertEqual(expected.count, 12)
    // The stone itself is used up: it has no lamp of its own.
    XCTAssertEqual(scene.hiddenByOperations, [scene.objects[1].id])
    XCTAssertEqual(found.count, 12)
    for (place, there) in zip(found, expected) {
      close(place.position, there.position)
      close(place.direction, there.direction)
    }
  }

  func testAnObjectThatIsCopiedAndShownHasItsLampToo() throws {
    let scene = try scattered(hide: false), rock = scene.objects[1], found = try onStone(scene)
    XCTAssertEqual(scene.hiddenByOperations, [])
    XCTAssertEqual(found.count, 13)
    let own = rock.transform.position + euler(rock.transform.rotation).act(rock.transform.scale * (try XCTUnwrap(rock.mesh).positions[1]))
    close(try XCTUnwrap(found.first).position, own)
    for (place, there) in zip(found.dropFirst(), try laidOut(scene, corner: 1, way: [0, 0, -1])) { close(place.position, there.position) }
  }

  func testThereAreNoMorePlacesThanMostLampsInTheOrderOfTheLights() throws {
    var many = SceneObject(shape: .mesh)
    many.mesh = try stone(.points((0..<10_000).map { [Float($0), 0, 0] }))
    let mount = LampMount(many.id)
    let found = RenderScene(objects: [many], lights: [lamp(on: mount), lamp(on: mount), lamp()]).lampPlaces()
    XCTAssertEqual(RenderScene.mostLamps, 16_384)
    XCTAssertEqual(found.count, 16_384)
    XCTAssertEqual(found.map(\.light), Array(repeating: 0, count: 10_000) + Array(repeating: 1, count: 6384))
  }

  func testALampThatIsOffHasNoPlaceAndIsNotDrawn() {
    var off = lamp()
    off.isOn = false
    let dark = lamp(intensity: 0), scene = RenderScene(objects: [], lights: [off, dark])
    XCTAssertFalse(off.isOn)
    XCTAssertEqual(scene.lampPlaces().map(\.light), [1])
    XCTAssertEqual(scene.drawnLights(around: .zero).lights.map(\.id), [dark.id])
  }

  // MARK: Taken on and off a thing

  private func holds(_ light: SceneLight, on mount: LampMount?, in scene: inout RenderScene, file: StaticString = #filePath, line: UInt = #line) throws -> SceneLight {
    scene.lights = [light]
    let before = try XCTUnwrap(scene.lampPlaces().first, file: file, line: line)
    let seated = try XCTUnwrap(scene.seated(light, on: mount), file: file, line: line)
    XCTAssertEqual(seated.mount, mount, file: file, line: line)
    scene.lights = [seated]
    let after = try XCTUnwrap(scene.lampPlaces().first, file: file, line: line)
    close(after.position, before.position, file: file, line: line)
    close(after.direction, before.direction, file: file, line: line)
    if light.roll != nil || seated.roll != nil { close(after.left, before.left, file: file, line: line) }
    return seated
  }

  func testSeatedLampsStayWhereTheyAre() throws {
    let one = SceneObject(shape: .cube, transform: .init(position: [1, 2, 3], rotation: [30, -40, 55], scale: [3, 0.5, 2]))
    let other = SceneObject(shape: .cube, transform: .init(position: [-2, 0, 1], rotation: [-70, 20, 10], scale: [0.4, 1.5, 0.8]))
    var scene = RenderScene(objects: [one, other], lights: [])
    for roll: Float? in [nil, 35] {
      var light = lamp(position: [0.3, 1, -0.5], direction: simd_normalize([1, -2, 0.5]))
      light.roll = roll
      let on = try holds(light, on: LampMount(one.id), in: &scene)
      let over = try holds(on, on: LampMount(other.id), in: &scene)
      let off = try holds(over, on: nil, in: &scene)
      // Back where it began, in numbers too.
      close(off.position, light.position)
      close(off.direction, light.direction)
      XCTAssertEqual(off.roll ?? 0, roll ?? 0, accuracy: 0.01)
    }
  }

  func testNothingIsSeatedOnOrOffAThingThatIsNotThere() {
    let cube = SceneObject(shape: .cube), scene = RenderScene(objects: [cube], lights: [])
    XCTAssertNil(scene.seated(lamp(), on: LampMount(UUID())))
    XCTAssertNil(scene.seated(lamp(), on: LampMount(cube.id, part: "thumb")))
    XCTAssertNil(scene.seated(lamp(on: LampMount(UUID())), on: nil))
  }

  // MARK: What Metal draws

  func testUpToEightPlainLampsAreDrawnAsTheyAre() {
    let lights = (0..<8).map { lamp([.directional, .point, .spot, .area][$0 % 4], position: [Float($0), 1, 0], intensity: Float($0 + 1)) }
    let drawn = RenderScene(objects: [], lights: lights).drawnLights(around: .zero)
    XCTAssertEqual(drawn.lights, lights)
    XCTAssertEqual(drawn.others, [])
  }

  func testOfMoreLampsTheSunsAndThoseThatGiveMostAreDrawn() {
    // At 2 metres from the target a lamp of 50 gives 12.5 and one of 10 gives 2.5.
    var lights = (0..<20).map { lamp(.point, position: [0, 3, 0], intensity: [2, 7, 9, 14, 19].contains($0) ? 50 : 10) }
    for sun in [5, 17] { lights[sun] = lamp(.directional, intensity: 0.1) }
    // 40 at 1 metre gives more than those of 50; 400 at 20 metres gives 1, less than those of 10.
    lights[11] = lamp(.point, position: [0, 2, 0], intensity: 40)
    lights[0] = lamp(.point, position: [0, 21, 0], intensity: 400)
    let drawn = RenderScene(objects: [], lights: lights).drawnLights(around: [0, 1, 0])
    let kept = [2, 5, 7, 9, 11, 14, 17, 19]
    XCTAssertEqual(drawn.lights.map(\.id), kept.map { lights[$0].id })
    XCTAssertEqual(drawn.others, (0..<20).filter { !kept.contains($0) })
  }

  private func drawn(_ light: SceneLight) throws -> SceneLight { try XCTUnwrap(RenderScene(objects: [], lights: [light]).drawnLights(around: .zero).lights.first) }

  func testADiscIsDrawnAsAnAreaThatIsAsLarge() throws {
    var disc = lamp(.disc)
    disc.size = [2, 0.5]
    let area = try drawn(disc), size = try XCTUnwrap(area.size)
    XCTAssertEqual(area.kind, .area)
    XCTAssertEqual(size.x * size.y, .pi / 4, accuracy: 1e-5)
    XCTAssertEqual(size.x / size.y, 4, accuracy: 1e-5)
    let usual = try XCTUnwrap(try drawn(lamp(.disc)).size)
    XCTAssertEqual(usual.x * usual.y, .pi / 4, accuracy: 1e-5)
  }

  func testATubeIsDrawnAsAPoint() throws {
    XCTAssertEqual(try drawn(lamp(.tube)).kind, .point)
  }

  /// A measured beam with the same light all round: so much at each of so many degrees from the axis.
  private func beam(_ angles: [Int], _ candela: [Int]) throws -> LampBeam {
    let text = "IESNA:LM-63-2002\nTILT=NONE\n1 -1 1 \(angles.count) 1 1 2 0 0 0\n1 1 0\n\(angles.map(String.init).joined(separator: " "))\n0\n\(candela.map(String.init).joined(separator: " "))\n"
    return try LampBeam(ies: text, name: "Test")
  }

  func testASpotWithAProfileIsDrawnAsAPointOrASpotOfItsAngle() throws {
    var wide = lamp()
    wide.profile = try beam([0, 90, 180], [100, 100, 100])
    XCTAssertEqual(try drawn(wide).kind, .point)
    var narrow = lamp()
    // No light from 30 degrees on.
    narrow.profile = try beam([0, 20, 30, 40], [100, 50, 0, 0])
    let spot = try drawn(narrow)
    XCTAssertEqual(spot.kind, .spot)
    XCTAssertEqual(spot.spotAngle, 30, accuracy: 1e-4)
  }

  /// Of a display's colour.
  private func linear(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

  func testATemperatureIsDrawnAsAColourThatGivesAsMuchLight() throws {
    var warm = lamp(.point, intensity: 12)
    (warm.color, warm.temperature) = ([1, 0.8, 0.9], 2700)
    let light = try drawn(warm), before = warm.power
    XCTAssertNil(light.temperature)
    XCTAssertGreaterThan(light.color.x, light.color.z)
    XCTAssertLessThanOrEqual(light.color.max(), 1)
    for i in 0..<3 {
      XCTAssertEqual(linear(light.color[i]) * light.intensity, before[i], accuracy: before[i] * 0.01)
      XCTAssertEqual(light.power[i], before[i], accuracy: before[i] * 0.01)
    }
  }

  func testALampOnAPartOfACopiedAssemblyShinesFromEveryCopy() throws {
    var root = SceneObject(shape: .cube, transform: .init(position: [1, 2, 3], rotation: [0, 0, 90]))
    root.assembly = try AssemblyInstance(arm())
    let pose = try AssemblyPose(try XCTUnwrap(root.assembly), root: root)
    pose.evaluate(root.transform, tick: 0)
    var places = CopyPlaces()
    places.add([4, 0, 0], simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: 1)
    places.add([0, 0, 5], simd_quatf(angle: .pi / 2, axis: [0, 1, 0]), size: 2)
    var ground = SceneObject(shape: .plane)
    ground.copies = [ObjectCopies(of: root.id, places: places)]
    var scene = RenderScene(objects: pose.objects + [ground], lights: [lamp(direction: [1, 0, 0], on: LampMount(root.id, part: "palm"))])
    scene.roots = [root.id: root.transform]
    let found = scene.lampPlaces()
    XCTAssertEqual(found.count, 3)
    // The parts as they are seen from the root, in the root's own directions, which the copy does not turn.
    let local = pose.objects[0].transform
    let back = root.transform.turn.inverse, turn = back * local.turn
    let seen = SceneTransform(position: back.act(local.position - root.transform.position), rotation: MetalGraphicsRendering.euler(turn), scale: local.scale).matrix
    let on = scene.lights[0].position
    for (i, place) in found.dropFirst().enumerated() {
      let m = places.matrix(i), at = m * seen * SIMD4(on, 1)
      close(place.position, [at.x, at.y, at.z])
      let way = m * SIMD4(turn.act(simd_normalize(local.scale * [1, 0, 0])), 0)
      close(place.direction, simd_normalize([way.x, way.y, way.z]))
    }
  }

  func testLampsOnCopiesAreDrawnWithIdsOfTheirOwn() throws {
    var many = SceneObject(shape: .mesh)
    many.mesh = try stone(.points([[-1, 0, 0], [1, 0, 0]]))
    let light = lamp(position: [0, 1, 0], on: LampMount(many.id))
    let shown = RenderScene(objects: [many], lights: [light]).drawnLights(around: .zero)
    XCTAssertEqual(shown.lights.count, 2)
    XCTAssertEqual(Set(shown.lights.map(\.id)).count, 2)
    XCTAssertEqual(shown.lights.first?.id, light.id)
    XCTAssertEqual(shown.lights.map(\.position), [[-1, 1, 0], [1, 1, 0]])
    XCTAssertEqual(shown.lights.map(\.mount), [nil, nil])
    XCTAssertEqual(shown.others, [])
  }

  // MARK: Drawn by Metal

  private let size = SIMD2(128, 96)

  private func render(_ scene: RenderScene, gpu: SceneGPU, device: any MTLDevice) throws -> [UInt8] {
    let camera = OrbitCamera(target: .zero, distance: 6, yaw: 0, pitch: 1.2)
    let frame = try gpu.render(scene: scene, camera: camera, selected: nil, hovered: nil, pixelSize: size)
    XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
    let row = size.x * 4
    let bytes = try XCTUnwrap(device.makeBuffer(length: row * size.y, options: .storageModeShared))
    let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer()), copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: size.x, height: size.y, depth: 1),
              to: bytes, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
  }

  private func gpu() throws -> (SceneGPU, any MTLDevice) {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    return (try SceneGPU(device: device), device)
  }

  /// The largest difference of any channel.
  private func apart(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0 }

  func testALampThatIsOffAddsNothingToThePicture() throws {
    let (gpu, device) = try gpu()
    let ground = SceneObject(shape: .plane, transform: .init(scale: [12, 1, 12]), color: [0.6, 0.6, 0.6])
    var lights = (0..<9).map { lamp(.point, position: [Float($0) - 4, 1.5, 0], intensity: 3) }
    lights[2].intensity = 15
    let on = try render(RenderScene(objects: [ground], lights: lights.enumerated().filter { $0.offset != 2 }.map(\.element)), gpu: gpu, device: device)
    lights[2].isOn = false
    let off = try render(RenderScene(objects: [ground], lights: lights), gpu: gpu, device: device)
    XCTAssertEqual(apart(off, on), 0)
    lights[2].isOn = true
    XCTAssertGreaterThan(apart(try render(RenderScene(objects: [ground], lights: lights), gpu: gpu, device: device), off), 10)
  }

  func testALampOnACubeIsDrawnAsOneThatStandsThere() throws {
    let (gpu, device) = try gpu()
    let ground = SceneObject(shape: .plane, transform: .init(scale: [12, 1, 12]), color: [0.6, 0.6, 0.6])
    let cube = SceneObject(shape: .cube, transform: .init(position: [0.5, 1.5, 0], rotation: [0, 0, 90], scale: .init(repeating: 0.5)))
    // Round z by 90 degrees x goes to y and -x to -y.
    let mounted = lamp(position: [2, 0, 0], direction: [-1, 0, 0], on: LampMount(cube.id))
    let alone = lamp(position: [0.5, 2.5, 0], direction: [0, -1, 0])
    let a = try render(RenderScene(objects: [ground, cube], lights: [mounted]), gpu: gpu, device: device)
    let b = try render(RenderScene(objects: [ground, cube], lights: [alone]), gpu: gpu, device: device)
    XCTAssertLessThanOrEqual(apart(a, b), 1)
    XCTAssertGreaterThan(apart(b, try render(RenderScene(objects: [ground, cube], lights: []), gpu: gpu, device: device)), 10)
  }

  // MARK: Saving

  private func picture(_ id: UUID = UUID(), _ byte: UInt8 = 0) -> SceneImage {
    SceneImage(id: id, width: 2, height: 2, pixels: Data(repeating: byte, count: 2 * 2 * 8))
  }

  private func saved(_ scene: RenderScene) throws -> (json: [String: Any], loaded: RenderScene) {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try scene.save(to: file)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    return (json, try RenderScene.load(from: file))
  }

  func testEveryNewFieldComesBackFromAFile() throws {
    var cube = SceneObject(shape: .cube)
    cube.seen = ObjectSeen(camera: false, mirrors: true, shadow: false)
    var all = lamp(on: LampMount(cube.id))
    all.isOn = false
    (all.temperature, all.roll, all.layer) = (3200, -45, "Key")
    (all.profile, all.picture) = (LampBeam(.lowBeam), picture())
    all.doors = BarnDoors(left: 20, right: -10, top: 45, bottom: 90, softness: 5)
    (all.lights, all.shadows) = (.only([cube.id]), .except([cube.id]))
    var tube = lamp(.tube)
    (tube.length, tube.radius) = (2, 0.05)
    var disc = lamp(.disc)
    (disc.spread, disc.size) = (60, [1, 2])
    var measured = lamp()
    measured.profile = try beam([0, 20, 30, 40], [100, 50, 0, 0])
    let scene = RenderScene(objects: [cube], lights: [all, tube, disc, measured])
    let (json, loaded) = try saved(scene)
    XCTAssertEqual(json["version"] as? Int, 14)
    XCTAssertEqual(loaded.lights, scene.lights)
    XCTAssertEqual(loaded.objects, scene.objects)
    XCTAssertEqual(loaded.lights.first?.picture?.pixels, all.picture?.pixels)
  }

  func testEachNewThingAloneMakesAFileOfVersion14() throws {
    let cube = SceneObject(shape: .cube)
    func version(_ change: (inout SceneLight) -> Void) throws -> Int? {
      var light = lamp(.point)
      change(&light)
      let scene = RenderScene(objects: [cube], lights: [light])
      let (json, loaded) = try saved(scene)
      XCTAssertEqual(loaded.lights, scene.lights)
      return json["version"] as? Int
    }
    XCTAssertEqual(try version { _ in }, 2)
    let changes: [(String, (inout SceneLight) -> Void)] = [
      ("disc", { $0.kind = .disc }), ("tube", { $0.kind = .tube }), ("off", { $0.isOn = false }), ("temperature", { $0.temperature = 3200 }),
      ("length", { $0.length = 2 }), ("profile", { $0.profile = LampBeam(.flood) }), ("picture", { $0.picture = self.picture() }),
      ("doors", { $0.doors = BarnDoors() }), ("spread", { $0.spread = 90 }), ("roll", { $0.roll = 10 }), ("mount", { $0.mount = LampMount(cube.id) }),
      ("lights", { $0.lights = .only([]) }), ("shadows", { $0.shadows = .except([]) }), ("layer", { $0.layer = "Fill" })]
    for (name, change) in changes { XCTAssertEqual(try version(change), 14, name) }
    XCTAssertEqual(try version { $0.softness = 0.5 }, 19)
    var seen = cube
    seen.seen = .all
    let (json, loaded) = try saved(RenderScene(objects: [seen], lights: []))
    XCTAssertEqual(json["version"] as? Int, 14)
    XCTAssertEqual(loaded.objects, [seen])
  }

  func testNinePlainLampsMakeAFileOfVersion14() throws {
    let (json, loaded) = try saved(RenderScene(objects: [], lights: (0..<9).map { _ in lamp(.point) }))
    XCTAssertEqual(json["version"] as? Int, 14)
    XCTAssertEqual(loaded.lights.count, 9)
    XCTAssertEqual(try saved(RenderScene(objects: [], lights: (0..<8).map { _ in lamp(.point) })).json["version"] as? Int, 2)
  }

  func testASceneThatUsesNoneOfItIsSavedAsBefore() throws {
    var area = RenderScene.starter
    var light = SceneLight(kind: .area)
    light.size = [1, 2]
    area.lights.append(light)
    for (scene, version) in [(RenderScene.starter, 2), (area, 3)] {
      let json = try saved(scene).json
      XCTAssertEqual(json["version"] as? Int, version)
      let lights = try XCTUnwrap(json["lights"] as? [[String: Any]]), objects = try XCTUnwrap(json["objects"] as? [[String: Any]])
      XCTAssertEqual(lights.count, scene.lights.count)
      let new: Set = ["off", "temperature", "length", "profile", "picture", "doors", "spread", "roll", "mount", "lights", "shadows", "layer", "softness"]
      for light in lights { XCTAssertEqual(new.intersection(light.keys), []) }
      for object in objects { XCTAssertEqual(Set(["seen", "kin"]).intersection(object.keys), []) }
    }
  }

  // MARK: What is refused

  private func refuses(_ lights: [SceneLight], _ words: String, file: StaticString = #filePath, line: UInt = #line) {
    var scene = RenderScene.starter
    scene.lights = lights
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    XCTAssertThrowsError(try scene.save(to: url), words, file: file, line: line) {
      XCTAssertTrue($0.localizedDescription.contains(words), "\($0.localizedDescription) has no \(words)", file: file, line: line)
    }
  }

  private func changed(_ change: (inout SceneLight) -> Void) -> SceneLight {
    var light = lamp()
    change(&light)
    return light
  }

  func testNumbersOutOfTheirRangeAreRefused() {
    for v: Float in [999, 12001] { refuses([changed { $0.temperature = v }], "kelvin") }
    for v: Float in [0.009, 1001] { refuses([changed { $0.length = v }], "metres long") }
    for v: Float in [0.9, 181] { refuses([changed { $0.spread = v }], "spreads its light") }
    for v: Float in [-361, 361] { refuses([changed { $0.roll = v }], "turned by") }
    for name in ["", String(repeating: "a", count: 65)] { refuses([changed { $0.layer = name }], "1 to 64 letters") }
    for v: Float in [-0.1, 1.1] { refuses([changed { $0.softness = v }], "of its cone") }
    refuses([changed { $0.doors = BarnDoors(left: 0, right: 0) }], "shut")
    let edges = [changed { $0.temperature = 1000; $0.length = 0.01; $0.spread = 180; $0.roll = -360; $0.layer = String(repeating: "a", count: 64) },
                 changed { $0.temperature = 12000; $0.length = 1000; $0.spread = 1; $0.roll = 360; $0.layer = "a" }]
    XCTAssertNoThrow(try RenderScene(objects: [], lights: edges).validate())
  }

  func testASpotFadesOverAsMuchOfItsConeAsItIsSoft() {
    var spot = lamp(.spot)
    spot.spotAngle = 40
    let outer = spot.spotAngle * (.pi / 180)
    // To the bit what it was before lamps had a softness.
    XCTAssertEqual(spot.cone.full, cos(outer * 0.8))
    XCTAssertEqual(spot.cone.edge, cos(outer))
    spot.softness = 0.5
    XCTAssertEqual(spot.cone.full, cos(20 * .pi / 180), accuracy: 1e-6)
    spot.softness = 1
    XCTAssertEqual(spot.cone.full, 1)
    for angle: Float in [1, 45, 89] {
      (spot.softness, spot.spotAngle) = (0, angle)
      XCTAssertGreaterThan(spot.cone.full, spot.cone.edge, "an edge without a width divides by nothing")
      XCTAssertEqual(acos(spot.cone.full), angle * (.pi / 180), accuracy: 0.004)
    }
  }

  func testAFifthSetOfShadowsIsRefused() {
    let lights = (0..<5).map { _ in changed { $0.shadows = .only([UUID()]) } }
    XCTAssertNoThrow(try RenderScene(objects: [], lights: Array(lights.prefix(4)) + [lights[0].copied]).validate())
    refuses(lights, "at most 4 different sets")
  }

  func testALampOnAnObjectThatIsNotThereIsRefused() {
    refuses([lamp(on: LampMount(UUID()))], "sits on an object that is not there")
  }

  func testTwoDifferentPicturesWithOneIdAreRefused() {
    let id = UUID(), one = changed { $0.picture = self.picture(id, 0) }
    XCTAssertNoThrow(try RenderScene(objects: [], lights: [one, one.copied]).validate())
    refuses([one, changed { $0.picture = self.picture(id, 1) }], "Conflicting pixels")
  }

  // MARK: Copies and who sees them

  func testCopiesLaidOutSayWhatTheyAreAndAreSeenAsThat() throws {
    var scene = try scattered(hide: true)
    let slab = scene.objects[0].id, rock = scene.objects[1].id, seen = ObjectSeen(camera: false)
    scene.objects[1].seen = seen
    var baked = scene
    let laid = scene.withCopies().scene.objects.dropFirst(2)
    XCTAssertEqual(laid.map(\.kin), [[rock, slab]])
    XCTAssertEqual(laid.map(\.seen), [seen])
    baked.bakeOperations(of: slab)
    XCTAssertEqual(baked.objects.map(\.kin), [[], [], []])
    XCTAssertEqual(baked.objects[1].seen, seen)
  }

  func testWhatAnObjectIsACopyOfIsNeverSaved() throws {
    var cube = SceneObject(shape: .cube)
    cube.kin = [UUID()]
    let (json, loaded) = try saved(RenderScene(objects: [cube], lights: []))
    XCTAssertNil(try XCTUnwrap(json["objects"] as? [[String: Any]]).first?["kin"])
    XCTAssertEqual(loaded.objects.map(\.kin), [[]])
  }

  // MARK: Small types

  func testASetOfObjects() throws {
    let a = UUID(), b = UUID()
    XCTAssertTrue(ObjectSet.only([a]).has(a))
    XCTAssertFalse(ObjectSet.only([a]).has(b))
    XCTAssertFalse(ObjectSet.except([a]).has(a))
    XCTAssertTrue(ObjectSet.except([a]).has(b))
    for (set, key) in [(ObjectSet.only([a]), "only"), (.except([a]), "except")] {
      let data = try JSONEncoder().encode(set)
      XCTAssertEqual(String(decoding: data, as: UTF8.self), "{\"\(key)\":[\"\(a.uuidString)\"]}")
      XCTAssertEqual(try JSONDecoder().decode(ObjectSet.self, from: data), set)
    }
  }

  func testBarnDoorsThatCannotBe() {
    XCTAssertNil(BarnDoors().problem)
    XCTAssertNil(BarnDoors(left: 20, right: -10).problem)
    XCTAssertTrue(BarnDoors(left: 91).problem?.contains("-80 to 90") == true)
    XCTAssertTrue(BarnDoors(left: 10, right: -10).problem?.contains("shut") == true)
    XCTAssertTrue(BarnDoors(top: -20, bottom: 10).problem?.contains("shut") == true)
    XCTAssertTrue(BarnDoors(softness: 46).problem?.contains("0 to 45") == true)
  }

  func testTheLightOfAColourAndATemperature() {
    var light = lamp(.point, intensity: 10)
    light.color = [0.5, 0.5, 0.5]
    // Half of a display's white is 0.2140 of its light (sRGB).
    for i in 0..<3 { XCTAssertEqual(light.power[i], 2.140, accuracy: 0.001) }
    (light.color, light.intensity, light.temperature) = ([1, 1, 1], 1, 6504)
    let white = light.power
    for i in 0..<3 { XCTAssertEqual(white[i], 1, accuracy: 0.03) }
    XCTAssertEqual(simd_dot(white, [0.2126, 0.7152, 0.0722]), 1, accuracy: 1e-3)
    light.temperature = 2700
    let warm = light.power
    light.color = [1, 0.5, 0]
    close(light.power, warm * [1, 0.2140, 0])
  }

  func testANewTubeHasASizeAndADiscNone() {
    var tube = lamp(.tube)
    tube.giveSize()
    XCTAssertEqual(tube.length, 1.2)
    XCTAssertEqual(tube.radius, 0.013)
    var disc = lamp(.disc)
    disc.giveSize()
    XCTAssertNil(disc.length)
    XCTAssertNil(disc.radius)
    XCTAssertNil(disc.size)
    XCTAssertNil(disc.angle)
  }
}

private extension SceneLight {
  /// The same lamp once more, with an id of its own.
  var copied: SceneLight {
    var light = self
    light.id = UUID()
    return light
  }
}
