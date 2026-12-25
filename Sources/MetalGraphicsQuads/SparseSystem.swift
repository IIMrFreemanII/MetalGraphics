import Accelerate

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

/// A factored symmetric positive matrix (Accelerate's sparse Cholesky).
final class SparseSystem {
  let size: Int
  private let factor: SparseOpaqueFactorization_Double
  private let order: Order

  /// The order to eliminate the unknowns in. It depends only on which entries there are, and finding it takes longest,
  /// so systems with the same entries share it.
  final class Order {
    fileprivate let symbolic: SparseOpaqueSymbolicFactorization
    fileprivate init(_ symbolic: SparseOpaqueSymbolicFactorization) { self.symbolic = symbolic }
    deinit { SparseCleanup(symbolic) }
  }

  /// `order` is taken from here when it is there, and left here when it is not.
  init?(_ entries: SparseEntries, order known: inout Order?) {
    size = entries.count * entries.block
    var kind = SparseAttributes_t()
    kind.kind = SparseSymmetric
    kind.triangle = SparseLowerTriangle
    let matrix = SparseConvertFromCoordinate(
      Int32(entries.count), Int32(entries.count), entries.rows.count, UInt8(entries.block), kind, entries.rows, entries.columns, entries.values)
    defer { SparseCleanup(matrix) }
    if known == nil {
      let options = SparseSymbolicFactorOptions(
        control: SparseDefaultControl, orderMethod: SparseOrderMetis, order: nil, ignoreRowsAndColumns: nil,
        malloc: { malloc($0) }, free: { free($0) }, reportError: { _ in })
      let symbolic = SparseFactor(SparseFactorizationCholesky, matrix.structure, options)
      guard symbolic.status == SparseStatusOK else {
        SparseCleanup(symbolic)
        return nil
      }
      known = Order(symbolic)
    }
    order = known!
    factor = SparseFactor(order.symbolic, matrix)
    guard factor.status == SparseStatusOK else {
      SparseCleanup(factor)
      return nil
    }
  }
  deinit { SparseCleanup(factor) }
  /// Solves for each of the columns, in place.
  func solve(_ columns: inout [Double]) {
    let count = columns.count / size
    columns.withUnsafeMutableBufferPointer { p in
      SparseSolve(factor, DenseMatrix_Double(rowCount: Int32(size), columnCount: Int32(count), columnStride: Int32(size), attributes: SparseAttributes_t(), data: p.baseAddress!))
    }
  }
}

/// Rounded to a step of 1 / `steps`. The solver spreads its work over the cores and its last digits differ from run to
/// run, by 10⁻¹² at most; rounded, the same input gives the same quads.
@inline(__always) func stepped(_ value: Double, _ steps: Int) -> Double { (value * Double(steps)).rounded() / Double(steps) }
