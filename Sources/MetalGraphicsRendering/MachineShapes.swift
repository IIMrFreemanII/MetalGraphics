import Foundation
import simd

/// Exact solids for machine parts, in metres about the z axis. Every one is closed, so it has a volume and a mass.
public enum Solids {
  public typealias Point = SIMD2<Float>

  // MARK: Outlines

  public static func circle(_ radius: Float, at center: Point = .zero, points: Int = 32) -> [Point] {
    (0..<points).map { i in
      let a = Float(i) / Float(points) * 2 * .pi
      return center + radius * Point(cos(a), sin(a))
    }
  }
  /// An arc from one angle to another in degrees, both ends included.
  public static func arc(_ radius: Float, at center: Point = .zero, from a: Float, to b: Float, points: Int = 12) -> [Point] {
    (0...points).map { i in
      let t = (a + (b - a) * Float(i) / Float(points)) * .pi / 180
      return center + radius * Point(cos(t), sin(t))
    }
  }
  /// The outline with its corners cut round. One radius for all, as far as the sides are long enough.
  public static func rounded(_ outline: [Point], _ radius: Float, steps: Int = 5) -> [Point] {
    outline.indices.flatMap { i -> [Point] in
      let p = outline[i], a = outline[(i + outline.count - 1) % outline.count], b = outline[(i + 1) % outline.count]
      let u = simd_normalize(a - p), v = simd_normalize(b - p), turn = acos(min(1, max(-1, simd_dot(u, v))))
      guard turn < .pi - 0.02, turn > 0.02 else { return [p] }
      let back = min(radius / tan(turn / 2), 0.49 * simd_length(a - p), 0.49 * simd_length(b - p)), r = back * tan(turn / 2)
      let center = p + simd_normalize(u + v) * (r / sin(turn / 2))
      let from = p + u * back - center, to = p + v * back - center
      let angle = atan2(from.x * to.y - from.y * to.x, simd_dot(from, to))
      return (0...steps).map { k in
        let t = angle * Float(k) / Float(steps)
        return center + Point(from.x * cos(t) - from.y * sin(t), from.x * sin(t) + from.y * cos(t))
      }
    }
  }
  /// The outline that a tangent belt takes around circles, in order.
  public static func belt(_ circles: [(center: Point, radius: Float)], points: Int = 40) -> [Point] {
    let all = circles.flatMap { circle($0.radius, at: $0.center, points: points) }
    return hull(all)
  }
  public static func hull(_ points: [Point]) -> [Point] {
    let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    func half(_ list: [Point]) -> [Point] {
      var out = [Point]()
      for p in list {
        while out.count > 1, cross(out[out.count - 1] - out[out.count - 2], p - out[out.count - 2]) <= 1e-12 { out.removeLast() }
        out.append(p)
      }
      return Array(out.dropLast())
    }
    return half(sorted) + half(sorted.reversed())
  }
  static func cross(_ a: Point, _ b: Point) -> Float { a.x * b.y - a.y * b.x }
  static func area(_ p: [Point]) -> Float {
    p.indices.reduce(0) { $0 + cross(p[$1], p[($1 + 1) % p.count]) } / 2
  }
  /// The outline moved to its left, which is into the solid.
  static func inset(_ p: [Point], _ by: Float) -> [Point] {
    guard by != 0 else { return p }
    return p.indices.map { i in
      let a = p[(i + p.count - 1) % p.count], b = p[i], c = p[(i + 1) % p.count]
      let u = simd_normalize(b - a), v = simd_normalize(c - b)
      let m = Point(-u.y, u.x) + Point(-v.y, v.x)
      let size = simd_length_squared(m)
      guard size > 0.1 else { return b }
      return b + m * (2 * by / size)
    }
  }

  /// The cam outline that a roller follows: `path` is where the roller's centre goes as seen from the cam, once around.
  public static func lobe(following path: [Point], roller: Float) -> [Point] {
    let way = area(path) > 0 ? path : path.reversed()
    return thinned(inset(way, roller), 3e-4 * roller)
  }
  /// Without the points that lie on a straight line between others, give or take a distance.
  static func thinned(_ p: [Point], _ by: Float) -> [Point] {
    guard p.count > 8 else { return p }
    var out = [p[0]], from = 0, to = 2
    while to <= p.count {
      let a = p[from], b = p[to % p.count], way = simd_normalize(b - a)
      if to - from > p.count / 8 || (from + 1..<to).contains(where: { abs(cross(way, p[$0] - a)) > by }) {
        from = to - 1
        out.append(p[from])
      }
      to += 1
    }
    return out
  }

  // MARK: Solids

