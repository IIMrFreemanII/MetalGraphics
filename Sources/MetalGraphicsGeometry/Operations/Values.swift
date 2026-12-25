import MetalGraphicsNodes
import simd

/// Expression, Measure and Transfer: numbers for each point, edge, face or corner.
extension PolyMesh {
  /// What a node that gives values gives for this mesh, under the name that it says.
  func values(_ x: OperationInput) throws -> [(name: String, column: PolyColumn)] {
    switch x.node.kind {
    case .expression:
      let name = x.text("into"), domain = name == "position" ? .point : x.domain
      return [(name, try worked(x.text("formula"), domain, x))]
    case .measure: return [(x.text("into"), try measured(x))]
    default: return try transferred(x)
    }
  }

  /// The one row of numbers that a mask is.
  func maskValues(_ x: OperationInput) throws -> PolyColumn {
    let title = x.node.name ?? x.node.kind.definition.title
    let found: PolyColumn
    if x.node.kind == .expression {
      found = try worked(x.text("formula"), x.domain, x)
    } else {
      let all = try values(x)
      guard all.count == 1, let one = all.first?.column else { throw GeometryFault("Say which values: the other object has \(all.count == 0 ? "none" : all.map { "\"\($0.name)\"" }.joined(separator: ", ")).") }
      found = one
    }
    guard found.kind == .number else { throw GeometryFault("A mask is one number for each \(found.domain.rawValue); \(title) gives a vector. Take .x, .y or .z of it, or its length.") }
    // Outside of its own pick, and where its own mask says so, it is 0.
    guard let part = try part(of: found.domain, x) else { return found }
    return PolyColumn(found.domain, .number, zip(found.values, part).map(*))
  }

  /// A step of the list: the values stay on the mesh, or move its points.
  func withValues(_ x: OperationInput) throws -> PolyMesh {
    var out = self
    for (name, column) in try values(x) {
      if name == "position" {
        guard column.kind == .vector else { throw GeometryFault("The position is a vector, such as position + normal * 0.1; this gives a number.") }
        out = x.moving { i, _ in [column.values[3 * i], column.values[3 * i + 1], column.values[3 * i + 2]] }
        continue
      }
      let column = try fitted(column, as: name), width = column.kind.width
      guard let part = try part(of: column.domain, x) else { out.columns[name] = column; continue }
      // Elsewhere what was there stays, or 0.
      let old = columns[name].flatMap { $0.domain == column.domain && $0.kind == column.kind ? $0 : nil }
      out.columns[name] = PolyColumn(column.domain, column.kind, column.values.indices.map { i in
        let before = old?.values[i] ?? 0, w = part[i / width]
        return w == 1 ? column.values[i] : before + (column.values[i] - before) * w
      })
    }
    return out
  }

  /// How much each element takes part. Without a soft edge a pick is exact, also of faces.
  private func part(of domain: PolyDomain, _ x: OperationInput) throws -> [Float]? {
    let topology = PolyTopology(self)
    var part: [Float]?
    if let pick = x.picks["only"] {
      part = x.float("soft") > 0 ? values(of: PolyColumn(.point, .number, weights(pick, soft: x.float("soft"))), on: domain, topology)
        : pick.to(domain, in: self, topology).members.map { $0 ? 1 : 0 }
    }
    guard let mask = x.mask(on: domain, topology) else { return part }
    return part.map { zip($0, mask).map(*) } ?? mask
  }

  /// Columns that the mesh itself reads have to be as it reads them.
  private func fitted(_ column: PolyColumn, as name: String) throws -> PolyColumn {
    let letters = name.utf8
    guard let first = letters.first, letters.count <= 40, !(first >= 48 && first <= 57), first != 46,
          letters.allSatisfy({ $0 == 95 || $0 == 46 || ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }) else {
      throw GeometryFault("\"\(name)\" is no name for values: letters, numbers and _, a letter first.")
    }
    guard !ExpressionGround.names.contains(name), MeshExpression.functions[name] == nil else { throw GeometryFault("\"\(name)\" has a meaning of its own; take another name.") }
    switch name {
    case Self.uv:
      guard column.domain == .corner, column.kind != .number else { throw GeometryFault("\"\(name)\" takes a vector for each corner.") }
      if column.kind == .pair { return column }
      return PolyColumn(.corner, .pair, stride(from: 0, to: column.values.count, by: 3).flatMap { [column.values[$0], column.values[$0 + 1]] })
    case Self.hard:
      guard column.domain == .edge, column.kind == .number else { throw GeometryFault("\"\(name)\" takes a number for each edge.") }
      return column
    default: return column
    }
  }

  // MARK: Expression

  private func worked(_ text: String, _ domain: PolyDomain, _ x: OperationInput) throws -> PolyColumn {
    do {
      let expression = try MeshExpression(text, ExpressionGround(self, domain, PolyTopology(self)))
      return PolyColumn(domain, expression.isVector ? .vector : .number, try expression.work(goOn: x.goOn))
    } catch let fault as ExpressionFault {
      throw GeometryFault(fault.localizedDescription)
    }
  }

  // MARK: Measure

