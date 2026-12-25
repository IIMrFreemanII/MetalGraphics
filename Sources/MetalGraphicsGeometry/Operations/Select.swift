import simd

extension PolyMesh {
  /// What a Group picks of this mesh.
  func picked(by x: OperationInput) throws -> (PolyPick, PickReport) {
    let domain: PolyDomain = switch x.text("of") { case "points": .point; case "edges": .edge; default: .face }
    let rule = x.text("rule"), topology = PolyTopology(self)
    try x.goOn()
    var pick: PolyPick
    var words: [String]?
    switch rule {
    case "picked":
      if case .words(let list) = x.node.value("picked") { words = list } else { words = [] }
      pick = named(by: words!, domain, topology)
    case "facing":
      pick = try facing(x, domain, topology)
    case "inside":
      let center = x.vector("center"), half = x.vector("size") / 2 + 1e-6
      let inside = positions.map { p in (0..<3).allSatisfy { abs(p[$0] - center[$0]) <= half[$0] } }
      pick = PolyPick(.point, inside).to(domain, in: self, topology)
    case "sharper", "open":
      let edges: [Bool]
      if rule == "open" {
        edges = topology.faces.map { $0 == 1 }
      } else {
        let limit = cos(x.radians("angle")) - 1e-6
        // The two faces at each edge.
        var first = [SIMD3<Float>?](repeating: nil, count: topology.edges.count), sharp = [Bool](repeating: false, count: topology.edges.count)
        let normals = faceNormals()
        for c in corners.indices {
          let e = Int(topology.edgeOf[c]), n = normals[Int(topology.faceOf[c])]
          guard topology.faces[e] == 2 else { continue }
          if let other = first[e] { sharp[e] = n != .zero && other != .zero && simd_dot(n, other) < limit } else { first[e] = n }
        }
        edges = sharp
      }
      if domain == .face {
        var faces = [Bool](repeating: false, count: faceCount)
        for c in corners.indices where edges[Int(topology.edgeOf[c])] { faces[Int(topology.faceOf[c])] = true }
        pick = PolyPick(.face, faces)
      } else {
        pick = PolyPick(.edge, edges).to(domain, in: self, topology)
      }
    case "random":
      let share = x.double("share"), seed = PolyID.spread(UInt64(max(0, x.int("seed"))))
      let ids: [UInt64] = switch domain {
      case .point: pointIDs
      case .edge: topology.edges.map { PolyID.edge(pointIDs[Int($0.x)], pointIDs[Int($0.y)]) }
      default: faceIDs
      }
      pick = PolyPick(domain, ids.map { Double(PolyID.spread($0 ^ seed) >> 11) / Double(1 << 53) < share })
    case "larger":
      let area = x.float("area")
      pick = PolyPick(.face, (0..<faceCount).map { simd_length(areaVector($0)) / 2 > area }).to(domain, in: self, topology)
    case "named":
      let name = x.text("name")
      guard let group = groups[name] else { throw GeometryFault("The mesh has no group \"\(name)\".") }
      pick = group.to(domain, in: self, topology)
    default:
      let count = switch domain { case .point: pointCount; case .edge: topology.edges.count; default: faceCount }
      pick = PolyPick(domain, Array(repeating: true, count: count))
    }
    let found = pick.count

    let grow = x.int("grow")
    if grow != 0 {
      // Fewer of these is more of the others.
      if grow < 0 { pick.members = pick.members.map { !$0 } }
      for _ in 0..<abs(grow) {
        try x.goOn()
        let next = grown(pick, topology)
        if next == pick { break }
        pick = next
      }
      if grow < 0 { pick.members = pick.members.map { !$0 } }
    }
    if x.flag("invert") { pick.members = pick.members.map { !$0 } }
    let report = words.map { PickReport(found: found, wanted: $0.count) } ?? PickReport(found: pick.count, wanted: pick.count)
    return (pick, report)
  }

  /// What a Group with these settings picks of this mesh.
  public func picked(by group: GeometryNode) throws -> PolyPick { try picked(by: OperationInput(group, self) { try Task.checkCancellation() }).0 }

  private func faceNormals() -> [SIMD3<Float>] {
    (0..<faceCount).map { f in
      let area = areaVector(f), length = simd_length(area)
      return length > 0 ? area / length : .zero
    }
  }

  /// A point or face by its identity, an edge by those of its two points.
  public func named(by words: [String], _ domain: PolyDomain, _ topology: PolyTopology) -> PolyPick {
    if domain == .edge {
      var wanted = Set<SIMD2<UInt64>>()
      for word in words {
        let ends = word.split(separator: "-", omittingEmptySubsequences: false).map { PolyID.read(String($0)) }
        if ends.count == 2, let a = ends[0], let b = ends[1] { wanted.insert([min(a, b), max(a, b)]) }
      }
      return PolyPick(.edge, topology.edges.map {
        let a = pointIDs[Int($0.x)], b = pointIDs[Int($0.y)]
        return wanted.contains([min(a, b), max(a, b)])
      })
    }
    let wanted = Set(words.compactMap(PolyID.read))
    return PolyPick(domain, (domain == .point ? pointIDs : faceIDs).map(wanted.contains))
  }

  /// What `named` finds again: the identities of what a pick holds, in the order of the mesh.
  public func names(of pick: PolyPick, _ topology: PolyTopology) -> [String] {
    pick.members.indices.lazy.filter { pick.members[$0] }.map { i in
      switch pick.domain {
      case .point: return PolyID.text(self.pointIDs[i])
      case .edge:
        let a = self.pointIDs[Int(topology.edges[i].x)], b = self.pointIDs[Int(topology.edges[i].y)]
        return PolyID.text(min(a, b)) + "-" + PolyID.text(max(a, b))
      default: return PolyID.text(self.faceIDs[i])
      }
    }
  }

  private func facing(_ x: OperationInput, _ domain: PolyDomain, _ topology: PolyTopology) throws -> PolyPick {
    let direction = x.vector("direction"), length = simd_length(direction)
    guard length > 0 else { throw GeometryFault("Direction cannot be zero.") }
    let way = direction / length, limit = cos(x.radians("within")) - 1e-6
    let normals: [SIMD3<Float>]
    switch domain {
    case .point: normals = pointNormals()
    case .edge:
      let faces = faceNormals()
      var sum = [SIMD3<Float>](repeating: .zero, count: topology.edges.count)
      for c in corners.indices { sum[Int(topology.edgeOf[c])] += faces[Int(topology.faceOf[c])] }
      normals = sum.map { let l = simd_length($0); return l > 0 ? $0 / l : .zero }
    default: normals = faceNormals()
    }
    return PolyPick(domain, normals.map { $0 != .zero && simd_dot($0, way) >= limit })
  }

  /// A pick and one row more: points across edges, edges and faces that share a point.
  public func grown(_ pick: PolyPick, _ topology: PolyTopology) -> PolyPick {
    var out = pick
    if pick.domain == .point {
      for edge in topology.edges where pick.members[Int(edge.x)] || pick.members[Int(edge.y)] {
        out.members[Int(edge.x)] = true
        out.members[Int(edge.y)] = true
      }
      return out
    }
    let points = pick.to(.point, in: self, topology).members
    if pick.domain == .edge {
      out.members = topology.edges.map { points[Int($0.x)] || points[Int($0.y)] }
    } else {
      out.members = (0..<faceCount).map { f in face(f).contains { points[Int(corners[$0])] } }
    }
    return out
  }
}
