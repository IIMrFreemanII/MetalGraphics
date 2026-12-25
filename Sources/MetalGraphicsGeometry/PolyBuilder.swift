import simd

/// Makes a mesh out of another one. Says for each new point, corner and face what it came from; values and groups follow by themselves.
public struct PolyBuilder {
  public let mesh: PolyMesh
  public private(set) var positions: [SIMD3<Float>] = []
  private var pointIDs: [UInt64] = [], pointFrom: [SIMD2<Int32>] = [], pointPart: [Float] = []
  private var corners: [Int32] = [], cornerFrom: [SIMD2<Int32>] = [], cornerPart: [Float] = [], edgeFrom: [Int32] = []
  /// Corners inside a face have a third one they come from, and a part of it.
  private var cornerThird: [Int: (from: Int32, part: Float)] = [:]
  private var starts: [Int32] = [0], faceIDs: [UInt64] = [], faceFrom: [Int32] = [], isMade: [Bool] = []

  /// The curves of the new mesh, by its own points. Those of the old one are not taken along by themselves.
  public var lines: [PolyLine] = []

  public init(_ mesh: PolyMesh) { self.mesh = mesh }

  /// A point of the old mesh, or a new one `part` of the way from it to another. Returns its number.
  @discardableResult public mutating func point(_ from: Int, _ to: Int? = nil, part: Float = 0, at place: SIMD3<Float>? = nil, id: UInt64? = nil) -> Int32 {
    let other = to ?? from
    positions.append(place ?? (mesh.positions[from] + (mesh.positions[other] - mesh.positions[from]) * part))
    pointIDs.append(id ?? mesh.pointIDs[from])
    pointFrom.append([Int32(from), Int32(other)])
    pointPart.append(part)
    return Int32(positions.count - 1)
  }

  /// The next corner of the face that is being made. `edge` is the old edge that the way to the next corner lies on.
  public mutating func corner(_ point: Int32, _ from: Int, _ to: Int? = nil, part: Float = 0, edge: Int32 = -1) {
    corners.append(point)
    cornerFrom.append([Int32(from), Int32(to ?? from)])
    cornerPart.append(part)
    edgeFrom.append(edge)
  }

  /// The next corner, inside the triangle of three old ones: `share` says how much it has of each.
  mutating func corner(_ point: Int32, in triangle: SIMD3<Int>, share: SIMD3<Float>, edge: Int32 = -1) {
    let rest = 1 - share.z
    if share.z != 0 { cornerThird[corners.count] = (Int32(triangle.z), share.z) }
    corner(point, triangle.x, triangle.y, part: rest != 0 ? share.y / rest : 0, edge: edge)
  }

  /// Ends the face: one with fewer than three corners is dropped. `isMade` says that its edges are new; as a rule those of a face
  /// with an identity of its own.
  public mutating func endFace(_ from: Int, id: UInt64? = nil, isMade made: Bool? = nil) {
    guard corners.count - Int(starts.last!) >= 3 else {
      let keep = Int(starts.last!)
      for c in keep..<corners.count { cornerThird[c] = nil }
      corners.removeLast(corners.count - keep)
      cornerFrom.removeLast(cornerFrom.count - keep)
      cornerPart.removeLast(cornerPart.count - keep)
      edgeFrom.removeLast(edgeFrom.count - keep)
      return
    }
    starts.append(Int32(corners.count))
    faceIDs.append(id ?? mesh.faceIDs[from])
    faceFrom.append(Int32(from))
    isMade.append(made ?? (id != nil))
  }

  /// All points and faces of the old mesh as they are.
  mutating func addAll(_ topology: PolyTopology) {
    let first = Int32(pointCount)
    for p in mesh.positions.indices { point(p) }
    for f in 0..<mesh.faceCount {
      for c in mesh.face(f) { corner(first + mesh.corners[c], c, edge: topology.edgeOf[c]) }
      endFace(f)
    }
  }

  public var pointCount: Int { positions.count }
  public var faceCount: Int { faceIDs.count }

