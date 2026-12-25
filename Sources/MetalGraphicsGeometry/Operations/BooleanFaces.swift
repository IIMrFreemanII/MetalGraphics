import simd

/// Puts the cut faces of a boolean together. Works on the ways around them only, and every step changes both faces at an edge, so
/// what was closed stays closed: places that fell together become one, a face without width goes, and points that nothing needs too.
struct BooleanFaces {
  /// Where a new point lies: `part` of the way between two old ones.
  struct Origin { let from: Int, to: Int; let part: Float; let id: UInt64 }
  private struct Side { var from: Int32, to: Int32; let edge: Int32 }
  /// In units of the grid, of which the shapes are up to 2²⁷ wide: about what a float can tell apart there.
  private static let near = 64.0

  private let mesh: PolyMesh, topology: PolyTopology
  /// The old points, then the new ones.
  private let places: [SIMD3<Double>]
  private let old: Int32
  private var owner: [Int32]
  private var whole: [Bool], cut: [Int: [Side]] = [:]
  /// The faces from here on are of the second shape, and turned round when it is taken away.
  private let secondFace: Int, flipsSecond: Bool
  private func isFlipped(_ f: Int) -> Bool { flipsSecond && f >= secondFace }

  init(_ mesh: PolyMesh, _ topology: PolyTopology, secondFace: Int, flipsSecond: Bool, _ new: [SIMD3<Double>], _ places: [SIMD3<Double>]) {
    self.mesh = mesh
    self.topology = topology
    self.secondFace = secondFace
    self.flipsSecond = flipsSecond
    self.places = places + new
    old = Int32(places.count)
    owner = self.places.indices.map { Int32($0) }
    whole = Array(repeating: false, count: mesh.faceCount)
  }

  /// A face that stays as it is.
  mutating func keep(_ f: Int) { whole[f] = true }
  /// A face that `add` gives its sides one by one, in any order.
  mutating func begin(_ f: Int) { cut[f] = [] }
  /// `edge` is the old edge it lies on, or −1. The way is that of the old face.
  mutating func add(_ f: Int, _ from: Int32, _ to: Int32, _ edge: Int32) {
    cut[f]!.append(isFlipped(f) ? Side(from: to, to: from, edge: edge) : Side(from: from, to: to, edge: edge))
  }

  private mutating func find(_ i: Int32) -> Int32 {
    var i = i
    while owner[Int(i)] != i {
      owner[Int(i)] = owner[Int(owner[Int(i)])]
      i = owner[Int(i)]
    }
    return i
  }

  private mutating func open(_ f: Int) {
    guard whole[f] else { return }
    whole[f] = false
    cut[f] = []
    for c in mesh.face(f) { add(f, find(mesh.corners[c]), find(mesh.corners[Int(topology.next[c])]), topology.edgeOf[c]) }
  }

  /// Points of one of these faces that fell together become one. Returns the faces that changed by it.
  private mutating func collapse(_ faces: Set<Int>) -> Set<Int> {
    var isMoved = false, isOldMoved = false
    for f in faces.sorted() {
      let nodes = Set(cut[f]!.map(\.from)).map { (places[Int($0)].x, $0) }.sorted { $0 < $1 }
      for (i, (x, n)) in nodes.enumerated() {
        for (y, m) in nodes[(i + 1)...] {
          if y - x >= Self.near { break }
          guard max(n, m) >= old, simd_distance_squared(places[Int(n)], places[Int(m)]) < Self.near * Self.near else { continue }
          let a = find(n), b = find(m)
          if a == b { continue }
          owner[Int(max(a, b))] = min(a, b)
          isMoved = true
          if max(a, b) < old { isOldMoved = true }
        }
      }
    }
    guard isMoved else { return [] }
    var changed = Set<Int>()
    for f in cut.keys where cut[f]!.contains(where: { owner[Int($0.from)] != $0.from }) {
      changed.insert(f)
      for i in cut[f]!.indices {
        cut[f]![i].from = find(cut[f]![i].from)
        cut[f]![i].to = find(cut[f]![i].to)
      }
    }
    guard isOldMoved else { return changed }
    for f in whole.indices where whole[f] && mesh.face(f).contains(where: { owner[Int(mesh.corners[$0])] != mesh.corners[$0] }) {
      open(f)
      changed.insert(f)
    }
    return changed
  }

