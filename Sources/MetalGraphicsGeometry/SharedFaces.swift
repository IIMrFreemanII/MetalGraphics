import Dispatch
import simd

/// Where solid things lie against each other, and how large that is.
public enum SharedFaces {
  /// A solid thing: closed triangles, against the clock seen from outside.
  public struct Thing: Sendable {
    public var positions: [SIMD3<Float>]
    public var indices: [UInt32]
    /// From its own space to the one that all are in. It may stretch and mirror.
    public var place: simd_float4x4
    /// How far off something may be, in metres, that still counts as lying against it. Of two things the smaller of both counts. What has no finite one shares nothing.
    public var gap: Float
    public init(positions: [SIMD3<Float>], indices: [UInt32], place: simd_float4x4 = matrix_identity_float4x4, gap: Float = 0.001) {
      self.positions = positions
      self.indices = indices
      self.place = place
      self.gap = gap
    }
  }

  /// What two things share.
  public struct Face: Equatable, Sendable {
    /// Their numbers, the lower one first.
    public var one, two: Int
    /// In square metres.
    public var area: Float
    /// Its middle by area, half way between both things.
    public var middle: SIMD3<Float>
    /// The mean of its normals by area, out of the first toward the second: 1 long where it is flat, shorter where it winds around something.
    public var normal: SIMD3<Float>
    /// How it spreads about its middle: the integrals of x², y², z² and of xy, yz, zx over it, in m⁴.
    public var spread, skew: SIMD3<Float>
  }

  /// All pairs that share a face, by the number of the first and then of the second.
  public static func between(_ things: [Thing]) -> [Face] {
    guard things.count > 1 else { return [] }
    let bodies: [Body] = sideBySide(things.count, by: 16) { range, out in for i in range { out.append(Body(things[i])) } }
    let solid = bodies.indices.filter { !bodies[$0].normals.isEmpty }
    guard solid.count > 1 else { return [] }

    let grid = Grid(solid.map { bodies[$0] })
    let boxes = solid.map { grid.box(bodies[$0].low - bodies[$0].gap, bodies[$0].high + bodies[$0].gap) }
    let tree = BoxTree(boxes)
    let pairs: [(Int, Int)] = sideBySide(solid.count, by: 64) { range, out in
      var others = [Int]()
      for a in range {
        others.removeAll(keepingCapacity: true)
        tree.each(meeting: boxes[a]) { b in if b > a { others.append(b) } }
        // The tree gives them in the order of where they lie.
        others.sort()
        for b in others { out.append((solid[a], solid[b])) }
      }
    }

    // Only of things with many triangles and something near them is it worth to sort the triangles.
    var wanted = [Bool](repeating: false, count: things.count)
    for (i, j) in pairs {
      wanted[i] = true
      wanted[j] = true
    }
    let large = solid.filter { wanted[$0] && bodies[$0].normals.count > few }
    let built: [BoxTree] = sideBySide(large.count, by: 1) { range, out in
      for k in range {
        let body = bodies[large[k]]
        out.append(BoxTree(body.normals.indices.map { grid.box(body.low($0), body.high($0)) }))
      }
    }
    var trees = [BoxTree?](repeating: nil, count: things.count)
    for (k, i) in large.enumerated() { trees[i] = built[k] }

    let sorted = trees
    return sideBySide(pairs.count, by: 16) { range, out in
      var first = [Int](), second = [Int]()
      for (i, j) in pairs[range] {
        let one = bodies[i], two = bodies[j], gap = min(one.gap, two.gap)
        let low = simd_max(one.low, two.low) - gap, high = simd_min(one.high, two.high) + gap
        guard all(low .<= high) else { continue }
        // Triangles that come within the gap of what both boxes have in common.
        near(one, sorted[i], grid, low - gap, high + gap, &first)
        near(two, sorted[j], grid, low - gap, high + gap, &second)
        guard !first.isEmpty, !second.isEmpty else { continue }

        var sum = Sum(middle: (low + high) / 2, gap: gap)
        if first.count * second.count <= manyPartners {
          for t in first { for s in second { sum.add(one, t, two, s) } }
        } else if first.count <= second.count {
          // The longer list has more than `few` triangles, so its thing has a tree.
          let tree = sorted[j]!
          for t in first { tree.each(meeting: grid.box(one.low(t) - gap, one.high(t) + gap)) { s in sum.add(one, t, two, s) } }
        } else {
          let tree = sorted[i]!
          for s in second { tree.each(meeting: grid.box(two.low(s) - gap, two.high(s) + gap)) { t in sum.add(one, t, two, s) } }
        }
        // What only touches along an edge or at a corner comes out as next to nothing.
        if sum.area > 0, sum.area >= 1e-4 * min(one.surface, two.surface) { out.append(sum.face(i, j)) }
      }
    }
  }

