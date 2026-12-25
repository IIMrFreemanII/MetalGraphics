import simd

/// Extrude, Inset, Delete, Fill, Dissolve and Weld: what is done to a few faces, edges or points.
extension PolyMesh {
  /// The faces that take part: those of the pick, or all of them.
  private func faces(_ x: OperationInput, _ topology: PolyTopology) -> [Bool] {
    x.picks["only"]?.to(.face, in: self, topology).members ?? Array(repeating: true, count: faceCount)
  }

  /// The corners of chosen faces, those that move as one linked: across the edges between two chosen faces, or only in one face when
  /// each goes by itself. Every corner gets the first of its bundle; −1 outside the chosen faces.
  private func bundles(_ chosen: [Bool], each: Bool, _ topology: PolyTopology) -> [Int32] {
    var first = corners.indices.map { chosen[Int(topology.faceOf[$0])] ? Int32($0) : -1 }
    guard !each else { return first }
    func root(_ c: Int32) -> Int32 {
      var c = c
      while first[Int(c)] != c {
        first[Int(c)] = first[Int(first[Int(c)])]
        c = first[Int(c)]
      }
      return c
    }
    func link(_ a: Int32, _ b: Int32) {
      let x = root(a), y = root(b)
      if x < y { first[Int(y)] = x } else { first[Int(x)] = y }
    }
    for c in corners.indices where first[c] >= 0 {
      let t = topology.twin[c]
      guard t > Int32(c), first[Int(t)] >= 0 else { continue }
      link(Int32(c), topology.next[Int(t)])
      link(topology.next[c], t)
    }
    for c in corners.indices where first[c] >= 0 { first[c] = root(Int32(c)) }
    return first
  }

  /// Whether the edge from a corner of a chosen face to the next has no chosen face behind it that goes along.
  private static func isRim(_ c: Int, _ chosen: [Bool], each: Bool, _ topology: PolyTopology) -> Bool {
    let t = topology.twin[c]
    return each || t < 0 || !chosen[Int(topology.faceOf[Int(t)])]
  }

