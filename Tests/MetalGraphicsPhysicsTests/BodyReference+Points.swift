import Foundation
import simd

@testable import MetalGraphicsPhysics

private let plane: UInt32 = 0, ball: UInt32 = 1, capsule: UInt32 = 2, box: UInt32 = 3, hull: UInt32 = 4
private let far: Float = 1e30, lead: Float = 0.0002, steep: Float = 0.1, level: Float = 0.02

private struct Shape {
  var kind: UInt32
  var p: R3
  var q: R4
  var size: R3
  var r: Float
  var points, faces, edges: Int
  var geometry: [R4], data: Int

  func corner(_ i: Int) -> R3 {
    if kind == box { return size * R3(i & 1 != 0 ? 1 : -1, i & 2 != 0 ? 1 : -1, i & 4 != 0 ? 1 : -1) }
    if kind == hull { return geometry[data + 1 + i].three }
    return R3(0, points < 2 ? 0 : i == 0 ? -size.y : size.y, 0)
  }
  func face(_ i: Int) -> R4 {
    if kind == hull { return geometry[data + 1 + points + i] }
    let k = i >> 1, side: Float = i & 1 != 0 ? 1 : -1
    return R4(k == 0 ? side : 0, k == 1 ? side : 0, k == 2 ? side : 0, size[k])
  }
  /// Its two ends, and the two faces that meet there.
  func edge(_ i: Int) -> SIMD4<Int> {
    if kind == hull { return SIMD4<Int>(geometry[data + 1 + points + faces + i]) }
    if kind != box { return SIMD4(0, 1, 0, 0) }
    let k = i >> 2, u = (k + 1) % 3, v = (k + 2) % 3, x = i & 1, y = i >> 1 & 1, from = (x << u) | (y << v)
    return SIMD4(from, from | (1 << k), 2 * u + x, 2 * v + y)
  }
  /// The corner that is farthest against a way in its own axes.
  func lowest(_ l: R3) -> Int {
    if kind == box { return (l.x < 0 ? 1 : 0) | (l.y < 0 ? 2 : 0) | (l.z < 0 ? 4 : 0) }
    var best = 0, least = far
    for i in 0..<points {
      let x = dot(l, corner(i))
      if x < least { least = x; best = i }
    }
    return best
  }
  /// Where it begins along a way.
  func low(_ m: R3) -> Float {
    let l = turn(back(q), m), c = dot(m, p)
    if kind == box { return c - dot(simd_abs(l), size) }
    if kind != hull { return c - (kind == capsule ? abs(l.y) * size.y : 0) - r }
    var least = far
    for i in 0..<points { least = min(least, dot(l, corner(i))) }
    return c + least
  }
}

private func turn(_ q: R4, _ v: R3) -> R3 { BodyReference.turn(q, v) }
private func back(_ q: R4) -> R4 { BodyReference.back(q) }
private func times(_ a: R4, _ b: R4) -> R4 { BodyReference.times(a, b) }
private func saturate(_ x: Float) -> Float { simd_clamp(x, 0, 1) }

/// Where two lines, p+su and q+tv, come closest: s and t, from 0 to 1.
private func closest(_ p: R3, _ u: R3, _ q: R3, _ v: R3) -> SIMD2<Float> {
  let r = p - q, a = dot(u, u), e = dot(v, v), f = dot(v, r), c = dot(u, r)
  if a < 1e-14 && e < 1e-14 { return .zero }
  if a < 1e-14 { return SIMD2(0, saturate(f / e)) }
  if e < 1e-14 { return SIMD2(saturate(-c / a), 0) }
  let b = dot(u, v), d = a * e - b * b
  var s = d > 1e-6 * a * e ? saturate((b * f - c * e) / d) : 0.5, t = (b * s + f) / e
  if t < 0 { t = 0; s = saturate(-c / a) } else if t > 1 { t = 1; s = saturate((b - c) / a) }
  return SIMD2(s, t)
}

/// How far two shapes are apart along n, which leads from the second to the first, and what says so.
private struct Apart {
  enum Kind { case first, second, edges, spot }
  var gap: Float, n: R3, kind: Kind, i = 0, j = 0, at = R3.zero
}

