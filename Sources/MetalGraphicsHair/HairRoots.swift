import simd

/// Places on a skin that hair grows from, spread evenly, or as a mask says.
final class HairRoots: Equatable, Sendable {
  let roots: [HairRoot]
  /// Where they are on the skin that they were planted on, for all that goes by the place: lines, masks, neighbours.
  let places: [SIMD3<Float>]
  let uv: [SIMD2<Float>]
  /// Square metres of skin with hair on it. Skin with little hair counts as little.
  let area: Float
  var count: Int { roots.count }
  static func == (a: HairRoots, b: HairRoots) -> Bool { a === b }

  init(_ roots: [HairRoot], on skin: HairSkin, area: Float) {
    self.roots = roots
    self.area = area
    places = roots.map { skin.place($0) }
    uv = roots.map { skin.texture($0) }
  }

  /// A piece of a triangle, small enough to have one mask. In shares of the second and third corner.
  private struct Piece {
    var triangle: UInt32
    var a, b, c: SIMD2<Float>
    func at(_ r: SIMD2<Float>) -> HairRoot {
      let r = r.x + r.y > 1 ? 1 - r : r, w = a + r.x * (b - a) + r.y * (c - a)
      return HairRoot(triangle: triangle, b: w.x, c: w.y)
    }
  }

