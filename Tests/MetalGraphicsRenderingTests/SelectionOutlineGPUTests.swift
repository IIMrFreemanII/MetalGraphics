import Metal
import MetalGraphicsRendering
import XCTest

/// The viewport's selection outline (`SelectionOutline.metal`): a line in the style's colours
/// around the primary selection, the rest of it and the hovered object, dimmer where hidden.
final class SelectionOutlineGPUTests: XCTestCase {
  private let size = SIMD2(256, 192)
  private let magenta: SIMD4<Float> = [1, 0, 1, 1]
  private let green: SIMD4<Float> = [0, 1, 0, 1]
  private let yellow: SIMD4<Float> = [1, 1, 0, 1]
  private var device: (any MTLDevice)!
  private var gpu: SceneGPU!
  private var queue: (any MTLCommandQueue)!

  override func setUpWithError() throws {
    device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    gpu = try SceneGPU(device: device)
    queue = try XCTUnwrap(device.makeCommandQueue())
  }

  private func style(hidden: Float = 0.35) -> SceneSelectionStyle {
    SceneSelectionStyle(primary: magenta, others: green, hover: yellow, width: 2, hoverWidth: 1, hiddenOpacity: hidden)
  }

  private func pixels(_ scene: RenderScene = .starter, camera: OrbitCamera = OrbitCamera(), selected: UUID? = nil,
                      selectedIDs: Set<UUID> = [], hovered: UUID? = nil, style: SceneSelectionStyle?? = .none,
                      shading: SceneShading = .lit) throws -> [UInt8] {
    var options = SceneDrawOptions(shading: shading)
    options.selection = style ?? self.style()
    let frame = try gpu.render(scene: scene, camera: camera, selected: selected, selectedIDs: selectedIDs,
                               hovered: hovered, options: options, pixelSize: size)
    let event = try XCTUnwrap(frame.readyEvent)
    XCTAssertTrue(event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000))
    let row = size.x * 4
    let bytes = try XCTUnwrap(device.makeBuffer(length: row * size.y, options: .storageModeShared))
    let command = try XCTUnwrap(queue.makeCommandBuffer())
    let copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: bytes,
              destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    XCTAssertNil(command.error)
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
  }

  /// Pixels of exactly this colour: the line's full-coverage middle (BGRA or RGBA alike for these).
  private func count(_ color: SIMD4<Float>, in image: [UInt8]) -> Int {
    let target = SIMD3<Int>(Int(color.x * 255), Int(color.y * 255), Int(color.z * 255))
    return stride(from: 0, to: image.count, by: 4).filter { i in
      abs(Int(image[i]) - target.x) < 8 && abs(Int(image[i + 1]) - target.y) < 8 && abs(Int(image[i + 2]) - target.z) < 8
    }.count
  }

  private func changed(_ a: [UInt8], _ b: [UInt8]) -> Int {
    stride(from: 0, to: a.count, by: 4).filter { i in (0..<3).contains { abs(Int(a[i + $0]) - Int(b[i + $0])) > 6 } }.count
  }

  func testNothingSelectedDrawsNoLine() throws {
    let scene = RenderScene.starter
    let plain = try pixels(scene)
    XCTAssertEqual(count(magenta, in: plain), 0)
    XCTAssertEqual(count(green, in: plain), 0)
    XCTAssertEqual(count(yellow, in: plain), 0)
    // No style: no line, even with a selection; the frame is the plain one.
    let unstyled = try pixels(scene, selected: scene.objects[0].id, style: .some(nil))
    XCTAssertEqual(count(magenta, in: unstyled), 0)
    XCTAssertEqual(changed(plain, unstyled), 0)
  }

  func testThePrimarySelectionIsOutlinedAroundItsSilhouetteOnly() throws {
    let scene = RenderScene.starter
    let plain = try pixels(scene)
    let selected = try pixels(scene, selected: scene.objects[0].id)
    let line = count(magenta, in: selected)
    XCTAssertGreaterThan(line, 150, "a 2 px line around the cube")
    // Only the line changes: the cube itself keeps its material, nothing else is tinted.
    XCTAssertLessThan(changed(plain, selected), line * 2)
    XCTAssertEqual(count(green, in: selected), 0)
  }

  func testTheRestOfTheSelectionAndTheHoveredObjectHaveTheirOwnColours() throws {
    let scene = RenderScene.starter
    let cube = scene.objects[0].id, sphere = scene.objects[1].id
    let both = try pixels(scene, selected: cube, selectedIDs: [cube, sphere])
    XCTAssertGreaterThan(count(magenta, in: both), 150)
    XCTAssertGreaterThan(count(green, in: both), 150)
    let hovered = try pixels(scene, selected: cube, selectedIDs: [cube], hovered: sphere)
    XCTAssertGreaterThan(count(yellow, in: hovered), 50)
    XCTAssertLessThan(count(yellow, in: hovered), count(green, in: both), "the hover line is thinner")
    // A selected object under the pointer keeps its selection colour.
    let selectedAndHovered = try pixels(scene, selected: cube, selectedIDs: [cube], hovered: cube)
    XCTAssertEqual(count(yellow, in: selectedAndHovered), 0)
  }

  func testAHiddenPartOfTheLineIsDimmer() throws {
    // The sphere moved between the camera and the cube hides part of the cube's outline.
    var scene = RenderScene.starter
    let camera = OrbitCamera()
    let cube = scene.objects[0]
    scene.objects[1].transform.position = cube.transform.position + (camera.position - cube.transform.position) * 0.45
    scene.objects[1].transform.scale = .init(repeating: 0.9)
    let opaque = try pixels(scene, camera: camera, selected: cube.id, style: style(hidden: 1))
    let dim = try pixels(scene, camera: camera, selected: cube.id, style: style(hidden: 0.35))
    let hidden = try pixels(scene, camera: camera, selected: cube.id, style: style(hidden: 0))
    XCTAssertGreaterThan(count(magenta, in: opaque), count(magenta, in: dim), "the hidden part is not full colour")
    XCTAssertGreaterThan(changed(dim, hidden), 10, "but it is drawn")
  }

  func testInspectionShadingsDrawNoLineAndStillRender() throws {
    let scene = RenderScene.starter
    let solid = try pixels(scene, selected: scene.objects[0].id, shading: .solid)
    XCTAssertEqual(count(magenta, in: solid), 0)
  }
}
