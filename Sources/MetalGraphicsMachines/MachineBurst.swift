import Foundation
import simd

/// Something goes off and throws what lies loose around it, each thing once and at the same moment.
///
/// How hard is a matter of taste and set by hand: `speed` is what a light thing right beside it gets. It fades evenly to nothing at `reach`, and heavy things get less. What stands
/// between does not shield, and nothing here says what a real explosion would do.
public struct MachineBurst: Equatable, Sendable {
  /// Kilograms behind each square metre that a thing shows to it at which it gets half the speed: those of a wooden crate half a metre wide.
  public static let load = 75.0
  /// How much it lifts, beside how much it throws away.
  static let lift = 0.35
  /// The most that it lets something spin, in rad/s.
  static let spin = 12.0
  /// In seconds.
  public var time: Double
  public var place: SIMD3<Double>
  /// In m/s, and in metres.
  public var speed, reach: Double
  public init(time: Double, place: SIMD3<Double>, speed: Double, reach: Double) {
    self.time = time
    self.place = place
    self.speed = speed
    self.reach = reach
  }

  /// What a thing gets that fits into a box, in N·s, and where on it. Nil when it is out of reach.
  /// - Parameters:
  ///   - center: The middle of the box, which is turned by `turn` and reaches `half` to each side.
  ///   - isRound: It is a ball or nearly one, and fills the box less.
  public func knock(mass: Double, at center: SIMD3<Double>, turn: simd_quatd, half: SIMD3<Double>, isRound: Bool = false, up: SIMD3<Double> = [0, 1, 0])
    -> (impulse: SIMD3<Double>, at: SIMD3<Double>)?
  {
    guard speed > 0, reach > 0, mass > 0 else { return nil }
    // The place of it that is nearest.
    let seen = turn.inverse.act(place - center), near = simd_clamp(seen, -half, half), gap = simd_distance(seen, near)
    guard gap < reach else { return nil }
    let far = simd_length(center - place), away = far > 1e-6 ? (center - place) / far : up, way = simd_normalize(away + Self.lift * up)
    let side = simd_abs(turn.inverse.act(away)), fade = 1 - gap / reach
    let shown = isRound ? .pi * half.max() * half.max() : 4 * (side.x * half.y * half.z + side.y * half.x * half.z + side.z * half.x * half.y)
    let impulse = mass * speed * fade * fade * shown * Self.load / (shown * Self.load + mass) * way
    // It is hit on the side it shows, above its middle, so that it tumbles away. Splinters would spin too fast.
    var lever = 0.5 * turn.act(near)
    lever += (abs(simd_dot(lever, up)) - simd_dot(lever, up)) * up
    let thin = (simd_length_squared(half) - half.max() * half.max()) / 3
    let turns = simd_length(simd_cross(lever, impulse)) / max(mass * thin, 1e-12)
    return (impulse, center + lever * min(1, Self.spin / max(turns, 1e-12)))
  }
}
