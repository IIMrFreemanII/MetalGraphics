import Foundation
import simd

/// Two coordinates over the surface that run along the directions, a whole number apart from one row of quads to the next.
///
/// The surface is cut open into one flat piece. Across a cut the coordinates go on after a number of quarter turns and
/// a shift, and that shift is whole: so the rows meet there, and nothing of the cut is left to see.
struct WholeGrid {
  let mesh: TriangleMesh
  let valence: [Int], edge: Double
  /// The first direction in each face, turned so that it agrees with its neighbours' except across the cuts.
  var angle: [Double]
  /// Across each edge, from left to right: quarter turns 0–3, and the shift.
  var quarters: [Int], shift: [C2], isCut: [Bool]
  /// Every corner's point of the cut surface.
  var label: [SIMD3<Int32>]
  /// The coordinates of those points.
  var place: [C2]
  /// Each of them is `factor` × a free value + shifts; −1 has no free value.
  var free: [Int32], factor: [C2], freeCount: Int
  /// The slope of a coordinate from each corner's value.
  let slope: [(V3, V3, V3)]

  /// How much of its area each triangle has in the coordinates, as it should: 1. Below 0 it is folded over.
  func ratio(_ f: Int) -> Double {
    let l = label[f], a = place[Int(l.x)]
    return across(place[Int(l.y)] - a, place[Int(l.z)] - a) / 2 * edge * edge / mesh.area[f]
  }
  var folded: Int { mesh.triangles.indices.count { ratio($0) <= 0 } }

