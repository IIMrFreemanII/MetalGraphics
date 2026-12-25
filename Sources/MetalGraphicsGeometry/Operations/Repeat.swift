import simd

extension PolyMesh {
  func arrayed(_ x: OperationInput) throws -> PolyMesh {
    let count = x.int("count")
    guard count > 1, !isEmpty || isCurve else { return self }
    try Self.checkSize(pointCount * count)
    let round = x.text("way") == "round", step = x.vector("step"), axis = x.axis(), center = x.vector("center")
    let angle = x.double("angle"), weld = x.float("weld")
    // A full circle leaves no double; a part of one is filled from end to end.
    let between = angle / Double(abs(angle) >= 360 - 1e-4 ? count : count - 1)
    let turns = (0..<count).map { k -> (c: Float, s: Float) in
      let a = between * Double(k) * .pi / 180
      return round ? (Float(cos(a)), Float(sin(a))) : (1, 0)
    }
    func place(_ p: SIMD3<Float>, _ k: Int) -> SIMD3<Float> {
      guard k > 0 else { return p }
      return round ? (p - center).turned(axis, turns[k].c, turns[k].s) + center : p + step * Float(k)
    }
    let topology = PolyTopology(self)
    var builder = PolyBuilder(self)
    for k in 0..<count {
      try x.goOn()
      let first = Int32(builder.pointCount)
      for i in positions.indices {
        builder.point(i, at: place(positions[i], k), id: k == 0 ? pointIDs[i] : PolyID.made(by: x.operation, from: pointIDs[i], k))
      }
      builder.lines += lines.map { PolyLine($0.points.map { $0 + first }, isClosed: $0.isClosed) }
      for f in 0..<faceCount {
        for c in face(f) { builder.corner(first + corners[c], c, edge: topology.edgeOf[c]) }
        builder.endFace(f, id: k == 0 ? faceIDs[f] : PolyID.made(by: x.operation, from: faceIDs[f], k))
      }
    }
    var out = builder.finished()
    if round {
      out.changeDirections { domain, row, v in
        let each = switch domain { case .point: pointCount; case .face: faceCount; default: corners.count }
        let turn = turns[row / each]
        return v.turned(axis, turn.c, turn.s)
      }
    }
    return weld > 0 ? try out.welded(within: weld) : out
  }
}
