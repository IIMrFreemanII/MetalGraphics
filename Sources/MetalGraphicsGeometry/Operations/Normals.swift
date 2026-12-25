import simd

extension PolyMesh {
  /// The angle alone decides again which edges show.
  func sharpened(_ x: OperationInput) -> PolyMesh {
    var out = self
    out.sharpAngle = x.float("angle")
    out.columns[Self.hard] = nil
    return out
  }

  /// Every face the other way round.
  func flipped() -> PolyMesh {
    let topology = PolyTopology(self)
    var builder = PolyBuilder(self)
    builder.lines = lines
    for i in positions.indices { builder.point(i) }
    for f in 0..<faceCount {
      let range = face(f)
      for c in range.reversed() {
        let before = c == range.lowerBound ? range.upperBound - 1 : c - 1
        builder.corner(corners[c], c, edge: topology.edgeOf[before])
      }
      builder.endFace(f)
    }
    return builder.finished()
  }
}
