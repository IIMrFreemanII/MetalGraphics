import MetalGraphicsNodes
import simd

/// A mesh as it is drawn: triangles, and a vertex for each different normal or UV at a point.
public struct DrawnMesh: Equatable, Sendable {
  public var positions: [SIMD3<Float>] = []
  public var normals: [SIMD3<Float>] = []
  public var uv: [SIMD2<Float>] = []
  public var indices: [UInt32] = []
  /// For each triangle, which of its sides only cut a face: bit 0 from its first corner to its second, and so on. Empty when every
  /// triangle is a face.
  public var inner: [UInt8] = []
  public init(positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = [], indices: [UInt32] = [], inner: [UInt8] = []) {
    self.positions = positions
    self.normals = normals
    self.uv = uv
    self.indices = indices
    self.inner = inner
  }
}

extension PolyMesh {
  /// Which corners of a point shade as one: for each the first of them.
  private func shaded(_ topology: PolyTopology, _ area: [SIMD3<Float>], _ own: [Float]?) -> [Int32] {
    // A corner that says itself how it shades is no part of what the faces beside it look like.
    func isOwn(_ c: Int32) -> Bool { own.map { $0[3 * Int(c)] != 0 || $0[3 * Int(c) + 1] != 0 || $0[3 * Int(c) + 2] != 0 } ?? false }
    let hard = columns[Self.hard]?.values
    let sharp = cos(sharpAngle * .pi / 180)
    // Corners of a point that shade as one are linked; each finds the first of them.
    var first = corners.indices.map { Int32($0) }
    first.withUnsafeMutableBufferPointer { first in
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
      for c in first.indices {
        let t = topology.twin[c]
        guard t > Int32(c) else { continue }
        if let hard {
          if hard[Int(topology.edgeOf[c])] > 0.5 { continue }
        } else if sharpAngle < 180 {
          let a = area[Int(topology.faceOf[c])], b = area[Int(topology.faceOf[Int(t)])]
          // Flat enough, or one of them has no side to speak of.
          if dot(a, b) < sharp * sqrt(length_squared(a) * length_squared(b)) { continue }
        }
        for (a, b) in [(Int32(c), topology.next[Int(t)]), (topology.next[c], t)] where own == nil || isOwn(a) == isOwn(b) { link(a, b) }
      }
      for c in first.indices { first[c] = root(Int32(c)) }
    }
    return first
  }

  /// For each corner the first at its point that shades as one with it: where an edge shows, the corners on its sides differ.
  public func shadedCorners() -> [Int32] { shaded(PolyTopology(self), (0..<faceCount).map(areaVector), columns[Self.shading]?.values) }

  /// The normal that each corner is drawn with.
  func cornerNormals() -> [SIMD3<Float>] {
    let topology = PolyTopology(self), area = (0..<faceCount).map(areaVector), own = columns[Self.shading]?.values
    let first = shaded(topology, area, own)
    var normal = [SIMD3<Float>](repeating: .zero, count: corners.count)
    for c in corners.indices { normal[Int(first[c])] += area[Int(topology.faceOf[c])] }
    return corners.indices.map { c in
      if let own, own[3 * c] != 0 || own[3 * c + 1] != 0 || own[3 * c + 2] != 0 { return simd_normalize([own[3 * c], own[3 * c + 1], own[3 * c + 2]]) }
      let n = normal[Int(first[c])], length = simd_length(n)
      return length > 0 && length.isFinite ? n / length : [0, 1, 0]
    }
  }

