import Foundation
import simd

/// Real relief: a material's `height` moves the surface instead of only tilting the light on it.
public struct MaterialRelief: Codable, Hashable, Sendable {
  /// From the lowest point to the highest, in metres. The height is stretched to fill it.
  public var depth: Float
  /// Where the part's own surface lies in that depth: 0 at the highest point, so that relief only
  /// goes inwards, 1 at the lowest.
  public var level: Float
  /// How large a triangle is in the viewport, in metres. A still chooses its own by the distance.
  public var detail: Float

  public init(depth: Float = 0.0005, level: Float = 0, detail: Float = 0.0005) {
    self.depth = depth
    self.level = level
    self.detail = detail
  }

  public static let depths: ClosedRange<Float> = 0.000001...0.02
  public static let details: ClosedRange<Float> = 0.00005...0.05
  var isValid: Bool { Self.depths.contains(depth) && (0...1).contains(level) && Self.details.contains(detail) }
}

/// How a renderer cuts surfaces with relief into triangles.
public struct ReliefPolicy: Hashable, Sendable {
  /// The most triangles that all relief of a scene may have. Above it every triangle grows alike.
  public var limit: Int
  /// Cuts for the camera of each frame, about a pixel fine where it looks, instead of by the
  /// material's `detail`. For stills: the surfaces are cut again when the camera moves.
  public var followsCamera: Bool

  public init(limit: Int = 1_500_000, followsCamera: Bool = false) {
    self.limit = limit
    self.followsCamera = followsCamera
  }
  /// For a finished picture.
  public static let still = Self(limit: 6_000_000, followsCamera: true)
}

/// Where a frame is seen from, as far as cutting needs it.
struct ReliefView: Hashable {
  let eye: SIMD3<Float>
  let columns: [SIMD4<Float>]
  /// A pixel's width at the camera and what it gains with every metre.
  let pixel: SIMD2<Float>

  init(eye: SIMD3<Float>, viewProjection m: simd_float4x4, pixel: SIMD2<Float>) {
    self.eye = eye
    self.pixel = pixel
    columns = [m.columns.0, m.columns.1, m.columns.2, m.columns.3]
  }

  /// How large a triangle should be at a point of the world that faces `n`. It depends on nothing but
  /// the place, so that triangles that share an edge cut it alike.
  func size(at p: SIMD3<Float>, facing n: SIMD3<Float>) -> Float {
    let away = p - eye, distance = simd_length(away)
    var size = 1.5 * (pixel.x + pixel.y * distance)
    let clip = columns[0] * p.x + columns[1] * p.y + columns[2] * p.z + columns[3]
    // Out of the picture a surface still casts shadows and shows in mirrors.
    let outside = clip.w <= 0 ? 2 : max(abs(clip.x), abs(clip.y)) / clip.w - 1
    size *= 1 + 5 * min(2, max(0, outside - 0.05))
    if simd_dot(n, away) > 0.3 * distance { size *= 3 }
    return size
  }
}

/// What a cut surface is cut from: everything that changes its triangles, and nothing that only
/// moves their points. An edited height moves the points of the same triangles.
struct ReliefCut: Hashable {
  let object: UUID
  let scale: SIMD3<Float>
  /// How far from a sharp edge its two sides still move together.
  let band: Float
  let detail: Float
  let limit: Int
  let view: ReliefView?
  /// Only a view needs to know where the object is.
  let place: SceneTransform?

  init?(_ object: SceneObject, _ policy: ReliefPolicy, _ view: ReliefView?) {
    guard let relief = object.material.relief, object.deformation == nil else { return nil }
    self.object = object.id
    scale = Self.kept(simd_abs(object.transform.scale))
    band = exp2(ceil(log2(1.5 * relief.depth)))
    detail = relief.detail
    limit = policy.limit
    self.view = policy.followsCamera && object.mesh?.copies == nil ? view : nil
    place = self.view == nil ? nil : object.transform
  }

  /// A part that grows evenly keeps its triangles until it is about a fifth larger.
  static func kept(_ s: SIMD3<Float>) -> SIMD3<Float> {
    guard s.max() - s.min() <= 1e-5 * s.max() else { return s }
    return SIMD3(repeating: exp2((log2(s.x) * 2).rounded() / 2))
  }

