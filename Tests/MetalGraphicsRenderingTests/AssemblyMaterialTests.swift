import Metal
import XCTest

@testable import MetalGraphicsRendering

final class AssemblyMaterialTests: XCTestCase {
  private func definition(_ part: Part) throws -> AssemblyDefinition {
    let recipe = Assembly("Studio") {
      Joint("base")
      part
    }
    return try AssemblyDefinition(source: "", recipe: recipe)
  }

  func testLegacyPartKeepsOriginalFinish() throws {
    let json = """
      {"id":"shell","name":"Shell","shape":{"box":{}},"parent":"base",
       "position":[0,0,0],"rotation":[0,0,0],"size":[1,1,1],"color":[0.2,0.5,1]}
      """
    let legacy = try JSONDecoder().decode(Part.self, from: Data(json.utf8))
    let pose = try AssemblyPose(
      AssemblyInstance(definition(legacy)), root: SceneObject(shape: .cube))
    XCTAssertEqual(
      pose.objects.first?.material,
      SceneMaterial(baseColor: [0.2, 0.5, 1], roughness: 0.32, metallic: 0.26))
    let encoded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
    for key in ["roughness", "metallic", "emission", "strength"] { XCTAssertNil(encoded[key]) }
  }

  func testSharedGeometryKeepsIndependentFinishesThroughReplay() throws {
    let shape = Geometry { Extrude(.circle(radius: 0.2), height: 0.08) }
    let recipe = Assembly("Inserts") {
      Joint("base")
      Prototype("disc", shape)
      Part("ring", .mesh("disc"), on: "base", roughness: 0.16, metallic: 0.8)
      Part(
        "indicator", .mesh("disc"), on: "base", at: [0, 0.12, 0], emission: [1, 0.7, 0.1],
        strength: 4)
    }
    let original = try AssemblyDefinition(source: "", recipe: recipe)
    let data = try JSONEncoder().encode(original)
    let copy = try JSONDecoder().decode(AssemblyDefinition.self, from: data)
    XCTAssertEqual(copy, original)
    let pose = try AssemblyPose(AssemblyInstance(copy), root: SceneObject(shape: .cube))
    for t in [0, 120, 0] {
      pose.evaluate(.init(), tick: t)
      let a = pose.objects[0]
      let b = pose.objects[1]
      XCTAssertEqual(try XCTUnwrap(a.mesh).id, try XCTUnwrap(b.mesh).id)
      XCTAssertEqual(a.material.roughness, 0.16)
      XCTAssertEqual(a.material.metallic, 0.8)
      XCTAssertEqual(a.material.emissionStrength, 0)
      XCTAssertEqual(b.material.emission, [1, 0.7, 0.1])
      XCTAssertEqual(b.material.emissionStrength, 4)
      XCTAssertEqual(b.material.metallic, 0.26)
    }
  }

  func testInvalidMaterialRejectedDuringCompilation() {
    for part in [
      Part("bad", .box, on: "base", roughness: -0.2),
      Part("bad", .box, on: "base", metallic: .nan),
      Part("bad", .box, on: "base", emission: [0, 0, 1.01]),
      Part("bad", .box, on: "base", strength: 101),
      Part("bad", .box, on: "base", strength: -1),
    ] { XCTAssertThrowsError(try definition(part)) }
  }

  func testEmissivePartReachesMetal() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let buffer = try XCTUnwrap(device.makeBuffer(length: 256, options: .storageModeShared))
    let lamp = Part("lamp", .box, on: "base", color: .zero, emission: .one, strength: 8)
    let pose = try AssemblyPose(AssemblyInstance(definition(lamp)), root: SceneObject(shape: .cube))
    pose.evaluate(.init(), tick: 0)
    let camera = OrbitCamera(target: .zero, distance: 2, yaw: 0, pitch: 0)
    var opts = SceneDrawOptions(grid: false)
    func brightness(_ strength: Float) throws -> Int {
      var scene = RenderScene(objects: pose.objects, lights: [])
      scene.objects[0].material.emissionStrength = strength
      let frame = try gpu.render(
        scene: scene, camera: camera, selected: nil, options: opts, pixelSize: [64, 64])
      XCTAssertTrue(
        try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
      let cmd = try XCTUnwrap(queue.makeCommandBuffer())
      let blit = try XCTUnwrap(cmd.makeBlitCommandEncoder())
      blit.copy(
        from: frame.texture, sourceSlice: 0, sourceLevel: 0,
        sourceOrigin: MTLOrigin(x: 32, y: 32, z: 0),
        sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: buffer, destinationOffset: 0,
        destinationBytesPerRow: 256, destinationBytesPerImage: 256)
      blit.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
      XCTAssertNil(cmd.error)
      return Int(buffer.contents().load(as: UInt8.self))
    }
    for mode in [StudioSettings().mode, .realtime, .pathTraced] {
      opts.studio.mode = mode
      let dark = try brightness(0)
      XCTAssertGreaterThan(try brightness(pose.objects[0].material.emissionStrength), dark + 80)
    }
  }
}
