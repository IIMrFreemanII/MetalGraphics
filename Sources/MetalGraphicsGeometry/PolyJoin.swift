import simd

extension PolyMesh {
  /// Both meshes in one, side by side: first the points and faces of this one. The other's identities become new ones of the
  /// `operation`. Values and groups that only one has are 0 and empty on the other.
  func joined(_ other: PolyMesh, by operation: UInt64) -> PolyMesh {
    var other = other
    other.pointIDs = other.pointIDs.map { PolyID.made(by: operation, from: $0) }
    other.faceIDs = other.faceIDs.map { PolyID.made(by: operation, from: $0) }
    return beside(other)
  }

  /// The same with the other's own identities, which have to be others than here.
  func beside(_ other: PolyMesh) -> PolyMesh {
    let first = Int32(pointCount), start = Int32(corners.count)
    var out = PolyMesh(positions: positions + other.positions, corners: corners + other.corners.map { $0 + first },
                       starts: starts + other.starts.dropFirst().map { $0 + start },
                       pointIDs: pointIDs + other.pointIDs,
                       faceIDs: faceIDs + other.faceIDs)
    out.sharpAngle = isEmpty ? other.sharpAngle : sharpAngle
    out.lines = lines + other.lines.map { PolyLine($0.points.map { $0 + first }, isClosed: $0.isClosed) }
    var mine = columns, theirs = other.columns
    // Where the edges show has to be said by both or by neither.
    if mine[Self.hard] != nil || theirs[Self.hard] != nil || (sharpAngle != other.sharpAngle && !isEmpty && !other.isEmpty) {
      mine[Self.hard] = mine[Self.hard] ?? hardEdges()
      theirs[Self.hard] = theirs[Self.hard] ?? other.hardEdges()
    }
    var edges: (Int, Int)?
    func count(_ domain: PolyDomain) -> (Int, Int) {
      switch domain {
      case .point: return (pointCount, other.pointCount)
      case .face: return (faceCount, other.faceCount)
      case .corner: return (corners.count, other.corners.count)
      case .edge:
        edges = edges ?? (PolyTopology(self).edges.count, PolyTopology(other).edges.count)
        return edges!
      }
    }
    for name in Set(mine.keys).union(theirs.keys) {
      let a = mine[name], b = theirs[name], model = a ?? b!
      let n = count(model.domain), w = model.kind.width
      let fits = b.map { $0.domain == model.domain && $0.kind == model.kind } ?? false
      out.columns[name] = PolyColumn(model.domain, model.kind, (a?.values ?? Array(repeating: 0, count: n.0 * w))
        + (fits ? b!.values : Array(repeating: 0, count: n.1 * w)))
    }
    for name in Set(groups.keys).union(other.groups.keys) {
      let a = groups[name], b = other.groups[name], domain = (a ?? b!).domain, n = count(domain)
      out.groups[name] = PolyPick(domain, (a?.members ?? Array(repeating: false, count: n.0))
        + (b?.domain == domain ? b!.members : Array(repeating: false, count: n.1)))
    }
    return out
  }

  /// Which edges show, as values, from the angle at them.
  private func hardEdges() -> PolyColumn {
    let topology = PolyTopology(self), limit = cos(sharpAngle * .pi / 180)
    let area = (0..<faceCount).map(areaVector)
    return PolyColumn(.edge, .number, topology.edges.indices.map { e in
      let c = Int(topology.cornerOf[e]), t = Int(topology.twin[c])
      guard t >= 0, sharpAngle < 180 else { return 0 }
      let a = area[Int(topology.faceOf[c])], b = area[Int(topology.faceOf[t])]
      return dot(a, b) < limit * sqrt(length_squared(a) * length_squared(b)) ? 1 : 0
    })
  }
}
