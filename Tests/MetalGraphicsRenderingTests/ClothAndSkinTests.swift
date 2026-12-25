import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Cloth that glows at its edge, light under the surface of skin and wax, and patterns that stay where
/// they are on a part that bends.
final class ClothAndSkinTests: XCTestCase {
  /// A strip 200 mm long, 60 wide and 4 thick, along x, cut into even pieces.
  static func strip(_ pieces: Int = 48) throws -> SceneMesh {
    var points = [SIMD3<Float>](), normals = points, uv = [SIMD2<Float>](), indices = [UInt32]()
    let y: Float = 0.002, z: Float = 0.03
    // Each side of the strip as two rails that run along it.
    let sides: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
      ([0, y, z], [0, y, -z], [0, 1, 0]), ([0, -y, -z], [0, -y, z], [0, -1, 0]),
      ([0, -y, z], [0, y, z], [0, 0, 1]), ([0, y, -z], [0, -y, -z], [0, 0, -1]),
    ]
    for (a, b, n) in sides {
      let first = UInt32(points.count)
      for i in 0...pieces {
        let t = Float(i) / Float(pieces), x = SIMD3<Float>(0.2 * (t - 0.5), 0, 0)
        points += [a + x, b + x]
        normals += [n, n]
        uv += [[t, 0], [t, 1]]
      }
      for i in 0..<UInt32(pieces) {
        let k = first + 2 * i
        indices += [k, k + 2, k + 1, k + 1, k + 2, k + 3]
      }
    }
    for x in [Float(-0.1), 0.1] {
      let first = UInt32(points.count)
      points += [[x, -y, z], [x, y, z], [x, y, -z], [x, -y, -z]]
      normals += Array(repeating: [x > 0 ? 1 : -1, 0, 0], count: 4)
      uv += [[0, 0], [0, 0], [0, 0], [0, 0]]
      indices += x > 0 ? [first, first + 2, first + 1, first, first + 3, first + 2] : [first, first + 1, first + 2, first, first + 2, first + 3]
    }
    return try SceneMesh(positions: points, normals: normals, uv: uv, indices: indices)
  }

  /// Rolls the strip around z by so many radians in all, and turns and moves the whole of it by `place`.
  static func bend(_ mesh: SceneMesh, _ angle: Float, place: simd_float4x4 = matrix_identity_float4x4) -> VertexMotion {
    let joints = 17
    let matrices = (0..<joints).map { k -> SkinMatrix in
      let x = 0.2 * (Float(k) / Float(joints - 1) - 0.5), a = angle * x / 0.2, r = abs(angle) > 1e-4 ? 0.2 / angle : 0
      let to = r == 0 ? SIMD3<Float>(x, 0, 0) : SIMD3(r * sin(a), r * (cos(a) - 1), 0)
      var m = simd_float4x4(simd_quatf(angle: -a, axis: [0, 0, 1]))
      m.columns.3 = SIMD4(to, 1)
      var back = matrix_identity_float4x4
      back.columns.3 = [-x, 0, 0, 1]
      return SkinMatrix(place * m * back)
    }
    let weights = mesh.positions.map { p -> SkinWeight in
      let t = min(max((p.x / 0.2 + 0.5) * Float(joints - 1), 0), Float(joints - 1) - 0.001)
      return SkinWeight(Int(t), Int(t) + 1, t - floor(t))
    }
    return VertexMotion(weights: weights, matrices: matrices)
  }

  static func object(_ finish: SurfaceFinish, _ shape: SceneShape = .sphere, at: SIMD3<Float> = .zero, scale: SIMD3<Float> = .one) throws -> SceneObject {
    SceneObject(shape: shape, transform: .init(position: at, scale: scale), material: try SceneMaterial(finish))
  }
  static func finish(_ color: SIMD3<Float>, _ rough: Float = 0.8, _ change: (inout SurfaceFinish) -> Void) -> SurfaceFinish {
    var f = SurfaceFinish(color: color, roughness: rough)
    change(&f)
    return f
  }

  func testSheet() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to draw the sheet.")
    let stage = try SurfaceStage()
    stage.size = [1600, 560]
    stage.options.studio.tone = .filmic
    stage.camera = OrbitCamera(target: [0, 0.005, 0], distance: 0.42, yaw: 0, pitch: 0.25)
    let wool: SIMD3<Float> = [0.12, 0.16, 0.3]
    let looks = [
      Self.finish(wool, 0.9) { _ in },
      Self.finish(wool, 0.9) { $0.sheen = 1; $0.sheenColor = [0.6, 0.7, 0.95]; $0.sheenRoughness = 0.45 },
      Self.finish([0.8, 0.6, 0.5], 0.5) { _ in },
      Self.finish([0.8, 0.6, 0.5], 0.5) { $0.subsurface = 1 },
      Self.finish([0.9, 0.82, 0.62], 0.4) { $0.subsurface = 1; $0.subsurfaceRadius = [0.012, 0.007, 0.003] },
    ]
    var objects = [try Self.object(SurfaceFinish(color: [0.5, 0.5, 0.5], roughness: 0.8), .plane, at: [0, -0.03, 0], scale: [2, 1, 2])]
    for (i, look) in looks.enumerated() {
      let x = (Float(i) - 2) * 0.075
      objects.append(try Self.object(look, at: [x, 0, 0], scale: SIMD3(repeating: 0.06)))
      objects.append(try Self.object(look, .cube, at: [x, -0.01, 0.065], scale: [0.05, 0.04, 0.004]))
    }
    var strip = try Self.object(SurfaceFinish(), .mesh, at: [0, 0.055, -0.06])
    var g = SurfaceWriter()
    let threads = g.weave(scale: 220, lay: .sides)
    strip.material = try SceneMaterial(Self.finish([0.6, 0.5, 0.3]) {
      $0.graph = g.graph(["baseColor": g.mixed(g.color([0.15, 0.08, 0.04]), g.color([0.8, 0.7, 0.5]), threads), "roughness": g.number(0.8), "height": g.times(threads, g.number(0.0008))])
    })
    strip.mesh = try Self.strip()
    strip.deformation = Self.bend(strip.mesh!, 1.8)
    objects.append(strip)
    let lights = [
      SceneLight(kind: .directional, direction: [0.5, 0.9, 0.4], intensity: 1.6),
      SceneLight(kind: .directional, direction: [-0.3, 0.35, -1], intensity: 3),
    ]
    let scene = RenderScene(objects: objects, lights: lights)
    _ = try stage.picture(scene, .realtime, name: "soft-view")
    _ = try stage.picture(scene, .pathTraced, samples: 256, name: "soft-still")
  }

  func testPresetSheet() throws {
    try XCTSkipUnless(SurfaceStage.folder != nil, "Set SURFACES_OUT to draw the sheet.")
    let stage = try SurfaceStage()
    stage.size = [1600, 700]
    stage.options.studio.tone = .filmic
    var objects = [try Self.object(SurfaceFinish(color: [0.5, 0.5, 0.5], roughness: 0.8), .plane, at: [0, -0.025, 0], scale: [2, 1, 2])]
    for (i, preset) in [SurfacePreset.denim, .wool, .skin, .wax].enumerated() {
      let x = (Float(i) - 1.5) * 0.075
      objects.append(try Self.object(preset.finish(), at: [x, 0, 0], scale: SIMD3(repeating: 0.05)))
      objects.append(try Self.object(preset.finish(), .cube, at: [x, -0.005, 0.06], scale: [0.05, 0.04, 0.005]))
    }
    let scene = RenderScene(objects: objects, lights: [
      SceneLight(kind: .directional, direction: [0.6, 0.8, 0.5], intensity: 1.8), SceneLight(kind: .directional, direction: [-0.3, 0.35, -1], intensity: 3),
    ])
    for (name, distance) in [("all", Float(0.3)), ("near", 0.12)] {
      stage.camera = OrbitCamera(target: name == "all" ? [0, 0, 0.03] : [-0.04, 0.005, 0.02], distance: distance, yaw: 0, pitch: 0.35)
      _ = try stage.picture(scene, .realtime, name: "cloth-\(name)-view")
      _ = try stage.picture(scene, .pathTraced, samples: 256, name: "cloth-\(name)-still")
    }
  }

  // MARK: Skin and wax

  private static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3((0..<3).map { c[$0] <= 0.04045 ? c[$0] / 12.92 : pow((c[$0] + 0.055) / 1.055, 2.4) })
  }

  func testLightUnderTheSurfaceComesBackInTheSameColour() throws {
    let stage = try SurfaceStage()
    stage.size = [120, 120]
    stage.camera = OrbitCamera(target: .zero, distance: 0.2, yaw: 0.3, pitch: 0.2)
    for color: SIMD3<Float> in [[0.85, 0.65, 0.45], [0.95, 0.95, 0.95]] {
      func ball(_ under: Float?) throws -> SIMD3<Float> {
        let look = Self.finish(color) { $0.subsurface = under; $0.subsurfaceRadius = [0.003, 0.002, 0.001] }
        let scene = RenderScene(objects: [try Self.object(look, scale: SIMD3(repeating: 0.1))], lights: [])
        return Self.linear(try stage.picture(scene, .pathTraced, samples: 256, name: "under-\(color.x)-\(under ?? 0)").mean(45..<75, 45..<75))
      }
      let plain = try ball(nil), deep = try ball(1), ratio = deep / plain
      XCTAssertGreaterThan(ratio.min(), 0.88, "\(ratio)")
      XCTAssertLessThan(ratio.max(), 1.08, "\(ratio)")
    }
  }

  /// An orthographic camera's rays come from a kilometre away. Light must still go in where they end, not
  /// beside it, or it is lost.
  func testSkinIsAsBrightFromAnOrthographicCamera() throws {
    let stage = try SurfaceStage()
    stage.size = [120, 120]
    for relief in [nil, MaterialRelief(depth: 0.0002, level: 1, detail: 0.0002)] {
      var g = SurfaceWriter()
      let look = Self.finish([0.85, 0.65, 0.55]) {
        $0.subsurface = 1
        $0.relief = relief
        if relief != nil { $0.graph = g.graph(["height": g.times(g.noise(scale: 400, detail: 2), g.number(0.0002))]) }
      }
      let scene = RenderScene(objects: [try Self.object(look, scale: SIMD3(repeating: 0.1))], lights: [])
      func seen(_ projection: CameraProjection) throws -> SIMD3<Float> {
        stage.camera = OrbitCamera(target: .zero, distance: 0.2, yaw: 0.3, pitch: 0.2, projection: projection)
        return Self.linear(try stage.picture(scene, .pathTraced, samples: 128, name: "skin-\(projection)-\(relief != nil)").mean(45..<75, 45..<75))
      }
      let ratio = try seen(.orthographic) / seen(.perspective)
      XCTAssertGreaterThan(ratio.min(), 0.96, "\(ratio)")
      XCTAssertLessThan(ratio.max(), 1.04, "\(ratio)")
    }
  }

  func testThinWaxGlowsWithALightBehindIt() throws {
    let stage = try SurfaceStage()
    stage.size = [120, 120]
    stage.camera = OrbitCamera(target: .zero, distance: 0.2, yaw: 0, pitch: 0)
    let behind = SceneLight(kind: .directional, direction: [0, 0.2, -1], intensity: 4)
    func slab(_ thick: Float, _ under: Float?, _ mode: StudioMode) throws -> SIMD3<Float> {
      let look = Self.finish([0.9, 0.8, 0.6], 0.6) { $0.subsurface = under; $0.subsurfaceRadius = [0.006, 0.004, 0.002] }
      let scene = RenderScene(objects: [try Self.object(look, .cube, scale: [0.08, 0.08, thick])], lights: [behind])
      let dark = RenderScene(objects: scene.objects, lights: [])
      func seen(_ s: RenderScene, _ name: String) throws -> SIMD3<Float> {
        Self.linear(try stage.picture(s, mode, samples: 128, name: "slab-\(mode)-\(thick)-\(under ?? 0)-\(name)").mean(45..<75, 45..<75))
      }
      return try seen(scene, "lit") - seen(dark, "dark")
    }
    var lit = [SIMD3<Float>]()
    for mode in [StudioMode.realtime, .pathTraced] {
      let thin = try slab(0.003, 1, mode), thick = try slab(0.03, 1, mode), plain = try slab(0.003, nil, mode)
      XCTAssertGreaterThan(thin.x, 0.1, "\(mode)")
      XCTAssertLessThan(thick.max(), 0.15 * thin.x, "\(mode)")
      XCTAssertLessThan(plain.max(), 0.02, "\(mode)")
      // Red gets farther than blue.
      XCTAssertGreaterThan(thin.x / max(thin.z, 1e-4), 1.3, "\(mode)")
      lit.append(thin)
    }
    XCTAssertGreaterThan((lit[0] / lit[1]).min(), 0.7, "\(lit)")
    XCTAssertLessThan((lit[0] / lit[1]).max(), 1.5, "\(lit)")
  }

  // MARK: Cloth

  func testWoolGlowsAtItsEdge() throws {
    let stage = try SurfaceStage()
    stage.size = [160, 160]
    stage.camera = OrbitCamera(target: .zero, distance: 0.2, yaw: 0, pitch: 0)
    for mode in [StudioMode.realtime, .pathTraced] {
      func ball(_ sheen: Float?) throws -> (edge: Float, middle: Float) {
        let look = Self.finish([0.2, 0.2, 0.2], 1) { $0.sheen = sheen; $0.sheenRoughness = 0.4 }
        let scene = RenderScene(objects: [try Self.object(look, scale: SIMD3(repeating: 0.1))], lights: [SceneLight(kind: .directional, direction: [0, 1, 0.4], intensity: 1.5)])
        let p = try stage.picture(scene, mode, samples: 128, name: "wool-\(mode)-\(sheen ?? 0)")
        // Half the picture is 80 pixels and the tangent of 22.5 degrees.
        let radius = Int(80 / tan(Float.pi / 8) * 0.05 / sqrt(0.2 * 0.2 - 0.05 * 0.05))
        return (Self.linear(p.mean(80 + radius - 5..<80 + radius - 2, 76..<84)).x, Self.linear(p.mean(74..<86, 74..<86)).x)
      }
      let plain = try ball(nil), wool = try ball(1)
      XCTAssertGreaterThan(wool.edge, 1.6 * plain.edge, "\(mode)")
      XCTAssertGreaterThan(wool.edge / wool.middle, 1.5 * plain.edge / plain.middle, "\(mode)")
    }
  }

  /// In light that is the same from all sides a white ball vanishes. Cloth may be darker, never brighter.
  func testClothSendsBackNoMoreThanItGets() throws {
    let stage = try SurfaceStage()
    stage.size = [120, 120]
    stage.camera = OrbitCamera(target: .zero, distance: 0.2, yaw: 0.3, pitch: 0)
    for rough: Float in [0.15, 0.5, 1] {
      func ball(_ sheen: Float?) throws -> Picture {
        let look = Self.finish([1, 1, 1], 1) { $0.sheen = sheen; $0.sheenRoughness = rough }
        let scene = RenderScene(objects: [try Self.object(look, scale: SIMD3(repeating: 0.1))], lights: [])
        return try stage.picture(scene, .pathTraced, samples: 128, name: "furnace-\(rough)-\(sheen ?? 0)")
      }
      let plain = try ball(nil), cloth = try ball(1)
      for (x, y) in [(40..<80, 40..<80), (24..<34, 50..<70), (86..<96, 50..<70)] {
        let a = Self.linear(plain.mean(x, y)), b = Self.linear(cloth.mean(x, y))
        XCTAssertLessThan((b / a).max(), 1.06, "\(rough) \(x)")
        XCTAssertGreaterThan((b / a).min(), 0.7, "\(rough) \(x)")
      }
    }
  }

  // MARK: Parts that bend

  private static func striped(relief: Bool = false) -> SurfaceFinish {
    var g = SurfaceWriter()
    let bands = g.bands(scale: 50, angle: 0, fill: 0.5, softness: 0, lay: .flat, axis: [0, 1, 0])
    return finish([0.5, 0.5, 0.5]) {
      $0.graph = g.graph(["baseColor": g.mixed(g.color([0.05, 0.05, 0.05]), g.color([0.9, 0.9, 0.9]), bands), "roughness": g.number(0.8)])
    }
  }

  func testAPatternStaysWhereItIsOnAStripThatBends() throws {
    let stage = try SurfaceStage()
    stage.size = [800, 400]
    stage.camera = OrbitCamera(target: [0, -0.02, 0], distance: 0.35, yaw: 0.2, pitch: 0.7)
    var strip = try Self.object(Self.striped(), .mesh)
    strip.mesh = try Self.strip(96)
    let lights = [SceneLight(kind: .directional, direction: [0.1, 1, 0.3], intensity: 2)]
    func stripes(_ angle: Float, _ mode: StudioMode) throws -> [Bool] {
      let motion = Self.bend(strip.mesh!, angle)
      strip.deformation = motion
      let p = try stage.picture(RenderScene(objects: [strip], lights: lights), mode, samples: 32, name: "bend-\(mode)-\(angle)")
      let view = stage.camera.viewProjection(aspect: Float(stage.size.x) / Float(stage.size.y))
      // Never on the border between two stripes.
      return stride(from: Float(-0.0775), through: 0.08, by: 0.005).map { x in
        let a = angle * x / 0.2, r = angle == 0 ? 0 : 0.2 / angle
        let at = angle == 0 ? SIMD3<Float>(x, 0.002, 0) : SIMD3((r + 0.002) * sin(a), (r + 0.002) * cos(a) - r, 0)
        let c = view * SIMD4(at, 1), px = Int((c.x / c.w * 0.5 + 0.5) * 800), py = Int((0.5 - c.y / c.w * 0.5) * 400)
        return p.mean(px..<px + 1, py..<py + 1).x > 0.45
      }
    }
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      let flat = try stripes(0, mode), bent = try stripes(1.6, mode)
      XCTAssertGreaterThan(flat.filter { $0 }.count, 10)
      XCTAssertGreaterThan(flat.filter { !$0 }.count, 10)
      XCTAssertEqual(flat, bent, "\(mode)")
    }
  }

  /// Bumps turn with the surface: a strip that a joint turned as a whole looks as if the camera and
  /// the light had gone around it.
  func testBumpsTurnWithTheBentSurface() throws {
    let stage = try SurfaceStage()
    stage.size = [240, 160]
    var g = SurfaceWriter()
    let height = g.times(g.bands(scale: 90, angle: 35, softness: 1, lay: .flat, axis: [0, 1, 0]), g.number(0.004))
    let graph = g.graph(["baseColor": g.color([0.6, 0.6, 0.6]), "roughness": g.number(0.5), "height": height])
    // Relief that is asked for on a part that bends stays bumps.
    for relief in [nil, MaterialRelief(depth: 0.004, level: 0, detail: 0.001)] {
      var strip = try Self.object(Self.finish([0.6, 0.6, 0.6], 0.5) { $0.graph = graph; $0.relief = relief }, .mesh)
      strip.mesh = try Self.strip()
      func look(_ turn: Float) throws -> Picture {
        let q = simd_quatf(angle: turn, axis: [0, 1, 0])
        strip.deformation = Self.bend(strip.mesh!, 0, place: simd_float4x4(q))
        stage.camera = OrbitCamera(target: .zero, distance: 0.24, yaw: 0.2 + turn, pitch: 0.8)
        let light = SceneLight(kind: .directional, direction: q.act([1, 0.3, 0.2]), intensity: 3)
        return try stage.picture(RenderScene(objects: [strip], lights: [light]), .realtime, name: "turned-\(turn)-\(relief == nil ? "bumps" : "relief")")
      }
      let still = try look(0), turned = try look(1.1)
      XCTAssertGreaterThan(still.grain(60..<180, 60..<100), 0.015)
      XCTAssertLessThan(still.difference(turned), 0.001)
    }
  }

  // MARK: The material

  func testClothAndSkinSurviveSavingAndOldMaterialsStayPlain() throws {
    var m = SceneMaterial()
    XCTAssertFalse(m.isLayered)
    XCTAssertNil(SurfaceKey(m))
    m.sheen = 0.6; m.sheenColor = [0.8, 0.7, 0.9]; m.sheenRoughness = 0.3
    m.subsurface = 0.5; m.subsurfaceRadius = [0.004, 0.002, 0.001]
    XCTAssertTrue(m.isValid && m.isLayered)
    XCTAssertEqual(try JSONDecoder().decode(SceneMaterial.self, from: JSONEncoder().encode(m)), m)
    // An app that does not know them must not open the scene and lose them.
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    for (material, version) in [(m, 5), (SceneMaterial(), 2)] {
      try RenderScene(objects: [SceneObject(shape: .sphere, material: material)]).save(to: url)
      XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["version"] as? Int, version)
      XCTAssertEqual(try RenderScene.load(from: url).objects[0].material, material)
    }
    for change: (inout SceneMaterial) -> Void in [
      { $0.sheen = 1.2 }, { $0.subsurface = -0.1 }, { $0.sheenColor = [2, 0, 0] }, { $0.subsurfaceRadius = [0, 0.1, 0.1] }, { $0.sheenRoughness = .nan },
    ] {
      var bad = m
      change(&bad)
      XCTAssertFalse(bad.isValid)
    }
  }

  func testAPatternCanDriveSheenAndSkin() throws {
    let stage = try SurfaceStage()
    stage.size = [160, 160]
    stage.camera = OrbitCamera(target: .zero, distance: 0.2, yaw: 0, pitch: 0)
    var g = SurfaceWriter()
    // The upper half is felt, the lower half is not.
    let half = g.shaped(g.facing([0, 1, 0]), from: 0.02, to: 0.08)
    let look = Self.finish([0.1, 0.1, 0.1], 1) {
      $0.sheenRoughness = 0.5
      $0.graph = g.graph(["baseColor": g.color([0.1, 0.1, 0.1]), "roughness": g.number(1), "sheen": half])
    }
    let scene = RenderScene(objects: [try Self.object(look, scale: SIMD3(repeating: 0.1))], lights: [SceneLight(kind: .directional, direction: [0, 0, 1], intensity: 2)])
    for mode in [StudioMode.realtime, .pathTraced] {
      let p = try stage.picture(scene, mode, samples: 64, name: "half-\(mode)")
      XCTAssertGreaterThan(Self.linear(p.mean(70..<90, 30..<50)).x, 1.4 * Self.linear(p.mean(70..<90, 110..<130)).x, "\(mode)")
    }
  }
}
