import Foundation
import simd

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
  /// Whether its height follows texture coordinates, so that both sides of a seam have to agree.
  let mapped: Bool
  let view: ReliefView?
  /// Only a view needs to know where the object is.
  let place: SceneTransform?

  init?(_ object: SceneObject, _ policy: ReliefPolicy, _ view: ReliefView?) {
    // The figures of a crowd share one rest, and have no relief of their own.
    guard let relief = object.material.relief, (object.deformation?.walkers ?? 1) == 1 else { return nil }
    self.object = object.id
    scale = Self.kept(simd_abs(object.transform.scale))
    band = exp2(ceil(log2(1.5 * relief.depth)))
    detail = relief.detail
    limit = policy.limit
    mapped = object.material.graph?.isMapped == true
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
  /// Then how many of the squares of texture coordinates there are to a metre here.
  var m: SIMD4<Float>
}
/// What takes a seed of a surface that bends along: at most eight matrices of the object's palette, with their shares.
/// `studio::Bend`.
struct ReliefBend {
  var joints: (SIMD4<UInt32>, SIMD4<UInt32>) = (.zero, .zero)
  var shares: (SIMD4<Float>, SIMD4<Float>) = (.zero, .zero)
  /// The normal in the mesh's own space, and how much of the inflation the seed takes.
  var way: SIMD4<Float>

  init(_ w: SkinWeight, _ normal: SIMD3<Float>) {
    joints.0 = w.joints
    shares.0 = w.factors
    way = SIMD4(normal, w.bulge)
  }
  /// Halfway between two. The same two give the same bits in either order, so that both sides of a seam stay together.
  init(between a: Self, _ b: Self) {
    var all = [(joint: UInt32, share: Float)]()
    all.reserveCapacity(16)
    for one in [a, b] {
      for k in 0..<8 {
        let share = (k < 4 ? one.shares.0[k] : one.shares.1[k - 4]) * 0.5, joint = k < 4 ? one.joints.0[k] : one.joints.1[k - 4]
        guard share > 0 else { continue }
        if let i = all.firstIndex(where: { $0.joint == joint }) { all[i].share += share } else { all.append((joint, share)) }
      }
    }
    all.sort { ($1.share, $0.joint) < ($0.share, $1.joint) }
    all.removeLast(max(0, all.count - 8))
    let whole = all.reduce(0) { $0 + $1.share }
    for (k, one) in all.enumerated() {
      if k < 4 { joints.0[k] = one.joint; shares.0[k] = one.share / whole } else { joints.1[k - 4] = one.joint; shares.1[k - 4] = one.share / whole }
    }
    let n = SIMD3(a.way.x, a.way.y, a.way.z) + SIMD3(b.way.x, b.way.y, b.way.z), length = simd_length(n)
    way = SIMD4(length > 1e-6 ? n / length : SIMD3(a.way.x, a.way.y, a.way.z), (a.way.w + b.way.w) * 0.5)
  }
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
/// A sharp edge or a seam: its ends, and how they move. `studio::Crease`.
struct ReliefCrease {
  var a, b, ma, mb: SIMD4<Float>
  /// The texture coordinates of its two sides at each end, and the two that speak for the place there.
  var ua = SIMD4<Float>.zero, ub = SIMD4<Float>.zero, ca = SIMD4<Float>.zero, cb = SIMD4<Float>.zero
}

/// A sharp edge near a triangle, and how much farther than through the air it is from each of the three
/// corners when it is reached over the surface. `studio::Near`.
struct ReliefNear {
  var crease: UInt32
  var a: Float = 0, b: Float = 0, c: Float = 0
}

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
  private(set) var nearby = [ReliefNear]()
  /// One for each seed of a surface that bends; none for one that does not.
  private(set) var bends = [ReliefBend]()
  private(set) var points = 0
  private(set) var faces = 0

  /// The part's triangles as three seeds each, before their sides are cut.
  private var corners = [SIMD3<UInt32>]()
  /// Which place each seed lies at, and the places of each sharp edge's ends.
  private var place = [Int32](), places = 0, ends = [SIMD2<Int32>]()
  private let view: ReliefView?
  private let model: simd_float4x4
  private let scale: SIMD3<Float>
  private let band: Float
  private let mapped: Bool

