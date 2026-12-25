import simd

extension PolyMesh {
  /// Catmull and Clark's rounding: every face becomes a quad for each of its corners. Open edges, edges where more than two faces
  /// meet and those of `creases` stay sharp.
  func subdivided(_ x: OperationInput, creases: PolyPick?) throws -> PolyMesh {
    let levels = x.int("levels")
    guard levels > 0, !isEmpty else { return self }
    var topology = PolyTopology(self)
    // Ask for all levels before the first: each has a point for every point, face and edge.
    var points = pointCount, faces = faceCount, edges = topology.edges.count, corners = self.corners.count
    for _ in 0..<levels {
      points += faces + edges
      (faces, edges, corners) = (corners, 2 * edges + corners, 4 * corners)
      try Self.checkSize(points)
    }
    var sharp = topology.edges.indices.map { topology.faces[$0] != 2 }
    if let creases { for (e, isIn) in creases.to(.edge, in: self, topology).members.enumerated() where isIn { sharp[e] = true } }
    var mesh = self
    // What is rounded shows no edges; what stays sharp between two faces does.
    let shows = sharp.indices.contains { sharp[$0] && topology.faces[$0] == 2 }
    mesh.columns[Self.hard] = nil
    mesh.sharpAngle = 180
    for level in 0..<levels {
      try x.goOn()
      if shows { mesh.columns[Self.hard] = PolyColumn(.edge, .number, sharp.map { $0 ? 1 : 0 }) }
      mesh = mesh.refined(topology, sharp, PolyID.made(by: x.operation, from: UInt64(level)))
      guard level + 1 < levels else { break }
      let finer = PolyTopology(mesh)
      sharp = mesh.fromEdges(finer, sharp, self: topology, else: false)
      topology = finer
    }
    return mesh
  }

  /// What the edges of a refined mesh have from the edges they are halves of. `self` is the refined mesh.
  private func fromEdges<T>(_ fine: PolyTopology, _ values: [T], self coarse: PolyTopology, else other: T) -> [T] {
    // Points of edges come last. An edge from an old point to one of those is half of an old edge.
    let first = Int32(pointCount - coarse.edges.count), old = first - Int32(coarse.faceCount)
    return fine.edges.map { $0.x < old && $0.y >= first ? values[Int($0.y - first)] : other }
  }

