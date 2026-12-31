import Foundation
import simd

/// How a vehicle goes at a tick, taken as one thing: where the middle of all that it weighs is, how its frame is turned, and how fast it goes and turns, in the seconds of the time line and
/// around the axes of the world.
public struct MachineMotion: Equatable, Sendable {
  public var place: SIMD3<Double>, turn: simd_quatd, speed, spin: SIMD3<Double>
  public init(place: SIMD3<Double>, turn: simd_quatd, speed: SIMD3<Double> = .zero, spin: SIMD3<Double> = .zero) { (self.place, self.turn, self.speed, self.spin) = (place, turn, speed, spin) }
}

/// What others did to a vehicle on the way from one tick to the next, beside what its own solver knows of (`MachineRun.go`): what something else works out that it runs into, as solid bodies.
public struct MachineBlow: Equatable, Sendable {
  /// N·s, and N·m·s about the middle of all that it weighs, spread evenly over the tick.
  public var impulse = SIMD3<Double>.zero, twist = SIMD3<Double>.zero
  /// How much farther than by these it gets, in metres, and turns, in radians.
  public var shift = SIMD3<Double>.zero, turn = SIMD3<Double>.zero
  public init(impulse: SIMD3<Double> = .zero, twist: SIMD3<Double> = .zero, shift: SIMD3<Double> = .zero, turn: SIMD3<Double> = .zero) {
    (self.impulse, self.twist, self.shift, self.turn) = (impulse, twist, shift, turn)
  }
  public static let none = MachineBlow()
}
