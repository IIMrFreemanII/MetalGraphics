import Dispatch
import MetalGraphicsQuads
import simd

/// The same shape in new faces, and a surface that gets a wall.
extension PolyMesh {
  // MARK: Remesh

  func remeshed(_ x: OperationInput) throws -> PolyMesh {
    try checkClosed(isOther: false)
    let cell = x.double("cell"), box = bounds, keepsEdges = x.flag("sharp")
    let grid = try CellGrid(from: SIMD3<Double>(box.min) - cell * 2.37, to: SIMD3<Double>(box.max) + cell * 2, cell: cell), n = grid.count
    let surface = Distance(self), row = grid.row, slice = grid.slice, low = grid.low
    try x.goOn()
    var depth = [Float](repeating: 0, count: slice * n.z)
    depth.withUnsafeMutableBufferPointer { depth in
      nonisolated(unsafe) let depth = depth
      DispatchQueue.concurrentPerform(iterations: n.z) { k in
        for j in 0..<n.y {
          let y = low.y + Double(j) * cell, z = low.z + Double(k) * cell, crossings = surface.crossings(y, z)
          var next = 0, inside = 0, far = 0.0
          for i in 0..<n.x {
            let p = SIMD3(low.x + Double(i) * cell, y, z)
            far -= cell
            if far < cell * 2 { far = surface(p, within: cell * 8) }
            while next < crossings.count, crossings[next].0 < p.x { inside += crossings[next].1; next += 1 }
            depth[k * slice + j * row + i] = Float(inside > 0 ? -far : far)
          }
        }
      }
    }
    try x.goOn()
    let (mesh, cells) = try grid.skin(depth, x)
    try x.goOn()
    // Onto the surface itself, and onto its edges where the cell has some.
    let normals = surface.corners.map { t -> SIMD3<Double> in
      let a = SIMD3<Double>(positions[Int(corners[Int(t.x)])]), b = SIMD3<Double>(positions[Int(corners[Int(t.y)])]), c = SIMD3<Double>(positions[Int(corners[Int(t.z)])])
      let area = cross(b - a, c - a), size = length(area)
      return size > 0 ? area / size : .zero
    }
    var places = mesh.positions.map { SIMD3<Double>($0) }
    let depths = depth
    places.withUnsafeMutableBufferPointer { places in
      nonisolated(unsafe) let places = places
      let many = places.count, step = 1024
      DispatchQueue.concurrentPerform(iterations: (many + step - 1) / step) { part in
        for i in part * step..<min(many, (part + 1) * step) {
          let middle = places[i]
          guard let near = surface.nearest(middle) else { continue }
          places[i] = near.place
          guard keepsEdges, i < cells.count else { continue }
          let cuts = grid.cuts(depths, cells[i]), at = cells[i], corner = grid.place(at % row, at % slice / row, at / slice)
          let planes = cuts.compactMap { cut in surface.nearest(corner + cut * cell).map { ($0.place, normals[$0.triangle]) } }
          guard planes.contains(where: { a in planes.contains { dot(a.1, $0.1) < 0.86 } }) else { continue }
          var m = simd_double3x3(diagonal: SIMD3(repeating: 1e-3)), sum = SIMD3<Double>.zero
          for (p, way) in planes {
            m += simd_double3x3(columns: (way * way.x, way * way.y, way * way.z))
            sum += way * dot(way, p - middle)
          }
          let sharp = middle + m.inverse * sum
          guard length(sharp - middle) < cell * 1.2, let on = surface.nearest(sharp), distance(on.place, sharp) < cell * 0.3 else { continue }
          places[i] = on.place
        }
      }
    }
    var out = mesh
    out.positions = places.map { SIMD3<Float>($0) }
    out.sharpAngle = keepsEdges ? sharpAngle : 180
    return try out.taking(valuesOf: self, surface, x.goOn)
  }

