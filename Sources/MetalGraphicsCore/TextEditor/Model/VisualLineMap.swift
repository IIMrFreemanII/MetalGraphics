/// How many visual rows each logical line of a document takes: one for a plain line, more when it
/// wraps, none when it is folded away. The rows' prefix sums sit in a Fenwick tree, so the first
/// row of a line and the line at a row are both O(log n), and one row changing is too. Wrapping
/// and folding share it: a wrapped line sets its row count, a fold sets 0 on the lines it hides.
///
/// Plain columns (two flat `[Int32]`), no per-line object. A structural edit (`replaceLines`)
/// rebuilds the tree in O(n).
public struct VisualLineMap: Sendable {
  private var counts: [Int32]
  /// 1-based Fenwick tree over `counts`; slot 0 is unused.
  private var tree: [Int32]
  private var total = 0
  /// The highest power of two not above the line count, where a descent starts.
  private var topBit = 0

  /// `lineCount` lines of one row each.
  public init(lineCount: Int) {
    self.counts = [Int32](repeating: 1, count: max(lineCount, 0))
    self.tree = []
    self.rebuild()
  }

  public var lineCount: Int { self.counts.count }
  /// The rows of all lines together.
  public var totalRows: Int { self.total }

  /// The rows `line` takes (0 for a folded line).
  public func rows(ofLine line: Int) -> Int { Int(self.counts[line]) }

  /// Sets the rows `line` takes: at least 1 for a shown line, 0 for a folded one.
  public mutating func setRows(_ rows: Int, forLine line: Int) {
    let new = Int32(max(rows, 0))
    let delta = new - self.counts[line]
    guard delta != 0 else { return }
    self.counts[line] = new
    self.total += Int(delta)
    var i = line + 1
    let n = self.counts.count
    while i <= n {
      self.tree[i] += delta
      i += i & -i
    }
  }

  /// An edit: the lines in `range` become `count` new lines of one row each (set them after).
  public mutating func replaceLines(_ range: Range<Int>, withCount count: Int) {
    if range.count == count {
      for line in range { self.setRows(1, forLine: line) }
      return
    }
    self.counts.replaceSubrange(range, with: repeatElement(1, count: max(count, 0)))
    self.rebuild()
  }

  /// The visual row `line` starts at: the rows of the lines above it. `lineCount` gives the total.
  public func row(ofLine line: Int) -> Int {
    var i = min(max(line, 0), self.counts.count)
    var sum: Int32 = 0
    while i > 0 {
      sum += self.tree[i]
      i -= i & -i
    }
    return Int(sum)
  }

  /// The line showing visual `row`, and which of its rows that is. A row past the end gives the
  /// last row there is; folded lines (no rows) are skipped.
  public func line(atRow row: Int) -> (line: Int, rowInLine: Int) {
    guard self.total > 0 else { return (0, 0) }
    var remaining = Int32(min(max(row, 0), self.total - 1))
    var position = 0
    var step = self.topBit
    let n = self.counts.count
    while step > 0 {
      let next = position + step
      if next <= n, self.tree[next] <= remaining {
        position = next
        remaining -= self.tree[next]
      }
      step >>= 1
    }
    return (position, Int(remaining))
  }

  private mutating func rebuild() {
    let n = self.counts.count
    self.tree = [Int32](repeating: 0, count: n + 1)
    var sum = 0
    for i in 0..<n {
      self.tree[i + 1] = self.counts[i]
      sum += Int(self.counts[i])
    }
    var i = 1
    while i <= n {
      let j = i + (i & -i)
      if j <= n { self.tree[j] += self.tree[i] }
      i += 1
    }
    self.total = sum
    self.topBit = n > 0 ? 1 << (Int.bitWidth - 1 - n.leadingZeroBitCount) : 0
  }
}
