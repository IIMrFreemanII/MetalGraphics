/// Thins a sorted series to what its pixels can show: per column of the plot, the first, lowest,
/// highest and last point (M4), so every peak survives and no more than four points per column
/// are drawn, however many there are.
///
/// Columns sit on an absolute grid of `width` data units (column k covers k·width ..< (k+1)·width),
/// so when a window slides over a live series at a constant span the columns already made stay
/// right, and only the points appended since are folded in.
struct ChartDecimator {
  struct Bucket {
    var count: Int32 = 0
    var firstX = 0.0, firstY = 0.0
    var lastX = 0.0, lastY = 0.0
    var minX = 0.0, minY = Double.infinity
    var maxX = 0.0, maxY = -Double.infinity

    @inline(__always) mutating func add(_ x: Double, _ y: Double) {
      guard y.isFinite else { return }
      if self.count == 0 {
        self.firstX = x; self.firstY = y
      }
      self.lastX = x; self.lastY = y
      if y < self.minY { self.minY = y; self.minX = x }
      if y > self.maxY { self.maxY = y; self.maxX = x }
      self.count += 1
    }
  }

  private(set) var buckets: ContiguousArray<Bucket> = []
  /// The absolute column of `buckets[0]`.
  private(set) var firstBucket = 0
  private var width = 0.0
  private var store: ObjectIdentifier?
  private var resetVersion: UInt64 = .max
  private var processed = 0
  private var coveredEnd = false
  /// Points folded in by the last update: what an incremental update saves.
  private(set) var lastWork = 0

  @inline(__always) private func column(_ x: Double) -> Int { Int((x / self.width).rounded(.down)) }

  /// Brings the columns up to date for `lo`...`hi` at `columns` across. Returns the points it
  /// read.
  mutating func update(_ series: ChartSeriesStore, lo: Double, hi: Double, columns: Int) {
    let width = (hi - lo) / Double(max(columns, 1))
    guard width > 0, width.isFinite else {
      self.buckets.removeAll(keepingCapacity: true)
      self.lastWork = 0
      return
    }
    let id = ObjectIdentifier(series)
    let lastX = series.count > 0 ? series.x(series.count - 1) : lo
    let sameGrid = abs(width - self.width) <= self.width * 1e-9 && id == self.store && series.resetVersion == self.resetVersion
    let fresh = series.appendedCount - self.processed
    let low = Int((lo / width).rounded(.down)) - 1
    if sameGrid, self.coveredEnd, fresh >= 0, fresh <= series.count, low >= self.firstBucket {
      // Fold in what was appended, then drop the columns that left the window.
      for i in (series.count - fresh)..<series.count { self.add(series.x(i), series.y(i)) }
      let drop = min(low - self.firstBucket, self.buckets.count)
      if drop > 0 {
        self.buckets.removeFirst(drop)
        self.firstBucket += drop
      }
      self.lastWork = fresh
    } else {
      self.width = width
      self.store = id
      self.resetVersion = series.resetVersion
      self.buckets.removeAll(keepingCapacity: true)
      self.firstBucket = low
      // Whole columns, from the first one kept to the one after `hi`, as an incremental update
      // keeps them.
      let start = series.firstIndex(atOrAfter: Double(low) * width)
      let end = min(series.firstIndex(atOrAfter: (Double(self.column(hi)) + 2) * width), series.count)
      if start < end {
        for i in start..<end { self.add(series.x(i), series.y(i)) }
      }
      self.lastWork = max(end - start, 0)
    }
    self.processed = series.appendedCount
    self.coveredEnd = hi >= lastX
  }

  @inline(__always) private mutating func add(_ x: Double, _ y: Double) {
    let k = self.column(x)
    if k < self.firstBucket { return }
    let i = k - self.firstBucket
    while self.buckets.count <= i { self.buckets.append(Bucket()) }
    self.buckets[i].add(x, y)
  }

  /// The thinned points in `lo`...`hi` (and one column each side), in x order, into `xs`, `ys`.
  func emit(lo: Double, hi: Double, xs: inout [Double], ys: inout [Double]) {
    guard self.width > 0 else { return }
    let first = max(self.column(lo) - 1 - self.firstBucket, 0)
    let last = min(self.column(hi) + 1 - self.firstBucket, self.buckets.count - 1)
    guard first <= last else { return }
    for i in first...last {
      let b = self.buckets[i]
      guard b.count > 0 else { continue }
      xs.append(b.firstX); ys.append(b.firstY)
      if b.count == 1 { continue }
      let lowFirst = b.minX <= b.maxX
      let (ax, ay, bx, by) = lowFirst ? (b.minX, b.minY, b.maxX, b.maxY) : (b.maxX, b.maxY, b.minX, b.minY)
      if ax != b.firstX || ay != b.firstY { xs.append(ax); ys.append(ay) }
      if (bx != ax || by != ay) && (bx != b.lastX || by != b.lastY) { xs.append(bx); ys.append(by) }
      if b.lastX != xs[xs.count - 1] || b.lastY != ys[ys.count - 1] { xs.append(b.lastX); ys.append(b.lastY) }
    }
  }
}
