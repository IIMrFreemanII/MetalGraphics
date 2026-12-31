import simd

/// A surface drawn as something that has a thickness: what is drawn of it moves out by half of that, the same is there once more from behind, and a wall goes along its rim. What has no open edge
/// stays as it is.
public struct SheetMesh: Sendable {
  /// The vertices of what was drawn come first, in their order.
  public private(set) var mesh: DrawnMesh
  /// For each vertex the point that it goes with, and the vertex that it is made of.
  public private(set) var points: [Int32], from: [Int32]

  /// `points` says for each vertex of what is drawn which point it is.
  public init(_ drawn: DrawnMesh, points: [Int32], thickness: Float) {
    (mesh, self.points, from) = (drawn, points, drawn.positions.indices.map { Int32($0) })
    let sides = drawn.indices.map { points[Int($0)] }, count = Int(points.max() ?? -1) + 1, triangles = sides.count / 3
    guard triangles > 0, thickness > 0 else { return }
    var places = [SIMD3<Float>](repeating: .zero, count: count)
    for (v, p) in points.enumerated() { places[Int(p)] = drawn.positions[v] }
    let topology = PolyTopology(PolyMesh(positions: places, corners: sides, starts: (0...triangles).map { Int32(3 * $0) }))
    func isRim(_ c: Int) -> Bool { topology.faces[Int(topology.edgeOf[c])] == 1 }

    // What hangs together with an open edge is a sheet.
    var part = (0..<count).map { Int32($0) }
    func root(_ p: Int32) -> Int32 {
      var p = p
      while part[Int(p)] != p {
        part[Int(p)] = part[Int(part[Int(p)])]
        p = part[Int(p)]
      }
      return p
    }
    for t in 0..<triangles { for k in 1..<3 { part[Int(root(sides[3 * t + k]))] = root(sides[3 * t]) } }
    var isSheet = [Bool](repeating: false, count: count), up = [SIMD3<Float>](repeating: .zero, count: count)
    for c in sides.indices where isRim(c) { isSheet[Int(root(sides[c]))] = true }
    guard isSheet.contains(true) else { return }
    for t in 0..<triangles {
      let (a, b, c) = (Int(sides[3 * t]), Int(sides[3 * t + 1]), Int(sides[3 * t + 2])), n = cross(places[b] - places[a], places[c] - places[a])
      up[a] += n
      up[b] += n
      up[c] += n
    }
    for p in up.indices {
      let size = length(up[p])
      up[p] = size > 0 && isSheet[Int(root(Int32(p)))] ? up[p] / size : .zero
    }

    let half = thickness / 2
    func add(_ v: Int, _ side: Float, _ normal: SIMD3<Float>) -> UInt32 {
      mesh.positions.append(drawn.positions[v] + up[Int(points[v])] * side * half)
      mesh.normals.append(normal)
      mesh.uv.append(drawn.uv[v])
      self.points.append(points[v])
      from.append(Int32(v))
      return UInt32(mesh.positions.count - 1)
    }
    for v in drawn.positions.indices { mesh.positions[v] += up[Int(points[v])] * half }
    var behind = [UInt32](repeating: .max, count: drawn.positions.count), way = [SIMD3<Float>](repeating: .zero, count: drawn.positions.count), rim = [Int]()
    let hasInner = !drawn.inner.isEmpty
    for t in 0..<triangles where isSheet[Int(root(sides[3 * t]))] {
      let v = (0..<3).map { Int(drawn.indices[3 * t + $0]) }
      for i in v where behind[i] == .max { behind[i] = add(i, -1, -drawn.normals[i]) }
      mesh.indices += [behind[v[0]], behind[v[2]], behind[v[1]]]
      if hasInner { let x = drawn.inner[t]; mesh.inner.append((x & 1) << 2 | x & 2 | x >> 2) }
      for k in 0..<3 where isRim(3 * t + k) {
        let a = v[k], b = v[(k + 1) % 3], out = cross(drawn.positions[b] - drawn.positions[a], up[Int(points[a])] + up[Int(points[b])]), size = length(out)
        if size > 0 {
          way[a] += out / size
          way[b] += out / size
        }
        rim.append(3 * t + k)
      }
    }
    var wall = [UInt32](repeating: .max, count: drawn.positions.count)
    for c in rim {
      let a = Int(drawn.indices[c]), b = Int(drawn.indices[c % 3 == 2 ? c - 2 : c + 1])
      for v in [a, b] where wall[v] == .max {
        let size = length(way[v]), normal = size > 0 ? way[v] / size : drawn.normals[v]
        wall[v] = add(v, 1, normal)
        _ = add(v, -1, normal)
      }
      mesh.indices += [wall[a] + 1, wall[b] + 1, wall[b], wall[a] + 1, wall[b], wall[a]]
      if hasInner { mesh.inner += [4, 1] }
    }
  }
}

