import simd

/// Test builds can compare strategies without changing the scene or renderer settings.
@_spi(MeshletTesting) public enum MeshletBuilder: String, CaseIterable, Sendable {
  case source, morton, connected, shape
  static let production = Self.morton
}

/// The sorted IDs refer to triangles in one immutable source span. Only the local
/// index stream changes order. The acceleration structures retain their primitive IDs.
struct MeshletPartition {
  private let vertices: [StudioVertex]
  private let indices: [UInt32]
  private let inner: [UInt8]
  private let start: Int
  private let vertexBase: Int
  private let count: Int
  private var cursor = 0
  private let order: [UInt32]
  private var lookup: [UInt8]
  private(set) var scratchBytes: Int

  init(
    vertices: [StudioVertex], indices: [UInt32], start: Int, vertexBase: Int,
    builder: MeshletBuilder, inner: [UInt8] = []
  ) {
    self.vertices = vertices
    self.indices = indices
    self.inner = inner
    self.start = start
    self.vertexBase = vertexBase
    count = (indices.count - start) / 3
    let n = vertices.count - vertexBase
    lookup = Array(repeating: .max, count: n)
    order = builder == .source ? [] : Self.spatialOrder(vertices, indices, start, vertexBase)
    // Peak payload of the temporary arrays, excluding Swift allocator overhead.
    scratchBytes = n + (order.isEmpty ? 0 : count * 16 + 1024 * MemoryLayout<Int>.stride)
    shapeAware = builder == .shape
    if builder == .connected || shapeAware {
      head = Array(repeating: -1, count: n)
      next = Array(repeating: -1, count: 3 * count)
      state = Array(repeating: 0, count: count)
      frontier.reserveCapacity(frontierLimit)
      for corner in next.indices.reversed() {
        let slot = Int(indices[start + corner]) - vertexBase
        next[corner] = head[slot]
        head[slot] = Int32(corner)
      }
      scratchBytes = max(
        scratchBytes, 5 * n + 17 * count + frontierLimit * MemoryLayout<Candidate>.stride)
    }
  }

  private static func spread(_ x: UInt32) -> UInt32 {
    var v = (x | x << 16) & 0x0300_00ff
    v = (v | v << 8) & 0x0300_f00f
    v = (v | v << 4) & 0x030c_30c3
    return (v | v << 2) & 0x0924_9249
  }

  private static func spatialOrder(
    _ vertices: [StudioVertex], _ indices: [UInt32],
    _ start: Int, _ base: Int
  ) -> [UInt32] {
    var lo = SIMD4<Float>(repeating: .infinity)
    var hi = -lo
    for i in base..<vertices.count {
      lo = simd_min(lo, vertices[i].p)
      hi = simd_max(hi, vertices[i].p)
    }
    // Compute the normalization in Double, including for flat or very small axes.
    let origin = SIMD4<Double>(lo)
    let scale = 1023 / simd_max(SIMD4<Double>(hi) - origin, SIMD4<Double>(repeating: 1e-100))
    let count = (indices.count - start) / 3
    var pairs = [SIMD2<UInt32>]()
    pairs.reserveCapacity(count)
    for face in 0..<count {
      let j = start + face * 3
      let sum =
        SIMD4<Double>(vertices[Int(indices[j])].p) + SIMD4<Double>(vertices[Int(indices[j + 1])].p)
        + SIMD4<Double>(vertices[Int(indices[j + 2])].p)
      let coord = simd_clamp((sum / 3 - origin) * scale, .zero, SIMD4<Double>(repeating: 1023))
      let key =
        spread(UInt32(coord.x)) | spread(UInt32(coord.y)) << 1 | spread(UInt32(coord.z)) << 2
      pairs.append([key, UInt32(face)])
    }
    // Three stable 10-bit passes. Equal keys retain source order.
    var temp = Array(repeating: SIMD2<UInt32>.zero, count: count)
    for shift in [0, 10, 20] {
      var offsets = Array(repeating: 0, count: 1024)
      for item in pairs { offsets[Int((item.x >> shift) & 1023)] += 1 }
      var sum = 0
      for i in offsets.indices {
        let frequency = offsets[i]
        offsets[i] = sum
        sum += frequency
      }
      for item in pairs {
        let bucket = Int((item.x >> shift) & 1023)
        temp[offsets[bucket]] = item
        offsets[bucket] += 1
      }
      swap(&pairs, &temp)
    }
    return pairs.map { $0.y }
  }

