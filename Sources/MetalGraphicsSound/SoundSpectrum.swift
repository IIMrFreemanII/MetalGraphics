import Accelerate
import Foundation

/// How loud every frequency is as a sound goes on: forty columns a second, each from low to high in steps that the ear hears as equal.
///
/// A column shows about the last sixth of a second, so that notes 6 Hz apart are told apart. It is given late by half of that.
public final class SoundSpectrum {
  public static let rows = 160, rate = 40.0
  /// Hz of the lowest and the highest row.
  public static let hertz = 25.0...16_000.0
  private static let log = 13, size = 1 << log, half = size / 2, hop = Int(Air.rate / rate)
  private let setup = vDSP_create_fftsetup(vDSP_Length(log), FFTRadix(kFFTRadix2))!
  private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningNormalized, count: size, isHalfWindow: false)
  /// The last samples, twice, one after another, so that they always lie in a row somewhere.
  private var kept = [Float](repeating: 0, count: 2 * size), at = 0, fresh = 0
  private var part = [Float](repeating: 0, count: size), real = [Float](repeating: 0, count: half), imaginary = [Float](repeating: 0, count: half)
  private var power = [Float](repeating: 0, count: half), column = [Float](repeating: 0, count: rows)
  /// For every row the frequencies from half a step below it to half a step above, in bins.
  private let spans: [(from: Double, to: Double)]

  public init() {
    let bin = Air.rate / Double(Self.size), steps = Foundation.log2(Self.hertz.upperBound / Self.hertz.lowerBound) / Double(Self.rows - 1)
    spans = (0..<Self.rows).map { r in (Self.hertz.lowerBound * pow(2, (Double(r) - 0.5) * steps) / bin, Self.hertz.lowerBound * pow(2, (Double(r) + 0.5) * steps) / bin) }
  }
  deinit { vDSP_destroy_fftsetup(setup) }

  /// The row in which a frequency lies, between rows as a part.
  public static func row(_ hertz: Double) -> Double {
    Foundation.log2(max(1e-6, hertz) / Self.hertz.lowerBound) / Foundation.log2(Self.hertz.upperBound / Self.hertz.lowerBound) * Double(rows - 1)
  }

  /// Forgets what it heard.
  public func reset() {
    for i in kept.indices { kept[i] = 0 }
    (at, fresh) = (0, 0)
  }

  /// Takes pressures in Pa, the mean of all channels, and hands over every column that is done: by row, dB of the loudest note there.
  public func add(_ sound: [[Float]], _ hand: ([Float]) -> Void) {
    let count = sound.first?.count ?? 0, share = 1 / Float(max(1, sound.count))
    for i in 0..<count {
      var x: Float = 0
      for c in sound.indices { x += sound[c][i] }
      kept[at] = x * share
      kept[at + Self.size] = x * share
      at = (at + 1) % Self.size
      fresh += 1
      if fresh == Self.hop {
        fresh = 0
        work()
        hand(column)
      }
    }
  }

  private func work() {
    kept.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + at, 1, window, 1, &part, 1, vDSP_Length(Self.size)) }
    real.withUnsafeMutableBufferPointer { r in
      imaginary.withUnsafeMutableBufferPointer { m in
        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
        part.withUnsafeBufferPointer { p in
          p.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.half)) }
        }
        vDSP_fft_zrip(setup, &split, 1, vDSP_Length(Self.log), FFTDirection(kFFTDirection_Forward))
        // What stands beside 0 Hz belongs to half the rate, and nobody hears either.
        r[0] = 0
        m[0] = 0
        vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(Self.half))
      }
    }
    // A note with a mean square of 1 Pa² is 1 at its top: vDSP gives twice the transform, and the window, normalised to a mean square of 1, has a mean of √(2/3).
    let scale = 0.5 / (Float(Self.size) * Float(Self.size) * (2.0 / 3)), quiet = Float(Air.quiet * Air.quiet)
    for r in spans.indices {
      let (from, to) = spans[r], first = Int(from.rounded(.up)), last = min(Self.half - 1, Int(to.rounded(.down)))
      var top: Float = 0
      if last >= first {
        for k in first...last { top = max(top, power[k]) }
      }
      // Rows closer than bins take what lies between two.
      let middle = (from + to) / 2, k = min(Self.half - 2, Int(middle)), u = Float(middle - Double(k))
      top = max(top, power[k] + (power[k + 1] - power[k]) * u)
      column[r] = 10 * log10(max(1e-12, top * scale) / quiet)
    }
  }
}
