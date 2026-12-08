import simd

/// A visual effect accumulated down the tree: fade, then scale and move in layout coordinates.
///
/// `apply(to:)` maps a point laid out without effects to where it is drawn. Composing is
/// multiplying opacities and chaining the two affine maps, so a nested effect is as cheap as
/// one.
public struct EffectState: Equatable, Sendable {
  public var opacity: Float
  public var scale: Float
  public var translate: float2

  public init(opacity: Float, scale: Float, translate: float2) {
    self.opacity = opacity
    self.scale = scale
    self.translate = translate
  }

  public static let identity = EffectState(opacity: 1, scale: 1, translate: .zero)

  public func apply(to point: float2) -> float2 {
    point * self.scale + self.translate
  }

  /// `inner` first, then `self`.
  package func composed(with inner: EffectState) -> EffectState {
    EffectState(
      opacity: self.opacity * inner.opacity,
      scale: self.scale * inner.scale,
      translate: inner.translate * self.scale + self.translate
    )
  }
}

/// A shadow as `Graphics2D` draws it: a copy of a shape in `color`, moved by `offset` and
/// blurred by a Gaussian of standard deviation `sigma`, all in points.
public struct ShadowState: Equatable, Sendable {
  package init(color: float4, sigma: Float, offset: float2, clip: Int32 = -1) {
    self.color = color
    self.sigma = sigma
    self.offset = offset
    self.clip = clip
  }

  /// A SwiftUI shadow radius is about the blur's standard deviation.
  public static let sigmaPerRadius: Float = 1
  /// How far past its shape a shadow reaches, in standard deviations.
  static package let reach: Float = 3

  public var color: float4
  public var sigma: Float
  public var offset: float2
  /// The `Graphics2D` clip its copies are drawn under, or -1 for the one the shape is drawn
  /// under. They differ when a clip lies between the shadow and the shape: that clip shapes the
  /// shadow but must not cut it.
  package var clip: Int32 = -1

  /// How far past its shape this shadow can cover anything, on each side.
  package var margin: Float { self.sigma * Self.reach }
}
