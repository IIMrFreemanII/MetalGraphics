import Foundation
import simd

/// Two gears, and a slider that a crank on the second one pushes through a rod.
public struct TransmissionFrame: Sendable {
  public let inputAngle, outputAngle, ratio, slider, rodAngle, residual: Float
  public let pin: SIMD2<Float>
  public init(_ input: MachineInput, tick: Int) {
    let s = input.settings
    let a = (Float(tick) / 120 * input.speed + 2 * input.phase) * Float.pi
    let ratio = -Float(s.driver) / Float(s.follower)
    let b = a * ratio
    let y = s.crank * sin(b)
    let x = s.crank * cos(b)
    let distance = sqrt(max(0, s.rod * s.rod - y * y))
    self.init(s, values: [a, b, x + distance, atan2(-y, distance)])
  }
  init(_ s: MachineSettings, values: SIMD4<Float>) {
    inputAngle = values.x
    outputAngle = values.y
    ratio = -Float(s.driver) / Float(s.follower)
    pin = [s.crank * cos(values.y), s.crank * sin(values.y)]
    slider = values.z
    rodAngle = values.w
    let end = pin + SIMD2(cos(rodAngle), sin(rodAngle)) * s.rod
    residual = length(end - SIMD2(slider, 0))
  }
}
