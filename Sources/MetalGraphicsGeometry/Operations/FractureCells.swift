import simd

/// The room around a shape in cells, one for each of some seeds: every place belongs to the seed nearest to it. Every wall is made once
/// and used by the cells on both sides, and one field of noise bends all of them, so the cells always fit together without a gap.
struct FractureCells {
  /// The box whose room is shared out.
  let low, high: SIMD3<Double>
  let seeds: [SIMD3<Double>]
  private(set) var points: [SIMD3<Double>] = []

  /// A side between two cells, or of one with the end of the room, below 0. It faces out of `cell`.
  struct Wall { let cell: Int, other: Int; let faces: [[Int32]] }
  private(set) var walls: [Wall] = []
  /// The walls of each cell.
  private(set) var around: [[Int]]

  /// Which planes meet in a corner, in order: seeds by their number, the ends of the room from −1 to −6.
  private typealias Key = SIMD4<Int32>
  private struct Corner { let planes: SIMD3<Int32>; let place: SIMD3<Double> }

  /// Walls are cut in triangles about `grain` long; without it they are flat, in as few as there can be. Both cells need the same ones:
  /// where a wall goes through a surface, each triangle leaves a line of its own.
  init(_ seeds: [SIMD3<Double>], low: SIMD3<Double>, high: SIMD3<Double>, grain: Double?) {
    self.seeds = seeds
    self.low = low
    self.high = high
    around = Array(repeating: [], count: seeds.count)
    var number = [Key: Int32](), edges = [SIMD2<Int32>: [Int32]]()
    for i in seeds.indices {
      let corners = corners(of: i)
      for other in Set(corners.flatMap { [$0.planes.x, $0.planes.y, $0.planes.z] }).sorted() where other < 0 || other > i {
        let out = other < 0 ? Self.way(other) : seeds[Int(other)] - seeds[i]
        let own = corners.filter { any($0.planes .== other) }
        guard own.count >= 3 else { continue }
        let middle = own.reduce(.zero) { $0 + $1.place } / Double(own.count)
        let u = simd_normalize(cross(out, abs(out.x) < 0.6 * simd_length(out) ? [1, 0, 0] : [0, 1, 0])), v = simd_normalize(cross(out, u))
        let ring = own.map { c -> (Double, Key) in
          let d = c.place - middle
          return (atan2(dot(d, v), dot(d, u)), Self.key(Int32(i), c.planes))
        }.sorted { $0.0 < $1.0 }.map { key -> Int32 in
          if let n = number[key.1] { return n }
          points.append(place(key.1))
          number[key.1] = Int32(points.count - 1)
          return Int32(points.count - 1)
        }
        let wall = Wall(cell: i, other: Int(other), faces: grain.map { faces(ring, middle, $0, isEnd: other < 0, &edges) } ?? Self.strip(ring))
        around[i].append(walls.count)
        if other >= 0 { around[Int(other)].append(walls.count) }
        walls.append(wall)
      }
    }
  }

  /// Every corner moved by `move`, which has to say the same for the same place. Where that would fold a wall over, less so: a crack that
  /// lies back on itself shows on the outside.
  mutating func bend(_ move: (SIMD3<Double>) -> SIMD3<Double>) {
    let flat = points
    for i in points.indices { points[i] += move(points[i]) }
    func area(_ face: [Int32], _ points: [SIMD3<Double>]) -> SIMD3<Double> {
      let a = points[Int(face[0])]
      return cross(points[Int(face[1])] - a, points[Int(face[2])] - a)
    }
    let ways = walls.map { wall in simd_normalize(wall.faces.reduce(.zero) { $0 + area($1, flat) }) }
    for _ in 0..<16 {
      var isSteep = [Bool](repeating: false, count: points.count), isDone = true
      for (wall, way) in zip(walls, ways) {
        for face in wall.faces {
          let turned = area(face, points)
          guard dot(turned, way) < 0.35 * simd_length(turned) else { continue }
          for p in face { isSteep[Int(p)] = true }
          isDone = false
        }
      }
      if isDone { return }
      for i in points.indices where isSteep[i] { points[i] = (points[i] + flat[i]) / 2 }
    }
  }

