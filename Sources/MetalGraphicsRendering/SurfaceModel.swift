import Foundation
import simd

/// Per-element data survives the live Swift boundary. IDs refer to editable points
/// and polygons, including when a UV seam requires two rendered vertices.
public struct SurfaceData: Codable, Equatable, Sendable {
  public internal(set) var pointIDs: [UInt64]
  public internal(set) var faceIDs: [UInt64]
  public internal(set) var scalars: [String: [Float]] = [:]
  public internal(set) var groups: [String: [UInt64]] = [:]
  public internal(set) var cornerUV: [[SIMD2<Float>]]?
  public internal(set) var channels: [String: SurfaceChannel]?
  public internal(set) var vectors: [String: [SIMD3<Float>]]?
  /// Operations have made these faces: they may be bent or as thin as a hair, and are cut into triangles however that goes best.
  public internal(set) var isLoose: Bool?
  public func validate(_ surface: PolygonSurface) throws {
    let ids = Set(pointIDs)
    guard pointIDs.count == surface.points.count, ids.count == pointIDs.count,
      faceIDs.count == surface.primitives.count, Set(faceIDs).count == faceIDs.count,
      scalars.count <= 64, groups.count <= 128,
      scalars.allSatisfy({
        !$0.key.isEmpty && $0.key.utf8.count <= 80 && $0.value.count == pointIDs.count
          && $0.value.allSatisfy(\.isFinite)
      }),
      groups.allSatisfy({
        !$0.key.isEmpty && $0.key.utf8.count <= 80 && $0.value.allSatisfy(ids.contains)
      })
    else { throw GeometryInputError.topology }
    if let vectors {
      guard vectors.count <= 32,
        vectors.allSatisfy({
          !$0.key.isEmpty && $0.key.utf8.count <= 80 && $0.value.count == pointIDs.count
            && $0.value.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
        })
      else { throw GeometryInputError.points }
    }
    if let channels {
      let count = surface.primitives.reduce(0) { $0 + $1.count }
      let edges = try surface.halfEdges().enumerated().count { i, e in e.twin.map { $0 > i } ?? true
      }
      guard channels.count <= 64,
        channels.allSatisfy({ name, channel in
          !name.isEmpty && name.utf8.count <= 80 && channel.domain != .point
            && channel.values.count
              == (channel.domain == .edge ? edges : channel.domain == .face ? faceIDs.count : count)
            && channel.values.allSatisfy(\.isFinite)
        })
      else { throw GeometryInputError.points }
    }
    if let uv = cornerUV {
      guard uv.count == faceIDs.count,
        zip(uv, surface.primitives).allSatisfy({
          $0.count == $1.count && $0.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        })
      else { throw GeometryInputError.topology }
    }
  }
}

public struct GuideSection: Sendable {
  public var center: SIMD3<Float>, radius: SIMD2<Float>, twist: Float
  public init(_ center: SIMD3<Float>, _ radius: SIMD2<Float>, twist: Float = 0) {
    self.center = center
    self.radius = radius
    self.twist = twist
  }
}

public struct ModelEdge: Hashable, Sendable {
  public let a, b: Int
  public init(_ i: Int, _ j: Int) {
    a = min(i, j)
    b = max(i, j)
  }
}

public struct SurfaceModel: Sendable {
  public typealias V = SIMD3<Float>
  public typealias UV = SIMD2<Float>
  public internal(set) var surface: PolygonSurface
  public internal(set) var data: SurfaceData
  var nextPoint: UInt64
  var nextFace: UInt64
  public init(_ surface: PolygonSurface) throws {
    _ = try surface.halfEdges()
    self.surface = surface
    data = SurfaceData(
      pointIDs: surface.points.indices.map { UInt64($0) },
      faceIDs: surface.primitives.indices.map { UInt64($0) })
    nextPoint = UInt64(surface.points.count)
    nextFace = UInt64(surface.primitives.count)
  }