  init?(_ mesh: TriangleMesh, _ directions: Directions, lines: [GuideLine], edge: Double) {
    self.mesh = mesh
    self.edge = edge
    valence = directions.valence
    let count = mesh.triangles.count, edges = mesh.from.count, points = mesh.points.count
    func isBreak(_ v: Int) -> Bool { directions.valence[v] != 4 }

    // MARK: The cuts: what a tree of the faces leaves, less the ends that lead to no break.
    var isCut = [Bool](repeating: true, count: edges)
    func reachable(_ allowed: (Int) -> Bool, _ visit: (Int, Int, Int) -> Void) -> Int {
      var seen = [Bool](repeating: false, count: count), todo = [0], next = 0
      seen[0] = true
      while next < todo.count {
        let f = todo[next]
        next += 1
        for k in 0..<3 {
          let g = Int(mesh.beyond[f][k]), e = Int(mesh.edge[f][k])
          if seen[g] || !allowed(e) { continue }
          seen[g] = true
          visit(f, g, e)
          todo.append(g)
        }
      }
      return todo.count
    }
    _ = reachable({ _ in true }) { isCut[$2] = false }
    var degree = [Int](repeating: 0, count: points), cutsAt = [Int: [Int]]()
    for e in 0..<edges where isCut[e] {
      for v in [Int(mesh.from[e]), Int(mesh.to[e])] {
        degree[v] += 1
        cutsAt[v, default: []].append(e)
      }
    }
    var todo = (0..<points).filter { degree[$0] == 1 && !isBreak($0) }
    while let v = todo.popLast() {
      guard degree[v] == 1, let e = cutsAt[v]!.first(where: { isCut[$0] }) else { continue }
      isCut[e] = false
      let u = Int(mesh.from[e]) + Int(mesh.to[e]) - v
      degree[v] = 0
      degree[u] -= 1
      if degree[u] == 1, !isBreak(u) { todo.append(u) }
    }
    var turns = [Int](repeating: 0, count: count)
    guard reachable({ !isCut[$0] }, { f, g, e in turns[g] = turns[f] + (Int(mesh.left[e]) == f ? directions.quarters[e] : -directions.quarters[e]) }) == count else { return nil }
    let angle = (0..<count).map { directions.angle[$0] + Double(turns[$0]) * .pi / 2 }
    let quarters = (0..<edges).map { (directions.quarters[$0] + turns[Int(mesh.left[$0])] - turns[Int(mesh.right[$0])]) & 3 }
    guard (0..<edges).allSatisfy({ isCut[$0] || quarters[$0] == 0 }) else { return nil }

    // MARK: Runs of cuts between the places where they meet or end. Each has one shift.
    func isNode(_ v: Int) -> Bool { degree[v] > 0 && (degree[v] != 2 || isBreak(v)) }
    var run = [Int](repeating: -1, count: edges), forward = [Bool](repeating: false, count: edges), runs = 0
    for v in 0..<points where isNode(v) {
      for start in cutsAt[v]! where isCut[start] && run[start] < 0 {
        var u = v, e = start
        while true {
          run[e] = runs
          forward[e] = Int(mesh.from[e]) == u
          u = Int(mesh.from[e]) + Int(mesh.to[e]) - u
          if isNode(u) { break }
          e = cutsAt[u]!.first { isCut[$0] && run[$0] < 0 }!
        }
        runs += 1
      }
    }
    guard (0..<edges).allSatisfy({ !isCut[$0] || run[$0] >= 0 }) else { return nil }
    /// Leaving face f across a cut: the coordinates there are turned by the quarters, plus the factor × the run's shift.
    func crossing(_ e: Int, from f: Int) -> (Int, C2) {
      let out = Int(mesh.left[e]) == f, q = (out ? quarters[e] : -quarters[e]) & 3
      return out == forward[e] ? (q, C2(1, 0)) : (q, -turned(C2(1, 0), q))
    }

    // MARK: The points of the cut surface, each from a free value and the shifts between it and its first copy.
    typealias Terms = [(Int32, C2)]   // unknown, factor
    func adding(_ t: Terms, _ k: Int32, _ c: C2) -> Terms {
      var t = t
      if let i = t.firstIndex(where: { $0.0 == k }) {
        t[i].1 += c
        if simd_length_squared(t[i].1) < 1e-18 { t.remove(at: i) }
      } else { t.append((k, c)) }
      return t
    }
    var label = [SIMD3<Int32>](repeating: .zero, count: count), terms = [Terms](), free = [Int32](), factor = [C2](), freeCount = 0
    var loops = [Terms](), breakLabels = [Int](), pin = 0
    for v in 0..<points {
      let around = mesh.corners(v)
      guard let some = around.first else { continue }
      func next(_ h: Int) -> (Int, Int) {
        // The next corner round the point, counterclockwise, and the edge on the way.
        let f = h / 3, side = (h % 3 + 2) % 3, g = Int(mesh.beyond[f][side])
        let k = Int(mesh.triangles[g].x) == v ? 0 : Int(mesh.triangles[g].y) == v ? 1 : 2
        return (3 * g + k, Int(mesh.edge[f][side]))
      }
      var h = Int(some)
      if degree[v] > 0 {
        while true {
          let (g, e) = next(h)
          h = g
          if isCut[e] { break }
        }
      }
      let start = h, first = free.count
      var quarter = 0, shifts = Terms(), copies = [(Int, Terms)]()
      copies.append((0, []))
      repeat {
        label[h / 3][h % 3] = Int32(first + copies.count - 1)
        let (g, e) = next(h)
        if isCut[e] {
          let (q, c) = crossing(e, from: h / 3)
          quarter = (quarter + q) & 3
          shifts = shifts.map { ($0.0, turned($0.1, q)) }
          shifts = adding(shifts, Int32(run[e]), c)
          if g != start { copies.append((quarter, shifts)) }
        }
        h = g
      } while h != start
      if quarter == 0 {
        if isBreak(v) { return nil }
        if !shifts.isEmpty { loops.append(shifts) }
        for (q, t) in copies {
          free.append(Int32(freeCount))
          factor.append(turned(C2(1, 0), q))
          terms.append(t)
        }
        freeCount += 1
      } else {
        // Going round turns it: only one place stays where it is.
        let one = C2(1, 0) - turned(C2(1, 0), quarter), inverse = mirrored(one) / simd_length_squared(one)
        for (q, t) in copies {
          var all = t
          for (k, c) in shifts { all = adding(all, k, turned(times(c, inverse), q)) }
          breakLabels.append(free.count)
          free.append(-1)
          factor.append(.zero)
          terms.append(all)
        }
      }
    }
    if let some = breakLabels.first { pin = some }
    let labels = free.count
    // Unknowns: the free values, then the shifts, complex; then what each stretch of a guide keeps.
    func unknowns(_ l: Int) -> Terms { (free[l] >= 0 ? [(free[l], factor[l])] : []) + terms[l].map { ($0.0 + Int32(freeCount), $0.1) } }
    let expanded = (0..<labels).map(unknowns), complex = freeCount + runs

    // MARK: The guides: along each stretch that runs with the directions, the coordinate across it stays the same.
    struct Sample { var terms: Terms; var stretch: Int; var alongFirst: Bool }
    var samples = [Sample](), stretches = 0
    let within = 12 * Double.pi / 180, whole = mesh.area.reduce(0, +)
    for line in lines {
      let n = line.points.count, least = max(4 * edge, whole.squareRoot() / 40)
      let from = (0..<n).map { i -> (Int, Bool) in
        let over = mesh.angle(line.along[i], Int(line.faces[i])) - angle[Int(line.faces[i])], q = (over / (.pi / 2)).rounded()
        return (Int(q), abs(over - q * .pi / 2) < within)
      }
      // A closed line may go on past its first point.
      var stretch = [[Int]](), current = [Int]()
      for i in 0..<n { if from[i].1 { current.append(i) } else if !current.isEmpty { stretch.append(current); current = [] } }
      if !current.isEmpty { stretch.append(current) }
      if line.closed, stretch.count > 1, stretch[0].first == 0, stretch.last!.last == n - 1 { stretch[0] = stretch.removeLast() + stretch[0] }
      for places in stretch where Double(places.count - 1) * line.step >= least {
        var q = 0, shifts = Terms(), f = Int(line.faces[places[0]])   // place in the first face = turned back by q, plus the shifts
        let alongFirst = from[places[0]].0 & 1 == 0
        for (n, i) in places.enumerated() where n % 2 == 0 {
          let g = Int(line.faces[i])
          if g != f {
            guard let way = Self.way(mesh, f, g) else { break }
            for (a, e) in way where isCut[e] {
              let (m, c) = crossing(e, from: a)
              // There = i^m here + c t, so here = i^−m (there − c t).
              q = (q - m) & 3
              for (k, c) in [(Int32(run[e]), c)] { shifts = adding(shifts, k + Int32(freeCount), -turned(c, q)) }
            }
            f = g
          }
          var row = shifts
          for k in 0..<3 { for (u, c) in expanded[Int(label[f][k])] { row = adding(row, u, turned(c, q) * line.weights[i][k]) } }
          samples.append(Sample(terms: row, stretch: stretches, alongFirst: alongFirst))
        }
        stretches += 1
      }
    }

    // MARK: The energy: how far the slopes of the coordinates are from the directions.
    let size = 2 * complex + stretches
    var entries = SparseEntries(count: size), right = [Double](repeating: 0, count: size), slopes = [(V3, V3, V3)]()
    entries.rows.reserveCapacity(count * 14)
    entries.columns.reserveCapacity(count * 14)
    entries.values.reserveCapacity(count * 14)
    slopes.reserveCapacity(count)
    /// weight × Re(conj(a·y) (b·y)) for two complex rows, one half of it.
    func pair(_ a: Terms, _ b: Terms, _ weight: Double) {
      for (i, x) in a {
        for (j, y) in b {
          let c = times(mirrored(x), y) * weight, i = Int(i) * 2, j = Int(j) * 2
          if i > j {
            entries.add(i, j, c.x)
            entries.add(i + 1, j + 1, c.x)
            if c.y != 0 {
              entries.add(i, j + 1, -c.y)
              entries.add(i + 1, j, c.y)
            }
          } else if i == j {
            entries.add(i, i, c.x)
            entries.add(i + 1, i + 1, c.x)
            entries.add(i + 1, i, c.y)
          }
        }
      }
    }
    for f in 0..<count {
      let t = mesh.triangles[f], up = mesh.normal[f], area = mesh.area[f], p = (mesh.points[Int(t.x)], mesh.points[Int(t.y)], mesh.points[Int(t.z)])
      let g = [cross(up, p.2 - p.1) / (2 * area), cross(up, p.0 - p.2) / (2 * area), cross(up, p.1 - p.0) / (2 * area)]
      slopes.append((g[0], g[1], g[2]))
      let x = mesh.first[f] * cos(angle[f]) + mesh.second[f] * sin(angle[f]), y = cross(up, x)
      for a in 0..<3 {
        let row = expanded[Int(label[f][a])], pulled = C2(dot(g[a], x), dot(g[a], y)) * (area / edge)
        for (i, c) in row {
          let b = times(mirrored(c), pulled)
          right[2 * Int(i)] += b.x
          right[2 * Int(i) + 1] += b.y
        }
        for b in 0..<3 { pair(row, expanded[Int(label[f][b])], area * dot(g[a], g[b])) }
      }
    }
    for i in 0..<size { entries.add(i, i, 1e-9) }
    pair(expanded[pin], expanded[pin], 1)   // the whole may shift: this holds one break at zero
    for sample in samples {
      // Real or imaginary part of the row, less what the stretch keeps.
      var row = [(Int, Double)]()
      for (k, c) in sample.terms {
        row.append((2 * Int(k), sample.alongFirst ? c.y : c.x))
        row.append((2 * Int(k) + 1, sample.alongFirst ? c.x : -c.y))
      }
      row.append((2 * complex + sample.stretch, -1))
      let weight = 50 * 2 * (lines.first?.step ?? edge) / edge
      for (i, x) in row where x != 0 { for (j, y) in row where y != 0 && i >= j { entries.add(i, j, weight * x * y) } }
    }
    var order: SparseSystem.Order?
    guard let system = SparseSystem(entries, order: &order) else { return nil }

    // MARK: What must be whole: both coordinates of every break's copies, what the guides keep, and the shifts.
    enum Kind { case zero, place, guide, shift }
    var wanted = [([(Int, Double)], Kind)]()
    func both(_ t: Terms, _ kind: Kind) {
      wanted.append((t.flatMap { [(2 * Int($0.0), $0.1.x), (2 * Int($0.0) + 1, -$0.1.y)] }.filter { $0.1 != 0 }, kind))
      wanted.append((t.flatMap { [(2 * Int($0.0), $0.1.y), (2 * Int($0.0) + 1, $0.1.x)] }.filter { $0.1 != 0 }, kind))
    }
    for loop in loops { both(loop.map { ($0.0 + Int32(freeCount), $0.1) }, .zero) }
    for l in breakLabels { both(expanded[l], .place) }
    for s in 0..<stretches { wanted.append(([(2 * complex + s, 1)], .guide)) }
    for r in 0..<runs { both([(Int32(freeCount + r), C2(1, 0))], .shift) }
    system.solve(&right)
    let start = wanted.map { row in row.0.reduce(0) { $0 + right[$1.0] * $1.1 } }, n = wanted.count
    var answer = [Double](repeating: 0, count: n * n)   // how each answers a push on another
    for first in stride(from: 0, to: n, by: 32) {
      let some = min(32, n - first)
      var columns = [Double](repeating: 0, count: some * size)
      for j in 0..<some { for (i, x) in wanted[first + j].0 { columns[j * size + i] = x } }
      system.solve(&columns)
      for j in 0..<some { for i in 0..<n { answer[(first + j) * n + i] = wanted[i].0.reduce(0) { $0 + columns[j * size + $1.0] * $1.1 } } }
    }
    var rounding = Rounding(answer: answer, value: start, zero: wanted.map { $0.1 == .zero }, late: wanted.map { $0.1 == .shift })
    guard let goals = rounding.goals() else { return nil }
    // One push for each, that takes all of them there.
    var push = goals.map { $0.1 - start[$0.0] }, dense = [Double](repeating: 0, count: goals.count * goals.count)
    for (a, x) in goals.enumerated() { for (b, y) in goals.enumerated() { dense[a * goals.count + b] = answer[x.0 * n + y.0] } }
    guard solveDense(&dense, &push) else { return nil }
    var extra = [Double](repeating: 0, count: size)
    for (g, p) in zip(goals, push) { for (i, x) in wanted[g.0].0 { extra[i] += x * p } }
    system.solve(&extra)
    let solved = zip(right, extra).map { $0 + $1 }

    // MARK: The coordinates, from whole shifts, so that the two sides of a cut agree exactly.
    func value(_ k: Int) -> C2 { C2(stepped(solved[2 * k], 1 << 13), stepped(solved[2 * k + 1], 1 << 13)) }
    let shiftOf = (0..<runs).map { r -> C2 in value(freeCount + r).rounded(.toNearestOrAwayFromZero) }
    guard (0..<runs).allSatisfy({ simd_length(value(freeCount + $0) - shiftOf[$0]) < 0.01 }) else { return nil }
    var place = [C2](), stray = Scatter()
    let jitter = (0..<freeCount).map { _ in C2(stray.next(), stray.next()) * 1e-6 }
    for l in 0..<labels {
      var w = free[l] >= 0 ? times(factor[l], value(Int(free[l])) + jitter[Int(free[l])]) : .zero
      for (k, c) in terms[l] { w += times(c, shiftOf[Int(k)]) }
      place.append(w)
    }
    for l in breakLabels {
      let near = place[l].rounded(.toNearestOrAwayFromZero)
      guard distance(near, place[l]) < 1e-6 else { return nil }
      place[l] = near
    }
    shift = (0..<edges).map { e in
      guard isCut[e] else { return .zero }
      let t = shiftOf[run[e]]
      return forward[e] ? t : -turned(t, quarters[e])
    }
    self.angle = angle
    self.quarters = quarters
    self.isCut = isCut
    self.label = label
    self.place = place
    self.free = free
    self.factor = factor
    self.freeCount = freeCount
    slope = slopes
  }

