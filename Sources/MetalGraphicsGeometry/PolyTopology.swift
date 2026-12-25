import simd

/// Which faces meet at which edges. Made in one pass over the corners; a mesh that is not a clean surface is described as it is.
public struct PolyTopology: Sendable {
  /// The two points of each edge, the lower first. Counted in the order in which the faces' corners come to them.
  public private(set) var edges: [SIMD2<Int32>] = []
  /// The edge from each corner to the next one of its face.
  public private(set) var edgeOf: [Int32]
  /// The corner that goes the other way along the same edge, when exactly two faces meet there and agree which side is out; else −1.
  public private(set) var twin: [Int32]
  /// How many faces meet at each edge.
  public private(set) var faces: [Int32] = []
  /// The first corner whose way to the next one runs along each edge.
  public private(set) var cornerOf: [Int32] = []
  /// The face of each corner.
  public private(set) var faceOf: [Int32]
  /// The next corner of the same face.
  public private(set) var next: [Int32]

  public init(_ mesh: PolyMesh) {
    let count = mesh.corners.count, corners = mesh.corners, starts = mesh.starts
    var edgeOf = [Int32](repeating: -1, count: count), twin = edgeOf, faceOf = edgeOf, next = edgeOf
    // The edges of each point as a chain, from the point with the lower number.
    var first = [Int32](repeating: -1, count: mesh.pointCount)
    var after = [Int32](), firstCorner = [Int32](), edges = [SIMD2<Int32>](), faces = [Int32]()
    after.reserveCapacity(count / 2 + 16); firstCorner.reserveCapacity(count / 2 + 16)
    edges.reserveCapacity(count / 2 + 16); faces.reserveCapacity(count / 2 + 16)
    for f in 0..<mesh.faceCount {
      let start = Int(starts[f]), end = Int(starts[f + 1])
      for c in start..<end {
        let n = c + 1 == end ? start : c + 1
        faceOf[c] = Int32(f)
        next[c] = Int32(n)
        let a = corners[c], b = corners[n], low = min(a, b), high = max(a, b)
        var e = first[Int(low)]
        while e >= 0, edges[Int(e)].y != high { e = after[Int(e)] }
        if e < 0 {
          e = Int32(edges.count)
          edges.append([low, high])
          faces.append(1)
          firstCorner.append(Int32(c))
          after.append(first[Int(low)])
          first[Int(low)] = e
        } else {
          let other = Int(firstCorner[Int(e)])
          faces[Int(e)] += 1
          if faces[Int(e)] == 2, corners[other] == b {
            twin[c] = Int32(other)
            twin[other] = Int32(c)
          } else if twin[other] >= 0 {
            // A third face: nobody is the other side any more.
            twin[Int(twin[other])] = -1
            twin[other] = -1
          }
        }
        edgeOf[c] = e
      }
    }
    self.edges = edges
    self.edgeOf = edgeOf
    self.twin = twin
    self.faces = faces
    cornerOf = firstCorner
    self.faceOf = faceOf
    self.next = next
  }

  /// Every edge has a face on either side.
  public var isClosed: Bool { !twin.contains(-1) }
  public func euler(_ mesh: PolyMesh) -> Int {
    var used = [Bool](repeating: false, count: mesh.pointCount)
    for c in mesh.corners { used[Int(c)] = true }
    return used.reduce(0) { $0 + ($1 ? 1 : 0) } - edges.count + mesh.faceCount
  }

  /// For each point the edges that end there: those of point p are `list[starts[p]..<starts[p + 1]]`, lowest first.
  public func edgesOfPoints(_ points: Int) -> (starts: [Int32], list: [Int32]) {
    var starts = [Int32](repeating: 0, count: points + 1)
    for e in edges { starts[Int(e.x) + 1] += 1; starts[Int(e.y) + 1] += 1 }
    for p in 0..<points { starts[p + 1] += starts[p] }
    var place = starts, list = [Int32](repeating: 0, count: edges.count * 2)
    for (i, e) in edges.enumerated() {
      list[Int(place[Int(e.x)])] = Int32(i); place[Int(e.x)] += 1
      list[Int(place[Int(e.y)])] = Int32(i); place[Int(e.y)] += 1
    }
    return (starts, list)
  }
}

extension PolyPick {
  /// The same place in another domain. Going up, an edge or face belongs when all of its points do; going down, a point or edge
  /// belongs when any edge or face at it does.
  public func to(_ other: PolyDomain, in mesh: PolyMesh, _ topology: @autoclosure () -> PolyTopology) -> PolyPick {
    guard other != domain else { return self }
    let count = mesh.corners.count
    switch (domain, other) {
    case (.point, .edge):
      return PolyPick(.edge, topology().edges.map { members[Int($0.x)] && members[Int($0.y)] })
    case (.point, .corner), (.face, .corner), (.edge, .corner):
      if domain == .point { return PolyPick(.corner, mesh.corners.map { members[Int($0)] }) }
      let t = topology()
      return PolyPick(.corner, (0..<count).map { members[Int(domain == .face ? t.faceOf[$0] : t.edgeOf[$0])] })
    case (_, .face):
      let t = domain == .edge ? topology() : nil
      return PolyPick(.face, (0..<mesh.faceCount).map { f in
        mesh.face(f).allSatisfy { members[domain == .point ? Int(mesh.corners[$0]) : domain == .edge ? Int(t!.edgeOf[$0]) : $0] }
      })
    case (.edge, .point):
      var out = [Bool](repeating: false, count: mesh.pointCount)
      for (i, e) in topology().edges.enumerated() where members[i] { out[Int(e.x)] = true; out[Int(e.y)] = true }
      return PolyPick(.point, out)
    case (.face, .edge), (.corner, .edge):
      let t = topology()
      var out = [Bool](repeating: false, count: t.edges.count)
      for c in 0..<count where members[domain == .face ? Int(t.faceOf[c]) : c] { out[Int(t.edgeOf[c])] = true }
      return PolyPick(.edge, out)
    default:  // a face or a corner, to its points
      var out = [Bool](repeating: false, count: mesh.pointCount)
      for f in 0..<mesh.faceCount { for c in mesh.face(f) where members[domain == .face ? f : c] { out[Int(mesh.corners[c])] = true } }
      return PolyPick(.point, out)
    }
  }
}