  /// Cubic center guides, linearly interpolated section radii and twist in radians.
  /// Parallel transport avoids flipping the cross-section at an inflection point.
  public static func sweep(
    _ guides: [GuideSection], sides: Int = 16, steps: Int = 4, capped: Bool = true
  ) throws -> Self {
    guard (2...4096).contains(guides.count), (3...256).contains(sides), (1...128).contains(steps),
      ((guides.count - 1) * steps + 1) * sides <= 250000,
      guides.allSatisfy({ $0.radius.min() > 0 && $0.radius.max() < 10000 && $0.twist.isFinite })
    else { throw GeometryInputError.curve }
    let last = guides.count - 1
    var rings = [GuideSection]()
    for i in 0..<last {
      let b = guides[i]
      let c = guides[i + 1]
      // Bound the tangent by both adjacent spans. A short taper following a
      // long segment must not reverse the guide near its tip.
      func tangent(_ j: Int) -> V {
        let a = guides[max(j - 1, 0)].center
        let z = guides[min(j + 1, last)].center
        let mid = guides[j].center
        let t = (z - a) * 0.5
        if j == 0 || j == last { return t }
        let cap = 1.5 * min(distance(a, mid), distance(mid, z))
        return t * min(1, cap / max(length(t), 1e-9))
      }
      let v0 = tangent(i)
      let v1 = tangent(i + 1)
      for k in 0..<steps {
        let t = Float(k) / Float(steps)
        let f = t * t * (3 - 2 * t)
        var p = b.center + (c.center - b.center) * f
        p += v0 * (t * (1 - t) * (1 - t)) - v1 * (t * t * (1 - t))
        rings.append(
          GuideSection(
            p, b.radius + (c.radius - b.radius) * t, twist: b.twist + (c.twist - b.twist) * t))
      }
    }
    rings.append(guides[last])
    var vertices = [V]()
    var faces = [[Int]]()
    var uv = [[UV]]()
    var lengths = [Float](repeating: 0, count: rings.count)
    for i in 1..<rings.count {
      let d = distance(rings[i].center, rings[i - 1].center)
      guard d > 0.000001, d.isFinite else { throw GeometryInputError.curve }
      lengths[i] = lengths[i - 1] + d
    }
    var normal = V.zero
    var prev = V.zero
    var along = [Float]()
    for i in rings.indices {
      let section = rings[i]
      let tangent = normalize(
        rings[min(i + 1, rings.count - 1)].center - rings[max(0, i - 1)].center)
      guard tangent.x.isFinite else { throw GeometryInputError.curve }
      if i == 0 {
        normal = abs(tangent.x) < 0.9 ? [1, 0, 0] : [0, 0, 1]
      } else {
        guard dot(prev, tangent) > -0.9999 else { throw GeometryInputError.curve }
        normal = simd_quatf(from: prev, to: tangent).act(normal)
      }
      normal = normalize(normal - tangent * dot(tangent, normal))
      let binormal = cross(tangent, normal)
      prev = tangent
      let v = lengths[i] / lengths.last!
      for j in 0..<sides {
        let u = Float(j) / Float(sides)
        let angle = u * 2 * Float.pi + section.twist
        let dx = section.radius.x * cos(angle)
        let dy = section.radius.y * sin(angle)
        vertices.append(section.center + normal * dx + binormal * dy)
        along.append(v)
        if i > 0 {
          let a = (i - 1) * sides + j
          let b = (i - 1) * sides + (j + 1) % sides
          faces.append([a, b, b + sides, a + sides])
          let next = Float(j + 1) / Float(sides)
          let low = lengths[i - 1] / lengths.last!
          uv.append([[u, low], [next, low], [next, v], [u, v]])
        }
      }
    }
    if capped {
      for end in [0, rings.count - 1] {
        let order = end == 0 ? Array((0..<sides).reversed()) : Array(0..<sides)
        faces.append(order.map { end * sides + $0 })
        uv.append(
          order.map { j in
            let a = 2 * Float.pi * Float(j) / Float(sides)
            return UV(cos(a), sin(a)) * 0.5 + UV(repeating: 0.5)
          })
      }
    }
    var model = try Self(PolygonSurface(points: vertices, primitives: faces))
    model.data.cornerUV = uv
    try model.set(AttributeKey<PointDomain, Float>("point.along"), along)
    return model
  }