  /// The faces and edges crossed on the shortest way from one face to another close by.
  private static func way(_ mesh: TriangleMesh, _ f: Int, _ g: Int) -> [(Int, Int)]? {
    for k in 0..<3 where Int(mesh.beyond[f][k]) == g { return [(f, Int(mesh.edge[f][k]))] }
    var before = [f: (-1, -1)], todo = [f], next = 0
    while next < todo.count, next < 600 {
      let x = todo[next]
      next += 1
      for k in 0..<3 {
        let y = Int(mesh.beyond[x][k])
        if before[y] != nil { continue }
        before[y] = (x, Int(mesh.edge[x][k]))
        if y == g {
          var way = [(Int, Int)](), at = g
          while at != f {
            let b = before[at]!
            way.append(b)
            at = b.0
          }
          return way.reversed()
        }
        todo.append(y)
      }
    }
    return nil
  }
}

/// Small numbers that differ and are the same every time: no point then lies exactly on a line of the grid.
struct Scatter {
  private var state: UInt64 = 0x9E37_79B9_7F4A_7C15
  mutating func next() -> Double {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return Double(state >> 11) / Double(1 << 53) * 2 - 1
  }
}

/// Chooses a whole number for each value in turn, the one closest to whole first, and moves the rest to where the
/// energy is then least.
struct Rounding {
  var answer: [Double], value: [Double]
  let zero, late: [Bool]