/// Where an open surface ends.
public struct SurfaceRim: Equatable, Sendable {
  /// The points at its ends, by their numbers, and those of them where it turns by more than 40°.
  public private(set) var points = [Int](), corners = [Int]()
  public init(_ places: [SIMD3<Float>], _ triangles: [SIMD3<UInt32>]) {
    let topology = PolyTopology(PolyMesh(positions: places, corners: triangles.flatMap { [Int32($0.x), Int32($0.y), Int32($0.z)] }, starts: (0...triangles.count).map { Int32(3 * $0) }))
    var ways = [[SIMD3<Float>]](repeating: [], count: places.count)
    for (e, ends) in topology.edges.enumerated() where topology.faces[e] == 1 {
      let way = places[Int(ends.y)] - places[Int(ends.x)]
      ways[Int(ends.x)].append(way)
      ways[Int(ends.y)].append(-way)
    }
    let least: Float = 0.766   // cos 40°
    for (p, ways) in ways.enumerated() where !ways.isEmpty {
      points.append(p)
      if ways.count != 2 || -dot(ways[0], ways[1]) < least * length(ways[0]) * length(ways[1]) { corners.append(p) }
    }
  }
}

/// How fine and how even the triangles of a surface are, for what bends by them.
public struct SurfaceGrain: Equatable, Sendable {
  public let points, triangles: Int
  /// In the unit of its places: all of it, and how long a usual side is.
  public let area, side: Float
  /// Whether it has too few triangles to fold, and whether some are much smaller or thinner than others.
  public let isCoarse, isUneven: Bool

  public init(_ places: [SIMD3<Float>], _ triangles: [SIMD3<UInt32>]) {
    var sides = [Float](), areas = [Float](), thin = 0, low = SIMD3<Float>(repeating: .infinity), high = -low, used = [Bool](repeating: false, count: places.count)
    for t in triangles {
      let a = places[Int(t.x)], b = places[Int(t.y)], c = places[Int(t.z)], area = length(cross(b - a, c - a)) / 2
      let long = SIMD3<Float>(distance(a, b), distance(b, c), distance(c, a))
      sides += [long.x, long.y, long.z]
      areas.append(area)
      // 1 for one with three equal sides, 0 for a line.
      let even = 6.9282 * area / length_squared(long)
      if !(even >= 0.35) { thin += 1 }
      for p in [a, b, c] { (low, high) = (simd_min(low, p), simd_max(high, p)) }
      for i in [t.x, t.y, t.z] { used[Int(i)] = true }
    }
    sides.sort()
    areas.sort()
    let count = areas.count
    (points, self.triangles, area, side) = (used.reduce(0) { $0 + ($1 ? 1 : 0) }, count, areas.reduce(0, +), sides.isEmpty ? 0 : sides[sides.count / 2])
    isCoarse = points < 400 || side > length(high - low) / 20
    isUneven = count > 0 && (thin * 20 > count || areas[count * 19 / 20] > 6 * areas[count / 20])
  }
  /// How long the sides of even triangles have to be for so many points.
  public func side(for points: Int) -> Float { (area / (0.866 * Float(max(points, 1)))).squareRoot() }
}
