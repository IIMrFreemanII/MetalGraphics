import simd

extension PolyMesh {
  /// Cuts the surface into pieces that are about flat, lays each flat at its true size and packs them into the picture.
  func unwrapped(_ x: OperationInput) throws -> PolyMesh {
    guard !isEmpty else { return self }
    let limit = cos(x.radians("angle")) - 1e-6, topology = PolyTopology(self)
    let normals = (0..<faceCount).map { f -> SIMD3<Float> in
      let area = areaVector(f), length = simd_length(area)
      return length > 1e-12 ? area / length : .zero
    }
    var piece = [Int](repeating: -1, count: faceCount), pieces = [[Int]](), ways = [SIMD3<Float>]()
    // Faces without area begin a piece only when nobody took them.
    for flat in [false, true] {
      for start in 0..<faceCount where piece[start] < 0 && (normals[start] == .zero) == flat {
        try x.goOn()
        let number = pieces.count, way = flat ? [0, 1, 0] : normals[start]
        var faces = [start], at = 0
        piece[start] = number
        while at < faces.count {
          for c in face(faces[at]) where topology.twin[c] >= 0 {
            let other = Int(topology.faceOf[Int(topology.twin[c])])
            guard piece[other] < 0, normals[other] == .zero || simd_dot(normals[other], way) >= limit else { continue }
            piece[other] = number
            faces.append(other)
          }
          at += 1
        }
        pieces.append(faces)
        ways.append(way)
      }
    }

    var local = [SIMD2<Double>](repeating: .zero, count: corners.count), sizes = [SIMD2<Double>]()
    for (number, faces) in pieces.enumerated() {
      if number % 256 == 0 { try x.goOn() }
      // Two ways across the piece, the second a quarter turn from the first as seen from outside.
      let way = SIMD3<Double>(ways[number])
      let side: SIMD3<Double> = abs(way.x) < 0.9 ? [1, 0, 0] : [0, 1, 0]
      let across = simd_normalize(side - way * simd_dot(side, way)), up = simd_cross(way, across)
      for f in faces {
        for c in face(f) {
          let p = SIMD3<Double>(positions[Int(corners[c])])
          local[c] = [simd_dot(p, across), simd_dot(p, up)]
        }
      }
      var longest = 0.0, along = SIMD2<Double>(1, 0)
      for f in faces {
        for c in face(f) where topology.twin[c] < 0 || piece[Int(topology.faceOf[Int(topology.twin[c])])] != number {
          let edge = local[Int(topology.next[c])] - local[c], length = simd_length(edge)
          if length > longest * (1 + 1e-6) { (longest, along) = (length, edge / length) }
        }
      }
      var low = SIMD2<Double>(repeating: .infinity), high = -low
      for f in faces {
        for c in face(f) {
          let p = local[c]
          local[c] = [p.x * along.x + p.y * along.y, p.y * along.x - p.x * along.y]
          low = simd_min(low, local[c])
          high = simd_max(high, local[c])
        }
      }
      for f in faces { for c in face(f) { local[c] -= low } }
      sizes.append(high - low)
    }

    let (places, side) = try Self.packed(sizes, padding: x.double("padding"), x.goOn)
    var uv = [Float](repeating: 0, count: corners.count * 2)
    if side > 0 {
      for f in 0..<faceCount {
        for c in face(f) {
          let p = (places[piece[f]] + local[c]) / side
          uv[2 * c] = Float(min(1, max(0, p.x)))
          uv[2 * c + 1] = Float(min(1, max(0, p.y)))
        }
      }
    }
    var out = self
    out.columns[Self.uv] = PolyColumn(.corner, .pair, uv)
    return out
  }

  /// Boxes on shelves, `padding` of the side of the square apart and from its border: where each goes, and the side.
  private static func packed(_ sizes: [SIMD2<Double>], padding: Double, _ goOn: () throws -> Void) throws -> ([SIMD2<Double>], Double) {
    // The first of equals is the first face.
    let order = sizes.indices.sorted { a, b in
      (sizes[b].y, sizes[b].x, a) < (sizes[a].y, sizes[a].x, b)
    }
    func shelves(_ width: Double, _ pad: Double) -> (places: [SIMD2<Double>], side: Double) {
      var places = [SIMD2<Double>](repeating: .zero, count: sizes.count)
      var x = pad, y = pad, tall = 0.0, wide = 0.0
      for i in order {
        let size = sizes[i]
        // A hair over, so that rounding does not push the last one of a row down.
        if x > pad, x + size.x + pad > width * (1 + 1e-9) {
          y += tall + pad
          (x, tall) = (pad, 0)
        }
        places[i] = [x, y]
        x += size.x + pad
        tall = max(tall, size.y)
        wide = max(wide, x)
      }
      return (places, max(wide, y + tall + pad))
    }
    func best(_ pad: Double) throws -> (places: [SIMD2<Double>], side: Double) {
      var widest = 0.0, area = 0.0
      for size in sizes {
        widest = max(widest, size.x + 2 * pad)
        area += (size.x + pad) * (size.y + pad)
      }
      var found: (places: [SIMD2<Double>], side: Double)?
      for k in 0..<16 {
        try goOn()
        let next = shelves(max(widest, area.squareRoot() * (0.8 + 0.08 * Double(k)) + pad), pad)
        if next.side < found?.side ?? .infinity { found = next }
      }
      return found!
    }
    var side = try best(0).side
    for _ in 0..<40 {
      let next = try best(padding * side)
      // Room as asked for, within a thousandth.
      if next.side <= side * 1.001 { return (next.places, max(side, next.side)) }
      side = next.side
    }
    throw GeometryFault("There are \(sizes.count) pieces; that is too many for this padding.")
  }