  /// Triangles with normals that are smooth but where an edge shows.
  public func drawn() -> DrawnMesh { drawnFrom().mesh }
  /// The same, with the point that each vertex is at.
  public func drawnFrom() -> (mesh: DrawnMesh, points: [Int32]) {
    let topology = PolyTopology(self)
    let area = (0..<faceCount).map(areaVector), own = columns[Self.shading]?.values
    let first = shaded(topology, area, own)
    var normal = [SIMD3<Float>](repeating: .zero, count: corners.count)
    for c in corners.indices { normal[Int(first[c])] += area[Int(topology.faceOf[c])] }

    var out = DrawnMesh(), points = [Int32]()
    out.positions.reserveCapacity(pointCount)
    points.reserveCapacity(pointCount)
    let picture = columns[Self.uv]?.values
    // The vertices of each shaded point, as a chain: more than one where the UV has a seam.
    var chain = [Int32](repeating: -1, count: corners.count), after = [Int32]()
    var vertex = [UInt32](repeating: 0, count: corners.count)
    for c in corners.indices {
      let r = Int(first[c]), uv = picture.map { SIMD2($0[2 * c], $0[2 * c + 1]) } ?? .zero
      var said: SIMD3<Float>?
      if let own, own[3 * c] != 0 || own[3 * c + 1] != 0 || own[3 * c + 2] != 0 { said = simd_normalize([own[3 * c], own[3 * c + 1], own[3 * c + 2]]) }
      var v = chain[r]
      while v >= 0, out.uv[Int(v)] != uv || said != nil && out.normals[Int(v)] != said { v = after[Int(v)] }
      if v < 0 {
        v = Int32(out.positions.count)
        let n = normal[r], length = simd_length(n)
        out.positions.append(positions[Int(corners[c])])
        points.append(corners[c])
        out.normals.append(said ?? (length > 0 && length.isFinite ? n / length : [0, 1, 0]))
        out.uv.append(uv)
        after.append(chain[r])
        chain[r] = v
      }
      vertex[c] = UInt32(v)
    }
    out.indices.reserveCapacity((corners.count - 2 * faceCount) * 3)
    var cut = false
    out.inner.reserveCapacity(corners.count - 2 * faceCount)
    for f in 0..<faceCount {
      let range = face(f)
      if range.count == 3 {
        for c in range { out.indices.append(vertex[c]) }
        out.inner.append(0)
        continue
      }
      cut = true
      for t in triangles(of: f) {
        var sides: UInt8 = 0
        for k in 0..<3 {
          out.indices.append(vertex[t[k]])
          if Int(topology.next[t[k]]) != t[k == 2 ? 0 : k + 1] { sides |= 1 << k }
        }
        out.inner.append(sides)
      }
    }
    if !cut { out.inner = [] }
    return (out, points)
  }

  /// The mesh of what was drawn: vertices at one place become one point, triangles that are parts of a face that face again, and
  /// edges show where the normals differed.
  public init(_ drawn: DrawnMesh) {
    let count = drawn.indices.count
    var mesh = PolyMesh.joined(drawn.positions, corners: drawn.indices.map(Int32.init), starts: (0...count / 3).map { Int32(3 * $0) })
    let from = mesh.from
    var topology = PolyTopology(mesh.mesh)
    let isInner: (Int) -> Bool = { c in
      let old = from[c]
      return !drawn.inner.isEmpty && drawn.inner[old / 3] & (1 << (old % 3)) != 0
    }
    // Follow the outline of every face: past a side inside it, go on in the triangle behind.
    var order = [Int32](), starts: [Int32] = [0], done = [Bool](repeating: false, count: mesh.mesh.corners.count)
    if !drawn.inner.isEmpty {
      for f in 0..<mesh.mesh.faceCount where !mesh.mesh.face(f).allSatisfy({ done[$0] }) {
        var group = [f], seen: Set<Int> = [f], i = 0
        while i < group.count {
          for c in mesh.mesh.face(group[i]) where isInner(c) {
            let t = Int(topology.twin[c])
            if t >= 0, isInner(t), seen.insert(Int(topology.faceOf[t])).inserted { group.append(Int(topology.faceOf[t])) }
          }
          i += 1
        }
        let all = group.flatMap { Array(mesh.mesh.face($0)) }
        var ring = [Int32]()
        if let start = all.first(where: { !isInner($0) || topology.twin[$0] < 0 }) {
          var c = start
          repeat {
            ring.append(Int32(c))
            c = Int(topology.next[c])
            var steps = 0
            while isInner(c), topology.twin[c] >= 0, isInner(Int(topology.twin[c])), steps < all.count {
              c = Int(topology.next[Int(topology.twin[c])])
              steps += 1
            }
          } while c != start && ring.count <= all.count
        }
        for c in all { done[c] = true }
        let points = Set(ring.map { mesh.mesh.corners[Int($0)] })
        if ring.count == all.count - 2 * (group.count - 1), points.count == ring.count {
          order += ring
          starts.append(Int32(order.count))
        } else {
          // Not one clean outline: it stays in triangles.
          for g in group.sorted() {
            order += mesh.mesh.face(g).map(Int32.init)
            starts.append(Int32(order.count))
          }
        }
      }
      mesh = (PolyMesh(positions: mesh.mesh.positions, corners: order.map { mesh.mesh.corners[Int($0)] }, starts: starts), order.map { from[Int($0)] })
      topology = PolyTopology(mesh.mesh)
    }
    self = mesh.mesh
    let vertex = mesh.from.map { Int(drawn.indices[$0]) }
    if drawn.uv.contains(where: { $0 != .zero }) {
      columns[Self.uv] = PolyColumn(.corner, .pair, vertex.flatMap { [drawn.uv[$0].x, drawn.uv[$0].y] })
    }
    guard drawn.normals.count == drawn.positions.count else { return }
    var hard = [Float](repeating: 0, count: topology.edges.count)
    for c in vertex.indices {
      let t = Int(topology.twin[c])
      guard t > c else { continue }
      let ends = [(c, Int(topology.next[t])), (Int(topology.next[c]), t)]
      if ends.contains(where: { simd_distance(drawn.normals[vertex[$0.0]], drawn.normals[vertex[$0.1]]) > 0.01 }) { hard[Int(topology.edgeOf[c])] = 1 }
    }
    columns[Self.hard] = PolyColumn(.edge, .number, hard)
  }

