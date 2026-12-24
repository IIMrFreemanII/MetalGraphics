import simd

/// What a tyre does to the road at one tick: what its marks and its smoke are made from.
public struct Scuff: Equatable, Sendable {
  /// Where it touches, in the ground's space: metres, y up.
  public var at: SIMD3<Float>
  /// W that crumbs of its rubber carry off. Below 0 in the air, where the rest means nothing.
  public var burns: Float
  /// The way the wheel points on the ground, of length 1, and the speed at which its tread rubs over it: x and z.
  public var ahead, slides: SIMD2<Float>

  public init(at: SIMD3<Float>, burns: Float, ahead: SIMD2<Float>, slides: SIMD2<Float>) {
    self.at = at
    self.burns = burns
    self.ahead = ahead
    self.slides = slides
  }
  public static let air = Scuff(at: .zero, burns: -1, ahead: [0, 1], slides: .zero)
  public var touches: Bool { burns >= 0 }
}
