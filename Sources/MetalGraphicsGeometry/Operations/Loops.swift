import simd

extension PolyTopology {
  /// The edges in line with one: on through every point where four edges meet, or along the open edges of a sheet. The given edge first.
  public func loop(from edge: Int, in mesh: PolyMesh) -> [Int] {
    var loop = [edge], seen: Set<Int> = [edge]
    guard let first = edgeOf.firstIndex(of: Int32(edge)) else { return loop }
    let around = edgesOfPoints(mesh.pointCount)
    /// The edge across the point where the edge of a corner ends.
    func across(_ e: Int, _ p: Int) -> Int? {
      let list = around.list[Int(around.starts[p])..<Int(around.starts[p + 1])].map(Int.init)
      if faces[e] == 1 {
        let open = list.filter { faces[$0] == 1 && $0 != e }
        return open.count == 1 ? open[0] : nil
      }
      guard list.count == 4, list.allSatisfy({ faces[$0] == 2 }) else { return nil }
      // The one that shares no face with it.
      let near = Set(corners(of: e).map { faceOf[$0] })
      let rest = list.filter { other in other != e && !corners(of: other).contains { near.contains(faceOf[$0]) } }
      return rest.count == 1 ? rest[0] : nil
    }
    for end in [mesh.corners[Int(next[first])], mesh.corners[first]] {
      var e = edge, p = Int(end)
      while let on = across(e, p), seen.insert(on).inserted {
        loop.append(on)
        p = Int(edges[on].x) == p ? Int(edges[on].y) : Int(edges[on].x)
        e = on
      }
    }
    return loop
  }

  /// The corners whose way to the next one runs along an edge.
  private func corners(of edge: Int) -> [Int] {
    guard let first = cornerOf[edge] >= 0 ? Int(cornerOf[edge]) : nil else { return [] }
    return twin[first] >= 0 ? [first, Int(twin[first])] : [first]
  }

  /// One edge that a ring of quads crosses, from the point where all of them start on the same side.
  public struct Rung: Equatable, Sendable {
    public let edge: Int
    public let from, to: Int32
  }

  /// The edges across a strip of quads that goes through an edge from side to side, in order, and whether it comes back to its start.
  /// Nil when the strip crosses itself.
  public func ring(from edge: Int, in mesh: PolyMesh) -> (rungs: [Rung], faces: [Int], isClosed: Bool)? {
    guard cornerOf[edge] >= 0 else { return nil }
    let first = Int(cornerOf[edge]), a = mesh.corners[first], b = mesh.corners[Int(next[first])]
    var seen: Set<Int32> = []
    /// Goes on from a corner whose side is an edge of the strip, into its face. The side runs from the near side when `forward`.
    func walk(_ corner: Int, forward: Bool) -> (rungs: [Rung], faces: [Int], isClosed: Bool)? {
      var rungs = [Rung](), faces = [Int](), c = corner
      while true {
        let f = Int(faceOf[c])
        guard mesh.face(f).count == 4 else { return (rungs, faces, false) }
        guard seen.insert(Int32(f)).inserted else { return nil }
        faces.append(f)
        let o = Int(next[Int(next[c])]), start = mesh.corners[o], end = mesh.corners[Int(next[o])]
        if Int(edgeOf[o]) == edge { return (rungs, faces, true) }
        rungs.append(forward ? Rung(edge: Int(edgeOf[o]), from: end, to: start) : Rung(edge: Int(edgeOf[o]), from: start, to: end))
        guard twin[o] >= 0 else { return (rungs, faces, false) }
        c = Int(twin[o])
      }
    }
    let seed = Rung(edge: edge, from: a, to: b)
    guard let on = walk(first, forward: true) else { return nil }
    if on.isClosed || twin[first] < 0 { return ([seed] + on.rungs, on.faces, on.isClosed) }
    guard let back = walk(Int(twin[first]), forward: false) else { return nil }
    return (back.rungs.reversed() + [seed] + on.rungs, back.faces.reversed() + on.faces, false)
  }
}