  /// A closed outline of (radius, height) turned about z, all the way or through a part of a circle in degrees.
  public static func turned(_ outline: [Point], sides: Int = 48, from start: Float = 0, through: Float = 360) -> PolygonSurface {
    let p = area(outline) > 0 ? outline : outline.reversed()
    let whole = through >= 359.999, columns = whole ? sides : sides + 1
    var points = [SIMD3<Float>](), index = [[Int]]()
    for q in p {
      if abs(q.x) < 1e-7 {
        index.append(Array(repeating: points.count, count: columns))
        points.append([0, 0, q.y])
      } else {
        index.append((0..<columns).map { points.count + $0 })
        for j in 0..<columns {
          let a = (start + through * Float(j) / Float(sides)) * .pi / 180
          points.append([q.x * cos(a), q.x * sin(a), q.y])
        }
      }
    }
    var faces = [[Int]]()
    for i in p.indices {
      let k = (i + 1) % p.count
      for j in 0..<sides {
        let n = (j + 1) % columns
        var face = [index[i][j], index[i][n], index[k][n], index[k][j]]
        if face[0] == face[1] { face.remove(at: 1) }
        if face.count > 2, face[face.count - 1] == face[face.count - 2] { face.removeLast() }
        if face.count > 2 { faces.append(face) }
      }
    }
    if !whole {
      for t in triangles([p]) {
        faces.append(t.map { index[$0][0] })
        faces.append(t.reversed().map { index[$0][columns - 1] })
      }
    }
    return PolygonSurface(points: points, primitives: faces)
  }
  /// A tube wall from one height to another, with its edges broken.
  public static func sleeve(inner: Float, outer: Float, from low: Float, to high: Float, edge: Float = 0.0003, sides: Int = 48) -> PolygonSurface {
    let e = min(edge, (outer - inner) * 0.3, (high - low) * 0.3)
    guard inner > 1e-6 else {
      return turned([[0, low], [outer - e, low], [outer, low + e], [outer, high - e], [outer - e, high], [0, high]], sides: sides)
    }
    return turned([
      [inner, low + e], [inner + e, low], [outer - e, low], [outer, low + e], [outer, high - e], [outer - e, high], [inner + e, high], [inner, high - e],
    ], sides: sides)
  }

  /// A plate: an outline with holes, from one height to another, with its edges broken by `bevel`.
  public static func plate(_ outline: [Point], holes: [[Point]] = [], from low: Float, to high: Float, bevel: Float = 0) -> PolygonSurface {
    let loops = [area(outline) > 0 ? outline : outline.reversed()] + holes.map { area($0) < 0 ? $0 : $0.reversed() }
    let b = min(bevel, (high - low) * 0.45)
    let none: Float = 0
    // Height and how far the outline is drawn in there.
    let levels = b > 0 ? [(low, b), (low + b, none), (high - b, none), (high, b)] : [(low, none), (high, none)]
    var points = [SIMD3<Float>](), faces = [[Int]]()
    let count = loops.reduce(0) { $0 + $1.count }
    for level in levels {
      for loop in loops { points += inset(loop, level.1).map { SIMD3($0, level.0) } }
    }
    for level in 0..<(levels.count - 1) {
      var first = level * count
      for loop in loops {
        for i in loop.indices {
          let k = (i + 1) % loop.count
          faces.append([first + i, first + k, first + k + count, first + i + count])
        }
        first += loop.count
      }
    }
    let top = (levels.count - 1) * count
    for t in triangles(loops.map { inset($0, b) }) {
      faces.append(t.map { $0 + top })
      faces.append(t.reversed())
    }
    return PolygonSurface(points: points, primitives: faces)
  }

  /// A round bar along a path, with flat ends. With a `bore` it is a pipe.
  public static func bar(_ path: [SIMD3<Float>], radius: Float, bore: Float = 0, sides: Int = 12) -> PolygonSurface {
    if bore > 0 {
      let out = bar(path, radius: radius, sides: sides), within = bar(path, radius: bore, sides: sides)
      let count = out.points.count, last = (path.count - 1) * sides
      var faces = Array(out.primitives.dropLast(2)) + within.primitives.dropLast(2).map { $0.reversed().map { $0 + count } }
      for j in 0..<sides {
        let k = (j + 1) % sides
        faces.append([k, j, count + j, count + k])
        faces.append([last + j, last + k, count + last + k, count + last + j])
      }
      return PolygonSurface(points: out.points + within.points, primitives: faces)
    }
    var points = [SIMD3<Float>](), faces = [[Int]]()
    var side = SIMD3<Float>.zero
    for i in path.indices {
      let ahead = simd_normalize(path[min(i + 1, path.count - 1)] - path[max(i - 1, 0)])
      if i == 0 { side = simd_normalize(simd_cross(ahead, abs(ahead.x) < 0.8 ? [1, 0, 0] : [0, 1, 0])) }
      side = simd_normalize(side - ahead * simd_dot(side, ahead))
      let up = simd_cross(ahead, side)
      for j in 0..<sides {
        let a = Float(j) / Float(sides) * 2 * .pi
        points.append(path[i] + radius * (cos(a) * side + sin(a) * up))
      }
    }
    for i in 0..<(path.count - 1) {
      for j in 0..<sides {
        let k = (j + 1) % sides
        faces.append([i * sides + j, i * sides + k, (i + 1) * sides + k, (i + 1) * sides + j])
      }
    }
    faces.append((0..<sides).reversed())
    faces.append((0..<sides).map { (path.count - 1) * sides + $0 })
    return PolygonSurface(points: points, primitives: faces)
  }
  /// A compression spring standing on z = 0, its end turns closed.
  public static func coil(radius: Float, wire: Float, height: Float, turns: Float, sides: Int = 10, steps: Int = 28) -> PolygonSurface {
    let count = Int(turns * Float(steps)), low = wire, high = height - wire
    return bar((0...count).map { i in
      let t = Float(i) / Float(count) * turns, a = t * 2 * .pi
      // Three quarters of a turn at each end lie flat.
      let climb = min(1, max(0, (t - 0.75) / (turns - 1.5)))
      return [radius * cos(a), radius * sin(a), low + (high - low) * climb]
    }, radius: wire, sides: sides)
  }

