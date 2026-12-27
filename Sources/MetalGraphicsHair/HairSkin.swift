import Foundation
import simd

/// A place on a skin: a triangle, and how much of its second and third corner. It stays the same place when the skin moves.
public struct HairRoot: Equatable, Sendable {
  public var triangle: UInt32
  public var b, c: Float
  public init(triangle: UInt32, b: Float, c: Float) { (self.triangle, self.b, self.c) = (triangle, b, c) }
}

/// The surface that hair grows on: triangles, in metres. It never changes once made.
public final class HairSkin: Equatable, Sendable {
  public let positions, normals: [SIMD3<Float>]
  /// The place of each point on the skin's texture. Empty when it has none.
  public let uv: [SIMD2<Float>]
  public let indices: [UInt32]
  public var triangles: Int { indices.count / 3 }
  private let grid = Once<TriangleGrid>()

  /// `normals` may be empty: then they come from the triangles.
  public init(positions: [SIMD3<Float>], normals: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = [], indices: [UInt32]) throws {
    guard !indices.isEmpty, indices.count % 3 == 0, indices.allSatisfy({ $0 < positions.count }) else { throw HairError("Hair needs a surface made of triangles.") }
    guard positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw HairError("The surface has points that are nowhere.") }
    guard normals.isEmpty || normals.count == positions.count, uv.isEmpty || uv.count == positions.count else { throw HairError("The surface needs a normal and a place on its texture for each point, or for none.") }
    self.positions = positions
    self.indices = indices
    self.uv = uv
    if normals.isEmpty {
      var sum = [SIMD3<Float>](repeating: .zero, count: positions.count)
      for t in 0..<indices.count / 3 {
        let (i, j, k) = (Int(indices[3 * t]), Int(indices[3 * t + 1]), Int(indices[3 * t + 2]))
        let n = simd_cross(positions[j] - positions[i], positions[k] - positions[i])
        sum[i] += n; sum[j] += n; sum[k] += n
      }
      self.normals = sum.map { unit($0, or: [0, 1, 0]) }
    } else {
      self.normals = normals
    }
  }

  public static func == (a: HairSkin, b: HairSkin) -> Bool { a === b }

  @inline(__always) func corners(_ t: Int) -> (Int, Int, Int) { (Int(indices[3 * t]), Int(indices[3 * t + 1]), Int(indices[3 * t + 2])) }
  public func place(_ root: HairRoot) -> SIMD3<Float> {
    let (i, j, k) = corners(Int(root.triangle)), a = positions[i]
    return a + root.b * (positions[j] - a) + root.c * (positions[k] - a)
  }
  public func normal(_ root: HairRoot) -> SIMD3<Float> {
    let (i, j, k) = corners(Int(root.triangle)), a = normals[i]
    let flat = simd_cross(positions[j] - positions[i], positions[k] - positions[i])
    return unit(a + root.b * (normals[j] - a) + root.c * (normals[k] - a), or: unit(flat, or: [0, 1, 0]))
  }
  public func texture(_ root: HairRoot) -> SIMD2<Float> {
    guard !uv.isEmpty else { return .zero }
    let (i, j, k) = corners(Int(root.triangle)), a = uv[i]
    return a + root.b * (uv[j] - a) + root.c * (uv[k] - a)
  }
  /// The place on the skin that is nearest.
  public func nearest(_ p: SIMD3<Float>) -> HairRoot { grid.value { TriangleGrid(self) }.nearest(p, self) }

  /// Whether another skin has the same triangles, so that a root is the same place on both.
  public func matches(_ other: HairSkin) -> Bool { self === other || positions.count == other.positions.count && indices == other.indices }
}

/// The triangles that reach into each box of a grid.
private struct TriangleGrid: Sendable {
  let low: SIMD3<Float>, cell: Float, n: SIMD3<Int>
  let starts: [Int32], list: [UInt32]

