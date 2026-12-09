import Foundation

/// How data values map onto an axis.
public enum ChartScaleType: UInt8, Sendable, BitwiseCopyable {
  case linear
  /// Base 10; the domain is kept above 0.
  case log
  /// Square root: a bubble's area.
  case sqrt
  /// Seconds since 1970, labelled as dates and times.
  case time
  /// Categories, one band each: bars, heatmap cells. The domain is 0...count.
  case band
}

/// A domain on an axis mapped linearly (after the scale's transform) onto a range of points.
public struct ChartScale: Equatable, Sendable {
  public var type: ChartScaleType
  public var lower: Double
  public var upper: Double
  /// Where `lower` and `upper` land, in points; the y range runs bottom to top.
  public var rangeLower: Float
  public var rangeUpper: Float
  /// A band's share left empty, split between its sides.
  public var bandPadding: Float = 0.2

  public init(type: ChartScaleType, lower: Double, upper: Double, rangeLower: Float, rangeUpper: Float) {
    self.type = type
    self.lower = lower
    self.upper = upper
    self.rangeLower = rangeLower
    self.rangeUpper = rangeUpper
  }

  @inline(__always) func transform(_ v: Double) -> Double {
    switch self.type {
    case .log: return log10(max(v, 1e-12))
    case .sqrt: return v < 0 ? -(-v).squareRoot() : v.squareRoot()
    default: return v
    }
  }

  @inline(__always) func untransform(_ v: Double) -> Double {
    switch self.type {
    case .log: return pow(10, v)
    case .sqrt: return v < 0 ? -(v * v) : v * v
    default: return v
    }
  }

  /// `value` in points.
  @inline(__always) public func map(_ value: Double) -> Float {
    let a = self.transform(self.lower), b = self.transform(self.upper)
    let t = b == a ? 0.5 : (self.transform(value) - a) / (b - a)
    return self.rangeLower + Float(t) * (self.rangeUpper - self.rangeLower)
  }

  /// The value at `point`.
  public func invert(_ point: Float) -> Double {
    let span = self.rangeUpper - self.rangeLower
    let t = span == 0 ? 0 : Double((point - self.rangeLower) / span)
    let a = self.transform(self.lower), b = self.transform(self.upper)
    return self.untransform(a + t * (b - a))
  }

  /// A band scale's step between band starts, in points.
  public var bandStep: Float { (self.rangeUpper - self.rangeLower) / Float(max(self.upper - self.lower, 1)) }

  /// Where band `index` starts and how wide it is, padding taken off: for a y band the start is
  /// its lower edge in points, which may be the larger number.
  public func band(_ index: Int) -> (start: Float, width: Float) {
    let step = self.bandStep
    let pad = step * self.bandPadding * 0.5
    return (self.rangeLower + step * Float(index) + pad, step - 2 * pad)
  }

  /// The band index at `point`, or nil outside.
  public func bandIndex(at point: Float) -> Int? {
    let step = self.bandStep
    guard step != 0 else { return nil }
    let i = Int(((point - self.rangeLower) / step).rounded(.down))
    return i >= 0 && Double(i) < self.upper - self.lower ? i : nil
  }
}

/// Where an axis puts its labels.
public enum ChartTicks {
  /// The time units ticks step by, in seconds (months and years approximated; their ticks are
  /// put on calendar boundaries).
  static let timeSteps: [Double] = [
    1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 3 * 3600, 6 * 3600, 12 * 3600,
    86400, 2 * 86400, 7 * 86400, 30 * 86400, 91 * 86400, 182 * 86400, 365 * 86400,
  ]

  /// A step of 1, 2 or 5 × 10ⁿ giving about `count` ticks across `lower`...`upper`.
  public static func niceStep(_ lower: Double, _ upper: Double, count: Int) -> Double {
    let span = upper - lower
    guard span > 0, span.isFinite, count > 0 else { return 1 }
    let raw = span / Double(count)
    let magnitude = pow(10, floor(log10(raw)))
    let residual = raw / magnitude
    // The smallest of 1, 2, 5, 10 that is at least the residual (with float noise).
    let nice: Double = residual <= 1.000001 ? 1 : residual <= 2.000001 ? 2 : residual <= 5.000001 ? 5 : 10
    return nice * magnitude
  }

  /// `lower`...`upper` widened to whole steps of `niceStep`.
  public static func nice(_ lower: Double, _ upper: Double, count: Int) -> (lower: Double, upper: Double) {
    guard upper > lower else { return (lower - 1, upper + 1) }
    let step = self.niceStep(lower, upper, count: count)
    return ((lower / step).rounded(.down) * step, (upper / step).rounded(.up) * step)
  }

