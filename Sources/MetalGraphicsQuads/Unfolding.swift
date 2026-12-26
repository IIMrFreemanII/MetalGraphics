import Foundation
import simd

extension WholeGrid {
  /// Moves the coordinates near folded triangles until none is folded.
  mutating func unfold() {
    for round in 0..<6 {
      // Where there was no room for a break, it takes less and more round it gives way.
      let opened = layBreaksOpen(pow(0.5, Double(round)))
      if !opened.isEmpty {
        // First everything round the opened breaks gives way to them, then all of it evens out.
        var held = Set<Int32>()
        for v in opened { for h in mesh.corners(v) { for k in 0..<3 { held.insert(mesh.triangles[Int(h) / 3][k]) } } }
        smooth(least: 0.02, reaches: [4, 7, 10].map { $0 + 3 * round }, held: held)
      } else if folded == 0 { break }
      smooth(least: 0.12, reaches: [3, 5, 8], held: [])
    }
  }

  /// Where the coordinates round a break fold up instead of going all the way round it, lays them out as a fan.
  private mutating func layBreaksOpen(_ size: Double) -> [Int] {
    var opened = [Int](), moves = [(Int, C2)]()
    for v in valence.indices where valence[v] != 4 {
      // The triangles round it, counterclockwise: how far each corner opens, and where its first side points.
      var fan = [(label: Int, quarters: Int, open: Double, way: Double, length: Double, middle: Int)](), sum = 0.0, out = 0
      let start = Int(mesh.corners(v).first!)
      var h = start
      repeat {
        let f = h / 3, k = h % 3, l = label[f], o = place[Int(l[k])], a = place[Int(l[(k + 1) % 3])] - o, b = place[Int(l[(k + 2) % 3])] - o
        sum += atan2(across(a, b), dot(a, b))
        let side = mesh.points[Int(mesh.triangles[f][(k + 1) % 3])] - mesh.points[v]
        fan.append((Int(l[(k + 1) % 3]), out, mesh.corner(f, k), mesh.angle(side, f) - angle[f], simd_length(side), Int(l[k])))
        let s = (k + 2) % 3, e = Int(mesh.edge[f][s]), g = Int(mesh.beyond[f][s])
        if isCut[e] { out += Int(mesh.left[e]) == f ? quarters[e] : -quarters[e] }
        h = 3 * g + (Int(mesh.triangles[g].x) == v ? 0 : Int(mesh.triangles[g].y) == v ? 1 : 2)
      } while h != start
      if abs(sum / (.pi / 2) - Double(valence[v])) < 0.5 { continue }
      opened.append(v)
      let total = fan.reduce(0) { $0 + $1.open }, scale = Double(valence[v]) * .pi / 2 / total
      var at = 0.0, turn = C2.zero
      for t in fan {
        turn += turning(t.way + t.open / 2 - Double(t.quarters) * .pi / 2 - scale * (at + t.open / 2)) * t.open
        at += t.open
      }
      let first = atan2(turn.y, turn.x)
      at = 0
      for t in fan {
        moves.append((t.label, place[t.middle] + turning(first + scale * at + Double(t.quarters) * .pi / 2) * (size * t.length / edge) - place[t.label]))
        at += t.open
      }
    }
    if opened.isEmpty { return [] }
    var by = [Int32: C2]()
    for (l, d) in moves where free[l] >= 0 && by[free[l]] == nil { by[free[l]] = times(d, mirrored(factor[l])) }
    for l in place.indices where free[l] >= 0 { if let d = by[free[l]] { place[l] += times(d, factor[l]) } }
    return opened
  }

