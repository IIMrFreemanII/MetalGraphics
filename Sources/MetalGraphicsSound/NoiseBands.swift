import Foundation
import simd

/// Noise that is as loud in each of eight octaves as it is told, from the one around 63 Hz to the one around 8 kHz: what rolls, rubs, hisses and blows.
struct NoiseBands {
  typealias Eight = SIMD8<Float>
  /// The middles of the octaves in Hz.
  static let middles = SIMD8<Double>(62.5, 125, 250, 500, 1000, 2000, 4000, 8000)
  /// Kept: the noise of each octave, what its two filters remember, and how loud it was.
  private let at: Int
  private static let width = 0.9

  init(_ memory: SoundMemory, seed: Int) {
    at = memory.takeWide(4 * 6)
    let p = UnsafeMutableRawPointer(memory.values + at).assumingMemoryBound(to: SIMD8<UInt32>.self)
    for i in 0..<8 { p[0][i] = UInt32(truncatingIfNeeded: (seed * 8 + i + 1) &* 2_654_435_761) | 1 }
  }

  private struct Filter {
    var a1, a2, a3, k: Eight
    /// The noise in its own octave, in the one below and in the one above, for a loudness of 1.
    var own, low, high: SIMD8<Double>
  }
  private static let filter: Filter = {
    var f = Filter(a1: .zero, a2: .zero, a3: .zero, k: .zero, own: .zero, low: .zero, high: .zero)
    for i in 0..<8 {
      let g = tan(.pi * middles[i] / Air.rate), k = width, a = 1 / (1 + g * (g + k))
      (f.a1[i], f.a2[i], f.a3[i], f.k[i]) = (Float(a), Float(g * a), Float(g * g * a), Float(k))
      // The part of an even noise that comes through both filters from an octave around `middle`.
      func through(_ middle: Double) -> Double {
        var sum = 0.0
        for j in 0..<64 {
          let hertz = middle * pow(2, (Double(j) + 0.5) / 64 - 0.5)
          guard hertz < Air.rate / 2 else { continue }
          let w = tan(.pi * hertz / Air.rate) / g, h = 1 / (1 + pow((w - 1 / w) / k, 2))
          sum += h * h * hertz * log(2) / 64
        }
        return sum / (Air.rate / 2) / 3
      }
      (f.own[i], f.low[i], f.high[i]) = (through(middles[i]), through(middles[i] / 2), through(middles[i] * 2))
    }
    return f
  }()

  /// Adds so many samples. `loud` is the mean square that each octave has at the end, in Pa²; it gets there evenly.
  func add(_ m: UnsafeMutablePointer<Double>, _ count: Int, loud: SIMD8<Double>, into out: UnsafeMutablePointer<Double>) {
    let raw = UnsafeMutableRawPointer(m + at), noise = raw.assumingMemoryBound(to: SIMD8<UInt32>.self), s = raw.assumingMemoryBound(to: Eight.self), f = Self.filter
    let was = s[5]
    guard loud.max() > 1e-12 || was.max() > 0 else {
      s[5] = .zero
      return
    }
    // Every filter lets something of the octaves beside its own through: that much less is given to it.
    let want = simd_max(loud, SIMD8(repeating: 1e-14))
    var give = want / f.own
    for _ in 0..<3 {
      let up = SIMD8(give[1], give[2], give[3], give[4], give[5], give[6], give[7], 0) * SIMD8(f.low[1], f.low[2], f.low[3], f.low[4], f.low[5], f.low[6], f.low[7], 0)
      let down = SIMD8(0, give[0], give[1], give[2], give[3], give[4], give[5], give[6]) * SIMD8(0, f.high[0], f.high[1], f.high[2], f.high[3], f.high[4], f.high[5], f.high[6])
      give *= want / (give * f.own + up + down)
    }
    // Told to be silent it gets there, not nearly.
    let gain = loud.max() > 1e-12 ? Eight(give.squareRoot()) : .zero, step = (gain - was) / Float(count), k = f.k * f.k
    var g = was, x = noise[0], (b1, b2, c1, c2) = (s[1], s[2], s[3], s[4])
    for i in 0..<count {
      x ^= x &<< 13
      x ^= x &>> 17
      x ^= x &<< 5
      let n = Eight(SIMD8<Int32>(truncatingIfNeeded: x)) * 4.656613e-10
      g += step
      let v = n - b2, y = f.a1 * b1 + f.a2 * v, z = b2 + f.a2 * b1 + f.a3 * v
      (b1, b2) = (2 * y - b1, 2 * z - b2)
      let u = y - c2, p = f.a1 * c1 + f.a2 * u, q = c2 + f.a2 * c1 + f.a3 * u
      (c1, c2) = (2 * p - c1, 2 * q - c2)
      out[i] += Double((p * g * k).sum())
    }
    (noise[0], s[1], s[2], s[3], s[4], s[5]) = (x, b1, b2, c1, c2, gain)
  }
  /// The mean square of a level in dB.
  static func square(_ level: Double) -> Double { Air.quiet * Air.quiet * pow(10, level / 10) }
}