  /// Exactly `count` of them, or none where the mask leaves no skin.
  static func plant(_ count: Int, on skin: HairSkin, mask: HairMask, seed: UInt32) -> HairRoots {
    var whole: Float = 0
    for t in 0..<skin.triangles {
      let (i, j, k) = skin.corners(t), a = skin.positions[i]
      whole += 0.5 * simd_length(simd_cross(skin.positions[j] - a, skin.positions[k] - a))
    }
    // Triangles much larger than the edge of a hairline is soft are cut.
    let edge = max(0.004, (whole / 200_000).squareRoot())
    var pieces = [Piece]()
    pieces.reserveCapacity(skin.triangles)
    for t in 0..<skin.triangles {
      let (i, j, k) = skin.corners(t), (a, b, c) = (skin.positions[i], skin.positions[j], skin.positions[k])
      let n = min(64, max(1, Int((max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a)) / edge).rounded(.up))))
      let s = 1 / Float(n)
      for y in 0..<n { for x in 0..<n - y {
        let o = SIMD2(Float(x), Float(y)) * s
        pieces.append(Piece(triangle: UInt32(t), a: o, b: o + [s, 0], c: o + [0, s]))
        if x + y < n - 1 { pieces.append(Piece(triangle: UInt32(t), a: o + [s, s], b: o + [0, s], c: o + [s, 0])) }
      } }
    }
    let middle = SIMD2<Float>(repeating: 1 / 3)
    let weights = filled(pieces.count, Float(0)) { [pieces] range, out in
      for i in range {
        let piece = pieces[i], root = piece.at(middle), (j, k, l) = skin.corners(Int(piece.triangle)), a = skin.positions[j]
        let share = abs(simd_determinant(simd_float2x2(piece.b - piece.a, piece.c - piece.a)))
        let area = 0.5 * share * simd_length(simd_cross(skin.positions[k] - a, skin.positions[l] - a))
        out[i] = area > 0 ? area * mask.value(skin.place(root), skin.texture(root), UInt32(truncatingIfNeeded: i)) : 0
      }
    }
    // Along a line that fills space neighbours stay together, so that even steps along it are even on the skin.
    var used = pieces.indices.filter { weights[$0] > 0 }
    guard !used.isEmpty, count > 0 else { return HairRoots([], on: skin, area: 0) }
    let places = used.map { skin.place(pieces[$0].at(middle)) }
    let codes = Self.order(places)
    used = codes.map { used[$0] }
    var ends = [Double](), sum = 0.0
    ends.reserveCapacity(used.count)
    for i in used { sum += Double(weights[i]); ends.append(sum) }
    var roots = [HairRoot]()
    roots.reserveCapacity(count)
    var at = 0
    for i in 0..<count {
      let target = (Double(i) + Double(share(scramble(UInt32(i), seed)))) / Double(count) * sum
      while at < used.count - 1, ends[at] < target { at += 1 }
      let piece = pieces[used[at]]
      var root = piece.at(middle)
      // Steps that never fall into rows. Those that land where no hair grows go on to the next.
      for attempt in 0..<8 {
        let k = Float((i + attempt * 7919) % 65536), start = SIMD2(share(scramble(seed, 11)), share(scramble(seed, 12)))
        let r = start + k * SIMD2(0.754_877_67, 0.569_840_3), tried = piece.at(r - r.rounded(.down))
        if mask.value(skin.place(tried), skin.texture(tried), UInt32(i)) > 0 { root = tried; break }
      }
      roots.append(root)
    }
    return HairRoots(roots, on: skin, area: Float(sum))
  }

  /// Places in the order of a line that fills space.
  private static func order(_ places: [SIMD3<Float>]) -> [Int] {
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for p in places { (low, high) = (simd_min(low, p), simd_max(high, p)) }
    let size = max(simd_reduce_max(high - low), 1e-6)
    func spread(_ x: UInt32) -> UInt64 {
      var x = UInt64(x)
      x = (x | x << 32) & 0x1f00000000ffff
      x = (x | x << 16) & 0x1f0000ff0000ff
      x = (x | x << 8) & 0x100f00f00f00f00f
      x = (x | x << 4) & 0x10c30c30c30c30c3
      return (x | x << 2) & 0x1249249249249249
    }
    let codes = places.map { p -> UInt64 in
      let q = SIMD3<UInt32>((p - low) / size * 65535)
      return spread(q.x) | spread(q.y) << 1 | spread(q.z) << 2
    }
    return codes.indices.sorted { codes[$0] != codes[$1] ? codes[$0] < codes[$1] : $0 < $1 }
  }

  /// `keep` of the places, spread as evenly as can be: the one with the nearest neighbours goes first, again and again (Yuksel, 2015).
  static func spread(_ places: [SIMD3<Float>], keep: Int, area: Float) -> [Int] {
    guard keep < places.count else { return Array(places.indices) }
    let radius = 2 * (area / (2 * Float(3).squareRoot() * Float(max(keep, 1)))).squareRoot()
    let grid = PlaceGrid(places, cell: radius)
    func pull(_ d: Float) -> Float { let x = 1 - min(d / radius, 1), y = x * x, z = y * y; return z * z }
    var weights = [Float](repeating: 0, count: places.count)
    for i in places.indices { grid.each(near: places[i], within: radius) { j, d in if j != i { weights[i] += pull(d) } } }
    var heap = Heap(weights)
    for _ in 0..<places.count - keep {
      let gone = heap.pop()
      grid.each(near: places[gone], within: radius) { j, d in if j != gone { heap.lower(j, by: pull(d)) } }
    }
    return heap.left.sorted()
  }

  /// Numbers of which the largest comes out first, and that can get smaller while they wait.
  private struct Heap {
    private var weights: [Float], order: [Int], places: [Int]
    var left: [Int] { order }
    init(_ weights: [Float]) {
      self.weights = weights
      order = Array(weights.indices)
      places = order
      for i in (0..<order.count / 2).reversed() { sink(i) }
    }
    private func before(_ a: Int, _ b: Int) -> Bool { weights[a] != weights[b] ? weights[a] > weights[b] : a > b }
    private mutating func sink(_ start: Int) {
      var i = start
      let one = order[i]
      while 2 * i + 1 < order.count {
        var next = 2 * i + 1
        if next + 1 < order.count, before(order[next + 1], order[next]) { next += 1 }
        guard before(order[next], one) else { break }
        order[i] = order[next]
        places[order[i]] = i
        i = next
      }
      order[i] = one
      places[one] = i
    }
    mutating func pop() -> Int {
      let first = order[0], last = order.removeLast()
      places[first] = -1
      if !order.isEmpty { order[0] = last; places[last] = 0; sink(0) }
      return first
    }
    mutating func lower(_ i: Int, by weight: Float) {
      guard places[i] >= 0 else { return }
      weights[i] -= weight
      sink(places[i])
    }
  }
}

/// Places sorted into boxes, to find those near another one.
struct PlaceGrid: Sendable {
  let places: [SIMD3<Float>]
  private let low: SIMD3<Float>, cell: Float, n: SIMD3<Int>
  private let starts: [Int32], list: [Int32]

