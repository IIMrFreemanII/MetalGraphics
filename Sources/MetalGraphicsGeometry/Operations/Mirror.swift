import simd

extension PolyMesh {
  func mirrored(_ x: OperationInput) throws -> PolyMesh {
    let axis = x.axis(), at = x.float("at"), weld = x.float("weld"), keep = x.text("keep")
    guard !isEmpty else { return self }
    var half = self
    // Points at the mirror lie in it exactly, so that both sides meet there.
    var sides = [Float](repeating: 0, count: pointCount)
    for i in positions.indices {
      let d = positions[i][axis] - at
      if abs(d) <= weld { half.positions[i][axis] = at } else { sides[i] = keep == "negative" ? -d : d }
    }
    if keep != "everything" { (half, sides) = try half.cut(sides, axis, at, x) }
    try Self.checkSize(half.pointCount * 2)
    try x.goOn()

    let topology = PolyTopology(half)
    var builder = PolyBuilder(half)
    for i in half.positions.indices { builder.point(i) }
    let faces = (0..<half.faceCount).filter { f in half.face(f).contains { sides[Int(half.corners[$0])] != 0 } }
    guard !faces.isEmpty else { throw GeometryFault("Nothing is left on this side of the mirror.") }
    for f in faces {
      for c in half.face(f) { builder.corner(half.corners[c], c, edge: topology.edgeOf[c]) }
      builder.endFace(f)
    }
    let kept = builder.faceCount
    var picture = [Int32](repeating: 0, count: half.pointCount)
    for i in half.positions.indices {
      guard sides[i] != 0 else { picture[i] = Int32(i); continue }
      var p = half.positions[i]
      p[axis] = at - (p[axis] - at)
      picture[i] = builder.point(i, at: p, id: PolyID.made(by: x.operation, from: half.pointIDs[i], 1))
    }
    for f in faces {
      let range = half.face(f)
      for c in range.reversed() {
        let before = c == range.lowerBound ? range.upperBound - 1 : c - 1
        builder.corner(picture[Int(half.corners[c])], c, edge: topology.edgeOf[before])
      }
      builder.endFace(f, id: PolyID.made(by: x.operation, from: half.faceIDs[f], 1))
    }
    var out = builder.finished()
    // Directions turn round with the shape.
    let firstCorner = Int(out.starts[kept])
    for (name, column) in out.columns where column.kind == .vector {
      let first: Int
      switch column.domain { case .point: first = half.pointCount; case .face: first = kept; case .corner: first = firstCorner; case .edge: continue }
      for i in first..<column.count { out.columns[name]!.values[i * 3 + axis] *= -1 }
    }
    return out
  }

  /// What lies on the positive side, cut along the plane. Returns the sides of its points too.
  private func cut(_ given: [Float], _ axis: Int, _ at: Float, _ x: OperationInput) throws -> (PolyMesh, [Float]) {
    guard given.contains(where: { $0 < 0 }) else { return (self, given) }
    let topology = PolyTopology(self)
    var builder = PolyBuilder(self), sides = [Float]()
    var old = [Int32](repeating: -1, count: pointCount), new = [Int32](repeating: -1, count: topology.edges.count)
    func point(_ i: Int32) -> Int32 {
      if old[Int(i)] < 0 {
        old[Int(i)] = builder.point(Int(i))
        sides.append(given[Int(i)])
      }
      return old[Int(i)]
    }
    // On an edge always from its lower point, so that the faces on either side get the same.
    func crossing(_ a: Int32, _ b: Int32) -> (at: SIMD3<Float>, part: Float) {
      let part = given[Int(a)] / (given[Int(a)] - given[Int(b)])
      var p = positions[Int(a)] + (positions[Int(b)] - positions[Int(a)]) * part
      p[axis] = at
      return (p, part)
    }
    var inner = [SIMD2<Int32>: Int32]()
    /// The corners of a piece of a face, each with the old edge to the next one, or −1 inside the face.
    func add(_ piece: [(corner: Int, edge: Int32)], _ f: Int, _ id: UInt64) {
      for k in piece.indices {
        let (c, edge) = piece[k], n = piece[(k + 1) % piece.count].corner
        let a = corners[c], b = corners[n], da = given[Int(a)], db = given[Int(b)]
        let crosses = da * db < 0
        if da >= 0 { builder.corner(point(a), c, edge: db < 0 && da == 0 ? -1 : edge) }
        guard crosses else { continue }
        let low = min(a, b), high = max(a, b)
        var number = edge >= 0 ? new[Int(edge)] : inner[[low, high]] ?? -1
        if number < 0 {
          let place = crossing(low, high)
          number = builder.point(Int(low), Int(high), part: place.part, at: place.at,
                                 id: PolyID.made(by: x.operation, from: PolyID.edge(pointIDs[Int(low)], pointIDs[Int(high)])))
          sides.append(0)
          if edge >= 0 { new[Int(edge)] = number } else { inner[[low, high]] = number }
        }
        let part = crossing(a, b).part
        builder.corner(number, c, n, part: part, edge: db > 0 ? edge : -1)
      }
      builder.endFace(f, id: id)
    }
    for f in 0..<faceCount {
      let range = face(f)
      let signs = range.compactMap { given[Int(corners[$0])] == 0 ? nil : given[Int(corners[$0])] > 0 }
      guard signs.contains(true) else { continue }
      let whole = range.map { (corner: $0, edge: topology.edgeOf[$0]) }
      // A face that the plane goes through more than once is cut in triangles.
      if signs.indices.count(where: { signs[$0] != signs[($0 + 1) % signs.count] }) <= 2 {
        add(whole, f, faceIDs[f])
      } else {
        for (k, t) in triangles(of: f).enumerated() {
          let c = [t.x, t.y, t.z]
          guard c.contains(where: { given[Int(corners[$0])] > 0 }) else { continue }
          add((0..<3).map { i in (c[i], Int(topology.next[c[i]]) == c[(i + 1) % 3] ? topology.edgeOf[c[i]] : -1) }, f, PolyID.made(by: x.operation, from: faceIDs[f], k))
        }
      }
    }
    return (builder.finished(), sides)
  }
}