  /// The values and groups of points and faces, each from the nearest place of another mesh with the same shape.
  private func taking(valuesOf old: PolyMesh, _ surface: Distance, _ goOn: () throws -> Void) throws -> PolyMesh {
    var out = self
    let points = old.columns.filter { $0.value.domain == .point }, faces = old.columns.filter { $0.value.domain == .face }
    let ofPoints = old.groups.filter { $0.value.domain == .point }, ofFaces = old.groups.filter { $0.value.domain == .face }
    func nearest(_ places: [SIMD3<Double>]) -> [(triangle: Int, share: SIMD3<Double>)] {
      var found = [(triangle: Int, share: SIMD3<Double>)](repeating: (0, [1, 0, 0]), count: places.count)
      found.withUnsafeMutableBufferPointer { found in
        nonisolated(unsafe) let found = found
        let many = places.count, step = 1024
        DispatchQueue.concurrentPerform(iterations: (many + step - 1) / step) { part in
          for i in part * step..<min(many, (part + 1) * step) {
            if let near = surface.nearest(places[i]) { found[i] = (near.triangle, near.share) }
          }
        }
      }
      return found
    }
    if !points.isEmpty || !ofPoints.isEmpty {
      try goOn()
      let found = nearest(positions.map { SIMD3<Double>($0) })
      func three(_ t: Int) -> [Int] { let c = surface.corners[t]; return [c.x, c.y, c.z].map { Int(old.corners[Int($0)]) } }
      for (name, column) in points {
        let w = column.kind.width
        out.columns[name] = PolyColumn(.point, column.kind, found.flatMap { near -> [Float] in
          let p = three(near.triangle)
          return (0..<w).map { k in (0..<3).reduce(0) { $0 + column.values[p[$1] * w + k] * Float(near.share[$1]) } }
        })
      }
      for (name, group) in ofPoints {
        out.groups[name] = PolyPick(.point, found.map { near in
          let p = three(near.triangle)
          return (0..<3).reduce(0) { $0 + (group.members[p[$1]] ? near.share[$1] : 0) } >= 0.5
        })
      }
    }
    if !faces.isEmpty || !ofFaces.isEmpty {
      try goOn()
      let topology = PolyTopology(old)
      let from = nearest((0..<faceCount).map { SIMD3<Double>(center($0)) }).map { Int(topology.faceOf[Int(surface.corners[$0.triangle].x)]) }
      for (name, column) in faces {
        let w = column.kind.width
        out.columns[name] = PolyColumn(.face, column.kind, from.flatMap { column.values[$0 * w..<($0 + 1) * w] })
      }
      for (name, group) in ofFaces { out.groups[name] = PolyPick(.face, from.map { group.members[$0] }) }
    }
    return out
  }

  // MARK: Quads

  func inQuads(_ x: OperationInput) throws -> PolyMesh {
    try checkClosed(isOther: false)
    let edge = x.double("edge")
    var curves = [QuadGuides.Curve](), sharp = [SIMD2<Int32>]()
    if x.flag("edges") {
      let topology = PolyTopology(self), shown = shownEdges(topology)
      sharp = topology.edges.indices.filter { shown[$0] }.map { topology.edges[$0] }
      for chain in PolyOutline.chained(sharp) {
        let isClosed = chain.count > 3 && chain.first == chain.last
        let line = (isClosed ? chain.dropLast() : chain[...]).map { SIMD3<Double>(positions[Int($0)]) }
        // Not quite to the corners: a corner takes a point of its own, and the two would pull at each other.
        let part = isClosed ? line : Self.trimmed(line, by: edge)
        if part.count > 1 { curves.append(QuadGuides.Curve(part, closed: isClosed)) }
      }
    }
    if let other = x.other {
      guard !other.lines.isEmpty else { throw GeometryFault("The other object has no curve to follow.", isOther: true) }
      curves += other.lines.map { line in QuadGuides.Curve(line.points.map { SIMD3<Double>(other.positions[Int($0)]) }, closed: line.isClosed) }
    }
    let laid: QuadSurface
    do {
      let (points, faces) = try cut(shorterThan: edge, x.goOn)
      laid = try QuadLayer.lay(points: points, faces: faces, edge: edge, guides: QuadGuides(curves: curves), goOn: x.goOn)
    } catch QuadLayingError.size {
      let size = (0..<faceCount).reduce(0.0) { $0 + Double(length(areaVector($1)) / 2) }.squareRoot()
      throw GeometryFault("The edge does not suit a shape of this size. Take one between \(Self.metres(size / 1400)) and \(Self.metres(size / 5)).")
    } catch let error as QuadLayingError {
      throw GeometryFault(error == .open ? "The shape is not closed. Fill closes it." : "No quads could be laid on this shape: it is torn or as thin as paper somewhere. Try a shorter edge.")
    }
    try Self.checkSize(laid.points.count)
    let ids = laid.points.indices.map { PolyID.made(by: x.operation, from: PolyID.number($0)) }
    var out = PolyMesh(positions: laid.points.map { SIMD3<Float>($0) }, corners: laid.quads.flatMap { [$0.x, $0.y, $0.z, $0.w] },
                       starts: (0...laid.quads.count).map { Int32($0 * 4) }, pointIDs: ids,
                       faceIDs: laid.quads.indices.map { PolyID.made(by: x.operation, from: PolyID.number($0), 1) })
    out.sharpAngle = sharpAngle
    let surface = Distance(self)
    try x.goOn()
    out.lay(on: surface, sharp, of: self, within: edge)
    guard columns.values.contains(where: { $0.domain == .point || $0.domain == .face }) || groups.values.contains(where: { $0.domain == .point || $0.domain == .face }) else { return out }
    return try out.taking(valuesOf: self, surface, x.goOn)
  }