  public mutating func set(_ key: AttributeKey<PointDomain, Float>, _ values: [Float]) throws {
    guard values.count == surface.points.count, values.allSatisfy(\.isFinite), !key.name.isEmpty,
      key.name.utf8.count <= 80,
      !["point.restPosition", "point.restNormal", "point.position"].contains(key.name)
    else { throw GeometryInputError.points }
    data.scalars[key.name] = values
  }
  public func values(_ key: AttributeKey<PointDomain, Float>) throws -> [Float] {
    if let v = data.scalars[key.name] { return v }
    if let d = key.fallback { return Array(repeating: d, count: surface.points.count) }
    throw GeometryInputError.points
  }
  public mutating func group(_ name: String, where predicate: (V) -> Bool) {
    data.groups[name] = surface.points.indices.compactMap {
      predicate(surface.points[$0]) ? data.pointIDs[$0] : nil
    }
  }
  public mutating func edit(_ group: String? = nil, _ f: (V) -> V) throws {
    var members: Set<UInt64>?
    if let group {
      guard let ids = data.groups[group] else { throw GeometryInputError.points }
      members = Set(ids)
    }
    var p = surface.points
    for i in p.indices where members?.contains(data.pointIDs[i]) ?? true { p[i] = f(p[i]) }
    try PointCloud.points(p).validate()
    surface.points = p
  }
  public mutating func mirror(axis: Int) throws {
    guard (0..<3).contains(axis) else { throw GeometryInputError.points }
    let source = self
    try edit {
      var p = $0
      p[axis] = -p[axis]
      return p
    }
    surface.primitives = surface.primitives.map { Array($0.reversed()) }
    data.cornerUV = data.cornerUV?.map { Array($0.reversed()) }
    if let vectors = data.vectors {
      data.vectors = vectors.mapValues {
        $0.map { v in
          var q = v
          q[axis] = -q[axis]
          return q
        }
      }
    }
    try carry(source)
  }
  public mutating func twist(radiansPerUnit: Float, taper: Float = 0) throws {
    try edit { p in
      let angle = p.y * radiansPerUnit
      let k = max(0.001, 1 + p.y * taper)
      return V(
        k * (p.x * cos(angle) - p.z * sin(angle)), p.y, k * (p.x * sin(angle) + p.z * cos(angle)))
    }
  }
  public mutating func projectUV(_ axes: SIMD2<Int> = [0, 1]) throws {
    guard axes.x != axes.y, (0..<3).contains(axes.x), (0..<3).contains(axes.y) else {
      throw GeometryInputError.points
    }
    let p = surface.points
    var lo = p[0]
    var hi = p[0]
    for v in p {
      lo = simd_min(lo, v)
      hi = simd_max(hi, v)
    }
    let extent = simd_max(hi - lo, V(repeating: 0.000001))
    data.cornerUV = surface.primitives.map { face in
      face.map {
        let v = (p[$0] - lo) / extent
        return UV(v[axes.x], v[axes.y])
      }
    }
  }
  public mutating func offset(_ delta: [V], weight: Float) throws {
    guard delta.count == surface.points.count else { throw GeometryInputError.points }
    let p = zip(surface.points, delta).map { $0 + $1 * weight }
    try PointCloud.points(p).validate()
    surface.points = p
  }
  public mutating func lattice(_ corners: [V]) throws {
    guard corners.count == 8 else { throw GeometryInputError.points }
    var lo = surface.points[0]
    var hi = lo
    for p in surface.points {
      lo = simd_min(lo, p)
      hi = simd_max(hi, p)
    }
    let size = simd_max(hi - lo, V(repeating: 0.000001))
    try edit { p in
      let u = (p - lo) / size
      var out = p
      for i in 0..<8 {
        var w: Float = 1
        for a in 0..<3 { w *= (i & (1 << a)) == 0 ? 1 - u[a] : u[a] }
        out += corners[i] * w
      }
      return out
    }
  }
  /// Distance falloff for weights and localized displacement.
  public mutating func mask(
    _ key: AttributeKey<PointDomain, Float>, from a: V, to b: V, radius: Float
  ) throws {
    guard radius > 0, radius.isFinite else { throw GeometryInputError.points }
    let v = b - a
    try set(
      key,
      surface.points.map { p in
        let t = min(1, max(0, dot(p - a, v) / max(dot(v, v), 1e-15)))
        let x = max(0, 1 - distance(p, a + v * t) / radius)
        return x * x * (3 - 2 * x)
      })
  }
  public mutating func relax(_ strength: Float = 0.5, iterations: Int = 1) throws {
    guard (0...1).contains(strength), (1...32).contains(iterations) else {
      throw GeometryInputError.points
    }
    let edges = try surface.halfEdges()
    var pinned = Set<Int>()
    for e in edges where e.twin == nil {
      pinned.insert(e.origin)
      pinned.insert(edges[e.next].origin)
    }
    for _ in 0..<iterations {
      let p = surface.points
      var sum = [V](repeating: .zero, count: p.count)
      var count = [Int](repeating: 0, count: p.count)
      for e in edges {
        sum[e.origin] += p[edges[e.next].origin]
        count[e.origin] += 1
      }
      for i in p.indices where count[i] > 0 && !pinned.contains(i) {
        surface.points[i] = p[i] + (sum[i] / Float(count[i]) - p[i]) * strength
      }
    }
  }
  /// Keep all point columns and the top face identity through inset or extrusion.
  public mutating func extrude(face index: Int, by delta: V, inset: Float = 0) throws {
    guard surface.primitives.indices.contains(index), (0..<1).contains(inset),
      inset > 0 || length_squared(delta) > 1e-12
    else { throw GeometryInputError.topology }
    var out = self
    let face = surface.primitives[index]
    let center = face.reduce(V.zero) { $0 + surface.points[$1] } / Float(face.count)
    let start = surface.points.count
    for id in face {
      out.surface.points.append(center + (surface.points[id] - center) * (1 - inset) + delta)
      out.data.pointIDs.append(out.nextPoint)
      out.nextPoint += 1
      for (name, values) in data.scalars { out.data.scalars[name]?.append(values[id]) }
    }
    out.surface.primitives[index] = face.indices.map { start + $0 }
    for i in face.indices {
      let j = (i + 1) % face.count
      out.surface.primitives.append([face[i], face[j], start + j, start + i])
      out.data.cornerUV?.append([[0, 0], [1, 0], [1, 1], [0, 1]])
      out.data.faceIDs.append(out.nextFace)
      out.nextFace += 1
    }
    var sources = [Int: (Int, Int, Float)]()
    var parents = [Int: Int]()
    for (k, i) in face.enumerated() {
      for (name, col) in data.vectors ?? [:] { out.data.vectors?[name]?.append(col[i]) }
      sources[start + k] = (i, i, 0)
      parents[surface.primitives.count + k] = index
    }
    try out.carry(self, parents: parents, splits: sources)
    try out.validate()
    self = out
  }
  private func validate() throws {
    _ = try surface.halfEdges()
    try data.validate(surface)
  }
  /// Shading averages normals over the faces that share a point. With a `creaseAngle`, faces that
  /// meet at more than that many degrees get their own points, which keeps a plate's rim crisp.
  public func geometry(creaseAngle: Float? = nil) throws -> Geometry {
    if let creaseAngle { return try creased(creaseAngle).geometry() }
    try validate()
    var g = Geometry(surface: surface)
    g.modelData = data
    return g
  }
}