  /// A side and its way back take each other out.
  private mutating func cancel(_ f: Int) {
    var waiting = [SIMD2<Int32>: [Int]](), gone = Set<Int>()
    for (i, side) in cut[f]!.enumerated() {
      if side.from == side.to { gone.insert(i); continue }
      if let other = waiting[[side.to, side.from]]?.popLast() {
        gone.insert(i)
        gone.insert(other)
      } else { waiting[[side.from, side.to], default: []].append(i) }
    }
    if !gone.isEmpty { cut[f] = cut[f]!.enumerated().filter { !gone.contains($0.offset) }.map(\.element) }
  }

  /// Sides that run along points of their own face get these points, on both sides of the edge, until none does.
  private mutating func flatten() {
    var asked = Set(cut.keys)
    for _ in 0..<16 where !asked.isEmpty {
      asked.formUnion(collapse(asked))
      for f in asked { cancel(f) }
      var splits = [SIMD2<Int32>: [Int32]]()
      for f in asked {
        let sides = cut[f]!, nodes = Set(sides.map(\.from)).map { ($0, places[Int($0)]) }
        for side in sides {
          let a = places[Int(side.from)], b = places[Int(side.to)], way = b - a, long = length_squared(way)
          let low = simd_min(a, b) - Self.near, high = simd_max(a, b) + Self.near
          for (n, p) in nodes where n != side.from && n != side.to {
            if any(p .< low) || any(p .> high) { continue }
            let part = dot(p - a, way) / long
            guard part > 0, part < 1, simd_distance_squared(a + way * part, p) < Self.near * Self.near else { continue }
            let key = SIMD2(min(side.from, side.to), max(side.from, side.to))
            if splits[key]?.contains(n) != true { splits[key, default: []].append(n) }
          }
        }
      }
      if splits.isEmpty { break }
      let touched = Set(splits.keys.flatMap { [$0.x, $0.y] })
      if splits.keys.contains(where: { $0.y < old }) {
        // Also faces that were not cut so far.
        var ends = [Bool](repeating: false, count: Int(old))
        for n in touched where n < old { ends[Int(n)] = true }
        for f in whole.indices where whole[f] {
          for c in mesh.face(f) where ends[Int(mesh.corners[c])] {
            let a = mesh.corners[c], b = mesh.corners[Int(topology.next[c])]
            if ends[Int(b)], splits[[min(a, b), max(a, b)]] != nil { open(f) }
          }
        }
      }
      asked = []
      for f in cut.keys {
        guard cut[f]!.contains(where: { touched.contains($0.from) && touched.contains($0.to) }) else { continue }
        var out = [Side](), isNew = false
        for side in cut[f]! {
          guard let nodes = splits[[min(side.from, side.to), max(side.from, side.to)]] else { out.append(side); continue }
          let a = places[Int(side.from)], way = places[Int(side.to)] - a
          var last = side.from
          for n in nodes.map({ (dot(places[Int($0)] - a, way), $0) }).sorted(by: { $0 < $1 }).map(\.1) + [side.to] {
            out.append(Side(from: last, to: n, edge: side.edge))
            last = n
          }
          isNew = true
        }
        guard isNew else { continue }
        cut[f] = out
        asked.insert(f)
      }
    }
    for f in asked { cancel(f) }
  }

  private struct Loop { let face: Int; var nodes: [Int32], edges: [Int32] }

  /// The sides of a face in order, as loops that touch no point twice.
  private func loops(_ f: Int, _ normal: SIMD3<Double>) -> [Loop] {
    let sides = cut[f]!
    var out = [Int32: [Int]](), used = [Bool](repeating: false, count: sides.count), loops = [Loop]()
    for (i, side) in sides.enumerated() { out[side.from, default: []].append(i) }
    for start in sides.indices where !used[start] {
      var nodes = [Int32](), edges = [Int32](), at = [Int32: Int](), i = start
      while true {
        used[i] = true
        at[sides[i].from] = nodes.count
        nodes.append(sides[i].from)
        edges.append(sides[i].edge)
        let here = sides[i].to
        if let k = at[here] {
          // Back at a point: the way since then is a loop of its own.
          if nodes.count - k >= 3 { loops.append(Loop(face: f, nodes: Array(nodes[k...]), edges: Array(edges[k...]))) }
          for n in nodes[k...] { at[n] = nil }
          nodes.removeLast(nodes.count - k)
          edges.removeLast(edges.count - k)
        }
        let ways = (out[here] ?? []).filter { !used[$0] }
        if ways.count > 1 {
          // The first one with the clock from where this came: the area between them has nothing else in it.
          let back = places[Int(sides[i].from)] - places[Int(here)], side = cross(normal, back)
          func turn(_ j: Int) -> Double {
            let d = places[Int(sides[j].to)] - places[Int(here)]
            let angle = atan2(dot(d, side) / simd_length(normal), dot(d, back))
            return angle < 0 ? -angle : 2 * .pi - angle
          }
          i = ways.min { turn($0) < turn($1) }!
        } else if let only = ways.first { i = only } else { break }
      }
    }
    return loops
  }