  init(_ skin: HairSkin) {
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for p in skin.positions { (low, high) = (simd_min(low, p), simd_max(high, p)) }
    let cell = max(simd_reduce_max(high - low) / 64, 1e-5)
    let n = SIMD3<Int>(((high - low) / cell).rounded(.down)) &+ 1
    (self.low, self.cell, self.n) = (low, cell, n)
    var counts = [Int32](repeating: 0, count: n.x * n.y * n.z + 1)
    func each(_ t: Int, _ body: (Int) -> Void) {
      let (i, j, k) = skin.corners(t), (a, b, c) = (skin.positions[i], skin.positions[j], skin.positions[k])
      let from = SIMD3<Int>(((simd_min(a, simd_min(b, c)) - low) / cell).rounded(.down)), to = SIMD3<Int>(((simd_max(a, simd_max(b, c)) - low) / cell).rounded(.down))
      for z in from.z...min(to.z, n.z - 1) { for y in from.y...min(to.y, n.y - 1) { for x in from.x...min(to.x, n.x - 1) { body(x + n.x * (y + n.y * z)) } } }
    }
    for t in 0..<skin.triangles { each(t) { counts[$0 + 1] += 1 } }
    for i in 1..<counts.count { counts[i] += counts[i - 1] }
    var list = [UInt32](repeating: 0, count: Int(counts.last!)), next = counts
    for t in 0..<skin.triangles { each(t) { list[Int(next[$0])] = UInt32(t); next[$0] += 1 } }
    (starts, self.list) = (counts, list)
  }

  func nearest(_ p: SIMD3<Float>, _ skin: HairSkin) -> HairRoot {
    let at = simd_clamp(SIMD3<Int>(((p - low) / cell).rounded(.down)), .zero, n &- 1)
    var best = HairRoot(triangle: 0, b: 0, c: 0), least = Float.infinity
    // How far p is outside the grid itself, so that a ring says how near its boxes can be.
    let inside = simd_clamp(p, low, low + cell * SIMD3<Float>(n)), off = simd_distance(p, inside)
    for ring in 0...simd_reduce_max(n) {
      if ring > 0, hypotf(off, Float(ring - 1) * cell) > least.squareRoot() { break }
      let from = simd_max(at &- ring, .zero), to = simd_min(at &+ ring, n &- 1)
      for z in from.z...to.z { for y in from.y...to.y { for x in from.x...to.x {
        guard max(abs(x - at.x), abs(y - at.y), abs(z - at.z)) == ring else { continue }
        let i = x + n.x * (y + n.y * z)
        for e in Int(starts[i])..<Int(starts[i + 1]) {
          let t = Int(list[e]), (i, j, k) = skin.corners(t)
          let w = closest(p, skin.positions[i], skin.positions[j], skin.positions[k])
          let q = skin.positions[i] + w.x * (skin.positions[j] - skin.positions[i]) + w.y * (skin.positions[k] - skin.positions[i])
          let d = simd_distance_squared(p, q)
          if d < least { (least, best) = (d, HairRoot(triangle: UInt32(t), b: w.x, c: w.y)) }
        }
      } } }
    }
    return best
  }
}

