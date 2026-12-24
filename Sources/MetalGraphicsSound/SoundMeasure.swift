import Accelerate
import Foundation

/// Measures a stretch of sound, as a sound level meter and an analyser do.
public struct SoundMeasure {
  public let samples: [Float]
  public let rate: Double
  private let spectrum: Spectrum

  public init(_ samples: [Float], rate: Double = Air.rate) {
    self.samples = samples
    self.rate = rate
    spectrum = Spectrum(samples, rate: rate)
  }

  /// The level in dB.
  public var level: Double {
    guard !samples.isEmpty else { return Self.floor }
    let apart = Spectrum.apart(samples)
    return Self.decibels(vDSP.meanSquare(apart))
  }
  /// The level with the ear's A weighting in dB(A).
  public var weighted: Double {
    var sum = 0.0
    for (k, power) in spectrum.power.enumerated() { sum += power * Weighting.gain(Double(k) * spectrum.step) }
    return Self.decibels(sum)
  }

  /// An octave: its nominal middle in Hz and its level in dB.
  public struct Band: Equatable, Sendable { public let middle, level: Double }
  /// The ten octaves from 31.5 Hz to 16 kHz, unweighted.
  public var octaves: [Band] {
    [31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].enumerated().map { i, name in
      let middle = 1000 * pow(2, Double(i - 5))
      return Band(middle: name, level: level(from: middle / 2.0.squareRoot(), to: middle * 2.0.squareRoot()))
    }
  }

  /// dB(A) as a meter's needle shows it with the time weighting FAST (125 ms), every 10 ms from the first sample on.
  public var fast: [Double] {
    var ear = Weighting.sections(rate)
    let follows = 1 - exp(-1 / (0.125 * rate)), hop = 0.01 * rate
    var needle = 0.0, next = 0, shown: [Double] = []
    for (i, sample) in samples.enumerated() {
      var v = Double(sample)
      for s in ear.indices { v = ear[s].take(v) }
      needle += follows * (v * v - needle)
      while i == next {
        shown.append(Self.decibels(needle))
        next = Int((Double(shown.count) * hop).rounded())
      }
    }
    return shown
  }

  /// A clear note: its frequency in Hz and its level in dB.
  public struct Note: Equatable, Sendable { public let hertz, level: Double }

  /// The strongest note between two frequencies. Nil when there is nothing there.
  public func note(from low: Double, to high: Double) -> Note? {
    spectrum.peaks(from: low, to: high).max { $0.height < $1.height }.map(note)
  }
  /// The strongest notes of all between 20 Hz and 20 kHz, the strongest first, none nearer to a stronger one than 3 % of its frequency.
  public func notes(_ count: Int) -> [Note] {
    var found: [Spectrum.Peak] = []
    for peak in spectrum.peaks(from: 20, to: 20_000).sorted(by: { $0.height > $1.height }) {
      if found.count >= count { break }
      if !found.contains(where: { abs(peak.hertz - $0.hertz) < 0.03 * peak.hertz || spectrum.leaks($0, into: peak) }) { found.append(peak) }
    }
    return found.map(note).sorted { $0.level > $1.level }
  }
  /// The level of all sound between two frequencies.
  public func level(from low: Double, to high: Double) -> Double { Self.decibels(spectrum.meanSquare(from: low, to: high)) }

  private func note(_ peak: Spectrum.Peak) -> Note { Note(hertz: peak.hertz, level: Self.decibels(spectrum.lobe(peak))) }

  private static let floor = -200.0
  private static func decibels(_ meanSquare: Double) -> Double {
    meanSquare > 0 && meanSquare.isFinite ? max(floor, 10 * log10(meanSquare / (Air.quiet * Air.quiet))) : floor
  }
}

/// How the mean square of a stretch of sound is spread over its frequencies.
private struct Spectrum {
  /// A top of the spectrum: its bin, its frequency between bins and how high it stands there.
  struct Peak { let bin: Int, hertz, height: Double }

  /// Pa² in each bin from 0 Hz to half the rate, `step` Hz apart. Empty when there is no sound.
  let power: [Double]
  let step: Double
  /// How many bins are as wide as one over the length of the stretch.
  private let width: Double

  static func apart(_ samples: [Float]) -> [Double] {
    let wide = vDSP.floatToDouble(samples)
    return vDSP.add(-vDSP.mean(wide), wide)
  }

  init(_ samples: [Float], rate: Double) {
    let count = samples.count
    var log = 2
    while 1 << log < 2 * count { log += 1 }
    let size = 1 << log, half = size / 2
    step = rate / Double(size)
    width = Double(size) / Double(max(1, count))
    guard count > 0, let setup = vDSP_create_fftsetupD(vDSP_Length(log), FFTRadix(kFFTRadix2)) else {
      power = []
      return
    }
    defer { vDSP_destroy_fftsetupD(setup) }
    var real = [Double](repeating: 0, count: half), imaginary = real, windowed = 0.0
    for (i, value) in Self.apart(samples).enumerated() {
      let hann = 0.5 - 0.5 * cos(2 * .pi * (Double(i) + 0.5) / Double(count))
      windowed += hann * hann
      if i.isMultiple(of: 2) { real[i / 2] = value * hann } else { imaginary[i / 2] = value * hann }
    }
    real.withUnsafeMutableBufferPointer { r in
      imaginary.withUnsafeMutableBufferPointer { m in
        var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
        vDSP_fft_zripD(setup, &split, 1, vDSP_Length(log), FFTDirection(kFFTDirection_Forward))
      }
    }
    // vDSP gives twice the transform, and packs the bin at half the rate beside the one at 0 Hz.
    let scale = 1 / (4 * Double(size) * windowed)
    var power = [Double](repeating: 0, count: half + 1)
    power[0] = real[0] * real[0] * scale
    power[half] = imaginary[0] * imaginary[0] * scale
    for k in 1..<half { power[k] = 2 * (real[k] * real[k] + imaginary[k] * imaginary[k]) * scale }
    self.power = power
  }

