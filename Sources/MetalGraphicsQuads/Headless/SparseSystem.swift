/// A factored symmetric positive matrix, where there is no Accelerate: a Cholesky factorization on sparse columns, in an order found by nested dissection.
/// One thread and no hashed collections, so that the same input gives the same output, bit for bit.
final class SparseSystem {
  let size: Int
  private let order: Order
  /// L of L Lᵀ, by columns as `order` lays them out: the diagonal first, the rows after it ascending.
  private let factor: [Double]

  /// The order to eliminate the unknowns in, and where the factor then has numbers. It depends only on which entries there are, and finding it takes longest,
  /// so systems with the same entries share it.
  final class Order {
    /// For every unknown its place in the order.
    fileprivate let place: [Int32]
    /// The upper half of the matrix in that order, by columns.
    fileprivate let matrix: (start: [Int], row: [Int32])
    fileprivate let columns: (start: [Int], row: [Int32])
    /// For every row of the factor the columns that have a number there, each after those it depends on.
    fileprivate let rows: (start: [Int], column: [Int32])

    fileprivate init(place: [Int32], matrix: (start: [Int], row: [Int32])) {
      self.place = place
      self.matrix = matrix
      let n = place.count
      // The elimination tree: a column's parent is the first row below the diagonal that has a number in it.
      var parent = [Int32](repeating: -1, count: n), ancestor = parent
      for k in 0..<n {
        for p in matrix.start[k]..<matrix.start[k + 1] {
          var i = Int(matrix.row[p])
          while i != -1 && i < k {
            let next = Int(ancestor[i])
            ancestor[i] = Int32(k)
            if next == -1 { parent[i] = Int32(k) }
            i = next
          }
        }
      }
      // Row k has numbers in the columns on the ways up the tree from the matrix's entries to k.
      var seen = [Int32](repeating: -1, count: n), stack = [Int32](repeating: 0, count: n), counts = [Int](repeating: 1, count: n)
      var rowStart = [0], rowColumn: [Int32] = []
      rowStart.reserveCapacity(n + 1)
      for k in 0..<n {
        var top = n
        seen[k] = Int32(k)
        for p in matrix.start[k]..<matrix.start[k + 1] {
          var i = Int(matrix.row[p]), length = 0
          while i != -1 && i < k && seen[i] != Int32(k) {
            stack[length] = Int32(i)
            length += 1
            seen[i] = Int32(k)
            i = Int(parent[i])
          }
          while length > 0 {
            length -= 1
            top -= 1
            stack[top] = stack[length]
          }
        }
        for i in top..<n {
          rowColumn.append(stack[i])
          counts[Int(stack[i])] += 1
        }
        rowStart.append(rowColumn.count)
      }
      rows = (rowStart, rowColumn)
      var start = [Int](repeating: 0, count: n + 1)
      for j in 0..<n { start[j + 1] = start[j] + counts[j] }
      var row = [Int32](repeating: 0, count: start[n]), next = start
      for k in 0..<n {
        row[next[k]] = Int32(k)
        next[k] += 1
        for p in rowStart[k]..<rowStart[k + 1] {
          let j = Int(rowColumn[p])
          row[next[j]] = Int32(k)
          next[j] += 1
        }
      }
      columns = (start, row)
    }
  }

  /// `order` is taken from here when it is there, and left here when it is not.
  init?(_ entries: SparseEntries, order known: inout Order?) {
    size = entries.count * entries.block
    let place = known?.place ?? Self.places(entries)
    guard place.count == size else { return nil }
    let matrix = Self.upper(entries, place)
    let order: Order
    if let known {
      // Other entries than the order was made for would give numbers that mean nothing.
      guard known.matrix.start == matrix.start, known.matrix.row == matrix.row else { return nil }
      order = known
    } else {
      order = Order(place: place, matrix: (matrix.start, matrix.row))
      known = order
    }
    guard let factor = Self.factorize(order, matrix.value) else { return nil }
    self.order = order
    self.factor = factor
  }