private func lines(_ a: Shape, _ b: Shape) -> Apart {
  let u = turn(a.q, R3(0, a.kind == capsule ? a.size.y : 0, 0)), v = turn(b.q, R3(0, b.kind == capsule ? b.size.y : 0, 0))
  let t = closest(a.p - u, 2 * u, b.p - v, 2 * v)
  let x = a.p + u * (2 * t.x - 1), y = b.p + v * (2 * t.y - 1), d = x - y
  let n = BodyReference.unit(d, BodyReference.unit(cross(u, v), R3(0, 1, 0)))
  return Apart(gap: simd_length(d) - a.r - b.r, n: n, kind: .spot, at: 0.5 * (x - n * a.r + y + n * b.r))
}
/// A round one and a flat one, in the axes of the flat one.
private func roundOnFlat(_ a: Shape, _ b: Shape) -> Apart {
  let to = back(b.q), middle = turn(to, a.p - b.p), u = turn(times(to, a.q), R3(0, a.kind == capsule ? a.size.y : 0, 0)), P = middle - u, Q = middle + u
  var most = -far, from: Float = 0, till: Float = 1, farP = -far, farQ = -far
  var face = 0, faceP = 0, faceQ = 0, through = true
  for f in 0..<b.faces {
    let m = b.face(f), x = dot(m.three, P) - m.w, y = dot(m.three, Q) - m.w, z = min(x, y)
    if z > most { most = z; face = f }
    if x > farP { farP = x; faceP = f }
    if y > farQ { farQ = y; faceQ = f }
    if x > 0 && y > 0 { through = false } else if x > 0 { from = max(from, x / (x - y)) } else if y > 0 { till = min(till, x / (x - y)) }
  }
  // Its line goes through the other: out by the face that is nearest.
  if through && from <= till { return Apart(gap: most - a.r, n: turn(b.q, b.face(face).three), kind: .second, j: face) }
  var least = far, n = R3(0, 1, 0), at = R3.zero
  for k in 0..<a.points {
    let reach = k != 0 ? farQ : farP, m = b.face(k != 0 ? faceQ : faceP).three, x = (k != 0 ? Q : P) - m * reach
    if reach <= 0 || reach >= least { continue }
    var inside = true
    for f in 0..<b.faces where inside {
      let o = b.face(f)
      inside = dot(o.three, x) - o.w < 1e-5
    }
    if inside { least = reach; n = m; at = x }
  }
  for k in 0..<b.edges {
    let e = b.edge(k), c = b.corner(e.x), v = b.corner(e.y) - c
    let t = closest(P, Q - P, c, v)
    let x = c + v * t.y, d = P + (Q - P) * t.x - x, l = simd_length(d)
    if l < least - 1e-6 && l > 1e-7 { least = l; n = d / l; at = x }
  }
  let gap = least - a.r, way = turn(b.q, n)
  return Apart(gap: gap, n: way, kind: .spot, j: face, at: b.p + turn(b.q, at) + way * (0.5 * gap))
}
private func axis(_ i: Int) -> R3 { R3(i == 0 ? 1 : 0, i == 1 ? 1 : 0, i == 2 ? 1 : 0) }
private func flats(_ a: Shape, _ b: Shape) -> Apart {
  var r = Apart(gap: -far, n: R3(0, 1, 0), kind: .first)
  let d = b.p - a.p
  // Of the two sides of a box only the one toward the other says something, when that is a box too.
  let even = a.kind == box && b.kind == box
  for f in 0..<a.faces {
    let l = a.face(f), m = turn(a.q, l.three)
    if even && dot(m, d) < 0 { continue }
    let gap = b.low(m) - dot(m, a.p) - l.w
    if gap > r.gap { r.gap = gap; r.n = -m; r.i = f }
  }
  var best = r.gap + lead
  for f in 0..<b.faces {
    let l = b.face(f), m = turn(b.q, l.three)
    if even && dot(m, d) > 0 { continue }
    let gap = a.low(m) - dot(m, b.p) - l.w
    if gap > best { best = gap; r.gap = gap; r.n = m; r.kind = .second; r.j = f }
  }
  best = r.gap + lead
  if even {
    for i in 0..<3 {
      for j in 0..<3 {
        var l = cross(turn(a.q, axis(i)), turn(b.q, axis(j)))
        let size = simd_length(l)
        if size < 0.005 { continue }
        l /= size
        if dot(l, d) < 0 { l = -l }
        let x = turn(back(a.q), l), y = turn(back(b.q), l)
        let gap = dot(l, d) - dot(simd_abs(x), a.size) - dot(simd_abs(y), b.size)
        if gap <= best { continue }
        best = gap
        r.gap = gap; r.n = -l; r.kind = .edges
        // The edges that meet: those through the corners that are farthest that way.
        let c = a.lowest(-x), e = b.lowest(y)
        r.i = 4 * i + ((c >> ((i + 1) % 3)) & 1) + 2 * ((c >> ((i + 2) % 3)) & 1)
        r.j = 4 * j + ((e >> ((j + 1) % 3)) & 1) + 2 * ((e >> ((j + 2) % 3)) & 1)
      }
    }
    return r
  }
  // Two edges can only keep two bodies apart when the arcs between the normals of their faces cross on the ball of all ways (Gregorius 2013). In the axes of the second.
  let to = times(back(b.q), a.q), middle = turn(back(b.q), a.p - b.p)
  for i in 0..<a.edges {
    let e = a.edge(i)
    let A = turn(to, a.face(e.z).three), B = turn(to, a.face(e.w).three), x = cross(B, A), p = middle + turn(to, a.corner(e.x)), u = middle + turn(to, a.corner(e.y)) - p
    for j in 0..<b.edges {
      let g = b.edge(j)
      let C = -b.face(g.z).three, D = -b.face(g.w).three, y = cross(D, C)
      let cba = dot(C, x), dba = dot(D, x), adc = dot(A, y), bdc = dot(B, y)
      if cba * dba >= 0 || adc * bdc >= 0 || cba * bdc <= 0 { continue }
      let q = b.corner(g.x), v = b.corner(g.y) - q
      var l = cross(u, v)
      let size = simd_length(l)
      if size < 0.005 * simd_length(u) * simd_length(v) { continue }
      l /= size
      if dot(l, p - middle) < 0 { l = -l }
      if dot(l, q - p) <= best { continue }
      // Where two arcs only just miss each other rounding can take them for some that cross. So both are asked how far they reach.
      let m = turn(b.q, l), gap = b.low(m) + a.low(-m)
      if gap <= best { continue }
      best = gap
      r.gap = gap; r.n = -m; r.kind = .edges; r.i = i; r.j = j
    }
  }
  return r
}
private func apart(_ a: Shape, _ b: Shape) -> Apart {
  if b.kind == plane {
    let n = turn(b.q, R3(0, 1, 0))
    return Apart(gap: a.low(n) - dot(n, b.p), n: n, kind: .second)
  }
  if b.kind < box { return lines(a, b) }
  return a.kind < box ? roundOnFlat(a, b) : flats(a, b)
}
/// The point between two shapes that says how far they are apart, half way between both.
private func witness(_ a: Shape, _ b: Shape, _ r: Apart) -> R3 {
  switch r.kind {
  case .spot: return r.at
  case .first: return b.p + turn(b.q, b.corner(b.lowest(turn(back(b.q), -r.n)))) + r.n * (b.r + 0.5 * r.gap)
  case .second: return a.p + turn(a.q, a.corner(a.lowest(turn(back(a.q), r.n)))) - r.n * (a.r + 0.5 * r.gap)
  case .edges:
    let e = a.edge(r.i), f = b.edge(r.j)
    let p = a.p + turn(a.q, a.corner(e.x)), u = a.p + turn(a.q, a.corner(e.y)) - p, q = b.p + turn(b.q, b.corner(f.x)), v = b.p + turn(b.q, b.corner(f.y)) - q
    let t = closest(p, u, q, v)
    return 0.5 * (p + u * t.x + q + v * t.y)
  }
}