  func extruded(_ x: OperationInput) throws -> PolyMesh {
    let distance = x.double("distance"), rows = x.int("segments"), each = x.flag("each")
    let topology = PolyTopology(self), mask = x.mask(on: .face, topology)
    var chosen = faces(x, topology)
    // Where the mask is 0 nothing goes out, so nothing gets sides without height.
    if let mask { for f in chosen.indices where mask[f] <= 0 { chosen[f] = false } }
    guard distance != 0, chosen.contains(true) else { return self }
    let bundle = bundles(chosen, each: each, topology)
    var parts = [(sum: Double, many: Double)](repeating: (0, 0), count: mask == nil ? 0 : corners.count)
    var rim = [Bool](repeating: false, count: corners.count), onRim = rim
    var normals = [[SIMD3<Double>]](repeating: [], count: corners.count)
    // Points that something still holds where they are.
    var held = [Bool](repeating: false, count: pointCount)
    for f in 0..<faceCount {
      if f & 4095 == 0 { try x.goOn() }
      guard chosen[f] else {
        for c in face(f) { held[Int(corners[c])] = true }
        continue
      }
      let area = SIMD3<Double>(areaVector(f)), length = simd_length(area)
      for c in face(f) {
        if length > 0 { normals[Int(bundle[c])].append(area / length) }
        if let mask { parts[Int(bundle[c])].sum += Double(mask[f]); parts[Int(bundle[c])].many += 1 }
        guard Self.isRim(c, chosen, each: each, topology) else { continue }
        rim[c] = true
        let n = Int(topology.next[c])
        onRim[Int(bundle[c])] = true
        onRim[Int(bundle[n])] = true
        held[Int(corners[c])] = true
        held[Int(corners[n])] = true
      }
    }
    let rims = onRim.reduce(0) { $0 + ($1 ? 1 : 0) }
    try Self.checkSize(pointCount + rims * rows)

    var builder = PolyBuilder(self)
    var number = [Int32](repeating: -1, count: pointCount)
    for p in positions.indices where held[p] { number[p] = builder.point(p) }
    // The points of each bundle, row after row: the first on top of a rim is `rows` further.
    var start = [Int32](repeating: -1, count: corners.count), made = [Int: Int]()
    for c in corners.indices where bundle[c] == Int32(c) {
      let p = Int(corners[c])
      let part = mask == nil ? 1 : parts[c].sum / max(parts[c].many, 1)
      let way = SIMD3<Float>(Self.offset(normals[c].map { ($0, 1) }) * (distance * part))
      if onRim[c] || held[p] {
        // Several bundles at one point are told apart by their count.
        let count = made[p, default: 0]
        made[p] = count + 1
        let id = PolyID.made(by: x.operation, from: pointIDs[p], count)
        start[c] = Int32(builder.pointCount)
        for k in 1...(onRim[c] ? rows : 1) {
          let part = onRim[c] ? Float(k) / Float(rows) : 1
          builder.point(p, at: positions[p] + way * part, id: PolyID.made(by: x.operation, from: id, k))
        }
      } else {
        start[c] = builder.point(p, at: positions[p] + way)
      }
    }
    /// The number of a corner's point in a row: 0 is where it was, `rows` where it goes.
    func point(_ c: Int, _ row: Int) -> Int32 {
      if row == 0 { return number[Int(corners[c])] }
      let b = Int(bundle[c])
      return onRim[b] ? start[b] + Int32(row - 1) : start[b]
    }
    for f in 0..<faceCount {
      if f & 4095 == 0 { try x.goOn() }
      for c in face(f) {
        builder.corner(chosen[f] ? point(c, rows) : number[Int(corners[c])], c, edge: rim[c] ? -1 : topology.edgeOf[c])
      }
      builder.endFace(f)
      guard chosen[f] else { continue }
      for c in face(f) where rim[c] {
        let n = Int(topology.next[c])
        let id = faceIDs[f] ^ PolyID.edge(pointIDs[Int(corners[c])], pointIDs[Int(corners[n])])
        for k in 0..<rows {
          builder.corner(point(c, k), c, edge: k == 0 ? topology.edgeOf[c] : -1)
          builder.corner(point(n, k), n)
          builder.corner(point(n, k + 1), n)
          builder.corner(point(c, k + 1), c)
          builder.endFace(f, id: PolyID.made(by: x.operation, from: id, k))
        }
      }
    }
    return builder.finished(sharpening: true)
  }

