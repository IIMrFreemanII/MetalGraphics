import Dispatch
import simd

/// How a surface goes that bends at every point: for each of them a matrix that takes what is drawn there along, and turns and stretches it as the surface around it has turned and is stretched, so that
/// light falls on folds as it should. What is not at the point but near it goes where the plane has it that lies on the surface there.
public struct SurfaceWays: Sendable {
  /// The points as they were, and what undoes the way in which the surface lay at each: nothing but zeros where it lay in no way, all of its neighbours in one line.
  private let points: [SIMD3<Float>], undo: [simd_float3x3]
  /// Where the middle of those around each point was, from there.
  private let middles: [SIMD3<Float>]
  /// The points that each hangs together with, and how much the way to each of them counts for two ways along the surface. At a rim the two along it come first, and `middles` is of them alone.
  private let starts: [Int32], others: [Int32], shares: [SIMD2<Float>], isRim: [Bool]
  public var count: Int { points.count }

  public init(_ points: [SIMD3<Float>], _ triangles: [SIMD3<UInt32>]) {
    let n = points.count
    var starts = [Int32](repeating: 0, count: n + 1), normals = [SIMD3<Float>](repeating: .zero, count: n)
    for t in triangles {
      let (a, b, c) = (Int(t.x), Int(t.y), Int(t.z)), up = cross(points[b] - points[a], points[c] - points[a])
      for i in [a, b, c] {
        starts[i + 1] += 2
        normals[i] += up
      }
    }
    for i in 0..<n { starts[i + 1] += starts[i] }
    var all = [Int32](repeating: 0, count: Int(starts[n])), next = starts
    for t in triangles {
      for (i, a, b) in [(t.x, t.y, t.z), (t.y, t.z, t.x), (t.z, t.x, t.y)] {
        all[Int(next[Int(i)])] = Int32(a)
        all[Int(next[Int(i)]) + 1] = Int32(b)
        next[Int(i)] += 2
      }
    }
    var others = [Int32](), shares = [SIMD2<Float>](), ends = [Int32(0)], isRim = [Bool](repeating: false, count: n)
    others.reserveCapacity(all.count / 2 + n)
    shares.reserveCapacity(all.count / 2 + n)
    var rim = [Int32](), inside = [Int32](), ways = [SIMD2<Float>]()
    for i in 0..<n {
      let mine = all[Int(starts[i])..<Int(starts[i + 1])].sorted(), size = length(normals[i]), up = size > 0 ? normals[i] / size : [0, 1, 0]
      rim.removeAll(keepingCapacity: true)
      inside.removeAll(keepingCapacity: true)
      // One for each triangle at the side to it: a side of the rim has one.
      for (k, j) in mine.enumerated() where k == 0 || mine[k - 1] != j { if k + 1 < mine.count, mine[k + 1] == j { inside.append(j) } else { rim.append(j) } }
      isRim[i] = rim.count == 2
      let near = rim + inside, first = others.count
      var one = cross(up, abs(up.x) < 0.7 ? [1, 0, 0] : [0, 1, 0])
      if isRim[i] {
        let along = points[Int(rim[1])] - points[Int(rim[0])], flat = along - up * dot(up, along)
        if length_squared(flat) > 1e-6 * length_squared(along) { one = flat }
      }
      one = normalize(one)
      let two = cross(up, one)
      ways.removeAll(keepingCapacity: true)
      for j in near {
        let d = points[Int(j)] - points[i]
        ways.append([dot(d, one), dot(d, two)])
      }
      others += near
      shares += repeatElement(.zero, count: near.count)
      ends.append(Int32(others.count))
      // Neighbours in one line do not say how it turns.
      guard size > 0, let by = Self.leaning(on: ways, isRim[i]) ?? Self.leaning(on: ways, false) else { continue }
      for k in near.indices { shares[first + k] = by[k] }
    }
    (self.points, self.starts, self.others, self.shares, self.isRim) = (points, ends, others, shares, isRim)
    let lay = (0..<n).map { i in Self.lies(i, points, ends, others, shares, isRim[i]) }
    undo = lay.map { length_squared($0.along.columns.0) > 0 ? $0.along.inverse : simd_float3x3(0) }
    middles = lay.map(\.middle)
  }

  /// How much each of these ways to a neighbour counts for the two along the surface, so that a plane comes nearest to all of them: near ones as much as far ones. At a rim there are none across from
  /// each other but the two along it, so how it bends along that is found too, else the plane would lean by that.
  private static func leaning(on ways: [SIMD2<Float>], _ bends: Bool) -> [SIMD2<Float>]? {
    guard ways.count > (bends ? 2 : 1) else { return nil }
    let long = ways.map(length).max() ?? 0
    guard long > 0 else { return nil }
    var sums = simd_float3x3(0)
    let rows = ways.map { way in
      let w = way / long, row = SIMD3(w.x, w.y, bends ? w.x * w.x : 0), by = 1 / max(length_squared(w), .leastNormalMagnitude)
      for k in 0..<3 { sums[k] += row * (row[k] * by) }
      return row * by
    }
    if !bends { sums[2][2] = 1 }
    guard sums.determinant > 1e-6 else { return nil }
    let undone = sums.inverse
    return rows.map { let r = undone * $0; return SIMD2(r.x, r.y) / long }
  }