  /// Points at the very same place become the first of them. Faces that this leaves with a doubled corner go. `from` says which
  /// of the given corners each corner is.
  public static func joined(_ positions: [SIMD3<Float>], corners: [Int32], starts: [Int32], pointIDs: [UInt64]? = nil,
                            faceIDs: [UInt64]? = nil) -> (mesh: PolyMesh, from: [Int]) {
    var seen = [SIMD3<UInt32>: Int32](minimumCapacity: positions.count)
    var number = [Int32](repeating: 0, count: positions.count), points = [SIMD3<Float>](), ids = [UInt64]()
    for (i, p) in positions.enumerated() {
      // −0 and 0 are one place.
      let q = p + 0
      let key = SIMD3(q.x.bitPattern, q.y.bitPattern, q.z.bitPattern)
      if let old = seen[key] { number[i] = old; continue }
      number[i] = Int32(points.count)
      seen[key] = number[i]
      points.append(p)
      if let pointIDs { ids.append(pointIDs[i]) }
    }
    var out = [Int32](), from = [Int](), ends: [Int32] = [0], faces = [UInt64]()
    out.reserveCapacity(corners.count)
    from.reserveCapacity(corners.count)
    for f in 0..<max(0, starts.count - 1) {
      let first = out.count, range = Int(starts[f])..<Int(starts[f + 1])
      for c in range {
        out.append(number[Int(corners[c])])
        from.append(c)
      }
      let doubled = (first..<out.count).contains { c in out[(c + 1)...].contains(out[c]) }
      if doubled || range.count < 3 {
        out.removeLast(range.count)
        from.removeLast(range.count)
        continue
      }
      ends.append(Int32(out.count))
      if let faceIDs { faces.append(faceIDs[f]) }
    }
    return (PolyMesh(positions: points, corners: out, starts: ends, pointIDs: pointIDs == nil ? nil : ids, faceIDs: faceIDs == nil ? nil : faces), from)
  }

  /// A source on its own, without a graph.
  public static func made(_ kind: OperationKind, _ settings: [String: WiredValue] = [:]) throws -> PolyMesh {
    precondition(kind.isSource && kind != .object)
    return try kind.perform(OperationInput(GeometryNode(id: kind.rawValue, kind: kind, settings: settings), PolyMesh(points: [], faces: [])))
  }
}
