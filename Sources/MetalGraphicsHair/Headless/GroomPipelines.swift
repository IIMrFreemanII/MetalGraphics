import Foundation
import MetalStandIn

/// The kernels of Groom.metal, by their names, from their text: whoever brings the GPU compiles them for it.
enum GroomPipelines {
  static func make(_ device: any MTLDevice) throws -> [String: any MTLComputePipelineState] {
    guard let folder = Bundle.module.url(forResource: "Shaders", withExtension: nil) else { throw HairError("The shaders of hair are not there.") }
    return try device.makeKernels([("Groom.metal", String(contentsOf: folder.appendingPathComponent("Groom.metal"), encoding: .utf8))], headers: [:])
  }
}
