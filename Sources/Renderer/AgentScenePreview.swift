import Foundation
import CoreGraphics
import ImageIO
import Metal
import MetalGraphicsAutomation
import MetalGraphicsRendering
import UniformTypeIdentifiers

/// A one-shot render of the applied snapshot. No timers, frame observers, or work on a UI thread.
enum AgentScenePreview {
  static let size = SIMD2(640, 400)

  static func render(_ scene: RenderScene, _ camera: AutomationValue) async throws -> Data {
    try Task.checkCancellation()
    let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(with: Result { try makePNG(scene, camera: camera) })
      }
    }
    try Task.checkCancellation()
    return data
  }

  static func camera(from value: AutomationValue) -> OrbitCamera {
    let fallback = OrbitCamera()
    func scalar(_ key: String, fallback: Float) -> Float {
      guard let number = value[key].number, number.isFinite, abs(number) <= Double(Float.greatestFiniteMagnitude) else { return fallback }
      return Float(number)
    }
    let target = (try? RendererAutomation.vector(value["target"], field: "target")) ?? fallback.target
    let projection = value["projection"].string.flatMap(CameraProjection.init(rawValue:)) ?? .perspective
    return OrbitCamera(target: target, distance: scalar("distance", fallback: fallback.distance),
                       yaw: scalar("yaw", fallback: fallback.yaw), pitch: scalar("pitch", fallback: fallback.pitch),
                       projection: projection)
  }

  /// The shading a render asked for: lit unless the camera value names another.
  static func shading(from value: AutomationValue) -> SceneShading {
    value["shading"].string.flatMap(SceneShading.init(rawValue:)) ?? .lit
  }

  private static func makePNG(_ scene: RenderScene, camera: AutomationValue) throws -> Data {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
      throw AgentPreviewError("Metal is unavailable for the preview.")
    }
    let renderer = try SceneGPU(device: device)
    let frame = try renderer.render(scene: scene, camera: self.camera(from: camera), selected: nil,
                                  options: SceneDrawOptions(shading: shading(from: camera)), pixelSize: size)
    if let event = frame.readyEvent, !event.wait(untilSignaledValue: frame.readyValue, timeoutMS: 5_000) {
      throw AgentPreviewError("The preview frame did not finish in time.")
    }
    let rowBytes = size.x * 4
    guard let buffer = device.makeBuffer(length: rowBytes * size.y, options: .storageModeShared),
          let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else {
      throw AgentPreviewError("Metal could not read the preview.")
    }
    blit.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: buffer,
              destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: buffer.length)
    blit.endEncoding()
    let completed = DispatchSemaphore(value: 0)
    command.addCompletedHandler { _ in completed.signal() }
    command.commit()
    guard completed.wait(timeout: .now() + 5) == .success else {
      throw AgentPreviewError("The preview readback did not finish in time.")
    }
    if let error = command.error { throw error }
    let pixels = Data(bytes: buffer.contents(), count: buffer.length)
    guard let provider = CGDataProvider(data: pixels as CFData),
          let image = CGImage(width: size.x, height: size.y, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
      throw AgentPreviewError("The preview image could not be encoded.")
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
      throw AgentPreviewError("The preview PNG could not be created.")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw AgentPreviewError("The preview PNG could not be saved.") }
    return output as Data
  }
}

struct AgentPreviewError: LocalizedError, Sendable {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
