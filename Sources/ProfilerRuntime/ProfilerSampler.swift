import Foundation

/// Samples the registered window threads' stacks while a recording asks for it.
public enum ProfilerSampler {
  /// Hooks the sampler into `ProfilerRecorder.shared` (idempotent).
  public static func install() {}
}