  /// One cell, closed. The column `wall` has for each face the number of the cell behind it, from 1.
  func mesh(_ cell: Int, wall name: String) -> PolyMesh {
    var number = [Int32: Int32](), places = [SIMD3<Float>](), corners = [Int32](), starts: [Int32] = [0], behind = [Float]()
    for w in around[cell] {
      let wall = walls[w], isMine = wall.cell == cell
      for face in wall.faces {
        for p in isMine ? face : face.reversed() {
          if number[p] == nil {
            number[p] = Int32(places.count)
            places.append(SIMD3<Float>(points[Int(p)]))
          }
          corners.append(number[p]!)
        }
        starts.append(Int32(corners.count))
        behind.append(Float((isMine ? wall.other : wall.cell) + 1))
      }
    }
    var mesh = PolyMesh(positions: places, corners: corners, starts: starts)
    mesh.columns[name] = PolyColumn(.face, .number, behind)
    return mesh
  }

  // MARK: The cells

  private static func way(_ end: Int32) -> SIMD3<Double> {
    var way = SIMD3<Double>.zero
    way[Int(-end - 1) / 2] = end % 2 == 0 ? 1 : -1
    return way
  }
  /// Where the end of the room lies on its axis.
  private func end(_ end: Int32) -> Double { (end % 2 == 0 ? high : low)[Int(-end - 1) / 2] }

  private static func key(_ cell: Int32, _ planes: SIMD3<Int32>) -> Key {
    let sorted = [cell, planes.x, planes.y, planes.z].sorted()
    return [sorted[0], sorted[1], sorted[2], sorted[3]]
  }

  /// Where the planes of a corner meet, worked out the same way whichever of its cells asks.
  private func place(_ key: Key) -> SIMD3<Double> {
    let first = (0..<4).first { key[$0] >= 0 }!, seed = seeds[Int(key[first])]
    var rows = [SIMD3<Double>](), sums = [Double]()
    for k in 0..<4 where k != first {
      if key[k] < 0 {
        rows.append(Self.way(key[k]))
        sums.append(dot(Self.way(key[k]), SIMD3(repeating: end(key[k])) - seed))
      } else {
        let d = seeds[Int(key[k])] - seed
        rows.append(d)
        sums.append(length_squared(d) / 2)
      }
    }
    let n = cross(rows[1], rows[2]), det = dot(rows[0], n)
    return seed + (n * sums[0] + cross(rows[2], rows[0]) * sums[1] + cross(rows[0], rows[1]) * sums[2]) / det
  }

  /// The room, cut by the plane half way to every other seed that is near enough to matter.
  private func corners(of i: Int) -> [Corner] {
    let seed = seeds[i]
    var corners = [Corner]()
    for x in [-1, -2] as [Int32] { for y in [-3, -4] as [Int32] { for z in [-5, -6] as [Int32] {
      corners.append(Corner(planes: [x, y, z], place: [end(x), end(y), end(z)]))
    } } }
    let others = seeds.indices.filter { $0 != i }.map { (simd_distance_squared(seeds[$0], seed), $0) }.sorted { $0 < $1 }
    var reach = corners.reduce(0) { max($0, simd_distance_squared($1.place, seed)) }
    for (far, j) in others {
      if far >= 4 * reach { break }
      let way = seeds[j] - seed, limit = far / 2
      let side = corners.map { dot($0.place - seed, way) - limit }
      guard side.contains(where: { $0 > 0 }) else { continue }
      var next = corners.indices.filter { side[$0] <= 0 }.map { corners[$0] }
      for a in corners.indices where side[a] <= 0 {
        for b in corners.indices where side[b] > 0 {
          // An edge is where two planes meet that both ends lie on.
          let p = corners[a].planes, q = corners[b].planes
          let shared = (0..<3).filter { any(q .== p[$0]) }
          guard shared.count == 2 else { continue }
          let part = side[a] / (side[a] - side[b])
          next.append(Corner(planes: [p[shared[0]], p[shared[1]], Int32(j)], place: corners[a].place + (corners[b].place - corners[a].place) * part))
        }
      }
      corners = next
      reach = corners.reduce(0) { max($0, simd_distance_squared($1.place, seed)) }
    }
    return corners
  }