extension SurfaceModel {
  /// Split across every incident polygon, preserving separate UV seams.
  public mutating func split(_ edge: ModelEdge, at t: Float = 0.5) throws {
    guard t > 0, t < 1, edge.a >= 0, edge.b < surface.points.count, edge.a != edge.b else {
      throw GeometryInputError.topology
    }
    var out = self
    let id = surface.points.count
    var found = false
    for (f, face) in surface.primitives.enumerated() {
      for i in face.indices {
        let j = (i + 1) % face.count
        guard ModelEdge(face[i], face[j]) == edge else { continue }
        found = true
        out.surface.primitives[f].insert(id, at: i + 1)
        if let row = data.cornerUV?[f] {
          let u = face[i] == edge.a ? t : 1 - t
          out.data.cornerUV?[f].insert(row[i] + (row[j] - row[i]) * u, at: i + 1)
        }
      }
    }
    guard found else { throw GeometryInputError.topology }
    let p = surface.points
    out.surface.points.append(p[edge.a] + (p[edge.b] - p[edge.a]) * t)
    for (k, v) in data.scalars {
      out.data.scalars[k]?.append(v[edge.a] + (v[edge.b] - v[edge.a]) * t)
    }
    out.data.pointIDs.append(nextPoint)
    out.nextPoint += 1
    for (name, col) in data.vectors ?? [:] {
      out.data.vectors?[name]?.append(col[edge.a] * (1 - t) + col[edge.b] * t)
    }
    try out.carry(self, splits: [id: (edge.a, edge.b, t)])
    try out.validate()
    self = out
  }
  public mutating func bridge(_ a: [Int], _ b: [Int]) throws {
    guard a.count == b.count, a.count >= 3, Set(a + b).count == a.count * 2 else {
      throw GeometryInputError.topology
    }
    var out = self
    for i in a.indices {
      let j = (i + 1) % a.count
      out.surface.primitives.append([a[i], a[j], b[j], b[i]])
      out.data.faceIDs.append(out.nextFace)
      out.nextFace += 1
      out.data.cornerUV?.append([[0, 0], [1, 0], [1, 1], [0, 1]])
    }
    try out.carry(self)
    try out.validate()
    self = out
  }
  /// Explicit pairs keep the chosen survivor's identity, weights and location.
  public mutating func weld(_ remove: Int, into keep: Int) throws {
    guard remove != keep, surface.points.indices.contains(remove),
      surface.points.indices.contains(keep)
    else { throw GeometryInputError.points }
    var out = self
    out.surface.points.remove(at: remove)
    out.data.pointIDs.remove(at: remove)
    for key in (data.vectors ?? [:]).keys { out.data.vectors?[key]?.remove(at: remove) }
    for key in data.scalars.keys { out.data.scalars[key]?.remove(at: remove) }
    for (key, ids) in data.groups {
      out.data.groups[key] = Array(
        Set(ids.map { $0 == data.pointIDs[remove] ? data.pointIDs[keep] : $0 })
      ).sorted()
    }
    for (f, face) in surface.primitives.enumerated().reversed() {
      let mapped = face.map { i -> Int in
        let id = i == remove ? keep : i
        return id > remove ? id - 1 : id
      }
      let indices = mapped.indices.filter { mapped[$0] != mapped[($0 + 1) % mapped.count] }
      if indices.count < 3 {
        out.surface.primitives.remove(at: f)
        out.data.faceIDs.remove(at: f)
        out.data.cornerUV?.remove(at: f)
      } else {
        out.surface.primitives[f] = indices.map { mapped[$0] }
        if let row = data.cornerUV?[f] { out.data.cornerUV?[f] = indices.map { row[$0] } }
      }
    }
    try out.carry(self)
    try out.validate()
    self = out
  }
  /// Catmull–Clark on the editable polygons. Build deterministic face/edge indices
  /// once for each level, then use the same interpolation for position and weights.
  public mutating func subdivide(_ levels: Int = 1, creases: Set<ModelEdge> = []) throws {
    guard (0...4).contains(levels) else { throw GeometryInputError.topology }
    var sharp = creases
    var out = self
    for _ in 0..<levels { sharp = try out.refine(sharp) }
    self = out
  }
  private mutating func refine(_ creases: Set<ModelEdge>) throws -> Set<ModelEdge> {
    let faces = surface.primitives
    let count = surface.points.count
    let corners = faces.reduce(0) { $0 + $1.count }
    guard count + faces.count + corners <= 1_500_000 else { throw GeometryInputError.topology }
    var edgeID = [ModelEdge: Int]()
    var edges = [ModelEdge]()
    var owners = [[Int]]()
    var incident = [[Int]](repeating: [], count: count)
    for (f, face) in faces.enumerated() {
      for i in face.indices {
        let e = ModelEdge(face[i], face[(i + 1) % face.count])
        if edgeID[e] == nil {
          edgeID[e] = edges.count
          incident[e.a].append(edges.count)
          incident[e.b].append(edges.count)
          edges.append(e)
          owners.append([])
        }
        owners[edgeID[e]!].append(f)
      }
    }
    guard creases.allSatisfy({ edgeID[$0] != nil }) else { throw GeometryInputError.topology }
    let firstEdge = count + faces.count
    func blend(_ p: [V]) -> [V] {
      var out = p
      out.reserveCapacity(firstEdge + edges.count)
      let centers = faces.map { face in face.reduce(V.zero) { $0 + p[$1] } / Float(face.count) }
      out += centers
      for (i, e) in edges.enumerated() {
        var mid = (p[e.a] + p[e.b]) * 0.5
        if owners[i].count == 2 && !creases.contains(e) {
          mid = mid * 0.5 + (centers[owners[i][0]] + centers[owners[i][1]]) * 0.25
        }
        out.append(mid)
      }
      for i in p.indices where !incident[i].isEmpty {
        var crease = [Int]()
        var faceSum = V.zero
        var midSum = V.zero
        for j in incident[i] {
          let e = edges[j]
          let other = e.a == i ? e.b : e.a
          if owners[j].count == 1 || creases.contains(e) { crease.append(other) }
          for f in owners[j] { faceSum += centers[f] * 0.5 }
          midSum += p[i] + p[other]
        }
        let n = Float(incident[i].count)
        if crease.count == 2 {
          out[i] = p[i] * 0.75 + (p[crease[0]] + p[crease[1]]) * 0.125
        } else if crease.count < 2 && n >= 3 {
          out[i] = ((faceSum + midSum) / n + p[i] * (n - 3)) / n
        }
      }
      return out
    }
    var quads = [[Int]]()
    var ids = [UInt64]()
    var uv = [[UV]]()
    var nextSharp = Set<ModelEdge>()
    for edge in creases {
      let j = firstEdge + edgeID[edge]!
      nextSharp.insert(ModelEdge(edge.a, j))
      nextSharp.insert(ModelEdge(j, edge.b))
    }
    for (f, face) in faces.enumerated() {
      let row = data.cornerUV?[f]
      let center = (row?.reduce(UV.zero, +) ?? .zero) / Float(face.count)
      for i in face.indices {
        let prev = (i + face.count - 1) % face.count
        let next = (i + 1) % face.count
        let a = firstEdge + edgeID[ModelEdge(face[i], face[next])]!
        let b = firstEdge + edgeID[ModelEdge(face[i], face[prev])]!
        quads.append([face[i], a, count + f, b])
        if i == 0 {
          ids.append(data.faceIDs[f])
        } else {
          ids.append(nextFace)
          nextFace += 1
        }
        if let row {
          uv.append([row[i], (row[i] + row[next]) * 0.5, center, (row[i] + row[prev]) * 0.5])
        }
      }
    }
    for (name, values) in data.scalars {
      data.scalars[name] = blend(values.map { V(repeating: $0) }).map { $0.x }
    }
    if let vectors = data.vectors { data.vectors = vectors.mapValues(blend) }
    if let channels = data.channels {
      for (key, channel) in channels {
        var result = [Float]()
        let values = channel.values
        switch channel.domain {
        case .face:
          for (i, face) in faces.enumerated() {
            result += Array(repeating: values[i], count: face.count)
          }
        case .corner:
          var start = 0
          for face in faces {
            let row = Array(values[start..<(start + face.count)])
            let center = row.reduce(0, +) / Float(row.count)
            for k in row.indices {
              result += [
                row[k], (row[k] + row[(k + 1) % row.count]) / 2, center,
                (row[k] + row[(k + row.count - 1) % row.count]) / 2,
              ]
            }
            start += face.count
          }
        case .edge:
          var seen = Set<ModelEdge>()
          for quad in quads {
            for k in quad.indices {
              let e = ModelEdge(quad[k], quad[(k + 1) % 4])
              if seen.insert(e).inserted {
                result.append(e.a < count ? values[e.b - firstEdge] : 0)
              }
            }
          }
        case .point: throw GeometryInputError.points
        }
        data.channels?[key]?.values = result
      }
    }
    surface = PolygonSurface(points: blend(surface.points), primitives: quads)
    for _ in count..<surface.points.count {
      data.pointIDs.append(nextPoint)
      nextPoint += 1
    }
    data.faceIDs = ids
    if data.cornerUV != nil { data.cornerUV = uv }
    try validate()
    return nextSharp
  }
}

