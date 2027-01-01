import Dispatch
import simd

/// A closed surface filled with boxes that lie in a lattice, for something that is soft all through: jelly, foam, rubber. What moves it moves the corners of the boxes, the nodes, and the points of a
/// surface go along with those of their box (`ties`, `joints`). Parts of the surface that pass through one place of the lattice without touching get boxes of their own there, which do not know of each
/// other. So that this is told, and how much of each box is filled, every box is looked at as 4 × 4 × 4 small ones: the bits of a `UInt64`, bit x + 4·(y + 4·z).
public struct SoftFilling: Sendable {
  /// Why a surface cannot be filled: there is nothing inside of it, or it would take so many boxes.
  public enum Fault: Error, Equatable { case empty, tooMany(Int) }
  /// How large a box is along each axis. All are alike.
  public let size: SIMD3<Float>
  /// The corners of the boxes, each there once, in the space of the surface.
  public private(set) var nodes: [SIMD3<Float>]
  /// The numbers of the corners of each box: the one at place k is at the upper end along x when bit 0 of k is set, along y by bit 1, along z by bit 2.
  public private(set) var cells: [SIMD8<UInt32>]
  /// How much of each box is filled: 1 is all of it.
  public private(set) var fill: [Float]
  /// How large all that is filled is.
  public private(set) var volume: Float
  /// The share of the lines laid through it that do not leave it as often as they enter it: 0 for a closed surface.
  public private(set) var open: Float
  /// As many places as the lattice may have.
  public static let most = 4 << 20

  /// Where the lattice begins and how long it is, and how many boxes it has along each axis.
  private let low: SIMD3<Float>, extent: SIMD3<Double>, counts: SIMD3<Int>
  /// For each place of the lattice, x fastest, where its boxes begin, and for each box the small ones that are its own.
  private let first: [Int32], parts: [UInt64]
  /// The boxes of each node, and how much each of them counts among these.
  private let starts: [Int32], around: [Int32], weights: [Float]

  public init(_ points: [SIMD3<Float>], _ triangles: [SIMD3<UInt32>], cell: Float) throws(Fault) {
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for t in triangles {
      for k in 0..<3 {
        let p = points[Int(t[k])]
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw .empty }
        low = simd_min(low, p)
        high = simd_max(high, p)
      }
    }
    let extent = SIMD3<Double>(high) - SIMD3<Double>(low)
    for a in 0..<3 { guard extent[a] > 0, extent[a].isFinite else { throw .empty } }
    var wanted = SIMD3<Double>.one
    for a in 0..<3 { wanted[a] = max(1, (extent[a] / Double(cell)).rounded()) }
    let many = wanted.x * wanted.y * wanted.z
    guard many <= Double(Self.most) else { throw .tooMany(many < 9e18 ? Int(many) : .max) }
    let counts = SIMD3(Int(wanted.x), Int(wanted.y), Int(wanted.z))
    (self.low, self.extent, self.counts, size) = (low, extent, counts, SIMD3<Float>(extent / wanted))

    // From here on in small boxes: their sides are 1 and their borders at whole numbers.
    let places = Self.lattice(points, low, extent, counts)
    var triangles = triangles, signed = Self.signedVolume(places, triangles)
    if signed < 0 {
      triangles = triangles.map { SIMD3($0.x, $0.z, $0.y) }
      signed = -signed
    }
    let through = Self.lines(places, triangles, counts)
    open = through.open
    var there = through.inside
    guard there.contains(where: { $0 != 0 }) else { throw .empty }
    Self.lay(places, triangles, counts, &there)

    // A box for each part of what is there at a place of the lattice.
    var first = [Int32](), parts = [UInt64](), fill = [Float]()
    first.reserveCapacity(there.count + 1)
    first.append(0)
    for (b, mask) in there.enumerated() {
      var rest = mask
      while rest != 0 {
        var part = rest & (~rest &+ 1), last: UInt64 = 0
        while part != last {
          last = part
          part = Self.grown(Self.grown(Self.grown(part, 0), 1), 2) & mask
        }
        parts.append(part)
        fill.append(Float(max((part & through.inside[b]).nonzeroBitCount, 1)) / 64)
        rest &= ~part
      }
      first.append(Int32(parts.count))
    }
    (self.first, self.parts) = (first, parts)