  /// Up to so many triangles they are looked at one by one.
  private static let few = 64
  /// Up to so many pairs of triangles each is tried against each.
  private static let manyPartners = 4096

  /// Runs of `size` on all processors, joined in their order: the same result with any number of them.
  private static func sideBySide<T>(_ count: Int, by size: Int, _ work: @Sendable (Range<Int>, inout [T]) -> Void) -> [T] {
    var parts = [[T]](repeating: [], count: (count + size - 1) / size)
    parts.withUnsafeMutableBufferPointer { parts in
      nonisolated(unsafe) let parts = parts
      DispatchQueue.concurrentPerform(iterations: parts.count) { k in
        var out = [T]()
        work(k * size..<min(count, (k + 1) * size), &out)
        parts[k] = out
      }
    }
    return Array(parts.joined())
  }

  /// The triangles of a body whose boxes meet the box from `low` to `high`.
  private static func near(_ body: Body, _ tree: BoxTree?, _ grid: Grid, _ low: SIMD3<Double>, _ high: SIMD3<Double>, _ out: inout [Int]) {
    out.removeAll(keepingCapacity: true)
    if let tree {
      tree.each(meeting: grid.box(low, high)) { out.append($0) }
    } else {
      for t in body.normals.indices where all(body.low(t) .<= high) && all(low .<= body.high(t)) { out.append(t) }
    }
  }

  /// A thing in the space that all are in, in doubles.
  private struct Body: Sendable {
    /// Three for each triangle.
    var corners = [SIMD3<Double>]()
    /// One for each triangle, out of the thing, 1 long.
    var normals = [SIMD3<Double>]()
    var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
    var surface = 0.0
    var gap = 0.0

    init(_ thing: Thing) {
      let place = thing.place
      let x = SIMD4<Double>(place.columns.0), y = SIMD4<Double>(place.columns.1), z = SIMD4<Double>(place.columns.2), w = SIMD4<Double>(place.columns.3)
      func xyz(_ v: SIMD4<Double>) -> SIMD3<Double> { [v.x, v.y, v.z] }
      // A mirrored thing has its triangles turned inside out.
      let mirrored = dot(xyz(x), cross(xyz(y), xyz(z))) < 0
      guard thing.gap.isFinite else { return }
      gap = max(0, Double(thing.gap))
      let points = thing.positions.map { p in xyz(x * Double(p.x) + y * Double(p.y) + z * Double(p.z) + w) }
      corners.reserveCapacity(thing.indices.count)
      normals.reserveCapacity(thing.indices.count / 3)
      for t in 0..<thing.indices.count / 3 {
        let i = Int(thing.indices[3 * t]), j = Int(thing.indices[3 * t + 1]), k = Int(thing.indices[3 * t + 2])
        guard i < points.count, j < points.count, k < points.count else { continue }
        let a = points[i], b = points[mirrored ? k : j], c = points[mirrored ? j : k]
        // With a corner nowhere it is no solid: it shares nothing.
        guard (a + b + c).isFinite else {
          corners = []
          normals = []
          return
        }
        let across = cross(b - a, c - a), length = simd_length(across)
        guard length >= 1e-18 else { continue }
        corners.append(a)
        corners.append(b)
        corners.append(c)
        normals.append(across / length)
        surface += length / 2
        low = simd_min(low, simd_min(a, simd_min(b, c)))
        high = simd_max(high, simd_max(a, simd_max(b, c)))
      }
    }

    func low(_ t: Int) -> SIMD3<Double> { simd_min(corners[3 * t], simd_min(corners[3 * t + 1], corners[3 * t + 2])) }
    func high(_ t: Int) -> SIMD3<Double> { simd_max(corners[3 * t], simd_max(corners[3 * t + 1], corners[3 * t + 2])) }
  }

  /// The whole numbers that the trees of boxes work with, over all things at once.
  private struct Grid: Sendable {
    let origin: SIMD3<Double>, scale: Double

    init(_ bodies: [Body]) {
      var low = SIMD3<Double>(repeating: .infinity), high = -low
      for body in bodies {
        low = simd_min(low, body.low - body.gap)
        high = simd_max(high, body.high + body.gap)
      }
      origin = low
      let longest = (high - low).max()
      scale = longest > 0 ? Double(1 << 28) / longest : 1
    }

    /// Rounded outward, so that nothing is missed.
    func box(_ low: SIMD3<Double>, _ high: SIMD3<Double>) -> WholeBox {
      let most = SIMD3(repeating: Double(1 << 30))
      let a = simd_clamp(((low - origin) * scale).rounded(.down), -most, most), b = simd_clamp(((high - origin) * scale).rounded(.up), -most, most)
      return WholeBox(low: SIMD3<Int32>(a), high: SIMD3<Int32>(b))
    }
  }

  /// A polygon in a plane, without memory of its own to ask for. Cutting a triangle five times leaves at most 8 corners.
  private struct Polygon {
    var x = SIMD16<Double>(), y = SIMD16<Double>()
    var count = 0

