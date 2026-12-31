import Metal
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Small pictures of scenes to compare, for tests that ask whether two scenes look the same.
class ScenePixelsTestCase: XCTestCase {
  /// Metal's renderer, or the test is skipped where there is none.
  func gpu() throws -> SceneGPU {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    return try SceneGPU(device: device)
  }

  /// A small picture of a scene, seen from a little above.
  func pixels(_ gpu: SceneGPU, _ scene: RenderScene, _ mode: StudioMode, _ shading: SceneShading = .lit, selected: UUID? = nil) throws -> [UInt8] {
    var options = SceneDrawOptions(shading: shading, grid: false)
    options.studio.mode = mode
    options.studio.samples = 4
    if selected != nil { options.selection = SceneSelectionStyle(primary: [1, 0.5, 0, 1], others: [1, 1, 0, 1], hover: [1, 1, 1, 1]) }
    let size = SIMD2(200, 150)
    let camera = OrbitCamera(target: .zero, distance: 4, yaw: 0.4, pitch: 0.3)
    var frame: ViewportFrame!
    for _ in 0..<(mode == .pathTraced ? 4 : 1) {
      frame = try gpu.render(scene: scene, camera: camera, selected: selected, options: options, pixelSize: size)
      XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 10000))
    }
    return try picture(frame.texture)
  }

  func picture(_ texture: any MTLTexture) throws -> [UInt8] {
    let device = texture.device, size = SIMD2(texture.width, texture.height)
    let bytes = try XCTUnwrap(device.makeBuffer(length: size.x * size.y * 4, options: .storageModeShared))
    let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer()), copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: size.x, height: size.y, depth: 1),
              to: bytes, destinationOffset: 0, destinationBytesPerRow: size.x * 4, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: UInt8.self), count: bytes.length))
  }

  /// How many pixels differ by more than rounding does.
  func different(_ a: [UInt8], _ b: [UInt8]) -> Int {
    stride(from: 0, to: a.count, by: 4).count { i in (0..<3).contains { abs(Int(a[i + $0]) - Int(b[i + $0])) > 6 } }
  }

  func depths(_ texture: any MTLTexture) throws -> [Float] {
    let device = texture.device, count = texture.width * texture.height
    let bytes = try XCTUnwrap(device.makeBuffer(length: count * 4, options: .storageModeShared))
    let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer()), copy = try XCTUnwrap(command.makeBlitCommandEncoder())
    copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
              to: bytes, destinationOffset: 0, destinationBytesPerRow: texture.width * 4, destinationBytesPerImage: bytes.length)
    copy.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: Float.self), count: count))
  }
}
