import simd

/// A line on or near the skin: a hairline, a parting.
final class HairLine: Equatable, Sendable {
  let points: [SIMD3<Float>]
  /// Out of the skin, one for each point.
  let normals: [SIMD3<Float>]
  let closed: Bool

  /// A smooth curve through `knots`, laid onto the skin if asked for.
  init(_ knots: [SIMD3<Float>], closed: Bool, on skin: HairSkin, laid: Bool) {
    let n = knots.count, spans = closed ? n : n - 1
    var points = [SIMD3<Float>]()
    func knot(_ i: Int) -> SIMD3<Float> {
      if closed { return knots[(i % n + n) % n] }
      return i < 0 ? 2 * knots[0] - knots[1] : i >= n ? 2 * knots[n - 1] - knots[n - 2] : knots[i]
    }
    let whole = (0..<spans).reduce(Float(0)) { $0 + simd_distance(knot($1), knot($1 + 1)) }, step = max(whole / 400, 0.002)
    for i in 0..<spans {
      let (a, b, c, d) = (knot(i - 1), knot(i), knot(i + 1), knot(i + 2))
      let pieces = max(1, Int((simd_distance(b, c) / step).rounded(.up)))
      for k in 0..<pieces {
        let t = Float(k) / Float(pieces)
        let u = 0.5 * (c - a), v = 0.5 * (d - b), e = 2 * (b - c) + u + v, f = 3 * (c - b) - 2 * u - v
        points.append(b + t * (u + t * (f + t * e)))
      }
    }
    if !closed { points.append(knots[n - 1]) }
    let roots = points.map { skin.nearest($0) }
    if laid { points = roots.map { skin.place($0) } }
    self.points = points
    normals = roots.map { skin.normal($0) }
    self.closed = closed
  }
  static func == (a: HairLine, b: HairLine) -> Bool { a === b }

  /// The nearest place of the line: how far it is, on which piece, and whether that is an end of it.
  func nearest(_ p: SIMD3<Float>) -> (distance: Float, piece: Int, place: SIMD3<Float>, isEnd: Bool) {
    var best = (Float.infinity, 0, points[0], true)
    let last = closed ? points.count : points.count - 1
    points.withUnsafeBufferPointer { points in
      for i in 0..<last {
        let a = points[i], b = points[i + 1 == points.count ? 0 : i + 1], d = b - a, l = simd_length_squared(d)
        let t = l > 0 ? simd_dot(p - a, d) / l : 0, q = a + min(max(t, 0), 1) * d, far = simd_distance_squared(p, q)
        if far < best.0 { best = (far, i, q, !closed && (i == 0 && t <= 0 || i == last - 1 && t >= 1)) }
      }
    }
    return (best.0.squareRoot(), best.1, best.2, best.3)
  }
  /// Which side of the line a place is on, −1 or 1, and the way there along the skin. 0 beyond its ends.
  func side(_ p: SIMD3<Float>) -> (side: Float, distance: Float, way: SIMD3<Float>) {
    let near = nearest(p), i = near.piece, d = points[(i + 1) % points.count] - points[i]
    let across = unit(simd_cross(d, normals[i]), or: [1, 0, 0]), way = simd_dot(p - near.place, across) < 0 ? -across : across
    return (near.isEnd ? 0 : simd_dot(way, across) < 0 ? -1 : 1, near.distance, way)
  }
}

/// The skin inside a closed line.
struct HairRegion: Sendable {
  let line: HairLine
  /// Turns towards the middle of the region, seen from the middle of the line.
  private let middle: SIMD3<Float>, u, v, up: SIMD3<Float>
  private let flat: [SIMD2<Float>]

