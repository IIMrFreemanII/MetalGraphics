import Foundation

/// Hears that a chart's data changed: a retained chart, which then redraws. Held weakly.
public protocol ChartDataObserver: AnyObject {
  func chartDataDidChange()
}

struct ChartObserverList {
  private struct Entry { weak var observer: (any ChartDataObserver)? }
  private var entries: [Entry] = []

  mutating func add(_ observer: any ChartDataObserver) {
    self.entries.removeAll { $0.observer == nil || $0.observer === observer }
    self.entries.append(Entry(observer: observer))
  }

  mutating func remove(_ observer: any ChartDataObserver) {
    self.entries.removeAll { $0.observer == nil || $0.observer === observer }
  }

  func notify() {
    for e in self.entries { e.observer?.chartDataDidChange() }
  }
}

/// One series of a chart: x and y values, and an optional size (a bubble's), in columns. Owned
/// by the app, as a `TextDocument` is, and read by reference: a chart never copies it per frame.
///
/// Appending is the cheap path. A store made with a `capacity` is a ring: past it, each append
/// drops the oldest point, so a live feed keeps the last `capacity` points. Charts notice changes
/// by `version`, and tell an append (`appendedCount` grew, `resetVersion` unchanged) from anything
/// else, so a streaming chart decimates only what is new.
///
/// Not thread safe: write it on the thread of the window that draws it, or post to it.
public final class ChartSeriesStore {
  /// The series' name: the legend's and the tooltip's.
  public var name: String
  /// The most points kept; 0 keeps all.
  public let capacity: Int
  /// Bumps on every change.
  public private(set) var version: UInt64 = 0
  /// Bumps on every change but an append: a replace, a removal, a clear.
  public private(set) var resetVersion: UInt64 = 0
  /// Points appended since the last reset, including those a ring has dropped since.
  public private(set) var appendedCount = 0
  /// Whether every x is at least the one before it: what decimation and x lookups need.
  public private(set) var isSortedByX = true

  private var xs: ContiguousArray<Double> = []
  private var ys: ContiguousArray<Double> = []
  private var zs: ContiguousArray<Double> = []
  /// Ring start, when full.
  private var start = 0
  private var extentDirty = true
  private var cachedX = (lo: 0.0, hi: 0.0)
  private var cachedY = (lo: 0.0, hi: 0.0)
  private var observers = ChartObserverList()

  /// Tells `observer` of every change, until removed or gone.
  public func addObserver(_ observer: any ChartDataObserver) { self.observers.add(observer) }
  public func removeObserver(_ observer: any ChartDataObserver) { self.observers.remove(observer) }

  public init(name: String, capacity: Int = 0) {
    self.name = name
    self.capacity = max(capacity, 0)
    if capacity > 0 {
      self.xs.reserveCapacity(capacity)
      self.ys.reserveCapacity(capacity)
    }
  }

  /// A series of `xs` and `ys`, paired by index; `sizes`, if given, too.
  public convenience init(name: String, xs: [Double], ys: [Double], sizes: [Double]? = nil) {
    self.init(name: name)
    self.replace(xs: xs, ys: ys, sizes: sizes)
  }

  /// A series of `values` at x = 0, 1, 2…: a category's index for bars, a pie's slices.
  public convenience init(name: String, values: [Double]) {
    self.init(name: name, xs: values.indices.map(Double.init), ys: values)
  }

  public var count: Int { self.xs.count }
  public var isEmpty: Bool { self.xs.isEmpty }
  public var hasSizes: Bool { !self.zs.isEmpty }

  @inline(__always) private func slot(_ i: Int) -> Int {
    let j = self.start + i
    return j < self.xs.count ? j : j - self.xs.count
  }

  /// The `i`th point's x, oldest first.
  @inline(__always) public func x(_ i: Int) -> Double { self.xs[self.slot(i)] }
  @inline(__always) public func y(_ i: Int) -> Double { self.ys[self.slot(i)] }
  /// The `i`th point's size; 1 when the series has none.
  @inline(__always) public func size(_ i: Int) -> Double { self.zs.isEmpty ? 1 : self.zs[self.slot(i)] }