  func hash(into h: inout Hasher) {
    h.combine(object)
    h.combine(detail)
  }
}

/// A point of the surface before it moves, in metres along the part's own axes. `studio::Seed`.
struct ReliefSeed {
  /// Place and u, shading normal and v.
  var p, n: SIMD4<Float>
  /// The way it moves, the same for every triangle that meets it smoothly, and how large triangles are here.
  var d: SIMD4<Float>
  /// The way it moves where it lies on a sharp edge: all sides of the edge move their full depth.
  var m: SIMD4<Float>
}
/// A triangle of the part: its corners, then how many pieces the sides AB, AC and BC are cut into. BC
/// has the fewest. `studio::Cut`.
struct ReliefTriangle {
  /// Three corners and where its sharp edges start.
  var corners: SIMD4<UInt32>
  /// Three counts and how many sharp edges are near.
  var counts: SIMD4<UInt32>
}
/// A block of a triangle's rows and columns. `studio::Piece`.
struct ReliefPiece {
  /// The triangle, then the first point and the first face within the patch.
  var at: SIMD4<UInt32>
  /// First and last row, first and last column.
  var span: SIMD4<UInt32>
}
/// A meshlet. `studio::Patch`.
struct ReliefPatch {
  /// First piece, pieces, first point, points.
  var at: SIMD4<UInt32>
  /// First face, faces.
  var faces: SIMD4<UInt32>
}
/// A sharp edge: its ends, and how they move. `studio::Crease`.
struct ReliefCrease { var a, b, ma, mb: SIMD4<Float> }

/// The rows of a cut triangle. Row 0 is corner A alone and the last row is side BC.
enum ReliefRows {
  /// How many pieces row `r` has.
  @inline(__always) static func width(_ r: Int, _ rows: Int, _ last: Int) -> Int { (last * r + rows - 1) / rows }
  /// Two rows hold as many triangles as they have pieces together.
  static func triangles(_ rows: Int, _ last: Int) -> Int {
    var a = rows, b = last
    while b != 0 { (a, b) = (b, a % b) }
    return last * rows + rows - a
  }
}

/// The triangles that relief needs, worked out before the GPU places their points.
struct ReliefPlan {
  private(set) var seeds = [ReliefSeed]()
  private(set) var triangles = [ReliefTriangle]()
  private(set) var pieces = [ReliefPiece]()
  private(set) var patches = [ReliefPatch]()
  private(set) var creases = [ReliefCrease]()
  private(set) var nearby = [UInt32]()
  private(set) var points = 0
  private(set) var faces = 0

  /// The part's triangles as three seeds each, before their sides are cut.
  private var corners = [SIMD3<UInt32>]()
  private let view: ReliefView?
  private let model: simd_float4x4
  private let scale: SIMD3<Float>
  private let band: Float

