import Foundation
import simd

/// The drops that tyres throw up from a wet road.
public struct WheelSpray: Sendable {
  /// A wheel at a tick, all in the ground's space.
  public struct Wheel: Equatable, Sendable {
    /// Where it touches.
    public var at: SIMD3<Float>
    /// The way it points, of length 1, x and z.
    public var ahead: SIMD2<Float>
    /// Of its axle, m/s.
    public var speed: SIMD3<Float>
    /// How fast its tread goes around in m/s, forwards above 0.
    public var tread: Float
    /// Metres.
    public var radius, width: Float
    /// Millimetres of water under it, 0 when it is off the ground.
    public var depth: Float

    public init(at: SIMD3<Float>, ahead: SIMD2<Float>, speed: SIMD3<Float>, tread: Float, radius: Float, width: Float, depth: Float) {
      (self.at, self.ahead, self.speed, self.tread, self.radius, self.width, self.depth) = (at, ahead, speed, tread, radius, width, depth)
    }
  }

  /// Litres a second that it pushes out of its way.
  public static func litres(_ w: Wheel) -> Float { w.width * w.depth / 1000 * simd_length(SIMD2(w.speed.x, w.speed.z)) * 1000 }
  /// Grams of it a second that float as mist instead of falling: the finest drops, which only a fast tyre tears off. Up to a tenth of it, from 80 km/h on; that share is chosen.
  public static func mist(_ w: Wheel) -> Float {
    let fast = min(1, simd_length(SIMD2(w.speed.x, w.speed.z)) / 22)
    return litres(w) * 100 * fast * fast
  }
  /// Seconds that a drop is in the air at most.
  public static let lasts: Float = 1.2

  /// The mean volume of the drops that stand for all, in millionths of a litre.
  private static let volume: Float = 2.68

  /// The drops that are in the air at a tick, from what the wheels did at the ticks before. There are thousands of times more in truth, so each one stands for all its share of the
  /// water: `more` says for how many.
  public static func drops(at tick: Int, wind: SIMD3<Float>, ground: (SIMD2<Float>) -> Float, wheels: (Int) -> [Wheel]) -> [RainFall.Drop] {
    var out = [RainFall.Drop]()
    let longest = Int((lasts * 120).rounded())
    guard tick >= 1 else { return out }
    let air = SIMD3<Float>(wind.x, 0, wind.z)
    for t in max(1, tick - longest)...tick {
      for (number, wheel) in wheels(t).enumerated() {
        let litres = litres(wheel)
        guard litres >= 0.02 else { continue }
        let often = min(48, 16 * litres.squareRoot()), stands = max(1, litres * 1e6 / 120 / (often * volume))
        let count = Int(often) + (chance(mixed(UInt32(truncatingIfNeeded: t), UInt32(number), .max)) < often - often.rounded(.down) ? 1 : 0)
        for i in 0..<count {
          let hash = mixed(UInt32(truncatingIfNeeded: t), UInt32(number), UInt32(i))
          func random(_ k: UInt32) -> Float { chance(mixed(hash, k, 0)) }
          let size = random(0), diameter = 0.6 + 2.4 * size * size
          // They come off all through the tick, not all at once at its end.
          let late = random(6) / 120, age = Float(tick - t) / 120 + late
          var (from, first) = thrown(wheel, random)
          from -= wheel.speed * late
          let fall = RainFall.speed(diameter), slow = fall / 9.81
          let end = air + SIMD3(0, -fall, 0), more = first - end, decay = exp(-age / slow)
          let position = from + end * age + more * (slow * (1 - decay))
          if position.y < ground([position.x, position.z]) - 1e-4 { continue }
          out.append(.init(position: position, velocity: end + more * decay, diameter: diameter, more: stands))
        }
      }
    }
    return out
  }

  /// Where a drop leaves a wheel and with which velocity: off the tread behind it, or to the sides of where it touches.
  private static func thrown(_ w: Wheel, _ random: (UInt32) -> Float) -> (SIMD3<Float>, SIMD3<Float>) {
    let ahead = SIMD3<Float>(w.ahead.x, 0, w.ahead.y), right = SIMD3<Float>(-w.ahead.y, 0, w.ahead.x), up = SIMD3<Float>(0, 1, 0)
    if random(1) < 0.6 {
      // Most of it leaves close to the road.
      let high = random(2), angle = (8 + 52 * high * high) * .pi / 180, back = w.tread < 0 ? ahead : -ahead, round = abs(w.tread)
      let from = w.at + back * (w.radius * sin(angle)) + up * (w.radius * (1 - cos(angle))) + right * ((random(3) - 0.5) * w.width)
      let velocity = (w.speed + (back * cos(angle) + up * sin(angle)) * round) * (0.55 + 0.4 * random(4))
      return (from, velocity + right * ((2 * random(5) - 1) * 0.08 * round))
    }
    let along = SIMD3<Float>(w.speed.x, 0, w.speed.z), pace = simd_length(along), side: Float = random(2) < 0.5 ? -1 : 1
    let velocity = right * (side * (0.25 + 0.3 * random(3)) * pace) + up * ((0.1 + 0.25 * random(4)) * pace) + along * (0.3 + 0.4 * random(5))
    return (w.at + right * (side * w.width / 2), velocity)
  }
}