  /// A bar about z with a metric thread, right-handed as nearly all are, that runs out at both ends within a turn. An M12 for wheels has a `radius` of 6 mm and a `pitch` of 1.5 mm.
  public static func screw(radius: Float, pitch: Float, from low: Float, to high: Float, sides: Int = 16) -> PolygonSurface {
    // As ISO 68-1 has it: 60° between two flanks, an eighth of the pitch flat at the crest, and as deep as a bolt's.
    let deep = 0.6134 * pitch, core = radius - deep, crest = pitch / 16, foot = crest + deep * tan(.pi / 6), edge = min(deep / 2, (high - low) / 4)
    let profile: [(out: Float, up: Float)] = [(0, -foot), (1, -crest), (1, crest), (0, foot)], bottom = low + edge, top = high - edge
    let turns = Int(((top - bottom) / pitch).rounded(.up)) + 3, rows = profile.count * turns
    // Every column goes from below the thread to above it, a little higher than the one before. What is beyond an end lies on its rim, and is one point with it at last.
    var points = (0..<sides).flatMap { j -> [SIMD3<Float>] in
      let a = Float(j) / Float(sides) * 2 * .pi
      return (0..<rows).map { row in
        let one = profile[row % profile.count], z = bottom + pitch * (Float(row / profile.count - 1) + Float(j) / Float(sides)) + one.up
        let r = core + deep * one.out * min(max(min(z - bottom, top - z) / pitch, 0), 1)
        return [r * cos(a), r * sin(a), min(max(z, bottom), top)]
      }
    }
    // Once around it is a turn higher.
    func at(_ j: Int, _ row: Int) -> Int { j < sides ? j * rows + row : row + profile.count }
    var faces = (0..<sides).flatMap { j in
      (0..<(j + 1 < sides ? rows : rows - profile.count) - 1).map { [at(j, $0), at(j + 1, $0), at(j + 1, $0 + 1), at(j, $0 + 1)] }
    }
    for (z, row, isTop) in [(low, 0, false), (high, rows - 1, true)] {
      let first = points.count, rim = (0..<sides).map { first + $0 }
      points += (0..<sides).map { j in
        let a = Float(j) / Float(sides) * 2 * .pi
        return [(core - edge) * cos(a), (core - edge) * sin(a), z]
      }
      for j in 0..<sides {
        let k = (j + 1) % sides, face = [rim[j], rim[k], at(k, row), at(j, row)]
        faces.append(isTop ? face.reversed() : face)
      }
      faces.append(isTop ? rim : rim.reversed())
    }
    return clean(PolygonSurface(points: points, primitives: faces), within: pitch * 1e-4)
  }
  /// A hexagon nut about z: its upper corners cut off by a cone, as they are turned, so that each of its sides ends in an arc. `across` is what a spanner measures.
  public static func nut(across: Float, bore: Float, from low: Float, to high: Float) -> PolygonSurface {
    let half = across / 2, rim = half * 0.95, sink = (rim - bore) * 0.15, count = 24
    /// Around it with four points to a side: so far out, and so high.
    func ring(_ place: (_ side: Float) -> (Float, Float)) -> [SIMD3<Float>] {
      (0..<count).map { i in
        let a = Float(i) / Float(count) * 2 * .pi, (r, z) = place(half / cos(Float((i + 2) % 4 - 2) * .pi / 12))
        return [r * cos(a), r * sin(a), z]
      }
    }
    let rings = [
      ring { ($0, low) }, ring { ($0, high - ($0 - rim) * tan(.pi / 6)) }, ring { _ in (rim, high) }, ring { _ in (bore + sink, high) }, ring { _ in (bore, high - sink) }, ring { _ in (bore, low) },
    ]
    return PolygonSurface(points: rings.flatMap(\.self), primitives: rings.indices.flatMap { r in
      (0..<count).map { i in
        let next = (r + 1) % rings.count, j = (i + 1) % count
        return [r * count + i, r * count + j, next * count + j, next * count + i]
      }
    })
  }