  func inset(_ x: OperationInput) throws -> PolyMesh {
    let distance = x.double("distance"), each = x.flag("each")
    let topology = PolyTopology(self), chosen = faces(x, topology)
    guard distance > 0, chosen.contains(true) else { return self }
    let bundle = bundles(chosen, each: each, topology)
    // For each bundle on the rim: which way is in, from the edges on either side of it, and the way out of the surface.
    var rows = [Int: [(SIMD3<Double>, Double)]](), rims = [Int]()
    for f in 0..<faceCount where chosen[f] {
      let area = SIMD3<Double>(areaVector(f)), length = simd_length(area)
      for c in face(f) where Self.isRim(c, chosen, each: each, topology) {
        rims.append(c)
        let n = Int(topology.next[c])
        let along = SIMD3<Double>(positions[Int(corners[n])] - positions[Int(corners[c])])
        guard length > 0, simd_length(along) > 0 else { continue }
        let normal = area / length, into = simd_normalize(simd_cross(normal, along))
        for b in [Int(bundle[c]), Int(bundle[n])] { rows[b, default: []] += [(into, 1), (normal, 0)] }
      }
    }
    try Self.checkSize(pointCount + rims.count)
    var way = [Int: SIMD3<Double>]()
    for (b, rows) in rows { way[b] = Self.offset(rows) * distance }
    // Faces that hang together shrink together, and stop just before an edge would turn round.
    var group = [Int32](repeating: 0, count: faceCount)
    for f in group.indices { group[f] = Int32(f) }
    func root(_ f: Int32) -> Int32 {
      var f = f
      while group[Int(f)] != f {
        group[Int(f)] = group[Int(group[Int(f)])]
        f = group[Int(f)]
      }
      return f
    }
    if !each {
      for c in corners.indices where chosen[Int(topology.faceOf[c])] && topology.twin[c] > Int32(c) {
        let other = topology.faceOf[Int(topology.twin[c])]
        guard chosen[Int(other)] else { continue }
        let a = root(topology.faceOf[c]), b = root(other)
        if a != b { group[Int(max(a, b))] = min(a, b) }
      }
    }
    var most = [Int32: Double]()
    for c in rims {
      let n = Int(topology.next[c]), along = SIMD3<Double>(positions[Int(corners[n])] - positions[Int(corners[c])])
      let length = simd_length(along), g = root(topology.faceOf[c])
      guard length > 0 else { continue }
      let shrinks = simd_dot((way[Int(bundle[c])] ?? .zero) - (way[Int(bundle[n])] ?? .zero), along / length)
      if shrinks > length * 0.999 { most[g] = min(most[g] ?? 1, length * 0.999 / shrinks) }
    }

    var builder = PolyBuilder(self)
    for p in positions.indices { builder.point(p) }
    var inner = [Int32](repeating: -1, count: corners.count), made = [Int: Int]()
    for c in corners.indices where bundle[c] == Int32(c) {
      guard let way = way[c] else { continue }
      let p = Int(corners[c]), count = made[p, default: 0]
      made[p] = count + 1
      let part = most[root(topology.faceOf[c])] ?? 1
      inner[c] = builder.point(p, at: positions[p] + SIMD3<Float>(way * part), id: PolyID.made(by: x.operation, from: pointIDs[p], count))
    }
    func point(_ c: Int) -> Int32 {
      let b = bundle[c]
      return b >= 0 && inner[Int(b)] >= 0 ? inner[Int(b)] : corners[c]
    }
    for f in 0..<faceCount {
      if f & 4095 == 0 { try x.goOn() }
      for c in face(f) {
        let isRim = chosen[f] && Self.isRim(c, chosen, each: each, topology)
        builder.corner(point(c), c, edge: isRim ? -1 : topology.edgeOf[c])
      }
      builder.endFace(f)
      guard chosen[f] else { continue }
      for c in face(f) where Self.isRim(c, chosen, each: each, topology) {
        let n = Int(topology.next[c])
        let id = faceIDs[f] ^ PolyID.edge(pointIDs[Int(corners[c])], pointIDs[Int(corners[n])])
        builder.corner(corners[c], c, edge: topology.edgeOf[c])
        builder.corner(corners[n], n)
        builder.corner(point(n), n)
        builder.corner(point(c), c)
        builder.endFace(f, id: PolyID.made(by: x.operation, from: id))
      }
    }
    return builder.finished(sharpening: true)
  }

  /// The shortest way that goes as far as asked along each of these directions, or as near to it as one way can.
  static func offset(_ rows: [(way: SIMD3<Double>, far: Double)]) -> SIMD3<Double> {
    guard let first = rows.first else { return .zero }
    if rows.allSatisfy({ $0.far == first.far && simd_dot($0.way, first.way) > 1 - 1e-9 }) { return first.way * first.far }
    var m = simd_double3x3(diagonal: SIMD3(repeating: 1e-7)), sum = SIMD3<Double>.zero
    for (way, far) in rows {
      m += simd_double3x3(columns: (way * way.x, way * way.y, way * way.z))
      sum += way * far
    }
    let out = m.inverse * sum, length = simd_length(out)
    guard length.isFinite else { return first.way * first.far }
    // A very sharp edge would send its points out for ever.
    return length > 4 ? out * (4 / length) : out
  }

  func deleted(_ x: OperationInput) throws -> PolyMesh {
    let topology = PolyTopology(self)
    let gone: [Bool]
    if let pick = x.picks["only"] {
      // Points and edges take every face at them along.
      gone = pick.domain == .face ? pick.members : {
        let corner = pick.to(.corner, in: self, topology).members
        return (0..<faceCount).map { f in face(f).contains { corner[$0] } }
      }()
    } else {
      gone = Array(repeating: true, count: faceCount)
    }
    guard gone.contains(true) else { return self }
    guard gone.contains(false) else { throw GeometryFault("This would delete the whole shape.") }
    return without(gone, topology)
  }

