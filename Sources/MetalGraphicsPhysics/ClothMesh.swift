import Dispatch
import simd

/// What pulls at the points of one cloth, worked out once from how it is made: its threads, triangle by triangle, and how it bends. By the numbers of its patches.
struct ClothMesh {
  /// How the corners of a triangle make the way along both halves of its threads: each corner times these, all three added up, is a vector as long as the thread is stretched.
  struct Threads {
    var along: R3, across: R3
    /// m² as it was made, and how much of its stiffness it has.
    var area: Float, share: Float = 1
  }
  let patches: ClothPatches
  private(set) var threads = [Threads]()
  /// What each point weighs, in kg. 0 for one of no triangle.
  private(set) var mass: [Float]
  /// Where the triangles of each point begin in `around`, with the end of the last; and there each triangle and which corner of it the point is.
  private(set) var starts = [0], around = [(tri: Int, corner: Int)]()
  let bends: ClothBends
  /// How fast it swings at most, by its threads and by its bending, in 1/s.
  private(set) var swings = (threads: Float(0), bends: Float(0))

  /// The shares of what a thread does, as the shaders have them: how stiff one is that is pushed together, how much stiffer all are at first, and at how much of that a thread yields.
  static let press: Float = 0.2, gives: Float = 0.6, yields: Float = 0.5

  /// No faster than `most` 1/s does it swing: what would, small triangles above all, is softer.
  init(_ cloth: BodyCloth, held: Set<Int>, most: (threads: Float, bends: Float)) {
    let made = cloth.made ?? cloth.points, s = cloth.settings
    patches = ClothPatches(made, cloth.triangles)
    let x = patches.points.map { made[$0] }, t = patches.corner.map { SIMD3<Int>(Int($0.x), Int($0.y), Int($0.z)) }
    var threads = [Threads](), mass = Array(repeating: Float(0), count: x.count)
    // A triangle with next to no height would be stiffer than all others together: it is taken as if it had some.
    let heights = t.map { c in Self.height(x[c.x], x[c.y], x[c.z]) }, least = 0.05 * heights.sorted()[t.count / 2]
    let laid = t.map { c in Self.laid(x[c.x], x[c.y], x[c.z], least: max(least, 1e-6), along: cloth.threads) }
    for (c, flat) in zip(t, laid) {
      let b = flat.b, d = flat.c, two = b.x * d.y - d.x * b.y
      // The inverse of both sides, by columns.
      let i00 = d.y / two, i01 = -d.x / two, i10 = -b.y / two, i11 = b.x / two
      threads.append(Threads(along: [-(i00 + i10), i00, i10], across: [-(i01 + i11), i01, i11], area: abs(two) / 2))
      for k in 0..<3 { mass[c[k]] += abs(two) / 6 * s.weight }
    }
    let used = mass.filter { $0 > 0 }, light = 0.02 * used.reduce(0, +) / Float(max(1, used.count))
    for i in mass.indices where mass[i] > 0 { mass[i] = max(mass[i], light) }
    bends = ClothBends(x, t, laid: laid, bend: s.bend, mass: mass, held: Set(held.map { [patches] in Int(patches.number[$0]) }), most: most.bends)
    (self.threads, self.mass, swings.bends) = (threads, mass, bends.swing)
    (starts, around) = Self.around(t, x.count)
    soften(s, most.threads)
  }

  // MARK: Threads