  /// Adds a point at the end; a full ring drops its oldest.
  public func append(x: Double, y: Double, size: Double? = nil) {
    if let last = self.xs.isEmpty ? nil : self.x(self.count - 1), x < last { self.isSortedByX = false }
    if self.capacity > 0, self.xs.count == self.capacity {
      self.xs[self.start] = x
      self.ys[self.start] = y
      if !self.zs.isEmpty { self.zs[self.start] = size ?? 1 }
      self.start = (self.start + 1) % self.capacity
      self.extentDirty = true
    } else {
      self.xs.append(x)
      self.ys.append(y)
      if let size {
        if self.zs.isEmpty && self.xs.count > 1 { self.zs = ContiguousArray(repeating: 1, count: self.xs.count - 1) }
        self.zs.append(size)
      } else if !self.zs.isEmpty {
        self.zs.append(1)
      }
      if !self.extentDirty {
        self.cachedX = (min(self.cachedX.lo, x), max(self.cachedX.hi, x))
        self.cachedY = (min(self.cachedY.lo, y), max(self.cachedY.hi, y))
      }
    }
    self.appendedCount += 1
    self.version &+= 1
    self.observers.notify()
  }

  /// Replaces every point.
  public func replace(xs: [Double], ys: [Double], sizes: [Double]? = nil) {
    precondition(xs.count == ys.count, "ChartSeriesStore: xs and ys differ in length")
    var xs = ContiguousArray(xs), ys = ContiguousArray(ys)
    if self.capacity > 0, xs.count > self.capacity {
      xs.removeFirst(xs.count - self.capacity)
      ys.removeFirst(ys.count - self.capacity)
    }
    self.xs = xs
    self.ys = ys
    self.zs = sizes.map { ContiguousArray($0.suffix(xs.count)) } ?? []
    self.start = 0
    self.isSortedByX = zip(xs, xs.dropFirst()).allSatisfy { $0 <= $1 }
    self.didReset()
  }

  /// Replaces the y values, keeping the xs: new data for the same categories, which a chart
  /// animates to.
  public func replace(ys: [Double]) {
    precondition(ys.count == self.count, "ChartSeriesStore: replace(ys:) with \(ys.count) values for \(self.count) points")
    for i in 0..<ys.count { self.ys[self.slot(i)] = ys[i] }
    self.didReset()
  }

  public func removeAll() {
    self.xs.removeAll(keepingCapacity: true)
    self.ys.removeAll(keepingCapacity: true)
    self.zs.removeAll(keepingCapacity: true)
    self.start = 0
    self.isSortedByX = true
    self.didReset()
  }

  private func didReset() {
    self.extentDirty = true
    self.appendedCount = self.xs.count
    self.version &+= 1
    self.resetVersion &+= 1
    self.observers.notify()
  }

  private func updateExtent() {
    guard self.extentDirty else { return }
    self.extentDirty = false
    guard !self.xs.isEmpty else {
      self.cachedX = (0, 0)
      self.cachedY = (0, 0)
      return
    }
    var xlo = Double.infinity, xhi = -Double.infinity, ylo = Double.infinity, yhi = -Double.infinity
    for i in 0..<self.xs.count {
      let x = self.xs[i], y = self.ys[i]
      if x < xlo { xlo = x }
      if x > xhi { xhi = x }
      if y.isFinite {
        if y < ylo { ylo = y }
        if y > yhi { yhi = y }
      }
    }
    self.cachedX = (xlo, xhi)
    self.cachedY = ylo <= yhi ? (ylo, yhi) : (0, 0)
  }

  /// The smallest and largest x; (0, 0) when empty.
  public var xExtent: (lo: Double, hi: Double) {
    self.updateExtent()
    return self.cachedX
  }

  /// The smallest and largest finite y; (0, 0) when empty.
  public var yExtent: (lo: Double, hi: Double) {
    self.updateExtent()
    return self.cachedY
  }