  /// Throws the picture onto the shape from a plane, a cylinder or a ball.
  func projected(_ x: OperationInput) throws -> PolyMesh {
    guard !isEmpty else { return self }
    let from = x.text("from"), axis = x.axis(), fit = x.flag("fit"), size = x.float("size")
    let e1 = (axis + 1) % 3, e2 = (axis + 2) % 3
    let only = x.picks["only"].map { $0.to(.face, in: self, PolyTopology(self)).members }
    let faces = (0..<faceCount).filter { only?[$0] ?? true }
    var uv = columns[Self.uv].flatMap { $0.domain == .corner && $0.kind == .pair ? $0.values : nil }
      ?? [Float](repeating: 0, count: corners.count * 2)
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for f in faces {
      for c in face(f) {
        low = simd_min(low, positions[Int(corners[c])])
        high = simd_max(high, positions[Int(corners[c])])
      }
    }
    let middle = (low + high) / 2

    if from == "flat" {
      // Seen from the axis' far end the picture is not mirrored. Along y it lies as a Grid's does: u with x, v against z.
      let a = axis == 1 ? 0 : e1, b = axis == 1 ? 2 : e2, up: Float = axis == 1 ? -1 : 1
      for f in faces {
        for c in face(f) {
          let p = positions[Int(corners[c])]
          if fit {
            uv[2 * c] = high[a] > low[a] ? (p[a] - low[a]) / (high[a] - low[a]) : 0
            uv[2 * c + 1] = high[b] > low[b] ? (up > 0 ? p[b] - low[b] : high[b] - p[b]) / (high[b] - low[b]) : 0
          } else {
            uv[2 * c] = (p[a] - middle[a]) / size
            uv[2 * c + 1] = up * (p[b] - middle[b]) / size
          }
        }
      }
    } else {
      let ball = from == "ball"
      // The largest distance from the middle, or from the axis through it.
      var radius: Float = 0
      for f in faces {
        for c in face(f) {
          let d = positions[Int(corners[c])] - middle
          radius = max(radius, ball ? simd_length(d) : hypot(d[e1], d[e2]))
        }
      }
      let height = faces.isEmpty ? 0 : high[axis] - low[axis]
      let scale: SIMD2<Float> = fit ? [1, 1] : ball ? [2 * .pi * radius / size, .pi * radius / size] : [2 * .pi * radius / size, height / size]
      var turns = [Float?]()
      for f in faces {
        try x.goOn()
        turns.removeAll(keepingCapacity: true)
        // Within a face no corner is more than half a turn from the first.
        var first: Float?, least = Float.infinity, most = -Float.infinity
        for c in face(f) {
          let d = positions[Int(corners[c])] - middle
          guard hypot(d[e1], d[e2]) > radius * 1e-6 else { turns.append(nil); continue }
          var u = atan2(d[e2], d[e1]) / (2 * .pi)
          if u < 0 { u += 1 }
          if let first { u -= u - first > 0.5 ? 1 : first - u > 0.5 ? -1 : 0 } else { first = u }
          turns.append(u)
          least = min(least, u)
          most = max(most, u)
        }
        let between = first == nil ? 0 : (least + most) / 2
        for (k, c) in face(f).enumerated() {
          let p = positions[Int(corners[c])], d = p - middle
          let far = simd_length(d)
          let v: Float = ball ? (far > 0 ? acos(simd_clamp(-d[axis] / far, -1, 1)) / .pi : 0.5) : height > 0 ? (p[axis] - low[axis]) / height : 0
          uv[2 * c] = (turns[k] ?? between) * scale.x
          uv[2 * c + 1] = v * scale.y
        }
      }
    }
    var out = self
    out.columns[Self.uv] = PolyColumn(.corner, .pair, uv)
    return out
  }
}
