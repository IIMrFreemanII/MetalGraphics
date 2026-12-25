import simd

extension PolyMesh {
  /// Fewer faces in the same shape. Points only go, those that stay keep their places and values: so a picture on the surface stays
  /// where it is, and nothing is made up.
  func reduced(_ x: OperationInput) throws -> PolyMesh {
    let share = x.double("share")
    guard share < 1 else { return self }
    let topology = PolyTopology(self)
    let chosen = x.picks["only"]?.to(.face, in: self, topology).members ?? Array(repeating: true, count: faceCount)
    guard chosen.contains(true) else { return self }
    var reducer = Reducer(self, topology, chosen, x.mask(on: .point, topology))
    let all = reducer.left, wanted = max(Int((Double(all) * share).rounded()), 1)
    try reducer.run(to: wanted, x.goOn)
    if reducer.left > wanted + max(all / 100, 2) {
      x.note("Stopped at \(reducer.left) of \(all) triangles: with fewer, the shape would break or lose its edges.")
    }
    return reducer.finished(by: x.operation)
  }
}

/// Takes points out of a mesh of triangles, each onto a neighbour, and always the one whose going shows least: every point knows the
/// planes that the surface there once had (Garland and Heckbert's quadrics), and a step costs what it leaves them by.
private struct Reducer {
  /// Squares of distances to planes, summed up: x·A·x + 2b·x + c.
  private struct Quadric {
    var a = SIMD3<Double>.zero, d = SIMD3<Double>.zero, b = SIMD3<Double>.zero, c = 0.0
    mutating func add(_ n: SIMD3<Double>, _ p: SIMD3<Double>, _ weight: Double) {
      let far = -dot(n, p)
      a += n * n * weight
      d += SIMD3(n.y * n.z, n.z * n.x, n.x * n.y) * weight
      b += n * (far * weight)
      c += far * far * weight
    }
    static func + (l: Quadric, r: Quadric) -> Quadric { Quadric(a: l.a + r.a, d: l.d + r.d, b: l.b + r.b, c: l.c + r.c) }
    func callAsFunction(_ p: SIMD3<Double>) -> Double {
      max(dot(a, p * p) + 2 * (d.x * p.y * p.z + d.y * p.z * p.x + d.z * p.x * p.y) + 2 * dot(b, p) + c, 0)
    }
  }
  /// What a point may do. One on an edge that has to stay goes only along it; one where such edges meet or end stays, and others may
  /// come to it; one where the surface is torn or branches is left out altogether.
  private enum Role: UInt8 { case free, edge, fixed, torn }

  private let mesh: PolyMesh
  private let place: [SIMD3<Double>]
  /// Three to a triangle: its points, which old corners they have their values from, the corner across each side, the old edge that
  /// the side lies on, and whether that has to stay.
  private var point: [Int32], source: [Int32], twin: [Int32], edge: [Int32], stays: [Bool]
  private var isGone: [Bool], face: [Int32], held: [Bool]
  private var role: [Role], isOpen: [Bool], count: [Int32], at: [Int32]
  private var quadrics: [Quadric]
  private let mask: [Float]?
  /// Where each point would go, what that costs, and whether it has been found possible.
  private var target: [Int32], cost: [Float], isChecked: [Bool]
  private var heap = Heap(), fan = [Int32](), other = [Int32](), stamp: [Int32], time: Int32 = 0
  private(set) var left = 0

  private func next(_ c: Int32) -> Int32 { c % 3 == 2 ? c - 2 : c + 1 }
  private func before(_ c: Int32) -> Int32 { c % 3 == 0 ? c + 2 : c - 1 }

