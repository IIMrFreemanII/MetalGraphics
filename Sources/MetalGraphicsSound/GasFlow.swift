import Foundation

/// How gas runs through an opening, as the solver of the machine has it, quick enough for every sample.
enum GasFlow {
  /// kg/s for each m², Pa and 1/√K, squared, by the pressure behind the opening over the one before it.
  nonisolated(unsafe) static let shape: UnsafePointer<Double> = {
    let k = PipeGas.kappa, critical = pow(2 / (k + 1), k / (k - 1)), p = UnsafeMutablePointer<Double>.allocate(capacity: 1026)
    for i in 0...1025 {
      let r = min(1, max(critical, Double(i) / 1024))
      p[i] = 2 * k / ((k - 1) * PipeGas.constant) * (pow(r, 2 / k) - pow(r, (k + 1) / k))
    }
    return UnsafePointer(p)
  }()

  /// The flow into a pipe in m³/s of its own gas, that both the cylinder and the wave in the pipe agree with. `wave` is what comes to
  /// the valve, in Pa over the air outside.
  @inline(__always)
  static func enter(_ pressure: Double, _ kelvin: Double, _ area: Double, wave: Double, impedance: Double, density: Double, heat: Double, held: Double) -> Double {
    guard area > 1e-9 else { return 0 }
    let shape = shape, outside = PipeGas.around, gap = pressure - outside - 2 * wave, out = gap > 0, z = impedance / density
    // The one it runs into has a pressure that rises with the flow.
    var p = max(2e4, outside + 2 * wave + impedance * held), flow = 0.0
    let size = area * area / (out ? kelvin : heat)
    for _ in 0..<3 {
      let high = out ? pressure : p, low = out ? min(p, pressure - 1) : min(pressure, p - 1)
      let x = max(0, low / high) * 1024, i = Int(x), f = x - Double(i)
      let squared = size * high * high * (shape[i] + f * (shape[i + 1] - shape[i])), k = squared / max(1, high - low)
      // flow² = k · (gap - z · flow)
      let b = k * z / 2
      flow = k * abs(gap) / (b + (b * b + k * abs(gap)).squareRoot())
      if !out { flow = -flow }
      p = max(2e4, outside + 2 * wave + z * flow)
    }
    return flow / density
  }
}