  /// The same surface with no side longer than `most`: the solver needs places between the rows that it lays. A mesh that is fine
  /// enough goes as it is.
  private func cut(shorterThan most: Double, _ goOn: () throws -> Void) throws -> (points: [SIMD3<Double>], faces: [[Int]]) {
    var points = positions.map { SIMD3<Double>($0) }
    let faces = (0..<faceCount).map { face($0).map { Int(corners[$0]) } }
    func isLong(_ a: Int, _ b: Int) -> Bool { distance_squared(points[a], points[b]) > most * most }
    guard faces.contains(where: { f in f.indices.contains { isLong(f[$0], f[($0 + 1) % f.count]) } }) else { return (points, faces) }
    var triangles = (0..<faceCount).flatMap { triangles(of: $0).map { t in [t.x, t.y, t.z].map { Int(corners[$0]) } } }
    for _ in 0..<24 {
      try goOn()
      var middle = [SIMD2<Int>: Int](), next = [[Int]]()
      func half(_ a: Int, _ b: Int) -> Int? {
        guard isLong(a, b) else { return nil }
        let key = SIMD2(min(a, b), max(a, b))
        if let old = middle[key] { return old }
        points.append((points[key.x] + points[key.y]) / 2)
        middle[key] = points.count - 1
        return points.count - 1
      }
      for t in triangles {
        // From the longest side on, so that no thin ones are left.
        let long = (0..<3).max { distance_squared(points[t[$0]], points[t[($0 + 1) % 3]]) < distance_squared(points[t[$1]], points[t[($1 + 1) % 3]]) }!
        let a = t[long], b = t[(long + 1) % 3], c = t[(long + 2) % 3]
        guard let ab = half(a, b) else { next.append(t); continue }
        if let bc = half(b, c) { next += [[ab, b, bc], [ab, bc, c]] } else { next.append([ab, b, c]) }
        if let ca = half(c, a) { next += [[ab, c, ca], [ab, ca, a]] } else { next.append([ab, c, a]) }
      }
      triangles = next
      try Self.checkSize(points.count)
      if middle.isEmpty { break }
    }
    return (points, triangles)
  }

  /// A line without so much of either end.
  private static func trimmed(_ line: [SIMD3<Double>], by far: Double) -> [SIMD3<Double>] {
    func cut(_ line: [SIMD3<Double>]) -> [SIMD3<Double>] {
      var left = far
      for i in line.indices.dropLast() {
        let long = distance(line[i], line[i + 1])
        if long > left { return [line[i] + (line[i + 1] - line[i]) * (left / long)] + line[(i + 1)...] }
        left -= long
      }
      return []
    }
    return cut(cut(line).reversed()).reversed()
  }