  /// New points that only two faces share, on a straight line, are not needed.
  private func thin(_ loops: inout [Loop]) {
    let new = places.count - Int(old)
    guard new > 0 else { return }
    var count = [Int8](repeating: 0, count: new), spot = [SIMD4<Int32>](repeating: .zero, count: new)
    for (l, loop) in loops.enumerated() {
      for (i, n) in loop.nodes.enumerated() where n >= old {
        let k = Int(n - old)
        if count[k] == 0 { spot[k].x = Int32(l); spot[k].y = Int32(i) } else if count[k] == 1 { spot[k].z = Int32(l); spot[k].w = Int32(i) }
        count[k] = min(3, count[k] + 1)
      }
    }
    var gone = [Bool](repeating: false, count: places.count), left = loops.map(\.nodes.count)
    func step(_ l: Int, _ i: Int, _ by: Int) -> Int {
      let n = loops[l].nodes.count
      var i = i
      repeat { i = (i + by + n) % n } while gone[Int(loops[l].nodes[i])]
      return i
    }
    for k in 0..<new where count[k] == 2 {
      let (l, i, m, j) = (Int(spot[k].x), Int(spot[k].y), Int(spot[k].z), Int(spot[k].w))
      guard l != m, left[l] > 3, left[m] > 3 else { continue }
      let before = step(l, i, -1), after = step(l, i, 1), otherBefore = step(m, j, -1), otherAfter = step(m, j, 1)
      let a = loops[l].nodes[before], b = loops[l].nodes[after]
      guard loops[m].nodes[otherAfter] == a, loops[m].nodes[otherBefore] == b else { continue }
      let p = places[Int(a)], way = places[Int(b)] - p, here = places[Int(old) + k] - p, long = length_squared(way)
      guard long > 0 else { continue }
      let part = dot(here, way) / long
      guard part > 0, part < 1, simd_distance_squared(way * part, here) < Self.near * Self.near else { continue }
      gone[Int(old) + k] = true
      left[l] -= 1
      left[m] -= 1
      if loops[l].edges[before] != loops[l].edges[i] { loops[l].edges[before] = -1 }
      if loops[m].edges[otherBefore] != loops[m].edges[j] { loops[m].edges[otherBefore] = -1 }
    }
    for l in loops.indices where left[l] < loops[l].nodes.count {
      let stay = loops[l].nodes.indices.filter { !gone[Int(loops[l].nodes[$0])] }
      loops[l] = Loop(face: loops[l].face, nodes: stay.map { loops[l].nodes[$0] }, edges: stay.map { loops[l].edges[$0] })
    }
  }

