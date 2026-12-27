import Foundation
import MetalStandIn

/// The kernels of Groom.metal and HairSolver.metal, by their names, from their text: whoever brings the GPU compiles them for it.
enum GroomPipelines {
  static func make(_ device: any MTLDevice) throws -> [String: any MTLComputePipelineState] {
    guard let folder = Bundle.module.url(forResource: "Shaders", withExtension: nil) else { throw HairError("The shaders of hair are not there.") }
    return try device.makeKernels(["Groom.metal", "HairSolver.metal"].map { ($0, try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) }, headers: [:])
  }
}
