import CryptoKit
import Foundation
import MetalStandIn
import os

/// The kernels of one target, made once for each GPU, from their text: whoever brings the GPU compiles them for it.
package final class KernelSet: @unchecked Sendable {
  private let bundle: Bundle
  private let files, headers: [String]
  private let prefix: String
  private let made = OSAllocatedUnfairLock(initialState: [UInt64: GPUPipelines]())
  private let marked = OSAllocatedUnfairLock<[UInt8]?>(initialState: nil)

  /// `files` and `headers` are the names of its shaders in the folder `Shaders`: they are only read where there is no Metal, which has them compiled in the bundle. `prefix` is what the names of its kernels begin with, for a bundle that has other sets too.
  package init(_ bundle: Bundle, files: [String], headers: [String] = [], prefix: String = "") {
    (self.bundle, self.files, self.headers, self.prefix) = (bundle, files, headers, prefix)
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
      if let text = try? (headers + files).map(text).joined() { new = Array(SHA256.hash(data: Data(text.utf8))) }
      known = new
      return new
    }
  }
  private func text(_ name: String) throws -> String {
    guard let folder = bundle.url(forResource: "Shaders", withExtension: nil) else { throw SimulationError("The shaders are not there.") }
    return try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
  }
  private func make(_ device: any MTLDevice) throws -> GPUPipelines {
    let all = try device.makeKernels(files.map { ($0, try text($0)) }, headers: Dictionary(uniqueKeysWithValues: headers.map { ($0, try text($0)) }))
    return GPUPipelines(all.filter { $0.key.split(separator: ":").last!.starts(with: prefix) })
  }
}