  // Per-vertex linked lists avoid a hash table with three entries per triangle.
  // A frontier entry stores the opposite vertex, the only possible new vertex.
  private var head = [Int32]()
  private var next = [Int32]()
  private var state = [UInt8]()  // 0 unvisited, 1 in frontier, 2 emitted
  private let shapeAware: Bool
  private var frontierLimit: Int { shapeAware ? 48 : 32 }
  private struct Candidate {
    let face: Int
    let opposite: Int
    let normal: SIMD3<Float>
    let position: SIMD3<Float>
    let bend: Float
  }
  private var frontier = [Candidate]()
  private var nextSeed: Int?

  private func position(_ index: Int) -> SIMD3<Float> {
    let p = vertices[index].p
    return SIMD3(p.x, p.y, p.z)
  }

  // Use geometric normals derived from winding. Only the bounded frontier
  // caches normals, avoiding an extra SIMD3 per triangle on large imports.
  private func normal(_ face: Int) -> SIMD3<Float> {
    let i = start + 3 * face
    let a = position(Int(indices[i]))
    let b = position(Int(indices[i + 1]))
    let c = position(Int(indices[i + 2]))
    let n = cross(b - a, c - a)
    let d = length_squared(n)
    if d.isFinite && d > 1e-30 { return normalize(n) }
    // Underflow, overflow or zero area. A collapsed face has no preferred direction.
    let exact = cross(SIMD3<Double>(b) - SIMD3<Double>(a), SIMD3<Double>(c) - SIMD3<Double>(a))
    return length_squared(exact) > 0 ? SIMD3<Float>(normalize(exact)) : .zero
  }

  private mutating func discover(_ face: Int, from direction: SIMD3<Float>) {
    let base = start + 3 * face
    for edge in 0..<3 {
      let a = indices[base + edge]
      let b = indices[base + (edge + 1) % 3]
      if a == b { continue }
      var link = head[Int(a) - vertexBase]
      // Bound the work even for high-valence vertices and non-manifold input.
      for _ in 0..<32 {
        if link < 0 || frontier.count == frontierLimit { break }
        let corner = Int(link)
        link = next[corner]
        let other = corner / 3
        if state[other] != 0 { continue }
        let j = start + other * 3
        let u = indices[j + (corner + 1) % 3]
        let v = indices[j + (corner + 2) % 3]
        if u == b || v == b {
          let opposite = Int(u == b ? v : u)
          let n = shapeAware ? normal(other) : .zero
          frontier.append(
            Candidate(
              face: other, opposite: opposite, normal: n,
              position: position(opposite), bend: 1 - dot(direction, n)))
          state[other] = 1
        }
      }
    }
  }

  private mutating func grow(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, full: Bool) -> Candidate? {
    var best = -1
    var score = Float.infinity
    for i in frontier.indices {
      let entry = frontier[i]
      let reused = lookup[entry.opposite - vertexBase] != .max
      if full && !reused { continue }
      let v = entry.position
      let extent = simd_max(hi, v) - simd_min(lo, v)
      let candidate = reused ? -1 : length_squared(extent)
      if best < 0 || candidate < score || (candidate == score && entry.face < frontier[best].face) {
        best = i
        score = candidate
      }
    }
    guard best >= 0 else { return nil }
    frontier.swapAt(best, frontier.count - 1)
    return frontier.removeLast()
  }

  // Prefer compact patches and faces that continue both the local slope and
  // the average direction. The spatial cost is relative to the meshlet size.
  private mutating func growShape(
    _ lo: SIMD3<Float>, _ hi: SIMD3<Float>, axis: SIMD3<Float>, center: SIMD3<Float>, used: Int
  ) -> Candidate? {
    let mean = length_squared(axis) > 0 ? normalize(axis) : .zero
    let inverseExtent = 1 / max(length_squared(hi - lo), 1e-25)
    var best = -1
    var score = Float.infinity
    for i in frontier.indices {
      let entry = frontier[i]
      let reused = lookup[entry.opposite - vertexBase] != .max
      if used == 64 && !reused { continue }
      // Allow small patches to fill across a crease. After 18 vertices,
      // stop growth across bends steeper than 45 degrees.
      if used > 18 && entry.bend > 1 - Float(0.5).squareRoot() { continue }
      let extent = simd_max(hi, entry.position) - simd_min(lo, entry.position)
      let radius = length_squared(entry.position - center)
      let spatial = (length_squared(extent) + radius * 0.55) * inverseExtent
      let spread = 1 - dot(mean, entry.normal)
      let candidate = spatial + spread * 0.42 + (entry.bend * 1.3) * 0.55 - (reused ? 0.94 : 0)
      if candidate < score {
        best = i
        score = candidate
      }
    }
    guard best >= 0 else { return nil }
    frontier.swapAt(best, frontier.count - 1)
    return frontier.removeLast()
  }

