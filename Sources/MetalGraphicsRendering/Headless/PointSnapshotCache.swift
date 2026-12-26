import MetalGraphicsPhysics

/// Without Metal a point kernel works on the processor, unless Metal was asked for.
final class PointSnapshotCache: Sendable {
  static let shared = PointSnapshotCache()
  func run(
    _ program: PointProgram, _ p: [SIMD3<Float>], _ n: [SIMD3<Float>], _ mask: [Float],
    _ extra: [[Float]], _ controls: KernelControls, _ backend: KernelBackend
  ) throws -> PointReport { throw ComputeError.unavailable }
}
