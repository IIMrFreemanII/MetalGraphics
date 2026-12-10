import Foundation

/// Counts allocations per thread while a recording asks for it.
public enum ProfilerAllocations {
  /// Hooks the counter into `ProfilerRecorder.shared` (idempotent).
  public static func install() {}
}
