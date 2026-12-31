import Dispatch
import simd

extension PolyMesh {
  /// Any surface, open or closed, in triangles of even size: on a stretched object even as it shows, and as many as without that. Edges
  /// that show, seams, ends of the surface and borders of groups stay lines; values and groups come along.
  func inTriangles(_ x: OperationInput) throws -> PolyMesh {
    guard !isEmpty else { return self }
    let edge = x.double("edge"), sharp = x.flag("sharp"), topology = PolyTopology(self)
    let shown = shownEdges(topology)
    var mesh = self
    if !sharp {
      mesh.columns[Self.hard] = nil
    } else if columns[Self.hard] == nil, sharpAngle < 180 {
      // What shows as an edge goes on doing so, though the faces beside it meet at other angles then.
      mesh.columns[Self.hard] = PolyColumn(.edge, .number, shown.map { $0 ? 1 : 0 })
    }
    func area(_ mesh: PolyMesh) -> Double { (0..<mesh.faceCount).reduce(0.0) { $0 + Double(length(mesh.areaVector($1))) / 2 } }
    let own = area(self)
    var way: SIMD3<Float>?
    if let stretch = x.frame.stretch {
      mesh.positions = positions.map { $0 * stretch }
      let size = Float((own / area(mesh)).squareRoot())
      way = size.isFinite && size > 0 ? stretch * size : nil
      mesh.positions = way.map { way in positions.map { $0 * way } } ?? positions
    }
    var open = 0.0
    for (e, ends) in topology.edges.enumerated() where topology.faces[e] == 1 { open += Double(simd_distance(mesh.positions[Int(ends.x)], mesh.positions[Int(ends.y)])) }
    let expected = (own / (0.866 * edge * edge) + open / edge) * 1.3
    try Self.checkSize(Int(min(expected, 1e15)))
    var mesher = try Mesher(mesh, topology, shown: sharp ? shown : nil, edge: edge, x.goOn)
    try mesher.run(x.goOn)
    var out = try mesher.finished(by: x.operation, x.goOn)
    if !sharp { out.sharpAngle = 180 }
    if let way { for p in out.positions.indices { out.positions[p] /= way } }
    if mesher.isUneven() { x.note("Some triangles stay smaller: edges or seams lie closer together there.") }
    return out
  }
}

/// Isotropic remeshing (Botsch and Kobbelt): long sides are cut, short ones closed, sides turned and points evened out, again and again.
/// What has to stay is kept as lines, along which points only slide, and as regions, whose surface their points stay on.
private struct Mesher {
  /// What a point may do: a free one goes anywhere on its region, one on a line only along it, a fixed one nowhere.
  private enum Role: UInt8 { case free, line, fixed }

  /// The way from one fixed point to the next along sides that stay, as it was: places, the length up to each, and the old edge after it.
  private struct Line {
    var places: [SIMD3<Double>], far: [Double], edges: [Int32]
    /// The piece that the length s lies on.
    func piece(_ s: Double) -> Int {
      var low = 0, high = far.count - 2
      while low < high {
        let middle = (low + high + 1) / 2
        if far[middle] <= s { low = middle } else { high = middle - 1 }
      }
      return low
    }
    func at(_ s: Double) -> SIMD3<Double> {
      let i = piece(s), long = far[i + 1] - far[i]
      return places[i] + (places[i + 1] - places[i]) * (long > 0 ? min(1, max(0, (s - far[i]) / long)) : 0)
    }
    /// Where to cut the piece from a to b: where a point lies when all of the line is cut evenly, if that is near its middle. Cut in
    /// halves only, a line gets up to a third more points than it should have.
    func cut(_ a: Double, _ b: Double, edge: Double) -> Double {
      let long = far[far.count - 1], middle = (a + b) / 2
      var parts = max(1, (long / edge).rounded())
      if long > parts * edge * 4 / 3 { parts += 1 }
      let even = (middle * parts / long).rounded() * long / parts
      return abs(even - middle) < 0.25 * abs(b - a) ? even : middle
    }
  }

  private let mesh: PolyMesh
  private let edge: Double
  private var place: [SIMD3<Double>], role: [Role], origin: [Int32]
  /// The corners at each point, as a chain.
  private var first: [Int32], after: [Int32]
  /// Three to a triangle: its points, the next corner on the same side of another triangle (itself when there is none), the line that
  /// the side lies on (−1: none), and the lengths along it at both ends of the side.
  private var point: [Int32] = [], ring: [Int32] = [], line: [Int32] = [], from: [Double] = [], to: [Double] = []
  private var region: [Int32] = [], isGone: [Bool] = []
  /// How many triangles each region has, and how many even ones of the right size would cover it.
  private var many: [Int] = [], wanted: [Double] = []
  private var lines: [Line] = []
  /// The original triangles by their old corners, and those of each region with their surface.
  private let sources: [SIMD3<Int>], oldFace: [Int32]
  private var members: [[Int32]] = []
  private var surfaces: [Distance] = []
  private var stamp: [Int32], time: Int32 = 0
  private var found: [Int32] = []