  init(_ line: HairLine, on skin: HairSkin) {
    let n = line.points.count, middle = line.points.reduce(.zero, +) / Float(n)
    var around = SIMD3<Float>.zero
    for i in 0..<n { around += simd_cross(line.points[i] - middle, line.points[(i + 1) % n] - middle) }
    var up = unit(around, or: [0, 1, 0])
    // The line goes around both the scalp and the rest of the body: the scalp is on the side where the skin ends sooner.
    var far = SIMD2<Float>.zero
    for p in skin.positions {
      let way = p - middle, h = simd_dot(way, up)
      if abs(h) > 0.5 * simd_length(way) { if h > 0 { far.x = max(far.x, h) } else { far.y = max(far.y, -h) } }
    }
    if far.x > far.y { up = -up }
    let u = unit(simd_cross(up, abs(up.x) < 0.8 ? [1, 0, 0] : [0, 0, 1]), or: [1, 0, 0])
    (self.line, self.middle, self.up, self.u, v) = (line, middle, up, u, simd_cross(up, u))
    let v = simd_cross(up, u)
    flat = line.points.map { Self.flat($0 - middle, up, u, v) }
  }
  /// A ball rolled out flat around its pole.
  private static func flat(_ way: SIMD3<Float>, _ up: SIMD3<Float>, _ u: SIMD3<Float>, _ v: SIMD3<Float>) -> SIMD2<Float> {
    let d = unit(way, or: up), side = SIMD2(simd_dot(d, u), simd_dot(d, v)), l = simd_length(side)
    return l > 1e-9 ? side / l * atan2(l, simd_dot(d, up)) : .zero
  }
  func contains(_ p: SIMD3<Float>) -> Bool {
    let q = Self.flat(p - middle, up, u, v)
    var inside = false
    flat.withUnsafeBufferPointer { flat in
      var a = flat[flat.count - 1]
      for b in flat {
        if (a.y > q.y) != (b.y > q.y), q.x < a.x + (q.y - a.y) / (b.y - a.y) * (b.x - a.x) { inside.toggle() }
        a = b
      }
    }
    return inside
  }
}

/// How much of something there is, by the place on the skin and along the hair: masks multiplied with each other.
struct HairMask: Sendable {
  enum Part: Sendable {
    /// Inside a line, or outside of it, going up over `soft` metres.
    case region(HairRegion, soft: Float, other: Bool)
    case cloud(size: Float, low: Float, high: Float, edge: Float, seed: UInt32)
    case random(low: Float, high: Float, seed: UInt32)
    case picture(GroomPicture, low: Float, high: Float)
    case along(root: Float, middle: Float, tip: Float, at: Float)
  }
  var parts = [Part]()

  /// At a root. `key` tells hairs apart.
  func value(_ p: SIMD3<Float>, _ uv: SIMD2<Float>, _ key: UInt32) -> Float {
    var all: Float = 1
    for part in parts {
      switch part {
      case .region(let region, let soft, let other):
        guard region.contains(p) != other else { return 0 }
        if soft > 0 { all *= smooth(region.line.nearest(p).distance / soft) }
      case .cloud(let size, let low, let high, let edge, let seed):
        all *= low + (high - low) * smooth((MetalGraphicsHair.cloud(p / size, seed) - 0.5 + edge) / (2 * edge))
      case .random(let low, let high, let seed): all *= low + (high - low) * share(scramble(key, seed))
      case .picture(let picture, let low, let high): all *= low + (high - low) * picture.value(uv)
      case .along: break
      }
      if all <= 0 { return 0 }
    }
    return all
  }
  /// At a share of the length.
  func along(_ s: Float) -> Float {
    var all: Float = 1
    for case .along(let root, let middle, let tip, let at) in parts {
      all *= s < at ? root + (middle - root) * smooth(s / at) : middle + (tip - middle) * smooth((s - at) / (1 - at))
    }
    return all
  }
  func values(_ roots: HairRoots) -> [Float]? {
    let isEven = parts.allSatisfy { if case .along = $0 { true } else { false } }
    if isEven { return nil }
    return filled(roots.count, 0) { range, out in for i in range { out[i] = value(roots.places[i], roots.uv[i], UInt32(i)) } }
  }
  func along(points: Int) -> [Float] { (0..<points).map { along(Float($0) / Float(points - 1)) } }
}