  /// `positions` and the rest are as the mesh has them; `cut.scale` turns them into metres.
  init(positions: [SIMD3<Float>], normals: [SIMD3<Float>], uv: [SIMD2<Float>], indices: ArraySlice<UInt32>, cut: ReliefCut,
       cancelled: (() -> Bool)? = nil) throws {
    view = cut.view
    model = cut.place?.matrix ?? matrix_identity_float4x4
    scale = cut.scale
    band = cut.band
    let count = positions.count
    // Points in one place, and the normals that meet there. Those within 30 degrees are one side.
    var place = [Int32](repeating: 0, count: count), side = [Int32](repeating: 0, count: count)
    var ways = [SIMD3<Float>](), next = [Int32](), first = [Int32](), mitres = [SIMD3<Float>]()
    let slots = max(16, 1 << (Int.bitWidth - (count * 2).leadingZeroBitCount))
    var table = [Int32](repeating: -1, count: slots)
    seeds.reserveCapacity(count)
    for i in 0..<count {
      if i & 8191 == 0 && cancelled?() == true { throw CancellationError() }
      let raw = positions[i] + 0  // -0 is the same place as 0
      var h = raw.x.bitPattern &* 73_856_093 ^ raw.y.bitPattern &* 19_349_663 ^ raw.z.bitPattern &* 83_492_791
      h ^= h >> 15
      var slot = Int(h) & (slots - 1)
      while table[slot] >= 0, positions[Int(table[slot])] + 0 != raw { slot = (slot + 1) & (slots - 1) }
      if table[slot] < 0 {
        table[slot] = Int32(i)
        place[i] = Int32(first.count)
        first.append(-1)
      } else { place[i] = place[Int(table[slot])] }
      var n = normals[i] / scale
      let length = simd_length(n)
      n = length > 0 ? n / length : [0, 1, 0]
      var way = first[Int(place[i])]
      while way >= 0, simd_dot(simd_normalize(ways[Int(way)]), n) < 0.866 { way = next[Int(way)] }
      if way < 0 {
        way = Int32(ways.count)
        ways.append(n)
        next.append(first[Int(place[i])])
        first[Int(place[i])] = way
      } else { ways[Int(way)] += n }
      side[i] = way
      seeds.append(ReliefSeed(p: SIMD4(raw * scale, uv[i].x), n: SIMD4(n, uv[i].y), d: .zero, m: .zero))
    }
    for i in ways.indices { ways[i] = simd_normalize(ways[i]) }
    mitres.reserveCapacity(first.count)
    for start in first {
      var list = [SIMD3<Float>](), way = start
      while way >= 0 { list.append(ways[Int(way)]); way = next[Int(way)] }
      mitres.append(Self.mitre(list))
    }
    for i in 0..<count {
      seeds[i].d = SIMD4(ways[Int(side[i])], 0)
      seeds[i].m = SIMD4(mitres[Int(place[i])], 0)
      seeds[i].d.w = size(seeds[i], cut.detail)
    }
    // Sides of triangles where the two do not meet smoothly.
    corners.reserveCapacity(indices.count / 3)
    let base = indices.startIndex
    for j in stride(from: 0, to: indices.count, by: 3) {
      corners.append([indices[base + j], indices[base + j + 1], indices[base + j + 2]])
    }
    try findCreases(place, side, cancelled)
    try split(cut.detail, cancelled)
  }

  /// A way to move that takes every side of an edge or corner along its own normal by the same amount.
  static func mitre(_ sides: [SIMD3<Float>]) -> SIMD3<Float> {
    if sides.count == 1 { return sides[0] }
    var m = simd_float3x3(diagonal: SIMD3(repeating: 0.002)), sum = SIMD3<Float>.zero
    for n in sides {
      m += simd_float3x3(columns: (n * n.x, n * n.y, n * n.z))
      sum += n
    }
    let way = m.inverse * sum, length = simd_length(way)
    guard length.isFinite, length > 1e-4 else { return sides[0] }
    return length > 2 ? way * (2 / length) : way
  }

  private func size(_ s: ReliefSeed, _ detail: Float) -> Float {
    guard let view else { return detail }
    let p = SIMD3(s.p.x, s.p.y, s.p.z) / scale
    let world = model * SIMD4(p, 1), way = model * SIMD4(SIMD3(s.m.x, s.m.y, s.m.z) / scale, 0)
    let n = SIMD3(way.x, way.y, way.z), length = simd_length(n)
    return min(max(view.size(at: SIMD3(world.x, world.y, world.z), facing: length > 0 ? n / length : .zero), 0.00002), 0.05)
  }