extension SurfaceModel {
  /// Give the faces on either side of an edge sharper than `degrees` their own points. Point data
  /// follows them; edge data does not, as the split edges are new.
  public func creased(_ degrees: Float) throws -> SurfaceModel {
    guard degrees > 0, degrees <= 180 else { throw GeometryInputError.points }
    let points = surface.points
    let faces = surface.primitives
    let limit = cos(degrees * .pi / 180)
    let normals = faces.map { f -> V in
      var n = V.zero
      for i in 1..<(f.count - 1) {
        n += cross(points[f[i]] - points[f[0]], points[f[i + 1]] - points[f[0]])
      }
      return n / max(simd_length(n), 1e-20)
    }
    // Every corner starts on its own. Corners that meet across a soft edge share a point again.
    typealias Side = (low: Int, high: Int, face: Int, a: Int, b: Int)
    var first = [Int]()
    var parent = [Int]()
    var sides = [Side]()
    for (f, face) in faces.enumerated() {
      let base = parent.count
      first.append(base)
      for i in face.indices {
        parent.append(base + i)
        let j = (i + 1) % face.count
        let forward = face[i] < face[j]
        sides.append(
          (
            min(face[i], face[j]), max(face[i], face[j]), f, base + (forward ? i : j),
            base + (forward ? j : i)
          ))
      }
    }
    func root(_ i: Int) -> Int {
      var i = i
      while parent[i] != i {
        parent[i] = parent[parent[i]]
        i = parent[i]
      }
      return i
    }
    sides.sort { ($0.low, $0.high, $0.face) < ($1.low, $1.high, $1.face) }
    for (e, g) in zip(sides, sides.dropFirst())
    where e.low == g.low && e.high == g.high && dot(normals[e.face], normals[g.face]) > limit {
      parent[root(e.a)] = root(g.a)
      parent[root(e.b)] = root(g.b)
    }
    var index = [Int](repeating: -1, count: parent.count)
    var source = [Int]()
    let split = faces.enumerated().map { f, face in
      face.indices.map { i -> Int in
        let r = root(first[f] + i)
        if index[r] < 0 {
          index[r] = source.count
          source.append(face[i])
        }
        return index[r]
      }
    }
    guard source.count > Set(source).count else { return self }
    var out = self
    out.surface = PolygonSurface(points: source.map { points[$0] }, primitives: split)
    var used = Set<Int>()
    var copies = [UInt64: [UInt64]]()
    out.data.pointIDs = source.map { i in
      if used.insert(i).inserted { return data.pointIDs[i] }
      defer { out.nextPoint += 1 }
      copies[data.pointIDs[i], default: []].append(out.nextPoint)
      return out.nextPoint
    }
    let kept = Set(out.data.pointIDs)
    out.data.groups = data.groups.mapValues { ids in
      ids.filter(kept.contains) + ids.flatMap { copies[$0] ?? [] }
    }
    out.data.scalars = data.scalars.mapValues { v in source.map { v[$0] } }
    out.data.vectors = data.vectors?.mapValues { v in source.map { v[$0] } }
    out.data.channels = data.channels?.filter { $0.value.domain != .edge }
    return out
  }
}