  /// A closed solid cut through by a plane: what is left behind it, open where it was cut, and the cut face by itself.
  /// `normal` points to the side that is taken away. Its faces must be convex.
  public static func cut(_ s: PolygonSurface, at point: SIMD3<Float>, normal: SIMD3<Float>) -> (rest: PolygonSurface, face: PolygonSurface) {
    let way = simd_normalize(normal)
    var level = simd_dot(point, way)
    // A corner on the plane would be on neither side.
    let heights = s.points.map { simd_dot($0, way) }
    for _ in 0..<40 {
      guard heights.contains(where: { abs($0 - level) < 1e-7 }) else { break }
      level -= 4e-7
    }
    let away = heights.map { $0 > level }
    var points = [SIMD3<Float>](), faces = [[Int]](), kept = [Int: Int](), crossed = [SIMD2<Int>: Int](), next = [Int: Int]()
    func keep(_ i: Int) -> Int {
      if let k = kept[i] { return k }
      kept[i] = points.count
      points.append(s.points[i])
      return points.count - 1
    }
    func cross(_ a: Int, _ b: Int) -> Int {
      let key = SIMD2(min(a, b), max(a, b))
      if let k = crossed[key] { return k }
      let p = s.points[key.x], q = s.points[key.y], t = (level - heights[key.x]) / (heights[key.y] - heights[key.x])
      crossed[key] = points.count
      points.append(p + (q - p) * t)
      return points.count - 1
    }
    func clip(_ face: [Int]) {
      var out = [Int](), from = -1, to = -1
      for (i, a) in face.enumerated() {
        let b = face[(i + 1) % face.count]
        if !away[a] { out.append(keep(a)) }
        if away[a] != away[b] {
          let k = cross(a, b)
          out.append(k)
          if away[b] { from = k } else { to = k }
        }
      }
      guard out.count > 2 else { return }
      faces.append(out)
      // The cut face runs the other way along the same edge.
      if from >= 0, to >= 0 { next[to] = from }
    }
    for face in s.primitives {
      let changes = face.indices.count { away[face[$0]] != away[face[($0 + 1) % face.count]] }
      if changes > 2 {
        for i in 1..<(face.count - 1) { clip([face[0], face[i], face[i + 1]]) }
      } else { clip(face) }
    }

    let side = simd_normalize(simd_cross(abs(way.y) < 0.9 ? [0, 1, 0] : [1, 0, 0], way)), up = simd_cross(way, side)
    var loops = [[Int]]()
    while let start = next.keys.min() {
      var loop = [Int](), i = start
      while let to = next.removeValue(forKey: i) {
        loop.append(i)
        i = to
      }
      if loop.count > 2 { loops.append(loop) }
    }
    func flat(_ loop: [Int]) -> [Point] { loop.map { Point(simd_dot(points[$0], side), simd_dot(points[$0], up)) } }
    func holds(_ outline: [Point], _ p: Point) -> Bool {
      var inside = false
      for i in outline.indices {
        let a = outline[i], b = outline[(i + 1) % outline.count]
        if (a.y > p.y) != (b.y > p.y), p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) { inside.toggle() }
      }
      return inside
    }
    let shapes = loops.map { (ids: $0, flat: flat($0)) }.map { ($0.ids, $0.flat, area($0.flat)) }
    var outer = shapes.filter { $0.2 > 0 }.sorted { $0.2 < $1.2 }.map { (loops: [$0.1], ids: $0.0) }
    for hole in shapes where hole.2 < 0 {
      guard let k = outer.firstIndex(where: { holds($0.loops[0], hole.1[0]) }) else { continue }
      outer[k].loops.append(hole.1)
      outer[k].ids += hole.0
    }
    var faceIDs = [Int: Int](), cutPoints = [SIMD3<Float>](), cutFaces = [[Int]]()
    for shape in outer {
      for t in triangles(shape.loops) {
        cutFaces.append(t.map { i in
          let id = shape.ids[i]
          if let k = faceIDs[id] { return k }
          faceIDs[id] = cutPoints.count
          cutPoints.append(points[id])
          return cutPoints.count - 1
        })
      }
    }
    return (clean(PolygonSurface(points: points, primitives: faces)), clean(PolygonSurface(points: cutPoints, primitives: cutFaces)))
  }
  /// Without the slivers that a cut near a corner or a remeshed volume leaves: points closer than `within` are made one.
  public static func clean(_ s: PolygonSurface, within: Float = 6e-6) -> PolygonSurface {
    let points = s.points, faces = s.primitives, near = within * within, flat = 31 * near * near
    var same = Array(points.indices)
    func root(_ i: Int) -> Int {
      var i = i
      while same[i] != i { i = same[i] }
      return i
    }
    for f in faces {
      for i in f.indices {
        let a = root(f[i]), b = root(f[(i + 1) % f.count])
        if a != b, simd_distance_squared(points[a], points[b]) < near { same[max(a, b)] = min(a, b) }
      }
    }
    func thin(_ a: Int, _ b: Int, _ c: Int) -> Bool { simd_length_squared(simd_cross(points[b] - points[a], points[c] - points[a])) < flat }
    var used = Set<SIMD2<Int>>(), out = [[Int]](), names = [Int: Int](), kept = [SIMD3<Float>]()
    func add(_ f: [Int]) {
      let edges = f.indices.map { SIMD2(f[$0], f[($0 + 1) % f.count]) }
      guard f.count > 2, Set(f).count == f.count, !edges.contains(where: used.contains) else { return }
      used.formUnion(edges)
      out.append(f.map { i in
        if let k = names[i] { return k }
        names[i] = kept.count
        kept.append(points[i])
        return kept.count - 1
      })
    }
    for face in faces {
      var f = [Int]()
      for i in face.map(root) where f.last != i { f.append(i) }
      while f.count > 1, f.first == f.last { f.removeLast() }
      if f.count == 4, thin(f[0], f[1], f[2]) || thin(f[0], f[2], f[3]) {
        for t in [[f[1], f[2], f[3]], [f[1], f[3], f[0]]] where !thin(t[0], t[1], t[2]) { add(t) }
      } else if f.count == 3 {
        if !thin(f[0], f[1], f[2]) { add(f) }
      } else if f.count > 3 {
        let n = (1..<(f.count - 1)).reduce(SIMD3<Float>.zero) { $0 + simd_cross(points[f[$1]] - points[f[0]], points[f[$1 + 1]] - points[f[0]]) }
        if simd_length_squared(n) > flat { add(f) }
      }
    }
    return PolygonSurface(points: kept, primitives: out)
  }

  public static func joined(_ surfaces: [PolygonSurface]) -> PolygonSurface {
    var points = [SIMD3<Float>](), faces = [[Int]]()
    for s in surfaces {
      let base = points.count
      points += s.points
      faces += s.primitives.map { $0.map { $0 + base } }
    }
    return PolygonSurface(points: points, primitives: faces)
  }
  /// Turned about x, then y, then z in degrees, and then moved.
  public static func placed(_ s: PolygonSurface, at p: SIMD3<Float> = .zero, turned degrees: SIMD3<Float> = .zero) -> PolygonSurface {
    let r = degrees * (.pi / 180)
    let q = simd_quatf(angle: r.z, axis: [0, 0, 1]) * simd_quatf(angle: r.y, axis: [0, 1, 0]) * simd_quatf(angle: r.x, axis: [1, 0, 0])
    return PolygonSurface(points: s.points.map { p + q.act($0) }, primitives: s.primitives)
  }

  /// Triangles over an outline (counter-clockwise) with holes (clockwise), as indices into all their points in a row.
  static func triangles(_ loops: [[Point]]) -> [[Int]] {
    let points = loops.flatMap { $0 }
    var ring = Array(loops[0].indices), first = loops[0].count
    var holes = [[Int]]()
    for loop in loops.dropFirst() {
      holes.append(loop.indices.map { first + $0 })
      first += loop.count
    }
    // Each hole is cut open towards a point it can see to its right.
    func reach(_ h: [Int]) -> Int { h.indices.max { points[h[$0]].x < points[h[$1]].x }! }
    for hole in holes.sorted(by: { points[$0[reach($0)]].x > points[$1[reach($1)]].x }) {
      let s = reach(hole), p = points[hole[s]]
      var best = Float.infinity, near = -1
      for i in ring.indices {
        let a = points[ring[i]], b = points[ring[(i + 1) % ring.count]]
        guard a.y <= p.y, b.y >= p.y, a.y != b.y else { continue }
        let x = a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y)
        if x >= p.x - 1e-9, x < best { best = x; near = a.x > b.x ? i : (i + 1) % ring.count }
      }
      guard near >= 0 else { continue }
      // Of the points inside the triangle to it, the one seen at the flattest angle.
      let hit = Point(best, p.y), q = points[ring[near]]
      var flat = Float.infinity
      for i in ring.indices {
        let r = points[ring[i]]
        guard r.x >= p.x else { continue }
        let s1 = cross(hit - p, r - p), s2 = cross(q - hit, r - hit), s3 = cross(p - q, r - q)
        let within = (s1 >= -1e-14 && s2 >= -1e-14 && s3 >= -1e-14) || (s1 <= 1e-14 && s2 <= 1e-14 && s3 <= 1e-14)
        guard within else { continue }
        let slope = abs(r.y - p.y) / max(1e-9, r.x - p.x), prior = points[ring[(i + ring.count - 1) % ring.count]], next = points[ring[(i + 1) % ring.count]]
        // The hole must lie in the corner at that point.
        let u = prior - r, v = next - r, w = p - r
        let inside = cross(v, u) >= 0 ? cross(v, w) >= 0 && cross(w, u) >= 0 : !(cross(u, w) >= 0 && cross(w, v) >= 0)
        if inside, slope < flat { flat = slope; near = i }
      }
      let around = Array(hole[s...] + hole[..<s])
      ring.insert(contentsOf: around + [around[0], ring[near]], at: near + 1)
    }
    var out = [[Int]]()
    var i = 0, idle = 0
    while ring.count > 3 {
      let n = ring.count
      i %= n
      let a = ring[(i + n - 1) % n], b = ring[i], c = ring[(i + 1) % n]
      let pa = points[a], pb = points[b], pc = points[c], size = cross(pb - pa, pc - pa)
      var ear = size > 0 || idle > n
      if ear, idle <= n {
        for k in ring where k != a && k != b && k != c {
          let p = points[k]
          if p == pa || p == pb || p == pc { continue }
          if cross(pb - pa, p - pa) >= 0, cross(pc - pb, p - pb) >= 0, cross(pa - pc, p - pc) >= 0 {
            ear = false
            break
          }
        }
      }
      if ear {
        if a != b, b != c, a != c { out.append([a, b, c]) }
        ring.remove(at: i)
        idle = 0
        // On to the next but one: long thin fans look bad.
        i += 1
      } else {
        i += 1
        idle += 1
      }
    }
    if ring.count == 3 { out.append(ring) }
    return evened(points, out)
  }
  /// The same area with the diagonals that make its triangles as even as they get. Without it corners that lie almost in
  /// a line leave hairs that no mesh takes.
  static func evened(_ p: [Point], _ triangles: [[Int]]) -> [[Int]] {
    var out = triangles, owner = [SIMD2<Int>: Int]()
    func point(_ i: Int) -> SIMD2<Double> { SIMD2(Double(p[i].x), Double(p[i].y)) }
    func twice(_ a: Int, _ b: Int, _ c: Int) -> Double {
      let u = point(b) - point(a), v = point(c) - point(a)
      return u.x * v.y - u.y * v.x
    }
    func own(_ t: Int) { for i in 0..<3 { owner[SIMD2(out[t][i], out[t][(i + 1) % 3])] = t } }
    for t in out.indices { own(t) }
    var open = out.flatMap { t in (0..<3).map { SIMD2(t[$0], t[($0 + 1) % 3]) } }, left = 40 * out.count
    while let edge = open.popLast(), left > 0 {
      let a = edge.x, b = edge.y
      guard let t = owner[edge], let u = owner[SIMD2(b, a)], t != u else { continue }
      let c = out[t].first { $0 != a && $0 != b }!, d = out[u].first { $0 != a && $0 != b }!
      guard c != d, owner[SIMD2(c, d)] == nil, owner[SIMD2(d, c)] == nil else { continue }
      // Turned only when both new ones are real, and when the angles across the diagonal are more than half a turn.
      let one = twice(a, d, c), two = twice(d, b, c)
      guard one > 0, two > 0 else { continue }
      func wide(_ at: Int) -> Double {
        let u = point(a) - point(at), v = point(b) - point(at)
        return atan2(abs(u.x * v.y - u.y * v.x), u.x * v.x + u.y * v.y)
      }
      guard wide(c) + wide(d) > .pi + 1e-6 else { continue }
      owner[edge] = nil
      owner[SIMD2(b, a)] = nil
      out[t] = [a, d, c]
      out[u] = [d, b, c]
      own(t)
      own(u)
      open += [SIMD2(a, d), SIMD2(d, b), SIMD2(b, c), SIMD2(c, a)]
      left -= 1
    }
    return out
  }
}

