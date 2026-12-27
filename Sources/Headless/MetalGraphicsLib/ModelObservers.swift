@_exported import Foundation
@_exported import ProfilerRuntime
import Synchronization

/// Who reads a model: without windows nobody does, so there is only how often a model was written. The one with windows is
/// `Sources/MetalGraphicsLib/RetainedModeUI/Core/ModelObservers.swift`.
public final class ModelObservers: Sendable {
  private static let count = Atomic<UInt64>(0)
  /// How many model writes there have been (wrapping). Only its changes mean anything.
  public static var writes: UInt64 { count.load(ordering: .sequentiallyConsistent) }
  public init() {}
  public func notify() { Self.count.wrappingAdd(1, ordering: .sequentiallyConsistent) }
  public func notify(also other: ModelObservers) { notify() }
}