  private mutating func fix(_ i: Int, _ goal: Double) {
    let n = value.count, d = answer[i * n + i], by = (goal - value[i]) / d
    var row = [Double](repeating: 0, count: n)
    answer.withUnsafeMutableBufferPointer { a in
      for j in 0..<n { row[j] = a[i * n + j] }
      for k in 0..<n where row[k] != 0 {
        let x = row[k] / d
        for j in 0..<n { a[k * n + j] -= x * row[j] }
      }
    }
    for j in 0..<n { value[j] += row[j] * by }
  }
  private func isFree(_ i: Int) -> Bool { answer[i * value.count + i] > 1e-7 }

  /// Which values are set to what; the others follow from those.
  mutating func goals() -> [(Int, Double)]? {
    var goals = [(Int, Double)]()
    for i in value.indices where zero[i] && isFree(i) {
      fix(i, 0)
      goals.append((i, 0))
    }
    for withLate in [false, true] {
      while true {
        // On an even shape many are equally close, or halfway: the order and the way to round must not hang on last digits.
        let open = value.indices.filter { !zero[$0] && (withLate || !late[$0]) && isFree($0) }
          .map { (stepped(abs(value[$0] - value[$0].rounded()), 1 << 16), $0) }.sorted { $0 < $1 }.map { $0.1 }
        if open.isEmpty { break }
        // A step may leave others that follow from it between two whole numbers: then the next one is tried.
        var found: (Int, Double)?
        search: for i in open.prefix(12) {
          let near = (value[i] + 1e-6).rounded()
          for goal in [near, near + (value[i] > near ? 1 : -1)] {
            let d = answer[i * value.count + i], by = (goal - value[i]) / d
            let good = value.indices.allSatisfy { j in
              let a = answer[i * value.count + j]
              guard !zero[j], answer[j * value.count + j] - a * a / d <= 1e-7 else { return true }
              let v = value[j] + a * by
              return abs(v - v.rounded()) < 1e-3
            }
            if good {
              found = (i, goal)
              break search
            }
          }
        }
        guard let (i, goal) = found else { return nil }
        fix(i, goal)
        goals.append((i, goal))
      }
    }
    return goals
  }
}

/// Solves a small symmetric positive system (Cholesky).
func solveDense(_ a: inout [Double], _ b: inout [Double]) -> Bool {
  let n = b.count
  for j in 0..<n {
    var d = a[j * n + j]
    for k in 0..<j { d -= a[j * n + k] * a[j * n + k] }
    guard d > 0 else { return false }
    d = d.squareRoot()
    a[j * n + j] = d
    for i in j + 1..<max(n, j + 1) {
      var s = a[i * n + j]
      for k in 0..<j { s -= a[i * n + k] * a[j * n + k] }
      a[i * n + j] = s / d
    }
  }
  for i in 0..<n {
    for k in 0..<i { b[i] -= a[i * n + k] * b[k] }
    b[i] /= a[i * n + i]
  }
  for i in (0..<n).reversed() {
    for k in i + 1..<max(n, i + 1) { b[i] -= a[k * n + i] * b[k] }
    b[i] /= a[i * n + i]
  }
  return true
}