  /// Smooths patches of the coordinates round triangles that keep too little of their area, holding what is round the
  /// patches (after Garanzha and others, 2021: an energy that is finite for folded triangles and lets go of that).
  private mutating func smooth(least: Double, reaches: [Int], held: Set<Int32>) {
    for reach in reaches {
      let bad = mesh.triangles.indices.filter { ratio($0) < least }
      if bad.isEmpty { return }
      var near = Set(bad), rim = bad
      for _ in 0..<reach {
        var wider = [Int]()
        for f in rim { for k in 0..<3 where near.insert(Int(mesh.beyond[f][k])).inserted { wider.append(Int(mesh.beyond[f][k])) } }
        rim = wider
      }
      // Patches that do not touch are smoothed apart.
      var patches = [[Int]](), left = near
      for f in near.sorted() where left.contains(f) {
        var patch = [f], next = 0
        left.remove(f)
        while next < patch.count {
          for k in 0..<3 { if let g = left.remove(Int(mesh.beyond[patch[next]][k])) { patch.append(g) } }
          next += 1
        }
        patches.append(patch)
      }
      let me = self
      var moved = [[(Int32, C2)]](repeating: [], count: patches.count)
      moved.withUnsafeMutableBufferPointer { p in
        nonisolated(unsafe) let p = p
        DispatchQueue.concurrentPerform(iterations: patches.count) { [patches, near] i in p[i] = Patch(me, patches[i], near, held).smoothed() }
      }
      var by = [Int32: C2]()
      for (k, d) in moved.joined() { by[k] = d }
      for l in place.indices where free[l] >= 0 { if let d = by[free[l]] { place[l] += times(d, factor[l]) } }
    }
  }
}

/// A patch of triangles whose inner points move.
private struct Patch {
  struct Corner { var index: Int32; var factor, place, x, y: C2; var gx, gy: Double }
  var corners = [Corner](), area = [Double](), free = [Int32]()

  init(_ grid: WholeGrid, _ faces: [Int], _ near: Set<Int>, _ held: Set<Int32>) {
    var index = [Int32: Int32]()
    let mesh = grid.mesh
    for f in faces {
      let g = grid.slope[f], up = mesh.normal[f], x = mesh.first[f] * cos(grid.angle[f]) + mesh.second[f] * sin(grid.angle[f]), y = cross(up, x)
      area.append(mesh.area[f])
      for k in 0..<3 {
        let l = Int(grid.label[f][k]), v = mesh.triangles[f][k], s = k == 0 ? g.0 : k == 1 ? g.1 : g.2
        var at: Int32 = -1
        if grid.free[l] >= 0, !held.contains(v), mesh.corners(Int(v)).allSatisfy({ near.contains(Int($0) / 3) }) {
          if let i = index[grid.free[l]] { at = i } else {
            at = Int32(free.count)
            index[grid.free[l]] = at
            free.append(grid.free[l])
          }
        }
        corners.append(Corner(index: at, factor: grid.factor[l], place: grid.place[l], x: .zero, y: .zero, gx: dot(s, x) * grid.edge, gy: dot(s, y) * grid.edge))
      }
    }
    let mean = area.reduce(0, +) / Double(area.count)
    area = area.map { $0 / mean }
  }

  private func least(_ q: [Double]) -> Double {
    var least = Double.infinity
    for f in area.indices {
      var a = C2.zero, b = C2.zero
      for c in corners[3 * f..<3 * f + 3] {
        let w = c.index < 0 ? c.place : c.place + times(c.factor, C2(q[2 * Int(c.index)], q[2 * Int(c.index) + 1]))
        a += w * c.gx
        b += w * c.gy
      }
      least = min(least, across(a, b))
    }
    return least
  }