  /// `positions` and the rest are as the mesh has them; `cut.scale` turns them into metres.
  init(positions: [SIMD3<Float>], normals: [SIMD3<Float>], uv: [SIMD2<Float>], indices: ArraySlice<UInt32>, cut: ReliefCut,
       skin: [SkinWeight]? = nil, cancelled: (() -> Bool)? = nil) throws {
    view = cut.view
    model = cut.place?.matrix ?? matrix_identity_float4x4
    scale = cut.scale
    band = cut.band
    mapped = cut.mapped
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
    if let skin { bends = zip(skin, normals).map { ReliefBend($0, $1) } }
    if mapped { spreadCoordinates(place, first.count) }
    try findCreases(place, side, first.count, cancelled)
    places = first.count
    try split(cut.detail, &place, cancelled)
    if !creases.isEmpty { self.place = place }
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

  private func uv(_ i: Int) -> SIMD2<Float> { [seeds[i].p.w, seeds[i].n.w] }

  /// How densely the texture lies at each place, the same for all triangles that meet there.
  private mutating func spreadCoordinates(_ place: [Int32], _ places: Int) {
    var area = [SIMD2<Float>](repeating: .zero, count: places)
    for c in corners {
      let a = seeds[Int(c.x)].p, e = seeds[Int(c.y)].p - a, f = seeds[Int(c.z)].p - a
      let u = uv(Int(c.y)) - uv(Int(c.x)), v = uv(Int(c.z)) - uv(Int(c.x))
      let here = SIMD2(abs(u.x * v.y - u.y * v.x), simd_length(simd_cross(SIMD3(e.x, e.y, e.z), SIMD3(f.x, f.y, f.z))))
      for k in 0..<3 { area[Int(place[Int(c[k])])] += here }
    }
    for i in place.indices {
      let a = area[Int(place[i])]
      seeds[i].m.w = a.y > 0 ? (a.x / a.y).squareRoot() : 0
    }
  }

  private mutating func findCreases(_ place: [Int32], _ side: [Int32], _ places: Int, _ cancelled: (() -> Bool)?) throws {
    struct Edge { var key: UInt64; var low, high: Int32; var sharp: Bool; var from, to: UInt32 }
    // Where several seams meet, all of them end in the height of the same two sides.
    var pairs = [SIMD4<Float>]()
    if mapped {
      pairs = [SIMD4<Float>](repeating: SIMD4(repeating: .nan), count: places)
      for i in place.indices {
        let p = Int(place[i]), t = uv(i)
        if pairs[p].x.isNaN { pairs[p] = SIMD4(lowHalf: t, highHalf: t) } else if pairs[p].lowHalf == pairs[p].highHalf { pairs[p].highHalf = t }
      }
    }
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
          edges.append(Edge(key: key, low: side[a], high: side[b], sharp: false, from: UInt32(a), to: UInt32(b)))
        } else {
          let e = Int(table[slot]), from = Int(edges[e].from), to = Int(edges[e].to)
          let torn = mapped && (uv(from) != uv(a) || uv(to) != uv(b))
          if !edges[e].sharp, torn || edges[e].low != side[a] || edges[e].high != side[b] {
            edges[e].sharp = true
            var new = ReliefCrease(a: seeds[a].p, b: seeds[b].p, ma: seeds[a].m, mb: seeds[b].m)
            if mapped {
              new.ua = SIMD4(lowHalf: uv(from), highHalf: uv(a))
              new.ub = SIMD4(lowHalf: uv(to), highHalf: uv(b))
              new.ca = pairs[Int(place[a])]
              new.cb = pairs[Int(place[b])]
            }
            creases.append(new)
            ends.append([place[a], place[b]])
          }
        }
      }
    }
  }

  /// Sides that need more than 64 pieces are halved first, so that a large triangle can be fine in
  /// one place and coarse in another. Both triangles of a side halve it alike.
  ///
  /// Rows of small triangles only come out well when they run across a triangle. So the long sides of
  /// one are halved together, and one whose corner lies close to its longest side is halved there.
  private mutating func split(_ detail: Float, _ place: inout [Int32], _ cancelled: (() -> Bool)?) throws {
    // Shorter sides are never halved, which leaves most triangles of a fine mesh out of all this.
    let least: Float = 12
    var places = Int32(places), done = [SIMD3<UInt32>](), open = [SIMD3<UInt32>]()
    defer { self.places = Int(places) }
    done.reserveCapacity(corners.count)
    for c in corners {
      if max(wants(c.x, c.y), wants(c.y, c.z), wants(c.z, c.x)) < least { done.append(c) } else { open.append(c) }
    }
    // Far beyond any limit, the rest stays whole.
    while !open.isEmpty, seeds.count < 4_000_000 {
      if cancelled?() == true { throw CancellationError() }
      // The sides by place, so that both surfaces of a sharp edge count as one.
      var known = [UInt64: Int32](minimumCapacity: open.count * 2), long = [Float](), sides = [SIMD3<Int32>]()
      // The two triangles of each side, and those beyond two where a mesh has them.
      var owners = [SIMD2<Int32>](), extra = [Int32: [Int32]]()
      sides.reserveCapacity(open.count)
      for (n, c) in open.enumerated() {
        var ids = SIMD3<Int32>.zero
        for k in 0..<3 {
          let a = c[k], b = c[(k + 1) % 3], pa = UInt32(place[Int(a)]), pb = UInt32(place[Int(b)])
          let key = UInt64(min(pa, pb)) << 32 | UInt64(max(pa, pb))
          if let id = known[key] {
            ids[k] = id
            if owners[Int(id)].y < 0 { owners[Int(id)].y = Int32(n) } else { extra[id, default: []].append(Int32(n)) }
          } else {
            ids[k] = Int32(long.count)
            known[key] = ids[k]
            long.append(wants(a, b))
            owners.append([Int32(n), -1])
          }
        }
        sides.append(ids)
      }
      var middle = [Int32](repeating: -1, count: long.count), fresh = [Int32]()
      func mark(_ id: Int32) {
        if middle[Int(id)] < 0 { middle[Int(id)] = places; places += 1; fresh.append(id) }
      }
      for ids in sides {
        let w = SIMD3(long[Int(ids.x)], long[Int(ids.y)], long[Int(ids.z)])
        for k in 0..<3 where w[k] > 64 { mark(ids[k]) }
        let most = w.max(), short = w.min(), other = w.sum() - most - short
        guard most >= least, most <= 64, short > 3, short > 0.25 * most else { continue }
        // How far the short side runs along the longest one, and how far away from it.
        let along = (most * most + short * short - other * other) / (2 * most), away = max(short * short - along * along, 0).squareRoot()
        if along > 4 * away { mark(ids[w.x == most ? 0 : w.y == most ? 1 : 2]) }
      }
      if fresh.isEmpty { break }
      // Around a fan, one long side calls for the next.
      func follow(_ n: Int32) {
        let ids = sides[Int(n)]
        var most: Float = 0
        for k in 0..<3 where middle[Int(ids[k])] >= 0 { most = max(most, long[Int(ids[k])]) }
        for k in 0..<3 where middle[Int(ids[k])] < 0 && long[Int(ids[k])] >= max(least, 0.6 * most) { mark(ids[k]) }
      }
      while let id = fresh.popLast() {
        let two = owners[Int(id)]
        follow(two.x)
        if two.y >= 0 { follow(two.y) }
        if let rest = extra[id] { rest.forEach(follow) }
      }
      var halves = [UInt64: UInt32](), next = [SIMD3<UInt32>]()
      next.reserveCapacity(open.count * 2)
      for (c, ids) in zip(open, sides) {
        var mid = SIMD3<UInt32>(repeating: .max), cuts = 0
        for k in 0..<3 where middle[Int(ids[k])] >= 0 {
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
            if !bends.isEmpty { bends.append(ReliefBend(between: bends[Int(a)], bends[Int(b)])) }
            place.append(middle[Int(ids[k])])
          }
          cuts += 1
        }
        if cuts == 0 { next.append(c) } else if cuts == 3 {
          next += [[c.x, mid.x, mid.z], [mid.x, c.y, mid.y], [mid.z, mid.y, c.z], [mid.x, mid.y, mid.z]]
        } else if cuts == 1 {
          let k = (0..<3).first { mid[$0] != .max }!
          next += [[c[k], mid[k], c[(k + 2) % 3]], [mid[k], c[(k + 1) % 3], c[(k + 2) % 3]]]
        } else {
          // The side that stays whole is AB of this turn of the triangle.
          let k = (0..<3).first { mid[$0] == .max }!
          let a = c[k], b = c[(k + 1) % 3], top = c[(k + 2) % 3], right = mid[(k + 1) % 3], left = mid[(k + 2) % 3]
          next += [[a, b, right], [a, right, left], [left, right, top]]
        }
      }
      open = next
    }
    corners = done + open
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
    let from = try findNearby(cancelled)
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
      let start = from.isEmpty ? 0 : from[t], near = from.isEmpty ? 0 : from[t + 1] - start
      if turn > 0 {
        for i in Int(start)..<Int(start + near) {
          let n = nearby[i]
          (nearby[i].a, nearby[i].b, nearby[i].c) = turn == 1 ? (n.b, n.c, n.a) : (n.c, n.a, n.b)
        }
      }
      triangles.append(ReliefTriangle(corners: [a, b, d, start], counts: [UInt32(ab), UInt32(ca), UInt32(bc), near]))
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
    place = []
    ends = []
  }

  /// Fills `nearby` with the sharp edges near each triangle and tells where each one's start.
  ///
  /// How near an edge is counts over the surface, not through the air: a collar must not move the neck
  /// inside it, whether the two are joined below or not. So the search goes from each edge over the
  /// surface, as far as that stays within the band. Where the way is more than half as long again as
  /// the straight line, the rest is added to the distance.
  ///
  /// Two triangles with a point in common agree about every edge within the band of that point: whoever
  /// is near the edge passes it on through the point, and what is added belongs to the place, not to
  /// the triangle. So they put the point in one place, and the cut has no gaps.
  private mutating func findNearby(_ cancelled: (() -> Bool)?) throws -> [UInt32] {
    guard !creases.isEmpty else { return [] }
    // The triangles at each place.
    var first = [Int32](repeating: 0, count: places + 1), around = [Int32](repeating: 0, count: corners.count * 3)
    var ids = [SIMD3<Int32>](), spots = [SIMD3<Float>](repeating: .zero, count: places)
    ids.reserveCapacity(corners.count)
    for c in corners {
      ids.append([place[Int(c.x)], place[Int(c.y)], place[Int(c.z)]])
      for k in 0..<3 {
        let p = seeds[Int(c[k])].p
        spots[Int(place[Int(c[k])])] = [p.x, p.y, p.z]
        first[Int(place[Int(c[k])]) + 1] += 1
      }
    }
    for p in 0..<places { first[p + 1] += first[p] }
    var free = first
    for (t, c) in ids.enumerated() {
      for k in 0..<3 {
        around[Int(free[Int(c[k])])] = Int32(t)
        free[Int(c[k])] += 1
      }
    }
    struct Found { var triangle: UInt32; var near: ReliefNear }
    // The last edge that came to each triangle, was measured from each place, and went through it.
    var seen = [Int32](repeating: -1, count: corners.count), known = [Int32](repeating: -1, count: places), through = known
    // From each place to that edge: straight, and over the surface.
    var straight = [Float](repeating: 0, count: places), way = straight
    var found = [Found](), open = [Int32](), mine = [Int32](), from = [UInt32](repeating: 0, count: corners.count + 1)
    let reach = band * 1.01
    for (i, crease) in creases.enumerated() {
      if i & 63 == 0 && cancelled?() == true { throw CancellationError() }
      let n = Int32(i), a = SIMD3(crease.a.x, crease.a.y, crease.a.z), b = SIMD3(crease.b.x, crease.b.y, crease.b.z)
      func measure(_ p: Int32) -> Float {
        let p = Int(p)
        if known[p] != n {
          known[p] = n
          straight[p] = Self.distance(spots[p], a, b)
          way[p] = straight[p] < 2e-6 ? 0 : .infinity
        }
        return straight[p]
      }
      func meet(_ t: Int32) {
        if seen[Int(t)] != n { seen[Int(t)] = n; mine.append(t) }
      }
      func pass(_ p: Int32) {
        if through[Int(p)] == n { return }
        through[Int(p)] = n
        for j in first[Int(p)]..<first[Int(p) + 1] { meet(around[Int(j)]) }
      }
      mine.removeAll(keepingCapacity: true)
      pass(ends[i].x)
      pass(ends[i].y)
      // Nowhere steeper than 45 degrees against the edge, no way is long enough to add anything.
      var up = crease.ma + crease.mb
      up.w = 0
      up = simd_normalize(up)
      var next = 0, level = true
      while next < mine.count {
        let own = corners[Int(mine[next])]
        if level {
          level = simd_dot(seeds[Int(own.x)].d, up) > 0.72 && simd_dot(seeds[Int(own.y)].d, up) > 0.72 && simd_dot(seeds[Int(own.z)].d, up) > 0.72
        }
        let c = ids[Int(mine[next])], away = SIMD3(measure(c.x), measure(c.y), measure(c.z))
        next += 1
        for k in 0..<3 where away[k] < reach { pass(c[k]) }
        // A long side may come near with both of its ends far away.
        if away.max() < reach { continue }
        for k in 0..<3 {
          let m = (k + 1) % 3
          if away[k] < reach || away[m] < reach { continue }
          let q = spots[Int(c[k])], r = spots[Int(c[m])]
          if away[k] + away[m] - simd_distance(q, r) >= 2 * reach || Self.distance(q, r, a, b) >= reach { continue }
          for j in first[Int(c[k])]..<first[Int(c[k]) + 1] {
            let other = ids[Int(around[Int(j)])]
            if other.x == c[m] || other.y == c[m] || other.z == c[m] { meet(around[Int(j)]) }
          }
        }
      }
      // Over the surface: each place takes the shortest way across a triangle from its other two corners.
      func shorten(_ to: Int32, _ p: Int32, _ side: Int32) {
        guard known[Int(to)] == n else { return }
        let new = Self.across(spots[Int(to)], spots[Int(p)], way[Int(p)], spots[Int(side)], known[Int(side)] == n ? way[Int(side)] : .infinity)
        if new < way[Int(to)] - 0.004 * band {
          way[Int(to)] = new
          open.append(to)
        }
      }
      open.removeAll(keepingCapacity: true)
      if !level {
        for t in mine {
          let c = ids[Int(t)]
          for k in 0..<3 where way[Int(c[k])] == 0 && through[Int(c[k])] == n {
            through[Int(c[k])] = -1
            open.append(c[k])
          }
        }
      }
      next = 0
      while next < open.count {
        let p = open[next]
        next += 1
        if way[Int(p)] >= 1.5 * band || straight[Int(p)] >= reach { continue }
        for j in first[Int(p)]..<first[Int(p) + 1] {
          let c = ids[Int(around[Int(j)])]
          let q = c.x == p ? c.y : c.y == p ? c.z : c.x, r = c.x == p ? c.z : c.y == p ? c.x : c.y
          shorten(q, p, r)
          shorten(r, p, q)
        }
      }
      func more(_ p: Int32) -> Float {
        if level { return 0 }
        let p = Int(p)
        if way[p] == .infinity { return straight[p] < band ? band : 0 }
        return min(max(way[p] - 1.5 * straight[p], 0), band)
      }
      for t in mine {
        let c = ids[Int(t)], near = ReliefNear(crease: UInt32(i), a: more(c.x), b: more(c.y), c: more(c.z))
        if near.a >= band && near.b >= band && near.c >= band { continue }
        found.append(Found(triangle: UInt32(t), near: near))
        from[Int(t) + 1] += 1
      }
    }
    // By triangle, and each one's in their order.
    for t in corners.indices { from[t + 1] += from[t] }
    var next = from
    nearby = [ReliefNear](repeating: ReliefNear(crease: 0), count: found.count)
    for f in found {
      nearby[Int(next[Int(f.triangle)])] = f.near
      next[Int(f.triangle)] += 1
    }
    return from
  }

  /// The way to `p` through the side from `a` to `b`, whose ends are `wa` and `wb` from the start.
  private static func across(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ wa: Float, _ b: SIMD3<Float>, _ wb: Float) -> Float {
    let least = wa + simd_distance(p, a)
    guard wb < .infinity else { return least }
    let side = b - a, long = simd_length(side)
    guard long > 0 else { return least }
    let foot = simd_dot(p - a, side) / long, rise = (wb - wa) / long
    guard abs(rise) < 1 else { return least }
    let high = simd_distance(p, a + side * (foot / long))
    let at = min(max(foot - rise * high / (1 - rise * rise).squareRoot(), 0), long)
    return min(least, wa + rise * at + simd_length(SIMD2(high, foot - at)))
  }

  /// From a point to the line from `a` to `b`.
  private static func distance(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    let side = b - a, long = simd_length_squared(side)
    let t = long > 0 ? min(max(simd_dot(p - a, side) / long, 0), 1) : 0
    return simd_distance(p, a + side * t)
  }

  /// From the line from `p` to `q` to the one from `a` to `b`.
  private static func distance(_ p: SIMD3<Float>, _ q: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    let u = q - p, v = b - a, w = p - a
    let uu = simd_dot(u, u), uv = simd_dot(u, v), vv = simd_dot(v, v), uw = simd_dot(u, w), vw = simd_dot(v, w)
    // Where the two whole lines are closest; an end of one is closest otherwise.
    let area = uu * vv - uv * uv
    var least = min(distance(p, a, b), distance(q, a, b), distance(a, p, q), distance(b, p, q))
    if area > 1e-6 * uu * vv {
      let s = (uv * vw - vv * uw) / area, t = (uu * vw - uv * uw) / area
      if s > 0, s < 1, t > 0, t < 1 { least = min(least, simd_distance(p + u * s, a + v * t)) }
    }
    return least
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
    private(set) var nearby = [ReliefNear]()
    /// One for each seed as soon as any surface bends.
    private(set) var bends = [ReliefBend]()
    private(set) var points = 0, faces = 0

    /// `joint` is where the palette of the plan's object starts.
    mutating func append(_ plan: ReliefPlan, joint: UInt32) {
      let seed = UInt32(seeds.count), triangle = UInt32(triangles.count), piece = UInt32(pieces.count)
      let crease = UInt32(creases.count), near = UInt32(nearby.count)
      let first = seeds.isEmpty
      if !plan.bends.isEmpty || !bends.isEmpty {
        let still = ReliefBend(SkinWeight(0, 0, 0), .zero)
        bends += repeatElement(still, count: seeds.count - bends.count)
        bends += plan.bends.map { b in
          var b = b
          b.joints.0 &+= SIMD4(repeating: joint)
          b.joints.1 &+= SIMD4(repeating: joint)
          return b
        }
        bends += repeatElement(still, count: seeds.count + plan.seeds.count - bends.count)
      }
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
        nearby += plan.nearby.map { n in var n = n; n.crease += crease; return n }
      }
      points += plan.points
      faces += plan.faces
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
  /// For a surface that bends: what turns the number of a point into that of its place after the relief moved it and
  /// before the surface bent, 1, the first of its seeds.
  var bend = SIMD4<UInt32>.zero
}

/// What of a material moves its points. The same look needs no new cut.
struct ReliefLook: Equatable {
  let graph: MaterialGraph?
  let relief: MaterialRelief
  let scale: SIMD3<Float>
  /// What controls have set of the material. Only what reaches the height moves points.
  let driven: [String: Float]?

  init?(_ o: SceneObject) {
    guard let relief = o.material.relief else { return nil }
    graph = o.material.graph
    driven = o.driven
    self.relief = relief
    scale = simd_abs(o.transform.scale)
  }
  static func == (a: Self, b: Self) -> Bool {
    guard a.relief == b.relief, a.scale == b.scale, a.graph == b.graph else { return false }
    return a.driven == b.driven || a.graph?.raised.allSatisfy { a.driven?[$0] == b.driven?[$0] } != false
  }
}
