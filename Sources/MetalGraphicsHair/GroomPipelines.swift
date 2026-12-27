import Foundation
import Metal

/// The kernels of Groom.metal and HairSolver.metal, by their names.
enum GroomPipelines {
  static func make(_ device: any MTLDevice) throws -> [String: any MTLComputePipelineState] {
    let library = try device.makeDefaultLibrary(bundle: .module), compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    var all = [String: any MTLComputePipelineState]()
    for name in library.functionNames {
      let function = MTL4LibraryFunctionDescriptor()
      (function.library, function.name) = (library, name)
      let descriptor = MTL4ComputePipelineDescriptor()
      descriptor.computeFunctionDescriptor = function
      all[name] = try compiler.makeComputePipelineState(descriptor: descriptor)
    }
    return all
  }
}
