import CryptoKit
import Foundation
import Metal
import os

/// The kernels of one target, made once for each GPU.
package final class KernelSet: @unchecked Sendable {
  private let bundle: Bundle
  private let prefix: String
  private let made = OSAllocatedUnfairLock(initialState: [UInt64: GPUPipelines]())
  private let marked = OSAllocatedUnfairLock<[UInt8]?>(initialState: nil)

  /// `files` and `headers` are the names of its shaders in the folder `Shaders`: they are only read where there is no Metal, which has them compiled in the bundle. `prefix` is what the names of its kernels begin with, for a bundle that has other sets too.
  package init(_ bundle: Bundle, files: [String], headers: [String] = [], prefix: String = "") {
    (self.bundle, self.prefix) = (bundle, prefix)
  }

  package func pipelines(on device: any MTLDevice) throws -> GPUPipelines {
    if let known = made.withLock({ $0[device.registryID] }) { return known }
    let new = try make(device)
    made.withLock { $0[device.registryID] = new }
    return new
  }
  /// Tells the shaders of one build from those of another.
  package var mark: [UInt8] {
    marked.withLock { known in
      if let known { return known }
      var new = [UInt8]()
      if let url = bundle.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url, options: .mappedIfSafe) { new = Array(SHA256.hash(data: data)) }
      known = new
      return new
    }
  }
  private func make(_ device: any MTLDevice) throws -> GPUPipelines {
    let library = try device.makeDefaultLibrary(bundle: bundle)
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    var all = [String: any MTLComputePipelineState]()
    for name in library.functionNames {
      let short = String(name.split(separator: ":").last!)
      guard short.starts(with: prefix) else { continue }
      let function = MTL4LibraryFunctionDescriptor()
      (function.library, function.name) = (library, name)
      let descriptor = MTL4ComputePipelineDescriptor()
      descriptor.computeFunctionDescriptor = function
      all[short] = try compiler.makeComputePipelineState(descriptor: descriptor)
    }
    return GPUPipelines(all)
  }
}
