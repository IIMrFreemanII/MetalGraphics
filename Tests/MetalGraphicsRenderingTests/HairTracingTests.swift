import Metal
import MetalGraphicsHair
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Hair in the path tracer: where rays meet it, that light is neither lost nor made, and what it does to a scene.
final class HairTracingTests: XCTestCase {
  /// The same light from everywhere.
  static func evenWorld(_ strength: Float = 1) throws -> StudioWorld {
    let one: [UInt16] = [0x3C00, 0x3C00, 0x3C00, 0x3C00]
    return StudioWorld(image: try SceneImage(width: 2, height: 2, pixels: (one + one + one + one).withUnsafeBytes { Data($0) }), strength: strength)
  }
  static func ground(_ y: Float = -0.4) -> SceneObject {
    SceneObject(shape: .plane, name: "Ground", transform: .init(position: [0, y, 0], scale: [6, 1, 6]), color: [0.6, 0.6, 0.6])
  }
  static let sun = SceneLight(kind: .directional, name: "Sun", direction: [-0.5, 1, 0.8], color: [1, 1, 1], intensity: 2)

  private func linear(_ stage: SurfaceStage) throws -> [SIMD4<Float>] {
    let buffer = try XCTUnwrap(stage.gpu.linearBuffer)
    return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: stage.size.x * stage.size.y))
  }

  /// A ray that meets a straight hair ends within a thousandth of a millimetre of where it meets a cylinder, and the
  /// point's axes and its place across the hair are the ones the formulas of light expect.
  func testHitsLieOnTheCylinder() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsRaytracing)
    let shaders = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MetalGraphicsRendering/Shaders").standardized
    func text(_ name: String) throws -> String {
      try String(contentsOf: shaders.appendingPathComponent(name), encoding: .utf8).replacingOccurrences(of: "#pragma once", with: "")
        .replacingOccurrences(of: "#include \"HairFibre.h\"", with: "").replacingOccurrences(of: "[[function_constant(4)]]", with: "= true")
    }
    let source = try text("HairFibre.h") + text("Hair.h") + """

      using namespace studio;
      struct Out { float4 p, along, side, more; };
      kernel void meet(uint i [[thread_position_in_grid]], device const float4* rays [[buffer(0)]], device Out* out [[buffer(1)]],
                       device const HairSet* sets [[buffer(2)]], instance_acceleration_structure scene [[buffer(3)]]) {
        float3 o=rays[2*i].xyz, d=rays[2*i+1].xyz;
        auto h=hairRay().intersect(ray(o,d,0,INFINITY),scene,0xFF);
        if(h.type!=intersection_type::curve) { out[i]={float4(-1),0,0,0}; return; }
        Strand s=strand(sets,0,h.primitive_id,h.curve_parameter,o,d);
        float3 away=normalize(s.side+0.7f*s.up+0.3f*s.along);
        auto again=hairRay().intersect(ray(leaving(s,away),away,0,INFINITY),scene,0xFF);
        out[i]={float4(s.p,float(s.hair)),float4(s.along,s.at),float4(s.side,s.across),float4(s.radius,again.type==intersection_type::none || again.primitive_id/31!=s.hair ? 1 : 0,h.distance,0)};
      }
      """
    let options = MTLCompileOptions()
    options.mathMode = .fast
    let pipeline = try device.makeComputePipelineState(function: XCTUnwrap(try device.makeLibrary(source: source, options: options).makeFunction(name: "meet")))
    // Two straight hairs as high up as a head is, one of them leaning.
    let low = SIMD3<Float>(0.02, 1.55, 0.03), ways = [SIMD3<Float>(0, 1, 0), simd_normalize(SIMD3<Float>(0.4, 0.8, -0.3))]
    let root: Float = 40e-6, tip: Float = 17.5e-6, length: Float = 0.2
    let points = ways.enumerated().flatMap { i, way in
      (0..<32).map { k in SIMD4(low + SIMD3(0.05 * Float(i), 0, 0) + way * (length * Float(k) / 31), root + (tip - root) * Float(k) / 31) }
    }
    let hair = SceneHair(strands: try HairStrands(points, perHair: 32)), memory = try hair.strands.buffer(on: device)
    let starts = (0..<2).flatMap { i in (0..<31).map { UInt32(i * 34 + $0) } }
    let curves = MTLAccelerationStructureCurveGeometryDescriptor()
    (curves.controlPointBuffer, curves.controlPointCount, curves.controlPointStride, curves.controlPointFormat) = (memory, 68, 16, .float3)
    (curves.radiusBuffer, curves.radiusBufferOffset, curves.radiusStride, curves.radiusFormat) = (memory, 12, 16, .float)
    curves.indexBuffer = device.makeBuffer(bytes: starts, length: starts.count * 4)
    (curves.indexType, curves.segmentCount, curves.segmentControlPointCount) = (.uint32, 62, 4)
    (curves.curveType, curves.curveBasis, curves.curveEndCaps, curves.opaque) = (.round, .catmullRom, .none, true)
    let primitive = MTLPrimitiveAccelerationStructureDescriptor()
    primitive.geometryDescriptors = [curves]
    let queue = try XCTUnwrap(device.makeCommandQueue())
    func build(_ d: MTLAccelerationStructureDescriptor) throws -> any MTLAccelerationStructure {
      let sizes = device.accelerationStructureSizes(descriptor: d), command = try XCTUnwrap(queue.makeCommandBuffer())
      let made = try XCTUnwrap(device.makeAccelerationStructure(size: sizes.accelerationStructureSize))
      let encoder = try XCTUnwrap(command.makeAccelerationStructureCommandEncoder())
      encoder.build(accelerationStructure: made, descriptor: d, scratchBuffer: try XCTUnwrap(device.makeBuffer(length: max(sizes.buildScratchBufferSize, 16), options: .storageModePrivate)), scratchBufferOffset: 0)
      encoder.endEncoding()
      command.commit()
      command.waitUntilCompleted()
      return made
    }
    let bottom = try build(primitive)
    var one = MTLAccelerationStructureInstanceDescriptor()
    one.mask = 0xFF
    one.options = .opaque
    one.transformationMatrix = MTLPackedFloat4x3(columns: (MTLPackedFloat3Make(1, 0, 0), MTLPackedFloat3Make(0, 1, 0), MTLPackedFloat3Make(0, 0, 1), MTLPackedFloat3Make(0, 0, 0)))
    let instances = MTLInstanceAccelerationStructureDescriptor()
    instances.instancedAccelerationStructures = [bottom]
    instances.instanceCount = 1
    instances.instanceDescriptorBuffer = device.makeBuffer(bytes: &one, length: MemoryLayout.stride(ofValue: one))
    let top = try build(instances)

    // Rays from a metre away, aimed at known places on the hairs and up to 0.95 of their thickness beside the middle.
    struct Aim { var hair: Int, t, off: Float }
    var rays = [SIMD4<Float>](), aims = [Aim](), dice = Dice(state: 7)
    for i in 0..<20_000 {
      let which = i % 2, t = Float.random(in: 0.05...0.95, using: &dice), off = Float.random(in: -0.95...0.95, using: &dice)
      let way = ways[which], at = low + SIMD3(0.05 * Float(which), 0, 0) + way * (length * t), r = root + (tip - root) * t
      var from = SIMD3<Float>.random(in: -1...1, using: &dice)
      from -= way * simd_dot(way, from) * 0.6
      guard simd_length(from - way * simd_dot(way, from)) > 0.3 else { continue }
      from = simd_normalize(from)
      let beside = simd_normalize(simd_cross(way, from))
      rays += [SIMD4(at + beside * (off * r) + from, 0), SIMD4(-from, 0)]
      aims.append(Aim(hair: which, t: t, off: off))
    }
    let input = try XCTUnwrap(device.makeBuffer(bytes: rays, length: rays.count * 16)), output = try XCTUnwrap(device.makeBuffer(length: aims.count * 64))
    var set = HairUniform(hair, memory)
    let command = try XCTUnwrap(queue.makeCommandBuffer()), encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(input, offset: 0, index: 0)
    encoder.setBuffer(output, offset: 0, index: 1)
    encoder.setBytes(&set, length: MemoryLayout.stride(ofValue: set), index: 2)
    encoder.setAccelerationStructure(top, bufferIndex: 3)
    encoder.useResource(bottom, usage: .read)
    encoder.useResource(memory, usage: .read)
    encoder.dispatchThreads(MTLSize(width: aims.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    // `across` counts the other way from `beside`: light that leaves where it came in goes back the way it came.
    let found = output.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    var missed = 0, caught = 0, worst: Float = 0, worstAcross: Float = 0, worstWay: Float = 0, blocked = 0
    for (i, aim) in aims.enumerated() {
      let p = found[4 * i], along = found[4 * i + 1], side = found[4 * i + 2], more = found[4 * i + 3]
      if p == SIMD4(repeating: -1) { missed += 1; continue }
      // The other hair stood in the way.
      if Int(p.w) != aim.hair { continue }
      caught += 1
      let way = ways[aim.hair], base = low + SIMD3(0.05 * Float(aim.hair), 0, 0)
      let from = SIMD3(p.x, p.y, p.z) - base, t = simd_dot(from, way) / length, r = root + (tip - root) * t
      worst = max(worst, abs(simd_length(from - way * simd_dot(from, way)) - r))
      worstWay = max(worstWay, simd_distance(SIMD3(along.x, along.y, along.z), way))
      // The hair is a little thinner towards its tip, and the ray crosses it at a slant.
      worstAcross = max(worstAcross, abs(side.w + aim.off * (root + (tip - root) * aim.t) / r))
      XCTAssertGreaterThan(simd_dot(SIMD3(side.x, side.y, side.z), -SIMD3(rays[2 * i + 1].x, rays[2 * i + 1].y, rays[2 * i + 1].z)), 0)
      if more.y == 0 { blocked += 1 }
    }
    print("hair hits: \(caught) of \(aims.count), off the cylinder \(worst * 1e6) µm, across \(worstAcross), axis \(worstWay), leaving blocked \(blocked)")
    XCTAssertLessThan(missed, aims.count / 200)
    XCTAssertGreaterThan(caught, aims.count * 99 / 100)
    XCTAssertLessThan(worst, 1e-6)
    XCTAssertLessThan(worstWay, 1e-3)
    XCTAssertLessThan(worstAcross, 0.03)
    XCTAssertEqual(blocked, 0)
  }

  /// Hair without colour in light that is the same from everywhere cannot be seen.
  func testWhiteHairInEvenLightLooksLikeTheLight() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 0.6, yaw: 0.3, pitch: 0.2)
    // The ground is far off to the side: a scene has at least one object.
    var scene = RenderScene(objects: [SceneObject(shape: .cube, name: "Far", transform: .init(position: [0, -500, 0]), color: [1, 1, 1])], lights: [])
    scene.world = try Self.evenWorld()
    // Few enough hairs that no light needs more than the 32 hairs it may cross.
    scene.hair = [SceneHair(strands: try .ball(hairs: 1500, radius: 0.06, length: 0.08, root: 300e-6, tip: 200e-6),
                            look: HairLook(melanin: 0, vary: 0))]
    _ = try stage.picture(scene, .pathTraced, samples: 64, name: "hair-white")
    let light = try linear(stage), mean = light.reduce(SIMD4<Float>.zero, +) / Float(light.count)
    let middle = (60..<100).flatMap { y in (80..<120).map { light[y * stage.size.x + $0] } }, inside = middle.reduce(SIMD4<Float>.zero, +) / Float(middle.count)
    print("white hair: whole \(mean), middle \(inside)")
    for v in [mean.x, mean.y, mean.z, inside.x, inside.y, inside.z] { XCTAssertEqual(v, 1, accuracy: 0.01) }
  }

  /// A ball of brown hair and one of blond stand on a ground, shade it and look like their colours.
  func testBallsOfHair() throws {
    let stage = try SurfaceStage()
    stage.size = [480, 300]
    stage.camera = OrbitCamera(target: [0, 0, 0], distance: 0.95, yaw: 0.25, pitch: 0.25)
    var scene = RenderScene(objects: [Self.ground(-0.2)], lights: [Self.sun])
    scene.world = try Self.evenWorld(0.5)
    func ball(_ x: Float, _ look: HairLook) throws -> SceneHair { SceneHair(strands: try .ball(hairs: 60_000, centre: [x, 0, 0]), look: look) }
    let bare = try stage.picture(scene, .pathTraced, samples: 32, name: "hair-none")
    scene.hair = [try ball(-0.17, .brown), try ball(0.17, .blond)]
    let hairs = try stage.picture(scene, .pathTraced, samples: 64, name: "hair-balls")
    let brown = hairs.mean(130..<170, 130..<170), blond = hairs.mean(300..<340, 130..<170)
    print("brown \(brown), blond \(blond), structures \(stage.gpu.hairStructureBytes >> 20) MB")
    XCTAssertGreaterThan(simd_reduce_add(blond), 1.4 * simd_reduce_add(brown))
    XCTAssertGreaterThan(brown.x, 1.15 * brown.z)
    XCTAssertGreaterThan(blond.x, blond.z)
    // The balls shade the ground beside them.
    let shade = (0..<480).map { x in simd_reduce_add(bare[x, 215] - hairs[x, 215]) }.max()!
    XCTAssertGreaterThan(shade, 0.4)
    // Hidden, they are gone, to the last bit.
    stage.options.hidden = Set(scene.hair.map(\.id))
    XCTAssertEqual(try stage.picture(scene, .pathTraced, samples: 32).bytes, bare.bytes)
    stage.options.hidden = []
    // And hidden ground does not take the hair with it.
    stage.options.hidden = [scene.objects[0].id]
    let alone = try stage.picture(scene, .pathTraced, samples: 16)
    XCTAssertLessThan(simd_distance(alone.mean(130..<170, 130..<170), brown), 0.12)
  }

  /// Hair that moves or changes colour starts the picture again; the same hair does not.
  func testPictureStartsAgainWhenHairChanges() throws {
    let stage = try SurfaceStage()
    stage.camera = OrbitCamera(target: .zero, distance: 0.6, yaw: 0, pitch: 0)
    var scene = RenderScene(objects: [Self.ground()], lights: [Self.sun])
    scene.hair = [SceneHair(strands: try .ball(hairs: 2000))]
    _ = try stage.picture(scene, .pathTraced, samples: 4)
    XCTAssertEqual(stage.gpu.sampleCount, 4)
    _ = try stage.frame(scene)
    XCTAssertEqual(stage.gpu.sampleCount, 5)
    let before = try stage.picture(scene, .pathTraced, samples: 1)
    scene.hair[0].look.melanin = 0.2
    _ = try stage.picture(scene, .pathTraced, samples: 2)
    XCTAssertEqual(stage.gpu.sampleCount, 2)
    scene.hair[0].place.columns.3.x = 0.1
    let moved = try stage.picture(scene, .pathTraced, samples: 2)
    XCTAssertEqual(stage.gpu.sampleCount, 2)
    XCTAssertGreaterThan(moved.difference(before), 0.001)
    // The live view shows none of it yet and does not fail.
    _ = try stage.picture(scene, .realtime)
  }
}

/// The same numbers every time (SplitMix64).
struct Dice: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
