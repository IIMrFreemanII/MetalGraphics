import Foundation

/// A sample's distribution, in the sample's own unit (milliseconds, everywhere here).
public struct Summary: Codable, Equatable, Sendable {
  public var count: Int
  public var mean: Double
  public var median: Double
  public var p95: Double
  public var p99: Double
  public var max: Double

  public static let empty = Summary(count: 0, mean: 0, median: 0, p95: 0, p99: 0, max: 0)

  public init(count: Int, mean: Double, median: Double, p95: Double, p99: Double, max: Double) {
    self.count = count
    self.mean = mean
    self.median = median
    self.p95 = p95
    self.p99 = p99
    self.max = max
  }

  public init(_ samples: [Double]) {
    guard !samples.isEmpty else {
      self = .empty
      return
    }
    let sorted = samples.sorted()
    self.count = sorted.count
    self.mean = sorted.reduce(0, +) / Double(sorted.count)
    self.median = Self.percentile(sorted, 0.5)
    self.p95 = Self.percentile(sorted, 0.95)
    self.p99 = Self.percentile(sorted, 0.99)
    self.max = sorted[sorted.count - 1]
  }

  /// Linear interpolation between the closest ranks, of an ascending array.
  public static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let position = fraction * Double(sorted.count - 1)
    let lower = Int(position.rounded(.down))
    let upper = Swift.min(lower + 1, sorted.count - 1)
    let weight = position - Double(lower)
    return sorted[lower] * (1 - weight) + sorted[upper] * weight
  }
}

/// Mach absolute time, and converting it.
enum Clock {
  private static let nanosecondsPerTick: Double = {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    return Double(timebase.numer) / Double(timebase.denom)
  }()

  static func now() -> UInt64 { mach_absolute_time() }

  static func milliseconds(_ ticks: UInt64) -> Double { Double(ticks) * nanosecondsPerTick / 1_000_000 }
}