  private static func height(_ a: R3, _ b: R3, _ c: R3) -> Float { length(cross(b - a, c - a)) / max(1e-12, max(distance(a, b), distance(b, c), distance(c, a))) }
  /// The second and third corner in the plane of a triangle, seen from the first, `along` to the right.
  private static func laid(_ a: R3, _ b: R3, _ c: R3, least: Float, along: R3) -> (b: SIMD2<Float>, c: SIMD2<Float>) {
    var p = [a, b, c]
    if height(a, b, c) < least {
      // The corner across from its longest side goes out.
      let sides = [distance(b, c), distance(c, a), distance(a, b)], k = sides[0] >= sides[1] && sides[0] >= sides[2] ? 0 : sides[1] >= sides[2] ? 1 : 2
      let i = p[(k + 1) % 3], side = p[(k + 2) % 3] - i, line = length(side) > 1e-12 ? normalize(side) : [1, 0, 0], own = p[k] - i, out = own - line * dot(own, line)
      let other: R3 = abs(line.y) < 0.9 ? [0, 1, 0] : [1, 0, 0], way = length(out) > 1e-9 ? normalize(out) : normalize(cross(line, other))
      if length(side) < least { p[(k + 2) % 3] = i + line * least }
      p[k] = i + line * min(max(dot(own, line), 0), max(length(side), least)) + way * least
    }
    let n = normalize(cross(p[1] - p[0], p[2] - p[0]))
    var u = along / length(along)
    u -= n * dot(u, n)
    if length(u) < 0.1 {
      u = abs(along.y) > 0.9 * length(along) ? [0, 0, 1] : [0, 1, 0]
      u -= n * dot(u, n)
    }
    u = normalize(u)
    let v = cross(n, u), e = p[1] - p[0], f = p[2] - p[0]
    return ([dot(e, u), dot(e, v)], [dot(f, u), dot(f, v)])
  }
  /// `starts` and `around`, for so many points.
  static func around(_ t: [SIMD3<Int>], _ points: Int) -> (starts: [Int], around: [(tri: Int, corner: Int)]) {
    var many = Array(repeating: 0, count: points + 1), all = Array(repeating: (tri: 0, corner: 0), count: 3 * t.count)
    for c in t { for k in 0..<3 { many[c[k] + 1] += 1 } }
    for i in 0..<points { many[i + 1] += many[i] }
    let starts = many
    for (n, c) in t.enumerated() {
      for k in 0..<3 {
        all[many[c[k]]] = (n, k)
        many[c[k]] += 1
      }
    }
    return (starts, all)
  }
  /// How fast a triangle swings by itself, squared: no cloth swings faster than the fastest of its triangles, each with the weight that it has itself.
  private static func swing(_ w: Threads, _ s: ClothSettings) -> Float {
    // Both threads, askew, and both across: a thread that is stretched holds what crosses it too.
    typealias Row = SIMD8<Float>
    let stiff = Row(s.stretch * (1 + gives), s.stretch * (1 + gives), s.shear * (1 + gives), s.stretch * yields, s.stretch * yields, 0, 0, 0).squareRoot()
    let pp = dot(w.along, w.along), qq = dot(w.across, w.across), pq = dot(w.along, w.across)
    let G = (Row(pp, 0, pq, pq, 0, 0, 0, 0), Row(0, qq, pq, 0, pq, 0, 0, 0), Row(pq, pq, pp + qq, qq, pp, 0, 0, 0), Row(pq, 0, qq, qq, 0, 0, 0, 0), Row(0, pq, pp, 0, pp, 0, 0, 0))
    var x = Row(1, 1, 1, 1, 1, 0, 0, 0), l: Float = 0
    for _ in 0..<40 {
      let z = stiff * x, y = stiff * Row((G.0 * z).sum(), (G.1 * z).sum(), (G.2 * z).sum(), (G.3 * z).sum(), (G.4 * z).sum(), 0, 0, 0), b = (y * y).sum().squareRoot()
      l = b / (x * x).sum().squareRoot()
      guard l > 0 else { return 0 }
      x = y / b
    }
    return 3 / s.weight * l * 1.001
  }
  /// The few triangles that would need much shorter steps than all others get softer: that they give a little more is not seen.
  private mutating func soften(_ s: ClothSettings, _ most: Float) {
    let all = Self.each(threads.count) { [threads] in Self.swing(threads[$0], s) }, usual = all.sorted()[(all.count - 1) * 98 / 100], limit = min(1.3 * usual, most * most)
    for n in threads.indices where all[n] > limit { threads[n].share = limit / all[n] }
    swings.threads = min(all.max()!, limit).squareRoot()
  }

  /// The same for many, side by side.
  static func each<T>(_ count: Int, _ work: @Sendable (Int) -> T) -> [T] {
    let size = 512
    return Array(unsafeUninitializedCapacity: count) { all, made in
      nonisolated(unsafe) let to = all.baseAddress!
      DispatchQueue.concurrentPerform(iterations: (count + size - 1) / size) { part in for i in part * size..<min((part + 1) * size, count) { (to + i).initialize(to: work(i)) } }
      made = count
    }
  }
}