  /// The first index whose x is at least `x`, by binary search; `count` when none is. Needs
  /// `isSortedByX`.
  public func firstIndex(atOrAfter x: Double) -> Int {
    var lo = 0, hi = self.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if self.x(mid) < x { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  /// The index whose x is nearest `x`; nil when empty. Needs `isSortedByX`.
  public func nearestIndex(to x: Double) -> Int? {
    guard self.count > 0 else { return nil }
    let i = self.firstIndex(atOrAfter: x)
    if i == 0 { return 0 }
    if i == self.count { return self.count - 1 }
    return x - self.x(i - 1) <= self.x(i) - x ? i - 1 : i
  }
}

/// A grid of values, for a heatmap: `rows` × `columns`, row-major, with a label per row and
/// per column. Owned by the app and read by reference.
public final class ChartMatrix {
  public private(set) var rows: Int
  public private(set) var columns: Int
  public private(set) var values: ContiguousArray<Double>
  public var rowLabels: [String]
  public var columnLabels: [String]
  public private(set) var version: UInt64 = 0
  private var observers = ChartObserverList()

  public func addObserver(_ observer: any ChartDataObserver) { self.observers.add(observer) }
  public func removeObserver(_ observer: any ChartDataObserver) { self.observers.remove(observer) }

  public init(rows: Int, columns: Int, values: [Double], rowLabels: [String] = [], columnLabels: [String] = []) {
    precondition(values.count == rows * columns, "ChartMatrix: \(values.count) values for \(rows) × \(columns)")
    self.rows = rows
    self.columns = columns
    self.values = ContiguousArray(values)
    self.rowLabels = rowLabels
    self.columnLabels = columnLabels
  }

  @inline(__always) public func value(row: Int, column: Int) -> Double { self.values[row * self.columns + column] }

  public func set(row: Int, column: Int, _ value: Double) {
    self.values[row * self.columns + column] = value
    self.version &+= 1
    self.observers.notify()
  }

  public func replace(rows: Int, columns: Int, values: [Double]) {
    precondition(values.count == rows * columns, "ChartMatrix: \(values.count) values for \(rows) × \(columns)")
    self.rows = rows
    self.columns = columns
    self.values = ContiguousArray(values)
    self.version &+= 1
    self.observers.notify()
  }

  /// The smallest and largest finite value.
  public var extent: (lo: Double, hi: Double) {
    var lo = Double.infinity, hi = -Double.infinity
    for v in self.values where v.isFinite {
      lo = min(lo, v)
      hi = max(hi, v)
    }
    return lo <= hi ? (lo, hi) : (0, 0)
  }
}

/// Histogram bins: what a `BarMark` over a linear x draws a histogram from.
public enum ChartBinning {
  /// How many bins.
  public enum Rule: Equatable, Sendable {
    case count(Int)
    /// Freedman–Diaconis: a width from the interquartile range, capped at 200 bins.
    case automatic
  }

  /// `values` counted into equal bins: a store whose x is each bin's centre and y its count,
  /// and the bins' width.
  public static func bin(_ values: [Double], rule: Rule = .automatic, name: String = "Count") -> (store: ChartSeriesStore, width: Double) {
    let finite = values.filter(\.isFinite).sorted()
    guard let lo = finite.first, let hi = finite.last, hi > lo else {
      return (ChartSeriesStore(name: name, xs: finite.isEmpty ? [] : [finite[0]], ys: finite.isEmpty ? [] : [Double(finite.count)]), 1)
    }
    let count: Int
    switch rule {
    case .count(let n): count = max(n, 1)
    case .automatic:
      let q1 = finite[finite.count / 4], q3 = finite[(finite.count * 3) / 4]
      let width = 2 * (q3 - q1) / cbrt(Double(finite.count))
      count = width > 0 ? min(max(Int(((hi - lo) / width).rounded(.up)), 1), 200) : 10
    }
    let width = (hi - lo) / Double(count)
    var counts = [Double](repeating: 0, count: count)
    for v in finite { counts[min(Int((v - lo) / width), count - 1)] += 1 }
    let xs = (0..<count).map { lo + (Double($0) + 0.5) * width }
    return (ChartSeriesStore(name: name, xs: xs, ys: counts), width)
  }
}
