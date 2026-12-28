import simd

extension SolidField {
  /// The water that this thing can hold, as a form around the same middle: up to `level` of the depth of each of its hollows, with 1 for up to the brim. `up` is the way up along its own
  /// axes, so that a glass that leans holds less. Nil for what holds nothing, as a glass upside down.
  public func held(level: Float = 1, up: SIMD3<Float> = [0, 1, 0]) -> SolidField? {
    guard level > 0 else { return nil }
    let n = count, all = n.x * n.y * n.z, up = simd_normalize(up), step = SIMD3(1, n.x, n.x * n.y), cell = cell
    func spot(_ i: Int) -> SIMD3<Int> { [i % n.x, i / n.x % n.y, i / step.z] }
    // Heights are in cells. What lies on something solid begins there and not at the middle of its cell.
    func height(_ p: SIMD3<Int>) -> Float { simd_dot(SIMD3<Float>(p), up) }
    func foot(_ i: Int, _ h: Float) -> Float { h - min(1, distances[i] / cell) }
    func around(_ i: Int, _ body: (Int) -> Void) {
      let p = spot(i)
      for a in 0..<3 {
        if p[a] > 0 { body(i - step[a]) }
        if p[a] < n[a] - 1 { body(i + step[a]) }
      }
    }

    // How high water at each place would have to rise until it runs out, found from the outside inwards by the lowest ways first.
    let ends = (0..<8).map { height(SIMD3($0 & 1, $0 >> 1 & 1, $0 >> 2) &* (n &- 1)) }, low = ends.min()! - 1, fine: Float = 8
    var rises = [Float](repeating: .infinity, count: all), waiting = [[Int32]](repeating: [], count: Int((ends.max()! - low + 1) * fine) + 1)
    func reach(_ i: Int, from: Float) {
      guard distances[i] > 0, rises[i] == .infinity else { return }
      rises[i] = max(from, foot(i, height(spot(i))))
      waiting[Int((rises[i] - low) * fine)].append(Int32(i))
    }
    for z in 0..<n.z { for y in 0..<n.y {
      let rim = z == 0 || y == 0 || z == n.z - 1 || y == n.y - 1
      for x in rim ? Array(0..<n.x) : [0, n.x - 1] { reach(index(x, y, z), from: -.infinity) }
    } }
    for level in waiting.indices {
      var next = 0
      while next < waiting[level].count {
        let i = Int(waiting[level][next])
        next += 1
        around(i) { reach($0, from: rises[i]) }
      }
      waiting[level] = []
    }

    // Each hollow on its own.
    var top = [Float](repeating: -.infinity, count: all), seen = [Bool](repeating: false, count: all)
    for first in 0..<all where !seen[first] && distances[first] > 0 && rises[first] > height(spot(first)) {
      var pool = [first], next = 0, bottom = Float.infinity, brim = Float.infinity
      seen[first] = true
      while next < pool.count {
        let i = pool[next], h = height(spot(i))
        next += 1
        (bottom, brim) = (min(bottom, foot(i, h)), min(brim, rises[i]))
        around(i) { j in
          guard !seen[j], distances[j] > 0, rises[j] > height(spot(j)) else { return }
          seen[j] = true
          pool.append(j)
        }
      }
      // One that is closed all around is full where its top is.
      if brim == .infinity { brim = pool.reduce(-.infinity) { max($0, height(spot($1)) + min(1, distances[$1] / cell)) } }
      // Roughness is no hollow.
      guard brim - bottom > 1.5 else { continue }
      let surface = bottom + simd_clamp(level, 0, 1) * (brim - bottom)
      for i in pool { top[i] = surface }
    }

    // Below 0 where the water is, and in the solid cells next to it, so that it reaches the walls. Those cut it.
    var least = n, most = SIMD3<Int>.zero, values = [Float](repeating: 3, count: all), far: Float = 0, covered: Float = 0
    // The part of a place's own cell that is under the surface and not in anything solid.
    func part(_ j: Int, _ h: Float, _ surface: Float) -> Float { simd_clamp(surface - h + 0.5, 0, 1) * simd_clamp(distances[j] / cell + 0.5, 0, 1) }
    for i in 0..<all where top[i] > -.infinity {
      let p = spot(i)
      values[i] = simd_clamp(height(p) - top[i], -1, 3)
      covered += part(i, height(p), top[i])
      guard values[i] < 1 else { continue }
      (least, most) = (simd_min(least, p), simd_max(most, p))
      let a = simd_max(p &- 1, .zero), b = simd_min(p &+ 1, n &- 1)
      for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x {
        let j = index(x, y, z)
        guard distances[j] <= 0 else { continue }
        if !seen[j] { covered += part(j, height([x, y, z]), top[i]) }
        seen[j] = true
        values[j] = min(values[j], simd_clamp(height([x, y, z]) - top[i], max(-1, distances[j] / cell - 0.01), 3))
      } } }
    }
    guard covered > 1 else { return nil }
    least = simd_max(least &- 2, .zero)
    most = simd_min(most &+ 2, n &- 1)
    let size = most &- least &+ 1
    var kept = [Float]()
    kept.reserveCapacity(size.x * size.y * size.z)
    for z in least.z...most.z { for y in least.y...most.y { for x in least.x...most.x {
      let v = values[index(x, y, z)]
      if v < 0 { far = max(far, simd_length(place(x, y, z))) }
      kept.append(v * cell)
    } } }
    return SolidField(origin: place(least.x, least.y, least.z), cell: cell, count: size, distances: kept, volume: covered * cell * cell * cell, reach: far + cell)
  }
}
