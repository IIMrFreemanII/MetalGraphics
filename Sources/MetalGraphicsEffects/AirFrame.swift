import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// A frame of the air's work, with what is known of its step once the GPU is done with it.
final class AirFrame: GPUFrame, @unchecked Sendable {
  /// The parts of a step, between the times that are taken.
  static let parts = ["skin", "move speed", "move smoke", "push", "pressure", "measure"]
  /// The same as the profiler shows them.
  static let titles: [StaticString] = ["air: skin", "air: move speed", "air: move smoke", "air: push", "air: pressure", "air: measure"]

  /// The blocks it worked out, and how far the box had moved by then.
  var used: [Int]?, moves = SIMD3<Int>.zero
  /// How long its step is, in seconds.
  var seconds: Float = 0
  /// For a step that burns, how much of the time that was asked for it takes, and whether it is the last of it.
  var share: Double?, ends = true
  /// Square metres of skin that can burn.
  var skin: Float = 0
  /// The generation of blocks that its neighbours are written for.
  var generation = -1

  override init(_ device: any MTLDevice, parts: [String] = AirFrame.parts, exact: Bool = false) throws {
    try super.init(device, parts: parts, exact: exact)
    grew = { [unowned self] name in if name == "near" { generation = -1 } }
  }
}