  /// Solves for each of the columns, in place.
  func solve(_ columns: inout [Double]) {
    let n = size
    guard n > 0 else { return }
    var x = [Double](repeating: 0, count: n)
    order.place.withUnsafeBufferPointer { place in
      order.columns.start.withUnsafeBufferPointer { start in
        order.columns.row.withUnsafeBufferPointer { row in
          factor.withUnsafeBufferPointer { l in
            x.withUnsafeMutableBufferPointer { x in
              for first in stride(from: 0, to: columns.count / n * n, by: n) {
                for i in 0..<n { x[Int(place[i])] = columns[first + i] }
                for j in 0..<n {
                  let value = x[j] / l[start[j]]
                  x[j] = value
                  for p in start[j] + 1..<start[j + 1] { x[Int(row[p])] -= l[p] * value }
                }
                for j in stride(from: n - 1, through: 0, by: -1) {
                  var value = x[j]
                  for p in start[j] + 1..<start[j + 1] { value -= l[p] * x[Int(row[p])] }
                  x[j] = value / l[start[j]]
                }
                for i in 0..<n { columns[first + i] = x[Int(place[i])] }
              }
            }
          }
        }
      }
    }
  }

  /// Row by row: what a row has left of the matrix, less what the columns before it take, is its part of the factor. Nil when the matrix is not positive.
  private static func factorize(_ order: Order, _ values: [Double]) -> [Double]? {
    let n = order.place.count
    var factor = [Double](repeating: 0, count: order.columns.row.count), x = [Double](repeating: 0, count: n), next = order.columns.start
    let done: Bool = order.matrix.start.withUnsafeBufferPointer { matrixStart in
      order.matrix.row.withUnsafeBufferPointer { matrixRow in
        order.rows.start.withUnsafeBufferPointer { rowStart in
          order.rows.column.withUnsafeBufferPointer { rowColumn in
            order.columns.start.withUnsafeBufferPointer { start in
              order.columns.row.withUnsafeBufferPointer { row in
                factor.withUnsafeMutableBufferPointer { l in
                  x.withUnsafeMutableBufferPointer { x in
                    next.withUnsafeMutableBufferPointer { next in
                      for k in 0..<n {
                        for p in matrixStart[k]..<matrixStart[k + 1] { x[Int(matrixRow[p])] = values[p] }
                        var diagonal = x[k]
                        x[k] = 0
                        for q in rowStart[k]..<rowStart[k + 1] {
                          let j = Int(rowColumn[q]), value = x[j] / l[start[j]], end = next[j]
                          x[j] = 0
                          for p in start[j] + 1..<end { x[Int(row[p])] -= l[p] * value }
                          diagonal -= value * value
                          l[end] = value
                          next[j] = end + 1
                        }
                        guard diagonal > 0, diagonal.isFinite else { return false }
                        l[start[k]] = diagonal.squareRoot()
                        next[k] = start[k] + 1
                      }
                      return true
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    return done ? factor : nil
  }

  /// Sorts pairs into columns and makes one of those at the same place, adding their values in the order they came.
  private static func compressed(_ size: Int, _ row: [Int32], _ column: [Int32], _ value: [Double]?) -> (start: [Int], row: [Int32], value: [Double]) {
    var end = [Int](repeating: 0, count: size + 1)
    for c in column { end[Int(c) + 1] += 1 }
    for j in 0..<size { end[j + 1] += end[j] }
    var next = end, rows = [Int32](repeating: 0, count: row.count), values = [Double](repeating: 0, count: value == nil ? 0 : row.count)
    for e in row.indices {
      let j = Int(column[e])
      rows[next[j]] = row[e]
      if let value { values[next[j]] = value[e] }
      next[j] += 1
    }
    var slot = [Int](repeating: -1, count: size), start = [0], count = 0
    start.reserveCapacity(size + 1)
    for j in 0..<size {
      let first = count
      for p in end[j]..<end[j + 1] {
        let i = Int(rows[p])
        if slot[i] >= first {
          if value != nil { values[slot[i]] += values[p] }
        } else {
          slot[i] = count
          rows[count] = rows[p]
          if value != nil { values[count] = values[p] }
          count += 1
        }
      }
      start.append(count)
    }
    rows.removeLast(rows.count - count)
    if value != nil { values.removeLast(values.count - count) }
    return (start, rows, values)
  }

  /// The upper half of the matrix of single numbers in the order of `place`. Of a block on the diagonal only the lower half counts.
  private static func upper(_ entries: SparseEntries, _ place: [Int32]) -> (start: [Int], row: [Int32], value: [Double]) {
    let b = entries.block
    var row: [Int32] = [], column: [Int32] = [], value: [Double] = []
    row.reserveCapacity(entries.values.count)
    column.reserveCapacity(entries.values.count)
    value.reserveCapacity(entries.values.count)
    for e in entries.rows.indices {
      let i = Int(entries.rows[e]), j = Int(entries.columns[e])
      for c in 0..<b {
        for r in (i == j ? c : 0)..<b {
          let x = place[i * b + r], y = place[j * b + c]
          row.append(min(x, y))
          column.append(max(x, y))
          value.append(entries.values[e * b * b + c * b + r])
        }
      }
    }
    return compressed(place.count, row, column, value)
  }

  // MARK: - The order

  private static func places(_ entries: SparseEntries) -> [Int32] {
    let count = entries.count, b = entries.block
    var from: [Int32] = [], to: [Int32] = []
    for e in entries.rows.indices where entries.rows[e] != entries.columns[e] {
      from += [entries.rows[e], entries.columns[e]]
      to += [entries.columns[e], entries.rows[e]]
    }
    let graph = compressed(count, from, to, nil)
    var dissection = Dissection(start: graph.start, neighbor: graph.row)
    dissection.run()
    var place = [Int32](repeating: 0, count: count * b)
    for i in 0..<count {
      for k in 0..<b { place[i * b + k] = dissection.place[i] * Int32(b) + Int32(k) }
    }
    return place
  }

  /// Nested dissection: a set of vertices that parts the graph in two goes last, and so on within each part.
  private struct Dissection {
    let start: [Int], neighbor: [Int32]
    var place: [Int32]
    /// The part a vertex is in now, and in the last search its distance.
    private var part: [Int32], level: [Int32]
    private var parts: Int32 = 0
    /// Parts still to order, each with the first of its places.
    private var waiting: [(vertices: [Int32], first: Int)] = []
    /// From this size down the vertex of least degree goes first.
    private static let small = 96

    init(start: [Int], neighbor: [Int32]) {
      self.start = start
      self.neighbor = neighbor
      let count = start.count - 1
      place = [Int32](repeating: 0, count: count)
      part = [Int32](repeating: -1, count: count)
      level = part
    }

    mutating func run() {
      waiting = [((0..<Int32(place.count)).map { $0 }, 0)]
      while let next = waiting.popLast() { order(next.vertices, next.first) }
    }

    private mutating func put(_ vertices: [Int32], _ first: Int) {
      for (i, v) in vertices.enumerated() { place[Int(v)] = Int32(first + i) }
    }

    /// The vertices of the current part that are reached from `root`, by distance; their `level` is set.
    private mutating func search(_ root: Int32) -> [Int32] {
      let now = parts
      var found = [root], at = 0
      level[Int(root)] = 0
      part[Int(root)] = -1
      while at < found.count {
        let v = Int(found[at])
        at += 1
        for p in start[v]..<start[v + 1] where part[Int(neighbor[p])] == now {
          let u = Int(neighbor[p])
          part[u] = -1
          level[u] = level[v] + 1
          found.append(neighbor[p])
        }
      }
      for v in found { part[Int(v)] = now }
      return found
    }

    private mutating func order(_ vertices: [Int32], _ first: Int) {
      if vertices.count <= Self.small { return leastDegree(vertices, first) }
      parts += 1
      for v in vertices { part[Int(v)] = parts }
      var found = search(vertices[0])
      if found.count < vertices.count {
        // Pieces that do not touch are ordered one after another.
        var at = first, all = vertices[...]
        while true {
          for v in found { part[Int(v)] = -1 }
          waiting.append((found, at))
          at += found.count
          while let v = all.first, part[Int(v)] != parts { all = all.dropFirst() }
          guard let root = all.first else { return }
          found = search(root)
        }
      }
      // From a vertex far away from the others the levels are narrow.
      for _ in 0..<4 {
        let depth = level[Int(found[found.count - 1])]
        var far = found[found.count - 1]
        for v in found.reversed() {
          if level[Int(v)] != depth { break }
          if start[Int(v) + 1] - start[Int(v)] < start[Int(far) + 1] - start[Int(far)] { far = v }
        }
        found = search(far)
        if level[Int(found[found.count - 1])] <= depth { break }
      }
      let depth = Int(level[Int(found[found.count - 1])])
      guard depth >= 2 else { return put(vertices, first) }
      var width = [Int](repeating: 0, count: depth + 1)
      for v in found { width[Int(level[Int(v)])] += 1 }
      // The level that is narrow for how evenly it parts; the one in the middle when all are lopsided.
      var cut = 0, best = Double.infinity, below = 0, middle = 1
      for l in 0...depth {
        if l > 0 && l < depth {
          if 2 * below < found.count { middle = l }
          let less = min(below, found.count - below - width[l])
          if 5 * less >= found.count && Double(width[l]) / Double(less) < best { (cut, best) = (l, Double(width[l]) / Double(less)) }
        }
        below += width[l]
      }
      if cut == 0 { cut = middle }
      var near: [Int32] = [], far: [Int32] = [], between: [Int32] = []
      for v in found {
        let l = Int(level[Int(v)])
        if l > cut {
          far.append(v)
        } else if l == cut && (start[Int(v)]..<start[Int(v) + 1]).contains(where: { part[Int(neighbor[$0])] == parts && Int(level[Int(neighbor[$0])]) > cut }) {
          between.append(v)
        } else {
          near.append(v)
        }
      }
      put(between, first + near.count + far.count)
      waiting.append((near, first))
      waiting.append((far, first + near.count))
    }

    /// Eliminates the vertex with the fewest neighbours left, which joins them all to one another.
    private mutating func leastDegree(_ vertices: [Int32], _ first: Int) {
      let n = vertices.count
      parts += 1
      for (i, v) in vertices.enumerated() {
        part[Int(v)] = parts
        level[Int(v)] = Int32(i)
      }
      var near = [SIMD2<UInt64>](repeating: .zero, count: n), left = SIMD2<UInt64>()
      func bit(_ i: Int) -> SIMD2<UInt64> { i < 64 ? SIMD2(1 << i, 0) : SIMD2(0, 1 << (i - 64)) }
      for (i, v) in vertices.enumerated() {
        left |= bit(i)
        for p in start[Int(v)]..<start[Int(v) + 1] where part[Int(neighbor[p])] == parts { near[i] |= bit(Int(level[Int(neighbor[p])])) }
      }
      for step in 0..<n {
        var chosen = 0, fewest = Int.max
        for i in 0..<n where (left & bit(i)) != SIMD2<UInt64>.zero {
          let now = near[i] & left
          let degree = now[0].nonzeroBitCount + now[1].nonzeroBitCount
          if degree < fewest { (chosen, fewest) = (i, degree) }
        }
        place[Int(vertices[chosen])] = Int32(first + step)
        left &= ~bit(chosen)
        let joined = near[chosen] & left
        for i in 0..<n where (joined & bit(i)) != SIMD2<UInt64>.zero { near[i] |= joined & ~bit(i) }
      }
    }
  }
}
