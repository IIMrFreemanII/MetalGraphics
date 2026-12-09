import Foundation

/// Deterministic data for charts: what the storybooks, the demo, the benchmarks and the tests
/// draw, so a golden never follows a random number. Every value is a function of a seed.
public enum ChartSamples {
  /// Fixed for goldens: the locale and zone the storybooks draw charts in.
  public static let locale = Locale(identifier: "en_US_POSIX")
  public static let timeZone = TimeZone(identifier: "UTC")!
  /// 28 September 2026, 14:00 UTC: where time series start.
  public static let start: Double = 1_790_604_000

  public static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
  public static let languages = ["Swift", "Metal", "C++", "Python", "Rust", "Other"]
  public static let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
  public static let hours = (0..<12).map { String(format: "%02d", $0 * 2) }
  public static let seriesNames = ["Series A", "Series B", "Series C", "Series D", "Series E", "Series F", "Series G", "Series H"]

  /// SplitMix64: a stream of numbers from a seed.
  public struct Random {
    private var state: UInt64
    public init(_ seed: UInt64) { self.state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
      self.state &+= 0x9E37_79B9_7F4A_7C15
      var z = self.state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
    /// 0..<1.
    public mutating func unit() -> Double { Double(self.next() >> 11) / Double(1 << 53) }
    /// Standard normal, by Box–Muller.
    public mutating func normal() -> Double {
      let u = max(self.unit(), 1e-12), v = self.unit()
      return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
  }

  /// `count` smooth random walks of `points` each, at x = 0, 1, 2…, named Series A, B…
  public static func walks(count: Int, points: Int, seed: UInt64 = 1, base: Double = 50, spread: Double = 4) -> [ChartSeriesStore] {
    (0..<count).map { k in
      var r = Random(seed &* 31 &+ UInt64(k))
      var y = base + Double(k) * 12
      var xs: [Double] = [], ys: [Double] = []
      xs.reserveCapacity(points)
      ys.reserveCapacity(points)
      for i in 0..<points {
        y += r.normal() * spread
        y += (base + Double(k) * 12 - y) * 0.05
        xs.append(Double(i))
        ys.append((y * 10).rounded() / 10)
      }
      return ChartSeriesStore(name: self.seriesNames[k % self.seriesNames.count], xs: xs, ys: ys)
    }
  }

  /// `count` series of one positive value per category (or signed, with `negative`).
  public static func categorical(count: Int, categories: Int, seed: UInt64 = 2, negative: Bool = false) -> [ChartSeriesStore] {
    (0..<count).map { k in
      var r = Random(seed &* 17 &+ UInt64(k))
      let values = (0..<categories).map { i -> Double in
        let v = 20 + 60 * r.unit() + Double(i % 4) * 5
        return ((negative && r.unit() < 0.35 ? -v * 0.6 : v) * 10).rounded() / 10
      }
      return ChartSeriesStore(name: self.seriesNames[k % self.seriesNames.count], values: values)
    }
  }

  /// `count` samples of a normal distribution (mean 50, sd 12), for a histogram.
  public static func normal(count: Int, seed: UInt64 = 3) -> [Double] {
    var r = Random(seed)
    return (0..<count).map { _ in 50 + 12 * r.normal() }
  }

  /// `count` points in two loose clusters; with `sizes`, a bubble size each.
  public static func scatter(count: Int, seed: UInt64 = 4, sizes: Bool = false, name: String = "Series A") -> ChartSeriesStore {
    var r = Random(seed)
    var xs: [Double] = [], ys: [Double] = [], zs: [Double] = []
    for i in 0..<count {
      let cluster = i % 3 == 0
      let x = (cluster ? 70 : 35) + r.normal() * (cluster ? 8 : 12)
      xs.append(x)
      ys.append(x * 0.6 + (cluster ? 10 : 25) + r.normal() * 8)
      zs.append(5 + r.unit() * 95)
    }
    return ChartSeriesStore(name: name, xs: xs, ys: ys, sizes: sizes ? zs : nil)
  }

  /// A `rows` × `columns` grid: smooth activity, or values around 0 when `diverging`.
  public static func matrix(rows: Int = 7, columns: Int = 12, seed: UInt64 = 5, diverging: Bool = false) -> ChartMatrix {
    var r = Random(seed)
    var values: [Double] = []
    for row in 0..<rows {
      for col in 0..<columns {
        let wave = sin(Double(col) / Double(max(columns - 1, 1)) * .pi) * (row < 5 ? 1 : 0.4)
        let v = diverging ? (wave - 0.5) * 2 + r.normal() * 0.25 : wave * 80 + r.unit() * 20
        values.append((v * 100).rounded() / 100)
      }
    }
    return ChartMatrix(
      rows: rows, columns: columns, values: values,
      rowLabels: Array(self.weekdays.prefix(rows)) + (rows > 7 ? (7..<rows).map { "R\($0 + 1)" } : []),
      columnLabels: Array(self.hours.prefix(columns)) + (columns > 12 ? (12..<columns).map { "C\($0 + 1)" } : [])
    )
  }

  /// A pie's shares, one per language.
  public static func shares(seed: UInt64 = 6) -> ChartSeriesStore {
    ChartSeriesStore(name: "Share", values: [38, 22, 16, 11, 8, 5])
  }

  /// The value of a live feed at sample `i`: smooth, with bursts, the same every run.
  public static func streamValue(_ i: Int) -> Double {
    let t = Double(i)
    let wave = sin(t / 900) * 18 + sin(t / 130) * 6 + sin(t / 17) * 2
    var h = UInt64(truncatingIfNeeded: i) &* 0x9E37_79B9_7F4A_7C15
    h ^= h >> 29
    let noise = Double(h & 0xFFFF) / 65535 * 4 - 2
    let burst = i % 4000 > 3900 ? 25.0 : 0
    return 50 + wave + noise + burst
  }

  /// A live feed of up to `capacity` points, `prefill` of them already in, one per 10 ms of x.
  public static func stream(capacity: Int = 100_000, prefill: Int = 100_000, name: String = "Signal") -> ChartSeriesStore {
    let store = ChartSeriesStore(name: name, capacity: capacity)
    let xs = (0..<prefill).map { Double($0) * 0.01 }
    let ys = (0..<prefill).map { self.streamValue($0) }
    store.replace(xs: xs, ys: ys)
    return store
  }

  /// Appends the next `count` points of `stream`'s feed.
  public static func feed(_ stream: ChartSeriesStore, count: Int) {
    let first = stream.appendedCount
    for i in first..<(first + count) { stream.append(x: Double(i) * 0.01, y: self.streamValue(i)) }
  }

  /// An hourly series over `days` days from `start`, in seconds since 1970: a time axis.
  public static func hourly(days: Int = 7, seed: UInt64 = 7, name: String = "Requests", base: Double = 1200) -> ChartSeriesStore {
    var r = Random(seed)
    var xs: [Double] = [], ys: [Double] = []
    for h in 0..<(days * 24) {
      xs.append(self.start + Double(h) * 3600)
      let daily = sin(Double(h % 24) / 24 * 2 * .pi - .pi / 2) * 0.4 + 1
      ys.append((base * daily + r.normal() * base * 0.06).rounded())
    }
    return ChartSeriesStore(name: name, xs: xs, ys: ys)
  }
}
