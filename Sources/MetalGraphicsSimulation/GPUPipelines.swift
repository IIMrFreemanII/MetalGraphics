#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// Kernels of a GPU by their names.
package final class GPUPipelines: @unchecked Sendable {
  private let all: [String: any MTLComputePipelineState]
  package init(_ all: [String: any MTLComputePipelineState]) { self.all = all }
  package subscript(_ name: String) -> any MTLComputePipelineState {
    guard let pipeline = all[name] else { preconditionFailure("There is no kernel \(name).") }
    return pipeline
  }
}