  /// The solver rounds the surface between its points. Back onto it, and those that lie along an edge that shows onto that edge,
  /// unless a face would turn over by it.
  private mutating func lay(on surface: Distance, _ sharp: [SIMD2<Int32>], of old: PolyMesh, within edge: Double) {
    let onSurface = positions.map { p in surface.nearest(SIMD3<Double>(p)).map { SIMD3<Float>($0.place) } ?? p }
    positions = onSurface
    guard !sharp.isEmpty else { return }
    // The edges as triangles without width.
    let line = Distance(PolyMesh(positions: old.positions, corners: sharp.flatMap { [$0.x, $0.y, $0.y] }, starts: (0...sharp.count).map { Int32($0 * 3) }))
    for i in positions.indices {
      let p = SIMD3<Double>(positions[i])
      if let near = line.nearest(p), distance(near.place, p) < edge * 0.3 { positions[i] = SIMD3<Float>(near.place) }
    }
    // Where edges meet or end there is a corner: the point next to it goes there.
    var count = [Int32: Int]()
    for e in sharp { count[e.x, default: 0] += 1; count[e.y, default: 0] += 1 }
    for corner in count.keys.sorted() where count[corner] != 2 {
      let at = old.positions[Int(corner)]
      let near = positions.indices.min { distance_squared(positions[$0], at) < distance_squared(positions[$1], at) }!
      if Double(distance(positions[near], at)) < edge * 0.6 { positions[near] = at }
    }
    var before = self
    before.positions = onSurface
    for _ in 0..<8 {
      var isWrong = false
      for f in 0..<faceCount where dot(areaVector(f), before.areaVector(f)) < 0.2 * length_squared(before.areaVector(f)) {
        for c in face(f) where positions[Int(corners[c])] != onSurface[Int(corners[c])] {
          positions[Int(corners[c])] = onSurface[Int(corners[c])]
          isWrong = true
        }
      }
      if !isWrong { break }
    }
  }

  private static func metres(_ far: Double) -> String { far.formatted(.number.precision(.significantDigits(1...2)).locale(.init(identifier: "en_US"))) + " m" }

  // MARK: Shell

  func shelled(_ x: OperationInput) throws -> PolyMesh {
    let thickness = x.double("thickness"), side = x.text("side"), topology = PolyTopology(self), mask = x.mask(on: .point, topology)
    guard !isEmpty else { return self }
    try Self.checkSize(pointCount * 2)
    var normals = [[(way: SIMD3<Double>, far: Double)]](repeating: [], count: pointCount)
    for f in 0..<faceCount {
      if f & 4095 == 0 { try x.goOn() }
      let area = SIMD3<Double>(areaVector(f)), size = length(area)
      if size > 0 { for c in face(f) { normals[Int(corners[c])].append((area / size, 1)) } }
    }
    let ways = normals.indices.map { p in Self.offset(normals[p]) * thickness * Double(mask?[p] ?? 1) }
    let up = side == "outside" ? 1.0 : side == "both" ? 0.5 : 0, down = up - 1
    var builder = PolyBuilder(self)
    let inner = Int32(pointCount)
    for p in positions.indices { builder.point(p, at: up == 0 ? positions[p] : SIMD3<Float>(SIMD3<Double>(positions[p]) + ways[p] * up)) }
    for p in positions.indices {
      builder.point(p, at: down == 0 ? positions[p] : SIMD3<Float>(SIMD3<Double>(positions[p]) + ways[p] * down), id: PolyID.made(by: x.operation, from: pointIDs[p]))
    }
    for f in 0..<faceCount {
      for c in face(f) { builder.corner(corners[c], c, edge: topology.edgeOf[c]) }
      builder.endFace(f)
    }
    var folds = false
    for f in 0..<faceCount {
      if f & 4095 == 0 { try x.goOn() }
      let range = face(f)
      for c in range.reversed() {
        let before = c == range.lowerBound ? range.upperBound - 1 : c - 1
        builder.corner(inner + corners[c], c, edge: topology.edgeOf[before])
      }
      builder.endFace(f, id: PolyID.made(by: x.operation, from: faceIDs[f]), isMade: false)
      // A side that runs the other way inside has gone past the one across.
      if !folds {
        folds = range.contains { c in
          let a = Int(corners[c]), b = Int(corners[Int(topology.next[c])])
          return dot(positions[b] - positions[a], builder.positions[Int(inner) + b] - builder.positions[Int(inner) + a]) < 0
        }
      }
    }
    // Walls where the surface ends.
    for c in corners.indices where topology.faces[Int(topology.edgeOf[c])] == 1 {
      let n = Int(topology.next[c]), f = Int(topology.faceOf[c]), a = corners[c], b = corners[n]
      builder.corner(b, n, edge: topology.edgeOf[c])
      builder.corner(a, c)
      builder.corner(inner + a, c, edge: topology.edgeOf[c])
      builder.corner(inner + b, n)
      builder.endFace(f, id: PolyID.made(by: x.operation, from: PolyID.edge(pointIDs[Int(a)], pointIDs[Int(b)]), 1))
    }
    if folds { x.note("The wall is thicker than the shape has room for in places, and goes through itself there.") }
    return builder.finished(sharpening: true)
  }
}
