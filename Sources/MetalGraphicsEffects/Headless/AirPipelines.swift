import CryptoKit
import Foundation
import MetalStandIn
import os

/// The kernels of the air, of what burns and of water, once for each GPU, from their text: whoever brings the GPU compiles them for it.
final class AirPipelines: Sendable {
  private static let made = OSAllocatedUnfairLock(initialState: [UInt64: AirPipelines]())
  private let all: [String: any MTLComputePipelineState]
  subscript(_ name: String) -> any MTLComputePipelineState { all[name]! }

  static func shared(_ device: any MTLDevice) throws -> AirPipelines {
    if let known = made.withLock({ $0[device.registryID] }) { return known }
    let new = try AirPipelines(device)
    made.withLock { $0[device.registryID] = new }
    return new
  }
  private static func text(_ name: String) throws -> String {
    guard let folder = Bundle.module.url(forResource: "Shaders", withExtension: nil) else { throw EffectError("The shaders of smoke are not there.") }
    return try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
  }
  private static let headers = ["Air.h", "Water.h"], files = ["Air.metal", "Skin.metal", "Wet.metal", "Water.metal", "WaterSurface.metal"]
  /// Tells the shaders of one build from those of another.
  static let mark: [UInt8] = {
    guard let text = try? (headers + files).map(text).joined() else { return [] }
    return Array(SHA256.hash(data: Data(text.utf8)))
  }()
  private init(_ device: any MTLDevice) throws {
    all = try device.makeKernels(Self.files.map { ($0, try Self.text($0)) }, headers: Dictionary(uniqueKeysWithValues: Self.headers.map { ($0, try Self.text($0)) }))
  }
}
