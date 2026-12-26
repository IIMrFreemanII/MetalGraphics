/// The entries of a large symmetric matrix, its lower half. The same place may be added to more than once.
struct SparseEntries {
  let count: Int
  /// 1 for numbers, 2 for complex numbers: a + bi is the block (a, b, −b, a), by columns.
  let block: Int
  var rows = [Int32](), columns = [Int32](), values = [Double]()
  init(count: Int, block: Int = 1) {
    self.count = count
    self.block = block
  }
  mutating func add(_ i: Int, _ j: Int, _ value: Double) {
    rows.append(Int32(max(i, j)))
    columns.append(Int32(min(i, j)))
    values.append(value)
  }
  /// Row i, column j; at (j, i) stands its mirrored value.
  mutating func add(_ i: Int, _ j: Int, _ value: C2) {
    let v = i >= j ? value : mirrored(value)
    rows.append(Int32(max(i, j)))
    columns.append(Int32(min(i, j)))
    values.append(v.x)
    values.append(v.y)
    values.append(-v.y)
    values.append(v.x)
  }
}

/// Rounded to a step of 1 / `steps`. The solver spreads its work over the cores and its last digits differ from run to
/// run, by 10⁻¹² at most; rounded, the same input gives the same quads.
@inline(__always) func stepped(_ value: Double, _ steps: Int) -> Double { (value * Double(steps)).rounded() / Double(steps) }
