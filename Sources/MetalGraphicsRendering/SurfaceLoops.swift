import Foundation
import simd

extension SurfaceModel {
  /// Carry independent element data by stable identity across edits. Child
  /// faces inherit their parent. New interior edges start uncreased.
  mutating func carry(
    _ source: Self, parents: [Int: Int] = [:], splits: [Int: (Int, Int, Float)] = [:]
  ) throws {
    guard let channels = source.data.channels else { return }
    _ = try surface.halfEdges()
    let original = Dictionary(
      uniqueKeysWithValues: source.data.faceIDs.enumerated().map { ($1, $0) })
    let ids = Dictionary(uniqueKeysWithValues: source.data.pointIDs.enumerated().map { ($1, $0) })
    let offsets = source.surface.primitives.reduce(into: [0]) { $0.append($0.last! + $1.count) }
    for (name, col) in channels {
      var values = [Float]()
      switch col.domain {
      case .edge:
        let old = Dictionary(uniqueKeysWithValues: zip(source.edges(), col.values))
        for edge in edges() {
          let a = ids[data.pointIDs[edge.a]]
          let b = ids[data.pointIDs[edge.b]]
          if let a, let b {
            values.append(old[ModelEdge(a, b)] ?? 0)
          } else if let (x, y, _) = splits[edge.a] ?? splits[edge.b], let end = a ?? b,
            end == x || end == y
          {
            values.append(old[ModelEdge(x, y)] ?? 0)
          } else {
            values.append(0)
          }
        }
      case .face, .corner:
        for (i, f) in surface.primitives.enumerated() {
          let owner = parents[i] ?? original[data.faceIDs[i]]
          if col.domain == .face {
            values.append(owner.map { col.values[$0] } ?? 0)
            continue
          }
          for v in f {
            func sample(_ index: Int) -> Float {
              guard let owner, let j = source.surface.primitives[owner].firstIndex(of: index) else {
                return 0
              }
              return col.values[offsets[owner] + j]
            }
            if let j = ids[data.pointIDs[v]] {
              values.append(sample(j))
            } else if let (a, b, t) = splits[v] {
              values.append(sample(a) * (1 - t) + sample(b) * t)
            } else {
              values.append(0)
            }
          }
        }
      case .point: throw GeometryInputError.points
      }
      data.channels?[name]?.values = values
    }
  }
  /// Traverse opposite edges in a quad strip. Reject a crossing loop or
  /// a non-quad end before publishing any mutation.
  @discardableResult public mutating func cutLoop(_ edge: ModelEdge, at t: Float = 0.5) throws
    -> [UInt64]
  {
    guard t > 0, t < 1 else { throw GeometryInputError.points }
    var owners = [ModelEdge: [(Int, Int)]]()
    for (i, f) in surface.primitives.enumerated() {
      for k in f.indices {
        owners[ModelEdge(f[k], f[(k + 1) % f.count]), default: []].append((i, k))
      }
    }
    guard owners[edge] != nil else { throw GeometryInputError.topology }
    var queue = [(edge.a, edge.b)]
    var cursor = 0
    var cuts = [Int: Int]()
    var inserted = [ModelEdge: Int]()
    var out = self
    var splits = [Int: (Int, Int, Float)]()
    var parents = [Int: Int]()
    while cursor < queue.count {
      let (a, b) = queue[cursor]
      cursor += 1
      let key = ModelEdge(a, b)
      if inserted[key] != nil { continue }
      let v = out.surface.points.count
      inserted[key] = v
      splits[v] = (a, b, t)
      out.surface.points.append(surface.points[a] + (surface.points[b] - surface.points[a]) * t)
      out.data.pointIDs.append(out.nextPoint)
      out.nextPoint += 1
      for (name, column) in data.scalars {
        out.data.scalars[name]?.append(column[a] * (1 - t) + column[b] * t)
      }
      for (name, column) in data.vectors ?? [:] {
        out.data.vectors?[name]?.append(column[a] * (1 - t) + column[b] * t)
      }
      for (name, g) in data.groups
      where g.contains(data.pointIDs[a]) && g.contains(data.pointIDs[b]) {
        out.data.groups[name]?.append(out.data.pointIDs[v])
      }
      for (i, k) in owners[key] ?? [] {
        let f = surface.primitives[i]
        guard f.count == 4 else { throw GeometryInputError.topology }
        if let previous = cuts[i] {
          guard previous % 2 == k % 2 else { throw GeometryInputError.topology }
          continue
        }
        cuts[i] = k
        let c = f[(k + 2) % 4]
        let d = f[(k + 3) % 4]
        queue.append(f[k] == a ? (d, c) : (c, d))
      }
    }
    for i in cuts.keys.sorted() {
      let k = cuts[i]!
      let f = surface.primitives[i]
      let a = f[k]
      let b = f[(k + 1) % 4]
      let c = f[(k + 2) % 4]
      let d = f[(k + 3) % 4]
      let j = inserted[ModelEdge(a, b)]!
      let h = inserted[ModelEdge(c, d)]!
      parents[out.surface.primitives.count] = i
      out.surface.primitives[i] = [a, j, h, d]
      out.surface.primitives.append([j, b, c, h])
      out.data.faceIDs.append(out.nextFace)
      out.nextFace += 1
      if let row = data.cornerUV?[i] {
        let u = row[k]
        let v = row[(k + 1) % 4]
        let w = row[(k + 2) % 4]
        let z = row[(k + 3) % 4]
        let m = u + (v - u) * (splits[j]!.0 == a ? t : 1 - t)
        let n = w + (z - w) * (splits[h]!.0 == c ? t : 1 - t)
        out.data.cornerUV?[i] = [u, m, n, z]
        out.data.cornerUV?.append([m, v, w, n])
      }
    }
    try out.carry(self, parents: parents, splits: splits)
    _ = try out.geometry()
    self = out
    return Array(data.pointIDs.suffix(inserted.count))
  }
  public mutating func slideLoop(_ loop: [UInt64], fraction t: Float) throws {
    guard (-1...1).contains(t), abs(t) < 1, loop.count > 1 else { throw GeometryInputError.points }
    let ids = Dictionary(uniqueKeysWithValues: data.pointIDs.enumerated().map { ($1, $0) })
    let members = Set(loop.compactMap { ids[$0] })
    guard members.count == loop.count else { throw GeometryInputError.points }
    var direction = [Int: Int]()
    for face in surface.primitives {
      for i in face.indices
      where members.contains(face[i]) && members.contains(face[(i + 1) % face.count]) {
        let a = face[i]
        let b = face[(i + 1) % face.count]
        if direction[a] == nil {
          direction[a] = face[(i + face.count - 1) % face.count]
          direction[b] = face[(i + 2) % face.count]
        }
      }
    }
    let p = surface.points
    var out = p
    var next = [Int: [Int]]()
    for e in edges() {
      next[e.a, default: []].append(e.b)
      next[e.b, default: []].append(e.a)
    }
    var stack = [ids[loop[0]]!]
    var visited = Set<Int>()
    while let a = stack.popLast() {
      if !visited.insert(a).inserted { continue }
      let sides = next[a, default: []].filter { !members.contains($0) }
      guard let j = direction[a], sides.count == 2, sides.contains(j) else {
        throw GeometryInputError.topology
      }
      let target = t >= 0 ? j : sides.first { $0 != j }!
      out[a] = p[a] + (p[target] - p[a]) * abs(t)
      for b in next[a, default: []] where members.contains(b) && !visited.contains(b) {
        guard
          let side = next[b]?.first(where: {
            next[j]?.contains($0) == true && !members.contains($0)
          })
        else { throw GeometryInputError.topology }
        direction[b] = side
        stack.append(b)
      }
    }
    guard visited == members else { throw GeometryInputError.topology }
    surface.points = out
  }
}
