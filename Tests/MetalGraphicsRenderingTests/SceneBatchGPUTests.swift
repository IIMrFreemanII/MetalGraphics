import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Parts that move together are traced as one structure. The picture has to be the one that parts traced
/// one by one give, in every mode, while they move, and when one of them turns out not to follow.
final class SceneBatchGPUTests: XCTestCase {
  private let size = SIMD2(256, 192)
  private var device: (any MTLDevice)!
  private var queue: (any MTLCommandQueue)!
  private var gpu: SceneGPU!

  override func setUpWithError() throws {
    device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    gpu = try SceneGPU(device: device)
    queue = try XCTUnwrap(device.makeCommandQueue())
  }

  /// A plate with coloured pegs, and an arm of two parts that turns above it.
  private func pose() throws -> AssemblyPose {
    // A small pyramid: the mesh that several parts share.
    let peg = Geometry(surface: PolygonSurface(
      points: [[-0.1, -0.25, -0.1], [0.1, -0.25, -0.1], [0.1, -0.25, 0.1], [-0.1, -0.25, 0.1], [0, 0.3, 0]],
      primitives: [[0, 1, 2], [0, 2, 3], [0, 4, 1], [1, 4, 2], [2, 4, 3], [3, 4, 0]]))
    let pegs = (0..<5).map { i -> AssemblyNode in
      let t = Float(i) / 4
      return .part(Part(
        "Peg \(i)", .mesh("peg"), on: "base", at: [1.4 * t - 0.7, 0.28, i % 2 == 0 ? 0.3 : -0.3],
        rotation: [0, 80 * t, 0], color: [t, 0.3, 1 - t]))
    }
    let recipe = Assembly("Pegs") {
      RigControl("Arm", 0, in: -90...90)
      Joint("base")
      Joint("arm", parent: "base", at: [0, 0.7, 0], axis: [0, 1, 0], drive: Drive("Arm"))
      Prototype("peg", peg)
      Part("Plate", .box, on: "base", size: [2, 0.05, 2], color: [0.8, 0.8, 0.85], roughness: 0.05, metallic: 1)
      Part("Beam", .box, on: "arm", size: [1.6, 0.08, 0.1], color: [0.9, 0.7, 0.1])
      Part("Tip", .sphere, on: "arm", at: [0.7, 0, 0], size: [0.2, 0.2, 0.2], color: [0.1, 0.9, 0.3])
      pegs
    }
    let instance = try AssemblyInstance(AssemblyDefinition(source: "", recipe: recipe))
    var root = SceneObject(shape: .cube, name: "Pegs")
    root.assembly = instance
    return try AssemblyPose(instance, root: root)
  }
  private func turned(_ pose: AssemblyPose, _ degrees: Float) throws -> [SceneObject] {
    let moved = try AssemblyInstance(pose.instance.definition, overrides: ["Arm": degrees])
    let next = try AssemblyPose(moved, root: SceneObject(shape: .cube, name: "Pegs", id: pose.rootID))
    next.evaluate(SceneTransform(), tick: 0)
    return next.objects
  }

  private func picture(_ objects: [SceneObject], _ gpu: SceneGPU, mode: StudioMode = .realtime, selected: UUID? = nil) throws -> [UInt8] {
    let scene = RenderScene(objects: objects, lights: [SceneLight(kind: .directional, direction: [-0.4, 0.8, 0.5], intensity: 2)])
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = mode
    let camera = OrbitCamera(target: [0, 0.3, 0], distance: 3.5, yaw: 0.5, pitch: 0.5)
    let frame = try gpu.render(scene: scene, camera: camera, selected: selected, options: options, pixelSize: size)
    XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
    let row = size.x * 4
    let bytes = try XCTUnwrap(device.makeBuffer(length: row * size.y, options: .storageModeShared))
    let command = try XCTUnwrap(queue.makeCommandBuffer()), copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: bytes,
              destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
  }

  /// Draws `objects` as they are and with nothing known about their bodies, and compares.
  private func compare(
    _ objects: [SceneObject], instances: Int, mode: StudioMode = .realtime, selected: UUID? = nil, _ line: UInt = #line
  ) throws {
    let shared = try picture(objects, gpu, mode: mode, selected: selected)
    XCTAssertEqual(gpu.tracedInstances, instances, line: line)
    let alone = objects.map { var o = $0; o.body = nil; return o }
    let plain = try SceneGPU(device: device)
    let expected = try picture(alone, plain, mode: mode, selected: selected)
    XCTAssertEqual(plain.tracedInstances, objects.count, line: line)
    let different = stride(from: 0, to: shared.count, by: 4).filter { i in
      (0..<3).contains { abs(Int(shared[i + $0]) - Int(expected[i + $0])) > 6 }
    }.count
    // Rays that graze an edge may fall on either side of it.
    XCTAssertLessThan(different, size.x * size.y / 500, line: line)
  }

  func testThePictureIsTheSame() throws {
    let pose = try pose(), objects = try turned(pose, 0)
    let tip = try XCTUnwrap(objects.first { $0.name.hasSuffix("Tip") }).id
    for mode in [StudioMode.classic, .realtime, .pathTraced] {
      try compare(objects, instances: 2, mode: mode)
      try compare(objects, instances: 2, mode: mode, selected: tip)
    }
  }

  func testBatchesMoveWithTheirJoint() throws {
    let pose = try pose()
    for angle: Float in [0, 25, -70, 90] { try compare(turned(pose, angle), instances: 2) }
    // Another object ahead of them changes every index.
    var ball = SceneObject(shape: .sphere, name: "Ball", transform: SceneTransform(position: [0.4, 0.5, 0.9]))
    ball.transform.scale = [0.3, 0.3, 0.3]
    try compare([ball] + turned(pose, 40), instances: 3)
    try compare(turned(pose, 10), instances: 2)
  }

  func testAPartThatLeavesItsBodyIsTracedAlone() throws {
    let pose = try pose()
    var objects = try turned(pose, 0)
    try compare(objects, instances: 2)
    let peg = try XCTUnwrap(objects.firstIndex { $0.name.hasSuffix("Peg 2") })
    objects[peg].transform.position.y += 0.3
    try compare(objects, instances: 3)
    objects[peg].transform.scale = [1, 2, 1]
    try compare(objects, instances: 3)
  }
}