  // MARK: Walls in triangles

  /// A strip across an outline without hollows.
  private static func strip(_ ring: [Int32]) -> [[Int32]] {
    var out = [[Int32]](), low = 0, high = ring.count - 1
    while high - low >= 2 {
      out.append([ring[low], ring[low + 1], ring[high]])
      low += 1
      guard high - low >= 2 else { break }
      out.append([ring[low], ring[high - 1], ring[high]])
      high -= 1
    }
    return out
  }

  private static func rows(_ long: Double) -> Int { long.isFinite ? Int(min(200, max(1, long.rounded(.up)))) : 1 }

  /// Rings of triangles from the outline of a wall to its middle. An outline's side has the same points for every wall that ends there.
  private mutating func faces(_ ring: [Int32], _ middle: SIMD3<Double>, _ grain: Double, isEnd: Bool, _ edges: inout [SIMD2<Int32>: [Int32]]) -> [[Int32]] {
    var sides = [[Int32]]()
    for (k, a) in ring.enumerated() {
      let b = ring[(k + 1) % ring.count], key = SIMD2(min(a, b), max(a, b))
      if edges[key] == nil {
        let from = points[Int(key.x)], way = points[Int(key.y)] - from, count = Self.rows(simd_length(way) / grain)
        var side = [key.x]
        for i in 1..<count {
          points.append(from + way * (Double(i) / Double(count)))
          side.append(Int32(points.count - 1))
        }
        edges[key] = side + [key.y]
      }
      sides.append(a < b ? edges[key]! : edges[key]!.reversed())
    }
    let wide = ring.reduce(0) { $0 + simd_distance(points[Int($1)], middle) } / Double(ring.count)
    let rows = isEnd ? 1 : Self.rows(wide / grain - 0.5)
    var faces = [[Int32]]()
    points.append(middle)
    let center = Int32(points.count - 1)
    let outline = ring.map { points[Int($0)] }
    for row in 1...rows {
      let scale = 1 - Double(row) / Double(rows)
      if row == rows {
        for side in sides { for i in 1..<side.count { faces.append([side[i - 1], side[i], center]) } }
        break
      }
      let ends = outline.map { p -> Int32 in
        points.append(middle + (p - middle) * scale)
        return Int32(points.count - 1)
      }
      var next = [[Int32]]()
      for (k, side) in sides.enumerated() {
        let a = ends[k], b = ends[(k + 1) % ends.count], from = points[Int(a)], way = points[Int(b)] - from
        let count = Self.rows(simd_length(way) / grain)
        var inner = [a]
        for i in 1..<count {
          points.append(from + way * (Double(i) / Double(count)))
          inner.append(Int32(points.count - 1))
        }
        inner.append(b)
        var i = 0, j = 0
        while i < side.count - 1 || j < inner.count - 1 {
          let outside = Double(i + 1) / Double(side.count - 1), inside = Double(j + 1) / Double(inner.count - 1)
          if j == inner.count - 1 || i < side.count - 1 && outside <= inside {
            faces.append([side[i], side[i + 1], inner[j]])
            i += 1
          } else {
            faces.append([side[i], inner[j + 1], inner[j]])
            j += 1
          }
        }
        next.append(inner)
      }
      sides = next
    }
    return faces
  }
}