extension PolyMesh {
  /// How far along its edges each of `cuts` loops lies, evenly, all moved by `slide`: 0 the near side, 0.5 in the middle, 1 the far side.
  public static func cutParts(_ cuts: Int, slide: Double) -> [Float] {
    (0..<cuts).map { Float(min(0.999, max(0.001, (Double($0) + 2 * slide) / Double(cuts + 1)))) }
  }

  func loopCut(_ x: OperationInput) throws -> PolyMesh {
    guard let pick = x.picks["only"], pick.members.contains(true) else { return self }
    let parts = Self.cutParts(x.int("cuts"), slide: x.double("slide"))
    var topology = PolyTopology(self)
    let edges = pick.to(.edge, in: self, topology)
    var seeds = topology.edges.indices.filter { edges.members[$0] }.map { SIMD2(pointIDs[Int(topology.edges[$0].x)], pointIDs[Int(topology.edges[$0].y)]) }
    guard !seeds.isEmpty else { throw GeometryFault("Pick an edge that the new loop goes across.") }
    var mesh = self
    // One ring after the other: a ring leaves the edges of all others whole.
    while let seed = seeds.first {
      try x.goOn()
      var number = [UInt64: Int32]()
      for (i, id) in mesh.pointIDs.enumerated() where id == seed.x || id == seed.y { number[id] = Int32(i) }
      guard let a = number[seed.x], let b = number[seed.y], let edge = topology.edges.firstIndex(of: [min(a, b), max(a, b)]) else { seeds.removeFirst(); continue }
      guard let ring = topology.ring(from: edge, in: mesh) else {
        throw GeometryFault("The loop would cross itself.", at: (mesh.positions[Int(a)] + mesh.positions[Int(b)]) / 2)
      }
      let cut = Set(ring.rungs.map { SIMD2(mesh.pointIDs[Int(topology.edges[$0.edge].x)], mesh.pointIDs[Int(topology.edges[$0.edge].y)]) })
      seeds.removeAll { cut.contains($0) || cut.contains([$0.y, $0.x]) }
      try Self.checkSize(mesh.pointCount + ring.rungs.count * parts.count)
      // The seed points the same way whatever else is in the mesh: from the point with the lower identity.
      let turned = ring.rungs.first { $0.edge == edge }.map { mesh.pointIDs[Int($0.from)] > mesh.pointIDs[Int($0.to)] } ?? false
      mesh = mesh.cut(ring.rungs.map { turned ? .init(edge: $0.edge, from: $0.to, to: $0.from) : $0 }, faces: ring.faces, parts, topology, x.operation)
      topology = PolyTopology(mesh)
    }
    return mesh
  }