  /// Without some faces, and the points that only they used.
  func without(_ gone: [Bool], _ topology: PolyTopology) -> PolyMesh {
    var used = [Bool](repeating: false, count: pointCount)
    for f in 0..<faceCount where !gone[f] { for c in face(f) { used[Int(corners[c])] = true } }
    var builder = PolyBuilder(self), number = [Int32](repeating: -1, count: pointCount)
    for p in positions.indices where used[p] { number[p] = builder.point(p) }
    for f in 0..<faceCount where !gone[f] {
      for c in face(f) { builder.corner(number[Int(corners[c])], c, edge: topology.edgeOf[c]) }
      builder.endFace(f)
    }
    return builder.finished()
  }

  /// Rings of sides, one after the other. A side goes from the point of a corner to the next one's; `backward` turns all of them round.
  /// A ring that comes back to one of its points before its end is taken apart there. What does not close is left out.
  func rings(_ sides: [Int], backward: Bool, _ topology: PolyTopology) -> [[Int]] {
    func from(_ c: Int) -> Int32 { corners[backward ? Int(topology.next[c]) : c] }
    func to(_ c: Int) -> Int32 { corners[backward ? c : Int(topology.next[c])] }
    var leaving = [Int32: [Int]](), used = Set<Int>(), rings = [[Int]]()
    for c in sides.reversed() { leaving[from(c), default: []].append(c) }
    for start in sides where !used.contains(start) {
      var way = [Int](), place = [Int32: Int](), next: Int? = start
      while let c = next {
        used.insert(c)
        leaving[from(c)]?.removeAll { $0 == c }
        place[from(c)] = way.count
        way.append(c)
        if let i = place[to(c)] {
          rings.append(Array(way[i...]))
          for c in way[i...] { place[from(c)] = nil }
          way.removeLast(way.count - i)
          next = way.isEmpty ? nil : leaving[to(way.last!)]?.last
        } else {
          next = leaving[to(c)]?.last
        }
      }
    }
    return rings
  }

  func filled(_ x: OperationInput) throws -> PolyMesh {
    if isCurve { return try filledCurves(x) }
    let topology = PolyTopology(self)
    let pick = x.picks["only"], edges = pick?.to(.edge, in: self, topology).members
    var holes = rings(corners.indices.filter { topology.faces[Int(topology.edgeOf[$0])] == 1 }, backward: true, topology).filter { $0.count >= 3 }
    if let edges { holes = holes.filter { $0.contains { edges[Int(topology.edgeOf[$0])] } } }
    guard !holes.isEmpty else {
      if pick?.members.contains(true) == true { throw GeometryFault("There is no open edge here to fill.") }
      return self
    }
    var builder = PolyBuilder(self)
    builder.addAll(topology)
    for hole in holes {
      let ids = hole.map { PolyID.edge(pointIDs[Int(corners[$0])], pointIDs[Int(corners[Int(topology.next[$0])])]) }
      for c in hole {
        let n = Int(topology.next[c])
        builder.corner(corners[n], n, edge: topology.edgeOf[c])
      }
      builder.endFace(Int(topology.faceOf[hole[0]]), id: PolyID.made(by: x.operation, from: ids.min()!))
    }
    return builder.finished(sharpening: true)
  }