  private func refined(_ t: PolyTopology, _ sharp: [Bool], _ operation: UInt64) -> PolyMesh {
    let points = pointCount, faces = faceCount, edges = t.edges.count, count = corners.count
    var valence = [Int32](repeating: 0, count: points), sharps = valence
    for (e, edge) in t.edges.enumerated() {
      valence[Int(edge.x)] += 1
      valence[Int(edge.y)] += 1
      if sharp[e] { sharps[Int(edge.x)] += 1; sharps[Int(edge.y)] += 1 }
    }
    // The same rule for places and for every value that points carry.
    func blend(_ p: [SIMD3<Float>]) -> [SIMD3<Float>] {
      [SIMD3<Float>](unsafeUninitializedCapacity: points + faces + edges) { out, size in
        size = points + faces + edges
        for f in 0..<faces {
          let range = face(f)
          var sum = SIMD3<Float>.zero
          for c in range { sum += p[Int(corners[c])] }
          out.initializeElement(at: points + f, to: sum / Float(range.count))
        }
        var across = [SIMD3<Float>](repeating: .zero, count: edges)
        for c in 0..<count { across[Int(t.edgeOf[c])] += out[points + Int(t.faceOf[c])] }
        var around = [SIMD3<Float>](repeating: .zero, count: points), along = around
        for (e, edge) in t.edges.enumerated() {
          let a = Int(edge.x), b = Int(edge.y), sum = p[a] + p[b]
          out.initializeElement(at: points + faces + e, to: sharp[e] ? sum * 0.5 : sum * 0.25 + across[e] * 0.25)
          let part = across[e] * 0.5 + sum
          around[a] += part
          around[b] += part
          if sharp[e] { along[a] += p[b]; along[b] += p[a] }
        }
        for i in 0..<points {
          let n = Float(valence[i])
          out.initializeElement(at: i, to: sharps[i] == 2 ? p[i] * 0.75 + along[i] * 0.125
            : sharps[i] < 2 && n >= 3 ? (around[i] / n + p[i] * (n - 3)) / n : p[i])
        }
      }
    }
    let firstEdge = Int32(points + faces)
    var fineCorners = [Int32](repeating: 0, count: count * 4), previous = [Int32](repeating: 0, count: count)
    for c in 0..<count { previous[Int(t.next[c])] = Int32(c) }
    var faceIDs = [UInt64](repeating: 0, count: count)
    for f in 0..<faces {
      let range = face(f)
      for c in range {
        let k = c - range.lowerBound
        fineCorners[4 * c] = corners[c]
        fineCorners[4 * c + 1] = firstEdge + t.edgeOf[c]
        fineCorners[4 * c + 2] = Int32(points + f)
        fineCorners[4 * c + 3] = firstEdge + t.edgeOf[Int(previous[c])]
        faceIDs[c] = PolyID.made(by: operation, from: self.faceIDs[f], k)
      }
    }
    var ids = pointIDs
    ids.reserveCapacity(points + faces + edges)
    for f in 0..<faces { ids.append(PolyID.made(by: operation, from: self.faceIDs[f], -1)) }
    for e in t.edges { ids.append(PolyID.made(by: operation, from: PolyID.edge(pointIDs[Int(e.x)], pointIDs[Int(e.y)]))) }
    var out = PolyMesh(positions: blend(positions), corners: fineCorners, starts: (0...count).map { Int32(4 * $0) }, pointIDs: ids, faceIDs: faceIDs)
    out.sharpAngle = sharpAngle

    let fine = columns.values.contains { $0.domain == .edge } || groups.values.contains { $0.domain == .edge } ? PolyTopology(out) : nil
    for (name, column) in columns {
      let w = column.kind.width, v = column.values
      var values = [Float]()
      switch column.domain {
      case .point:
        let rows = blend((0..<points).map { i in SIMD3(v[i * w], w > 1 ? v[i * w + 1] : 0, w > 2 ? v[i * w + 2] : 0) })
        values = rows.flatMap { row in (0..<w).map { row[$0] } }
      case .face: values = (0..<count).flatMap { c in v[Int(t.faceOf[c]) * w..<(Int(t.faceOf[c]) + 1) * w] }
      case .corner:
        values = [Float](repeating: 0, count: count * 4 * w)
        for f in 0..<faces {
          let range = face(f)
          for k in 0..<w {
            let center = range.reduce(Float(0)) { $0 + v[$1 * w + k] } / Float(range.count)
            for c in range {
              let own = v[c * w + k]
              values[4 * c * w + k] = own
              values[(4 * c + 1) * w + k] = (own + v[Int(t.next[c]) * w + k]) * 0.5
              values[(4 * c + 2) * w + k] = center
              values[(4 * c + 3) * w + k] = (own + v[Int(previous[c]) * w + k]) * 0.5
            }
          }
        }
      case .edge:
        values = w == 1 ? out.fromEdges(fine!, v, self: t, else: 0)
          : out.fromEdges(fine!, (0..<edges).map { Array(v[$0 * w..<($0 + 1) * w]) }, self: t, else: Array(repeating: 0, count: w)).flatMap { $0 }
      }
      out.columns[name] = PolyColumn(column.domain, column.kind, values)
    }
    for (name, group) in groups {
      let m = group.members
      switch group.domain {
      case .point:
        out.groups[name] = PolyPick(.point, m + (0..<faces).map { face($0).allSatisfy { m[Int(corners[$0])] } } + t.edges.map { m[Int($0.x)] && m[Int($0.y)] })
      case .face: out.groups[name] = PolyPick(.face, (0..<count).map { m[Int(t.faceOf[$0])] })
      case .corner: out.groups[name] = PolyPick(.corner, (0..<count * 4).map { m[$0 / 4] })
      case .edge: out.groups[name] = PolyPick(.edge, out.fromEdges(fine!, m, self: t, else: false))
      }
    }
    return out
  }

  /// Each point goes some way to the middle of its neighbours, again and again.
  func smoothed(_ x: OperationInput) throws -> PolyMesh {
    let strength = x.float("strength"), topology = PolyTopology(self)
    var part = (x.weights() ?? [Float](repeating: 1, count: pointCount)).map { $0 * strength }
    var count = [Float](repeating: 0, count: pointCount)
    let open = x.flag("open")
    for (e, edge) in topology.edges.enumerated() {
      count[Int(edge.x)] += 1
      count[Int(edge.y)] += 1
      if open, topology.faces[e] == 1 { part[Int(edge.x)] = 0; part[Int(edge.y)] = 0 }
    }
    var out = self
    var sum = [SIMD3<Float>](repeating: .zero, count: pointCount)
    for _ in 0..<x.int("times") {
      try x.goOn()
      for i in sum.indices { sum[i] = .zero }
      for edge in topology.edges {
        let a = Int(edge.x), b = Int(edge.y)
        sum[a] += out.positions[b]
        sum[b] += out.positions[a]
      }
      for i in sum.indices where part[i] > 0 && count[i] > 0 { out.positions[i] += (sum[i] / count[i] - out.positions[i]) * part[i] }
    }
    return out
  }
}

extension PolyTopology { var faceCount: Int { Int((faceOf.last ?? -1) + 1) } }
