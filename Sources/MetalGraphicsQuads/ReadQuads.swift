import Foundation
import simd

/// Quads read off a grid of whole numbers.
struct ReadQuads {
  /// Where each point lies: in a face, by the weights of its corners.
  var points: [V3], faces: [Int32]
  var quads: [SIMD4<Int32>], breaks: [Int]

  /// Whether they cover the surface: no hole, no missing or added handle, and no two edges between the same points.
  func closed(like mesh: TriangleMesh) -> Bool {
    var edges = Set<UInt64>()
    edges.reserveCapacity(quads.count * 4)
    for q in quads { for k in 0..<4 { if !edges.insert(UInt64(q[k]) << 32 | UInt64(q[(k + 1) & 3])).inserted { return false } } }
    guard edges.allSatisfy({ edges.contains($0 << 32 | $0 >> 32) }) else { return false }
    return points.count - edges.count / 2 + quads.count == mesh.euler
  }
}

extension WholeGrid {
  private struct Whole: Hashable {
    var x, y: Int
    init(_ p: C2) {
      x = Int(p.x.rounded())
      y = Int(p.y.rounded())
    }
  }
  private struct Spot: Hashable { var face: Int32; var at: Whole }
  private struct Dart { var node, face: Int32; var from: C2; var way: Int }

