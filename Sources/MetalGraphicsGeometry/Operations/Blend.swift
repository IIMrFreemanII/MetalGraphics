import Dispatch
import Foundation
import simd

/// How far a place is from a surface, and what is nearest.
struct Distance {
  private let points: [SIMD3<Double>], triangles: [SIMD3<Int32>], tree: BoxTree
  /// The three corners of each triangle, by their numbers in the mesh.
  let corners: [SIMD3<Int32>]
  private let low: SIMD3<Double>, unit: Double

  init(_ mesh: PolyMesh) {
    let box = mesh.bounds, size = max(Double((box.max - box.min).max()), 1e-20)
    let low = SIMD3<Double>(box.min), unit = Double(1 << 27) / size
    self.low = low
    self.unit = unit
    points = mesh.positions.map { SIMD3<Double>($0) }
    corners = (0..<mesh.faceCount).flatMap { f in mesh.triangles(of: f).map { SIMD3<Int32>(Int32($0.x), Int32($0.y), Int32($0.z)) } }
    triangles = corners.map { [mesh.corners[Int($0.x)], mesh.corners[Int($0.y)], mesh.corners[Int($0.z)]] }
    let whole = points.map { SIMD3<Int32>((($0 - low) * unit).rounded(.toNearestOrEven)) }
    tree = BoxTree(triangles.map { t in
      var box = WholeBox()
      for k in 0..<3 { box.add(whole[Int(t[k])]) }
      return box
    })
  }

  func callAsFunction(_ p: SIMD3<Double>, within most: Double) -> Double {
    let found = tree.nearest((p - low) * unit, within: most * unit) { t in
      let t = triangles[t]
      return Self.squared(p, points[Int(t.x)], points[Int(t.y)], points[Int(t.z)]) * unit * unit
    }
    return found.map { $0.distance.squareRoot() / unit } ?? most
  }

