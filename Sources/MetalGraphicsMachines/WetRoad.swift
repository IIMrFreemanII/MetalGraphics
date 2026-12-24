import Foundation

/// Water that stands on all the ground a vehicle drives on. It takes grip, the more the faster a wheel goes, until the tyre
/// floats; it holds the wheels back, and cools their tread.
public struct MachineWater: Equatable, Sendable {
  /// A control that gives its depth in millimetres.
  public var control: Int
  /// Metres of a tyre's width that push the water out of the way.
  public var width: Double
  public init(control: Int, width: Double = 0.165) {
    self.control = control
    self.width = width
  }
}

/// What water does to a tyre.
///
/// The part of its grip that is left is `share · (1 − lifts · v²)`: the water's pressure carries the tyre in place of the road. Both
/// numbers are fitted to Michelin's table, 0.8, 0.6 and 0.5 at 60 km/h and 0.7, 0.4 and 0.1 at 100 for a damp road, 1.5 and
/// 5 mm. That for 5 mm gives 108 km/h for a tyre of 2 bar that floats, where NASA's rule for the pressure gives 102.
enum WetRoad {
  /// How much of the road is under its film, and with it how much of what water does counts: all of it above a millimetre or two.
  @inline(__always) static func covers(_ depth: Double) -> Double { 1 - exp(-depth / 0.42) }
  /// Per (m/s)², for a depth in mm and a tyre with so many bar.
  @inline(__always) static func lifts(_ depth: Double, _ pressure: Double) -> Double { 4.39e-5 * 3.6 * 3.6 * pow(depth / 1.5, 0.56) * (2 / pressure) }
  /// What is left while nothing moves.
  @inline(__always) static func share(_ depth: Double) -> Double { 1 - 0.28 * covers(depth) }
  /// What a floating tyre keeps: its rubber still drags through the water.
  static let least = 0.03
  /// The part of its grip that a tyre has which goes at `speed`, in m/s.
  static func hold(_ depth: Double, pressure: Double, speed: Double) -> Double {
    guard depth > 0 else { return 1 }
    return share(depth) * max(least, 1 - lifts(depth, pressure) * speed * speed)
  }
  /// N that it takes to push the water away. A tyre that floats pushes less of it, the faster the less.
  static func holdsBack(_ depth: Double, width: Double, pressure: Double, speed: Double) -> Double {
    let fast = speed * speed, floats = 1 / lifts(depth, pressure)
    return 0.7 * 1000 / 2 * width * depth / 1000 * min(fast, floats * floats / max(1e-9, fast))
  }
  /// The speed that can be driven in the wet where `dry` can be in the dry: a bend takes `v²` times what it is bent by, which is no
  /// more than what the water leaves of the grip at that speed.
  static func drives(_ dry: Double, _ share: Double, _ lifts: Double) -> Double {
    let fast = dry * dry
    return (fast * share / (1 + share * lifts * fast)).squareRoot()
  }
}