  // Start the next patch on the least connected part of the remaining rim,
  // so that thin slivers are less likely to end up in their own tiny group.
  private func rimSeed(center: SIMD3<Float>, extent: SIMD3<Float>) -> Int? {
    var result: Int?
    var best = Float.infinity
    let scale = max(1e-24, length_squared(extent))
    for entry in frontier {
      let j = start + 3 * entry.face
      var available = 0
      for corner in j..<(j + 3) {
        var link = head[Int(indices[corner]) - vertexBase]
        for _ in 0..<64 {
          if link < 0 { break }
          let i = Int(link)
          if state[i / 3] != 2 { available += 1 }
          link = next[i]
        }
      }
      let score = Float(available) + length_squared(entry.position - center) / scale
      if score < best {
        best = score
        result = entry.face
      }
    }
    return result
  }

  var hasNext: Bool { cursor < count }

  private func seed() -> Int { order.isEmpty ? cursor : Int(order[cursor]) }

  private func missing(_ face: Int) -> Int {
    let i = start + face * 3
    let a = indices[i]
    let b = indices[i + 1]
    let c = indices[i + 2]
    var result = lookup[Int(a) - vertexBase] == .max ? 1 : 0
    if b != a && lookup[Int(b) - vertexBase] == .max { result += 1 }
    if c != a && c != b && lookup[Int(c) - vertexBase] == .max { result += 1 }
    return result
  }

  mutating func emit(
    remap: inout [UInt32], local: inout [UInt8], ids: inout [UInt32],
    trackIDs: Bool
  ) -> SIMD4<Float> {
    let offset = remap.count
    var lo = SIMD3<Float>(repeating: .infinity)
    var hi = -lo
    var face = nextSeed ?? seed()
    nextSeed = nil
    var direction = shapeAware ? normal(face) : .zero
    var axis = SIMD3<Float>.zero
    var sum = SIMD3<Float>.zero
    for step in 0..<126 {
      if remap.count - offset + missing(face) > 64 { break }
      let i = start + face * 3
      if trackIDs { ids.append(UInt32(i / 3)) }
      let sides = inner.isEmpty ? 0 : inner[face]
      for j in i..<(i + 3) {
        let index = indices[j]
        let slot = Int(index) - vertexBase
        if lookup[slot] == .max {
          lookup[slot] = UInt8(remap.count - offset)
          remap.append(index)
          let v = position(Int(index))
          if shapeAware { sum += v }
          lo = simd_min(lo, v)
          hi = simd_max(hi, v)
        }
        // A slot takes six bits. The seventh says that the side from here to the next corner is inner.
        local.append(lookup[slot] | (sides >> UInt8(j - i) & 1) << 6)
      }
      if state.isEmpty {
        cursor += 1
        if !hasNext { break }
        face = seed()
      } else {
        state[face] = 2
        if step == 125 { break }
        discover(face, from: direction)
        let used = remap.count - offset
        let neighbor: Candidate?
        if shapeAware {
          axis += direction
          neighbor = growShape(lo, hi, axis: axis, center: sum / Float(used), used: used)
        } else {
          neighbor = grow(lo, hi, full: used == 64)
        }
        guard let neighbor else { break }
        face = neighbor.face
        direction = neighbor.normal
      }
    }
    if !state.isEmpty {
      if shapeAware {
        nextSeed = rimSeed(center: sum / Float(remap.count - offset), extent: hi - lo)
      }
      for candidate in frontier { state[candidate.face] = 0 }
      frontier.removeAll(keepingCapacity: true)
      while hasNext && state[seed()] == 2 { cursor += 1 }
    }
    for i in offset..<remap.count { lookup[Int(remap[i]) - vertexBase] = .max }
    if shapeAware {
      // Measure from the rounded center. Far from the origin, half the diagonal
      // can underestimate the reach by a full Float step. Double also avoids
      // overflow or underflow when squaring large or tiny coordinates.
      let middle = SIMD3<Float>((SIMD3<Double>(lo) + SIMD3<Double>(hi)) * 0.5)
      let reach = simd_max(
        SIMD3<Double>(hi) - SIMD3<Double>(middle),
        SIMD3<Double>(middle) - SIMD3<Double>(lo))
      let size = length(reach)
      let radius = Float(size)
      return SIMD4(middle, Double(radius) < size ? radius.nextUp : radius)
    }
    return SIMD4((lo + hi) * 0.5, length(hi - lo) * 0.5)
  }
}