  /// With `sharpening`, an edge at a face that got an identity of its own shows as sharp when the faces there meet at more than the
  /// mesh's angle, in a mesh that keeps its sharp edges as values.
  public func finished(sharpening: Bool = false) -> PolyMesh {
    var out = PolyMesh(positions: positions, corners: corners, starts: starts, pointIDs: pointIDs, faceIDs: faceIDs)
    out.sharpAngle = mesh.sharpAngle
    out.lines = lines
    func mixed(_ column: PolyColumn, _ from: [SIMD2<Int32>], _ part: [Float]) -> PolyColumn {
      let w = column.kind.width
      var values = [Float](repeating: 0, count: from.count * w)
      for i in from.indices {
        for k in 0..<w {
          let a = column.values[Int(from[i].x) * w + k]
          values[i * w + k] = part[i] == 0 ? a : a + (column.values[Int(from[i].y) * w + k] - a) * part[i]
        }
      }
      return PolyColumn(column.domain, column.kind, values)
    }
    var oldEdges: [Int32]?
    func edges() -> [Int32] {
      if let oldEdges { return oldEdges }
      let topology = PolyTopology(out)
      var from = [Int32](repeating: -1, count: topology.edges.count)
      for c in corners.indices where edgeFrom[c] >= 0 && from[Int(topology.edgeOf[c])] < 0 { from[Int(topology.edgeOf[c])] = edgeFrom[c] }
      oldEdges = from
      return from
    }
    for (name, column) in mesh.columns {
      let w = column.kind.width
      switch column.domain {
      case .point: out.columns[name] = mixed(column, pointFrom, pointPart)
      case .corner:
        var values = mixed(column, cornerFrom, cornerPart)
        for (c, third) in cornerThird {
          for k in c * w..<(c + 1) * w { values.values[k] += (column.values[Int(third.from) * w + k - c * w] - values.values[k]) * third.part }
        }
        out.columns[name] = values
      case .face: out.columns[name] = PolyColumn(.face, column.kind, faceFrom.flatMap { column.values[Int($0) * w..<(Int($0) + 1) * w] })
      case .edge:
        out.columns[name] = PolyColumn(.edge, column.kind, edges().flatMap { e in (0..<w).map { e < 0 ? 0 : column.values[Int(e) * w + $0] } })
      }
    }
    for (name, group) in mesh.groups {
      switch group.domain {
      case .point:
        out.groups[name] = PolyPick(.point, pointFrom.indices.map { group.members[Int(pointFrom[$0].x)] && (pointPart[$0] == 0 || group.members[Int(pointFrom[$0].y)]) })
      case .face: out.groups[name] = PolyPick(.face, faceFrom.map { group.members[Int($0)] })
      case .edge: out.groups[name] = PolyPick(.edge, edges().map { $0 >= 0 && group.members[Int($0)] })
      case .corner: out.groups[name] = PolyPick(.corner, cornerFrom.map { group.members[Int($0.x)] })
      }
    }
    if sharpening, var hard = out.columns[PolyMesh.hard] {
      let topology = PolyTopology(out), limit = cos(mesh.sharpAngle * .pi / 180)
      for c in out.corners.indices {
        let t = Int(topology.twin[c])
        guard t > c else { continue }
        let f = Int(topology.faceOf[c]), g = Int(topology.faceOf[t])
        guard isMade[f] || isMade[g] else { continue }
        let a = out.areaVector(f), b = out.areaVector(g)
        if dot(a, b) < limit * sqrt(length_squared(a) * length_squared(b)) { hard.values[Int(topology.edgeOf[c])] = 1 }
      }
      out.columns[PolyMesh.hard] = hard
    }
    return out
  }
}

extension PolyMesh {
  /// Points closer than `distance` become the first of them, where it lies. Faces that shrink to nothing go, and so do two that
  /// then lie back to back. `points` says who may be joined; by default all.
  public func welded(within distance: Float, _ points: [Bool]? = nil) throws -> PolyMesh {
    guard distance > 0, pointCount > 1 else { return self }
    var keep = positions.indices.map { Int32($0) }
    // Boxes of twice the distance, so that a point only has to look into the eight nearest.
    let size = distance * 2
    var boxes = [SIMD3<Int32>: [Int32]]()
    func box(_ p: SIMD3<Float>) -> SIMD3<Int32> {
      let q = (p / size).rounded(.down)
      return SIMD3<Int32>(clamping: SIMD3<Int64>(q.clamped(lowerBound: .init(repeating: -2e9), upperBound: .init(repeating: 2e9))))
    }
    for i in positions.indices where points?[i] ?? true {
      let p = positions[i], lo = box(p - distance), hi = box(p + distance)
      var best: Int32?
      for x in lo.x...hi.x { for y in lo.y...hi.y { for z in lo.z...hi.z {
        for j in boxes[[x, y, z]] ?? [] where simd_distance(positions[Int(j)], p) <= distance && j < best ?? .max { best = j }
      } } }
      if let best { keep[i] = best } else { boxes[box(p), default: []].append(Int32(i)) }
    }
    return try merged(keep, "The weld distance is larger than parts of the shape: a face would touch itself.")
  }

  /// Each point becomes the one that `keep` names, which names itself. `refusal` is said when a face would touch itself by it.
  func merged(_ keep: [Int32], _ refusal: String) throws -> PolyMesh {
    guard keep.indices.contains(where: { keep[$0] != $0 }) else { return self }
    let topology = PolyTopology(self)
    // What is left of each face, and its points in order to find its back.
    var left = [[Int]](), seen = [[Int32]: Int](), gone = [Bool](repeating: false, count: faceCount)
    left.reserveCapacity(faceCount)
    for f in 0..<faceCount {
      let range = face(f)
      let rest = range.filter { keep[Int(corners[$0])] != keep[Int(corners[Int(topology.next[$0])])] }
      left.append(rest)
      guard rest.count >= 3 else { gone[f] = true; continue }
      let ids = rest.map { keep[Int(corners[$0])] }
      guard Set(ids).count == ids.count else {
        throw GeometryFault(refusal, at: positions[Int(corners[range.lowerBound])])
      }
      let sorted = ids.sorted()
      if let other = seen[sorted], !gone[other] {
        let theirs = left[other].map { keep[Int(corners[$0])] }
        // Back to back: the same points the other way round.
        if let k = theirs.firstIndex(of: ids[0]), theirs[(k + 1) % theirs.count] == ids[ids.count - 1] {
          gone[f] = true
          gone[other] = true
          seen[sorted] = nil
          continue
        }
      }
      seen[sorted] = f
    }
    var builder = PolyBuilder(self)
    var number = [Int32](repeating: -1, count: pointCount)
    for i in positions.indices where keep[i] == i { number[i] = builder.point(i) }
    for f in 0..<faceCount where !gone[f] {
      for c in left[f] { builder.corner(number[Int(keep[Int(corners[c])])], c, edge: topology.edgeOf[c]) }
      builder.endFace(f)
    }
    return builder.finished()
  }
}