  private func next(_ c: Int) -> Int { c % 3 == 2 ? c - 2 : c + 1 }
  private func before(_ c: Int) -> Int { c % 3 == 0 ? c + 2 : c - 1 }
  private var triangles: Int { region.count }

  // MARK: Start

  init(_ mesh: PolyMesh, _ topology: PolyTopology, shown: [Bool]?, edge: Double, _ goOn: () throws -> Void) throws {
    self.mesh = mesh
    self.edge = edge
    var sources = [SIMD3<Int>](), oldFace = [Int32]()
    for f in 0..<mesh.faceCount {
      if f & 4095 == 0 { try goOn() }
      for t in mesh.triangles(of: f) {
        sources.append(t)
        oldFace.append(Int32(f))
      }
    }
    self.sources = sources
    self.oldFace = oldFace
    place = mesh.positions.map { SIMD3<Double>($0) }
    let points = mesh.pointCount, n = sources.count * 3
    origin = (0..<points).map { Int32($0) }
    role = Array(repeating: .free, count: points)
    first = Array(repeating: -1, count: points)
    after = Array(repeating: -1, count: n)
    stamp = Array(repeating: 0, count: points)
    let source = sources.flatMap { [$0.x, $0.y, $0.z] }
    point = source.map { mesh.corners[$0] }
    line = Array(repeating: -1, count: n)
    from = Array(repeating: 0, count: n)
    to = from
    region = Array(repeating: -1, count: sources.count)
    isGone = Array(repeating: false, count: sources.count)
    for c in (0..<n).reversed() { link(c, to: Int(point[c])) }

    let fine = PolyTopology(PolyMesh(positions: mesh.positions, corners: point, starts: (0...sources.count).map { Int32($0 * 3) }))
    ring = (0..<n).map { Int32($0) }
    for c in 0..<n {
      let start = Int(fine.cornerOf[Int(fine.edgeOf[c])])
      if start != c { ring.swapAt(start, c) }
    }

    // Sides that have to stay: where the surface ends or is torn, shows an edge, or its values or groups change.
    let cornerValues = mesh.columns.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .corner }
    let faceValues = mesh.columns.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .face }
    let faceGroups = mesh.groups.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .face }
    let edgeGroups = mesh.groups.sorted { $0.key < $1.key }.map(\.value).filter { $0.domain == .edge }
    func same(_ column: PolyColumn, _ a: Int, _ b: Int) -> Bool {
      let w = column.kind.width
      return a == b || (0..<w).allSatisfy { column.values[a * w + $0] == column.values[b * w + $0] }
    }
    /// Whether the corner values at the two points of a side differ across it: at its start and at its end.
    func differs(_ c: Int, _ t: Int) -> (start: Bool, end: Bool) {
      (cornerValues.contains { !same($0, source[c], source[next(t)]) }, cornerValues.contains { !same($0, source[next(c)], source[t]) })
    }
    // A pole: every face around the point has a value of its own there, as at the ends of a ball's picture.
    var isPole = [Bool](repeating: !cornerValues.isEmpty, count: points)
    for c in 0..<n {
      let t = Int(fine.twin[c])
      if t >= 0, !differs(c, t).start { isPole[Int(point[c])] = false }
    }
    var stays = [Bool](repeating: false, count: n), old = [Int32](repeating: -1, count: n), isTorn = [Bool](repeating: false, count: points)
    for c in 0..<n {
      if c & 4095 == 0 { try goOn() }
      let start = source[c]
      if topology.next[start] == source[next(c)] { old[c] = topology.edgeOf[start] }
      let t = Int(fine.twin[c])
      guard t >= 0 else {
        stays[c] = true
        if Int(ring[c]) != c { isTorn[Int(point[c])] = true; isTorn[Int(point[next(c)])] = true }
        continue
      }
      let e = Int(old[c])
      if e >= 0, shown?[e] == true || edgeGroups.contains(where: { $0.members[e] }) { stays[c] = true; continue }
      let f = Int(oldFace[c / 3]), g = Int(oldFace[t / 3])
      if f != g, faceValues.contains(where: { !same($0, f, g) }) || faceGroups.contains(where: { $0.members[f] != $0.members[g] }) { stays[c] = true; continue }
      // A side that differs only at a pole is no seam: kept, it would leave a fan of needles.
      let (atStart, atEnd) = differs(c, t)
      if (atStart && (atEnd || !isPole[Int(point[c])])) || (atEnd && (atStart || !isPole[Int(point[next(c)])])) { stays[c] = true }
    }

    // Two pieces of surface that touch in one point: the fan does not hold together there.
    var seen = [Bool](repeating: false, count: n), waiting = [Int]()
    for p in 0..<points where first[p] >= 0 && !isTorn[p] {
      var count = 0, c = first[p]
      while c >= 0 { count += 1; c = after[Int(c)] }
      waiting.append(Int(first[p]))
      seen[Int(first[p])] = true
      var reached = 1
      while let k = waiting.popLast() {
        for (side, other) in [(k, true), (before(k), false)] {
          let t = Int(fine.twin[side])
          guard t >= 0 else { continue }
          let m = other ? next(t) : t
          if !seen[m] { seen[m] = true; reached += 1; waiting.append(m) }
        }
      }
      if reached != count { isTorn[p] = true }
    }
    makeLines(stays, old, isTorn)
    try makeRegions(goOn)
  }

  /// Gives every point its role and every side that stays its line.
  private mutating func makeLines(_ stays: [Bool], _ old: [Int32], _ isTorn: [Bool]) {
    var sides = [[Int]](repeating: [], count: place.count)
    for c in point.indices where stays[c] && isFirst(c) {
      sides[Int(point[c])].append(c)
      sides[Int(point[next(c)])].append(c)
    }
    func other(_ c: Int, _ p: Int) -> Int { Int(point[c]) == p ? Int(point[next(c)]) : Int(point[c]) }
    let limit = cos(40.0 * .pi / 180)
    for p in place.indices {
      if isTorn[p] { role[p] = .fixed; continue }
      guard !sides[p].isEmpty else { continue }
      role[p] = .fixed
      guard sides[p].count == 2 else { continue }
      let a = place[p] - place[other(sides[p][0], p)], b = place[other(sides[p][1], p)] - place[p]
      if dot(a, b) >= limit * length(a) * length(b) { role[p] = .line }
    }
    var isDone = [Bool](repeating: false, count: point.count)
    func walk(_ start: Int, _ side: Int) {
      var p = start, c = side
      var way = Line(places: [place[start]], far: [0], edges: [])
      var passed = [(side: Int, from: Int)]()
      while true {
        let q = other(c, p)
        isDone[c] = true
        passed.append((c, p))
        way.places.append(place[q])
        way.far.append(way.far[way.far.count - 1] + distance(place[p], place[q]))
        way.edges.append(old[c])
        guard role[q] == .line else { break }
        let on = sides[q][0] == c ? sides[q][1] : sides[q][0]
        guard !isDone[on] else { break }
        p = q
        c = on
      }
      for (i, step) in passed.enumerated() {
        var k = step.side
        repeat {
          let isForward = Int(point[k]) == step.from
          line[k] = Int32(lines.count)
          from[k] = way.far[isForward ? i : i + 1]
          to[k] = way.far[isForward ? i + 1 : i]
          k = Int(ring[k])
        } while k != step.side
      }
      lines.append(way)
    }
    for p in place.indices where role[p] == .fixed {
      for c in sides[p] where !isDone[c] { walk(p, c) }
    }
    // What is left are rings without a fixed point: the lowest of their points becomes one.
    for p in place.indices where role[p] == .line && !isDone[sides[p][0]] {
      role[p] = .fixed
      walk(p, sides[p][0])
    }
  }

  private mutating func makeRegions(_ goOn: () throws -> Void) throws {
    var waiting = [Int]()
    for start in 0..<triangles where region[start] < 0 {
      let number = Int32(members.count)
      var list = [Int32]()
      region[start] = number
      waiting.append(start)
      while let t = waiting.popLast() {
        list.append(Int32(t))
        if list.count & 4095 == 0 { try goOn() }
        for c in 3 * t..<3 * t + 3 where line[c] < 0 {
          let u = Int(ring[c]) / 3
          if region[u] < 0 { region[u] = number; waiting.append(u) }
        }
      }
      list.sort()
      members.append(list)
    }
    try goOn()
    var made = [Distance?](repeating: nil, count: members.count)
    let old = mesh, sources = sources, members = members
    made.withUnsafeMutableBufferPointer { made in
      nonisolated(unsafe) let made = made
      DispatchQueue.concurrentPerform(iterations: members.count) { r in
        var used = [Int32]()
        used.reserveCapacity(members[r].count * 3)
        for t in members[r] { let s = sources[Int(t)]; used += [old.corners[s.x], old.corners[s.y], old.corners[s.z]] }
        var sorted = used.sorted(), count = 0
        for p in sorted where count == 0 || sorted[count - 1] != p { sorted[count] = p; count += 1 }
        sorted.removeLast(sorted.count - count)
        let corners = used.map { p -> Int32 in
          var low = 0, high = sorted.count - 1
          while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < p { low = middle + 1 } else { high = middle }
          }
          return Int32(low)
        }
        made[r] = Distance(PolyMesh(positions: sorted.map { old.positions[Int($0)] }, corners: corners, starts: (0...members[r].count).map { Int32($0 * 3) }))
      }
    }
    surfaces = made.map { $0! }
    many = members.map(\.count)
    wanted = members.map { list in
      list.reduce(0) { sum, t in
        let s = sources[Int(t)], a = place[Int(mesh.corners[s.x])], b = place[Int(mesh.corners[s.y])], c = place[Int(mesh.corners[s.z])]
        return sum + length(cross(b - a, c - a)) / 2
      } / (3.0.squareRoot() / 4 * edge * edge)
    }
  }

  // MARK: Arrays

  private mutating func link(_ c: Int, to p: Int) {
    after[c] = first[p]
    first[p] = Int32(c)
  }

  private mutating func unlink(_ c: Int, from p: Int) {
    if first[p] == c { first[p] = after[c]; return }
    var k = Int(first[p])
    while after[k] != c { k = Int(after[k]) }
    after[k] = after[c]
  }

  private mutating func set(_ c: Int, _ p: Int) {
    unlink(c, from: Int(point[c]))
    point[c] = Int32(p)
    link(c, to: p)
  }

  /// Whether this corner stands for its side: the lowest of those that lie on it.
  private func isFirst(_ c: Int) -> Bool {
    var k = Int(ring[c])
    while k != c {
      if k < c { return false }
      k = Int(ring[k])
    }
    return true
  }

  private func previous(_ c: Int) -> Int {
    var k = c
    while ring[k] != c { k = Int(ring[k]) }
    return k
  }

  /// What the side of one corner has goes to another, which has nothing.
  private mutating func move(_ c: Int, to d: Int) {
    if ring[c] == c {
      ring[d] = Int32(d)
    } else {
      ring[previous(c)] = Int32(d)
      ring[d] = ring[c]
    }
    line[d] = line[c]
    from[d] = from[c]
    to[d] = to[c]
  }

  private mutating func addTriangle(_ a: Int, _ b: Int, _ c: Int, region r: Int32) -> Int {
    let k = point.count
    for p in [a, b, c] {
      ring.append(Int32(point.count))
      point.append(Int32(p))
      line.append(-1)
      from.append(0)
      to.append(0)
      after.append(-1)
      link(point.count - 1, to: p)
    }
    region.append(r)
    isGone.append(false)
    many[Int(r)] += 1
    return k
  }

  private func squared(_ c: Int) -> Double { distance_squared(place[Int(point[c])], place[Int(point[next(c)])]) }

  private func nearest(_ p: SIMD3<Double>, _ r: Int32) -> SIMD3<Double> { surfaces[Int(r)].nearest(p)?.place ?? p }

  // MARK: Rounds

  mutating func run(_ goOn: () throws -> Void) throws {
    for _ in 0..<10 {
      try split(goOn)
      try collapse(goOn)
      try flip(goOn)
      for _ in 0..<3 { try relax(goOn) }
    }
  }

  private mutating func split(_ goOn: () throws -> Void) throws {
    let most = edge * edge * 16 / 9
    var long = [(size: Double, corner: Int32)](), halves = [(Int, Int, Bool)]()
    for _ in 0..<40 {
      try goOn()
      long.removeAll(keepingCapacity: true)
      for c in point.indices where !isGone[c / 3] {
        let size = squared(c)
        if size > most, isFirst(c) { long.append((size, Int32(c))) }
      }
      if long.isEmpty { return }
      long.sort { $0.size > $1.size || ($0.size == $1.size && $0.corner < $1.corner) }
      var turns = 0
      for (size, corner) in long {
        turns += 1
        if turns & 4095 == 0 { try goOn() }
        let c = Int(corner)
        // What has been cut in this pass is shorter now.
        guard squared(c) == size else { continue }
        var k = c, isLongest = true
        repeat {
          if squared(next(k)) > size || squared(before(k)) > size { isLongest = false; break }
          k = Int(ring[k])
        } while k != c
        if isLongest { cut(c, &halves) }
      }
      try PolyMesh.checkSize(place.count)
    }
  }

  /// A new point in the middle of a side or near it, and each triangle beside it in two.
  private mutating func cut(_ c: Int, _ halves: inout [(Int, Int, Bool)]) {
    let p = point[c], q = point[next(c)], l = Int(line[c]), middle = l >= 0 ? lines[l].cut(from[c], to[c], edge: edge) : 0
    var count = 0, isForwardOnly = true, k = c
    repeat {
      count += 1
      if k != c, point[k] == p { isForwardOnly = false }
      k = Int(ring[k])
    } while k != c
    let isTorn = count > 2 || !isForwardOnly
    let m = place.count
    let halfway = (place[Int(p)] + place[Int(q)]) / 2
    place.append(l >= 0 ? lines[l].at(middle) : nearest(halfway, region[c / 3]))
    role.append(isTorn ? .fixed : l >= 0 ? .line : .free)
    origin.append(-1)
    first.append(-1)
    stamp.append(0)
    halves.removeAll(keepingCapacity: true)
    k = c
    repeat {
      let kn = next(k), kp = before(k), end = Int(point[kn]), third = Int(point[kp]), isForward = point[k] == p
      let n = addTriangle(m, end, third, region: region[k / 3])
      move(kn, to: n + 1)
      set(kn, m)
      ring[kn] = Int32(n + 2)
      ring[n + 2] = Int32(kn)
      line[kn] = -1
      line[n] = line[k]
      from[n] = middle
      to[n] = to[k]
      to[k] = from[n]
      halves.append((k, n, isForward))
      k = Int(ring[k])
    } while k != c
    // The sides of each half among themselves: a triangle that ran the other way has its two the other way round.
    for isStart in [true, false] {
      for i in halves.indices {
        let a = halves[i], b = halves[(i + 1) % halves.count]
        ring[a.2 == isStart ? a.0 : a.1] = Int32(b.2 == isStart ? b.0 : b.1)
      }
    }
  }

  /// How short a side has to be to be closed, squared. Halves of halves can fill a region with triangles that are all a little too small
  /// and hold each other so: where there are too many of them, any side that is shorter than it should be is closed.
  private func least(_ c: Int) -> Double { edge * edge * (isCrowded(c) ? 1 : 0.64) }
  private func isCrowded(_ c: Int) -> Bool { line[c] < 0 && Double(many[Int(region[c / 3])]) > 1.05 * wanted[Int(region[c / 3])] }

  private mutating func collapse(_ goOn: () throws -> Void) throws {
    var short = [(size: Double, corner: Int32)]()
    for c in point.indices where !isGone[c / 3] {
      let size = squared(c)
      if size < least(c), isFirst(c) { short.append((size, Int32(c))) }
    }
    short.sort { $0.size < $1.size || ($0.size == $1.size && $0.corner < $1.corner) }
    var turns = 0
    for (_, corner) in short {
      turns += 1
      if turns & 4095 == 0 { try goOn() }
      let c = Int(corner)
      if !isGone[c / 3], squared(c) < least(c) { close(c) }
    }
  }

  private func isOpen(_ p: Int) -> (count: Int, open: Bool) {
    var c = Int(first[p]), count = 0, open = false
    while c >= 0 {
      count += 1
      if ring[c] == c || ring[before(c)] == before(c) { open = true }
      c = Int(after[c])
    }
    return (count, open)
  }

  /// Whether the triangles at u that stay would still look the same way, with u (and v, when it moves along) at the new place, and no side of
  /// theirs would be longer than `most`, squared.
  private func keepsShape(_ u: Int, _ v: Int, _ new: SIMD3<Double>, _ most: Double) -> Bool {
    var c = Int(first[u])
    while c >= 0 {
      let a = Int(point[next(c)]), b = Int(point[before(c)])
      if a != v, b != v {
        let pa = place[a], pb = place[b], old = cross(pa - place[u], pb - place[u]), now = cross(pa - new, pb - new)
        let size = length(now), was = length(old)
        if dot(old, now) < 0.25 * size * was { return false }
        if size < was, size < 1e-3 * max(distance_squared(pa, pb), max(distance_squared(pa, new), distance_squared(pb, new))) { return false }
        if distance_squared(pa, new) > most || distance_squared(pb, new) > most { return false }
      }
      c = Int(after[c])
    }
    return true
  }

  /// Closes a side: one of its points goes into the other, and the triangles beside it go.
  private mutating func close(_ side: Int) {
    var u = Int(point[side]), v = Int(point[next(side)])
    let stays = line[side] >= 0
    if stays {
      guard role[u] == .line || role[v] == .line else { return }
      if role[u] != .line || (role[v] == .line && u < v) { swap(&u, &v) }
    } else {
      guard role[u] == .free || role[v] == .free else { return }
      if role[u] != .free || (role[v] == .free && u < v) { swap(&u, &v) }
    }
    let isMiddle = role[u] == role[v]
    let l = Int(line[side])
    var s = Int(point[side]) == v ? from[side] : to[side]
    var new = place[v]
    if isMiddle {
      if stays {
        s = (from[side] + to[side]) / 2
        new = lines[l].at(s)
      } else {
        new = nearest((place[u] + place[v]) / 2, region[side / 3])
      }
    }

    // The two may only have those neighbours in common that are across from the side.
    var beside = 0, k = side
    repeat {
      beside += 1
      let third = Int(point[before(k)]), around = isOpen(third)
      if around.count <= (around.open ? 1 : 3) { return }
      if line[next(k)] >= 0, line[before(k)] >= 0 { return }
      k = Int(ring[k])
    } while k != side
    guard beside <= 2 else { return }
    time += 1
    var c = Int(first[v])
    while c >= 0 {
      stamp[Int(point[next(c)])] = time
      stamp[Int(point[before(c)])] = time
      c = Int(after[c])
    }
    var common = 0
    c = Int(first[u])
    while c >= 0 {
      for q in [Int(point[next(c)]), Int(point[before(c)])] where stamp[q] == time {
        stamp[q] = 0
        common += 1
      }
      c = Int(after[c])
    }
    let most = edge * edge * (isCrowded(side) ? 2.56 : 16.0 / 9)
    guard common == beside, keepsShape(u, v, new, most), !isMiddle || keepsShape(v, u, new, most) else { return }

    if stays {
      slide(u, to: s)
      if isMiddle { slide(v, to: s) }
    }
    place[v] = new
    var gone = [Int]()
    k = side
    repeat {
      gone.append(k)
      k = Int(ring[k])
    } while k != side
    var joined = [(side: Int, start: Int32, line: Int32, from: Double, to: Double)]()
    for k in gone {
      // The side at u and the side at v become one.
      let one = next(k), two = before(k)
      let atU = point[one] == u || point[next(one)] == u ? one : two, atV = atU == one ? two : one
      let kept = line[atU] >= 0 ? atU : atV
      let start = point[kept] == u ? Int32(v) : point[kept], data = (start: start, line: line[kept], from: from[kept], to: to[kept])
      let a = ring[atU] == atU ? -1 : Int(ring[atU]), b = ring[atV] == atV ? -1 : Int(ring[atV])
      for x in [atU, atV] where ring[x] != x {
        ring[previous(x)] = ring[x]
        ring[x] = Int32(x)
      }
      if a >= 0, b >= 0 { ring.swapAt(a, b) }
      let left = a >= 0 ? a : b
      if left >= 0 { joined.append((left, data.start, data.line, data.from, data.to)) }
    }
    for k in gone {
      let t = k / 3
      isGone[t] = true
      many[Int(region[t])] -= 1
      for x in 3 * t..<3 * t + 3 { unlink(x, from: Int(point[x])) }
    }
    while first[u] >= 0 { set(Int(first[u]), v) }
    for data in joined {
      var m = data.side
      repeat {
        let isForward = point[m] == data.start
        line[m] = data.line
        from[m] = isForward ? data.from : data.to
        to[m] = isForward ? data.to : data.from
        m = Int(ring[m])
      } while m != data.side
    }
  }

  /// Gives the sides that stay at a point on a line its new length along it.
  private mutating func slide(_ p: Int, to s: Double) {
    var c = Int(first[p])
    while c >= 0 {
      if line[c] >= 0 { from[c] = s }
      if line[before(c)] >= 0 { to[before(c)] = s }
      c = Int(after[c])
    }
  }

  // MARK: Flip

  private mutating func flip(_ goOn: () throws -> Void) throws {
    for _ in 0..<10 {
      try goOn()
      var flipped = false
      for c in point.indices {
        if c & 4095 == 0 { try goOn() }
        if !isGone[c / 3], line[c] < 0, c < ring[c], turn(c) { flipped = true }
      }
      if !flipped { break }
    }
  }

  /// Turns a side to the other diagonal of its two triangles, when the angles across from it say that it is the wrong one.
  private mutating func turn(_ c: Int) -> Bool {
    let d = Int(ring[c])
    guard Int(ring[d]) == c, point[d] == point[next(c)], point[c] == point[next(d)] else { return false }
    let cn = next(c), cp = before(c), dn = next(d), dp = before(d)
    let u = Int(point[c]), v = Int(point[d]), a = Int(point[cp]), b = Int(point[dp])
    guard a != b else { return false }
    let pu = place[u], pv = place[v], pa = place[a], pb = place[b]
    func angle(_ at: SIMD3<Double>) -> Double { atan2(length(cross(pu - at, pv - at)), dot(pu - at, pv - at)) }
    guard angle(pa) + angle(pb) > .pi + 1e-6 else { return false }
    var k = Int(first[a])
    while k >= 0 {
      if point[next(k)] == b || point[before(k)] == b { return false }
      k = Int(after[k])
    }
    let one = cross(pv - pu, pa - pu), two = cross(pu - pv, pb - pv), three = cross(pu - pa, pb - pa), four = cross(pv - pb, pa - pb)
    let long = distance_squared(pa, pb)
    for (new, side) in [(three, max(distance_squared(pa, pu), distance_squared(pu, pb))), (four, max(distance_squared(pb, pv), distance_squared(pv, pa)))] {
      let size = length(new)
      guard size > 1e-3 * max(long, side), dot(new, one) > 0.5 * size * length(one), dot(new, two) > 0.5 * size * length(two) else { return false }
    }
    // (u v a) and (v u b) become (u b a) and (v a b): two sides move, the other two stay where they are.
    ring[c] = Int32(c)
    ring[d] = Int32(d)
    move(dn, to: c)
    move(cn, to: d)
    set(cn, b)
    set(dn, a)
    ring[cn] = Int32(dn)
    ring[dn] = Int32(cn)
    line[cn] = -1
    line[dn] = -1
    return true
  }

  // MARK: Relax

  /// Where a point would like to be: its place, and for one on a line its length along it (else −1).
  private func wish(_ p: Int) -> (place: SIMD3<Double>, s: Double)? {
    guard first[p] >= 0, role[p] != .fixed else { return nil }
    var c = Int(first[p])
    if role[p] == .free {
      let here = place[p], r = region[c / 3]
      var sum = SIMD3<Double>.zero, normal = sum, count = 0.0
      while c >= 0 {
        let a = place[Int(point[next(c)])], b = place[Int(point[before(c)])]
        sum += a
        count += 1
        normal += cross(a - here, b - here)
        c = Int(after[c])
      }
      var way = sum / count - here
      let size = length_squared(normal)
      if size > 0 { way -= normal * (dot(way, normal) / size) }
      return (nearest(here + way, r), -1)
    }
    var one = -1, s = 0.0, l = -1
    while c >= 0 {
      for (side, q, at) in [(c, Int(point[next(c)]), to[c]), (before(c), Int(point[before(c)]), from[before(c)])] where line[side] >= 0 {
        if one < 0 {
          (one, s, l) = (q, at, Int(line[side]))
        } else if q != one {
          let middle = (s + at) / 2
          return (lines[l].at(middle), middle)
        }
      }
      c = Int(after[c])
    }
    return nil
  }

  private func wishes() -> [(place: SIMD3<Double>, s: Double)?] {
    var out = [(place: SIMD3<Double>, s: Double)?](repeating: nil, count: place.count)
    let me = self
    out.withUnsafeMutableBufferPointer { out in
      nonisolated(unsafe) let out = out
      let many = out.count, step = 1024
      DispatchQueue.concurrentPerform(iterations: (many + step - 1) / step) { part in
        for p in part * step..<min(many, (part + 1) * step) { out[p] = me.wish(p) }
      }
    }
    return out
  }

  private mutating func relax(_ goOn: () throws -> Void) throws {
    try goOn()
    let targets = wishes()
    for p in targets.indices {
      if p & 4095 == 0 { try goOn() }
      guard let target = targets[p] else { continue }
      var c = Int(first[p]), turns = false
      while c >= 0 {
        let a = place[Int(point[next(c)])], b = place[Int(point[before(c)])]
        let old = cross(a - place[p], b - place[p]), now = cross(a - target.place, b - target.place)
        if dot(old, now) <= 0, length_squared(old) > 0 { turns = true; break }
        c = Int(after[c])
      }
      if turns { continue }
      place[p] = target.place
      if target.s >= 0 { slide(p, to: target.s) }
    }
  }

  // MARK: Result

  func isUneven() -> Bool {
    var alive = 0, small = 0
    let least = edge * edge / 4
    for t in 0..<triangles where !isGone[t] {
      alive += 1
      if (3 * t..<3 * t + 3).contains(where: { squared($0) < least }) { small += 1 }
    }
    return small * 50 > alive
  }

  /// The nearest place of one original triangle: how much of each of its corners there is in it.
  private func share(of p: SIMD3<Double>, in s: SIMD3<Int>) -> SIMD3<Double> {
    let a = SIMD3<Double>(mesh.positions[Int(mesh.corners[s.x])]), b = SIMD3<Double>(mesh.positions[Int(mesh.corners[s.y])])
    let c = SIMD3<Double>(mesh.positions[Int(mesh.corners[s.z])]), n = cross(b - a, c - a), size = length_squared(n)
    if size > 0 {
      let v = dot(cross(p - a, c - a), n) / size, w = dot(cross(b - a, p - a), n) / size, share = SIMD3(1 - v - w, v, w)
      if share.min() >= 0 { return share }
    }
    func side(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> (part: Double, far: Double) {
      let way = b - a, long = length_squared(way), part = long > 0 ? min(1, max(0, dot(p - a, way) / long)) : 0
      return (part, distance_squared(p, a + way * part))
    }
    let ab = side(a, b), bc = side(b, c), ca = side(c, a)
    return ab.far <= bc.far && ab.far <= ca.far ? [1 - ab.part, ab.part, 0] : bc.far <= ca.far ? [0, 1 - bc.part, bc.part] : [ca.part, 0, 1 - ca.part]
  }

  /// The old triangle that is nearest to a place in a region.
  private func original(_ p: SIMD3<Double>, _ r: Int32) -> Int {
    Int(members[Int(r)][surfaces[Int(r)].nearest(p)?.triangle ?? 0])
  }

  /// What a corner of the result has of the three corners of an old triangle, the one that it has most of first.
  private struct Mix { var corners = SIMD3<Int>.zero, share = SIMD3<Float>(1, 0, 0) }

  /// For each corner of the triangles that are left, and the old face for each of these.
  private func mixes(_ alive: [Int]) -> (corners: [Mix], faces: [Int32]) {
    var corners = [Mix](repeating: Mix(), count: alive.count * 3), faces = [Int32](repeating: 0, count: alive.count)
    let me = self
    corners.withUnsafeMutableBufferPointer { corners in
      faces.withUnsafeMutableBufferPointer { faces in
        nonisolated(unsafe) let corners = corners, faces = faces
        let many = alive.count, step = 512
        DispatchQueue.concurrentPerform(iterations: (many + step - 1) / step) { part in
          for i in part * step..<min(many, (part + 1) * step) {
            let t = alive[i], r = me.region[t]
            let a = me.place[Int(me.point[3 * t])], b = me.place[Int(me.point[3 * t + 1])], c = me.place[Int(me.point[3 * t + 2])], middle = (a + b + c) / 3
            faces[i] = me.oldFace[me.original(middle, r)]
            for (k, p) in [a, b, c].enumerated() {
              // A little into the triangle: on a seam that is the side that it belongs to.
              let old = me.sources[me.original(p + (middle - p) * 1e-3, r)], share = me.share(of: p, in: old)
              let most = share.x >= share.y && share.x >= share.z ? 0 : share.y >= share.z ? 1 : 2, two = (most + 1) % 3, three = (most + 2) % 3
              corners[3 * i + k] = Mix(corners: [old[most], old[two], old[three]], share: SIMD3<Float>(Float(share[most]), Float(share[two]), Float(share[three])))
            }
          }
        }
      }
    }
    return (corners, faces)
  }

  func finished(by operation: UInt64, _ goOn: () throws -> Void) throws -> PolyMesh {
    let alive = (0..<triangles).filter { !isGone[$0] }
    try goOn()
    let (corners, faces) = mixes(alive)
    try goOn()
    var builder = PolyBuilder(mesh), number = [Int32](repeating: -1, count: place.count)
    let points = mesh.columns.filter { $0.value.domain == .point }, groups = mesh.groups.filter { $0.value.domain == .point }
    let takesValues = !points.isEmpty || !groups.isEmpty
    // Laid otherwise, they are others: what was picked of them by hand is then not found, rather than found at another place.
    let operation = PolyID.made(by: operation, from: UInt64(place.indices.count { first[$0] >= 0 }))
    // The points that are not old ones kept as they were: their number in the result, and what they are made of.
    var made = [(point: Int, old: SIMD3<Int>, share: SIMD3<Float>)]()
    for p in place.indices where first[p] >= 0 {
      if p & 4095 == 0 { try goOn() }
      let at = SIMD3<Float>(place[p])
      if origin[p] >= 0, role[p] == .fixed {
        number[p] = builder.point(Int(origin[p]), at: at)
        continue
      }
      var old = SIMD3<Int>(repeating: 0), share = SIMD3<Float>(1, 0, 0)
      if takesValues {
        let s = sources[original(place[p], region[Int(first[p]) / 3])]
        old = [Int(mesh.corners[s.x]), Int(mesh.corners[s.y]), Int(mesh.corners[s.z])]
        share = SIMD3<Float>(self.share(of: place[p], in: s))
      }
      number[p] = builder.point(old.x, at: at, id: PolyID.made(by: operation, from: PolyID.number(p)))
      if takesValues { made.append((Int(number[p]), old, share)) }
    }
    for (i, t) in alive.enumerated() {
      if i & 4095 == 0 { try goOn() }
      for k in 0..<3 {
        let c = 3 * t + k, mix = corners[3 * i + k]
        let old = line[c] >= 0 ? lines[Int(line[c])].edges[lines[Int(line[c])].piece((from[c] + to[c]) / 2)] : -1
        builder.corner(number[Int(point[c])], in: mix.corners, share: mix.share, edge: old)
      }
      builder.endFace(Int(faces[i]), id: PolyID.made(by: operation, from: PolyID.number(t), 1))
    }
    var out = builder.finished()
    for (name, column) in points {
      let w = column.kind.width
      for m in made {
        for k in 0..<w { out.columns[name]!.values[m.point * w + k] = (0..<3).reduce(0) { $0 + column.values[m.old[$1] * w + k] * m.share[$1] } }
      }
    }
    for (name, group) in groups {
      for m in made { out.groups[name]!.members[m.point] = (0..<3).reduce(0) { $0 + (group.members[m.old[$1]] ? m.share[$1] : 0) } >= 0.5 }
    }
    return out
  }
}
