import Dispatch
import MetalGraphicsPhysics
import XCTest
import simd
@testable import MetalGraphicsPhysics

/// Sheets of cloth for the tests, and what one can measure on them.
enum Cloths {
  /// Whether the processor stands in for the GPU: then a test does with less.
  static let isSlow = ProcessInfo.processInfo.environment["CUDA_STAND_IN"] != nil
  /// A sheet in its own plane, `wide` by `long` metres, with triangles of about `gap`: squares cut askew by turns, or rows of even triangles.
  static func sheet(_ wide: Float, _ long: Float, _ gap: Float, even: Bool = false, at place: (Float, Float) -> V) -> (points: [V], triangles: [SIMD3<UInt32>]) {
    let nx = max(1, Int((wide / gap).rounded())), high = even ? gap * 0.8660254 : gap, ny = max(1, Int((long / high).rounded()))
    var points = [V](), triangles = [SIMD3<UInt32>]()
    func id(_ i: Int, _ j: Int) -> UInt32 { UInt32(j * (nx + 1) + i) }
    for j in 0...ny {
      for i in 0...nx {
        let shifted = even && j % 2 == 1 && i > 0, u = min(1, (Float(i) + (shifted ? 0.5 : 0)) / Float(nx))
        points.append(place((u - 0.5) * wide, (Float(j) / Float(ny) - 0.5) * long))
      }
    }
    for j in 0..<ny {
      for i in 0..<nx {
        let a = id(i, j), b = id(i + 1, j), c = id(i, j + 1), d = id(i + 1, j + 1)
        triangles += (even ? j % 2 == 0 : (i + j) % 2 == 0) ? [[a, b, c], [b, d, c]] : [[a, b, d], [a, d, c]]
      }
    }
    return (points, triangles)
  }
  /// What a line makes that turns around the way up, from the inside out: open at both ends, or closed to a point where it begins on that.
  static func turned(_ line: [SIMD2<Float>], _ around: Int) -> (points: [V], triangles: [SIMD3<UInt32>]) {
    var points = [V](), triangles = [SIMD3<UInt32>](), rings = [[UInt32]]()
    for p in line {
      let many = p.x < 1e-6 ? 1 : around, first = UInt32(points.count)
      points += (0..<many).map { let a = 2 * .pi * Float($0) / Float(around); return [p.x * cos(a), p.y, -p.x * sin(a)] }
      rings.append((0..<around).map { first + UInt32($0 % many) })
    }
    for (a, b) in zip(rings, rings.dropFirst()) {
      for i in 0..<around {
        let j = (i + 1) % around
        if a[i] != a[j] { triangles.append([a[i], b[i], a[j]]) }
        if b[i] != b[j] { triangles.append([a[j], b[i], b[j]]) }
      }
    }
    return (points, triangles)
  }
  /// The points at the corners of such a sheet.
  static func corners(_ wide: Float, _ long: Float, _ gap: Float, even: Bool = false) -> [Int] {
    let nx = max(1, Int((wide / gap).rounded())), ny = max(1, Int((long / (even ? gap * 0.8660254 : gap)).rounded()))
    return [0, nx, ny * (nx + 1), (ny + 1) * (nx + 1) - 1]
  }
  static func cloth(_ sheet: (points: [V], triangles: [SIMD3<UInt32>]), _ settings: ClothSettings = ClothSettings(), pins: [ClothPin] = [], speed: V? = nil, made: [V]? = nil) -> BodyCloth {
    BodyCloth(points: sheet.points, triangles: sheet.triangles, made: made, speeds: speed.map { Array(repeating: $0, count: sheet.points.count) }, settings: settings, pins: pins)
  }
  /// How high the highest of its triangles is at a place seen from above.
  static func height(_ x: [V], _ t: [SIMD3<UInt32>], _ px: Float, _ pz: Float) -> Float? {
    var most: Float?
    for c in t {
      let a = x[Int(c.x)], b = x[Int(c.y)] - a, d = x[Int(c.z)] - a, area = b.x * d.z - d.x * b.z
      guard abs(area) > 1e-12 else { continue }
      let u = ((px - a.x) * d.z - d.x * (pz - a.z)) / area, v = (b.x * (pz - a.z) - (px - a.x) * b.z) / area
      if u >= 0, v >= 0, u + v <= 1 { most = max(most ?? -.infinity, a.y + u * b.y + v * d.y) }
    }
    return most
  }
  /// How often an edge goes through a triangle that it has no corner of.
  static func crossings(_ x: [V], _ t: [SIMD3<UInt32>]) -> Int {
    var edges = Set<SIMD2<UInt32>>(), far: Float = 1e-6
    for c in t {
      for (a, b) in [(c.x, c.y), (c.y, c.z), (c.z, c.x)] {
        edges.insert([min(a, b), max(a, b)])
        far = max(far, distance(x[Int(a)], x[Int(b)]))
      }
    }
    func cell(_ p: V) -> SIMD3<Int32> { SIMD3<Int32>((p / far).rounded(.down)) }
    var grid = [SIMD3<Int32>: [Int]]()
    for (k, c) in t.enumerated() { grid[cell((x[Int(c.x)] + x[Int(c.y)] + x[Int(c.z)]) / 3), default: []].append(k) }
    let list = Array(edges)
    var counts = Array(repeating: 0, count: list.count)
    counts.withUnsafeMutableBufferPointer { out in
      nonisolated(unsafe) let out = out.baseAddress!
      DispatchQueue.concurrentPerform(iterations: list.count) { [grid] e in
        let i = list[e].x, j = list[e].y, a = x[Int(i)], d = x[Int(j)] - a, m = cell(a + d / 2)
        for z in Int32(-1)...1 {
          for y in Int32(-1)...1 {
            for w in Int32(-1)...1 {
              for k in grid[m &+ SIMD3(w, y, z)] ?? [] {
                let c = t[k]
                if c.x == i || c.y == i || c.z == i || c.x == j || c.y == j || c.z == j { continue }
                let p = x[Int(c.x)], u = x[Int(c.y)] - p, v = x[Int(c.z)] - p, h = cross(d, v), by = dot(u, h)
                guard abs(by) > 1e-16 else { continue }
                let s = a - p, f = dot(s, h) / by, q = cross(s, u), g = dot(d, q) / by, r = dot(v, q) / by
                if f >= 0, g >= 0, f + g <= 1, r > 0, r < 1 { out[e] += 1 }
              }
            }
          }
        }
      }
    }
    return counts.reduce(0, +)
  }
}

