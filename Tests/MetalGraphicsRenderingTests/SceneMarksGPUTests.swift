import Metal
import MetalGraphicsGeometry
import MetalGraphicsRendering
import XCTest

/// The edges and picks of the mesh that is worked on, over the finished frame.
final class SceneMarksGPUTests: XCTestCase {
  private var size = SIMD2(256, 192)
  private var device: (any MTLDevice)!
  private var gpu: SceneGPU!
  private var queue: (any MTLCommandQueue)!
  private var scene = RenderScene.starter
  private let camera = OrbitCamera()

  override func setUpWithError() throws {
    device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    gpu = try SceneGPU(device: device)
    queue = try XCTUnwrap(device.makeCommandQueue())
  }

  /// The starter's cube, marked in colours of its own.
  private func marks(_ change: (inout SceneMarks) -> Void = { _ in }) throws -> SceneMarks {
    var marks = SceneMarks(EditedMesh(try PolyMesh.made(.cube)), transform: scene.objects[0].transform.matrix)
    marks.style.edge = [1, 0, 1, 1]
    marks.style.picked = [0, 1, 0, 1]
    marks.style.hover = [0, 1, 1, 1]
    marks.style.preview = [1, 1, 0, 1]
    change(&marks)
    return marks
  }

  private func pixels(_ marks: SceneMarks?, shading: SceneShading = .lit) throws -> [UInt8] {
    var options = SceneDrawOptions(shading: shading)
    options.marks = marks
    let frame = try gpu.render(scene: scene, camera: camera, selected: nil, options: options, pixelSize: size)
    XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
    let row = size.x * 4, bytes = try XCTUnwrap(device.makeBuffer(length: row * size.y, options: .storageModeShared))
    let command = try XCTUnwrap(queue.makeCommandBuffer()), copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: size.x, height: size.y, depth: 1),
              to: bytes, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
  }

  private func count(_ color: SIMD3<Int>, in image: [UInt8]) -> Int {
    stride(from: 0, to: image.count, by: 4).count { i in (0..<3).allSatisfy { abs(Int(image[i + $0]) - color[$0]) < 8 } }
  }
  private func changed(_ a: [UInt8], _ b: [UInt8]) -> Int { stride(from: 0, to: a.count, by: 4).count { i in (0..<3).contains { a[i + $0] != b[i + $0] } } }

  func testEdgesShowInEveryShadingAndOnlyInFront() throws {
    for shading in [SceneShading.lit, .solid] {
      let plain = try pixels(nil, shading: shading), marked = try pixels(marks(), shading: shading)
      let line = count([255, 0, 255], in: marked)
      XCTAssertEqual(count([255, 0, 255], in: plain), 0)
      XCTAssertGreaterThan(line, 150)
      XCTAssertLessThan(changed(plain, marked), 5 * line, "nothing but the lines changes")
      let through = try pixels(marks { $0.seesThrough = true; $0.style.hidden = 1 }, shading: shading)
      XCTAssertGreaterThan(count([255, 0, 255], in: through), line * 6 / 5, "three edges more, behind")
      XCTAssertEqual(try pixels(nil, shading: shading), plain, "no marks, the same frame")
    }
  }

  func testPicksPointsAndPreview() throws {
    let mesh = try PolyMesh.made(.cube), topology = PolyTopology(mesh)
    let view = try XCTUnwrap(EditedMesh.View(EditedMesh(mesh), camera, size: SIMD2<Float>(size), transform: scene.objects[0].transform))
    let faces = (0..<6).filter { view.isVisible(mesh.center($0)) }
    let front = PolyPick(.face, (0..<6).map { $0 == faces[0] }), back = PolyPick(.face, (0..<6).map { !faces.contains($0) })
    let plain = try pixels(marks())
    let tinted = try pixels(marks { $0.pick = front })
    XCTAssertGreaterThan(count([0, 255, 0], in: tinted), 100, "the rim of a picked face")
    XCTAssertGreaterThan(changed(plain, tinted), 600, "and its tint")
    XCTAssertLessThan(count([0, 255, 0], in: try pixels(marks { $0.pick = back })), count([0, 255, 0], in: tinted) * 3)
    let edge = PolyPick(.edge, topology.edges.indices.map { view.isVisible((mesh.positions[Int(topology.edges[$0].x)] + mesh.positions[Int(topology.edges[$0].y)]) / 2) })
    XCTAssertGreaterThan(count([0, 255, 0], in: try pixels(marks { $0.pick = edge })), 400)
    let points = try pixels(marks { $0.showsPoints = true; $0.style.edge = .zero; $0.style.pickedRim = .zero; $0.pick = PolyPick(.point, (0..<8).map { _ in true }) })
    let square = count([0, 255, 0], in: points)
    XCTAssertTrue((7 * 90...7 * 160).contains(square), "seven squares, whole ones: \(square)")
    let hovered = try pixels(marks { $0.hovered = .init(.edge, edge.members.firstIndex(of: true)!) })
    XCTAssertGreaterThan(count([0, 255, 255], in: hovered), 30)
    let preview = try pixels(marks { $0.preview = [[-0.5, 0, 0.5], [0.5, 0, 0.5], [0.5, 0, 0.5], [0.5, 0, -0.5]] })
    XCTAssertGreaterThan(count([255, 255, 0], in: preview), 60)
  }

  /// A picture to look at, when asked for.
  func testPicture() throws {
    guard let path = ProcessInfo.processInfo.environment["MARKS_PICTURE"] else { return }
    size = [640, 480]
    let sphere = try PolyMesh.made(.sphere)
    scene.objects[0].shape = .sphere
    let image = try pixels(marks { $0 = SceneMarks(EditedMesh(sphere), transform: scene.objects[0].transform.matrix); $0.showsPoints = true
      $0.pick = PolyPick(.face, (0..<sphere.faceCount).map { $0 % 5 == 0 }) })
    try Data(image).write(to: URL(filePath: path))
  }
}