/// An involute gear about the z axis, its teeth centred on z = 0. The same value makes the mesh and tells the
/// machine how it runs, so the two cannot disagree.
public struct Gear: Codable, Equatable, Sendable {
  /// A thinner disc between rim and hub, with holes in it.
  public struct Web: Codable, Equatable, Sendable {
    /// How thick the disc is, how deep the rim is under the teeth, the hub's radius and width.
    public var thickness, rim, hub, hubWidth: Float
    public var holes: Int
    public init(thickness: Float, rim: Float, hub: Float, hubWidth: Float, holes: Int = 0) {
      self.thickness = thickness
      self.rim = rim
      self.hub = hub
      self.hubWidth = hubWidth
      self.holes = holes
    }
  }
  public var teeth: Int
  /// The module is the pitch diameter over the number of teeth. All lengths are in metres.
  public var module, width, bore: Float
  /// Degrees. A gear with a positive helix turns to the left as it goes up, as a right-hand screw does; its
  /// partner needs the opposite.
  public var pressure, helix: Float
  /// The teeth moved outwards, in modules.
  public var shift: Float
  /// How much thinner than exact the teeth are, measured around the pitch circle.
  public var play: Float
  public var web: Web?
  /// The angle of the middle of the first tooth from the x axis, in degrees.
  public var turn: Float
  public init(
    teeth: Int, module: Float, width: Float, bore: Float, pressure: Float = 20, helix: Float = 0, shift: Float = 0,
    backlash: Float = 0.00008, web: Web? = nil, turn: Float = 0
  ) {
    self.teeth = teeth
    self.module = module
    self.width = width
    self.bore = bore
    self.pressure = pressure
    self.helix = helix
    self.shift = shift
    self.web = web
    self.turn = turn
    // Half of a pair's free play, which is measured across the flanks.
    play = backlash / 2 / cos(pressure * .pi / 180)
  }