  init(_ old: PolyMesh, _ topology: PolyTopology, _ chosen: [Bool], _ mask: [Float]?) {
    var mesh = old
    let shown = old.shownEdges(topology)
    // What shows as an edge goes on doing so, though the faces beside it meet at other angles then.
    if old.columns[PolyMesh.hard] == nil, old.sharpAngle < 180 { mesh.columns[PolyMesh.hard] = PolyColumn(.edge, .number, shown.map { $0 ? 1 : 0 }) }
    self.mesh = mesh
    self.mask = mask
    let box = old.bounds, middle = SIMD3<Double>(box.min + box.max) / 2, size = max(Double((box.max - box.min).max()), 1e-30)
    let place = old.positions.map { (SIMD3<Double>($0) - middle) / size }, points = old.pointCount
    self.place = place
    var source = [Int32](), face = [Int32]()
    source.reserveCapacity(old.corners.count * 2)
    for f in 0..<old.faceCount {
      for t in old.triangles(of: f) {
        source += [Int32(t.x), Int32(t.y), Int32(t.z)]
        face.append(Int32(f))
      }
    }
    let point = source.map { old.corners[Int($0)] }, n = source.count
    let fine = PolyTopology(PolyMesh(positions: old.positions, corners: point, starts: (0...face.count).map { Int32($0 * 3) }))
    twin = fine.twin
    held = face.map { !chosen[Int($0)] }
    left = held.count { !$0 }

    // Sides that have to stay: where the surface ends, shows an edge, or its values or groups change.
    let cornerValues = old.columns.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .corner }
    let faceValues = old.columns.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .face }
    let faceGroups = old.groups.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .face }
    let edgeGroups = old.groups.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .edge }
    func same(_ column: PolyColumn, _ a: Int32, _ b: Int32) -> Bool {
      let w = column.kind.width
      return a == b || (0..<w).allSatisfy { column.values[Int(a) * w + $0] == column.values[Int(b) * w + $0] }
    }
    var edge = [Int32](repeating: -1, count: n), stays = [Bool](repeating: false, count: n)
    for c in 0..<n {
      let after = c % 3 == 2 ? c - 2 : c + 1, from = Int(source[c])
      if topology.next[from] == source[after] { edge[c] = topology.edgeOf[from] }
      let t = Int(fine.twin[c])
      guard t >= 0 else { stays[c] = true; continue }
      let beyond = t % 3 == 2 ? t - 2 : t + 1, e = Int(edge[c])
      if e >= 0, shown[e] || edgeGroups.contains(where: { $0.members[e] }) { stays[c] = true; continue }
      let f = face[c / 3], g = face[t / 3]
      if f != g, faceValues.contains(where: { !same($0, f, g) }) || faceGroups.contains(where: { $0.members[Int(f)] != $0.members[Int(g)] }) { stays[c] = true; continue }
      if cornerValues.contains(where: { !same($0, source[c], source[beyond]) || !same($0, source[after], source[t]) }) { stays[c] = true }
    }

    var quadrics = [Quadric](repeating: Quadric(), count: points), count = [Int32](repeating: 0, count: points)
    var at = [Int32](repeating: -1, count: points), isOpen = [Bool](repeating: false, count: points), edges = count, fixed = isOpen
    for t in 0..<face.count {
      let p = (0..<3).map { Int(point[3 * t + $0]) }, area = cross(place[p[1]] - place[p[0]], place[p[2]] - place[p[0]]), size = length(area)
      let normal = size > 0 ? area / size : .zero
      for k in 0..<3 {
        let c = 3 * t + k, a = p[k], b = p[(k + 1) % 3]
        count[a] += 1
        at[a] = Int32(c)
        if !chosen[Int(face[t])] { fixed[a] = true }
        if size > 0 { quadrics[a].add(normal, place[a], size) }
        guard stays[c] else { continue }
        let isEnd = fine.twin[c] < 0
        if isEnd { isOpen[a] = true; isOpen[b] = true }
        if isEnd || c < Int(fine.twin[c]) { edges[a] += 1; edges[b] += 1 }
        // Upright on the side, so that the edge stays where it is.
        let way = place[b] - place[a], across = cross(way, normal), wide = length(across)
        if wide > 0 {
          quadrics[a].add(across / wide, place[a], length_squared(way) * 4)
          quadrics[b].add(across / wide, place[a], length_squared(way) * 4)
        }
      }
    }
    for e in fine.edges.indices where fine.faces[e] != 1 && fine.twin[Int(fine.cornerOf[e])] < 0 {
      count[Int(fine.edges[e].x)] = -1
      count[Int(fine.edges[e].y)] = -1
    }
    role = (0..<points).map { p in count[p] < 0 ? .torn : fixed[p] || edges[p] == 1 || edges[p] > 2 || mask?[p] == 0 ? .fixed : edges[p] == 2 ? .edge : .free }
    self.point = point
    self.source = source
    self.face = face
    self.edge = edge
    self.stays = stays
    self.quadrics = quadrics
    self.count = count
    self.at = at
    self.isOpen = isOpen
    isGone = Array(repeating: false, count: face.count)
    target = Array(repeating: -1, count: points)
    cost = Array(repeating: .infinity, count: points)
    isChecked = Array(repeating: false, count: points)
    stamp = Array(repeating: 0, count: points)
    for p in 0..<points where role[p] != .torn && at[p] >= 0 {
      // Two pieces of surface that touch in one point.
      collect(Int32(p))
      if fan.count != Int(count[p]) { role[p] = .torn }
    }
  }

  /// The corners at a point, into `fan`.
  private mutating func collect(_ p: Int32) {
    fan.removeAll(keepingCapacity: true)
    let first = at[Int(p)]
    var c = first
    repeat {
      fan.append(c)
      let t = twin[Int(before(c))]
      guard t >= 0 else {
        c = first
        while twin[Int(c)] >= 0 {
          c = next(twin[Int(c)])
          fan.append(c)
        }
        return
      }
      c = t
    } while c != first && fan.count < 100_000
  }

  /// The corner of `fan` whose side goes to v, and the one at v whose side comes from there. −1 where there is no triangle.
  private func sides(to v: Int32) -> (out: Int32, back: Int32) {
    var out: Int32 = -1, back: Int32 = -1
    for c in fan {
      if point[Int(next(c))] == v { out = c }
      if point[Int(before(c))] == v { back = before(c) }
    }
    return (out, back)
  }

  /// Whether u, whose corners are in `fan`, can go to v without tearing, folding or flattening anything.
  private mutating func fits(_ u: Int32, _ v: Int32) -> Bool {
    let (out, back) = sides(to: v)
    var beside: Int32 = 0
    for c in [out, back] where c >= 0 {
      beside += 1
      if stays[Int(next(c))], stays[Int(before(c))] { return false }
      let x = Int(point[Int(before(c))])
      if count[x] <= (isOpen[x] ? 1 : 3) { return false }
    }
    // The two may only have those neighbours in common.
    time += 1
    let own = fan
    collect(v)
    for c in fan { stamp[Int(point[Int(next(c))])] = time; stamp[Int(point[Int(before(c))])] = time }
    fan = own
    var common: Int32 = 0
    for c in fan {
      for q in [point[Int(next(c))], point[Int(before(c))]] where stamp[Int(q)] == time {
        stamp[Int(q)] = 0
        common += 1
      }
    }
    guard common == beside else { return false }
    let from = place[Int(u)], to = place[Int(v)]
    for c in fan where point[Int(next(c))] != v && point[Int(before(c))] != v {
      let a = place[Int(point[Int(next(c))])], b = place[Int(point[Int(before(c))])]
      let old = cross(a - from, b - from), new = cross(a - to, b - to), size = length(new), was = length(old)
      if dot(old, new) < 0.25 * size * was { return false }
      let long = max(distance_squared(a, b), max(distance_squared(a, to), distance_squared(b, to)))
      if size < 1e-3 * long, size < was { return false }
    }
    return true
  }

  /// Finds where u would best go. Unchecked, by cost alone: most points are looked at again before their turn comes.
  private mutating func plan(_ u: Int32, checking: Bool) {
    let i = Int(u)
    target[i] = -1
    cost[i] = .infinity
    isChecked[i] = checking
    guard role[i] == .free || role[i] == .edge else { return }
    collect(u)
    let from = place[i], part = Double(mask?[i] ?? 1)
    var best = Double.infinity, to: Int32 = -1
    func look(_ v: Int32, _ stays: Bool, _ me: inout Reducer) {
      guard me.role[Int(v)] != .torn, me.role[i] == .free || stays else { return }
      let q = me.quadrics[i] + me.quadrics[Int(v)], p = me.place[Int(v)]
      // Where all is flat, the shortest way first: then the faces stay even.
      let price = (q(p) + 1e-7 * (q.a.x + q.a.y + q.a.z) * distance_squared(from, p)) / part
      if price < best || (price == best && v < to), !checking || me.fits(u, v) { best = price; to = v }
    }
    for k in fan.indices {
      let c = fan[k]
      look(point[Int(next(c))], stays[Int(c)], &self)
      let b = before(c)
      if twin[Int(b)] < 0 { look(point[Int(b)], stays[Int(b)], &self) }
    }
    guard to >= 0 else { return }
    target[i] = to
    cost[i] = Float(best)
    heap.push(cost[i], u)
  }

  mutating func run(to wanted: Int, _ goOn: () throws -> Void) throws {
    for p in place.indices where at[p] >= 0 {
      if p & 4095 == 0 { try goOn() }
      plan(Int32(p), checking: false)
    }
    var turns = 0
    while left > wanted, let (price, u) = heap.pop() {
      turns += 1
      if turns & 1023 == 0 { try goOn() }
      let i = Int(u), v = target[i]
      guard v >= 0, price == cost[i] else { continue }
      if !isChecked[i] {
        collect(u)
        guard fits(u, v) else { plan(u, checking: true); continue }
      }
      move(u, to: v)
      collect(v)
      other.removeAll(keepingCapacity: true)
      time += 1
      for c in fan {
        for q in [point[Int(next(c))], point[Int(before(c))]] where stamp[Int(q)] != time {
          stamp[Int(q)] = time
          other.append(q)
        }
      }
      plan(v, checking: false)
      for k in other.indices { plan(other[k], checking: false) }
    }
  }

  private mutating func move(_ u: Int32, to v: Int32) {
    collect(u)
    let (out, back) = sides(to: v)
    // Each corner takes the values that v has on its side of an edge that stays.
    let first = out >= 0 ? source[Int(next(out))] : source[Int(back)]
    for c in fan { source[Int(c)] = first; point[Int(c)] = v }
    if role[Int(u)] == .edge, out >= 0, back >= 0 {
      let second = source[Int(back)]
      var c = next(back)
      while true {
        source[Int(c)] = second
        guard !stays[Int(c)], twin[Int(c)] >= 0 else { break }
        c = next(twin[Int(c)])
        if c == next(back) { break }
      }
    }
    /// Takes a triangle out and joins what is behind its two other sides.
    func close(_ c: Int32, _ me: inout Reducer) {
      let one = me.next(c), two = me.before(c), a = me.twin[Int(one)], b = me.twin[Int(two)], x = Int(me.point[Int(two)])
      let isEdge = me.stays[Int(one)] || me.stays[Int(two)], old = me.stays[Int(two)] ? me.edge[Int(two)] : me.edge[Int(one)]
      for (s, t) in [(a, b), (b, a)] where s >= 0 {
        me.twin[Int(s)] = t
        me.stays[Int(s)] = isEdge
        me.edge[Int(s)] = old
      }
      me.isGone[Int(c) / 3] = true
      me.left -= 1
      me.count[x] -= 1
      // The side that starts in x, and the one that ends there.
      me.at[x] = a >= 0 ? a : me.next(b)
      me.at[Int(v)] = a >= 0 ? me.next(a) : b
    }
    let many = Int32(fan.count), closed = Int32((out >= 0 ? 1 : 0) + (back >= 0 ? 1 : 0))
    if out >= 0 { close(out, &self) }
    if back >= 0 {
      close(back, &self)
      // Seen from v this one runs the other way: the side after it ends in the third point.
      let a = twin[Int(next(back))], b = twin[Int(before(back))], x = Int(point[Int(before(back))])
      at[x] = a >= 0 ? a : next(b)
      at[Int(v)] = b >= 0 ? b : next(a)
    }
    count[Int(v)] += many - 2 * closed
    if isOpen[Int(u)] { isOpen[Int(v)] = true }
    at[Int(u)] = -1
    role[Int(u)] = .torn
    target[Int(u)] = -1
    quadrics[Int(v)] = quadrics[Int(v)] + quadrics[Int(u)]
  }

  func finished(by operation: UInt64) -> PolyMesh {
    let topology = PolyTopology(mesh)
    var used = [Bool](repeating: false, count: mesh.pointCount)
    for t in face.indices where !isGone[t] { for k in 0..<3 { used[Int(point[3 * t + k])] = true } }
    var builder = PolyBuilder(mesh), number = [Int32](repeating: -1, count: mesh.pointCount)
    for p in used.indices where used[p] { number[p] = builder.point(p) }
    var t = 0
    for f in 0..<mesh.faceCount {
      let start = t
      while t < face.count, face[t] == f { t += 1 }
      if start < t, held[start] {
        for c in mesh.face(f) { builder.corner(number[Int(mesh.corners[c])], c, edge: topology.edgeOf[c]) }
        builder.endFace(f)
        continue
      }
      for i in start..<t where !isGone[i] {
        for c in 3 * i..<3 * i + 3 { builder.corner(number[Int(point[c])], Int(source[c]), edge: edge[c]) }
        builder.endFace(f, id: t - start == 1 ? nil : PolyID.made(by: operation, from: mesh.faceIDs[f], i - start), isMade: false)
      }
    }
    return builder.finished()
  }
}
