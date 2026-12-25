import simd

extension PolyMesh {
  private func partner(_ x: OperationInput) throws -> PolyMesh {
    guard let other = x.other else { throw GeometryFault("Choose the other object.") }
    return other
  }

  /// With "cut" among `marks`, the group for that output holds the edges where the two met, or those of the rounded strip there.
  func combined(_ x: OperationInput, _ way: BooleanWay, marks: [String] = []) throws -> PolyMesh {
    let out = try boolean(way, with: try partner(x), by: x.operation, goOn: x.goOn), width = x.float("bevel")
    var mesh = out.mesh, seam = out.seam
    if width > 0, seam.members.contains(true) {
      let (round, stopped) = try mesh.beveled(seam.members, PolyTopology(mesh), width: width, segments: x.int("segments"), profile: 0.5, isRound: true,
                                              by: PolyID.made(by: x.operation, from: 1), goOn: x.goOn)
      if let stopped { x.note(Self.stops(at: stopped)) }
      if marks.contains("cut") { seam = round.newFaces(since: mesh).to(.edge, in: round, PolyTopology(round)) }
      mesh = round
    }
    if marks.contains("cut") { mesh.groups[x.node.mark("cut")] = seam }
    return mesh
  }

  /// Both side by side, each as it is.
  func merged(_ x: OperationInput) throws -> PolyMesh {
    let other = try partner(x)
    try Self.checkSize(pointCount + other.pointCount)
    return joined(other, by: x.operation)
  }

  func clipped(_ x: OperationInput) throws -> PolyMesh {
    let axis = x.axis(), at = x.float("at"), sign: Float = x.text("keep") == "negative" ? -1 : 1
    var mesh = self
    let size = bounds, near = max((size.max - size.min).max(), 1e-20) * 1e-6
    // What nearly lies in the plane does.
    let sides = positions.indices.map { i -> Float in
      let d = positions[i][axis] - at
      if abs(d) <= near { mesh.positions[i][axis] = at }
      return abs(d) <= near ? 0 : d * sign
    }
    guard sides.contains(where: { $0 > 0 }) else { throw GeometryFault("Nothing is left on this side.") }
    let (half, rest) = try mesh.cut(sides, axis, at, x)
    guard x.flag("fill") else { return half }

    // The ways around the cut, against the way of the faces beside it.
    let topology = PolyTopology(half), before = PolyTopology(self)
    let wasOpen = Set(before.twin.indices.filter { before.twin[$0] < 0 }.map { [pointIDs[Int(corners[$0])], pointIDs[Int(corners[Int(before.next[$0])])]] })
    var next = [Int32: Int]()
    for c in half.corners.indices where topology.twin[c] < 0 {
      let a = half.corners[c], b = half.corners[Int(topology.next[c])]
      guard rest[Int(a)] == 0, rest[Int(b)] == 0, !wasOpen.contains([half.pointIDs[Int(a)], half.pointIDs[Int(b)]]) else { continue }
      next[b] = c
    }
    var loops = [[Int32]](), from = [Int32: Int]()
    for start in next.keys.sorted() where from[start] == nil {
      var loop = [Int32](), here = start
      while let c = next[here], from[here] == nil {
        from[here] = c
        loop.append(here)
        here = half.corners[c]
      }
      if here == start, loop.count >= 3 { loops.append(loop) }
    }
    guard !loops.isEmpty else { return half }
    // Seen from the side that was cut away.
    let u = (axis + 1) % 3, v = (axis + 2) % 3
    var flat = [Int32: SIMD2<Double>]()
    for p in loops.joined() { flat[p] = [Double(half.positions[Int(p)][u]) * Double(-sign), Double(half.positions[Int(p)][v])] }
    var builder = PolyBuilder(half)
    builder.addAll(topology)
    for (k, ring) in PolygonCutter(at: flat).polygons(loops).enumerated() {
      for (i, p) in ring.enumerated() {
        let c = from[p]!, isSide = half.corners[c] == ring[(i + 1) % ring.count]
        builder.corner(p, Int(topology.next[c]), edge: isSide ? topology.edgeOf[c] : -1)
      }
      builder.endFace(Int(topology.faceOf[from[ring[0]]!]), id: PolyID.made(by: x.operation, from: 0xC11, k))
    }
    return builder.finished(sharpening: true)
  }

  static func stops(at width: Float) -> String {
    "Stops at \(width.formatted(.number.precision(.significantDigits(1...2)).locale(.init(identifier: "en_US")))) m, before edges cross."
  }
}