  /// New points on every rung, and each face between two rungs in strips. Faces at the ends get the points on their edge.
  private func cut(_ rungs: [PolyTopology.Rung], faces strip: [Int], _ parts: [Float], _ topology: PolyTopology, _ operation: UInt64) -> PolyMesh {
    var builder = PolyBuilder(self)
    for p in positions.indices { builder.point(p) }
    // The first of the new points on each edge, and where they are counted from.
    var made = [Int32: (first: Int32, from: Int32)]()
    for rung in rungs {
      made[Int32(rung.edge)] = (Int32(builder.pointCount), rung.from)
      let id = PolyID.edge(pointIDs[Int(rung.from)], pointIDs[Int(rung.to)])
      for (i, part) in parts.enumerated() {
        builder.point(Int(rung.from), Int(rung.to), part: part, id: PolyID.made(by: operation, from: id, i))
      }
    }
    let between = Set(strip), n = parts.count
    /// The next corner: the new point `i` on the side from corner `c`, counted from the near side.
    func add(_ c: Int, _ i: Int, edge: Int32) {
      let (first, from) = made[topology.edgeOf[c]]!, after = Int(topology.next[c])
      let isAlong = corners[c] == from
      builder.corner(first + Int32(i), isAlong ? c : after, isAlong ? after : c, part: parts[i], edge: edge)
    }
    for f in 0..<faceCount {
      guard between.contains(f), let c = face(f).first(where: { made[topology.edgeOf[$0]] != nil }) else {
        for c in face(f) {
          let e = topology.edgeOf[c]
          builder.corner(corners[c], c, edge: e)
          guard let (_, from) = made[e] else { continue }
          for i in corners[c] == from ? Array(0..<n) : (0..<n).reversed() { add(c, i, edge: e) }
        }
        builder.endFace(f)
        continue
      }
      // Quad a, b, d, e with the cut sides a → b and d → e. The near side is a and e, or b and d.
      let b = Int(topology.next[c]), d = Int(topology.next[b]), e = Int(topology.next[d])
      let isAlong = corners[c] == made[topology.edgeOf[c]]!.from
      let order = isAlong ? Array(0..<n) : (0..<n).reversed()
      for k in 0...n {
        if k == 0 { builder.corner(corners[c], c, edge: topology.edgeOf[c]) } else { add(c, order[k - 1], edge: topology.edgeOf[c]) }
        if k == n {
          builder.corner(corners[b], b, edge: topology.edgeOf[b])
          builder.corner(corners[d], d, edge: topology.edgeOf[d])
        } else {
          add(c, order[k], edge: -1)
          add(d, order[k], edge: topology.edgeOf[d])
        }
        if k == 0 { builder.corner(corners[e], e, edge: topology.edgeOf[e]) } else { add(d, order[k - 1], edge: -1) }
        // Counted from the near side, so that a piece stays itself when the face is seen the other way round.
        builder.endFace(f, id: PolyID.made(by: operation, from: faceIDs[f], isAlong ? k : n - k))
      }
    }
    return builder.finished()
  }

  func slid(_ x: OperationInput) throws -> PolyMesh {
    let amount = min(0.999, max(-0.999, x.float("amount")))
    guard amount != 0, let pick = x.picks["only"], pick.members.contains(true) else { return self }
    let topology = PolyTopology(self), edges = pick.to(.edge, in: self, topology)
    guard edges.members.contains(true) else { throw GeometryFault("Pick the edges that slide.") }
    var out = self
    for (p, way) in slideWays(edges, topology, forward: amount > 0) { out.positions[p] += way * abs(amount) }
    return out
  }

  /// How far the points of picked edges go until they reach their neighbours, all to the same side: the one that Slide goes to above 0
  /// when `forward`, else the other one.
  public func slideWays(_ pick: PolyPick, _ topology: PolyTopology, forward: Bool) -> [Int: SIMD3<Float>] {
    let edges = pick.members
    var at = [Int32: [Int]](), ways = [Int: SIMD3<Float>]()
    for (e, ends) in topology.edges.enumerated() where edges[e] { at[ends.x, default: []].append(e); at[ends.y, default: []].append(e) }
    // Every edge gets a direction, the same all along a chain, so that they all go to the same side.
    var corner = [Int: Int]()
    for e in topology.edges.indices where edges[e] && corner[e] == nil {
      var chain = [e]
      let first = Int(topology.cornerOf[e]), t = Int(topology.twin[first])
      corner[e] = t >= 0 && pointIDs[Int(corners[first])] > pointIDs[Int(corners[t])] ? t : first
      while let e = chain.popLast() {
        let c = corner[e]!, ends = [(corners[c], false), (corners[Int(topology.next[c])], true)]
        for (p, isEnd) in ends {
          guard let both = at[p], both.count == 2, let other = both.first(where: { $0 != e }), corner[other] == nil else { continue }
          let first = Int(topology.cornerOf[other]), starts = corners[first] == p
          corner[other] = starts == isEnd ? first : Int(topology.twin[first])
          if corner[other]! < 0 { corner[other] = first }
          chain.append(other)
        }
      }
    }
    // At every point the edges that lead off to that side.
    for (p, both) in at where both.count <= 2 {
      var rails: Set<Int32> = []
      for e in both {
        let c = corner[e]!, side = forward ? c : Int(topology.twin[c])
        guard side >= 0 else { continue }
        if corners[side] == p {
          let before = face(Int(topology.faceOf[side])).first { Int(topology.next[$0]) == side }!
          if !edges[Int(topology.edgeOf[before])] { rails.insert(corners[before]) }
        } else {
          let on = Int(topology.next[side])
          if !edges[Int(topology.edgeOf[on])] { rails.insert(corners[Int(topology.next[on])]) }
        }
      }
      guard !rails.isEmpty else { continue }
      let goal = rails.sorted().reduce(SIMD3<Float>.zero) { $0 + positions[Int($1)] } / Float(rails.count)
      ways[Int(p)] = goal - positions[Int(p)]
    }
    return ways
  }