// MARK: the points

/// Places across the normal, half way along it between both, and how far these are apart there.
private struct Spots {
  var at = [R4]()
  var most: Float
  mutating func add(_ place: SIMD2<Float>, _ first: Float, _ second: Float) {
    let gap = first - second
    if gap > most { return }
    let k = at.firstIndex { simd_distance_squared(SIMD2($0.x, $0.y), place) < 1e-8 } ?? at.count
    if k < at.count ? gap >= at[k].w : k == 24 { return }
    let spot = R4(place.x, place.y, 0.5 * (first + second), gap)
    if k == at.count { at.append(spot) } else { at[k] = spot }
  }
}
/// How far along n a flat one begins and ends, seen from a point in its own axes. Where it is not at all the first is more than the second.
private func through(_ a: Shape, _ p: R3, _ n: R3) -> SIMD2<Float> {
  var from = -far, till = far
  for f in 0..<a.faces {
    let m = a.face(f), left = m.w - dot(m.three, p), along = dot(m.three, n)
    if abs(along) < steep { if left < -1e-5 - 1e-6 * abs(m.w) { return SIMD2(far, -far) } } else if along > 0 { till = min(till, left / along) } else { from = max(from, left / along) }
  }
  return SIMD2(from, till)
}
/// Where two bodies lie on each other: at the corners of either that are over the other, and where their edges cross, as seen along the normal.
private func meetFlat(_ a: Shape, _ b: Shape, _ N: R3, _ t: R3, _ u: R3, _ all: inout Spots) {
  // In the axes of the second.
  let to = back(b.q), q = times(to, a.q)
  let n = turn(to, N), x = turn(to, t), y = turn(to, u), m = turn(back(q), n), middle = turn(to, a.p - b.p) - n * a.r
  let at = SIMD2(dot(b.p, t), dot(b.p, u)), base = dot(b.p, N), top = -b.low(-N) - base + all.most, bottom = a.low(N) - base - all.most
  var seen: UInt32 = 0
  for i in 0..<a.edges {
    let e = a.edge(i)
    if a.faces > 0 && min(dot(a.face(e.z).three, m), dot(a.face(e.w).three, m)) > -level { continue }
    let p = middle + turn(q, a.corner(e.x)), d = middle + turn(q, a.corner(e.y)) - p, height = dot(p, n), more = dot(d, n)
    if height + min(0, more) > top { continue }
    for k in 0..<2 {
      let c = k != 0 ? e.y : e.x, z = k != 0 ? height + more : height
      if z > top || seen >> c & 1 != 0 { continue }
      seen |= 1 << c
      let v = k != 0 ? p + d : p, h = through(b, v, n)
      if h.x <= h.y { all.add(at + SIMD2(dot(v, x), dot(v, y)), base + z, base + z + h.y) }
    }
    for j in 0..<b.edges {
      let g = b.edge(j)
      let o = b.corner(g.x), w = b.corner(g.y) - o, under = dot(o, n), rise = dot(w, n)
      if under + max(0, rise) < bottom { continue }
      let over = cross(d, w), r = o - p, by = dot(n, over)
      if by * by < 1e-10 * dot(d, d) * dot(w, w) { continue }
      let s = dot(n, cross(r, w)) / by, f = dot(n, cross(r, d)) / by
      if s < 0 || s > 1 || f < 0 || f > 1 || max(dot(b.face(g.z).three, n), dot(b.face(g.w).three, n)) < level { continue }
      let v = p + d * s
      all.add(at + SIMD2(dot(v, x), dot(v, y)), base + height + more * s, base + under + rise * f)
    }
  }
  if a.faces == 0 { return }
  seen = 0
  for j in 0..<b.edges {
    let g = b.edge(j)
    if max(dot(b.face(g.z).three, n), dot(b.face(g.w).three, n)) < level { continue }
    for k in 0..<2 {
      let c = k != 0 ? g.y : g.x
      if seen >> c & 1 != 0 { continue }
      seen |= 1 << c
      let v = b.corner(c), z = dot(v, n)
      if z < bottom { continue }
      let h = through(a, turn(back(q), v - middle), m)
      if h.x <= h.y { all.add(at + SIMD2(dot(v, x), dot(v, y)), base + z + h.x, base + z) }
    }
  }
}

