import Foundation
import simd

/// A curve laid out for short links that go along it: in pieces of one length, some for each link, so that its points are where two links meet and at even places between.
public struct RopeCurve: Sendable {
  /// So many pieces of the curve go with one link.
  public static let pieces = 4
  /// Only the curve, with a value at each point that says how far along it is (`RopeMesh` finds it in what is made of the curve).
  public let mesh: PolyMesh
  public let isClosed: Bool
  /// Where links meet, with both ends. A closed one goes on from the last of them to the first.
  public var joints: [SIMD3<Float>] { stride(from: 0, to: mesh.pointCount, by: Self.pieces).map { mesh.positions[$0] } }

  static let along = "rope"
  /// The least turn that is a corner and not a round place, as its cosine.
  private static let corner = cos(Double.pi / 6)
  private let places: [SIMD3<Double>], from: [(Int, Int, Double)], source: PolyMesh, stretch: SIMD3<Double>

  /// How long the curve is, as `stretch` makes it.
  public let length: Float

  /// `mesh` has one curve and nothing else that counts. With `stretch` its lengths are measured as the object that it belongs to is scaled.
  public init(_ mesh: PolyMesh, stretch: SIMD3<Float> = .one) throws {
    let found = mesh.lines.compactMap { PolyMesh.Path($0, mesh) }
    guard let path = found.first else { throw GeometryFault("There is no curve here.") }
    guard found.count == 1 else { throw GeometryFault("There are \(found.count) curves here, and a rope is one.") }
    guard abs(stretch.x * stretch.y * stretch.z) > 1e-30 else { throw GeometryFault("It is flat: one of its scales is 0.") }
    let isClosed = path.isClosed
    // Between two of its points a round one goes on being round: along straight pieces the light would show each of them.
    let all = path.places.map { $0 * SIMD3<Double>(stretch) }, n = all.count, round = PolyMesh.curve(through: all, isClosed: isClosed, pieces: Self.between)
    func isCorner(_ i: Int) -> Bool {
      guard isClosed || i > 0 && i < n - 1 else { return false }
      let a = all[i] - all[(i + n - 1) % n], b = all[(i + 1) % n] - all[i]
      return simd_dot(a, b) < Self.corner * simd_length(a) * simd_length(b)
    }
    let corners = (0..<n).map(isCorner)
    var places = [SIMD3<Double>](), from = [(Int, Int, Double)]()
    for i in 0..<(isClosed ? n : n - 1) {
      let next = (i + 1) % n, isStraight = corners[i] || corners[next] || n < 3
      for k in 0..<Self.between {
        let t = Double(k) / Double(Self.between)
        places.append(isStraight ? all[i] + (all[next] - all[i]) * t : round[i * Self.between + k])
        from.append((path.points[i], path.points[next], t))
      }
    }
    places.append(isClosed ? all[0] : all[n - 1])
    from.append(isClosed ? (path.points[0], path.points[0], 0) : (path.points[n - 1], path.points[n - 1], 0))
    let length = Float((1..<places.count).reduce(0) { $0 + simd_distance(places[$1 - 1], places[$1]) })
    guard length > 0 else { throw GeometryFault("The curve has no length.") }
    (self.mesh, self.isClosed, self.places, self.from, source, self.stretch, self.length) = (mesh, isClosed, places, from, mesh, SIMD3<Double>(stretch), length)
  }
  private static let between = 8

  private init(_ curve: RopeCurve, _ mesh: PolyMesh) {
    (self.mesh, isClosed, places, from, source, stretch, length) = (mesh, curve.isClosed, curve.places, curve.from, curve.source, curve.stretch, curve.length)
  }

