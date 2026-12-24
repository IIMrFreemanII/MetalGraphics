import simd

/// The time between two rows of what a machine tells, and the samples that lie in it. What is told between them follows smoothly from
/// the rows before and after.
struct SoundSpan {
  /// Four rows: the span lies between the second and the third.
  var rows: (UnsafePointer<Double>, UnsafePointer<Double>, UnsafePointer<Double>, UnsafePointer<Double>)
  /// The times of the rows.
  var times: SIMD4<Double>
  /// By sample, what each row counts there.
  var weights: UnsafePointer<SIMD4<Double>>
  var count: Int

  @inline(__always) func value(_ channel: Int, _ sample: Int) -> Double {
    simd_dot(weights[sample], SIMD4(rows.0[channel], rows.1[channel], rows.2[channel], rows.3[channel]))
  }
  /// As it is at the end.
  @inline(__always) func last(_ channel: Int) -> Double { rows.2[channel] }
  /// Whether next to nothing is told of it here.
  @inline(__always) func quiet(_ channel: Int) -> Bool {
    abs(rows.0[channel]) + abs(rows.1[channel]) + abs(rows.2[channel]) + abs(rows.3[channel]) < 1e-3
  }
  var seconds: Double { times[2] - times[1] }

  /// What rows at these times count at a time between the second and the third.
  static func weights(_ t: SIMD4<Double>, at x: Double) -> SIMD4<Double> {
    let long = max(t[2] - t[1], 1e-12), u = (x - t[1]) / long, v = 1 - u
    let first = u * v * v * long / max(t[2] - t[0], 1e-12), second = u * u * v * long / max(t[3] - t[1], 1e-12)
    return SIMD4(-first, v * v * (1 + 2 * u) + second, u * u * (1 + 2 * v) + first, -second)
  }
}

/// Noise that is the same each time it is asked for.
struct SoundNoise {
  private let at: Int
  init(_ memory: SoundMemory, seed: Int) {
    at = memory.take(1)
    memory.values[at] = Double(1 + (seed * 7_919 + 12_345) % 2_147_483_645)
  }
  /// From -1 to 1.
  @inline(__always) func next(_ m: UnsafeMutablePointer<Double>) -> Double {
    let x = Int(m[at]) * 16_807 % 2_147_483_647
    m[at] = Double(x)
    return Double(x) / 1_073_741_823.5 - 1
  }
}
