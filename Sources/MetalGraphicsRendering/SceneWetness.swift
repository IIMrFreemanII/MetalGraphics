import Foundation
import MetalGraphicsEffects
import simd

/// What rain leaves on a scene as it stands now: how wet everything under the open sky is, and where water stands. An effect of rain gives a scene a new one for every picture.
public struct SceneWetness: Equatable, Sendable {
  /// What the rain falls on, seen from above. Whatever is lower than that stays dry.
  public var tops: TopMap
  /// Millimetres of water on each cell of it.
  public var depths: [Float]
  /// Millimetres on all that is out in the rain and not on top, or not on the map.
  public var film: Float
  /// How long it has rained. The rings that drops make on puddles go by it.
  public var seconds: Double
  /// Millimetres an hour.
  public var rate: Float

  public init(tops: TopMap, depths: [Float], film: Float, seconds: Double, rate: Float) {
    (self.tops, self.depths, self.film, self.seconds, self.rate) = (tops, depths, film, seconds, rate)
  }

  /// As `Rained` in Studio.metal, without where the cells are. The seconds start again each hour, where one ring in all changes, so that they stay exact.
  public var numbers: (area: SIMD4<Float>, falls: SIMD4<Float>) {
    (SIMD4(tops.origin.x, tops.origin.y, 1 / tops.cell, tops.cell), SIMD4(film, Float(seconds.truncatingRemainder(dividingBy: 3600)), rate, 0))
  }
}

/// `Rained` in Studio.metal.
struct WetUniform {
  var area, falls: SIMD4<Float>
  var size: SIMD4<UInt32>
  var cells: UInt64
  var spare: UInt64 = 0
}