  func dissolved(_ x: OperationInput) throws -> PolyMesh {
    guard let pick = x.picks["only"], pick.members.contains(true) else { return self }
    let topology = PolyTopology(self)
    // The edges that go: those picked, those between two picked faces, or all at a picked point that does not lie on an open edge.
    var goes = [Bool](repeating: false, count: topology.edges.count)
    switch pick.domain {
    case .edge: goes = pick.members
    case .point:
      var open = [Bool](repeating: false, count: pointCount)
      for (e, ends) in topology.edges.enumerated() where topology.faces[e] != 2 { open[Int(ends.x)] = true; open[Int(ends.y)] = true }
      for (e, ends) in topology.edges.enumerated() {
        goes[e] = [ends.x, ends.y].contains { pick.members[Int($0)] && !open[Int($0)] }
      }
    default:
      let chosen = pick.to(.face, in: self, topology).members
      for c in corners.indices where chosen[Int(topology.faceOf[c])] {
        let t = topology.twin[c]
        if t >= 0, chosen[Int(topology.faceOf[Int(t)])] { goes[Int(topology.edgeOf[c])] = true }
      }
    }
    for c in corners.indices where topology.twin[c] < 0 { goes[Int(topology.edgeOf[c])] = false }
    guard goes.contains(true) else { return self }

    // The faces that become one, found by walking across the edges that go.
    var group = [Int32](repeating: -1, count: faceCount), groups = [[Int]]()
    for f in 0..<faceCount where group[f] < 0 {
      var members = [f], i = 0
      group[f] = Int32(groups.count)
      while i < members.count {
        for c in face(members[i]) where goes[Int(topology.edgeOf[c])] {
          let other = Int(topology.faceOf[Int(topology.twin[c])])
          if group[other] < 0 { group[other] = Int32(groups.count); members.append(other) }
        }
        i += 1
      }
      groups.append(members)
    }
    // Two faces that become one have no edge between them any more, picked or not.
    for c in corners.indices {
      let t = Int(topology.twin[c])
      if t > c, topology.faceOf[c] != topology.faceOf[t], group[Int(topology.faceOf[c])] == group[Int(topology.faceOf[t])] { goes[Int(topology.edgeOf[c])] = true }
    }
    var outlines = [[Int]]()
    for members in groups {
      let sides = members.flatMap { face($0).filter { !goes[Int(topology.edgeOf[$0])] } }
      guard members.count > 1 else { outlines.append(sides); continue }
      let place = center(members[0])
      guard let start = sides.first else { throw GeometryFault("Nothing would be left between these faces.", at: place) }
      var ring = [Int](), c = start
      repeat {
        ring.append(c)
        c = Int(topology.next[c])
        while goes[Int(topology.edgeOf[c])] { c = Int(topology.next[Int(topology.twin[c])]) }
      } while c != start && ring.count <= sides.count
      guard ring.count == sides.count else { throw GeometryFault("One face cannot go around another. Pick these faces without a hole.", at: place) }
      outlines.append(ring)
    }
    // A point that is left with two edges was only there for those that went.
    var left = [Int32](repeating: 0, count: pointCount), touched = [Bool](repeating: false, count: pointCount)
    for (e, ends) in topology.edges.enumerated() {
      if goes[e] { touched[Int(ends.x)] = true; touched[Int(ends.y)] = true } else { left[Int(ends.x)] += 1; left[Int(ends.y)] += 1 }
    }
    var drop = (0..<pointCount).map { touched[$0] && left[$0] == 2 }
    for ring in outlines where ring.count(where: { !drop[Int(corners[$0])] }) < 3 { for c in ring { drop[Int(corners[c])] = false } }
    let rings = outlines.map { $0.filter { !drop[Int(corners[$0])] } }
    for ring in rings where Set(ring.map { corners[$0] }).count != ring.count {
      throw GeometryFault("The new face would touch one of its own points twice.", at: positions[Int(corners[ring[0]])])
    }
    var used = [Bool](repeating: false, count: pointCount)
    for ring in rings { for c in ring { used[Int(corners[c])] = true } }
    var builder = PolyBuilder(self), number = [Int32](repeating: -1, count: pointCount)
    for p in positions.indices where used[p] { number[p] = builder.point(p) }
    for (members, ring) in zip(groups, rings) {
      for c in ring { builder.corner(number[Int(corners[c])], c, edge: topology.edgeOf[c]) }
      builder.endFace(members.min()!)
    }
    return builder.finished()
  }

  func welded(_ x: OperationInput) throws -> PolyMesh {
    let points = x.picks["only"]?.to(.point, in: self, PolyTopology(self)).members
    guard x.text("way") == "one" else { return try welded(within: x.float("distance"), points) }
    guard let points else { throw GeometryFault("Pick the points that become one.") }
    let chosen = points.indices.filter { points[$0] }
    guard chosen.count > 1 else { return self }
    var out = self, keep = positions.indices.map { Int32($0) }
    out.positions[chosen[0]] = chosen.reduce(SIMD3<Float>.zero) { $0 + positions[$1] } / Float(chosen.count)
    for p in chosen { keep[p] = Int32(chosen[0]) }
    let mesh = try out.merged(keep, "These points cannot become one: a face would touch itself.")
    guard !mesh.isEmpty else { throw GeometryFault("Nothing would be left of the shape.") }
    return mesh
  }
}
