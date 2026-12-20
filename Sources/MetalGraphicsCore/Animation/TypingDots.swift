import Foundation
import simd

/// The three dots a chat reply shows while it has no text yet: their sizes and their pulse,
/// shared by the retained `TypingIndicator` and the immediate `typingIndicator`, so both draw the
/// same dots at the same moment.
///
/// Each dot fades between `restOpacity` and 1 over `period`, a third of a period after the one
/// before it. The pulse is sampled at `stepsPerSecond`, as the spinner is: an indicator asks for
/// a frame at each step instead of keeping the display link running.
public enum TypingDots {
  public static let count = 3
  public static let diameter: Float = 5
  public static let gap: Float = 4
  public static let period: Double = 1.2
  public static let restOpacity: Float = 0.3
  public static let stepsPerSecond: Double = 30

  /// The dots' box: three dots and two gaps across, one dot high.
  public static var size: float2 {
    float2(Float(Self.count) * Self.diameter + Float(Self.count - 1) * Self.gap, Self.diameter)
  }

  /// Where dot `index` sits along the box, its centre from the box's leading edge.
  public static func center(_ index: Int) -> Float {
    Float(index) * (Self.diameter + Self.gap) + Self.diameter * 0.5
  }

  /// The step `time` falls in, as a time: what the dots are drawn at.
  public static func step(_ time: Double) -> Double {
    (time * Self.stepsPerSecond).rounded(.down) / Self.stepsPerSecond
  }

  /// When the next step starts after `time`.
  public static func nextStep(after time: Double) -> Double {
    ((time * Self.stepsPerSecond).rounded(.down) + 1) / Self.stepsPerSecond
  }

  /// Dot `index`'s opacity at `time` (seconds on any clock), `restOpacity`...1.
  public static func opacity(_ index: Int, at time: Double) -> Float {
    let phase = Self.step(time) / Self.period - Double(index) / Double(Self.count)
    let wave = 0.5 - 0.5 * cos(2 * Double.pi * phase)
    return Self.restOpacity + (1 - Self.restOpacity) * Float(wave)
  }
}
