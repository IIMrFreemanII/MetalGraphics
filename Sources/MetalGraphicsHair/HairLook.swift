import Foundation
import simd

/// The colour of hair and how it takes light, as people set it. 0...1 unless it says otherwise.
public struct HairLook: Codable, Hashable, Sendable {
  /// From white over blond, red and brown to black.
  public var melanin: Float
  /// How much of it is the red kind.
  public var redness: Float
  /// A colour over it, display sRGB. White changes nothing.
  public var dye: SIMD3<Float>
  /// How sharp the highlights are along the hair, and around it.
  public var roughness, roughnessAround: Float
  /// Degrees that the scales of a hair lean, which parts the white highlight from the coloured one.
  public var tilt: Float
  /// Differences from hair to hair.
  public var vary: Float
  /// The share of hairs without any colour of their own.
  public var grey: Float

  public init(melanin: Float = 0.76, redness: Float = 0.35, dye: SIMD3<Float> = [1, 1, 1], roughness: Float = 0.28,
              roughnessAround: Float = 0.3, tilt: Float = 2, vary: Float = 0.25, grey: Float = 0) {
    self.melanin = melanin
    self.redness = redness
    self.dye = dye
    self.roughness = roughness
    self.roughnessAround = roughnessAround
    self.tilt = tilt
    self.vary = vary
    self.grey = grey
  }

  public static let brown = HairLook()
  public static let blond = HairLook(melanin: 0.23, redness: 0.45, roughness: 0.3)

  public func validate() throws {
    for (name, value, range) in [
      ("melanin", melanin, Float(0)...1), ("redness", redness, 0...1), ("roughness", roughness, 0.05...1),
      ("roughnessAround", roughnessAround, 0.05...1), ("tilt", tilt, 0...10), ("vary", vary, 0...1), ("grey", grey, 0...1),
    ] where !range.contains(value) {
      throw HairError("\(name) must be \(range.lowerBound.formatted())...\(range.upperBound.formatted()).")
    }
    guard dye.min() >= 0, dye.max() <= 1 else { throw HairError("dye must be a colour of 0...1.") }
  }

  /// How well a hair bends light: that of keratin.
  public static let bending: Float = 1.55

  /// What a hair's melanin takes from light on its way through, for a way as long as half its thickness. The numbers
  /// for the two kinds are pbrt's; 0.73 of melanin is its brown, 1 nearly its black.
  public var melaninAbsorption: SIMD3<Float> {
    let amount = -log(max(1 - melanin, 1e-4))
    return amount * ((1 - redness) * SIMD3<Float>(0.419, 0.697, 1.37) + redness * SIMD3<Float>(0.187, 0.4, 1.05))
  }
  /// The same for the dye: hair of many hairs then looks about its colour (Chiang and others 2016, equation 9).
  public var dyeAbsorption: SIMD3<Float> {
    let b = roughnessAround
    let scale = 5.969 - 0.215 * b + 2.532 * b * b - 10.73 * pow(b, 3) + 5.574 * pow(b, 4) + 0.245 * pow(b, 5)
    func one(_ v: Float) -> Float {
      let linear = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
      let a = log(max(linear, 1e-3)) / scale
      return a * a
    }
    return [one(dye.x), one(dye.y), one(dye.z)]
  }
}