  private func energy(_ q: [Double], _ eps: Double, _ slope: inout [Double]) -> Double {
    var sum = 0.0
    for i in slope.indices { slope[i] = 0 }
    let t = 0.2
    corners.withUnsafeBufferPointer { corners in
      for f in area.indices {
        var a = C2.zero, b = C2.zero
        for k in 0..<3 {
          let c = corners[3 * f + k], w = c.index < 0 ? c.place : c.place + times(c.factor, C2(q[2 * Int(c.index)], q[2 * Int(c.index) + 1]))
          a += w * c.gx
          b += w * c.gy
        }
        let d = across(a, b), root = (eps * eps + d * d).squareRoot(), c = (d + root) / 2, dc = (1 + d / root) / 2, n = dot(a, a) + dot(b, b)
        sum += area[f] * ((1 - t) * n + t * (1 + d * d)) / c
        let dn = (1 - t) / c, dd = -((1 - t) * n + t * (1 + d * d)) / (c * c) * dc + t * 2 * d / c
        let ga = (a * (2 * dn) + C2(b.y, -b.x) * dd) * area[f], gb = (b * (2 * dn) + C2(-a.y, a.x) * dd) * area[f]
        for k in 0..<3 {
          let c = corners[3 * f + k]
          if c.index < 0 { continue }
          let g = times(mirrored(c.factor), ga * c.gx + gb * c.gy)
          slope[2 * Int(c.index)] += g.x
          slope[2 * Int(c.index) + 1] += g.y
        }
      }
    }
    return sum
  }

  func smoothed() -> [(Int32, C2)] {
    if free.isEmpty { return [] }
    var q = [Double](repeating: 0, count: free.count * 2)
    for round in 0..<25 {
      let m = min(least(q), 0), eps = max((1e-9 + 0.04 * m * m).squareRoot(), 1e-3)
      descend(&q, eps)
      if round > 1, least(q) > 0 { break }
    }
    return free.indices.map { (free[$0], C2(q[2 * $0], q[2 * $0 + 1])) }
  }

  /// L-BFGS.
  private func descend(_ q: inout [Double], _ eps: Double) {
    let n = q.count
    func inner(_ a: [Double], _ b: [Double]) -> Double {
      var s = 0.0
      for i in 0..<n { s += a[i] * b[i] }
      return s
    }
    var g = [Double](repeating: 0, count: n), e = energy(q, eps, &g), steps = [([Double], [Double], Double)](), next = g
    for _ in 0..<200 {
      var d = g, alpha = [Double](repeating: 0, count: steps.count)
      for i in steps.indices.reversed() {
        alpha[i] = inner(steps[i].0, d) * steps[i].2
        for k in 0..<n { d[k] -= alpha[i] * steps[i].1[k] }
      }
      if let last = steps.last {
        let s = 1 / (last.2 * inner(last.1, last.1))
        for k in 0..<n { d[k] *= s }
      }
      for i in steps.indices {
        let b = inner(steps[i].1, d) * steps[i].2
        for k in 0..<n { d[k] += (alpha[i] - b) * steps[i].0[k] }
      }
      var down = inner(g, d)
      if down <= 0 {
        d = g
        down = inner(g, g)
        steps = []
      }
      if down < 1e-14 { return }
      // The first step has no measure yet: it goes a tenth of a cell at most.
      var t = steps.isEmpty ? min(1, 0.1 / d.reduce(0) { max($0, abs($1)) }) : 1, better = false, there = q, value = e
      var low = 0.0, high = Double.infinity
      for _ in 0..<30 {
        for k in 0..<n { there[k] = q[k] - t * d[k] }
        value = energy(there, eps, &next)
        let slope = inner(next, d)
        if !(value <= e - 1e-4 * t * down) { high = t } else {
          better = true
          if slope > 0.9 * down { low = t } else { break }
        }
        t = high.isFinite ? (low + high) / 2 : 2 * t
      }
      guard better, value < e else { return }
      var s = [Double](repeating: 0, count: n), y = s
      for k in 0..<n {
        s[k] = there[k] - q[k]
        y[k] = next[k] - g[k]
      }
      let sy = inner(s, y), gone = e - value
      if sy > 1e-14 {
        steps.append((s, y, 1 / sy))
        if steps.count > 10 { steps.removeFirst() }
      }
      q = there
      g = next
      e = value
      if gone < 1e-9 * max(abs(e), 1) { return }
    }
  }
}