  /// The pitch radius.
  public var radius: Float { Float(size.pitch) }
  public var tip: Float { Float(size.tip) }
  public var root: Float { Float(size.root) }

  /// Everything in the plane across the axis.
  struct Size {
    let pitch, base, tip, root, angle, module, normal: Double
  }
  var size: Size {
    let m = Double(module), z = Double(teeth), lean = cos(Double(helix) * .pi / 180), across = m / lean
    let angle = atan(tan(Double(pressure) * .pi / 180) / lean), pitch = across * z / 2
    let x = Double(shift) * m
    return Size(pitch: pitch, base: pitch * cos(angle), tip: pitch + m + x, root: pitch - 1.25 * m + x, angle: angle, module: across, normal: m)
  }
  static func involute(_ a: Double) -> Double { tan(a) - a }

  /// The side of a space between two teeth: radii, and half the angle the space takes there, from its bottom to the tip.
  func side(fillet: Int = 5, flank: Int = 12) -> [SIMD2<Double>] {
    let s = size, z = Double(teeth), x = Double(shift) * s.normal, r = s.pitch
    // The tooth of a rack that cuts the space, with round corners.
    let round = 0.3 * s.normal, deep = 1.25 * s.normal
    let half = .pi * s.module / 4 + Double(play) / 2
    let corner = max(0, half - (deep - round) * tan(s.angle) - round / cos(s.angle)), low = r + x - deep + round
    let end = low < r ? (r - low) / tan(s.angle) : 0
    func cut(_ along: Double) -> SIMD2<Double> {
      // `along`: from the pitch point to the middle of the corner, as the rack rolls by.
      let roll = (along - corner) / r, away = SIMD2(along, low - r)
      let p = SIMD2(along, low) + round * simd_normalize(away)
      let q = SIMD2(p.x * cos(roll) - p.y * sin(roll), p.x * sin(roll) + p.y * cos(roll))
      return [simd_length(q), atan2(q.x, q.y)]
    }
    /// Half the space between two involutes at a radius.
    func space(_ at: Double) -> Double {
      let a = acos(min(1, s.base / at))
      return .pi / z - ((.pi / 2 * s.module + 2 * x * tan(s.angle) - Double(play)) / (2 * r) + Self.involute(s.angle) - Self.involute(a))
    }
    var fine = low < r ? (0...60).map { cut(end * Double($0) / 60) } : [SIMD2(s.root, corner / r)]
    var start = max(s.base, fine[fine.count - 1].x)
    // Few teeth: the corner cuts into the foot of the flank, which then starts higher up.
    if let cut = fine.lastIndex(where: { $0.x > s.base * 1.000001 && $0.y > space($0.x) + 1e-5 }), cut < fine.count - 1 {
      start = fine[cut + 1].x
      fine = Array(fine[...(cut + 1)])
    }
    let top = s.tip
    var out = (0..<fillet).map { fine[$0 * (fine.count - 1) / fillet] }
    // Right at its base an involute is bent too tightly for its edge to be broken.
    let a = max(0.0144 * s.normal * s.normal, start * start - s.base * s.base).squareRoot(), b = max(0, top * top - s.base * s.base).squareRoot()
    for i in 0...flank {
      let along = a + (b - a) * Double(i) / Double(flank), at = (s.base * s.base + along * along).squareRoot()
      out.append([at, space(at)])
    }
    return out
  }
  /// Where the flank becomes an involute.
  var form: Double { side()[5].x }

  /// The outline of the teeth in the middle of the gear, counter-clockwise from the first space.
  public func outline() -> [SIMD2<Float>] {
    let one = tooth()
    return (0..<teeth).flatMap { k -> [SIMD2<Float>] in
      let a = (Double(k) / Double(teeth)) * 2 * .pi + Double(turn) * .pi / 180
      return one.map { p in SIMD2<Float>(Float(p.x * cos(p.y + a)), Float(p.x * sin(p.y + a))) }
    }
  }
  /// One tooth from the middle of the space before it, as (radius, angle from its middle).
  private func tooth() -> [SIMD2<Double>] {
    let side = side(), half = .pi / Double(teeth)
    let up = side.map { SIMD2($0.x, $0.y - half) }
    let bottom = SIMD2(size.root, -half)
    return [bottom] + up + side.reversed().map { SIMD2($0.x, half - $0.y) }
  }