  private mutating func findCreases(_ place: [Int32], _ side: [Int32], _ cancelled: (() -> Bool)?) throws {
    struct Edge { var key: UInt64; var low, high: Int32; var sharp: Bool }
    let slots = max(16, 1 << (Int.bitWidth - (corners.count * 4).leadingZeroBitCount))
    var table = [Int32](repeating: -1, count: slots)
    var edges = [Edge]()
    edges.reserveCapacity(corners.count * 3 / 2)
    for (t, c) in corners.enumerated() {
      if t & 8191 == 0 && cancelled?() == true { throw CancellationError() }
      for k in 0..<3 {
        var a = Int(c[k]), b = Int(c[(k + 1) % 3])
        if place[a] == place[b] { continue }
        if place[a] > place[b] { swap(&a, &b) }
        let key = UInt64(UInt32(place[a])) << 32 | UInt64(UInt32(place[b]))
        var slot = Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> 32) & (slots - 1)
        while table[slot] >= 0, edges[Int(table[slot])].key != key { slot = (slot + 1) & (slots - 1) }
        if table[slot] < 0 {
          table[slot] = Int32(edges.count)
          edges.append(Edge(key: key, low: side[a], high: side[b], sharp: false))
        } else {
          let e = Int(table[slot])
          if !edges[e].sharp, edges[e].low != side[a] || edges[e].high != side[b] {
            edges[e].sharp = true
            creases.append(ReliefCrease(a: seeds[a].p, b: seeds[b].p, ma: seeds[a].m, mb: seeds[b].m))
          }
        }
      }
    }
  }

  /// Sides that need more than 64 pieces are halved first, so that a large triangle can be fine in
  /// one place and coarse in another. Both triangles of a side halve it alike.
  private mutating func split(_ detail: Float, _ cancelled: (() -> Bool)?) throws {
    var halves = [UInt64: UInt32]()
    var open = corners, done = [SIMD3<UInt32>]()
    done.reserveCapacity(open.count)
    while !open.isEmpty {
      if cancelled?() == true { throw CancellationError() }
      var later = [SIMD3<UInt32>]()
      for c in open {
        var mid = SIMD3<UInt32>(repeating: .max), cuts = 0
        for k in 0..<3 where wants(c[k], c[(k + 1) % 3]) > 64 {
          let a = min(c[k], c[(k + 1) % 3]), b = max(c[k], c[(k + 1) % 3])
          let key = UInt64(a) << 32 | UInt64(b)
          if let known = halves[key] { mid[k] = known } else {
            let s = seeds[Int(a)], t = seeds[Int(b)]
            var new = ReliefSeed(p: (s.p + t.p) * 0.5, n: (s.n + t.n) * 0.5, d: s.d + t.d, m: (s.m + t.m) * 0.5)
            let n = simd_normalize(SIMD3(new.n.x, new.n.y, new.n.z)), d = simd_normalize(SIMD3(new.d.x, new.d.y, new.d.z))
            new.n = SIMD4(n, new.n.w)
            new.d = SIMD4(d, 0)
            new.d.w = size(new, detail)
            mid[k] = UInt32(seeds.count)
            halves[key] = mid[k]
            seeds.append(new)
          }
          cuts += 1
        }
        // Far beyond any limit: leave the rest whole.
        if cuts == 0 || seeds.count > 4_000_000 { done.append(c); continue }
        if cuts == 3 {
          later += [[c.x, mid.x, mid.z], [mid.x, c.y, mid.y], [mid.z, mid.y, c.z], [mid.x, mid.y, mid.z]]
        } else if cuts == 1 {
          let k = (0..<3).first { mid[$0] != .max }!
          later += [[c[k], mid[k], c[(k + 2) % 3]], [mid[k], c[(k + 1) % 3], c[(k + 2) % 3]]]
        } else {
          // The side that stays whole is AB of this turn of the triangle.
          let k = (0..<3).first { mid[$0] == .max }!
          let a = c[k], b = c[(k + 1) % 3], top = c[(k + 2) % 3], right = mid[(k + 1) % 3], left = mid[(k + 2) % 3]
          later += [[a, b, right], [a, right, left], [left, right, top]]
        }
      }
      open = later
    }
    corners = done
  }

  private func wants(_ a: UInt32, _ b: UInt32) -> Float {
    let s = seeds[Int(a)], t = seeds[Int(b)]
    let d = s.p - t.p
    return simd_length(SIMD3(d.x, d.y, d.z)) * 0.5 * (1 / s.d.w + 1 / t.d.w)
  }

  /// How many triangles there would be if each were `growth` times as large as asked.
  func count(growth: Float) -> Int {
    var total = 0
    for c in corners {
      var n = SIMD3(wants(c.x, c.y), wants(c.y, c.z), wants(c.z, c.x)) / growth
      n = simd_max(n.rounded(.up), .one)
      total += Int(n.max() * (n.min() + 1)) - 1
    }
    return total
  }

  /// Cuts the sides and deals the triangles out to meshlets of at most 64 points and 126 faces.
  mutating func finish(growth: Float, cancelled: (() -> Bool)? = nil) throws {
    for i in seeds.indices { seeds[i].d.w *= growth }
    let near = CreaseGrid(creases, band)
    var room = ReliefPatch(at: .zero, faces: .zero)
    triangles.reserveCapacity(corners.count)
    func close(_ me: inout Self) {
      guard room.at.y > 0 else { return }
      me.patches.append(room)
      me.points += Int(room.at.w)
      me.faces += Int(room.faces.y)
      room = ReliefPatch(at: [UInt32(me.pieces.count), 0, UInt32(me.points), 0], faces: [UInt32(me.faces), 0, 0, 0])
    }
    for (t, c) in corners.enumerated() {
      if t & 4095 == 0 && cancelled?() == true { throw CancellationError() }
      let n = SIMD3(sides(c.x, c.y), sides(c.y, c.z), sides(c.z, c.x))
      // Turn the triangle so that BC has the fewest pieces.
      let turn = n.y <= n.x && n.y <= n.z ? 0 : n.z <= n.x ? 1 : 2
      let a = c[turn], b = c[(turn + 1) % 3], d = c[(turn + 2) % 3]
      let ab = n[turn], bc = n[(turn + 1) % 3], ca = n[(turn + 2) % 3]
      let start = nearby.count
      if !creases.isEmpty {
        let p = [a, b, d].map { SIMD3(seeds[Int($0)].p.x, seeds[Int($0)].p.y, seeds[Int($0)].p.z) }
        near.append(low: simd_min(p[0], simd_min(p[1], p[2])), high: simd_max(p[0], simd_max(p[1], p[2])), to: &nearby)
      }
      triangles.append(ReliefTriangle(
        corners: [a, b, d, UInt32(start)], counts: [UInt32(ab), UInt32(ca), UInt32(bc), UInt32(nearby.count - start)]))
      let rows = max(ab, ca)
      func put(_ r0: Int, _ r1: Int, _ c0: Int, _ c1: Int, _ points: Int, _ faces: Int) {
        if Int(room.at.w) + points > 64 || Int(room.faces.y) + faces > 126 { close(&self) }
        pieces.append(ReliefPiece(
          at: [UInt32(t), room.at.w, room.faces.y, 0], span: [UInt32(r0), UInt32(r1), UInt32(c0), UInt32(c1)]))
        room.at.y += 1
        room.at.w += UInt32(points)
        room.faces.y += UInt32(faces)
      }
      func sizes(_ r0: Int, _ r1: Int, _ c0: Int, _ c1: Int) -> (Int, Int) {
        var points = 0, faces = 0
        for r in r0...r1 {
          let w = ReliefRows.width(r, rows, bc), inside = max(0, min(c1, w) - c0)
          points += min(c1, w) - min(c0, w) + 1
          faces += r == r0 || r == r1 ? inside : 2 * inside
        }
        return (points, faces)
      }
      if rows <= 62 {
        let whole = sizes(0, rows, 0, bc)
        if whole.0 <= 64, whole.1 <= 126 {
          put(0, rows, 0, bc, whole.0, whole.1)
          continue
        }
      }
      let columns = (bc + 6) / 7
      for k in 0..<columns {
        let c0 = k * bc / columns, c1 = (k + 1) * bc / columns, wide = c1 - c0
        let from = c0 * rows / bc, most = min(64 / (wide + 1) - 1, 63 / wide)
        let blocks = (rows - from + most - 1) / most
        for i in 0..<blocks {
          let r0 = from + i * (rows - from) / blocks, r1 = from + (i + 1) * (rows - from) / blocks
          let size = sizes(r0, r1, c0, c1)
          put(r0, r1, c0, c1, size.0, size.1)
        }
      }
    }
    close(&self)
    corners = []
  }

  private func sides(_ a: UInt32, _ b: UInt32) -> Int { min(4096, max(1, Int(wants(a, b).rounded(.up)))) }
}