  /// How the surface lies at a point: where its two ways along it go now, and the one out of it, of length 1. And the middle of those around, from here, at a rim of the two along it.
  private static func lies(_ i: Int, _ x: [SIMD3<Float>], _ starts: [Int32], _ others: [Int32], _ shares: [SIMD2<Float>], _ isRim: Bool) -> (along: simd_float3x3, middle: SIMD3<Float>) {
    var one = SIMD3<Float>.zero, two = one, sum = one
    let here = x[i], first = Int(starts[i]), end = Int(starts[i + 1]), last = isRim ? first + 2 : end
    for k in first..<end {
      let d = x[Int(others[k])] - here, by = shares[k]
      one += d * by.x
      two += d * by.y
      if k < last { sum += d }
    }
    var up = cross(one, two), size = length(up)
    if !(size > 1e-6 * (length_squared(one) + length_squared(two))) {
      // Folded into a line: any way out of that.
      let line = length_squared(one) > length_squared(two) ? one : two, long = length(line)
      up = long > 0 ? cross(line, abs(line.x) < 0.7 * long ? [1, 0, 0] : [0, 1, 0]) : [0, 1, 0]
      size = length(up)
    }
    return (simd_float3x3(one, two, size > 0 ? up / size : [0, 1, 0]), sum / Float(max(last - first, 1)))
  }

  /// How the surface lies at a point that lies on something, or beside one that does. There it goes along what it lies on. Beside that its plane passes no lower than the straight way to such a point.
  private func held(_ i: Int, _ at: [SIMD3<Float>], _ on: [SIMD4<Float>], _ along: simd_float3x3) -> simd_float3x3 {
    var one = along.columns.0, two = along.columns.1, isHeld = false
    let own = on[i], way = SIMD3(own.x, own.y, own.z)
    if own.w > 0 {
      one -= way * (dot(one, way) * own.w)
      two -= way * (dot(two, way) * own.w)
      isHeld = true
    }
    if own.w < 1 {
      for k in Int(starts[i])..<Int(starts[i + 1]) {
        let j = Int(others[k]), lie = on[j]
        guard lie.w > 0 else { continue }
        let way = SIMD3(lie.x, lie.y, lie.z), r = undo[i] * (points[j] - points[i]), flat = r.x * r.x + r.y * r.y
        let low = dot(one * r.x + two * r.y + along.columns.2 * r.z - (at[j] - at[i]), way)
        guard low < 0, flat > 0 else { continue }
        let by = way * (-low * lie.w * (1 - own.w) / flat)
        one += by * r.x
        two += by * r.y
        isHeld = true
      }
    }
    let up = cross(one, two), size = length(up)
    return isHeld && size > 1e-6 * (length_squared(one) + length_squared(two)) ? simd_float3x3(one, two, up / size) : along
  }

  /// The matrix of each point, when they are at `now` in the world. All else is in the space of an object, which stands at `place` with `turn` and `scale`, and which is as large along each axis: it
  /// may be a mirror, but no stretch. The last number of each matrix is 0 and not 1: joints have there how much they swell their points. Those of its three other columns are how far the middle of
  /// the points around lies off the plane, for what is drawn between them (`FinerSurface.bulges`).
  ///
  /// `lying` tells for each point what it lies on, if known: the way out of that in the world, and how near it is, from 0 to 1. The surface lies along that there, so that what is drawn between the points
  /// does not swing past them into what holds them off.
  public func joints(_ now: [SIMD3<Float>], lying: [SIMD4<Float>] = [], from place: SIMD3<Float>, _ turn: simd_quatf, _ scale: SIMD3<Float>) -> [simd_float4x4] {
    precondition(now.count == count && (lying.isEmpty || lying.count == count))
    let back = simd_float3x3(turn.inverse), size = 1 / scale, at = now.map { back * ($0 - place) * size }, on = lying.contains { $0.w > 0 } ? lying.map { lie -> SIMD4<Float> in
      let way = back * SIMD3(lie.x, lie.y, lie.z) * scale
      return lie.w > 0 ? SIMD4(way / length(way), lie.w) : .zero
    } : []
    return [simd_float4x4](unsafeUninitializedCapacity: count) { made, many in
      many = count
      nonisolated(unsafe) let made = made
      let each = 4096, parts = (count + each - 1) / each
      @Sendable func work(_ part: Int) {
        for i in part * each..<min(count, (part + 1) * each) {
          var now = Self.lies(i, at, starts, others, shares, isRim[i])
          let lay = undo[i], isKnown = length_squared(lay.columns.2) > 0
          if isKnown, !on.isEmpty { now.along = held(i, at, on, now.along) }
          let m = isKnown ? now.along * lay : matrix_identity_float3x3
          var off = now.middle - m * middles[i]
          if !on.isEmpty {
            for p in [on[i]] + others[Int(starts[i])..<Int(starts[i + 1])].map({ on[Int($0)] }) where p.w > 0 {
              let way = SIMD3(p.x, p.y, p.z)
              off -= way * (min(0, dot(off, way)) * p.w)
            }
          }
          made.initializeElement(at: i, to: simd_float4x4(SIMD4(m.columns.0, off.x), SIMD4(m.columns.1, off.y), SIMD4(m.columns.2, off.z), SIMD4(at[i] - m * points[i], 0)))
        }
      }
      if parts < 3 { for part in 0..<parts { work(part) } } else { DispatchQueue.concurrentPerform(iterations: parts, execute: work) }
    }
  }
}