/// What the threads and the bending of a cloth hold at a tick, what its pins bear, and how it moves.
struct ClothTold {
  /// J, and the most that a thread is stretched, as a share of its length; N; and m/s.
  var motion = 0.0, height = 0.0, threads = 0.0, bending = 0.0, most: Float = 0, borne = V.zero, fastest: Float = 0, weight: Float = 0
  /// How it moves as a whole: kg·m/s, and about the middle of the world.
  var goes = V.zero, turns = V.zero
  /// What each point pulls at what holds it, in N.
  var pulls = [Int: V]()
  var energy: Double { motion + height + threads + bending }
  init(_ cloth: BodyCloth, _ x: [V], _ v: [V]) {
    let held = Set(cloth.pins.map(\.point)), mesh = ClothMesh(cloth, held: held, most: (1e9, 1e9)), own = mesh.patches, s = cloth.settings, p = own.points.map { x[$0] }
    var F = Array(repeating: V.zero, count: p.count)
    for (n, w) in mesh.threads.enumerated() {
      let c = own.corner[n], e1 = p[Int(c.y)] - p[Int(c.x)], e2 = p[Int(c.z)] - p[Int(c.x)], A = w.area * w.share
      let Fu = e1 * w.along.y + e2 * w.along.z, Fv = e1 * w.across.y + e2 * w.across.z, lu = length(Fu), lv = length(Fv), su = Fu / max(1, lu), sv = Fv / max(1, lv), askew = dot(su, sv)
      let Du = (sv - (lu > 1 ? askew : 0) * su) / max(1, lu), Dv = (su - (lv > 1 ? askew : 0) * sv) / max(1, lv), cu = (lu - 1) * (lu < 1 ? ClothMesh.press : 1), cv = (lv - 1) * (lv < 1 ? ClothMesh.press : 1)
      threads += Double(A / 2 * (s.stretch * (cu * (lu - 1) + cv * (lv - 1)) + s.shear * askew * askew))
      most = max(most, lu - 1, lv - 1)
      let both = min(1, 1.1 / (1 + (1 - ClothMesh.yields) / (1 + ClothMesh.yields) * abs(askew)))
      for k in 0..<3 { F[Int(c[k])] -= A * (both * s.stretch * (cu * w.along[k] * Fu / lu + cv * w.across[k] * Fv / lv) + s.shear * askew * (w.along[k] * Du + w.across[k] * Dv)) }
    }
    var back = Array(repeating: V.zero, count: p.count)
    for c in mesh.bends.creases {
      let q = (0..<4).map { p[Int(c.who[$0])] }, way = ClothBends.between(q[1] - q[0], q[2] - q[0], q[3] - q[0])
      for k in 0..<4 { back[Int(c.who[k])] += c.by[k] * way; bending -= Double(c.by[k] * dot(way, q[k])) }
    }
    for i in p.indices {
      var B = V.zero
      for o in mesh.bends.others[mesh.bends.folds[i]..<mesh.bends.folds[i + 1]] { B += o.by * (p[Int(o.point)] - p[i]) }
      F[i] += back[i] - B
      bending += Double(dot(p[i], B)) / 2
      let from = own.points[i]
      if held.contains(from) { borne += F[i]; pulls[from] = F[i]; continue }
      weight += 9.81 * mesh.mass[i]
      goes += mesh.mass[i] * v[from]
      turns += mesh.mass[i] * cross(p[i], v[from])
      motion += Double(mesh.mass[i] * length_squared(v[from])) / 2
      height += Double(mesh.mass[i] * 9.81 * p[i].y)
      fastest = max(fastest, length(v[from]))
    }
  }
}