extension ReliefPlan {
  /// The plans of every surface with relief, one after another.
  struct Streams {
    private(set) var seeds = [ReliefSeed]()
    private(set) var triangles = [ReliefTriangle]()
    private(set) var pieces = [ReliefPiece]()
    private(set) var patches = [ReliefPatch]()
    private(set) var creases = [ReliefCrease]()
    private(set) var nearby = [UInt32]()
    private(set) var points = 0, faces = 0

    mutating func append(_ plan: ReliefPlan) {
      let seed = UInt32(seeds.count), triangle = UInt32(triangles.count), piece = UInt32(pieces.count)
      let crease = UInt32(creases.count), near = UInt32(nearby.count)
      let first = seeds.isEmpty
      seeds += plan.seeds
      creases += plan.creases
      if first {
        triangles = plan.triangles; pieces = plan.pieces; patches = plan.patches; nearby = plan.nearby
      } else {
        triangles += plan.triangles.map { t in
          var t = t
          t.corners &+= [seed, seed, seed, near]
          return t
        }
        pieces += plan.pieces.map { p in var p = p; p.at.x += triangle; return p }
        patches += plan.patches.map { p in
          var p = p
          p.at &+= [piece, 0, UInt32(points), 0]
          p.faces.x += UInt32(faces)
          return p
        }
        nearby += plan.nearby.map { $0 + crease }
      }
      points += plan.points
      faces += plan.faces
    }
  }
}