  /// The tick values of `scale`, about `count` of them, into `out` (reused).
  public static func values(_ scale: ChartScale, count: Int, timeZone: TimeZone = .current, into out: inout [Double]) {
    out.removeAll(keepingCapacity: true)
    let lo = min(scale.lower, scale.upper), hi = max(scale.lower, scale.upper)
    guard hi > lo, count > 0 else { return }
    switch scale.type {
    case .band:
      let n = Int(hi - lo)
      let stride = max(1, Int((Double(n) / Double(max(count, 1))).rounded(.up)))
      var i = 0
      while i < n {
        out.append(Double(i))
        i += stride
      }
    case .log:
      var e = floor(log10(max(lo, 1e-12)))
      while pow(10, e) <= hi * 1.0000001 {
        let v = pow(10, e)
        if v >= lo * 0.9999999 { out.append(v) }
        e += 1
      }
      if out.count < 2 { self.linear(lo, hi, count, &out) }
    case .time:
      let step = self.timeStep(hi - lo, count: count)
      var t = (lo / step).rounded(.up) * step
      if step >= 86400 {
        // Days and longer: on local midnights.
        let offset = Double(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: lo)))
        t = ((lo + offset) / step).rounded(.up) * step - offset
      }
      while t <= hi + step * 1e-9, out.count < 64 {
        out.append(t)
        t += step
      }
    default:
      self.linear(lo, hi, count, &out)
    }
  }

  private static func linear(_ lo: Double, _ hi: Double, _ count: Int, _ out: inout [Double]) {
    out.removeAll(keepingCapacity: true)
    let step = self.niceStep(lo, hi, count: count)
    var v = (lo / step).rounded(.up) * step
    while v <= hi + step * 1e-9, out.count < 64 {
      // -0 and float noise read as 0.
      out.append(abs(v) < step * 1e-9 ? 0 : v)
      v += step
    }
  }

  /// The time step giving about `count` ticks over `span` seconds.
  public static func timeStep(_ span: Double, count: Int) -> Double {
    let raw = span / Double(max(count, 1))
    return self.timeSteps.first { $0 >= raw } ?? (raw / (365 * 86400)).rounded(.up) * 365 * 86400
  }
}

/// How a chart writes its numbers and dates: in the given locale (the user's by default), with
/// the precision the axis's step needs. Formatters are made once per locale and kept.
public final class ChartFormatter {
  public var locale: Locale {
    didSet { if self.locale != oldValue { self.reset() } }
  }
  /// The zone times are written in, and days start in.
  public var timeZone: TimeZone = .current {
    didSet { self.date.timeZone = self.timeZone }
  }
  /// Added after every value: a unit, " ms", "%".
  public var valueSuffix = ""
  private var number = NumberFormatter()
  private var numberDigits = -1
  private var date = DateFormatter()
  private var dateTemplate = ""

  public init(locale: Locale = .current) {
    self.locale = locale
    self.reset()
  }

  private func reset() {
    self.number = NumberFormatter()
    self.number.locale = self.locale
    self.number.numberStyle = .decimal
    self.numberDigits = -1
    self.date = DateFormatter()
    self.date.locale = self.locale
    self.date.timeZone = self.timeZone
    self.dateTemplate = ""
  }

  /// Fraction digits enough to tell ticks `step` apart.
  static func digits(for step: Double) -> Int {
    guard step > 0, step.isFinite else { return 0 }
    return min(max(Int(ceil(-log10(step) - 1e-9)), 0), 6)
  }

  /// `value` with `digits` fraction digits, thousands grouped, in the locale.
  public func number(_ value: Double, digits: Int) -> String {
    if digits != self.numberDigits {
      self.number.minimumFractionDigits = digits
      self.number.maximumFractionDigits = digits
      self.numberDigits = digits
    }
    let v = abs(value) < pow(10, -Double(digits)) * 0.5 ? 0 : value
    return (self.number.string(from: NSNumber(value: v)) ?? "\(v)") + self.valueSuffix
  }

  /// `value` without the suffix, compact for an axis: 12k, 3.4M past ten thousand.
  public func axisNumber(_ value: Double, step: Double) -> String {
    let a = abs(value)
    let suffix = self.valueSuffix
    defer { self.valueSuffix = suffix }
    self.valueSuffix = ""
    if a >= 1e9, step >= 1e8 { return self.number(value / 1e9, digits: Self.digits(for: step / 1e9)) + "B" }
    if a >= 1e6, step >= 1e5 { return self.number(value / 1e6, digits: Self.digits(for: step / 1e6)) + "M" }
    if a >= 1e4, step >= 1e3 { return self.number(value / 1e3, digits: Self.digits(for: step / 1e3)) + "k" }
    return self.number(value, digits: Self.digits(for: step))
  }

  /// A time `seconds` since 1970, as precise as `step` seconds calls for.
  public func time(_ seconds: Double, step: Double) -> String {
    let template: String
    if step < 60 { template = "jmmss" }
    else if step < 86400 { template = "jmm" }
    else if step < 28 * 86400 { template = "MMMd" }
    else if step < 360 * 86400 { template = "MMMyy" }
    else { template = "y" }
    if template != self.dateTemplate {
      self.date.setLocalizedDateFormatFromTemplate(template)
      self.dateTemplate = template
    }
    return self.date.string(from: Date(timeIntervalSince1970: seconds))
  }
}
