import Foundation

/// A brake's disc, which every stop heats and the air cools, and its pads, which hold it less when it is very hot.
public struct MachineDisc: Equatable, Sendable {
  /// °C at which it starts, and of the air.
  public var start, around: Double
  /// Kilograms, m² of its surface and its diameter in metres.
  public var mass, area, across: Double
  /// The part of the heat that goes into the disc. The pads get the rest.
  public var keeps: Double
  /// How well it glows, 1 for black.
  public var glows: Double
  /// °C at which the pads hold best, how much better than cold that is, and the part of it that is lost `fall` degrees further on.
  public var best, gains, fades, fall: Double
  public init(
    mass: Double, area: Double, across: Double, start: Double = 20, around: Double = 20, keeps: Double = 0.95, glows: Double = 0.55, best: Double = 400,
    gains: Double = 0.1, fades: Double = 1.0 / 3, fall: Double = 300
  ) {
    self.mass = mass
    self.area = area
    self.across = across
    self.start = start
    self.around = around
    self.keeps = keeps
    self.glows = glows
    self.best = best
    self.gains = gains
    self.fades = fades
    self.fall = fall
  }
}

/// What the temperature of a disc does, and what does it.
enum BrakeHeat {
  /// What a brake remembers: °C, and the J it was given and gave away.
  static let disc = 0, made = 1, given = 2, size = 3
  private static let zero = 273.15

  /// The part of its torque that a brake has at a temperature, 1 at 20 °C.
  static func hold(_ d: MachineDisc, _ celsius: Double) -> Double {
    let over = max(0, min(1, (celsius - d.best) / d.fall))
    return (1 + d.gains * max(0, min(1, (celsius - 20) / (d.best - 20)))) * (1 - d.fades * over * over * (3 - 2 * over))
  }
  /// J/(kg·K) of cast iron, a tenth more at 500 °C.
  static func capacity(_ celsius: Double) -> Double { 449 * (1 + 0.1 * (celsius - 20) / 480) }
  /// W/(m²·K) that air takes along at a speed. Still air takes 8.
  static func blown(_ d: MachineDisc, _ speed: Double) -> Double {
    max(8, 0.7 * 0.026 / d.across * pow(1.17 * speed * d.across / 1.8e-5, 0.55))
  }
  /// A step of `h` in which the pads turn so many W into heat.
  static func step(_ d: MachineDisc, _ m: UnsafeMutablePointer<Double>, rubs: Double, air: Double, _ h: Double) {
    let now = m[disc], hot = now + zero, cool = d.around + zero
    let out = d.area * (blown(d, air) * (now - d.around) + d.glows * 5.670_374e-8 * (hot * hot * hot * hot - cool * cool * cool * cool))
    m[disc] = now + h * (d.keeps * rubs - out) / (d.mass * capacity(now))
    m[made] += h * d.keeps * rubs
    m[given] += h * out
  }
}