/// Finds the sharp edges near a triangle: all that come within the band of any point of it.
private struct CreaseGrid {
  private var cells = [SIMD3<Int32>: [UInt32]]()
  private var boxes = [(low: SIMD3<Float>, high: SIMD3<Float>)]()
  private let size: Float

  init(_ creases: [ReliefCrease], _ band: Float) {
    func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) }
    size = max(4 * band, 0.004)
    let reach = SIMD3<Float>(repeating: band * 1.01)
    boxes.reserveCapacity(creases.count)
    for (i, c) in creases.enumerated() {
      let a = xyz(c.a), b = xyz(c.b)
      boxes.append((simd_min(a, b) - reach, simd_max(a, b) + reach))
      // A long edge goes in by its lengths, not by the box around all of it.
      let steps = max(1, Int((simd_distance(a, b) / size).rounded(.up)))
      for k in 0..<steps {
        let p = a + (b - a) * (Float(k) / Float(steps)), q = a + (b - a) * (Float(k + 1) / Float(steps))
        visit(simd_min(p, q) - reach, simd_max(p, q) + reach) { cell in
          if cells[cell]?.last != UInt32(i) { cells[cell, default: []].append(UInt32(i)) }
        }
      }
    }
  }

  private func visit(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ body: (SIMD3<Int32>) -> Void) {
    let a = SIMD3<Int32>((low / size).rounded(.down)), b = SIMD3<Int32>((high / size).rounded(.down))
    for x in a.x...b.x { for y in a.y...b.y { for z in a.z...b.z { body([x, y, z]) } } }
  }

  func append(low: SIMD3<Float>, high: SIMD3<Float>, to list: inout [UInt32]) {
    let span = (high / size).rounded(.down) - (low / size).rounded(.down) + 1
    var found = [UInt32]()
    if span.x * span.y * span.z > 64 {
      for i in boxes.indices { found.append(UInt32(i)) }
    } else {
      visit(low, high) { if let here = cells[$0] { found += here } }
      found.sort()
    }
    var last = UInt32.max
    for i in found where i != last {
      last = i
      let box = boxes[Int(i)]
      if all(box.low .<= high) && all(box.high .>= low) { list.append(i) }
    }
  }
}

/// What moves a cut surface's points, as `studio::Relief` reads it.
struct ReliefJob {
  /// First point, first point's rest, first index, first remapped point.
  var base: SIMD4<UInt32>
  /// First local index, first batch, first patch, where its program starts.
  var more: SIMD4<UInt32>
  /// The part's scale, and how much of it came after the cut.
  var scale: SIMD4<Float>
  /// How much the height is stretched, its highest value, the depth, and how far the surface is raised.
  var height: SIMD4<Float>
  /// The band beside sharp edges.
  var band: SIMD4<Float>
  /// x the program's counts.
  var program: SIMD4<UInt32>
}

/// What of a material moves its points. The same look needs no new cut.
struct ReliefLook: Equatable {
  let graph: MaterialGraph?
  let relief: MaterialRelief
  let scale: SIMD3<Float>

  init?(_ o: SceneObject) {
    guard let relief = o.material.relief else { return nil }
    graph = o.material.graph
    self.relief = relief
    scale = simd_abs(o.transform.scale)
  }
}
