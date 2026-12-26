import CryptoKit
import Dispatch
import Foundation
import Metal
import simd

/// How far places are from the surface of a solid thing of any form, on a grid around it: with it air flows around the thing, and fire burns on it (`BurningSkin`).
///
/// It is made once from the triangles of the thing, which may be several closed pieces that touch or lie in each other. It never changes.
public final class SolidField: Equatable, Sendable {
  /// The most places a field may have.
  public static let most = 24 << 20
  /// The lowest place, seen from the middle that the triangles have.
  public let origin: SIMD3<Float>
  /// From one place to the next, in metres.
  public let cell: Float
  /// Places along each axis.
  public let count: SIMD3<Int>
  /// Metres, below 0 inside. `index` says which is where.
  public let distances: [Float]
  /// Cubic metres.
  public let volume: Float
  /// How far its furthest point is from its middle.
  public let reach: Float
  /// The same for the same places and distances only.
  public let mark: SIMD2<UInt64>
  private let textures = GridTextures()

  /// `positions` in metres, three of `indices` for each triangle. The cells get larger than asked for where there would be more than `most` of them.
  /// With `part` the grid is only around what of the thing is between these two corners; what is further away counts for what is inside.
  public init(positions: [SIMD3<Float>], indices: [UInt32], cell wanted: Float, most: Int = SolidField.most, part: (low: SIMD3<Float>, high: SIMD3<Float>)? = nil) throws {
    guard indices.count >= 12, indices.count % 3 == 0, indices.allSatisfy({ $0 < positions.count }) else { throw EffectError("That is no solid thing.") }
    guard wanted > 0, positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw EffectError("That is no solid thing.") }
    var low = SIMD3<Float>(repeating: .infinity), high = -low, reach: Float = 0
    for i in indices {
      let p = positions[Int(i)]
      (low, high, reach) = (simd_min(low, p), simd_max(high, p), max(reach, simd_length(p)))
    }
    if let part {
      (low, high) = (simd_max(low, part.low), simd_min(high, part.high))
      guard all(low .< high) else { throw EffectError("There is nothing of that thing here.") }
    }
    var cell = wanted, count = SIMD3<Int>.one
    while true {
      count = SIMD3<Int>(((high - low) / cell).rounded(.up)) &+ 7
      if count.x * count.y * count.z <= most { break }
      cell *= 1.1
    }
    let origin = 0.5 * (low + high) - 0.5 * cell * SIMD3<Float>(count &- 1)
    // Seen from the first place, in cells.
    let points = positions.map { ($0 - origin) / cell }
    let (inside, isClosed) = Self.inside(points, indices, count)
    guard isClosed else { throw EffectError("The surface has holes, so there is no telling what is inside.") }
    var all = Self.away(points, indices, count)
    var covered = 0
    for i in all.indices {
      if inside[i] { covered += 1; all[i] = -all[i] }
      all[i] *= cell
    }
    guard covered > 0 else { throw EffectError("That thing is thinner than a cell.") }
    (self.origin, self.cell, self.count, distances, self.reach) = (origin, cell, count, all, reach)
    volume = Float(covered) * cell * cell * cell
    var hash = SHA256()
    withUnsafeBytes(of: SIMD4(origin, cell)) { hash.update(bufferPointer: $0) }
    withUnsafeBytes(of: count) { hash.update(bufferPointer: $0) }
    all.withUnsafeBytes { hash.update(bufferPointer: $0) }
    let bytes = Array(hash.finalize()).map(UInt64.init)
    mark = [bytes[..<8].reduce(0) { $0 << 8 | $1 }, bytes[8..<16].reduce(0) { $0 << 8 | $1 }]
  }

  public static func == (a: SolidField, b: SolidField) -> Bool { a === b || a.mark == b.mark && a.count == b.count }
  public func index(_ x: Int, _ y: Int, _ z: Int) -> Int { x + count.x * (y + count.y * z) }
  public func place(_ x: Int, _ y: Int, _ z: Int) -> SIMD3<Float> { origin + cell * SIMD3(Float(x), Float(y), Float(z)) }
  /// The place that is furthest from `origin`.
  public var end: SIMD3<Float> { origin + cell * SIMD3<Float>(count &- 1) }

  /// How far a place is outside, in metres. `outside` in Air.metal is the same.
  public func distance(_ p: SIMD3<Float>) -> Float {
    let near = simd_clamp(p, origin, end), at = (near - origin) / cell
    let low = simd_min(SIMD3<Int>(at.rounded(.down)), count &- 2), f = at - SIMD3<Float>(low)
    var sum: Float = 0
    for k in 0..<8 {
      let o = SIMD3(k & 1, k >> 1 & 1, k >> 2)
      let w = SIMD3(o.x == 1 ? f.x : 1 - f.x, o.y == 1 ? f.y : 1 - f.y, o.z == 1 ? f.z : 1 - f.z)
      sum += w.x * w.y * w.z * distances[index(low.x + o.x, low.y + o.y, low.z + o.z)]
    }
    return sum + simd_distance(p, near)
  }
  /// The way out at a place.
  public func normal(_ p: SIMD3<Float>) -> SIMD3<Float> {
    let h = 0.5 * cell
    let d = SIMD3(distance(p + [h, 0, 0]) - distance(p - [h, 0, 0]), distance(p + [0, h, 0]) - distance(p - [0, h, 0]), distance(p + [0, 0, h]) - distance(p - [0, 0, h]))
    let l = simd_length(d)
    return l > 0 ? d / l : [0, 1, 0]
  }

  /// The same for the shaders, made once for each GPU.
  func texture(on device: any MTLDevice) throws -> any MTLTexture {
    try textures.texture(on: device, count, .r16Float, distances.map { Float16($0) })
  }

  // MARK: made from triangles

  /// How far each place is from the nearest triangle, in cells. Near the surface that is exact. Further away it is as far as the best point on the surface that a neighbour knows.
  private static func away(_ points: [SIMD3<Float>], _ indices: [UInt32], _ n: SIMD3<Int>) -> [Float] {
    let all = n.x * n.y * n.z, slice = n.x * n.y, slab = 8
    var nearest = [SIMD3<Float>](repeating: .init(repeating: .infinity), count: all), square = [Float](repeating: .infinity, count: all)
    // The triangles that reach into each slab of the grid.
    var lists = [[Int32]](repeating: [], count: (n.z + slab - 1) / slab)
    let band: Float = 1.75
    for t in 0..<indices.count / 3 {
      let (a, b, c) = (points[Int(indices[3 * t])].z, points[Int(indices[3 * t + 1])].z, points[Int(indices[3 * t + 2])].z)
      let from = max(0, Int((min(a, b, c) - band).rounded(.up))), to = min(n.z - 1, Int((max(a, b, c) + band).rounded(.down)))
      if from <= to { for s in from / slab...to / slab { lists[s].append(Int32(t)) } }
    }
    nearest.withUnsafeMutableBufferPointer { nearest in
      square.withUnsafeMutableBufferPointer { square in
        let near = Unchecked(nearest), far = Unchecked(square), lists = lists
        DispatchQueue.concurrentPerform(iterations: lists.count) { s in
          for t in lists[s] {
            let (a, b, c) = (points[Int(indices[3 * Int(t)])], points[Int(indices[3 * Int(t) + 1])], points[Int(indices[3 * Int(t) + 2])])
            let low = simd_max((simd_min(a, simd_min(b, c)) - band).rounded(.up), [0, 0, Float(s * slab)])
            let high = simd_min((simd_max(a, simd_max(b, c)) + band).rounded(.down), SIMD3<Float>(n &- 1).replacing(z: Float(min(n.z, (s + 1) * slab) - 1)))
            guard low.x <= high.x, low.y <= high.y, low.z <= high.z else { continue }
            for z in Int(low.z)...Int(high.z) { for y in Int(low.y)...Int(high.y) { for x in Int(low.x)...Int(high.x) {
              let p = SIMD3(Float(x), Float(y), Float(z)), q = Self.closest(p, a, b, c), d = simd_distance_squared(p, q), i = x + n.x * y + slice * z
              if d < far.all[i] { (far.all[i], near.all[i]) = (d, q) }
            } } }
          }
        }
        // Sweeps to and fro along each axis in turn: whole planes of the grid at once hand on what they know.
        @Sendable func pass(_ i: Int, _ from: Int, _ p: SIMD3<Float>) {
          let q = near.all[from]
          guard q.x < .infinity else { return }
          let d = simd_distance_squared(p, q)
          if d < far.all[i] { (far.all[i], near.all[i]) = (d, q) }
        }
        for _ in 0..<2 {
          DispatchQueue.concurrentPerform(iterations: n.z) { z in
            for y in 0..<n.y {
              for x in 1..<n.x { let i = x + n.x * y + slice * z; pass(i, i - 1, SIMD3(Float(x), Float(y), Float(z))) }
              for x in (0..<n.x - 1).reversed() { let i = x + n.x * y + slice * z; pass(i, i + 1, SIMD3(Float(x), Float(y), Float(z))) }
            }
            for y in 1..<n.y { for x in 0..<n.x { let i = x + n.x * y + slice * z; pass(i, i - n.x, SIMD3(Float(x), Float(y), Float(z))) } }
            for y in (0..<n.y - 1).reversed() { for x in 0..<n.x { let i = x + n.x * y + slice * z; pass(i, i + n.x, SIMD3(Float(x), Float(y), Float(z))) } }
          }
          DispatchQueue.concurrentPerform(iterations: n.y) { y in
            for z in 1..<n.z { for x in 0..<n.x { let i = x + n.x * y + slice * z; pass(i, i - slice, SIMD3(Float(x), Float(y), Float(z))) } }
            for z in (0..<n.z - 1).reversed() { for x in 0..<n.x { let i = x + n.x * y + slice * z; pass(i, i + slice, SIMD3(Float(x), Float(y), Float(z))) } }
          }
        }
      }
    }
    return square.map { $0.squareRoot() }
  }
  private struct Unchecked<T>: @unchecked Sendable {
    let all: UnsafeMutableBufferPointer<T>
    init(_ all: UnsafeMutableBufferPointer<T>) { self.all = all }
  }
  private static func closest(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
    let ab = b - a, ac = c - a, ap = p - a, d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
    if d1 <= 0, d2 <= 0 { return a }
    let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
    if d3 >= 0, d4 <= d3 { return b }
    let vc = d1 * d4 - d3 * d2
    if vc <= 0, d1 >= 0, d3 <= 0 { return a + (d1 - d3 > 0 ? d1 / (d1 - d3) : 0) * ab }
    let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
    if d6 >= 0, d5 <= d6 { return c }
    let vb = d5 * d2 - d1 * d6
    if vb <= 0, d2 >= 0, d6 <= 0 { return a + (d2 - d6 > 0 ? d2 / (d2 - d6) : 0) * ac }
    let va = d3 * d6 - d5 * d4, e = (d4 - d3) + (d5 - d6)
    if va <= 0, d4 >= d3, d5 >= d6 { return b + (e > 0 ? (d4 - d3) / e : 0) * (c - b) }
    let sum = va + vb + vc
    return sum > 0 ? a + (vb * ab + vc * ac) / sum : a
  }

  /// Which places are inside. A line through the grid is inside where it has gone into more pieces than it has left. Lines along all three axes have a vote, and one that
  /// comes out with something left over, since it met an edge or a hole, has none.
  private static func inside(_ points: [SIMD3<Float>], _ indices: [UInt32], _ n: SIMD3<Int>) -> (places: [Bool], isClosed: Bool) {
    let all = n.x * n.y * n.z
    var votes = [Int8](repeating: 0, count: all), lines = 0, open = 0
    let step = SIMD3(1, n.x, n.x * n.y)
    for axis in 0..<3 {
      let u = (axis + 1) % 3, v = (axis + 2) % 3
      var crossings = [[(at: Float, way: Int8)]](repeating: [], count: n[u] * n[v])
      // The lines go a little beside the places, where hardly any corner lies.
      let (du, dv): (Float, Float) = (0.00137, 0.00291)
      for t in 0..<indices.count / 3 {
        let (a, b, c) = (points[Int(indices[3 * t])], points[Int(indices[3 * t + 1])], points[Int(indices[3 * t + 2])])
        let area = Double(b[u] - a[u]) * Double(c[v] - a[v]) - Double(b[v] - a[v]) * Double(c[u] - a[u])
        guard area != 0 else { continue }
        let lu = max(0, Int((min(a[u], b[u], c[u]) - du).rounded(.up))), hu = min(n[u] - 1, Int((max(a[u], b[u], c[u]) - du).rounded(.down)))
        let lv = max(0, Int((min(a[v], b[v], c[v]) - dv).rounded(.up))), hv = min(n[v] - 1, Int((max(a[v], b[v], c[v]) - dv).rounded(.down)))
        guard lu <= hu, lv <= hv else { continue }
        for j in lv...hv { for i in lu...hu {
          let x = Double(Float(i) + du), y = Double(Float(j) + dv)
          func side(_ p: SIMD3<Float>, _ q: SIMD3<Float>) -> Double { (Double(q[u]) - Double(p[u])) * (y - Double(p[v])) - (Double(q[v]) - Double(p[v])) * (x - Double(p[u])) }
          let wa = side(b, c), wb = side(c, a), wc = side(a, b)
          guard area > 0 ? wa >= 0 && wb >= 0 && wc >= 0 : wa <= 0 && wb <= 0 && wc <= 0 else { continue }
          let at = (wa * Double(a[axis]) + wb * Double(b[axis]) + wc * Double(c[axis])) / (wa + wb + wc)
          // The surface that looks against the line is where it goes in.
          crossings[i + n[u] * j].append((Float(at), area > 0 ? -1 : 1))
        } }
      }
      for j in 0..<n[v] { for i in 0..<n[u] {
        var list = crossings[i + n[u] * j]
        guard !list.isEmpty else { continue }
        lines += 1
        guard list.reduce(0, { $0 + Int($1.way) }) == 0 else {
          open += 1
          continue
        }
        list.sort { $0.at < $1.at }
        var next = 0, deep = 0
        let first = i * step[u] + j * step[v]
        for k in 0..<n[axis] {
          while next < list.count, list[next].at <= Float(k) { deep += Int(list[next].way); next += 1 }
          votes[first + k * step[axis]] += deep != 0 ? 1 : -1
        }
      } }
    }
    return (votes.map { $0 > 0 }, lines > 0 && Float(open) < 0.05 * Float(lines))
  }
}

/// Numbers on a grid as a texture, made once for each GPU.
final class GridTextures: @unchecked Sendable {
  private let lock = NSLock()
  private var made = [UInt64: any MTLTexture]()

  func texture<T>(on device: any MTLDevice, _ n: SIMD3<Int>, _ format: MTLPixelFormat, _ values: @autoclosure () -> [T]) throws -> any MTLTexture {
    try lock.withLock {
      if let known = made[device.registryID] { return known }
      let shape = MTLTextureDescriptor(), size = MemoryLayout<T>.stride
      (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, format, .shared, .shaderRead)
      (shape.width, shape.height, shape.depth) = (n.x, n.y, n.z)
      guard let new = device.makeTexture(descriptor: shape) else { throw EffectError("There is no memory for the form of an object.") }
      values().withUnsafeBytes {
        new.replace(region: MTLRegionMake3D(0, 0, 0, n.x, n.y, n.z), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!, bytesPerRow: size * n.x, bytesPerImage: size * n.x * n.y)
      }
      made[device.registryID] = new
      return new
    }
  }
}

private extension SIMD3<Float> {
  func replacing(z: Float) -> SIMD3<Float> { [x, y, z] }
}
