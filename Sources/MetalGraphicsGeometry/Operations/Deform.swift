import simd

extension SIMD3<Float> {
  /// Turned about an axis, right-handed, given the cosine and sine of the angle.
  func turned(_ axis: Int, _ c: Float, _ s: Float) -> SIMD3<Float> {
    let e1 = (axis + 1) % 3, e2 = (axis + 2) % 3
    var out = self
    out[e1] = c * self[e1] - s * self[e2]
    out[e2] = s * self[e1] + c * self[e2]
    return out
  }
}

extension PolyMesh {
  /// Changes the directions that points, faces and corners carry. `change` gets the domain and the row.
  mutating func changeDirections(_ change: (PolyDomain, Int, SIMD3<Float>) -> SIMD3<Float>) {
    for (name, column) in columns where column.kind == .vector && column.domain != .edge {
      var values = column.values
      for i in 0..<column.count {
        let v = change(column.domain, i, [values[3 * i], values[3 * i + 1], values[3 * i + 2]])
        (values[3 * i], values[3 * i + 1], values[3 * i + 2]) = (v.x, v.y, v.z)
      }
      columns[name]!.values = values
    }
  }

  /// The way out of the surface at each point, larger faces counting more; zero where there is none.
  func pointNormals() -> [SIMD3<Float>] {
    var sum = [SIMD3<Float>](repeating: .zero, count: pointCount)
    for f in 0..<faceCount {
      let area = areaVector(f)
      for c in face(f) { sum[Int(corners[c])] += area }
    }
    return sum.map { let l = simd_length($0); return l > 0 ? $0 / l : .zero }
  }

