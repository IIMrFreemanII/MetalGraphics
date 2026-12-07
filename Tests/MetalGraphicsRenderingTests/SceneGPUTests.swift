import Metal
import MetalGraphicsRendering
import XCTest

final class SceneGPUTests: XCTestCase {
  func testShadowsRespondToLightAndInstanceChanges() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let size = SIMD2(256, 192)
    func pixels(_ scene: RenderScene) throws -> [UInt8] {
      let frame = try gpu.render(scene: scene, camera: OrbitCamera(), selected: nil, pixelSize: size)
      let event = try XCTUnwrap(frame.readyEvent)
      guard event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 5000) else {
        throw NSError(domain: "GPU test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Frame did not complete"])
      }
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
    func shadowMask(_ scene: RenderScene) throws -> Set<Int> {
      var unshadowed = scene
      unshadowed.shadowsEnabled = false
      let lit = try pixels(unshadowed)
      let shadowed = try pixels(scene)
      // Count visibly darkened pixels, excluding changes in alpha or rounding noise.
      return Set(stride(from: 0, to: lit.count, by: 4).filter { index in
        Int(lit[index]) - Int(shadowed[index]) > 12
      })
    }

    let original = RenderScene.starter
    let baseline = try shadowMask(original)
    XCTAssertGreaterThan(baseline.count, 50)
    var changed = original
    changed.lightDirection.x *= -1
    let relit = try shadowMask(changed)
    XCTAssertGreaterThan(baseline.symmetricDifference(relit).count, 50)
    changed = original
    changed.objects[1].transform.position.x += 2
    let moved = try shadowMask(changed)
    XCTAssertGreaterThan(baseline.symmetricDifference(moved).count, 50)
    XCTAssertEqual(try shadowMask(original), baseline)
    XCTAssertGreaterThan(try XCTUnwrap(gpu.lastGPUTimeMilliseconds), 0)
  }
}