  /// The curve in even pieces for so many links. Values at its points go along, and of its groups each point has what the nearest one had.
  public func laid(for links: Int) -> RopeCurve {
    let count = links * Self.pieces, points = isClosed ? count : count + 1
    var along = [0.0]
    for i in 1..<places.count { along.append(along[i - 1] + simd_distance(places[i - 1], places[i])) }
    var positions = [SIMD3<Float>](), near = [(Int, Int, Float)](), i = 1
    for k in 0..<points {
      let s = along[along.count - 1] * Double(k) / Double(count)
      while i < places.count - 1, along[i] < s { i += 1 }
      let step = along[i] - along[i - 1], t = step > 0 ? min(max((s - along[i - 1]) / step, 0), 1) : 0
      positions.append(SIMD3<Float>((places[i - 1] + (places[i] - places[i - 1]) * t) / stretch))
      let a = from[i - 1], b = from[i], end = b.0 == a.0 && b.1 == a.1 ? b.2 : 1
      near.append((a.0, a.1, Float(a.2 + (end - a.2) * t)))
    }
    var made = PolyMesh(positions: positions, corners: [], starts: [0])
    made.lines = [PolyLine((0..<Int32(points)).map { $0 }, isClosed: isClosed)]
    for (name, column) in source.columns where column.domain == .point {
      let w = column.kind.width
      made.columns[name] = PolyColumn(.point, column.kind, near.flatMap { a, b, t in (0..<w).map { column.values[a * w + $0] * (1 - t) + column.values[b * w + $0] * t } })
    }
    for (name, group) in source.groups where group.domain == .point { made.groups[name] = PolyPick(.point, near.map { group.members[$2 < 0.5 ? $0 : $1] }) }
    // As a place on a circle, half of it for one that is open: what is made between two points then lies between them on a closed one too, where the last goes on to the first.
    made.columns[Self.along] = PolyColumn(.point, .pair, (0..<points).flatMap { k -> [Float] in
      let a = (isClosed ? 2 : 1) * Double.pi * Double(k) / Double(count)
      return [Float(cos(a)), Float(sin(a))]
    })
    return RopeCurve(self, made)
  }
}

/// What was made along a `RopeCurve`, as triangles whose vertices know with which link they go.
public struct RopeMesh: Sendable {
  public private(set) var mesh: DrawnMesh
  /// For each vertex its link, and how far along that it is, from 0 to 1.
  public private(set) var links: [UInt32] = [], parts: [Float] = []
  /// How far its surface is from the curve, on average, as the curve is stretched.
  public let radius: Float

  /// `mesh` was made of the mesh of `curve`, which is laid out for `count` links. When it `comesApart`, every link is a body by itself with both ends closed, so that it can go away from the next.
  public init(_ mesh: PolyMesh, along curve: RopeCurve, links count: Int, stretch: SIMD3<Float> = .one, comesApart: Bool = false) throws {
    guard let column = mesh.columns[RopeCurve.along], column.domain == .point, column.kind == .pair else { throw GeometryFault("Nothing goes along the curve here.") }
    let (drawn, points) = mesh.drawnFrom(), n = Float(count), isClosed = curve.isClosed, line = curve.mesh.positions
    let even = Float(RopeCurve.pieces)
    var places = [Float](repeating: 0, count: mesh.pointCount), far: Float = 0, counted = 0
    for p in places.indices {
      let x = column.values[2 * p], y = column.values[2 * p + 1]
      if x * x + y * y > 0.25 {
        let a = atan2(y, x), s = isClosed ? (a < 0 ? a + 2 * .pi : a) / (2 * .pi) : max(a, 0) / .pi
        places[p] = s * n
      } else {
        // Something that is not made of the curve goes with what of that is nearest.
        places[p] = Float(line.indices.min { simd_distance_squared(line[$0], mesh.positions[p]) < simd_distance_squared(line[$1], mesh.positions[p]) }!) / even
      }
      let ring = (places[p] * even).rounded()
      if abs(places[p] * even - ring) < 0.02 { places[p] = ring / even }
      if isClosed, places[p] >= n { places[p] -= n }
      let i = min(Int(places[p] * even), line.count - 1), next = i + 1 < line.count ? i + 1 : isClosed ? 0 : i, t = places[p] * even - Float(i)
      far += simd_length((mesh.positions[p] - line[i] - (line[next] - line[i]) * t) * stretch)
      counted += 1
    }
    radius = counted > 0 ? far / Float(counted) : 0
    self.mesh = drawn
    let at = points.map { places[Int($0)] }
    links = at.map { UInt32(min(Int($0), count - 1)) }
    parts = zip(at, links).map { $0 - Float($1) }
    if comesApart { part(at, count, isClosed) }
  }

