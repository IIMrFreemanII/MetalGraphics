import simd

extension RigidShape {
  /// Evenly spread: what lies farthest along none of them hardly stands out of the rest.
  private static let ways: [SIMD3<Float>] = (0..<96).map { (i: Int) -> SIMD3<Float> in
    let y: Float = 1 - (2 * Float(i) + 1) / 96
    let r: Float = (1 - y * y).squareRoot(), turn: Float = Float(i) * 2.399963
    return SIMD3<Float>(cos(turn) * r, y, sin(turn) * r)
  }

  /// A hull with few corners around as much of the points as those can hold: each corner is the point that lay farthest outside the ones
  /// before. The same points give the same corners. What is flat gives a shape that is not solid.
  public static func convex(fitting points: [SIMD3<Float>], corners: Int) -> RigidShape {
    let count = min(max(corners, 4), 32)
    var best = ways.map { _ in -Float.infinity }, at = ways.map { _ in 0 }
    for (i, p) in points.enumerated() {
      for k in ways.indices {
        let d = dot(p, ways[k])
        if d > best[k] { (best[k], at[k]) = (d, i) }
      }
    }
    var all = [SIMD3<Float>]()
    for i in at where !points.isEmpty && !all.contains(points[i]) { all.append(points[i]) }
    guard all.count > 4 else { return .convex(all) }

    // The first four: as large a body as there is without looking at every one.
    func farthest(_ distance: (SIMD3<Float>) -> Float) -> SIMD3<Float> { all.max { distance($0) < distance($1) }! }
    let a = farthest { length_squared($0 - all[0]) }, b = farthest { length_squared($0 - a) }
    let c = farthest { length_squared(cross($0 - a, b - a)) }, n = cross(b - a, c - a)
    var out = [a, b, c, farthest { abs(dot($0 - a, n)) }]
    while out.count < count {
      guard let hull = try? RigidHull(out) else { return .convex(out) }
      var most: Float = 1e-5, next: SIMD3<Float>?
      for p in all {
        let outside = hull.faces.reduce(-Float.infinity) { max($0, dot($1, SIMD4(p, -1))) }
        if outside > most { (most, next) = (outside, p) }
      }
      guard let next else { break }
      out.append(next)
    }
    return .convex(out)
  }

  /// Something that stands or moves by itself as others meet it: a hull when that is as good as the thing itself, else its triangles, so that a frame stays open and a bowl hollow. Its points are seen
  /// from `center`. `indices` are three for each triangle, against the clock seen from outside.
  public static func standing(_ positions: [SIMD3<Float>], _ indices: [UInt32]) throws -> (shape: RigidShape, center: SIMD3<Float>) {
    // What is round takes as many triangles as it likes. Few corners say nothing about that, so there is no need to look at it.
    if indices.count >= 12, indices.count % 3 == 0, indices.allSatisfy({ $0 < positions.count }) {
      let mesh = Welded(positions, indices)
      if mesh.places.count <= mostCorners, mesh.isClosed {
        let low = mesh.places.reduce(mesh.places[0]) { simd_min($0, $1) }, high = mesh.places.reduce(mesh.places[0]) { simd_max($0, $1) }, center = (low + high) / 2
        let volume = mesh.triangles.reduce(0.0) { sum, t in
          let corners = (0..<3).map { SIMD3<Double>(mesh.places[Int(t[$0])] - center) }
          return sum + dot(corners[0], cross(corners[1], corners[2])) / 6
        }
        let shape = convex(fitting: mesh.places.map { $0 - center }, corners: 32)
        if case .convex(let corners) = shape, let hull = try? RigidHull(corners), abs(Double(hull.volume) - volume) < 0.01 * volume { return (shape, center) }
      }
    }
    let shape = try ExactShape(standing: positions, indices)
    return (.exact(shape), shape.center)
  }
  /// With more corners than this a thing is round, and a hull of 32 corners no longer as good.
  private static let mostCorners = 512
}

extension RigidHull {
  /// What it encloses.
  var volume: Float {
    faces.reduce(0) { sum, face in
      let n = R3(face.x, face.y, face.z), size = vertices.reduce(Float(0)) { max($0, length($1)) }
      let own = vertices.filter { abs(dot(n, $0) - face.w) < 2e-5 * max(1, size) }
      guard own.count > 2 else { return sum }
      let middle = own.reduce(.zero, +) / Float(own.count), one = normalize(own[0] - middle), two = cross(n, one)
      let round = own.map { p -> (at: Float, p: R3) in (atan2(dot(p - middle, two), dot(p - middle, one)), p) }.sorted { $0.at < $1.at }.map(\.p)
      let area = round.indices.reduce(R3.zero) { $0 + cross(round[$1], round[($1 + 1) % round.count]) }
      return sum + dot(n, area) / 2 * face.w / 3
    }
  }
}