  /// The nearest triangle, how much of each of its corners there is in the nearest place on it, and that place.
  func nearest(_ p: SIMD3<Double>) -> (triangle: Int, share: SIMD3<Double>, place: SIMD3<Double>)? {
    let found = tree.nearest((p - low) * unit, within: 1e100) { t in
      let t = triangles[t]
      return Self.squared(p, points[Int(t.x)], points[Int(t.y)], points[Int(t.z)]) * unit * unit
    }
    guard let found else { return nil }
    let t = triangles[found.item], a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
    /// The nearest of a side: how far along it, and how far away.
    func side(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> (Double, Double) {
      let way = b - a, long = length_squared(way), part = long > 0 ? min(1, max(0, dot(p - a, way) / long)) : 0
      return (part, distance_squared(p, a + way * part))
    }
    let n = cross(b - a, c - a), size = length_squared(n)
    var share = SIMD3<Double>(-1, 0, 0)
    if size > 0 {
      let v = dot(cross(p - a, c - a), n) / size, w = dot(cross(b - a, p - a), n) / size
      share = [1 - v - w, v, w]
    }
    if share.min() < 0 {
      let ab = side(a, b), bc = side(b, c), ca = side(c, a)
      share = ab.1 <= bc.1 && ab.1 <= ca.1 ? [1 - ab.0, ab.0, 0] : bc.1 <= ca.1 ? [0, 1 - bc.0, bc.0] : [ca.0, 0, 1 - ca.0]
    }
    return (found.item, share, a * share.x + b * share.y + c * share.z)
  }

  /// Where the line along x through y and z goes in (1) and out (−1).
  func crossings(_ y: Double, _ z: Double) -> [(Double, Int)] {
    var list = passing(y, z)
    // By rounding it may miss one of them close to a point: then the line right beside it.
    for k in 1..<4 where list.reduce(0, { $0 + $1.1 }) != 0 { list = passing(y + 0.7 * Double(k) / unit, z + Double(k) / unit) }
    return list
  }

  private func passing(_ y: Double, _ z: Double) -> [(Double, Int)] {
    let a = (SIMD3(low.x, y, z) - low) * unit
    guard abs(a.y) < 2e9, abs(a.z) < 2e9 else { return [] }
    var ray = WholeBox(), out = [(Double, Int)]()
    ray.add([-10, Int32(a.y.rounded(.down)) - 1, Int32(a.z.rounded(.down)) - 1])
    ray.add([1 << 27 + 10, Int32(a.y.rounded(.up)) + 1, Int32(a.z.rounded(.up)) + 1])
    tree.each(meeting: ray) { t in
      let t = triangles[t], a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
      func side(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        // The same number for both triangles at an edge, and never 0: what is on it is beside it, by one rule for all.
        let turned = (a.y, a.z) > (b.y, b.z), (p, q) = turned ? (b, a) : (a, b)
        let s = (q.y - p.y) * (z - p.z) - (q.z - p.z) * (y - p.y)
        return (turned ? -1 : 1) * (s == 0 ? 1e-200 : s)
      }
      let u = side(b, c), v = side(c, a), w = side(a, b), sum = u + v + w
      guard (u > 0 && v > 0 && w > 0) || (u < 0 && v < 0 && w < 0) else { return }
      out.append(((u * a.x + v * b.x + w * c.x) / sum, sum > 0 ? -1 : 1))
    }
    return out.sorted { $0.0 < $1.0 }
  }

  private static func squared(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double {
    let ab = b - a, ac = c - a, ap = p - a, d1 = dot(ab, ap), d2 = dot(ac, ap)
    if d1 <= 0, d2 <= 0 { return length_squared(ap) }
    let bp = p - b, d3 = dot(ab, bp), d4 = dot(ac, bp)
    if d3 >= 0, d4 <= d3 { return length_squared(bp) }
    let vc = d1 * d4 - d3 * d2
    if vc <= 0, d1 >= 0, d3 <= 0 { return length_squared(ap - ab * (d1 / max(d1 - d3, 1e-300))) }
    let cp = p - c, d5 = dot(ab, cp), d6 = dot(ac, cp)
    if d6 >= 0, d5 <= d6 { return length_squared(cp) }
    let vb = d5 * d2 - d1 * d6
    if vb <= 0, d2 >= 0, d6 <= 0 { return length_squared(ap - ac * (d2 / max(d2 - d6, 1e-300))) }
    let va = d3 * d6 - d5 * d4
    if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { return length_squared(bp - (c - b) * ((d4 - d3) / max(d4 - d3 + d5 - d6, 1e-300))) }
    let sum = 1 / (va + vb + vc)
    return length_squared(ap - ab * (vb * sum) - ac * (vc * sum))
  }
}

extension PolyMesh {
  static let mostCells = 24_000_000

  /// One skin of even quads around both, that flows from the one to the other.
  func blended(_ x: OperationInput) throws -> PolyMesh {
    guard let other = x.other else { throw GeometryFault("Choose the other object.") }
    try checkClosed(isOther: false)
    try other.checkClosed(isOther: true)
    let radius = x.double("radius"), cell = x.double("cell"), a = bounds, b = other.bounds
    let low = SIMD3<Double>(simd_min(a.min, b.min)) - cell * 2.37 - radius / 4, high = SIMD3<Double>(simd_max(a.max, b.max)) + cell * 2 + radius / 4
    let grid = try CellGrid(from: low, to: high, cell: cell), n = grid.count
    let one = Distance(self), two = Distance(other)
    try x.goOn()

    // How deep each point of the grid is, slice by slice. Only near the skin it matters how much.
    let row = n.x, slice = n.x * n.y, most = radius + cell * 2
    var depth = [Float](repeating: 0, count: slice * n.z)
    depth.withUnsafeMutableBufferPointer { depth in
      nonisolated(unsafe) let depth = depth
      DispatchQueue.concurrentPerform(iterations: n.z) { k in
        let z = low.z + Double(k) * cell
        for j in 0..<n.y {
          let y = low.y + Double(j) * cell
          let first = one.crossings(y, z), second = two.crossings(y, z)
          var next = (0, 0), inside = (0, 0)
          var far = (0.0, 0.0), known = (0.0, 0.0)
          for i in 0..<n.x {
            let p = SIMD3(low.x + Double(i) * cell, y, z)
            // A place can only be so much nearer than the one before.
            far = (far.0 - cell, far.1 - cell)
            if far.0 < most { known.0 = one(p, within: most * 4); far.0 = known.0 } else { known.0 = far.0 }
            if far.1 < most { known.1 = two(p, within: most * 4); far.1 = known.1 } else { known.1 = far.1 }
            while next.0 < first.count, first[next.0].0 < p.x { inside.0 += first[next.0].1; next.0 += 1 }
            while next.1 < second.count, second[next.1].0 < p.x { inside.1 += second[next.1].1; next.1 += 1 }
            let d = inside.0 > 0 ? -known.0 : known.0, e = inside.1 > 0 ? -known.1 : known.1
            let h = radius > 0 ? max(radius - abs(d - e), 0) / radius : 0
            depth[k * slice + j * row + i] = Float(min(d, e) - h * h * radius / 4)
          }
        }
      }
    }
    try x.goOn()
    var out = try grid.skin(depth, x).mesh
    out.sharpAngle = 180
    return out
  }
}

/// Cells of one size side by side, with a depth at each of their corners: below 0 is inside.
struct CellGrid {
  let low: SIMD3<Double>, cell: Double
  /// Corners along each axis.
  let count: SIMD3<Int>
  var row: Int { count.x }
  var slice: Int { count.x * count.y }

  init(from low: SIMD3<Double>, to high: SIMD3<Double>, cell: Double) throws {
    let wanted = ((high - low) / cell).rounded(.up) + 1
    guard wanted.x * wanted.y * wanted.z <= Double(PolyMesh.mostCells) else { throw GeometryFault("The cells are too small for a shape of this size. Make them larger.") }
    (self.low, self.cell) = (low, cell)
    count = SIMD3<Int>(Int(wanted.x), Int(wanted.y), Int(wanted.z))
  }

  func place(_ i: Int, _ j: Int, _ k: Int) -> SIMD3<Double> { low + SIMD3(Double(i), Double(j), Double(k)) * cell }

  /// Where the skin cuts the sides of a cell.
  func cuts(_ depth: [Float], _ at: Int) -> [SIMD3<Double>] {
    let i = at % row, j = at % slice / row, k = at / slice
    var out = [SIMD3<Double>]()
    func side(_ from: SIMD3<Int>, _ axis: Int) {
      var to = from
      to[axis] += 1
      let p = depth[(k + from.z) * slice + (j + from.y) * row + i + from.x], q = depth[(k + to.z) * slice + (j + to.y) * row + i + to.x]
      guard (p < 0) != (q < 0) else { return }
      var place = SIMD3<Double>(from)
      place[axis] += Double(p / (p - q))
      out.append(place)
    }
    for u in 0...1 { for v in 0...1 { side([0, u, v], 0); side([u, 0, v], 1); side([u, v, 0], 2) } }
    return out
  }

  /// A point in every cell that the skin goes through, in the middle of where it cuts the cell's sides; a face across every side cut.
  /// `cells` has the cell of each point. A point where two skins touch is there twice, and only then more often than `cells` says.
  func skin(_ depth: [Float], _ x: OperationInput) throws -> (mesh: PolyMesh, cells: [Int]) {
    let n = count, slice = slice, row = row
    var number = [Int: Int32](), positions = [SIMD3<Float>](), ids = [UInt64](), cells = [Int](), corners = [Int32](), starts: [Int32] = [0]
    func point(_ i: Int, _ j: Int, _ k: Int) -> Int32 {
      let at = k * slice + j * row + i
      if let old = number[at] { return old }
      var sum = SIMD3<Double>.zero, many = 0.0
      for place in cuts(depth, at) { sum += place; many += 1 }
      let new = Int32(positions.count)
      number[at] = new
      positions.append(SIMD3<Float>(low + (SIMD3(Double(i), Double(j), Double(k)) + sum / many) * cell))
      ids.append(PolyID.made(by: x.operation, from: PolyID.number(at)))
      cells.append(at)
      return new
    }
    for k in 1..<n.z - 1 {
      if k % 16 == 0 { try x.goOn() }
      for j in 1..<n.y - 1 {
        for i in 1..<n.x - 1 {
          let at = k * slice + j * row + i, isIn = depth[at] < 0
          func face(_ next: Int, _ ring: [SIMD3<Int>]) {
            guard (depth[next] < 0) != isIn else { return }
            for c in isIn ? ring : ring.reversed() { corners.append(point(c.x, c.y, c.z)) }
            starts.append(Int32(corners.count))
          }
          face(at + 1, [[i, j - 1, k - 1], [i, j, k - 1], [i, j, k], [i, j - 1, k]])
          face(at + row, [[i - 1, j, k - 1], [i - 1, j, k], [i, j, k], [i, j, k - 1]])
          face(at + slice, [[i - 1, j - 1, k], [i, j - 1, k], [i, j, k], [i - 1, j, k]])
        }
      }
    }
    try PolyMesh.checkSize(positions.count)
    guard starts.count > 1 else { throw GeometryFault("The cells are larger than the shape. Make them smaller.") }
    var out = PolyMesh(positions: positions, corners: corners, starts: starts, pointIDs: ids)
    out.faceIDs = (0..<out.faceCount).map { PolyID.made(by: x.operation, from: ids[Int(corners[4 * $0])], $0) }
    let topology = PolyTopology(out)
    return (topology.isClosed ? out : out.parted(topology, by: x.operation), cells)
  }
}