  public func surface() -> PolygonSurface {
    typealias P = SIMD2<Float>
    let one = tooth(), n = one.count, s = size
    let edge = min(module * 0.09, width * 0.1), half = width / 2
    let lean = Double(helix) * .pi / 180
    let layers = helix == 0 ? 1 : max(2, Int((abs(width * tan(Float(lean))) / module * 6).rounded(.up)))
    // The outline, and the same drawn in by the broken edge.
    let whole = (0..<3).flatMap { k in
      one.map { p -> P in
        let a = p.y + Double(k - 1) * 2 * .pi / Double(teeth)
        return P(Float(p.x * cos(a)), Float(p.x * sin(a)))
      }
    }
    let middle = Array(whole[n..<(2 * n)]), drawn = Array(Solids.inset(whole, edge)[n..<(2 * n)])
    var points = [SIMD3<Float>](), faces = [[Int]]()
    var levels: [(z: Float, shape: [P])] = [(-half, drawn)]
    for i in 0...layers { levels.append((-half + edge + (width - 2 * edge) * Float(i) / Float(layers), middle)) }
    levels.append((half, drawn))
    func twist(_ z: Float) -> Float { Float(Double(z) * tan(lean) / s.pitch) + turn * .pi / 180 }
    func spin(_ p: P, _ a: Float, _ z: Float) -> SIMD3<Float> { [p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a), z] }
    let around = n * teeth
    for level in levels {
      for k in 0..<teeth {
        let a = twist(level.z) + Float(k) / Float(teeth) * 2 * .pi
        for p in level.shape { points.append(spin(p, a, level.z)) }
      }
    }
    for l in 0..<(levels.count - 1) {
      for i in 0..<around {
        let k = (i + 1) % around
        faces.append([l * around + i, l * around + k, (l + 1) * around + k, (l + 1) * around + i])
      }
    }
    // Each end: a ring under the teeth, then rings down to the bore.
    let per = max(3, Int((72 / Float(teeth)).rounded(.up))), ring = per * teeth
    let under = Float(s.root) - edge - module * 0.35
    let step = 2 * Float.pi / Float(ring)
    func circle(_ r: Float, _ z: Float, _ start: Float) -> Int {
      let first = points.count
      for i in 0..<ring { points.append(spin([r, 0], start + Float(i) * step, z)) }
      return first
    }
    let sector = (0...per).map { i -> P in
      let a = -Float.pi / Float(teeth) + Float(i) * step
      return under * P(cos(a), sin(a))
    }
    let next = spin(drawn[0], 2 * .pi / Float(teeth), 0)
    let end = Solids.triangles([sector.reversed() + drawn + [P(next.x, next.y)]].map { Array($0) })
    let bore = max(bore, module * 0.25)
    var hoops = [Int]()
    for (top, z) in [(false, -half), (true, half)] {
      let outer = top ? (levels.count - 1) * around : 0
      let start = twist(z) - .pi / Float(teeth)
      let ringed = circle(under, z, start)
      for k in 0..<teeth {
        for t in end {
          let face = t.map { i -> Int in
            if i <= per { return ringed + (k * per + per - i) % ring }
            return outer + (k * n + i - per - 1) % around
          }
          faces.append(top ? face : face.reversed())
        }
      }
      // From here on nothing is twisted: each corner goes to the nearest one.
      let plain = circle(under * 0.97, z, 0), shift = Int((start / step).rounded()) + 2 * ring
      for i in 0..<ring {
        let k = (i + 1) % ring
        let face = [ringed + i, ringed + k, plain + (k + shift) % ring, plain + (i + shift) % ring]
        faces.append(top ? face : face.reversed())
      }
      hoops.append(plain)
    }
    func band(_ a: Int, _ b: Int) {
      for i in 0..<ring {
        let k = (i + 1) % ring
        faces.append([b + i, b + k, a + k, a + i])
      }
    }
    var front = hoops[1], back = hoops[0]
    if let web, web.thickness < width, web.hub > bore, under - web.rim > web.hub {
      let inner = under - web.rim, soft = min(module * 0.5, (width - web.thickness) / 4)
      for (r, h) in [(inner + soft, half), (inner, half - soft), (inner - soft, web.thickness / 2 + soft), (inner - 2 * soft, web.thickness / 2)] {
        let f = circle(r, h, 0), b = circle(r, -h, 0)
        band(f, front)
        band(back, b)
        (front, back) = (f, b)
      }
      let hubTop = web.hubWidth / 2, reach = web.hub + soft
      let f = circle(reach, web.thickness / 2, 0), b = circle(reach, -web.thickness / 2, 0)
      if web.holes > 0 {
        var holeTop = 0
        let from = reach, to = inner - 2 * soft, r = (to - from) / 2 * 0.62, at = (from + to) / 2, sides = 24
        for (high, outer, hub, z) in [(true, front, f, web.thickness / 2), (false, back, b, -web.thickness / 2)] {
          let first = points.count
          var loops = [(0..<ring).map { P(points[outer + $0].x, points[outer + $0].y) }, (0..<ring).reversed().map { P(points[hub + $0].x, points[hub + $0].y) }]
          var ids = (0..<ring).map { outer + $0 } + (0..<ring).reversed().map { hub + $0 }
          for h in 0..<web.holes {
            let a = Float(h) / Float(web.holes) * 2 * .pi + turn * .pi / 180
            let c = at * P(cos(a), sin(a)), loop = Solids.circle(r, at: c, points: sides)
            for p in loop { points.append(SIMD3(p, z)) }
            loops.append(loop.reversed())
            ids += (0..<sides).reversed().map { first + h * sides + $0 }
          }
          for t in Solids.triangles(loops) { faces.append((high ? t : t.reversed()).map { ids[$0] }) }
          if high { holeTop = first } else {
            for h in 0..<web.holes {
              for i in 0..<sides {
                let k = (i + 1) % sides, u = holeTop + h * sides, d = first + h * sides
                faces.append([u + i, u + k, d + k, d + i])
              }
            }
          }
        }
      } else {
        band(f, front)
        band(back, b)
      }
      (front, back) = (f, b)
      for (r, h) in [(web.hub, web.thickness / 2 + soft), (web.hub, hubTop - soft / 2), (web.hub - soft / 2, hubTop)] {
        let f = circle(r, h, 0), b = circle(r, -h, 0)
        band(f, front)
        band(back, b)
        (front, back) = (f, b)
      }
      let f2 = circle(bore + soft / 2, hubTop, 0), b2 = circle(bore + soft / 2, -hubTop, 0)
      band(f2, front)
      band(back, b2)
      let f3 = circle(bore, hubTop - soft / 2, 0), b3 = circle(bore, -hubTop + soft / 2, 0)
      band(f3, f2)
      band(b2, b3)
      band(b3, f3)
    } else {
      let soft = min(module * 0.2, width * 0.1)
      for (r, h) in [(bore + soft, half), (bore, half - soft)] {
        let f = circle(r, h, 0), b = circle(r, -h, 0)
        band(f, front)
        band(back, b)
        (front, back) = (f, b)
      }
      band(back, front)
    }
    return PolygonSurface(points: points, primitives: faces)
  }
  public func geometry() throws -> Geometry { try SurfaceModel(surface()).geometry(creaseAngle: 32) }

  // MARK: Two gears

  /// Where two gears' teeth touch, at a distance between their axes.
  public struct Contact: Equatable, Sendable {
    /// Base radii.
    public var first, second: Double
    /// Free play along the line the tooth force lies on.
    public var backlash: Double
    public var pitch, ratio, overlap, approach, span: Double
  }
  /// The distance between the axes at which they have the free play they were made for.
  public func distance(to other: Gear) -> Float {
    let a = size, b = other.size, angle = a.angle
    let goal = Self.involute(angle) + 2 * Double(shift + other.shift) * tan(angle) / Double(teeth + other.teeth) * (a.normal / a.module)
    var x = max(0.05, angle)
    for _ in 0..<30 { x -= (Self.involute(x) - goal) / (tan(x) * tan(x)) }
    return Float((a.base + b.base) / cos(x))
  }
  public func contact(with other: Gear, distance: Double) throws -> Contact {
    let a = size, b = other.size
    guard abs(module - other.module) < module * 1e-4, abs(pressure - other.pressure) < 1e-3 else {
      throw GearError("one has module \(module * 1000) mm and \(pressure)°, the other \(other.module * 1000) mm and \(other.pressure)°")
    }
    guard abs(helix + other.helix) < 1e-3 else { throw GearError("their helix angles must be opposite, not \(helix)° and \(other.helix)°") }
    let needed = Double(self.distance(to: other))
    guard distance > a.base + b.base else { throw GearError(Self.off(distance, needed)) }
    let work = acos((a.base + b.base) / distance), span = distance * sin(work)
    // The gap around the pitch circles that roll on each other.
    func thickness(_ g: Gear, _ s: Size) -> Double {
      2 * s.base / cos(work) * ((.pi / 2 * s.module + 2 * Double(g.shift) * s.normal * tan(s.angle) - Double(g.play)) / (2 * s.pitch) + Self.involute(s.angle) - Self.involute(work))
    }
    let gap = (2 * .pi * a.base / cos(work) / Double(teeth) - thickness(self, a) - thickness(other, b)) * cos(work)
    guard gap >= -1e-7, distance >= a.tip + b.root, distance >= b.tip + a.root else { throw GearError(Self.off(distance, needed)) }
    func along(_ r: Double, _ base: Double) -> Double { max(0, r * r - base * base).squareRoot() }
    let from = max(span - along(b.tip, b.base), along(form, a.base)), to = min(along(a.tip, a.base), span - along(other.form, b.base))
    let pitch = 2 * .pi * a.base / Double(teeth), ratio = (to - from) / pitch
    let lean = tan(Double(abs(helix)) * .pi / 180) * cos(a.angle)
    let overlap = Double(min(width, other.width)) * lean / pitch
    guard ratio + overlap > 1 else { throw GearError(Self.off(distance, needed) + ", so the teeth lose touch") }
    return Contact(first: a.base, second: b.base, backlash: max(0, gap), pitch: pitch, ratio: ratio, overlap: overlap, approach: from, span: span)
  }
  private static func off(_ has: Double, _ needs: Double) -> String {
    String(format: "their axes are %.3f mm apart and need %.3f mm", has * 1000, needs * 1000)
  }
  /// This gear turned so that its teeth stand in the middle of the other's spaces. `way` points from the other
  /// gear's axis to this one's, in the plane of both.
  public func meshed(with other: Gear, way: SIMD2<Float>) -> Gear {
    var out = self
    let toThis = atan2(Double(way.y), Double(way.x)), back = toThis + .pi, step = 2 * .pi / Double(teeth)
    // How far the other's nearest tooth is past the line between the axes, and the same in this gear's angle.
    let past = Double(other.turn) * .pi / 180 - toThis
    let mine = back - past * Double(other.teeth) / Double(teeth) + step / 2
    out.turn = Float((mine - (mine / step).rounded() * step) * 180 / .pi)
    return out
  }
}
public struct GearError: LocalizedError, Equatable, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