extension BodyReference {
  private func shape(_ i: Int) -> Shape {
    let tag = input.tags[i], size = input.dims[i].three, data = Int(tag.y)
    var a = Shape(kind: tag.x, p: state[i].three, q: state[input.count + i], size: size, r: tag.x == ball || tag.x == capsule ? size.x : 0, points: 0, faces: 0, edges: 0,
                  geometry: input.geometry, data: data)
    switch a.kind {
    case hull: (a.points, a.faces, a.edges) = (Int(a.geometry[data].x), Int(a.geometry[data].y), Int(a.geometry[data].z))
    case box: (a.points, a.faces, a.edges) = (8, 6, 12)
    case capsule: (a.points, a.edges) = (2, 1)
    default: a.points = 1
    }
    return a
  }

  /// The rows of a pair that was found, with what the rows of the last tick tell. `fresh` gets those without a colour, `used` the colours that the others keep.
  mutating func meet(_ found: Int, _ other: Int, _ lastRows: [Row], _ lastPlaces: [UInt64: Range<Int>], _ fresh: inout [(row: Int, rank: UInt32)], _ used: inout [UInt32]) {
    let n = input.count, near = BodySolver.near, dims = input.dims
    var i = found, j = other
    // The rounder one is the first, and of two alike the lower: so it is the same every tick.
    let ki = input.tags[i].x == plane ? 9 : input.tags[i].x, kj = input.tags[j].x == plane ? 9 : input.tags[j].x
    if kj < ki || (kj == ki && j < i) { (i, j) = (j, i) }
    let origin = state[i].three
    var a = shape(i), b = shape(j)
    a.p = .zero
    b.p -= origin
    // Who moves, and how: what a group holds goes with it.
    let ca = owner(i), cb = owner(j), dt = BodySolver.tick
    var va = state[2 * n + ca].three, vb = state[2 * n + cb].three
    let wa = state[3 * n + ca].three, wb = state[3 * n + cb].three
    let armA = state[i].three - state[ca].three, armB = state[j].three - state[cb].three, fall = pull.three * dt
    let fallA = state[ca].w != 0 ? fall : .zero, fallB = state[cb].w != 0 ? fall : .zero
    if state[ca].w != 0 { va += fall }
    if state[cb].w != 0 { vb += fall }
    let travel = (va + cross(wa, armA) - vb - cross(wb, armB)) * dt
    let reachA = dims[n + i].w, reachB = dims[n + j].w
    let swing = ((a.kind == ball ? 0 : simd_length(wa) * reachA) + (b.kind == ball || b.kind == plane ? 0 : simd_length(wb) * reachB)) * dt

    var r = apart(a, b), time: Float = 0
    for _ in 0..<8 {
      if !(r.gap > near) { break }
      let closing = -dot(r.n, travel)
      if r.gap - closing * (1 - time) > near + swing { return }
      if closing <= 0 { break }
      let next = time + (r.gap - 0.25 * near) / closing
      if next > 1 { break }
      time = next
      a.p = travel * time
      r = apart(a, b)
    }
    if !input.ends && r.gap > near + swing { return }

    let N = r.n, t = Self.beside(N), u = cross(N, t), moved = dot(N, travel) * time
    var all = Spots(most: (near + swing + max(0, -dot(N, travel)) * (1 - time)) * (input.ends ? 1.5 : 1))
    if b.kind == plane {
      let z = dot(N, b.p)
      if a.kind != ball {
        for k in 0..<a.points {
          let x = a.p + Self.turn(a.q, a.corner(k)) - N * a.r
          all.add(SIMD2(dot(x, t), dot(x, u)), dot(x, N), z)
        }
      }
    } else if a.kind == capsule && b.kind == capsule {
      // Beside each other: where both begin and end.
      let x = Self.turn(a.q, R3(0, 1, 0)), y = Self.turn(b.q, R3(0, 1, 0))
      if abs(dot(x, y)) > 0.98 {
        let middle = dot(x, b.p - a.p), half = abs(dot(x, y)) * b.size.y, from = max(-a.size.y, middle - half), till = min(a.size.y, middle + half)
        if from < till {
          for k in 0..<2 {
            var p = a.p + x * (k != 0 ? till : from), q = b.p + y * simd_clamp(dot(p - b.p, y), -b.size.y, b.size.y)
            p -= N * a.r
            q += N * b.r
            all.add(SIMD2(dot(p, t), dot(p, u)), dot(p, N), dot(q, N))
          }
        }
      }
    } else if b.kind >= box && a.kind != ball {
      meetFlat(a, b, N, t, u, &all)
    }
    // Only what touches now, or will within this tick.
    func closing(_ p: R3) -> Float { -dot(N, va + cross(wa, p - a.p + armA) - vb - cross(wb, p - b.p + armB)) * dt }
    var least = far, many = [R4](), tips: Float = 0
    // What comes down with one end first comes down the harder with the other.
    if input.ends {
      for x in all.at {
        let fast = closing(t * x.x + u * x.y + N * x.z)
        if x.w - moved <= near + max(0, fast) { tips = max(tips, 0.5 * fast) }
      }
    }
    for x in all.at {
      let p = t * x.x + u * x.y + N * x.z
      least = min(least, x.w)
      if x.w - moved <= near + max(0, closing(p) + tips) { many.append(x) }
    }
    if many.isEmpty || least > r.gap + 0.5 * near {
      let p = witness(a, b, r)
      if r.gap - moved <= near + max(0, closing(p)) {
        if many.count == 24 { many.removeLast() }
        many.append(R4(dot(p, t), dot(p, u), dot(p, N), r.gap))
      }
    }
    if many.isEmpty { return }

    // What touched a tick ago.
    func key(_ x: Int, _ y: Int) -> UInt64 { UInt64(x) << 32 | UInt64(y) }
    let past = lastPlaces[key(found, other)] ?? lastPlaces[key(other, found)] ?? 0..<0
    var colours = [Self.pale, Self.pale], known = [(point: Point, a: R3, b: R3)]()
    let reach = b.kind == plane ? reachA : min(reachA, reachB), apartAt = (0.15 * reach) * (0.15 * reach)
    for (k, at) in past.enumerated() {
      let row = lastRows[at]
      if row.colour < Self.last { colours[k] = row.colour }
      if dot(row.normal.three, N) <= 0.9 { continue }
      for p in row.points { known.append((p, R3(Float(p.a.x), Float(p.a.y), Float(p.a.z)) * reachA, R3(Float(p.b.x), Float(p.b.y), Float(p.b.z)) * reachB)) }
    }
    // Of more than four the first row gets those that span the most, and of two that span the same the one that was there before. The second gets what is farthest from all those.
    let to = Self.back(a.q), into = Self.back(b.q)
    var chosen = Array(0..<8), count = min(many.count, 8)
    let first = min(count, 4), goes = !input.goes ? 0 : a.kind >= box ? 1 : b.kind == ball || b.kind == capsule ? 3 : 2
    var firstRow = first
    if many.count > (goes > 1 ? 2 : 4) {
      var before = [Bool](repeating: false, count: many.count)
      for (k, s) in many.enumerated() {
        let p = t * s.x + u * s.y + N * s.z, x = Self.turn(to, p - a.p), y = Self.turn(into, p - b.p)
        before[k] = known.contains { simd_distance_squared(x, $0.a) < 0.05 * apartAt || (b.kind != plane && simd_distance_squared(y, $0.b) < 0.05 * apartAt) }
      }
      let places = many.map { SIMD2($0.x, $0.y) }
      func most(over start: Float, _ value: (Int) -> Float) -> Int? {
        var best = start, which: Int?
        for k in many.indices {
          let x = value(k)
          if x > best { best = x; which = k }
        }
        return which
      }
      func kept(_ k: Int) -> Float { before[k] ? 1.2 : 1 }
      func turned(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.y - a.y * b.x }
      chosen[0] = most(over: -far) { -many[$0].w + (before[$0] ? 0.1 * near : 0) } ?? 0
      let p = places[chosen[0]]
      chosen[1] = most(over: -far) { simd_distance_squared(places[$0], p) * kept($0) } ?? 1
      let q = places[chosen[1]]
      // A round one lies along a line.
      if goes > 1 { (firstRow, count) = (2, 2) } else {
      chosen[2] = most(over: -far) { abs(turned(q - p, places[$0] - p)) * kept($0) } ?? 2
      let o = places[chosen[2]], way: Float = turned(q - p, o - p) < 0 ? -1 : 1
      firstRow = 3
      // How far beyond the nearest edge of the three, by the area that it adds.
      if let k = most(over: 1e-9, { k in
        let c = places[k]
        return -min(min(way * turned(q - p, c - p), way * turned(o - q, c - q)), way * turned(p - o, c - o)) * kept(k)
      }) {
        chosen[3] = k
        firstRow = 4
      }
      // What touches comes before what is only near.
      count = firstRow
      for _ in firstRow..<max(firstRow, min(many.count, firstRow + 4)) {
        let next = most(over: 1e-8) { k in
          var x = far
          for m in 0..<count { x = min(x, simd_distance_squared(places[k], places[chosen[m]])) }
          return x * (kept(k) * (many[k].w <= 0 ? 4 : 1))
        }
        guard let next else { break }
        chosen[count] = next
        count += 1
      }
      }
    }

    let bounce = max(state[3 * n + i].w, state[3 * n + j].w)
    var taken = [Bool](repeating: false, count: known.count), points = [Point]()
    for k in 0..<count {
      let x = many[chosen[k]], p = t * x.x + u * x.y + N * x.z, ra = p - a.p, rb = p - b.p
      // How fast they come apart when they meet: until then gravity has not pulled for all of the tick.
      let gap = x.w - moved, v = dot(N, va + cross(wa, ra + armA) - vb - cross(wb, rb + armB)), part = gap > 0 ? min(1, gap / max(-v * dt, 1e-9)) : 0
      let fast = v - (1 - (input.ends ? part : time)) * dot(N, fallA - fallB)
      let inA = Self.turn(to, ra), inB = Self.turn(into, rb)
      // The only point of a round one stays the same while it rolls.
      var best = apartAt, which: Int?
      for m in known.indices where !taken[m] {
        var d = simd_distance_squared(inA, known[m].a)
        if b.kind != plane { d = min(d, simd_distance_squared(inB, known[m].b)) }
        if d < best || (known.count == 1 && count == 1 && a.kind < box) { best = d; which = m }
      }
      var push = R4.zero
      if let which {
        taken[which] = true
        numbers.known += 1
        push = known[which].point.push
        push.three -= N * dot(N, push.three)
      }
      func halves(_ v: R3) -> SIMD3<Float16> { SIMD3(Float16(v.x), Float16(v.y), Float16(v.z)) }
      let hereA = R4(ra + armA, gap), hereB = R4(rb + armB, fast)
      points.append(Point(push: push, ra: hereA, rb: hereB, a: halves(inA / reachA), b: halves(b.kind == plane ? .zero : inB / reachB)))
      numbers.deepest = max(numbers.deepest, -gap)
    }
    numbers.points += count

    let lines = count > firstRow ? 2 : 1, place = rows.count, friction = (state[2 * n + i].w * state[2 * n + j].w).squareRoot(), finest: Float = goes > 0 ? 4095 : 65535
    for k in 0..<lines {
      let number = UInt32(k == 0 ? i << 16 | j : j << 16 | i), colour = colours[k]
      if colour == Self.pale { fresh.append((place + k, Self.shuffle(number))) } else {
        for body in [ca, cb] where state[body].w > 0 { used[body] |= 1 << colour }
      }
      rows.append(Row(a: ca, b: cb, number: number, colour: colour, bounce: Float(UInt32(simd_clamp(bounce, 0, 1) * finest)) / finest, normal: R4(N, friction),
                      points: Array(k == 0 ? points[..<min(firstRow, count)] : points[firstRow...]), goes: goes,
                      stiffer: goes > 0 ? Int(simd_clamp(3 * log2(0.25 * Float(count)) + 0.5, 0, 15)) : 0))
    }
    if goes > 1 {
      rows[place].rolling = max(dims[4 * n + i].x, dims[4 * n + j].x) * (goes > 2 ? a.r * b.r / (a.r + b.r) : a.r)
      if let first = past.first, lastRows[first].goes > 1 { rows[place].twist = lastRows[first].twist }
    }
    places[key(found, other)] = place..<place + lines
  }
}