  func bridged(_ x: OperationInput) throws -> PolyMesh {
    guard let pick = x.picks["only"], pick.members.contains(true) else { return self }
    let topology = PolyTopology(self), rows = x.int("segments"), curve = x.double("curve"), turn = x.int("turn")
    let refusal = "Pick two separate faces, or two open rings of edges."
    var gone = [Bool](repeating: false, count: faceCount)
    // The sides that the new faces take over, each ring in the direction in which they run along it.
    let ends: [[Int]], backward: Bool
    let chosen = pick.to(.face, in: self, topology).members
    if pick.domain == .face || chosen.contains(true) && !openPicked(pick, topology) {
      gone = chosen
      backward = false
      ends = rings(corners.indices.filter { c in
        guard chosen[Int(topology.faceOf[c])] else { return false }
        let t = topology.twin[c]
        return t < 0 || !chosen[Int(topology.faceOf[Int(t)])]
      }, backward: false, topology)
    } else {
      let edges = pick.to(.edge, in: self, topology).members
      backward = true
      ends = rings(corners.indices.filter { edges[Int(topology.edgeOf[$0])] && topology.faces[Int(topology.edgeOf[$0])] == 1 }, backward: true, topology)
    }
    guard ends.count == 2 else { throw GeometryFault(refusal) }
    guard ends[0].count == ends[1].count else {
      throw GeometryFault("Both ends need the same number of edges; these have \(ends[0].count) and \(ends[1].count).", at: positions[Int(corners[ends[0][0]])])
    }
    let n = ends[0].count
    try Self.checkSize(pointCount + n * (rows - 1))
    /// The corner at the start of each side, in the ring's direction.
    let from = ends.map { $0.map { backward ? Int(topology.next[$0]) : $0 } }
    let places = from.map { $0.map { SIMD3<Double>(positions[Int(corners[$0])]) } }
    let centers = places.map { $0.reduce(.zero, +) / Double(n) }
    func normal(_ i: Int) throws -> SIMD3<Double> {
      var sum = SIMD3<Double>.zero
      for k in 0..<n { sum += simd_cross(places[i][k] - centers[i], places[i][(k + 1) % n] - centers[i]) }
      guard simd_length(sum) > 0 else { throw GeometryFault("One of the ends has no area.", at: SIMD3<Float>(centers[i])) }
      return simd_normalize(sum)
    }
    let out = try [normal(0), normal(1)], between = centers[1] - centers[0], far = simd_length(between)
    // The turn that takes the way out of the first end into the way in at the second. When they look the same way it leads over.
    let angle = atan2(simd_length(simd_cross(out[0], -out[1])), simd_dot(out[0], -out[1]))
    var axis = simd_cross(out[0], -out[1])
    if simd_length(axis) < 1e-4 {
      axis = simd_cross(out[0], between)
      if simd_length(axis) < 1e-6 * max(far, 1e-9) { axis = simd_cross(out[0], abs(out[0].x) < 0.9 ? [1, 0, 0] : [0, 1, 0]) }
    }
    axis = simd_normalize(axis)
    func turned(_ v: SIMD3<Double>, _ part: Double) -> SIMD3<Double> { simd_quatd(angle: angle * part, axis: axis).act(v) }
    let near = places[0].map { $0 - centers[0] }, beyond = places[1].map { turned($0 - centers[1], -1) }
    // Which point goes to which: the other ring runs the other way, and the least of all turns wins.
    var best = (0, Double.infinity)
    for s in 0..<n {
      if s & 255 == 0 { try x.goOn() }
      var sum = 0.0
      for i in 0..<n where sum < best.1 { sum += simd_length_squared(near[i] - beyond[(s - i + n) % n]) }
      if sum < best.1 - 1e-9 * abs(best.1) || best.1 == .infinity { best = (s, sum) }
    }
    let shift = ((best.0 + turn) % n + n) % n
    func partner(_ i: Int) -> Int { ((shift - i) % n + n) % n }

    var used = [Bool](repeating: false, count: pointCount)
    for f in 0..<faceCount where !gone[f] { for c in face(f) { used[Int(corners[c])] = true } }
    for ring in from { for c in ring { used[Int(corners[c])] = true } }
    var builder = PolyBuilder(self), number = [Int32](repeating: -1, count: pointCount)
    for p in positions.indices where used[p] { number[p] = builder.point(p) }
    let first = Int32(builder.pointCount)
    for k in 1..<max(rows, 1) {
      let t = Double(k) / Double(rows), h = t * (1 - t)
      let middle = centers[0] + between * t + (out[0] * (h * (1 - t)) + out[1] * (h * t)) * curve * far
      for i in 0..<n {
        let a = from[0][i], b = from[1][partner(i)]
        let place = middle + turned(simd_mix(near[i], beyond[partner(i)], SIMD3(repeating: t)), t)
        builder.point(Int(corners[a]), Int(corners[b]), part: Float(t), at: SIMD3<Float>(place), id: PolyID.made(by: x.operation, from: pointIDs[Int(corners[a])], k))
      }
    }
    for f in 0..<faceCount where !gone[f] {
      for c in face(f) { builder.corner(number[Int(corners[c])], c, edge: topology.edgeOf[c]) }
      builder.endFace(f)
    }
    func add(_ i: Int, _ k: Int, edge: Int32 = -1) {
      let a = from[0][i], b = from[1][partner(i)]
      let point = k == 0 ? number[Int(corners[a])] : k == rows ? number[Int(corners[b])] : first + Int32((k - 1) * n + i)
      builder.corner(point, a, b, part: Float(k) / Float(rows), edge: edge)
    }
    for i in 0..<n {
      let j = (i + 1) % n, id = PolyID.edge(pointIDs[Int(corners[from[0][i]])], pointIDs[Int(corners[from[0][j]])])
      for k in 0..<rows {
        add(i, k, edge: k == 0 ? topology.edgeOf[ends[0][i]] : -1)
        add(j, k)
        add(j, k + 1, edge: k == rows - 1 ? topology.edgeOf[ends[1][partner(j)]] : -1)
        add(i, k + 1)
        builder.endFace(Int(topology.faceOf[ends[0][i]]), id: PolyID.made(by: x.operation, from: id, k))
      }
    }
    return builder.finished(sharpening: true)
  }

  /// Whether a pick of edges or points means open rings rather than the faces inside.
  private func openPicked(_ pick: PolyPick, _ topology: PolyTopology) -> Bool {
    let edges = pick.to(.edge, in: self, topology).members
    return edges.indices.contains { edges[$0] && topology.faces[$0] == 1 }
  }
}