  /// The box round the points that are picked fully, whatever a mask says; nil if there are none.
  private func fullBounds(_ x: OperationInput) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
    let weights = x.pickWeights()
    var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
    for i in positions.indices where (weights?[i] ?? 1) >= 1 {
      lo = simd_min(lo, positions[i])
      hi = simd_max(hi, positions[i])
    }
    return lo.x <= hi.x ? (lo, hi) : nil
  }

  func transformed(_ x: OperationInput) throws -> PolyMesh {
    let move = x.vector("move"), turn = x.vector("turn") * (.pi / 180), scale = x.vector("scale"), pivot = x.vector("pivot")
    guard scale.x != 0, scale.y != 0, scale.z != 0 else { throw GeometryFault("Scale cannot be 0.") }
    func turned(_ v: SIMD3<Float>, _ w: Float) -> SIMD3<Float> {
      var v = v
      for axis in 0..<3 where turn[axis] != 0 { v = v.turned(axis, cos(turn[axis] * w), sin(turn[axis] * w)) }
      return v
    }
    var out = x.turning { _, p, w in
      turned((p - pivot) * (SIMD3<Float>(repeating: 1) + (scale - 1) * w), w) + pivot + move * w
    }
    guard x.picks["only"] == nil, x.masks["mask"] == nil else { return out }
    let sign = SIMD3<Float>(scale.x < 0 ? -1 : 1, scale.y < 0 ? -1 : 1, scale.z < 0 ? -1 : 1)
    out.changeDirections { _, _, v in turned(v * sign, 1) }
    // A mirrored shape would have its inside out.
    return sign.x * sign.y * sign.z < 0 ? out.flipped() : out
  }

  func twisted(_ x: OperationInput) throws -> PolyMesh {
    let axis = x.axis(), angle = x.radians("angle"), center = x.vector("center")
    guard let box = fullBounds(x), box.max[axis] > box.min[axis] else { return self }
    let lo = box.min[axis], length = box.max[axis] - lo
    return x.turning { _, p, w in
      let t = simd_clamp((p[axis] - lo) / length, 0, 1), a = angle * t * w
      var q = (p - center).turned(axis, cos(a), sin(a)) + center
      q[axis] = p[axis]
      return q
    }
  }

  func bent(_ x: OperationInput) throws -> PolyMesh {
    let axis = x.axis(), angle = x.radians("angle"), toward = x.radians("toward")
    guard abs(angle) >= 1e-6, let box = fullBounds(x), box.max[axis] > box.min[axis] else { return self }
    let lo = box.min[axis], length = box.max[axis] - lo, radius = length / angle
    var way = SIMD3<Float>.zero
    way[(axis + 1) % 3] = cos(toward)
    way[(axis + 2) % 3] = sin(toward)
    let middle = simd_dot((box.min + box.max) / 2, way)
    return x.moving { _, p in
      let s = p[axis] - lo, on = simd_clamp(s, 0, length), rest = s - on
      let u = simd_dot(p, way) - middle, a = on / radius
      let new = radius - cos(a) * (radius - u) + sin(a) * rest
      var q = p + way * (new - u)
      q[axis] = lo + sin(a) * (radius - u) + cos(a) * rest
      return q
    }
  }

  func tapered(_ x: OperationInput) throws -> PolyMesh {
    let axis = x.axis(), scale = x.float("scale"), curve = x.float("curve")
    guard let box = fullBounds(x), box.max[axis] > box.min[axis] else { return self }
    let lo = box.min[axis], length = box.max[axis] - lo, middle = (box.min + box.max) / 2
    return x.moving { _, p in
      let t = simd_clamp((p[axis] - lo) / length, 0, 1)
      let k = max(0, 1 + (scale - 1) * t + curve * 2 * t * (1 - t))
      var q = middle + (p - middle) * k
      q[axis] = p[axis]
      return q
    }
  }

  func inLattice(_ x: OperationInput) throws -> PolyMesh {
    guard case .numbers(let numbers) = x.node.value("corners"), numbers.count == 24, numbers.contains(where: { $0 != 0 }) else { return self }
    let moves = stride(from: 0, to: 24, by: 3).map { i -> SIMD3<Float> in [Float(numbers[i]), Float(numbers[i + 1]), Float(numbers[i + 2])] }
    let box = bounds, size = box.max - box.min
    return x.moving { _, p in
      var at = SIMD3<Float>.zero
      for k in 0..<3 where size[k] > 0 { at[k] = (p[k] - box.min[k]) / size[k] }
      var move = SIMD3<Float>.zero
      for i in 0..<8 {
        let part = (i & 1 == 0 ? 1 - at.x : at.x) * (i & 2 == 0 ? 1 - at.y : at.y) * (i & 4 == 0 ? 1 - at.z : at.z)
        move += moves[i] * part
      }
      return p + move
    }
  }

  func roughened(_ x: OperationInput) throws -> PolyMesh {
    let height = x.float("height"), size = x.double("size"), detail = x.int("detail"), all = x.text("along") == "all"
    guard height != 0 else { return self }
    let seed = UInt64(max(0, x.int("seed")))
    let seeds = (0..<3).map { PolyID.spread(seed &* 3 &+ UInt64($0)) }
    /// Octaves, each half the height and size of the one before; within ±1.
    func noise(_ p: SIMD3<Double>, _ seed: UInt64) -> Float {
      var sum = 0.0, heights = 0.0, part = 1.0, scale = 1.0
      for _ in 0..<detail {
        sum += part * Self.gradientNoise(p * scale, seed)
        heights += part
        part /= 2
        scale *= 2
      }
      return Float(sum / max(heights, 1))
    }
    let normals = all ? [] : pointNormals(), weights = x.weights()
    // The noise is 0 at whole numbers, where the points of simple shapes lie: every seed looks at a place of its own.
    let off = SIMD3<Double>((0..<3).map { 0.2 + 0.6 * Double(PolyID.spread(seeds[$0]) >> 11) / Double(1 << 53) })
    var moves = [SIMD3<Float>](repeating: .zero, count: pointCount)
    for i in positions.indices where (weights?[i] ?? 1) > 0 {
      if i % 4096 == 0 { try x.goOn() }
      let p = SIMD3<Double>(positions[i]) / size + off
      moves[i] = (all ? SIMD3(noise(p, seeds[0]), noise(p, seeds[1]), noise(p, seeds[2])) : normals[i] * noise(p, seeds[0])) * height
    }
    return x.moving { i, p in p + moves[i] }
  }

  /// Perlin's noise, within ±1.
  static func gradientNoise(_ p: SIMD3<Double>, _ seed: UInt64) -> Double {
    let floor = p.rounded(.down), f = p - floor
    let cell = SIMD3<Int64>(Int64(floor.x), Int64(floor.y), Int64(floor.z))
    func corner(_ x: Int64, _ y: Int64, _ z: Int64) -> Double {
      var h = PolyID.spread(seed ^ UInt64(bitPattern: cell.x &+ x))
      h = PolyID.spread(h ^ UInt64(bitPattern: cell.y &+ y))
      h = PolyID.spread(h ^ UInt64(bitPattern: cell.z &+ z))
      let d = f - SIMD3(Double(x), Double(y), Double(z)), n = h & 15
      // The twelve ways to the middles of a cube's edges, four of them twice.
      let u = n < 8 ? d.x : d.y, v = n < 4 ? d.y : n == 12 || n == 14 ? d.x : d.z
      return (n & 1 == 0 ? u : -u) + (n & 2 == 0 ? v : -v)
    }
    let t = f * f * f * (f * (f * 6 - 15) + 10)
    func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    let value = mix(mix(mix(corner(0, 0, 0), corner(1, 0, 0), t.x), mix(corner(0, 1, 0), corner(1, 1, 0), t.x), t.y),
                    mix(mix(corner(0, 0, 1), corner(1, 0, 1), t.x), mix(corner(0, 1, 1), corner(1, 1, 1), t.x), t.y), t.z)
    return min(1, max(-1, value))
  }
}