  /// The mesh, and the edges where a face of the one shape meets one of the other. `place` gives a point of the grid in the mesh's own measure.
  mutating func finished(_ origins: [Origin], operation: UInt64,
                         _ place: (SIMD3<Double>) -> SIMD3<Float>) throws -> BooleanResult {
    flatten()
    var normals = [Int: SIMD3<Double>](), all = [Loop]()
    for f in cut.keys.sorted() {
      let range = mesh.face(f), first = places[Int(mesh.corners[range.lowerBound])]
      var n = SIMD3<Double>.zero
      for c in range.dropFirst().dropLast() { n += cross(places[Int(mesh.corners[c])] - first, places[Int(mesh.corners[c + 1])] - first) }
      if length_squared(n) == 0 { n = [0, 0, 1] }
      normals[f] = normalize(isFlipped(f) ? -n : n)
      all += loops(f, normals[f]!)
    }
    thin(&all)

    // Polygons without holes, and which old edge each side lies on.
    var rings = [(face: Int, nodes: [Int32], edges: [Int32], id: UInt64)](), i = 0
    while i < all.count {
      let f = all[i].face, first = i
      while i < all.count, all[i].face == f { i += 1 }
      let own = all[first..<i]
      if own.count == 1 {
        rings.append((f, own[first].nodes, own[first].edges, mesh.faceIDs[f]))
        continue
      }
      let n = normals[f]!, u = normalize(cross(n, abs(n.x) < 0.6 ? [1, 0, 0] : [0, 1, 0])), v = cross(n, u)
      var at = [Int32: SIMD2<Double>](), edge = [SIMD2<Int32>: Int32]()
      for loop in own {
        for (k, node) in loop.nodes.enumerated() {
          at[node] = [dot(places[Int(node)], u), dot(places[Int(node)], v)]
          edge[[node, loop.nodes[(k + 1) % loop.nodes.count]]] = loop.edges[k]
        }
      }
      func size(_ ring: [Int32]) -> Double {
        let a = at[ring[0]]!
        return (1..<ring.count - 1).reduce(0) { $0 + cross(at[ring[$1]]! - a, at[ring[$1 + 1]]! - a).z }
      }
      // The largest piece goes on as the face; the others are new.
      let pieces = PolygonCutter(at: at).polygons(own.map(\.nodes)).map { ($0, size($0)) }.sorted { $0.1 > $1.1 }
      for (k, piece) in pieces.enumerated() {
        let nodes = piece.0
        rings.append((f, nodes, nodes.indices.map { edge[[nodes[$0], nodes[($0 + 1) % nodes.count]]] ?? -1 },
                      k == 0 ? mesh.faceIDs[f] : PolyID.made(by: operation, from: mesh.faceIDs[f], k)))
      }
    }
    // Two faces back to back hold nothing between them.
    var seen = [[Int32]: Int](), gone = Set<Int>()
    for (k, ring) in rings.enumerated() {
      let key = ring.nodes.sorted()
      if let other = seen[key], let p = rings[other].nodes.firstIndex(of: ring.nodes[0]),
         key.indices.allSatisfy({ rings[other].nodes[(p + $0) % key.count] == ring.nodes[(key.count - $0) % key.count] }) {
        gone.insert(k)
        gone.insert(other)
        seen[key] = nil
      } else { seen[key] = k }
    }

    var builder = PolyBuilder(mesh), number = [Int32](repeating: -1, count: places.count)
    let hasValues = mesh.columns.values.contains { $0.domain == .corner } || mesh.groups.values.contains { $0.domain == .corner }
    func point(_ n: Int32) -> Int32 {
      if number[Int(n)] < 0 {
        if n < old { number[Int(n)] = builder.point(Int(n)) } else {
          let o = origins[Int(n - old)]
          number[Int(n)] = builder.point(o.from, o.to, part: o.part, at: place(places[Int(n)]), id: o.id)
        }
      }
      return number[Int(n)]
    }
    for f in whole.indices where whole[f] {
      let range = mesh.face(f)
      if isFlipped(f) {
        for c in range.reversed() { builder.corner(point(mesh.corners[c]), c, edge: topology.edgeOf[c == range.lowerBound ? range.upperBound - 1 : c - 1]) }
      } else {
        for c in range { builder.corner(point(mesh.corners[c]), c, edge: topology.edgeOf[c]) }
      }
      builder.endFace(f)
    }
    var isSecond = [Bool](repeating: false, count: builder.faceCount)
    if secondFace < whole.count {
      let first = whole[..<secondFace].count { $0 }
      for k in first..<isSecond.count { isSecond[k] = true }
    }
    for (k, ring) in rings.enumerated() where !gone.contains(k) {
      let f = ring.face, range = mesh.face(f)
      let triangles = hasValues ? mesh.triangles(of: f) : []
      for (node, edge) in zip(ring.nodes, ring.edges) {
        if let c = node < old ? range.first(where: { mesh.corners[$0] == node }) : nil {
          builder.corner(point(node), c, edge: edge)
        } else if hasValues {
          let (triangle, share) = nearest(triangles, places[Int(node)])
          builder.corner(point(node), in: triangle, share: share, edge: edge)
        } else { builder.corner(point(node), range.lowerBound, edge: edge) }
      }
      builder.endFace(f, id: ring.id, isMade: true)
      isSecond.append(f >= secondFace)
    }
    var out = builder.finished(sharpening: true), topology = PolyTopology(out)
    if !topology.isClosed {
      out = out.parted(topology, by: operation)
      topology = PolyTopology(out)
      guard topology.isClosed else { throw BooleanCut.broken }
    }
    return BooleanResult(mesh: out, seam: PolyPick(.edge, topology.edges.indices.map { e in
      let c = Int(topology.cornerOf[e]), t = Int(topology.twin[c])
      return t >= 0 && isSecond[Int(topology.faceOf[c])] != isSecond[Int(topology.faceOf[t])]
    }))
  }