  init(_ places: [SIMD3<Float>], cell wanted: Float) {
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for p in places { (low, high) = (simd_min(low, p), simd_max(high, p)) }
    if places.isEmpty { (low, high) = (.zero, .zero) }
    var cell = max(wanted, 1e-6), n = SIMD3<Int>.one
    while true {
      n = SIMD3<Int>(((high - low) / cell).rounded(.down)) &+ 1
      if n.x * n.y * n.z <= 1 << 21 { break }
      cell *= 1.3
    }
    (self.places, self.low, self.cell, self.n) = (places, low, cell, n)
    var counts = [Int32](repeating: 0, count: n.x * n.y * n.z + 1)
    let boxes = places.map { p -> Int in
      let at = simd_min(SIMD3<Int>(((p - low) / cell).rounded(.down)), n &- 1)
      return at.x + n.x * (at.y + n.y * at.z)
    }
    for b in boxes { counts[b + 1] += 1 }
    for i in 1..<counts.count { counts[i] += counts[i - 1] }
    var list = [Int32](repeating: 0, count: places.count), next = counts
    for (i, b) in boxes.enumerated() { list[Int(next[b])] = Int32(i); next[b] += 1 }
    (starts, self.list) = (counts, list)
  }

  func each(near p: SIMD3<Float>, within r: Float, _ body: (Int, Float) -> Void) {
    let from = simd_max(SIMD3<Int>(((p - r - low) / cell).rounded(.down)), .zero), to = simd_min(SIMD3<Int>(((p + r - low) / cell).rounded(.down)), n &- 1)
    guard from.x <= to.x, from.y <= to.y, from.z <= to.z else { return }
    for z in from.z...to.z { for y in from.y...to.y {
      let row = n.x * (y + n.y * z)
      for e in Int(starts[row + from.x])..<Int(starts[row + to.x + 1]) {
        let i = Int(list[e]), d = simd_distance(places[i], p)
        if d < r { body(i, d) }
      }
    } }
  }

  /// The nearest four of a short list that are fit, nearest first. −1 where there are no more.
  func nearest(_ p: SIMD3<Float>, _ wanted: Int = 4, among list: [UInt32], _ isFit: (Int) -> Bool = { _ in true }) -> (SIMD4<Int32>, SIMD4<Float>) {
    var found = SIMD4<Int32>(repeating: -1), far = SIMD4<Float>(repeating: .infinity)
    for i in list {
      let d = simd_distance(places[Int(i)], p)
      guard d < far[wanted - 1], isFit(Int(i)) else { continue }
      var k = wanted - 1
      while k > 0, far[k - 1] > d { (far[k], found[k]) = (far[k - 1], found[k - 1]); k -= 1 }
      (far[k], found[k]) = (d, Int32(i))
    }
    return (found, far)
  }
  /// The nearest four that are fit, nearest first. −1 where there are no more.
  func nearest(_ p: SIMD3<Float>, _ wanted: Int = 4, _ isFit: (Int) -> Bool = { _ in true }) -> (SIMD4<Int32>, SIMD4<Float>) {
    var found = SIMD4<Int32>(repeating: -1), far = SIMD4<Float>(repeating: .infinity)
    let at = simd_clamp(SIMD3<Int>(((p - low) / cell).rounded(.down)), .zero, n &- 1)
    let off = simd_distance(p, simd_clamp(p, low, low + cell * SIMD3<Float>(n)))
    for ring in 0...simd_reduce_max(n) {
      if ring > 0, hypotf(off, Float(ring - 1) * cell) > far[wanted - 1] { break }
      let from = simd_max(at &- ring, .zero), to = simd_min(at &+ ring, n &- 1)
      for z in from.z...to.z { for y in from.y...to.y {
        let isFace = abs(z - at.z) == ring || abs(y - at.y) == ring
        var x = from.x
        while x <= to.x {
          if !isFace, abs(x - at.x) != ring { x = max(x + 1, at.x + ring); continue }
          let box = x + n.x * (y + n.y * z)
          for e in Int(starts[box])..<Int(starts[box + 1]) {
            let i = list[e], d = simd_distance(places[Int(i)], p)
            guard d < far[wanted - 1], isFit(Int(i)) else { continue }
            var k = wanted - 1
            while k > 0, far[k - 1] > d { (far[k], found[k]) = (far[k - 1], found[k - 1]); k -= 1 }
            (far[k], found[k]) = (d, i)
          }
          x += 1
        }
      } }
    }
    return (found, far)
  }
}
