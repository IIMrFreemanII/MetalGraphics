import simd

/// One step of a keyframe track, packed: the value to reach, how long to take, and how.
package struct KeyframeSegment: Sendable {
  package let target: SIMD4<Float>
  package let duration: Float
  /// Never `.keyframes`: a segment is a single move.
  package let curve: UIAnimation.Curve
}

/// Moves to `value` over `duration` seconds, starting from wherever the previous keyframe ended.
///
/// Used two ways: as progress in `UIAnimation.keyframes`, and as absolute values in the
/// tracks of `UIKeyframes`.
public struct UIKeyframe<V: UIAnimatable>: Sendable {
  package let segment: KeyframeSegment

  private init(_ value: V, _ duration: Float, _ curve: UIAnimation.Curve) {
    self.segment = KeyframeSegment(target: value.packed, duration: max(duration, 0), curve: curve)
  }

  public static func linear(_ value: V, duration: Float) -> Self {
    Self(value, duration, .linear)
  }

  public static func easeIn(_ value: V, duration: Float) -> Self {
    Self(value, duration, .easeIn)
  }

  public static func easeOut(_ value: V, duration: Float) -> Self {
    Self(value, duration, .easeOut)
  }

  public static func easeInOut(_ value: V, duration: Float) -> Self {
    Self(value, duration, .easeInOut)
  }

  /// A spring towards `value`, cut off after `duration`: whatever is left of its motion then
  /// is snapped, so give it long enough to settle.
  public static func spring(
    _ value: V, duration: Float, response: Float = 0.5, dampingFraction: Float = 0.825
  ) -> Self {
    Self(value, duration, UIAnimation.spring(response: response, dampingFraction: dampingFraction).curve)
  }
}

/// Tracks of keyframes for `.keyframes(_:trigger:)`, one per effect channel. An empty track
/// leaves its channel alone. Each track starts from the channel's value when it is played.
///
/// ```swift
/// UIKeyframes(offset: [
///   .linear(float2(-8, 0), duration: 0.05),
///   .linear(float2(8, 0), duration: 0.1),
///   .linear(float2(-6, 0), duration: 0.1),
///   .spring(.zero, duration: 0.3),
/// ])
/// ```
public struct UIKeyframes: Sendable {
  package let opacity: [KeyframeSegment]
  package let offset: [KeyframeSegment]
  package let scale: [KeyframeSegment]
  /// The longest track's length.
  package let duration: Float

  public init(
    opacity: [UIKeyframe<Float>] = [], offset: [UIKeyframe<float2>] = [], scale: [UIKeyframe<Float>] = []
  ) {
    self.opacity = opacity.map(\.segment)
    self.offset = offset.map(\.segment)
    self.scale = scale.map(\.segment)

    let length = { (segments: [KeyframeSegment]) in segments.reduce(Float(0)) { $0 + $1.duration } }
    self.duration = max(length(self.opacity), length(self.offset), length(self.scale))
  }
}