  private func measured(_ x: OperationInput) throws -> PolyColumn {
    let domain = x.domain, topology = PolyTopology(self)
    var values: [Float]
    switch x.text("what") {
    case "area":
      values = self.values(of: PolyColumn(.face, .number, (0..<faceCount).map { simd_length(areaVector($0)) / 2 }), on: domain, topology)
    case "height":
      let axis = x.axis(), low = bounds.min[axis]
      values = places(domain, topology).map { $0[axis] - low }
    case "distance":
      guard let other = x.other else { throw GeometryFault("Choose the other object.") }
      guard !other.isEmpty else { throw GeometryFault("The other object has no faces.") }
      let far = Distance(other), places = places(domain, topology)
      values = [Float](repeating: 0, count: places.count)
      for i in places.indices {
        if i & 1023 == 0 { try x.goOn() }
        let p = SIMD3<Double>(places[i])
        values[i] = far.nearest(p).map { Float(simd_distance($0.place, p)) } ?? 0
      }
    default:  // bend
      values = self.values(of: PolyColumn(.point, .number, bends(topology)), on: domain, topology)
    }
    switch x.text("scale") {
    case "real": break
    case "between":
      let low = x.float("low"), high = x.float("high")
      guard low != high else { throw GeometryFault("Low and High are the same.") }
      values = values.map { min(1, max(0, ($0 - low) / (high - low))) }
    default:
      let low = values.min() ?? 0, high = values.max() ?? 0
      values = values.map { high > low ? ($0 - low) / (high - low) : 0 }
    }
    if x.flag("invert") { values = values.map { x.text("scale") == "real" ? -$0 : 1 - $0 } }
    return PolyColumn(domain, .number, values)
  }

  /// How sharply the surface turns at each point, in degrees: the most at any edge there, above 0 outward, below 0 inward.
  private func bends(_ topology: PolyTopology) -> [Float] {
    let faces = normals(.face, topology)
    var most = [Float](repeating: 0, count: pointCount)
    for c in corners.indices {
      let t = Int(topology.twin[c])
      guard t > c else { continue }
      let a = faces[Int(topology.faceOf[c])], b = faces[Int(topology.faceOf[t])]
      guard a != .zero, b != .zero else { continue }
      let p = Int(corners[c]), q = Int(corners[Int(topology.next[c])]), along = positions[q] - positions[p], turn = cross(a, b)
      let angle = atan2(length(turn), dot(a, b)) * 180 / .pi * (dot(turn, along) < 0 ? -1 : 1)
      for i in [p, q] where abs(angle) > abs(most[i]) { most[i] = angle }
    }
    return most
  }

  // MARK: Transfer

  private func transferred(_ x: OperationInput) throws -> [(name: String, column: PolyColumn)] {
    guard let other = x.other else { throw GeometryFault("Choose the other object.") }
    guard !other.isEmpty else { throw GeometryFault("The other object has no faces.") }
    let wanted = x.text("column"), topology = PolyTopology(self)
    let names = wanted.isEmpty ? other.columns.keys.sorted().filter { other.columns[$0]!.domain != .edge } : [wanted]
    guard !names.isEmpty else { throw GeometryFault("The other object has no values.") }
    let surface = Distance(other), theirs = PolyTopology(other)
    var nearest = [PolyDomain: [(corners: SIMD3<Int32>, share: SIMD3<Float>, place: SIMD3<Float>)]]()
    func find(_ domain: PolyDomain) throws -> [(corners: SIMD3<Int32>, share: SIMD3<Float>, place: SIMD3<Float>)] {
      if let known = nearest[domain] { return known }
      var places = places(domain, topology)
      // A corner looks from a little inside its face: at a seam it takes the values of its own side.
      if domain == .corner { for c in places.indices { places[c] += (center(Int(topology.faceOf[c])) - places[c]) * 1e-3 } }
      let found = try places.enumerated().map { i, p in
        if i & 1023 == 0 { try x.goOn() }
        let hit = surface.nearest(SIMD3<Double>(p))!
        return (surface.corners[hit.triangle], SIMD3<Float>(hit.share), SIMD3<Float>(hit.place))
      }
      nearest[domain] = found
      return found
    }
    return try names.map { name in
      if name == "position" { return (name, PolyColumn(.point, .vector, try find(.point).flatMap { [$0.place.x, $0.place.y, $0.place.z] })) }
      guard let column = other.columns[name] else {
        let known = other.columns.keys.sorted().map { "\"\($0)\"" }.joined(separator: ", ")
        throw GeometryFault("The other object has no values \"\(name)\"\(known.isEmpty ? "." : ", only \(known).")")
      }
      guard column.domain != .edge else { throw GeometryFault("Values of edges cannot be taken over.") }
      let width = column.kind.width, isFace = column.domain == .face
      let values = isFace ? column.values : other.values(of: column, on: .corner, theirs)
      return (name, PolyColumn(column.domain, column.kind, try find(column.domain).flatMap { corners, share, _ in
        (0..<width).map { k in
          if isFace { return values[Int(theirs.faceOf[Int(corners.x)]) * width + k] }
          return values[Int(corners.x) * width + k] * share.x + values[Int(corners.y) * width + k] * share.y + values[Int(corners.z) * width + k] * share.z
        }
      }))
    }
  }

  // MARK: New faces and edges

  /// What a step made new, for a wire from its second output: faces with identities that were not there before.
  func newFaces(since old: PolyMesh) -> PolyPick {
    let known = Set(old.faceIDs)
    return PolyPick(.face, faceIDs.map { !known.contains($0) })
  }
}

extension OperationInput {
  var domain: PolyDomain { ["edges": .edge, "faces": .face, "corners": .corner][text("of")] ?? .point }
}