  /// Where in a face a place is: the triangle, and how much it has of each corner.
  private func nearest(_ triangles: [SIMD3<Int>], _ p: SIMD3<Double>) -> (SIMD3<Int>, SIMD3<Float>) {
    var best = (Double.infinity, triangles[0], SIMD3<Double>(1, 0, 0))
    for t in triangles {
      let a = places[Int(mesh.corners[t.x])], u = places[Int(mesh.corners[t.y])] - a, v = places[Int(mesh.corners[t.z])] - a, w = p - a
      let n = cross(u, v), size = length_squared(n)
      guard size > 0 else { continue }
      var share = SIMD3(0, dot(cross(w, v), n), dot(cross(u, w), n)) / size
      share.x = 1 - share.y - share.z
      share = simd_max(share, .zero)
      share /= share.sum()
      let far = simd_distance_squared(p, a + u * share.y + v * share.z)
      if far < best.0 { best = (far, t, share) }
    }
    return (best.1, SIMD3<Float>(best.2))
  }
}

extension PolyMesh {
  /// Where more than two faces meet at an edge, each two with the shape between them get an edge of their own: shapes that only touch
  /// there are apart.
  func parted(_ topology: PolyTopology, by operation: UInt64) -> PolyMesh {
    var around = [Int32: [Int]]()
    for c in corners.indices where topology.twin[c] < 0 { around[topology.edgeOf[c], default: []].append(c) }
    var twin = topology.twin
    for (e, list) in around {
      let a = topology.edges[Int(e)].x, p = positions[Int(a)], axis = simd_normalize(positions[Int(topology.edges[Int(e)].y)] - p)
      let u = simd_normalize(cross(axis, abs(axis.x) < 0.6 ? [1, 0, 0] : [0, 1, 0])), v = cross(axis, u)
      // Angles of the faces around the edge; with them each that runs along it takes the next one back that does not.
      let faces = list.map { c -> (angle: Float, forward: Bool, corner: Int) in
        let n = areaVector(Int(topology.faceOf[c])), forward = corners[c] == a, m = cross(n, forward ? axis : -axis)
        return (atan2(dot(m, v), dot(m, u)), forward, c)
      }.sorted { ($0.angle, $0.corner) < ($1.angle, $1.corner) }
      var free = Set(faces.indices)
      for i in faces.indices where faces[i].forward {
        guard let j = (1..<faces.count).lazy.map({ (i - $0 + faces.count) % faces.count }).first(where: { free.contains($0) && !faces[$0].forward }) else { continue }
        free.remove(i)
        free.remove(j)
        twin[faces[i].corner] = Int32(faces[j].corner)
        twin[faces[j].corner] = Int32(faces[i].corner)
      }
    }
    // The corners at a point that hang together over edges stay together.
    var owner = corners.indices.map { Int32($0) }
    func find(_ i: Int32) -> Int32 {
      var i = i
      while owner[Int(i)] != i {
        owner[Int(i)] = owner[Int(owner[Int(i)])]
        i = owner[Int(i)]
      }
      return i
    }
    for c in corners.indices where twin[c] >= 0 {
      let a = find(Int32(c)), b = find(topology.next[Int(twin[c])])
      if a != b { owner[Int(max(a, b))] = min(a, b) }
    }
    var builder = PolyBuilder(self), number = [Int32: Int32](), copies = [Int32](repeating: 0, count: pointCount)
    for i in positions.indices { builder.point(i) }
    func point(_ c: Int) -> Int32 {
      let root = find(Int32(c)), p = Int(corners[c])
      if let n = number[root] { return n }
      let n = copies[p] == 0 ? Int32(p) : builder.point(p, id: PolyID.made(by: operation, from: pointIDs[p], Int(copies[p])))
      copies[p] += 1
      number[root] = n
      return n
    }
    // Two edges between the same two points: one of them gets a point in its middle.
    var taken = Set<SIMD2<Int32>>(), middle = [Int32: Int32]()
    for c in corners.indices where topology.twin[c] < 0 && twin[c] > Int32(c) {
      let a = point(c), b = point(Int(topology.next[c]))
      if !taken.insert([min(a, b), max(a, b)]).inserted {
        let p = Int(corners[c]), q = Int(corners[Int(topology.next[c])])
        middle[Int32(c)] = builder.point(p, q, part: 0.5, id: PolyID.made(by: operation, from: PolyID.edge(pointIDs[p], pointIDs[q]), middle.count))
        middle[twin[c]] = middle[Int32(c)]
      }
    }
    for f in 0..<faceCount {
      for c in face(f) {
        builder.corner(point(c), c, edge: topology.edgeOf[c])
        if let m = middle[Int32(c)] { builder.corner(m, c, Int(topology.next[c]), part: 0.5, edge: topology.edgeOf[c]) }
      }
      builder.endFace(f)
    }
    return builder.finished()
  }
}
