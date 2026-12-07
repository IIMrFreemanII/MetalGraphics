import Foundation
import Metal

/// A scene-independent 2D render source for testing placement, aspect ratio and Retina sizing.
public final class TestPatternRenderer {
  private let device: any MTLDevice
  private let queue: any MTLCommandQueue
  private let pipeline: any MTLComputePipelineState
  private let ready: any MTLSharedEvent
  private var sequence: UInt64 = 0

  public enum Failure: LocalizedError {
    case initialization, invalidSize, allocation

    public var errorDescription: String? {
      switch self {
      case .initialization: "Metal could not initialize the viewport test pattern."
      case .invalidSize: "The test pattern needs a backing size between 1 and 16384 pixels on each axis."
      case .allocation: "Metal could not allocate the viewport test pattern."
      }
    }
  }

  public init(device: any MTLDevice) throws {
    let library = try device.makeDefaultLibrary(bundle: .module)
    guard let kernel = library.makeFunction(name: "viewportTestPattern"),
          let queue = device.makeCommandQueue(), let ready = device.makeSharedEvent() else {
      throw Failure.initialization
    }
    self.pipeline = try device.makeComputePipelineState(function: kernel)
    self.device = device
    self.queue = queue
    self.ready = ready
  }

  public func render(size: SIMD2<Int>) throws -> ViewportFrame {
    guard size.min() > 0, size.max() <= 16384 else { throw Failure.invalidSize }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
      width: size.x, height: size.y, mipmapped: false)
    descriptor.storageMode = .private
    descriptor.usage = [.shaderRead, .shaderWrite]
    guard let texture = self.device.makeTexture(descriptor: descriptor),
          let buffer = self.queue.makeCommandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else {
      throw Failure.allocation
    }
    texture.label = "Viewport test pattern"
    encoder.setComputePipelineState(self.pipeline)
    encoder.setTexture(texture, index: 0)
    let width = self.pipeline.threadExecutionWidth
    encoder.dispatchThreads(MTLSize(width: size.x, height: size.y, depth: 1),
      threadsPerThreadgroup: MTLSize(width: width, height: self.pipeline.maxTotalThreadsPerThreadgroup / width, depth: 1))
    encoder.endEncoding()
    self.sequence += 1
    buffer.encodeSignalEvent(self.ready, value: self.sequence)
    buffer.commit()
    return ViewportFrame(texture: texture, readyEvent: self.ready, readyValue: self.sequence)
  }
}