  /// Follows the lines of the grid from each of its crossings to the next.
  func read() -> ReadQuads? {
    let ways = (0..<4).map { turned(C2(1, 0), $0) }
    func at(_ f: Int, _ k: Int) -> C2 { place[Int(label[f][k])] }
    func isBreak(_ f: Int, _ k: Int) -> Bool { valence[Int(mesh.triangles[f][k])] != 4 }
    /// The weights of the corners, times twice the area. On a line shared by two faces, it is the left one's.
    func weights(_ f: Int, _ p: C2) -> V3? {
      let a = at(f, 0), b = at(f, 1), c = at(f, 2), w = V3(across(b - p, c - p), across(c - p, a - p), across(a - p, b - p))
      for k in 0..<3 {
        if w[k] < 0 { return nil }
        // Opposite corner k is side k + 1.
        if w[k] == 0, Int(mesh.left[Int(mesh.edge[f][(k + 1) % 3])]) != f { return nil }
      }
      return w
    }
    var points = [V3](), faces = [Int32](), nodes = [Spot: Int32](), darts = [Dart](), ring = [[Int32]]()
    for f in mesh.triangles.indices {
      let a = at(f, 0), b = at(f, 1), c = at(f, 2), low = simd_min(simd_min(a, b), c).rounded(.up), high = simd_max(simd_max(a, b), c).rounded(.down)
      if low.x > high.x || low.y > high.y { continue }
      for x in Int(low.x)...Int(high.x) {
        for y in Int(low.y)...Int(high.y) {
          let p = C2(Double(x), Double(y))
          if (0..<3).contains(where: { isBreak(f, $0) && at(f, $0) == p }) { continue }
          guard let w = weights(f, p) else { continue }
          let node = Int32(points.count)
          nodes[Spot(face: Int32(f), at: Whole(p))] = node
          points.append(w / (w.x + w.y + w.z))
          faces.append(Int32(f))
          ring.append((0..<4).map { Int32(darts.count + $0) })
          for k in 0..<4 { darts.append(Dart(node: node, face: Int32(f), from: p, way: k)) }
        }
      }
    }
    // The breaks: every face round them holds the lines that leave between its two sides.
    var breaks = [Int](), nodeOf = [Int32: Int32]()
    for v in valence.indices where valence[v] != 4 {
      let node = Int32(points.count), start = Int(mesh.corners(v).first!)
      var own = [Int32](), h = start
      nodeOf[Int32(v)] = node
      var weight = V3.zero
      weight[start % 3] = 1
      points.append(weight)
      faces.append(Int32(start / 3))
      breaks.append(Int(node))
      repeat {
        let f = h / 3, k = h % 3, p = at(f, k), a = at(f, (k + 1) % 3) - p, b = at(f, (k + 2) % 3) - p
        let inside = (0..<4).filter { across(a, ways[$0]) >= 0 && across(ways[$0], b) > 0 }
        for way in inside.sorted(by: { across(ways[$0], ways[$1]) > 0 }) {
          own.append(Int32(darts.count))
          darts.append(Dart(node: node, face: Int32(f), from: p, way: way))
        }
        let g = Int(mesh.beyond[f][(k + 2) % 3])
        h = 3 * g + (Int(mesh.triangles[g].x) == v ? 0 : Int(mesh.triangles[g].y) == v ? 1 : 2)
      } while h != start
      guard own.count == valence[v] else { return nil }
      ring.append(own)
    }
    /// Across side k of a face: a place, or a way if it has no place, as the next face has it.
    func over(_ f: Int, _ k: Int) -> (Int, Int, C2) {
      let e = Int(mesh.edge[f][k]), g = Int(mesh.beyond[f][k])
      if !isCut[e] { return (g, 0, .zero) }
      if Int(mesh.left[e]) == f { return (g, quarters[e], shift[e]) }
      return (g, -quarters[e], -turned(shift[e], -quarters[e]))
    }
    func dart(_ node: Int32, _ f: Int, _ way: Int) -> Int32? { ring[Int(node)].first { darts[Int($0)].way == way & 3 && Int(darts[Int($0)].face) == f } }
    func arrive(_ start: Dart) -> Int32? {
      var f = Int(start.face), from = start.from, way = start.way, to = from + ways[way], came = -1
      for _ in 0..<4000 {
        if let node = nodes[Spot(face: Int32(f), at: Whole(to))] { return dart(node, f, way + 2) }
        for k in 0..<3 {
          if isBreak(f, k), at(f, k) == to {
            let node = nodeOf[mesh.triangles[f][k]]!
            if let found = dart(node, f, way + 2) { return found }
            // Along a side, the line belongs to the face beyond it.
            for s in [k, (k + 2) % 3] {
              let (g, q, _) = over(f, s)
              if let found = dart(node, g, way + 2 + q) { return found }
            }
            return nil
          }
          let w = across(at(f, (k + 1) % 3) - at(f, k), to - at(f, k))
          if w == 0 {
            let (g, q, t) = over(f, k), there = turned(to, q) + t
            if weights(f, to) == nil, weights(g, there) != nil, let node = nodes[Spot(face: Int32(g), at: Whole(there))] { return dart(node, g, way + 2 + q) }
          }
        }
        let d = to - from
        guard let k = (0..<3).first(where: { $0 != came && across(d, at(f, $0) - from) <= 0 && across(d, at(f, ($0 + 1) % 3) - from) > 0 }) else { return nil }
        let (g, q, t) = over(f, k), e = mesh.edge[f][k]
        from = turned(from, q) + t
        to = turned(to, q) + t
        way = (way + q) & 3
        came = mesh.edge[g].x == e ? 0 : mesh.edge[g].y == e ? 1 : 2
        f = g
      }
      return nil
    }
    var twin = [Int32](repeating: -1, count: darts.count)
    twin.withUnsafeMutableBufferPointer { p in
      nonisolated(unsafe) let p = p
      nonisolated(unsafe) let arrive = arrive, darts = darts
      spread(darts.count) { p[$0] = arrive(darts[$0]) ?? -1 }
    }
    for (i, t) in twin.enumerated() where t < 0 || twin[Int(t)] != Int32(i) { return nil }
    var clockwise = [Int32](repeating: 0, count: darts.count)
    for r in ring { for (i, d) in r.enumerated() { clockwise[Int(d)] = r[(i + r.count - 1) % r.count] } }
    var seen = [Bool](repeating: false, count: darts.count), quads = [SIMD4<Int32>]()
    for start in darts.indices where !seen[start] {
      var quad = SIMD4<Int32>(), count = 0, d = start
      repeat {
        seen[d] = true
        if count < 4 { quad[count] = darts[d].node }
        count += 1
        d = Int(clockwise[Int(twin[d])])
      } while d != start && count <= 4
      guard count == 4, Set([quad.x, quad.y, quad.z, quad.w]).count == 4 else { return nil }
      quads.append(quad)
    }
    return ReadQuads(points: points, faces: faces, quads: quads, breaks: breaks)
  }
}