    mutating func add(_ p: SIMD2<Double>) {
      // Rounding may make more crossings than there are in truth; they would add nothing.
      guard count < 16 else { return }
      x[count] = p.x
      y[count] = p.y
      count += 1
    }
    subscript(_ i: Int) -> SIMD2<Double> { [x[i], y[i]] }

    /// Keeps what has dot(way, p) + from >= 0 (Sutherland–Hodgman).
    mutating func cut(_ way: SIMD2<Double>, _ from: Double) {
      var out = Polygon()
      var last = count - 1
      for i in 0..<count {
        let p = self[last], q = self[i]
        let a = dot(way, p) + from, b = dot(way, q) + from
        if (a >= 0) != (b >= 0) { out.add(p + (q - p) * (a / (a - b))) }
        if b >= 0 { out.add(q) }
        last = i
      }
      self = out
    }
  }

  /// What two things share, added up triangle by triangle, about a place near it so that nothing is lost far from the origin.
  private struct Sum {
    let middle: SIMD3<Double>, gap: Double
    var area = 0.0
    /// The integrals of x, of x², y², z² and of xy, yz, zx, and of the normals.
    var first = SIMD3<Double>.zero, squares = SIMD3<Double>.zero, mixed = SIMD3<Double>.zero, normal = SIMD3<Double>.zero

    init(middle: SIMD3<Double>, gap: Double) {
      self.middle = middle
      self.gap = gap
    }

    /// The part of triangle `s` of the second that lies against triangle `t` of the first: in the plane of t, seen along its normal.
    mutating func add(_ one: Body, _ t: Int, _ two: Body, _ s: Int) {
      let n = one.normals[t], m = two.normals[s], facing = dot(n, m)
      guard facing < -0.95 else { return }
      let a = one.corners[3 * t], b = two.corners[3 * s], b1 = two.corners[3 * s + 1], b2 = two.corners[3 * s + 2]
      // No part of s is farther from the plane, or nearer, than its corners are.
      let height = SIMD3(dot(n, b - a), dot(n, b1 - a), dot(n, b2 - a))
      guard height.max() >= -gap, height.min() <= gap else { return }

      let u = normalize(one.corners[3 * t + 1] - a), v = cross(n, u)
      let origin = middle - n * dot(middle - a, n)
      func flat(_ p: SIMD3<Double>) -> SIMD2<Double> { [dot(p - origin, u), dot(p - origin, v)] }
      var polygon = Polygon()
      polygon.add(flat(b))
      polygon.add(flat(b1))
      polygon.add(flat(b2))
      var from = flat(a)
      for k in 1...3 {
        let to = flat(one.corners[3 * t + k % 3]), along = to - from, inward = SIMD2(-along.y, along.x)
        polygon.cut(inward, -dot(inward, from))
        guard polygon.count >= 3 else { return }
        from = to
      }
      // How far s's plane is above a place of t's plane, along n: linear, so the gap is two more straight cuts.
      let over = dot(m, b - origin) / facing, slope = SIMD2(-dot(m, u), -dot(m, v)) / facing
      polygon.cut(slope, over + gap)
      polygon.cut(-slope, gap - over)
      guard polygon.count >= 3 else { return }

      // Half way between both, from the middle.
      let base = origin - middle
      func lifted(_ p: SIMD2<Double>) -> SIMD3<Double> {
        let along = u * p.x, sideways = v * p.y, up = n * ((over + dot(slope, p)) / 2)
        return base + along + sideways + up
      }
      func turned(_ p: SIMD3<Double>) -> SIMD3<Double> { [p.y, p.z, p.x] }
      let start = polygon[0], c0 = lifted(start)
      var here = 0.0
      for k in 1..<polygon.count - 1 {
        let p = polygon[k], q = polygon[k + 1], e = p - start, f = q - start
        // s goes the other way round, seen from t.
        let size = (e.y * f.x - e.x * f.y) / 2
        let c1 = lifted(p), c2 = lifted(q), total = c0 + c1 + c2
        here += size
        first += total * (size / 3)
        let square = c0 * c0 + c1 * c1 + c2 * c2 + total * total
        squares += square * (size / 12)
        var cross = c0 * turned(c0) + c1 * turned(c1)
        cross += c2 * turned(c2) + total * turned(total)
        mixed += cross * (size / 12)
      }
      area += here
      normal += n * here
    }

    func face(_ one: Int, _ two: Int) -> Face {
      let m = first / area
      let spread = squares - area * m * m
      let skew = mixed - area * m * SIMD3(m.y, m.z, m.x)
      return Face(one: one, two: two, area: Float(area), middle: SIMD3<Float>(middle + m), normal: SIMD3<Float>(normal / area),
                  spread: SIMD3<Float>(spread), skew: SIMD3<Float>(skew))
    }
  }
}

private extension SIMD3<Double> {
  var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}