  /// Gives each link points of its own where it meets the next, and closes its ends.
  private mutating func part(_ at: [Float], _ count: Int, _ isClosed: Bool) {
    let n = Float(count), old = mesh
    var owner = [Int32](repeating: -1, count: at.count), after = owner, rims = [[SIMD2<UInt32>]](repeating: [], count: 2 * count)
    func add(like v: Int, _ position: SIMD3<Float>, _ normal: SIMD3<Float>, _ link: Int, _ part: Float) -> UInt32 {
      mesh.positions.append(position)
      mesh.normals.append(normal)
      mesh.uv.append(old.uv[v])
      links.append(UInt32(link))
      parts.append(part)
      return UInt32(mesh.positions.count - 1)
    }
    for t in 0..<old.indices.count / 3 {
      let v = (0..<3).map { Int(old.indices[3 * t + $0]) }
      var p = v.map { at[$0] }
      if isClosed { for k in 1..<3 { if p[k] - p[0] > n / 2 { p[k] -= n } else if p[0] - p[k] > n / 2 { p[k] += n } } }
      let middle = (p[0] + p[1] + p[2]) / 3, first = isClosed ? middle.rounded(.down) : min(max(middle.rounded(.down), 0), n - 1), link = ((Int(first) % count) + count) % count
      let own = p.map { min(max($0 - first, 0), 1) }
      for k in 0..<3 {
        // The vertex as this link has it: the first link that needs it takes it as it is.
        var i = v[k]
        while owner[i] >= 0, owner[i] != Int32(link), after[i] >= 0 { i = Int(after[i]) }
        if owner[i] < 0 {
          owner[i] = Int32(link)
          (links[i], parts[i]) = (UInt32(link), own[k])
        } else if owner[i] != Int32(link) {
          let new = add(like: v[k], old.positions[v[k]], old.normals[v[k]], link, own[k])
          owner.append(Int32(link))
          after.append(-1)
          after[i] = Int32(new)
          i = Int(new)
        }
        mesh.indices[3 * t + k] = UInt32(i)
      }
      for k in 0..<3 {
        let a = own[k], b = own[(k + 1) % 3], c = own[(k + 2) % 3], edge = SIMD2(mesh.indices[3 * t + k], mesh.indices[3 * t + (k + 1) % 3])
        if a < 0.01, b < 0.01, c > 0.02 { rims[2 * link].append(edge) }
        if a > 0.99, b > 0.99, c < 0.98 { rims[2 * link + 1].append(edge) }
      }
    }
    if !isClosed { (rims[0], rims[2 * count - 1]) = ([], []) }
    let isCut = !mesh.inner.isEmpty
    for (k, rim) in rims.enumerated() where rim.count > 2 {
      let middle = rim.reduce(SIMD3<Float>.zero) { $0 + mesh.positions[Int($1.x)] } / Float(rim.count)
      var normal = SIMD3<Float>.zero, made = [UInt32: UInt32]()
      for e in rim { normal += cross(mesh.positions[Int(e.x)] - middle, mesh.positions[Int(e.y)] - middle) }
      let size = simd_length(normal), out = size > 0 ? -normal / size : [0, 1, 0], link = k / 2, part = Float(k % 2)
      func copy(_ v: UInt32) -> UInt32 {
        if let known = made[v] { return known }
        let new = add(like: 0, mesh.positions[Int(v)], out, link, part)
        mesh.uv[Int(new)] = mesh.uv[Int(v)]
        made[v] = new
        return new
      }
      let center = add(like: 0, middle, out, link, part)
      mesh.uv[Int(center)] = mesh.uv[Int(rim[0].x)]
      for e in rim {
        mesh.indices += [copy(e.y), copy(e.x), center]
        if isCut { mesh.inner.append(0b110) }
      }
    }
  }
}