  /// The part of the mean square between two frequencies. A bin on an edge gives the part of it that lies within.
  func meanSquare(from low: Double, to high: Double) -> Double {
    let last = power.count - 1, top = Double(last) * step
    let low = max(0, low), high = min(top, high)
    guard last > 0, high > low else { return 0 }
    var sum = 0.0
    for k in Int((low / step).rounded())...Int((high / step).rounded()) {
      let start = max(0, (Double(k) - 0.5) * step), end = min(top, (Double(k) + 0.5) * step)
      sum += power[k] * max(0, min(high, end) - max(low, start)) / (end - start)
    }
    return sum
  }

  /// The tops whose frequency lies between two frequencies, refined by a parabola through the logarithms.
  func peaks(from low: Double, to high: Double) -> [Peak] {
    let last = power.count - 1
    guard last > 1, high >= low else { return [] }
    let first = Int(max(1, min(Double(last), low / step - 1))), end = Int(max(0, min(Double(last - 1), high / step + 1)))
    guard end >= first else { return [] }
    return (first...end).compactMap { k in
      guard power[k] > 1e-30, power[k] > power[k - 1], power[k] >= power[k + 1] else { return nil }
      let a = log(max(power[k - 1], 1e-300)), b = log(power[k]), c = log(max(power[k + 1], 1e-300))
      let curve = a - 2 * b + c, off = curve < 0 ? max(-0.5, min(0.5, 0.5 * (a - c) / curve)) : 0
      let hertz = (Double(k) + off) * step
      // A null beside a top would make the parabola overshoot; a top never stands more than a tenth over its highest bin here.
      return hertz >= low && hertz <= high ? Peak(bin: k, hertz: hertz, height: min(1.1 * power[k], exp(b - 0.25 * (a - c) * off))) : nil
    }
  }

  /// The mean square of a note: all that the window spreads it over.
  func lobe(_ peak: Peak) -> Double {
    let reach = Int((3 * width).rounded(.up))
    return power[max(0, peak.bin - reach)...min(power.count - 1, peak.bin + reach)].reduce(0, +)
  }

  /// Whether a weaker top is no more than what the window itself spills from a stronger one.
  func leaks(_ strong: Peak, into weak: Peak) -> Bool {
    let apart = abs(weak.hertz - strong.hertz) / (step * width)
    guard apart > 2 else { return true }
    let spill = 1.5 / (.pi * apart * (apart * apart - 1))
    return weak.height <= strong.height * spill * spill
  }
}

/// The ear's A weighting of IEC 61672-1.
private enum Weighting {
  /// Hz: the corners of its curve.
  private static let f1 = 20.598997, f2 = 107.65265, f3 = 737.86223, f4 = 12194.217

  private static func curve(_ f: Double) -> Double {
    let q = f * f
    return f4 * f4 * q * q / ((q + f1 * f1) * ((q + f2 * f2) * (q + f3 * f3)).squareRoot() * (q + f4 * f4))
  }
  /// What it multiplies the mean square of a frequency by, 1 at 1 kHz.
  static func gain(_ f: Double) -> Double {
    let g = curve(f) / curve(1000)
    return g * g
  }

  /// A second-order filter and what it remembers.
  struct Section {
    var b0, b1, b2: Double
    let a1, a2: Double
    var z1 = 0.0, z2 = 0.0

    /// The bilinear form of an analogue filter with two real poles, with `zeros` of its zeros at 0 Hz (2 or 0).
    init(_ p: Double, _ q: Double, zeros: Int, rate: Double) {
      let k = 2 * rate, u = 2 * .pi * p, v = 2 * .pi * q, norm = (k + u) * (k + v)
      let gain = zeros == 2 ? k * k / norm : u * v / norm, sign = zeros == 2 ? -1.0 : 1.0
      (b0, b1, b2) = (gain, 2 * sign * gain, gain)
      let r = (u - k) / (u + k), s = (v - k) / (v + k)
      (a1, a2) = (r + s, r * s)
    }
    mutating func take(_ x: Double) -> Double {
      let y = b0 * x + z1
      z1 = b1 * x - a1 * y + z2
      z2 = b2 * x - a2 * y
      return y
    }
    /// How much it lets through at an angle of radians a sample.
    func size(_ w: Double) -> Double {
      let top = hypot(b0 + b1 * cos(w) + b2 * cos(2 * w), b1 * sin(w) + b2 * sin(2 * w))
      return top / hypot(1 + a1 * cos(w) + a2 * cos(2 * w), a1 * sin(w) + a2 * sin(2 * w))
    }
  }

  /// The filters that weigh sound as it comes, 1 at 1 kHz.
  static func sections(_ rate: Double) -> [Section] {
    var all = [Section(f1, f1, zeros: 2, rate: rate), Section(f2, f3, zeros: 2, rate: rate), Section(f4, f4, zeros: 0, rate: rate)]
    let at = all.reduce(1) { $0 * $1.size(2 * .pi * 1000 / rate) }
    all[0].b0 /= at
    all[0].b1 /= at
    all[0].b2 /= at
    return all
  }
}