    let (cells, nodes) = Self.corners(first, parts, counts, low, high, size)
    (self.cells, self.nodes) = (cells, nodes)

    let box = extent.x / wanted.x * (extent.y / wanted.y) * (extent.z / wanted.z)
    let filled = fill.reduce(0.0) { $0 + Double($1) } * box
    let whole = !through.isLayered && through.open == 0 ? signed / 64 * box : filled
    if abs(whole / filled - 1) > 1e-5 {
      let by = Float(whole / filled)
      for i in fill.indices { fill[i] *= by }
    }
    self.fill = fill
    volume = Float(whole)

    var starts = [Int32](repeating: 0, count: nodes.count + 1)
    for corners in cells { for k in 0..<8 { starts[Int(corners[k]) + 1] += 1 } }
    for i in 0..<nodes.count { starts[i + 1] += starts[i] }
    var around = [Int32](repeating: 0, count: 8 * cells.count), next = starts, sums = [Float](repeating: 0, count: nodes.count)
    for (c, corners) in cells.enumerated() {
      for k in 0..<8 {
        let i = Int(corners[k])
        around[Int(next[i])] = Int32(c)
        next[i] += 1
        sums[i] += fill[c]
      }
    }
    var weights = [Float](repeating: 0, count: around.count)
    for i in 0..<nodes.count { for k in Int(starts[i])..<Int(starts[i + 1]) { weights[k] = fill[Int(around[k])] / sums[i] } }
    (self.starts, self.around, self.weights) = (starts, around, weights)
  }

  private static func lattice(_ points: [SIMD3<Float>], _ low: SIMD3<Float>, _ extent: SIMD3<Double>, _ counts: SIMD3<Int>) -> [SIMD3<Double>] {
    // Divided first, so that the far end comes to lie exactly on its border.
    let from = SIMD3<Double>(low), across = SIMD3(Double(4 * counts.x), Double(4 * counts.y), Double(4 * counts.z))
    return points.map { (SIMD3<Double>($0) - from) / extent * across }
  }

  private static func signedVolume(_ x: [SIMD3<Double>], _ triangles: [SIMD3<UInt32>]) -> Double {
    triangles.reduce(0.0) { $0 + dot(x[Int($1.x)], cross(x[Int($1.y)], x[Int($1.z)])) } / 6
  }

  /// Which middles of small boxes the surface winds around, told by lines through them along each of the three axes; the share of those lines that are not closed; and whether some middle is wound around
  /// otherwise than not at all or once, so that the volume of the triangles is not that of what they hold.
  private static func lines(_ x: [SIMD3<Double>], _ triangles: [SIMD3<UInt32>], _ counts: SIMD3<Int>) -> (inside: [UInt64], open: Float, isLayered: Bool) {
    let boxes = counts.x * counts.y * counts.z, small = SIMD3(4 * counts.x, 4 * counts.y, 4 * counts.z)
    var says = [[UInt64]](repeating: [UInt64](repeating: 0, count: boxes), count: 3), unbalanced = says
    var hit = 0, open = 0, isLayered = false
    for d in 0..<3 {
      let u = (d + 1) % 3, v = (d + 2) % 3, wide = small[u]
      // The crossings of each column, as a chain: the first middle above each, and +1 where the line enters.
      var head = [Int32](repeating: -1, count: wide * small[v]), crossings = [(next: Int32, k: Int32, by: Int32)]()
      for t in triangles {
        let ids = (Int(t.x), Int(t.y), Int(t.z)), a = x[ids.0], b = x[ids.1], c = x[ids.2]
        let area = (b[u] - a[u]) * (c[v] - a[v]) - (b[v] - a[v]) * (c[u] - a[u])
        guard area != 0 else { continue }
        let left = max(0, (min(a[u], b[u], c[u]) - 0.5).rounded(.up)), right = min(Double(wide - 1), (max(a[u], b[u], c[u]) - 0.5).rounded(.down))
        let near = max(0, (min(a[v], b[v], c[v]) - 0.5).rounded(.up)), far = min(Double(small[v] - 1), (max(a[v], b[v], c[v]) - 0.5).rounded(.down))
        guard left <= right, near <= far else { continue }
        for j in Int(near)...Int(far) {
          for i in Int(left)...Int(right) {
            let p = SIMD2(Double(i) + 0.5, Double(j) + 0.5)
            /// Twice the area between a side and the column, and on which side of it that is. Always worked out from the end with the lower number, so that both triangles of a side get the very
            /// same; a column right on it is taken to be a hair farther along u, and a far smaller one along v.
            func side(_ from: Int, _ to: Int) -> (by: Double, sign: Int) {
              let turned = from > to, one = x[turned ? to : from], two = x[turned ? from : to], du = two[u] - one[u], dv = two[v] - one[v]
              let by = du * (p.y - one[v]) - dv * (p.x - one[u])
              let sign = by > 0 ? 1 : by < 0 ? -1 : dv < 0 ? 1 : dv > 0 ? -1 : du > 0 ? 1 : du < 0 ? -1 : 0
              return turned ? (-by, -sign) : (by, sign)
            }
            let ab = side(ids.0, ids.1)
            guard ab.sign != 0 else { continue }
            let bc = side(ids.1, ids.2)
            guard bc.sign == ab.sign else { continue }
            let ca = side(ids.2, ids.0)
            guard ca.sign == ab.sign else { continue }
            let sum = ab.by + bc.by + ca.by
            let height = sum != 0 ? (bc.by * a[d] + ca.by * b[d] + ab.by * c[d]) / sum : a[d]
            let k = min(Double(small[d]), max(0, (height - 0.5).rounded(.up))), column = i + wide * j
            crossings.append((head[column], Int32(k), ab.sign < 0 ? 1 : -1))
            head[column] = Int32(crossings.count - 1)
          }
        }
      }
      var mine = [(k: Int, by: Int)]()
      for column in head.indices where head[column] >= 0 {
        hit += 1
        mine.removeAll(keepingCapacity: true)
        var e = Int(head[column]), end = 0
        while e >= 0 {
          mine.append((Int(crossings[e].k), Int(crossings[e].by)))
          end += Int(crossings[e].by)
          e = Int(crossings[e].next)
        }
        var at = SIMD3<Int>.zero
        at[u] = column % wide
        at[v] = column / wide
        func mark(_ from: Int, _ to: Int, _ masks: inout [UInt64]) {
          for k in from..<to {
            at[d] = k
            masks[(at.x >> 2) + counts.x * ((at.y >> 2) + counts.y * (at.z >> 2))] |= 1 << ((at.x & 3) + 4 * (at.y & 3) + 16 * (at.z & 3))
          }
        }
        if end != 0 {
          open += 1
          mark(0, small[d], &unbalanced[d])
          continue
        }
        mine.sort { $0.k < $1.k }
        var winding = 0
        for (n, crossing) in mine.enumerated() {
          winding += crossing.by
          let next = n + 1 < mine.count ? mine[n + 1].k : small[d]
          guard next > crossing.k, winding != 0 else { continue }
          if winding != 1 { isLayered = true }
          if winding > 0 { mark(crossing.k, next, &says[d]) }
        }
      }
    }
    // More of the lines that are closed say inside than say otherwise: two or three say so, or the only closed one does.
    let inside = (0..<boxes).map { b -> UInt64 in
      let (i, j, k) = (says[0][b], says[1][b], says[2][b]), (l, m, n) = (unbalanced[0][b], unbalanced[1][b], unbalanced[2][b])
      return i & j | j & k | k & i | (i | j | k) & (l & m | m & n | n & l)
    }
    return (inside, hit > 0 ? Float(open) / Float(hit) : 0, isLayered)
  }

  /// Adds the small boxes that the triangles pass through, so that thin parts hold together. A triangle is taken a little inwards, and the boxes a little smaller: one that lies at a border between them
  /// takes only those within.
  private static func lay(_ x: [SIMD3<Double>], _ triangles: [SIMD3<UInt32>], _ counts: SIMD3<Int>, _ there: inout [UInt64]) {
    // The ways along which a triangle and a box may be apart, besides the axes, and between which numbers along each the middle of a box that it overlaps lies.
    var ways = [SIMD3<Double>](repeating: .zero, count: 10), from = [Double](repeating: 0, count: 10), to = from
    for t in triangles {
      var a = x[Int(t.x)], b = x[Int(t.y)], c = x[Int(t.z)]
      let up = cross(b - a, c - a), size = length(up)
      guard size > 0 else { continue }
      let shift = up * (0.005 / size)
      a -= shift
      b -= shift
      c -= shift
      let least = simd_min(simd_min(a, b), c), most = simd_max(simd_max(a, b), c)
      var start = SIMD3<Int>.zero, end = start, isOut = false
      for k in 0..<3 {
        let l = max(0, (least[k] - 0.999).rounded(.up)), h = min(Double(4 * counts[k] - 1), (most[k] - 0.001).rounded(.down))
        if l <= h { (start[k], end[k]) = (Int(l), Int(h)) } else { isOut = true }
      }
      if isOut { continue }
      ways[0] = up
      var n = 1
      for edge in [b - a, c - b, a - c] {
        ways[n] = [0, -edge.z, edge.y]
        ways[n + 1] = [edge.z, 0, -edge.x]
        ways[n + 2] = [-edge.y, edge.x, 0]
        n += 3
      }
      for n in 0..<10 {
        let way = ways[n], p = SIMD3(dot(way, a), dot(way, b), dot(way, c)), reach = 0.499 * (abs(way.x) + abs(way.y) + abs(way.z))
        (from[n], to[n]) = (p.min() - reach, p.max() + reach)
      }
      for k in start.z...end.z {
        for j in start.y...end.y {
          for i in start.x...end.x {
            let box = (i >> 2) + counts.x * ((j >> 2) + counts.y * (k >> 2)), bit: UInt64 = 1 << ((i & 3) + 4 * (j & 3) + 16 * (k & 3))
            if there[box] & bit != 0 { continue }
            let middle = SIMD3(Double(i), Double(j), Double(k)) + 0.5
            var n = 0
            while n < 10 {
              let at = dot(ways[n], middle)
              if at < from[n] || at > to[n] { break }
              n += 1
            }
            if n == 10 { there[box] |= bit }
          }
        }
      }
    }
  }

  /// These small boxes and those beside them along one axis, within their box.
  private static func grown(_ mask: UInt64, _ axis: Int) -> UInt64 {
    switch axis {
    case 0: mask | (mask & ~0x8888_8888_8888_8888) << 1 | (mask & ~0x1111_1111_1111_1111) >> 1
    case 1: mask | (mask & ~0xF000_F000_F000_F000) << 4 | (mask & ~0x000F_000F_000F_000F) >> 4
    default: mask | mask << 16 | mask >> 16
    }
  }

  /// The corners of all boxes, shared by two where their small ones lie across a face from each other, or beside that by one.
  private static func corners(_ first: [Int32], _ parts: [UInt64], _ counts: SIMD3<Int>, _ low: SIMD3<Float>, _ high: SIMD3<Float>,
                              _ size: SIMD3<Float>) -> (cells: [SIMD8<UInt32>], nodes: [SIMD3<Float>]) {
    var up = (0..<Int32(8 * parts.count)).map { $0 }
    func root(_ i: Int) -> Int {
      var i = i
      while Int(up[i]) != i {
        up[i] = up[Int(up[i])]
        i = Int(up[i])
      }
      return i
    }
    let stride = [1, counts.x, counts.x * counts.y], lowest: [UInt64] = [0x1111_1111_1111_1111, 0x000F_000F_000F_000F, 0xFFFF]
    var box = 0
    for z in 0..<counts.z {
      for y in 0..<counts.y {
        for x in 0..<counts.x {
          let at = SIMD3(x, y, z)
          for d in 0..<3 where at[d] + 1 < counts[d] {
            let other = box + stride[d]
            for a in Int(first[box])..<Int(first[box + 1]) {
              // Its far layer, laid where the near one of the next is, and spread along the face.
              let face = grown(grown((parts[a] >> (3 << (2 * d))) & lowest[d], (d + 1) % 3), (d + 2) % 3) & lowest[d]
              for b in Int(first[other])..<Int(first[other + 1]) where face & parts[b] != 0 {
                for k in 0..<8 where k & (1 << d) != 0 {
                  let one = root(8 * a + k), two = root(8 * b + (k ^ (1 << d)))
                  if one != two { up[max(one, two)] = Int32(min(one, two)) }
                }
              }
            }
          }
          box += 1
        }
      }
    }
    var cells = [SIMD8<UInt32>](repeating: .zero, count: parts.count), nodes = [SIMD3<Float>]()
    var number = [Int32](repeating: -1, count: 8 * parts.count)
    box = 0
    for z in 0..<counts.z {
      for y in 0..<counts.y {
        for x in 0..<counts.x {
          for c in Int(first[box])..<Int(first[box + 1]) {
            for k in 0..<8 {
              let i = root(8 * c + k)
              if number[i] < 0 {
                number[i] = Int32(nodes.count)
                let at = SIMD3(x + (k & 1), y + (k >> 1 & 1), z + (k >> 2))
                var place = low + size * SIMD3<Float>(Float(at.x), Float(at.y), Float(at.z))
                for a in 0..<3 where at[a] == counts[a] { place[a] = high[a] }
                nodes.append(place)
              }
              cells[c][k] = UInt32(number[i])
            }
          }
          box += 1
        }
      }
    }
    return (cells, nodes)
  }

  /// For each point of a surface the four nodes that it goes with, and how much with each: corners of the box that it belongs to, the one whose small boxes are where the point is, just inwards of it.
  /// The shares are never negative and make 1, and by them the nodes as they were made give the place of the point. Each box is cut into six tetrahedra around its diagonal for that, so that
  /// neighbours fit together.
  public func ties(_ points: [SIMD3<Float>], _ triangles: [SIMD3<UInt32>]) -> (joints: [SIMD4<UInt32>], shares: [SIMD4<Float>]) {
    let places = Self.lattice(points, low, extent, counts), small = SIMD3(4 * counts.x, 4 * counts.y, 4 * counts.z)
    var ways = [SIMD3<Double>](repeating: .zero, count: points.count)
    for t in triangles {
      let a = places[Int(t.x)], way = cross(places[Int(t.y)] - a, places[Int(t.z)] - a)
      for k in 0..<3 { ways[Int(t[k])] += way }
    }
    // Of a surface that is inside out these point inwards.
    let out: Double = Self.signedVolume(places, triangles) < 0 ? -1 : 1

    /// The box that has a small one, if any.
    func box(_ s: SIMD3<Int>) -> Int? {
      let place = (s.x >> 2) + counts.x * ((s.y >> 2) + counts.y * (s.z >> 2)), bit: UInt64 = 1 << ((s.x & 3) + 4 * (s.y & 3) + 16 * (s.z & 3))
      return (Int(first[place])..<Int(first[place + 1])).first { parts[$0] & bit != 0 }
    }
    /// The box of the small one nearest to a place among those from `start` to `end`.
    func nearest(_ to: SIMD3<Double>, _ start: SIMD3<Int>, _ end: SIMD3<Int>) -> (box: Int, at: SIMD3<Int>)? {
      var best: (box: Int, at: SIMD3<Int>)?, far = Double.infinity
      guard start.x <= end.x, start.y <= end.y, start.z <= end.z else { return nil }
      for k in start.z...end.z {
        for j in start.y...end.y {
          for i in start.x...end.x {
            let low = SIMD3(Double(i), Double(j), Double(k)), away = length_squared(to - simd_min(simd_max(to, low), low + 1))
            guard away < far, let c = box([i, j, k]) else { continue }
            (best, far) = ((c, [i, j, k]), away)
          }
        }
      }
      return best
    }

    var joints = [SIMD4<UInt32>](), shares = [SIMD4<Float>]()
    joints.reserveCapacity(points.count)
    shares.reserveCapacity(points.count)
    let last = SIMD3(small.x - 1, small.y - 1, small.z - 1)
    for (i, place) in places.enumerated() {
      let long = length(ways[i]), moved = long > 0 ? place - ways[i] * (0.005 * out / long) : place
      // Far outside it is as good as just outside, and fits a whole number.
      var at = SIMD3<Int>.zero, isWithin = true
      for k in 0..<3 {
        at[k] = Int(min(Double(small[k] + 2), max(-3, moved[k].rounded(.down))))
        if at[k] < 0 || at[k] >= small[k] { isWithin = false }
      }
      let found: (box: Int, at: SIMD3<Int>)
      if isWithin, let c = box(at) {
        found = (c, at)
      } else {
        let start = SIMD3(max(0, at.x - 2), max(0, at.y - 2), max(0, at.z - 2)), end = SIMD3(min(last.x, at.x + 2), min(last.y, at.y + 2), min(last.z, at.z + 2))
        found = nearest(moved, start, end) ?? nearest(moved, .zero, last)!
      }
      var u = SIMD3<Float>.zero
      for k in 0..<3 { u[k] = Float(min(1, max(0, (place[k] - Double(found.at[k] & ~3)) / 4))) }
      // The axes from that of the largest number to that of the smallest.
      var order = SIMD3(0, 1, 2)
      if u[order.y] > u[order.x] { order = SIMD3(order.y, order.x, order.z) }
      if u[order.z] > u[order.y] { order = SIMD3(order.x, order.z, order.y) }
      if u[order.y] > u[order.x] { order = SIMD3(order.y, order.x, order.z) }
      let corners = cells[found.box], one = 1 << order.x
      joints.append([corners[0], corners[one], corners[one | 1 << order.y], corners[7]])
      shares.append([1 - u[order.x], u[order.x] - u[order.y], u[order.y] - u[order.z], u[order.z]])
    }
    return (joints, shares)
  }

  /// The matrix of each node, when the nodes are at `now` in the world. All else is in the space of an object, which stands at `place` with `turn` and `scale`. A point made at V that goes with four nodes
  /// by their shares then lies where these shares of the four matrices take V: how the boxes around each node are stretched and turned goes into it, so that a surface bends round between the nodes.
  public func joints(_ now: [SIMD3<Float>], from place: SIMD3<Float>, _ turn: simd_quatf, _ scale: SIMD3<Float>) -> [simd_float4x4] {
    precondition(now.count == nodes.count)
    let back = simd_float3x3(turn.inverse), by = 1 / scale, at = now.map { back * ($0 - place) * by }, over = 1 / (4 * size)
    let boxes = [simd_float3x3](unsafeUninitializedCapacity: cells.count) { made, many in
      many = cells.count
      nonisolated(unsafe) let made = made
      Self.inParts(cells.count) { range in
        for c in range {
          let k = cells[c]
          let a = at[Int(k[0])], b = at[Int(k[1])], d = at[Int(k[2])], e = at[Int(k[3])], f = at[Int(k[4])], g = at[Int(k[5])], h = at[Int(k[6])], i = at[Int(k[7])]
          let x = (b - a) + (e - d) + (g - f) + (i - h), y = (d - a) + (e - b) + (h - f) + (i - g), z = (f - a) + (g - b) + (h - d) + (i - e)
          made.initializeElement(at: c, to: simd_float3x3(x * over.x, y * over.y, z * over.z))
        }
      }
    }
    return [simd_float4x4](unsafeUninitializedCapacity: nodes.count) { made, many in
      many = nodes.count
      nonisolated(unsafe) let made = made
      Self.inParts(nodes.count) { range in
        for i in range {
          var x = SIMD3<Float>.zero, y = x, z = x
          for n in Int(starts[i])..<Int(starts[i + 1]) {
            let f = boxes[Int(around[n])], weight = 0.5 * weights[n]
            x += f.columns.0 * weight
            y += f.columns.1 * weight
            z += f.columns.2 * weight
          }
          let rest = nodes[i], moved = at[i] - (x * rest.x + y * rest.y + z * rest.z)
          made.initializeElement(at: i, to: simd_float4x4(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(moved, 0)))
        }
      }
    }
  }

  /// Does work on all numbers below `count`, a few thousand at a time, side by side when that is worth it.
  private static func inParts(_ count: Int, _ work: @Sendable (Range<Int>) -> Void) {
    let each = 2048, parts = (count + each - 1) / each
    @Sendable func part(_ p: Int) { work(p * each..<min(count, (p + 1) * each)) }
    if parts < 3 { for p in 0..<parts { part(p) } } else { DispatchQueue.concurrentPerform(iterations: parts, execute: part) }
  }
}
