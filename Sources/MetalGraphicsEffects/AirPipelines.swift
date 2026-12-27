import CryptoKit
import Foundation
import Metal
import os

/// The compute pipelines of Air.metal, once for each GPU.
final class AirPipelines: @unchecked Sendable {
  private static let made = OSAllocatedUnfairLock(initialState: [UInt64: AirPipelines]())
  private let all: [String: any MTLComputePipelineState]
  subscript(_ name: String) -> any MTLComputePipelineState { all[name]! }

  static func shared(_ device: any MTLDevice) throws -> AirPipelines {
    if let known = made.withLock({ $0[device.registryID] }) { return known }
    let new = try AirPipelines(device)
    made.withLock { $0[device.registryID] = new }
    return new
  }
  /// Tells the shaders of one build from those of another.
  static let mark: [UInt8] = {
    guard let url = Bundle.module.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [] }
    return Array(SHA256.hash(data: data))
  }()
  private init(_ device: any MTLDevice) throws {
    let library = try device.makeDefaultLibrary(bundle: .module)
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    var all = [String: any MTLComputePipelineState]()
    for name in library.functionNames {
      let function = MTL4LibraryFunctionDescriptor()
      (function.library, function.name) = (library, name)
      let descriptor = MTL4ComputePipelineDescriptor()
      descriptor.computeFunctionDescriptor = function
      all[String(name.split(separator: ":").last!)] = try compiler.makeComputePipelineState(descriptor: descriptor)
    }
    self.all = all
  }
}