/// The nearest place of a triangle, as shares of its second and third corner.
private func closest(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD2<Float> {
  let ab = b - a, ac = c - a, ap = p - a, d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
  if d1 <= 0, d2 <= 0 { return .zero }
  let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
  if d3 >= 0, d4 <= d3 { return [1, 0] }
  let vc = d1 * d4 - d3 * d2
  if vc <= 0, d1 >= 0, d3 <= 0 { return [d1 - d3 > 0 ? d1 / (d1 - d3) : 0, 0] }
  let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
  if d6 >= 0, d5 <= d6 { return [0, 1] }
  let vb = d5 * d2 - d1 * d6
  if vb <= 0, d2 >= 0, d6 <= 0 { return [0, d2 - d6 > 0 ? d2 / (d2 - d6) : 0] }
  let va = d3 * d6 - d5 * d4, e = (d4 - d3) + (d5 - d6)
  if va <= 0, d4 >= d3, d5 >= d6 { let t = e > 0 ? (d4 - d3) / e : 0; return [1 - t, t] }
  let sum = va + vb + vc
  return sum > 0 ? [vb / sum, vc / sum] : .zero
}

/// How far places are from the surface of a body, on a grid: hair is kept out of it. In metres, below 0 inside.
public final class HairBody: Equatable, Sendable {
  public let origin: SIMD3<Float>
  /// From one place of the grid to the next.
  public let cell: Float
  public let count: SIMD3<Int>
  /// `x + count.x * (y + count.y * z)` says which is where.
  public let distances: [Float]

  public init(origin: SIMD3<Float>, cell: Float, count: SIMD3<Int>, distances: [Float]) {
    precondition(simd_reduce_min(count) >= 2 && distances.count == count.x * count.y * count.z)
    (self.origin, self.cell, self.count, self.distances) = (origin, cell, count, distances)
  }
  public static func == (a: HairBody, b: HairBody) -> Bool { a === b }

  /// How far a place is outside, and the way out, not made one long. `outside` in Groom.metal does the same.
  public func sample(_ p: SIMD3<Float>) -> (distance: Float, way: SIMD3<Float>) {
    distances.withUnsafeBufferPointer { all in
      let at = (p - origin) / cell, most = SIMD3<Float>(count &- 1), near = simd_clamp(at, .zero, most)
      let low = simd_min(near.rounded(.down), most - 1), f = near - low
      let i = Int(low.x) + count.x * (Int(low.y) + count.y * Int(low.z)), y = count.x, z = count.x * count.y
      let a = SIMD4(all[i], all[i + y], all[i + z], all[i + y + z]), b = SIMD4(all[i + 1], all[i + y + 1], all[i + z + 1], all[i + y + z + 1])
      let across = b - a, c = a + f.x * across
      let up = SIMD2(c.y - c.x, c.w - c.z), d = SIMD2(c.x, c.z) + f.y * up
      let w = SIMD4((1 - f.y) * (1 - f.z), f.y * (1 - f.z), (1 - f.y) * f.z, f.y * f.z)
      let value = d.x + f.z * (d.y - d.x), way = SIMD3(simd_dot(across, w), up.x + f.z * (up.y - up.x), d.y - d.x) / cell
      return (value + cell * simd_distance(at, near), way)
    }
  }
}

@inline(__always) func unit(_ v: SIMD3<Float>, or other: SIMD3<Float>) -> SIMD3<Float> {
  let l = simd_length(v)
  return l > 1e-12 ? v / l : other
}
@inline(__always) func smooth(_ x: Float) -> Float { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }

/// Something worked out the first time it is asked for.
final class Once<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var made: Value?
  func value(_ make: () -> Value) -> Value {
    lock.withLock {
      if let made { return made }
      let new = make()
      made = new
      return new
    }
  }
}

/// Does the same for every index on all cores. `body` gets ranges, and may write only to what belongs to them.
func everywhere(_ count: Int, by grain: Int = 1024, _ body: @Sendable (Range<Int>) -> Void) {
  guard count > grain else { return body(0..<count) }
  DispatchQueue.concurrentPerform(iterations: (count + grain - 1) / grain) { body($0 * grain..<min(count, ($0 + 1) * grain)) }
}
/// An array that several cores fill, each its own part.
func filled<T>(_ count: Int, _ start: T, by grain: Int = 1024, _ body: @Sendable (Range<Int>, UnsafeMutableBufferPointer<T>) -> Void) -> [T] {
  var all = [T](repeating: start, count: count)
  all.withUnsafeMutableBufferPointer { all in
    let shared = Shared(all)
    everywhere(count, by: grain) { body($0, shared.all) }
  }
  return all
}
struct Shared<T>: @unchecked Sendable {
  let all: UnsafeMutableBufferPointer<T>
  init(_ all: UnsafeMutableBufferPointer<T>) { self.all = all }
}
