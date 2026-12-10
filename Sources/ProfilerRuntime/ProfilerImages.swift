import Foundation

/// The images (executable, frameworks) loaded in this process, for symbolicating samples.
public enum ProfilerImages {
  /// Every loaded image.
  public static func snapshot() -> [ProfilerChunk.Image] { [] }
}
